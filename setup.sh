#!/bin/sh
# Cross-platform POSIX setup script for Linux, OpenWrt (ash), and macOS (sh/zsh).
# For Windows, use setup.ps1 in PowerShell.
#
# Usage:
#   ./setup.sh                        # Auto-detect OS, single self-contained container
#   ./setup.sh --selfhosted-anisette  # Also start a dedicated self-hosted Anisette v3 container on :6969
#   ./setup.sh --data-dir /path/data  # Reuse an existing atvloadly data directory
#   ./setup.sh --native-mac           # Build native macOS binaries & patch /Applications/atvloadly.app
set -eu

SELFHOSTED=false
NATIVE_MAC=false
DATA_DIR=""
WEB_PORT="${ATVLOADLY_PORT:-5533}"
ANI_PORT="${ANISETTE_HOST_PORT:-6969}"
CLEAR_OLD_ANISETTE=false
PLATFORM_OVERRIDE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --selfhosted-anisette)
      SELFHOSTED=true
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

Options:
  --selfhosted-anisette   Also start a dedicated self-hosted Appleseum Anisette v3
                          Docker container on port 6969 (http://<ip>:6969) and
                          auto-configure atvloadly to use it.
  --platform <os>         Force platform: linux | openwrt | macos (auto-detected).
  --data-dir <path>       Reuse an existing atvloadly data directory (default: ./data).
  --port <port>           Host port for atvloadly web UI (default: 5533).
  --anisette-port <port>  Host port for optional self-hosted Anisette (default: 6969).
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
  git clone --depth 1 --branch v2.7.1-patch.23 https://github.com/bitxeno/PlumeImpactor "${WORK}/plume"
  python3 apply-v4.py "${WORK}/plume"
  (cd "${WORK}/plume" && cargo build -p plumesign --release)

  echo "==> Installing into /Applications/atvloadly.app and ~/Library/LaunchAgents..."
  cp -n "${APP_BIN_DIR}/plumesign" "${APP_BIN_DIR}/plumesign.orig" 2>/dev/null || true
  cp "${WORK}/plume/target/release/plumesign" "${APP_BIN_DIR}/plumesign.real"
  cp "${WORK}/plumesign-wrapper" "${APP_BIN_DIR}/plumesign"
  mkdir -p "${HOME}/.local/bin" "${HOME}/Library/LaunchAgents"
  cp "${WORK}/appleseum-anisette" "${HOME}/.local/bin/appleseum-anisette"
  chmod +x "${APP_BIN_DIR}/plumesign" "${APP_BIN_DIR}/plumesign.real" "${HOME}/.local/bin/appleseum-anisette"

  BIND_HOST="127.0.0.1"
  [ "${SELFHOSTED}" = "true" ] && BIND_HOST="0.0.0.0"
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
  echo "Done (native macOS)!"
  echo "  1. Open atvloadly.app"
  echo "  2. Set Settings -> Anisette Server to: http://127.0.0.1:${ANI_PORT}"
  echo "  3. Clear old Anisette data for your account and log in."
  exit 0
fi

# Docker mode (Linux, OpenWrt, macOS Docker Desktop)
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
ANI_INTERNAL_URL="http://appleseum-anisette:6969"

case "${PLATFORM}" in
  openwrt)
    COMPOSE_FILE="docker-compose.openwrt.yml"
    ANI_INTERNAL_URL="http://127.0.0.1:${ANI_PORT}"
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
  echo "ATVLOADLY_PORT=${WEB_PORT}"
  echo "ANISETTE_HOST_PORT=${ANI_PORT}"
  if [ -n "${DATA_DIR}" ]; then
    echo "ATVLOADLY_DATA_DIR=${DATA_DIR}"
  else
    echo "ATVLOADLY_DATA_DIR=./data"
  fi
  if [ "${SELFHOSTED}" = "true" ]; then
    echo "ANISETTE_URL=${ANI_INTERNAL_URL}"
    echo "COMPOSE_PROFILES=selfhosted-anisette"
  else
    echo "ANISETTE_URL="
    echo "COMPOSE_PROFILES="
  fi
} > .env

echo "==> Platform: ${PLATFORM} (${COMPOSE_FILE})"
if [ "${SELFHOSTED}" = "true" ]; then
  echo "==> Building & starting atvloadly + dedicated self-hosted Appleseum Anisette v3 container..."
  ${COMPOSE} -f "${COMPOSE_FILE}" --profile selfhosted-anisette up -d --build --force-recreate
else
  echo "==> Building & starting single self-contained atvloadly container (embedded loopback Anisette)..."
  ${COMPOSE} -f "${COMPOSE_FILE}" up -d --build --remove-orphans --force-recreate
fi

if [ "${CLEAR_OLD_ANISETTE}" = "true" ]; then
  echo "==> Clearing old cached Anisette state..."
  docker exec atvloadly sh -c 'rm -rf /data/PlumeImpactor/anisette/*'
fi

HOST_IP="127.0.0.1"
if command -v hostname >/dev/null 2>&1; then
  TMP_IP="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  [ -n "${TMP_IP}" ] && HOST_IP="${TMP_IP}"
fi

echo ""
echo "Done!"
echo "  atvloadly Web UI: http://${HOST_IP}:${WEB_PORT}"
if [ "${SELFHOSTED}" = "true" ]; then
  echo "  Self-hosted Anisette v3 URL (LAN/other apps): http://${HOST_IP}:${ANI_PORT}"
  echo "  atvloadly Anisette URL: ${ANI_INTERNAL_URL} (auto-configured)"
else
  echo "  Anisette mode: embedded loopback inside atvloadly (http://127.0.0.1:6969, no extra port exposed)"
fi
echo ""
echo "Tip: After clicking Login in atvloadly, wait ~5-15s while the wrapper silently retries any initial -29004 responses."
