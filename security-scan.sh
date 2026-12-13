#!/usr/bin/env bash
set -uo pipefail

# security-scan.sh - build the media-optimizer image with placeholder secrets and
# scan it for CVEs. Rootless: podman + trivy. No docker socket, no root, no sudo,
# no AWS. build.sh is never invoked because it fetches real credentials from
# Secrets Manager; the image content is identical either way, since credentials.sh
# is baked from the same template with dummy values.
#
# Usage:
#   ./security-scan.sh                 # build, save, scan
#   ./security-scan.sh --no-build      # reuse the tar already in $WORK
#   ./security-scan.sh --image NAME    # scan an image already in docker/podman
#   SEVERITY=CRITICAL ./security-scan.sh
#   KEEP=1 ./security-scan.sh          # keep the work dir and the image
#
# Exit: 0 clean, 1 findings or build failure, 2 usage or tooling error.

SEVERITY="${SEVERITY:-HIGH,CRITICAL}"
# Audit pass always reports everything, including unfixed. Never fails the build.
AUDIT_SEVERITY="${AUDIT_SEVERITY:-UNKNOWN,LOW,MEDIUM,HIGH,CRITICAL}"
TRIVY_IMAGE="${TRIVY_IMAGE:-docker.io/aquasec/trivy:latest}"
WORK="${WORK:-/tmp/media-optimizer-scan}"
KEEP="${KEEP:-0}"
IMAGE="media-optimizer-scan:latest"

# podman reads /etc/containers/registries.conf first, which is empty on NixOS;
# point it at the user config so 'amazoncorretto:21-headless' resolves.
export CONTAINERS_REGISTRIES_CONF="${CONTAINERS_REGISTRIES_CONF:-$HOME/.config/containers/registries.conf}"

BUILD=1
IMAGE_REF=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-build) BUILD=0 ;;
    --image) shift; IMAGE_REF="${1:-}" ;;
    --image=*) IMAGE_REF="${1#*=}" ;;
    -h|--help) sed -n '3,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

# --image scans an image that is already in the local store instead of building
# one. run.sh uses this: build.sh builds with docker, so there is never a tar for
# --no-build to pick up.
if [[ -n "$IMAGE_REF" ]]; then
  BUILD=0
  IMAGE="$IMAGE_REF"
fi

log()  { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
skip() { printf '[%s] SKIP: %s\n' "$(date +%H:%M:%S)" "$*"; }
die()  { printf '[%s] ERROR: %s\n' "$(date +%H:%M:%S)" "$*" >&2; exit 2; }

cleanup() {
  if [[ "$KEEP" -eq 1 ]]; then
    log "KEEP=1 - leaving $WORK and $IMAGE in place"
    return
  fi
  rm -rf "$WORK"
  podman rmi "$IMAGE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# ---- preflight -----------------------------------------------------------
for tool in podman mvn java; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool not found on PATH"
done
podman info >/dev/null 2>&1 || die "podman is not usable as $(id -un)"
log "podman $(podman --version | awk '{print $3}')  rootless=$(podman info --format '{{.Host.Security.Rootless}}')  user=$(id -un)"

# When this script lives inside the repo it scans its own checkout.
SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [[ -f "$SELF_DIR/pom.xml" ]] && git -C "$SELF_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  SRC="$SELF_DIR"
  log "using local checkout: $SRC"
  DIRTY=$(git -C "$SRC" status --porcelain 2>/dev/null | wc -l)
  [[ "$DIRTY" -gt 0 ]] && log "WARNING: $DIRTY uncommitted change(s) - scanning the worktree"
else
  GHUSER=$(hgh api user --jq .login 2>/dev/null) || die "hgh could not resolve the GitHub user"
  SRC="$WORK/repo"
  if [[ ! -d "$SRC/.git" ]]; then
    mkdir -p "$WORK" || die "cannot create $WORK"
    log "cloning media-optimizer-oss"
    git -c credential.helper='!hgh auth git-credential' clone --depth 1 \
        "https://github.com/${GHUSER}/media-optimizer-oss.git" "$SRC" >/dev/null 2>&1 \
      || die "git clone failed"
  fi
fi
COMMIT=$(git -C "$SRC" rev-parse --short HEAD 2>/dev/null || echo unknown)
COMMIT_DATE=$(git -C "$SRC" log -1 --format=%cd --date=short 2>/dev/null || echo unknown)
log "media-optimizer @ ${COMMIT} (${COMMIT_DATE})"

mkdir -p "$WORK" || die "cannot create $WORK"
BUILD_FAILED=0
SCAN_FAILED=0

# ---- assemble a placeholder build context --------------------------------
# The real build.sh writes the credentials, the tdl session and the jar into
# media-optimizer-docker/download. Only the jar affects the dependency tree and
# the installed packages, so the rest is stubbed: dummy credentials, a fake tdl
# session, and the real launch.sh. No AWS call, no Telegram login.
assemble_context() {
  local ctx="$WORK/context"
  rm -rf "$ctx"
  mkdir -p "$ctx/download/tdl-data"
  cp "$SRC/media-optimizer-docker/Dockerfile" "$ctx/Dockerfile" || return 1
  cp "$SRC/media-optimizer-docker/scripts/launch.sh" "$ctx/download/launch.sh" || return 1
  cat > "$ctx/download/credentials.sh" <<'CREDS'
#!/usr/bin/env bash
# Placeholder for the scan build. Never used at runtime.
export AWS_ACCESS_KEY_ID="scan"
export AWS_SECRET_ACCESS_KEY="scan"
export AWS_REGION="us-east-1"
export OPTIMIZER_S3_BUCKET="scan"
export OPTIMIZER_S3_KEY="scan"
export TZ="UTC"
export TEMPSPACE_DIR="/tempspace"
export MODELS_DIR="/models"
export YOUTUBE_API_KEY="scan"
export ANTHROPIC_API_KEY="scan"
export GOOGLE_TTS_API_KEY="scan"
export TELEGRAM_API_CREDENTIALS="scan"
CREDS
  : > "$ctx/download/tdl-data/placeholder"
  local jar
  jar=$(ls "$SRC"/media-optimizer-server/target/media-optimizer-server-*.jar 2>/dev/null | head -1)
  [[ -n "$jar" ]] || return 1
  cp "$jar" "$ctx/download/$(basename "$jar")"
}

if [[ "$BUILD" -eq 1 ]]; then
  log "building server jar (mvn package -DskipTests)"
  if ( cd "$SRC" && mvn -B -q package -DskipTests ) >"$WORK/mvn.log" 2>&1; then
    log "jar built"
  else
    log "BUILD FAILED: mvn package (log: $WORK/mvn.log)"
    tail -5 "$WORK/mvn.log" | sed 's/^/    /'
    BUILD_FAILED=1
  fi

  if [[ "$BUILD_FAILED" -eq 0 ]]; then
    log "assembling placeholder build context"
    if ! assemble_context; then
      log "BUILD FAILED: could not assemble the build context"
      BUILD_FAILED=1
    fi
  fi

  if [[ "$BUILD_FAILED" -eq 0 ]]; then
    log "building image $IMAGE"
    if podman build -t "$IMAGE" "$WORK/context" >"$WORK/build.log" 2>&1; then
      log "image built"
    else
      log "BUILD FAILED: podman build (log: $WORK/build.log)"
      tail -5 "$WORK/build.log" | sed 's/^/    /'
      BUILD_FAILED=1
    fi
  fi
else
  log "--no-build: scanning the tar already present in $WORK"
fi

# ---- save + scan ---------------------------------------------------------
TAR="$WORK/image.tar"
if [[ "$BUILD_FAILED" -eq 0 ]]; then
  if [[ -n "$IMAGE_REF" ]]; then
    if command -v docker >/dev/null 2>&1 && docker image inspect "$IMAGE" >/dev/null 2>&1; then
      log "saving $IMAGE from the docker store"
      if ! docker save -o "$TAR" "$IMAGE" >/dev/null 2>&1; then
        log "save failed (docker)"
        SCAN_FAILED=1
      fi
    elif podman image exists "$IMAGE" 2>/dev/null; then
      log "saving $IMAGE from the podman store"
      if ! podman save -o "$TAR" "$IMAGE" >/dev/null 2>&1; then
        log "save failed (podman)"
        SCAN_FAILED=1
      fi
    else
      log "ERROR: image $IMAGE not found in the docker or podman store"
      BUILD_FAILED=1
    fi
  elif [[ "$BUILD" -eq 1 ]]; then
    if ! podman save -o "$TAR" "$IMAGE" >/dev/null 2>&1; then
      log "save failed"
      SCAN_FAILED=1
    fi
  elif [[ ! -f "$TAR" ]]; then
    skip "no image and no tar in $WORK"
    SCAN_FAILED=1
  fi
fi

if [[ -f "$TAR" ]]; then
  log "scanning (${SEVERITY}, fixable only)"
  if podman run --rm \
      -v "$WORK:/scan:Z" \
      -v media-optimizer-trivy-cache:/root/.cache/trivy \
      "$TRIVY_IMAGE" image \
        --input /scan/image.tar \
        --scanners vuln \
        --severity "$SEVERITY" \
        --ignore-unfixed \
        --exit-code 1 \
        --no-progress \
        >"$WORK/scan.log" 2>&1; then
    log "clean"
  else
    rc=$?
    if [[ $rc -eq 1 ]]; then
      log "FINDINGS"
      grep -E '^(Total:|.*(HIGH|CRITICAL))' "$WORK/scan.log" | head -20 | sed 's/^/    /'
    else
      log "SCAN ERROR (rc=$rc)"
      tail -3 "$WORK/scan.log" | sed 's/^/    /'
    fi
    SCAN_FAILED=1
  fi

  # Audit pass: no filters, never fails the build. Shows what actually exists.
  podman run --rm \
      -v "$WORK:/scan:Z" \
      -v media-optimizer-trivy-cache:/root/.cache/trivy \
      "$TRIVY_IMAGE" image \
        --input /scan/image.tar \
        --scanners vuln \
        --severity "$AUDIT_SEVERITY" \
        --no-progress \
        --format table \
        >"$WORK/audit.txt" 2>&1 || true
  # Sum every target's Total line. The image has several scan targets (OS layer,
  # app.jar, the tdl go binary), so a first-match summary silently under-reports.
  summary=$(awk '/^Total:/{for(i=2;i<=NF;i++){gsub(/[:,]/,"",$i); if($i=="UNKNOWN"||$i=="LOW"||$i=="MEDIUM"||$i=="HIGH"||$i=="CRITICAL"){v[$i]+=$(i+1)}}} END{printf "UNKNOWN: %d, LOW: %d, MEDIUM: %d, HIGH: %d, CRITICAL: %d
", v["UNKNOWN"],v["LOW"],v["MEDIUM"],v["HIGH"],v["CRITICAL"]}' "$WORK/audit.txt" 2>/dev/null || true)
  [[ -n "$summary" ]] || summary='no findings'
  log "audit: ${summary} (all severities incl. unfixed, log: $WORK/audit.txt)"
  grep -E '^Total:|.*\|\s*CVE-' "$WORK/audit.txt" 2>/dev/null | head -12 | sed 's/^/    /'
fi

# ---- summary -------------------------------------------------------------
SUMMARY="$WORK/summary.txt"
{
  echo "media-optimizer security scan"
  echo "commit:       ${COMMIT} (${COMMIT_DATE})"
  echo "severity:     ${SEVERITY}"
  echo "build:        $([[ $BUILD_FAILED -eq 0 ]] && echo ok || echo FAILED)"
  echo "image scan:   $([[ $SCAN_FAILED  -eq 0 ]] && echo clean || echo FINDINGS)"
} >"$SUMMARY"

echo
cat "$SUMMARY"
echo

if [[ $BUILD_FAILED -ne 0 || $SCAN_FAILED -ne 0 ]]; then
  log "RESULT: problems found (see logs in $WORK before cleanup)"
  exit 1
fi
log "RESULT: clean"
exit 0
