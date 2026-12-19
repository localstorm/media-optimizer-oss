# tdl is built from source on purpose: the published release binaries pin
# github.com/gotd/td v0.140.0 plus other Go modules with fixable HIGH/CRITICAL
# CVEs. The versions pinned here are the fixed releases.
FROM docker.io/library/golang:1.27-alpine AS tdl-builder
RUN apk add --no-cache git
RUN git clone --depth 1 --branch v0.20.4 https://github.com/iyear/tdl.git /src
WORKDIR /src
# tdl's go.work pins go 1.25 while the fixed modules need 1.26+.
RUN sed -i 's/^go 1\.25.*/go 1.26.0/' go.work go.mod core/go.mod extension/go.mod \
    && for m in . core extension; do \
         (cd $m && go mod edit \
            -require=github.com/gotd/td@v0.146.0 \
            -require=github.com/klauspost/compress@v1.20.2 \
            -require=golang.org/x/crypto@v0.56.0 \
            -require=golang.org/x/net@v0.64.0 \
            -require=go.opentelemetry.io/otel/trace@v1.47.0 \
            -require=go.opentelemetry.io/otel@v1.47.0); \
       done \
    && CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o /tdl .

FROM amazoncorretto:21-headless
LABEL maintainer="alexey@kuznetsov.co"

# The corretto image pins a stale AL2023 releasever, so a plain dnf upgrade
# leaves the base layer on vulnerable packages (expat 2.8.3 instead of 2.11.0).
# Upgrading against the latest snapshot clears the OS-layer CVEs.
RUN dnf -y upgrade --releasever=latest \
    && dnf install -y tzdata python3.12 python3.12-pip xz tar gzip unzip \
    && dnf clean all \
    && alternatives --install /usr/bin/python3 python3 /usr/bin/python3.12 1 \
    && alternatives --install /usr/bin/pip3 pip3 /usr/bin/pip3.12 1

# Install static ffmpeg binary
RUN curl -L https://johnvansickle.com/ffmpeg/releases/ffmpeg-release-amd64-static.tar.xz \
    | tar -xJ --strip-components=1 -C /usr/local/bin --wildcards '*/ffmpeg' '*/ffprobe'

# setuptools ships old in the base image and has a fixable HIGH path-traversal CVE.
RUN pip3.12 install --no-cache-dir --upgrade 'setuptools>=78.1.1'

# Install CPU-only PyTorch first so openai-whisper doesn't pull CUDA wheels (~2 GB saved)
RUN pip3.12 install --no-cache-dir \
    torch torchvision torchaudio \
    --index-url https://download.pytorch.org/whl/cpu
RUN pip3.12 install --no-cache-dir openai-whisper

# Install yt-dlp nightly binary (pip package lags behind; nightly has SABR fix)
RUN curl -L https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/latest/download/yt-dlp_linux \
    -o /usr/local/bin/yt-dlp && chmod +x /usr/local/bin/yt-dlp

# Install deno JS runtime (required by yt-dlp nightly for YouTube extraction)
RUN curl -fsSL https://deno.land/install.sh | DENO_INSTALL=/usr/local sh

# Install tdl Telegram CLI (built above with patched Go dependencies)
COPY --from=tdl-builder /tdl /usr/local/bin/tdl
RUN chmod +x /usr/local/bin/tdl

ADD download/tdl-data /root/.tdl/data

ADD download/media-optimizer-server-0.1.0-SNAPSHOT.jar /app.jar
ADD download/credentials.sh /
ADD download/launch.sh /

RUN chmod +x /launch.sh /credentials.sh

RUN mkdir -p /tempspace /models && chmod 777 /tempspace /models

VOLUME ["/tempspace", "/models"]

EXPOSE 8080

CMD ["/launch.sh"]
