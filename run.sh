#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DOCKER_DIR="${SCRIPT_DIR}/media-optimizer-docker"

CONTAINER_NAME="media-optimizer"
IMAGE_NAME="media-optimizer:latest"
PORT="8080"

# Load build properties
source "${SCRIPT_DIR}/build.properties"

echo "==> Building image..."
bash "${SCRIPT_DIR}/build.sh"

# CVE gate before anything running is touched. A vulnerable image must never
# replace a working deployment, so the scan runs first and only a clean result
# allows the teardown below. SKIP_SECURITY_SCAN=1 bypasses it once.
if [[ "${SKIP_SECURITY_SCAN:-0}" == "1" ]]; then
    echo "==> WARNING: SKIP_SECURITY_SCAN=1 - skipping the CVE gate for this run"
else
    echo "==> Scanning image for vulnerabilities..."
    if bash "${SCRIPT_DIR}/security-scan.sh" --image "${IMAGE_NAME}"; then
        echo "==> Security scan clean - no fixable HIGH/CRITICAL findings"
    else
        rc=$?
        echo "" >&2
        echo "ERROR: security scan failed (rc=$rc)." >&2
        echo "       The running container was left untouched." >&2
        echo "       Fix the findings, or re-run once with SKIP_SECURITY_SCAN=1." >&2
        exit "$rc"
    fi
fi

echo "==> Stopping and removing existing container (if any)..."
if docker ps -a --format '{{.Names}}' | grep -q "^${CONTAINER_NAME}$"; then
    docker stop "${CONTAINER_NAME}" || true
    docker rm "${CONTAINER_NAME}"
fi

echo "==> Preparing host directories..."
mkdir -p "${HOST_TEMPSPACE_DIR}"
mkdir -p "${HOST_MODELS_DIR}"

echo "==> Starting new container..."
docker run -d \
    --name "${CONTAINER_NAME}" \
    --restart unless-stopped \
    -p "${PORT}:8080" \
    -v "${HOST_TEMPSPACE_DIR}:/tempspace" \
    -v "${HOST_MODELS_DIR}:/models" \
    "${IMAGE_NAME}"

echo "==> Container started. Logs:"
docker logs -f "${CONTAINER_NAME}"
