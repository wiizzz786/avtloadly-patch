# Multi-stage build: layers pure-Go Appleseum ADI + AuthKit TLS GSA relay
# + patched plumesign + auto-retry wrapper onto bitxeno/atvloadly:latest.
# Supports both linux/amd64 and linux/arm64 (Raspberry Pi / Apple Silicon).

# Stage 1: Build pure-Go Appleseum Anisette v3 + GSA relay and plumesign wrapper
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

# Stage 2: Build patched plumesign matching bitxeno/atvloadly's Ubuntu 22.04 glibc
FROM ubuntu:22.04 AS rust-builder
ARG PLUME_REF=v2.7.1-patch.23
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

# Stage 3: Final self-contained atvloadly image
FROM bitxeno/atvloadly:latest
COPY --from=go-builder /out/appleseum-anisette /usr/local/bin/appleseum-anisette
COPY --from=go-builder /out/plumesign-wrapper /usr/bin/plumesign
COPY --from=rust-builder /out-plumesign /usr/bin/plumesign.real
COPY entrypoint-appleseum.sh /entrypoint-appleseum.sh
RUN chmod +x /usr/local/bin/appleseum-anisette /usr/bin/plumesign /usr/bin/plumesign.real /entrypoint-appleseum.sh
ENTRYPOINT ["/entrypoint-appleseum.sh"]
