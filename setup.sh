#!/bin/sh
# Cross-platform POSIX setup script for Linux, OpenWrt (ash), and macOS (sh/zsh).
# For Windows, use setup.ps1 in PowerShell.
#
# By default, builds and starts a single atvloadly container with the self-hosted
# Appleseum Anisette v3 server auto-started and exposed on port 6969.
#
# Usage:
#   ./setup.sh                        # Auto-detect OS, auto-start atvloadly + local Anisette (:6969)
#   ./setup.sh --private-anisette     # Keep Anisette private on loopback (not exposed on LAN)
#   ./setup.sh --data-dir /path/data  # Reuse an existing atvloadly data directory
#   ./setup.sh --native-mac           # Build native macOS binaries & patch /Applications/atvloadly.app
set -eu

EXPOSE_ANI=true
NATIVE_MAC=false
FORCE_BUILD=false
DATA_DIR=""
WEB_PORT="${ATVLOADLY_PORT:-5533}"
ANI_PORT="${ANISETTE_HOST_PORT:-6969}"
CLEAR_OLD_ANISETTE=false
PLATFORM_OVERRIDE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --selfhosted-anisette)
      EXPOSE_ANI=true
      shift
      ;;
    --private-anisette)
      EXPOSE_ANI=false
      shift
      ;;
    --build)
      FORCE_BUILD=true
      shift
      ;;
    --native-mac)
      NATIVE_MAC=true
      shift
      ;;
    --platform)
      PLATFORM_OVERRIDE="$2"
      shift 2
      ;;
    --data-dir)
      DATA_DIR="$2"
      shift 2
      ;;
    --port)
      WEB_PORT="$2"
      shift 2
      ;;
    --anisette-port)
      ANI_PORT="$2"
      shift 2
      ;;
    --reset-anisette)
      CLEAR_OLD_ANISETTE=true
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./setup.sh [options]

Supported platforms: Linux (x86_64/arm64), OpenWrt (ash), macOS (Intel/Apple Silicon).
For Windows, run: .\setup.ps1

By default, starts atvloadly (:5533) AND auto-starts the local self-hosted
Appleseum Anisette v3 server (:6969) inside the container, printing the exact
URLs to use.

Options:
  --private-anisette      Keep Anisette bound to container loopback only (do not expose :6969 on LAN).
  --build                 Build Docker image locally from source instead of pulling prebuilt GHCR image.
  --platform <os>         Force platform: linux | openwrt | macos (auto-detected).
  --data-dir <path>       Reuse an existing atvloadly data directory (default: ./data).
  --port <port>           Host port for atvloadly web UI (default: 5533).
  --anisette-port <port>  Host port for self-hosted Anisette v3 server (default: 6969).
  --reset-anisette        Clear cached /data/PlumeImpactor/anisette/* before login.
  --native-mac            Build native macOS binaries (requires Go & Rust) and patch
                          /Applications/atvloadly.app without Docker.
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $1 (use --help)" >&2
      exit 1
      ;;
  esac
done

# Detect platform
PLATFORM="${PLATFORM_OVERRIDE}"
if [ -z "${PLATFORM}" ]; then
  case "$(uname -s)" in
    Darwin)
      PLATFORM="macos"
      ;;
    Linux)
      if [ -f /etc/openwrt_release ]; then
        PLATFORM="openwrt"
      else
        PLATFORM="linux"
      fi
      ;;
    *)
      PLATFORM="linux"
      ;;
  esac
fi

# Detect LAN IP for the startup banner
HOST_IP="127.0.0.1"
if [ "${PLATFORM}" = "macos" ]; then
  for iface in en0 en1; do
    TMP_IP="$(ipconfig getifaddr "${iface}" 2>/dev/null || true)"
    if [ -n "${TMP_IP}" ]; then
      HOST_IP="${TMP_IP}"
      break
    fi
  done
else
  if command -v hostname >/dev/null 2>&1; then
    TMP_IP="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
    [ -n "${TMP_IP}" ] && HOST_IP="${TMP_IP}"
  fi
  if [ "${HOST_IP}" = "127.0.0.1" ] && command -v ip >/dev/null 2>&1; then
    TMP_IP="$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}' | head -1 || true)"
    [ -n "${TMP_IP}" ] && HOST_IP="${TMP_IP}"
  fi
fi

# Optional native macOS desktop app patcher (no Docker required)
if [ "${NATIVE_MAC}" = "true" ]; then
  if [ "${PLATFORM}" != "macos" ]; then
    echo "Error: --native-mac is only supported on macOS." >&2
    exit 1
  fi
  for tool in git go cargo python3; do
    command -v "${tool}" >/dev/null 2>&1 || { echo "Error: '${tool}' is required for --native-mac." >&2; exit 1; }
  done
  APP_BIN_DIR="/Applications/atvloadly.app/Contents/Resources/bin"
  if [ ! -f "${APP_BIN_DIR}/plumesign" ]; then
    echo "Error: /Applications/atvloadly.app not found. Install it first (brew install --cask bitxeno/tap/atvloadly)." >&2
    exit 1
  fi
  WORK="$(mktemp -d)"
  trap 'rm -rf "${WORK}"' EXIT
  echo "==> Cloning & building Appleseum Anisette v3 + wrapper (Go)..."
  git init "${WORK}/appleseum" >/dev/null
  git -C "${WORK}/appleseum" remote add origin https://github.com/hyperion-cs/appleseum.git
  git -C "${WORK}/appleseum" fetch --depth 1 origin c5d2c8456046107ef96c3994c0e83f667aa6f47c
  git -C "${WORK}/appleseum" checkout --detach FETCH_HEAD >/dev/null
  mkdir -p "${WORK}/appleseum/applekit/cmd/anisette-v3" "${WORK}/appleseum/applekit/cmd/plumesign-wrapper"
  cp appleseum-anisette/main.go "${WORK}/appleseum/applekit/cmd/anisette-v3/main.go"
  cp plumesign-wrapper/main.go "${WORK}/appleseum/applekit/cmd/plumesign-wrapper/main.go"
  (cd "${WORK}/appleseum/applekit" && \
    CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "${WORK}/appleseum-anisette" ./cmd/anisette-v3 && \
    CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "${WORK}/plumesign-wrapper" ./cmd/plumesign-wrapper)

  echo "==> Cloning, patching & building plumesign (Rust)..."
  git clone --depth 1 --branch v2.7.1-patch.24 https://github.com/bitxeno/PlumeImpactor "${WORK}/plume"
  python3 apply-v4.py "${WORK}/plume"
  (cd "${WORK}/plume" && cargo build -p plumesign --release)

  echo "==> Installing into /Applications/atvloadly.app and ~/Library/LaunchAgents..."
  cp -n "${APP_BIN_DIR}/plumesign" "${APP_BIN_DIR}/plumesign.orig" 2>/dev/null || true
  cp "${WORK}/plume/target/release/plumesign" "${APP_BIN_DIR}/plumesign.real"
  cp "${WORK}/plumesign-wrapper" "${APP_BIN_DIR}/plumesign"
  mkdir -p "${HOME}/.local/bin" "${HOME}/Library/LaunchAgents"
  cp "${WORK}/appleseum-anisette" "${HOME}/.local/bin/appleseum-anisette"
  chmod +x "${APP_BIN_DIR}/plumesign" "${APP_BIN_DIR}/plumesign.real" "${HOME}/.local/bin/appleseum-anisette"

  BIND_HOST="0.0.0.0"
  [ "${EXPOSE_ANI}" = "false" ] && BIND_HOST="127.0.0.1"
  PLIST="${HOME}/Library/LaunchAgents/com.appleseum.anisette.plist"
  cat > "${PLIST}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.appleseum.anisette</string>
  <key>ProgramArguments</key><array><string>${HOME}/.local/bin/appleseum-anisette</string></array>
  <key>EnvironmentVariables</key><dict><key>LISTEN_ADDR</key><string>${BIND_HOST}:${ANI_PORT}</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
</dict></plist>
EOF
  launchctl unload "${PLIST}" 2>/dev/null || true
  launchctl load "${PLIST}"
  echo ""
  echo "=================================================================="
  echo "  Done (native macOS)!"
  echo "  Use this Anisette URL in atvloadly.app: http://127.0.0.1:${ANI_PORT}"
  if [ "${EXPOSE_ANI}" = "true" ]; then
    echo "  LAN Anisette URL (SideStore/other apps): http://${HOST_IP}:${ANI_PORT}"
  fi
  echo "=================================================================="
  exit 0
fi

# Docker mode (Linux, OpenWrt, macOS Docker Desktop)
# Docker Desktop on macOS keeps its CLI outside the default PATH.
if ! command -v docker >/dev/null 2>&1; then
  for DOCKER_DIR in "${HOME}/.docker/bin" "/Applications/Docker.app/Contents/Resources/bin"; do
    if [ -x "${DOCKER_DIR}/docker" ]; then
      PATH="${PATH}:${DOCKER_DIR}"
      export PATH
      break
    fi
  done
fi
command -v docker >/dev/null 2>&1 || { echo "Error: docker is not installed." >&2; exit 1; }
if docker compose version >/dev/null 2>&1; then
  COMPOSE="docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE="docker-compose"
else
  echo "Error: docker compose is required." >&2
  exit 1
fi

COMPOSE_FILE="docker-compose.yml"
case "${PLATFORM}" in
  openwrt)
    COMPOSE_FILE="docker-compose.openwrt.yml"
    if [ ! -S /var/run/avahi-daemon/socket ]; then
      echo "Warning: /var/run/avahi-daemon/socket not found. On OpenWrt run:"
      echo "  opkg update && opkg install avahi-dbus-daemon && /etc/init.d/avahi-daemon enable && /etc/init.d/avahi-daemon start"
    fi
    ;;
  macos)
    COMPOSE_FILE="docker-compose.desktop.yml"
    echo "Info: macOS Docker Desktop detected — using docker-compose.desktop.yml (add Apple TV by IP in the UI)."
    ;;
  linux)
    COMPOSE_FILE="docker-compose.yml"
    if [ ! -S /var/run/avahi-daemon/socket ]; then
      echo "Warning: /var/run/avahi-daemon/socket not found. On Linux run:"
      echo "  sudo apt-get update && sudo apt-get install -y avahi-daemon && sudo systemctl enable --now avahi-daemon"
    fi
    ;;
esac

{
  echo "COMPOSE_FILE=${COMPOSE_FILE}"
  echo "HOST_IP=${HOST_IP}"
  echo "ATVLOADLY_PORT=${WEB_PORT}"
  echo "ANISETTE_PORT=${ANI_PORT}"
  echo "ANISETTE_HOST_PORT=${ANI_PORT}"
  echo "EXPOSE_ANISETTE=${EXPOSE_ANI}"
  if [ -n "${DATA_DIR}" ]; then
    echo "ATVLOADLY_DATA_DIR=\"${DATA_DIR}\""
  else
    echo "ATVLOADLY_DATA_DIR=\"./data\""
  fi
} > .env

echo "==> Platform: ${PLATFORM} (${COMPOSE_FILE})"
if [ "${FORCE_BUILD}" = "true" ]; then
  echo "==> Building & starting atvloadly + local Appleseum Anisette v3 server from source..."
  ${COMPOSE} -f "${COMPOSE_FILE}" up -d --build --remove-orphans --force-recreate
else
  echo "==> Pulling prebuilt multi-arch image (falling back to local build if unavailable)..."
  if ${COMPOSE} -f "${COMPOSE_FILE}" pull atvloadly; then
    ${COMPOSE} -f "${COMPOSE_FILE}" up -d --no-build --remove-orphans --force-recreate
  else
    echo "==> Prebuilt image unavailable — building locally from source..."
    ${COMPOSE} -f "${COMPOSE_FILE}" up -d --build --remove-orphans --force-recreate
  fi
fi

if [ "${CLEAR_OLD_ANISETTE}" = "true" ]; then
  echo "==> Clearing old cached Anisette state..."
  docker exec atvloadly sh -c 'rm -rf /data/PlumeImpactor/anisette/*'
fi

echo ""
echo "=================================================================="
echo "  atvloadly + Appleseum Anisette v3 is running!"
echo "  atvloadly Web UI:      http://${HOST_IP}:${WEB_PORT}"
if [ "${EXPOSE_ANI}" = "true" ]; then
  echo "  Use this Anisette URL: http://${HOST_IP}:${ANI_PORT}"
  echo "  (Inside atvloadly, auto-set to: http://127.0.0.1:${ANI_PORT})"
else
  echo "  Anisette (private):    http://127.0.0.1:${ANI_PORT} (loopback only)"
fi
echo "=================================================================="
echo "Tip: After clicking Login in atvloadly, wait ~5-15s while the wrapper silently retries any initial -29004 responses."
