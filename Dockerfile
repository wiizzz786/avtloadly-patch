# Stage 1: Build Go helpers (appleseum-anisette + plumesign-wrapper)
FROM golang:alpine AS go-builder
ARG APPLESEUM_REF=c5d2c8456046107ef96c3994c0e83f667aa6f47c
RUN apk add --no-cache git && \
    git init /src && \
    git -C /src remote add origin https://github.com/hyperion-cs/appleseum.git && \
    git -C /src fetch --depth 1 origin "${APPLESEUM_REF}" && \
    git -C /src checkout --detach FETCH_HEAD
COPY appleseum-anisette/main.go /src/applekit/cmd/anisette-v3/main.go
COPY plumesign-wrapper/main.go /src/applekit/cmd/plumesign-wrapper/main.go
WORKDIR /src/applekit
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/appleseum-anisette ./cmd/anisette-v3 && \
    CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/plumesign-wrapper ./cmd/plumesign-wrapper

# Stage 2: Build rebranded avtloadly-patch Web UI (originally bitxeno/atvloadly)
FROM node:24-alpine AS web-builder
ARG ATVLOADLY_REF=v0.9.6
RUN apk add --no-cache git python3 && \
    git clone --depth 1 --branch "${ATVLOADLY_REF}" https://github.com/bitxeno/atvloadly /src
COPY patch-ui.py /tmp/patch-ui.py
RUN python3 /tmp/patch-ui.py /src && \
    cd /src/web/static && \
    npm ci && \
    npm run build

# Stage 3: Build rebranded avtloadly-patch Go server binary (Debian glibc matches Ubuntu 22.04 target)
FROM golang:bookworm AS atv-builder
ARG ATVLOADLY_REF=v0.9.6
ARG PATCH_VERSION=v1.2.0
COPY --from=web-builder /src /src
WORKDIR /src
RUN COMMIT="$(git rev-parse --verify HEAD 2>/dev/null || echo unknown)" && \
    BUILD_DATE="$(date -u '+%Y-%m-%d-%H:%M:%S')" && \
    CGO_ENABLED=0 go build -trimpath \
      -ldflags="-w -s -X github.com/bitxeno/atvloadly/internal/app/build.Version=${PATCH_VERSION} -X github.com/bitxeno/atvloadly/internal/app/build.Commit=${COMMIT} -X github.com/bitxeno/atvloadly/internal/app/build.BuildDate=${BUILD_DATE} -X github.com/bitxeno/atvloadly/internal/app/build.Mode=production" \
      -o /out/atvloadly .

# Stage 4: Build patched plumesign
# Keep ubuntu:22.04 pinned (not auto-bumped): plumesign.real dynamically links
# against glibc matching bitxeno/atvloadly's Ubuntu 22.04 base image.
FROM ubuntu:22.04 AS rust-builder
ARG PLUME_REF=v2.7.1-patch.24
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git build-essential pkg-config libssl-dev cmake perl python3 && \
    rm -rf /var/lib/apt/lists/*
RUN curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal
ENV PATH="/root/.cargo/bin:${PATH}"
RUN git clone --depth 1 --branch "${PLUME_REF}" https://github.com/bitxeno/PlumeImpactor /src
COPY apply-v4.py /tmp/apply-v4.py
WORKDIR /src
RUN python3 /tmp/apply-v4.py /src && \
    cargo build -p plumesign --release && \
    cp target/release/plumesign /out-plumesign

# Stage 5: Final avtloadly-patch image (based on bitxeno/atvloadly)
FROM bitxeno/atvloadly:v0.9.6
COPY --from=atv-builder /out/atvloadly /usr/bin/atvloadly
COPY --from=go-builder /out/appleseum-anisette /usr/local/bin/appleseum-anisette
COPY --from=go-builder /out/plumesign-wrapper /usr/bin/plumesign
COPY --from=rust-builder /out-plumesign /usr/bin/plumesign.real
COPY entrypoint-appleseum.sh /entrypoint-appleseum.sh
RUN chmod +x /usr/bin/atvloadly /usr/local/bin/appleseum-anisette /usr/bin/plumesign /usr/bin/plumesign.real /entrypoint-appleseum.sh && \
    /usr/bin/atvloadly --help >/dev/null && \
    /usr/bin/plumesign.real --version >/dev/null
EXPOSE 80 6969
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD sh -c 'fetch() { if command -v curl >/dev/null 2>&1; then curl -sf "$1" >/dev/null 2>&1; elif command -v wget >/dev/null 2>&1; then wget -qO- "$1" >/dev/null 2>&1; else return 1; fi; }; fetch "http://127.0.0.1:${SERVICE_PORT:-80}/api/version" && { [ -n "${ANISETTE_URL:-}" ] || fetch "http://127.0.0.1:${ANISETTE_PORT:-6969}/health"; }'
ENTRYPOINT ["/entrypoint-appleseum.sh"]
