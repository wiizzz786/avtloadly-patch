#!/bin/sh
# Cross-platform POSIX setup script for avtloadly-patch (originally bitxeno/atvloadly).
# Supports Linux, OpenWrt (ash), and macOS (sh/zsh). For Windows, use setup.ps1 in PowerShell.
#
# By default, starts the avtloadly-patch container (container name: atvloadly) with the
# self-hosted Appleseum Anisette v3 server auto-started and exposed on port 6969.
#
# Usage:
#   ./setup.sh                        # Auto-detect OS, start avtloadly-patch + Anisette (:6969) + auto-updates (6h)
#   ./setup.sh --no-auto-update       # Start without automatic periodic updates
#   ./setup.sh --private-anisette     # Keep Anisette private on loopback (not exposed on LAN)
#   ./setup.sh --data-dir /path/data  # Reuse an existing atvloadly data directory
#   ./setup.sh --native-mac           # Install native macOS binaries & patch /Applications/atvloadly.app
set -eu

EXPOSE_ANI=true
EXPOSE_SET=false
NATIVE_MAC=false
FORCE_BUILD=false
DATA_DIR=""
WEB_PORT="${ATVLOADLY_PORT:-5533}"
WEB_PORT_SET=false
ANI_PORT="${ANISETTE_HOST_PORT:-6969}"
ANI_PORT_SET=false
ANI_CONTAINER_PORT="${ANISETTE_PORT:-6969}"
CLEAR_OLD_ANISETTE=false
PLATFORM_OVERRIDE=""
DOCTOR=false
TEST_APPLE=false
AUTO_UPDATE=true
UPDATE_NOW=false

while [ $# -gt 0 ]; do
  case "$1" in
    --selfhosted-anisette)
      EXPOSE_ANI=true
      EXPOSE_SET=true
      shift
      ;;
    --private-anisette)
      EXPOSE_ANI=false
      EXPOSE_SET=true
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
      WEB_PORT_SET=true
      shift 2
      ;;
    --anisette-port)
      ANI_PORT="$2"
      ANI_CONTAINER_PORT="$2"
      ANI_PORT_SET=true
      shift 2
      ;;
    --reset-anisette)
      CLEAR_OLD_ANISETTE=true
      shift
      ;;
    --doctor)
      DOCTOR=true
      shift
      ;;
    --test-apple)
      TEST_APPLE=true
      DOCTOR=true
      shift
      ;;
    --auto-update)
      AUTO_UPDATE=true
      shift
      ;;
    --no-auto-update)
      AUTO_UPDATE=false
      shift
      ;;
    --update-now)
      UPDATE_NOW=true
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./setup.sh [options]

Supported platforms: Linux (x86_64/arm64), OpenWrt (ash), macOS (Intel/Apple Silicon).
For Windows, run: .\setup.ps1

By default, starts avtloadly-patch (:5533, container name: atvloadly),
auto-starts the local self-hosted Appleseum Anisette v3 server (:6969) inside
the container, and enables periodic auto-updates every 6 hours.
(Originally based on bitxeno/atvloadly.)

Options:
  --private-anisette      Keep Anisette bound to container loopback only (do not expose :6969 on LAN).
  --build                 Build Docker image locally from source instead of pulling prebuilt GHCR image.
  --platform <os>         Force platform: linux | openwrt | macos (auto-detected).
  --data-dir <path>       Reuse an existing atvloadly data directory (default: ./data).
  --port <port>           Host port for avtloadly-patch web UI (default: 5533).
  --anisette-port <port>  Host port for self-hosted Anisette v3 server (default: 6969).
  --reset-anisette        Clear cached /data/PlumeImpactor/anisette/* before login.
  --native-mac            Install native macOS binaries (prebuilt from GitHub Releases,
                          or built from source with Go & Rust), patch
                          /Applications/atvloadly.app, and install a 6-hour LaunchAgent
                          auto-updater (unless --no-auto-update is passed).
  --doctor                Run a self-test: Docker, Avahi/mDNS, ports, /health, live
                          rinfo, auto-updater status, and recent error logs. Exits 1 if
                          a required check fails. With --native-mac: checks native macOS
                          binaries, LaunchAgents, version, and Anisette /health.
  --test-apple            With --doctor: also run a live provisioning handshake against
                          Apple's servers (no Apple ID needed) via /v3/self_test.
  --auto-update           Enable automatic periodic updates every 6 hours (default).
  --no-auto-update        Disable automatic periodic updates (do not start Watchtower;
                          with --native-mac, remove the auto-update LaunchAgent).
  --update-now            Check for and apply updates immediately (with --native-mac,
                          runs ~/.local/bin/avtloadly-patch-updater right away).
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $1 (use --help)" >&2
      exit 1
      ;;
  esac
done

http_get() {
  TIMEOUT="${2:-3}"
  if command -v curl >/dev/null 2>&1; then
    curl -sfL --max-time "${TIMEOUT}" "$1"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO- -T "${TIMEOUT}" "$1"
  else
    return 1
  fi
}

fetch_latest_release_tag() {
  API_URL="${ATVLOADLY_PATCH_RELEASE_API:-https://api.github.com/repos/wiizzz786/avtloadly-patch/releases/latest}"
  if command -v curl >/dev/null 2>&1; then
    JSON="$(curl -fsSL --max-time 15 -H "Accept: application/vnd.github+json" -H "User-Agent: avtloadly-patch-setup" "${API_URL}" 2>/dev/null || true)"
  elif command -v wget >/dev/null 2>&1; then
    JSON="$(wget -qO- -T 15 "${API_URL}" 2>/dev/null || true)"
  else
    JSON=""
  fi
  [ -n "${JSON}" ] || return 0
  printf '%s' "${JSON}" | tr '{},' '\n\n\n' | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1
}

read_env_key() {
  [ -f .env ] || return 0
  awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); gsub(/^["'\'']|["'\'']$/, ""); print; exit }' .env 2>/dev/null || true
}

run_doctor() {
  FAIL=0
  ok()  { echo "  [ OK ] $1"; }
  bad() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }

  if [ -f .env ]; then
    if [ "${WEB_PORT_SET}" = "false" ]; then
      ENV_VAL="$(read_env_key ATVLOADLY_PORT)"
      [ -n "${ENV_VAL}" ] && WEB_PORT="${ENV_VAL}"
    fi
    if [ "${ANI_PORT_SET}" = "false" ]; then
      ENV_VAL="$(read_env_key ANISETTE_HOST_PORT)"
      [ -n "${ENV_VAL}" ] && ANI_PORT="${ENV_VAL}"
      ENV_VAL="$(read_env_key ANISETTE_PORT)"
      [ -n "${ENV_VAL}" ] && ANI_CONTAINER_PORT="${ENV_VAL}"
    fi
    if [ "${EXPOSE_SET}" = "false" ]; then
      ENV_VAL="$(read_env_key EXPOSE_ANISETTE)"
      [ -n "${ENV_VAL}" ] && EXPOSE_ANI="${ENV_VAL}"
    fi
  fi

  echo "==> avtloadly-patch self-test (--doctor)"

  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    ok "Docker engine is running"
  else
    bad "Docker engine is not reachable (install/start Docker first)"
  fi
  if command -v docker >/dev/null 2>&1 && (docker compose version >/dev/null 2>&1 || command -v docker-compose >/dev/null 2>&1); then
    ok "Docker Compose is available"
  else
    bad "Docker Compose is not available"
  fi

  case "${PLATFORM}" in
    linux|openwrt)
      if [ -S /var/run/avahi-daemon/socket ]; then
        ok "Avahi/mDNS socket found"
      else
        bad "Avahi/mDNS socket not found (Apple TV discovery will not work)"
      fi
      ;;
    macos)
      echo "  [SKIP] Avahi/mDNS is not used with Docker Desktop (add Apple TV by IP)"
      ;;
  esac

  if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' 2>/dev/null | grep -qx atvloadly; then
    ok "Container 'atvloadly' is running"
  else
    bad "Container 'atvloadly' is not running (run ./setup.sh)"
  fi

  if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' 2>/dev/null | grep -qx atvloadly-watchtower; then
    ok "Auto-updater (Watchtower) is running"
  else
    echo "  [INFO] Auto-updater (Watchtower) is not running (enable with ./setup.sh --auto-update)"
  fi

  if http_get "http://127.0.0.1:${WEB_PORT}/api/version" >/dev/null 2>&1; then
    ok "Web UI port ${WEB_PORT} answers /api/version"
  else
    bad "Web UI on port ${WEB_PORT} does not answer /api/version"
  fi

  EXTERNAL_ANI_URL="${ANISETTE_URL:-}"
  if [ -f .env ]; then
    ENV_VAL="$(read_env_key ANISETTE_URL)"
    if [ -n "${ENV_VAL}" ]; then
      EXTERNAL_ANI_URL="${ENV_VAL}"
    fi
  fi
  if [ -n "${EXTERNAL_ANI_URL}" ]; then
    HEALTH="$(http_get "${EXTERNAL_ANI_URL%/}/health" 2>/dev/null || true)"
    HEALTH_LABEL="Anisette /health (external URL: ${EXTERNAL_ANI_URL})"
  elif [ "${EXPOSE_ANI}" = "false" ]; then
    HEALTH="$(docker exec atvloadly sh -c "curl -sf http://127.0.0.1:${ANI_CONTAINER_PORT}/health 2>/dev/null || wget -qO- http://127.0.0.1:${ANI_CONTAINER_PORT}/health 2>/dev/null" 2>/dev/null || true)"
    HEALTH_LABEL="Anisette /health (private loopback :${ANI_CONTAINER_PORT})"
  else
    HEALTH="$(http_get "http://127.0.0.1:${ANI_PORT}/health" 2>/dev/null || true)"
    HEALTH_LABEL="Anisette /health on port ${ANI_PORT}"
  fi
  if [ -n "${HEALTH}" ]; then
    ok "${HEALTH_LABEL}: ${HEALTH}"
    RINFO="$(printf '%s' "${HEALTH}" | sed -n 's/.*"rinfo"[[:space:]]*:[[:space:]]*"\([0-9][0-9]*\)".*/\1/p')"
    if [ -n "${RINFO}" ]; then
      ok "Live rinfo: ${RINFO}"
    else
      bad "No live rinfo value in the /health response"
    fi
  else
    bad "${HEALTH_LABEL} does not answer"
  fi

  if [ "${TEST_APPLE}" = "true" ]; then
    if [ -n "${EXTERNAL_ANI_URL}" ]; then
      APPLE_RES="$(http_get "${EXTERNAL_ANI_URL%/}/v3/self_test" 20 2>/dev/null || true)"
    elif [ "${EXPOSE_ANI}" = "false" ]; then
      APPLE_RES="$(docker exec atvloadly sh -c "curl -sf --max-time 20 http://127.0.0.1:${ANI_CONTAINER_PORT}/v3/self_test 2>/dev/null || wget -qO- -T 20 http://127.0.0.1:${ANI_CONTAINER_PORT}/v3/self_test 2>/dev/null" 2>/dev/null || true)"
    else
      APPLE_RES="$(http_get "http://127.0.0.1:${ANI_PORT}/v3/self_test" 20 2>/dev/null || true)"
    fi
    if printf '%s' "${APPLE_RES}" | grep -q '"status"[[:space:]]*:[[:space:]]*"ok"'; then
      ok "Live Apple provisioning handshake succeeded: ${APPLE_RES}"
    else
      bad "Live Apple provisioning handshake failed (${APPLE_RES:-no response — update image or check internet/Apple reachability})"
    fi
  fi

  LOGS="$(docker exec atvloadly sh -c 'tail -n 200 /data/appleseum-adi.log 2>/dev/null' 2>/dev/null || true)"
  if [ -z "${LOGS}" ]; then
    LOGS="$(docker logs --tail 200 atvloadly 2>&1 || true)"
  fi
  ERRS="$(printf '%s\n' "${LOGS}" | grep -E -e '-29004' -e '-20209' -e '-22406' -e '-20970' -e '-36607' -e 'not retrying' -e 'exited \(code' | tail -n 5 || true)"
  if [ -n "${ERRS}" ]; then
    echo "  [WARN] Recent error log lines:"
    printf '%s\n' "${ERRS}" | sed 's/^/         /'
  else
    ok "No recent login or Anisette errors in the last 200 log lines"
  fi

  echo ""
  if [ "${FAIL}" -eq 0 ]; then
    echo "Self-test passed."
    exit 0
  fi
  echo "Self-test failed: ${FAIL} problem(s) found."
  exit 1
}

run_native_doctor() {
  FAIL=0
  ok()  { echo "  [ OK ] $1"; }
  bad() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }

  if [ -f .env ]; then
    if [ "${ANI_PORT_SET}" = "false" ]; then
      ENV_VAL="$(read_env_key ANISETTE_HOST_PORT)"
      [ -n "${ENV_VAL}" ] && ANI_PORT="${ENV_VAL}"
    fi
  fi

  echo "==> avtloadly-patch native macOS self-test (--doctor)"

  APP_BIN_DIR="/Applications/atvloadly.app/Contents/Resources/bin"
  for bin in "${APP_BIN_DIR}/plumesign" "${APP_BIN_DIR}/plumesign.real" "${HOME}/.local/bin/appleseum-anisette"; do
    if [ -x "${bin}" ]; then
      ok "Executable found: ${bin}"
    else
      bad "Missing executable: ${bin} (run ./setup.sh --native-mac)"
    fi
  done

  if launchctl list 2>/dev/null | grep -q com.appleseum.anisette; then
    ok "LaunchAgent com.appleseum.anisette is loaded"
  else
    bad "LaunchAgent com.appleseum.anisette is not loaded (run ./setup.sh --native-mac)"
  fi

  STATE_DIR="${HOME}/.local/share/avtloadly-patch"
  if [ -f "${STATE_DIR}/version" ]; then
    ok "Installed avtloadly-patch version: $(cat "${STATE_DIR}/version" 2>/dev/null)"
  else
    echo "  [INFO] Installed avtloadly-patch version: unknown (run ./setup.sh --native-mac)"
  fi

  if launchctl list 2>/dev/null | grep -q com.appleseum.autoupdate; then
    ok "Auto-updater LaunchAgent com.appleseum.autoupdate is loaded"
  else
    echo "  [INFO] Auto-updater LaunchAgent com.appleseum.autoupdate is not loaded (enable with ./setup.sh --native-mac)"
  fi

  HEALTH="$(http_get "http://127.0.0.1:${ANI_PORT}/health" 2>/dev/null || true)"
  if [ -n "${HEALTH}" ]; then
    ok "Anisette /health on port ${ANI_PORT}: ${HEALTH}"
    RINFO="$(printf '%s' "${HEALTH}" | sed -n 's/.*"rinfo"[[:space:]]*:[[:space:]]*"\([0-9][0-9]*\)".*/\1/p')"
    if [ -n "${RINFO}" ]; then
      ok "Live rinfo: ${RINFO}"
    else
      bad "No live rinfo value in the /health response"
    fi
  else
    bad "Anisette /health on port ${ANI_PORT} does not answer"
  fi

  if [ "${TEST_APPLE}" = "true" ]; then
    APPLE_RES="$(http_get "http://127.0.0.1:${ANI_PORT}/v3/self_test" 20 2>/dev/null || true)"
    if printf '%s' "${APPLE_RES}" | grep -q '"status"[[:space:]]*:[[:space:]]*"ok"'; then
      ok "Live Apple provisioning handshake succeeded: ${APPLE_RES}"
    else
      bad "Live Apple provisioning handshake failed (${APPLE_RES:-no response})"
    fi
  fi

  echo ""
  if [ "${FAIL}" -eq 0 ]; then
    echo "Self-test passed."
    exit 0
  fi
  echo "Self-test failed: ${FAIL} problem(s) found."
  exit 1
}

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
  if [ "${DOCTOR}" = "true" ]; then
    run_native_doctor
  fi
  if [ "${UPDATE_NOW}" = "true" ] && [ -x "${HOME}/.local/bin/avtloadly-patch-updater" ]; then
    echo "==> Running native macOS auto-updater now..."
    "${HOME}/.local/bin/avtloadly-patch-updater"
    exit $?
  fi
  APP_BIN_DIR="/Applications/atvloadly.app/Contents/Resources/bin"
  if [ ! -f "${APP_BIN_DIR}/plumesign" ]; then
    echo "Error: /Applications/atvloadly.app not found. Install it first (brew install --cask bitxeno/tap/atvloadly)." >&2
    exit 1
  fi
  WORK="$(mktemp -d)"
  trap 'rm -rf "${WORK}"' EXIT
  OUT="${WORK}/out"
  mkdir -p "${OUT}"

  # Prebuilt binaries from GitHub Releases (no Go or Rust needed).
  ARCH_NAME="intel"
  [ "$(uname -m)" = "arm64" ] && ARCH_NAME="arm64"
  RELEASE_BASE="${ATVLOADLY_PATCH_RELEASE_URL:-https://github.com/wiizzz786/avtloadly-patch/releases/latest/download}"
  INSTALLED_VERSION=""
  if command -v curl >/dev/null 2>&1; then
    EFFECTIVE_URL="$(curl -fsSL --max-time 120 -w '%{url_effective}' "${RELEASE_BASE}/native-macos-${ARCH_NAME}.tar.gz" -o "${WORK}/prebuilt.tar.gz" 2>/dev/null || true)"
    if [ -f "${WORK}/prebuilt.tar.gz" ] && [ -s "${WORK}/prebuilt.tar.gz" ]; then
      mkdir -p "${WORK}/prebuilt"
      if tar -xzf "${WORK}/prebuilt.tar.gz" -C "${WORK}/prebuilt" 2>/dev/null && \
         [ -f "${WORK}/prebuilt/appleseum-anisette" ] && \
         [ -f "${WORK}/prebuilt/plumesign" ] && \
         [ -f "${WORK}/prebuilt/plumesign.real" ]; then
        cp "${WORK}/prebuilt/appleseum-anisette" "${WORK}/prebuilt/plumesign" "${WORK}/prebuilt/plumesign.real" "${OUT}/"
        INSTALLED_VERSION="$(fetch_latest_release_tag)"
        if [ -z "${INSTALLED_VERSION}" ] && [ -n "${EFFECTIVE_URL}" ]; then
          INSTALLED_VERSION="$(printf '%s' "${EFFECTIVE_URL}" | sed -n 's#.*/releases/download/\([^/]*\)/.*#\1#p')"
        fi
        [ -z "${INSTALLED_VERSION}" ] && INSTALLED_VERSION="unknown"
        echo "==> Using prebuilt macOS (${ARCH_NAME}) binaries from GitHub Releases (${INSTALLED_VERSION})."
      fi
    fi
  fi

  if [ ! -f "${OUT}/plumesign.real" ]; then
    for tool in git go cargo python3; do
      command -v "${tool}" >/dev/null 2>&1 || { echo "Error: '${tool}' is required when prebuilt binaries are unavailable." >&2; exit 1; }
    done
    echo "==> Prebuilt binaries unavailable — building from source (Go + Rust)..."
    git init "${WORK}/appleseum" >/dev/null
    git -C "${WORK}/appleseum" remote add origin https://github.com/hyperion-cs/appleseum.git
    git -C "${WORK}/appleseum" fetch --depth 1 origin c5d2c8456046107ef96c3994c0e83f667aa6f47c
    git -C "${WORK}/appleseum" checkout --detach FETCH_HEAD >/dev/null
    mkdir -p "${WORK}/appleseum/applekit/cmd/anisette-v3" "${WORK}/appleseum/applekit/cmd/plumesign-wrapper"
    cp appleseum-anisette/main.go "${WORK}/appleseum/applekit/cmd/anisette-v3/main.go"
    cp plumesign-wrapper/main.go "${WORK}/appleseum/applekit/cmd/plumesign-wrapper/main.go"
    (cd "${WORK}/appleseum/applekit" && \
      CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "${OUT}/appleseum-anisette" ./cmd/anisette-v3 && \
      CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "${OUT}/plumesign" ./cmd/plumesign-wrapper)

    git clone --depth 1 --branch v2.7.1-patch.24 https://github.com/bitxeno/PlumeImpactor "${WORK}/plume"
    python3 apply-v4.py "${WORK}/plume"
    (cd "${WORK}/plume" && cargo build -p plumesign --release)
    cp "${WORK}/plume/target/release/plumesign" "${OUT}/plumesign.real"
    INSTALLED_VERSION="source"
  fi

  echo "==> Installing into /Applications/atvloadly.app and ~/Library/LaunchAgents..."
  cp -n "${APP_BIN_DIR}/plumesign" "${APP_BIN_DIR}/plumesign.orig" 2>/dev/null || true
  cp "${OUT}/plumesign.real" "${APP_BIN_DIR}/plumesign.real"
  cp "${OUT}/plumesign" "${APP_BIN_DIR}/plumesign"
  mkdir -p "${HOME}/.local/bin" "${HOME}/Library/LaunchAgents"
  cp "${OUT}/appleseum-anisette" "${HOME}/.local/bin/appleseum-anisette"
  chmod +x "${APP_BIN_DIR}/plumesign" "${APP_BIN_DIR}/plumesign.real" "${HOME}/.local/bin/appleseum-anisette"
  # Strip quarantine flags and ad-hoc sign binaries so Apple Silicon AMFI allows execution.
  xattr -d com.apple.quarantine "${APP_BIN_DIR}/plumesign" "${APP_BIN_DIR}/plumesign.real" "${HOME}/.local/bin/appleseum-anisette" 2>/dev/null || true
  if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - "${APP_BIN_DIR}/plumesign" "${APP_BIN_DIR}/plumesign.real" "${HOME}/.local/bin/appleseum-anisette"
  fi

  STATE_DIR="${HOME}/.local/share/avtloadly-patch"
  CACHE_DIR="${STATE_DIR}/cache"
  mkdir -p "${CACHE_DIR}"
  printf '%s\n' "${INSTALLED_VERSION}" > "${STATE_DIR}/version"
  shasum -a 256 "${APP_BIN_DIR}/plumesign" | awk '{print $1}' > "${STATE_DIR}/plumesign.sha256"
  cp "${OUT}/appleseum-anisette" "${OUT}/plumesign" "${OUT}/plumesign.real" "${CACHE_DIR}/"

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

  UPDATER_BIN="${HOME}/.local/bin/avtloadly-patch-updater"
  UPDATER_PLIST="${HOME}/Library/LaunchAgents/com.appleseum.autoupdate.plist"
  UPDATER_LOG="${HOME}/Library/Logs/avtloadly-patch-updater.log"
  if [ "${AUTO_UPDATE}" = "true" ]; then
    mkdir -p "${HOME}/Library/Logs"
    cat > "${UPDATER_BIN}" <<'UPDATER_EOF'
#!/bin/sh
# Periodic auto-updater for native macOS avtloadly-patch installations.
set -eu

PATH="/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"
export PATH

APP_BIN_DIR="/Applications/atvloadly.app/Contents/Resources/bin"
STATE_DIR="${HOME}/.local/share/avtloadly-patch"
CACHE_DIR="${STATE_DIR}/cache"
VERSION_FILE="${STATE_DIR}/version"
SHA_FILE="${STATE_DIR}/plumesign.sha256"
LOCAL_BIN="${HOME}/.local/bin"
ANISETTE_PLIST="${HOME}/Library/LaunchAgents/com.appleseum.anisette.plist"
LOG_FILE="${HOME}/Library/Logs/avtloadly-patch-updater.log"
API_URL="${ATVLOADLY_PATCH_RELEASE_API:-https://api.github.com/repos/wiizzz786/avtloadly-patch/releases/latest}"
RELEASE_DL_BASE="${ATVLOADLY_PATCH_RELEASE_DL_BASE:-https://github.com/wiizzz786/avtloadly-patch/releases/download}"

mkdir -p "${HOME}/Library/Logs" "${STATE_DIR}" "${CACHE_DIR}" "${LOCAL_BIN}"

# Keep updater log bounded to 256 KiB (truncate in place so launchd fd stays valid).
if [ -f "${LOG_FILE}" ]; then
  LOG_SIZE="$(wc -c < "${LOG_FILE}" 2>/dev/null | tr -d '[:space:]' || echo 0)"
  if [ "${LOG_SIZE:-0}" -gt 262144 ] 2>/dev/null; then
    if tail -c 131072 "${LOG_FILE}" > "${LOG_FILE}.tmp" 2>/dev/null; then
      cat "${LOG_FILE}.tmp" > "${LOG_FILE}" 2>/dev/null || true
      rm -f "${LOG_FILE}.tmp"
    fi
  fi
fi

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1"
}

install_app_bins() {
  SRC_DIR="$1"
  REPATCH_ORIG="$2"
  [ -d "${APP_BIN_DIR}" ] || return 0
  if [ ! -w "${APP_BIN_DIR}" ]; then
    log "Warning: ${APP_BIN_DIR} is not writable; skipping app binary update."
    return 1
  fi
  if [ "${REPATCH_ORIG}" = "true" ] && [ -f "${APP_BIN_DIR}/plumesign" ]; then
    cp -f "${APP_BIN_DIR}/plumesign" "${APP_BIN_DIR}/plumesign.orig" 2>/dev/null || true
  elif [ ! -f "${APP_BIN_DIR}/plumesign.orig" ] && [ -f "${APP_BIN_DIR}/plumesign" ]; then
    cp -n "${APP_BIN_DIR}/plumesign" "${APP_BIN_DIR}/plumesign.orig" 2>/dev/null || true
  fi
  cp -f "${SRC_DIR}/plumesign.real" "${APP_BIN_DIR}/plumesign.real.new"
  cp -f "${SRC_DIR}/plumesign" "${APP_BIN_DIR}/plumesign.new"
  chmod +x "${APP_BIN_DIR}/plumesign.real.new" "${APP_BIN_DIR}/plumesign.new"
  xattr -d com.apple.quarantine "${APP_BIN_DIR}/plumesign.real.new" "${APP_BIN_DIR}/plumesign.new" 2>/dev/null || true
  if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - "${APP_BIN_DIR}/plumesign.real.new" "${APP_BIN_DIR}/plumesign.new" >/dev/null 2>&1 || true
  fi
  mv -f "${APP_BIN_DIR}/plumesign.real.new" "${APP_BIN_DIR}/plumesign.real"
  mv -f "${APP_BIN_DIR}/plumesign.new" "${APP_BIN_DIR}/plumesign"
  shasum -a 256 "${APP_BIN_DIR}/plumesign" | awk '{print $1}' > "${SHA_FILE}"
  return 0
}

INSTALLED_VERSION=""
if [ -f "${VERSION_FILE}" ]; then
  INSTALLED_VERSION="$(cat "${VERSION_FILE}" 2>/dev/null | tr -d '\r\n')"
fi

NEEDS_REPATCH=false
if [ -f "${APP_BIN_DIR}/plumesign" ] && [ -f "${SHA_FILE}" ]; then
  EXPECTED_SHA="$(cat "${SHA_FILE}" 2>/dev/null | tr -d '[:space:]')"
  ACTUAL_SHA="$(shasum -a 256 "${APP_BIN_DIR}/plumesign" 2>/dev/null | awk '{print $1}')"
  if [ -n "${EXPECTED_SHA}" ] && [ -n "${ACTUAL_SHA}" ] && [ "${ACTUAL_SHA}" != "${EXPECTED_SHA}" ]; then
    NEEDS_REPATCH=true
    log "Detected upstream atvloadly.app update (plumesign checksum changed)."
  fi
fi

LATEST_TAG=""
if command -v curl >/dev/null 2>&1; then
  RELEASE_JSON="$(curl -fsSL --max-time 20 -H "Accept: application/vnd.github+json" -H "User-Agent: avtloadly-patch-updater" "${API_URL}" 2>/dev/null || true)"
  if [ -n "${RELEASE_JSON}" ]; then
    LATEST_TAG="$(printf '%s' "${RELEASE_JSON}" | tr '{},' '\n\n\n' | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
  fi
fi

if [ -z "${LATEST_TAG}" ]; then
  if [ "${NEEDS_REPATCH}" = "true" ] && [ -f "${CACHE_DIR}/plumesign" ] && [ -f "${CACHE_DIR}/plumesign.real" ]; then
    log "GitHub API unreachable; re-patching atvloadly.app from local cache."
    install_app_bins "${CACHE_DIR}" "true" || true
  else
    log "Unable to check latest release (network error or rate limit); will retry next interval."
  fi
  exit 0
fi

NEEDS_UPDATE=false
if [ "${FORCE_UPDATE:-0}" = "1" ]; then
  NEEDS_UPDATE=true
elif [ "${LATEST_TAG}" != "${INSTALLED_VERSION}" ]; then
  NEEDS_UPDATE=true
fi

if [ "${NEEDS_UPDATE}" = "false" ] && [ "${NEEDS_REPATCH}" = "false" ]; then
  log "Up to date (${INSTALLED_VERSION})."
  exit 0
fi

if [ "${NEEDS_UPDATE}" = "false" ] && [ "${NEEDS_REPATCH}" = "true" ] && [ -f "${CACHE_DIR}/plumesign" ] && [ -f "${CACHE_DIR}/plumesign.real" ]; then
  if install_app_bins "${CACHE_DIR}" "true"; then
    log "Re-patched /Applications/atvloadly.app from cache (${INSTALLED_VERSION})."
  fi
  exit 0
fi

ARCH_NAME="intel"
[ "$(uname -m)" = "arm64" ] && ARCH_NAME="arm64"
TARBALL_URL="${RELEASE_DL_BASE}/${LATEST_TAG}/native-macos-${ARCH_NAME}.tar.gz"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

log "Downloading ${LATEST_TAG} (${ARCH_NAME})..."
if ! curl -fsSL --max-time 120 -H "User-Agent: avtloadly-patch-updater" "${TARBALL_URL}" -o "${WORK}/prebuilt.tar.gz" 2>/dev/null; then
  if [ "${NEEDS_REPATCH}" = "true" ] && [ -f "${CACHE_DIR}/plumesign" ] && [ -f "${CACHE_DIR}/plumesign.real" ]; then
    log "Download failed; re-patching atvloadly.app from local cache."
    install_app_bins "${CACHE_DIR}" "true" || true
  else
    log "Download failed for ${TARBALL_URL}; will retry next interval."
  fi
  exit 0
fi

mkdir -p "${WORK}/extract"
if ! tar -xzf "${WORK}/prebuilt.tar.gz" -C "${WORK}/extract" 2>/dev/null; then
  log "Failed to extract archive for ${LATEST_TAG}; will retry next interval."
  exit 0
fi

if [ ! -f "${WORK}/extract/appleseum-anisette" ] || [ ! -f "${WORK}/extract/plumesign" ] || [ ! -f "${WORK}/extract/plumesign.real" ]; then
  log "Archive for ${LATEST_TAG} is missing required binaries; aborting update."
  exit 0
fi

cp -f "${WORK}/extract/appleseum-anisette" "${WORK}/extract/plumesign" "${WORK}/extract/plumesign.real" "${CACHE_DIR}/"

install_app_bins "${WORK}/extract" "${NEEDS_REPATCH}" || true

cp -f "${WORK}/extract/appleseum-anisette" "${LOCAL_BIN}/appleseum-anisette.new"
chmod +x "${LOCAL_BIN}/appleseum-anisette.new"
xattr -d com.apple.quarantine "${LOCAL_BIN}/appleseum-anisette.new" 2>/dev/null || true
if command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - "${LOCAL_BIN}/appleseum-anisette.new" >/dev/null 2>&1 || true
fi
mv -f "${LOCAL_BIN}/appleseum-anisette.new" "${LOCAL_BIN}/appleseum-anisette"

printf '%s\n' "${LATEST_TAG}" > "${VERSION_FILE}"

if [ -f "${ANISETTE_PLIST}" ]; then
  launchctl unload "${ANISETTE_PLIST}" 2>/dev/null || true
  launchctl load "${ANISETTE_PLIST}" 2>/dev/null || true
fi

log "Updated avtloadly-patch to ${LATEST_TAG} and restarted com.appleseum.anisette."
UPDATER_EOF
    chmod +x "${UPDATER_BIN}"
    cat > "${UPDATER_PLIST}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.appleseum.autoupdate</string>
  <key>ProgramArguments</key><array><string>${UPDATER_BIN}</string></array>
  <key>StartInterval</key><integer>21600</integer>
  <key>RunAtLoad</key><false/>
  <key>StandardOutPath</key><string>${UPDATER_LOG}</string>
  <key>StandardErrorPath</key><string>${UPDATER_LOG}</string>
</dict></plist>
EOF
    launchctl unload "${UPDATER_PLIST}" 2>/dev/null || true
    launchctl load "${UPDATER_PLIST}"
  else
    if [ -f "${UPDATER_PLIST}" ]; then
      launchctl unload "${UPDATER_PLIST}" 2>/dev/null || true
      rm -f "${UPDATER_PLIST}"
    fi
  fi

  echo ""
  echo "=================================================================="
  echo "  Done (native macOS)!"
  echo "  Installed version: ${INSTALLED_VERSION}"
  echo "  Use this Anisette URL in atvloadly.app: http://127.0.0.1:${ANI_PORT}"
  if [ "${EXPOSE_ANI}" = "true" ]; then
    echo "  LAN Anisette URL (SideStore/other apps): http://${HOST_IP}:${ANI_PORT}"
  fi
  if [ "${AUTO_UPDATE}" = "true" ]; then
    echo "  Auto-updates: Enabled (every 6h via LaunchAgent; opt out: --no-auto-update)"
  else
    echo "  Auto-updates: Disabled (enable with ./setup.sh --native-mac)"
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

if [ "${DOCTOR}" = "true" ]; then
  run_doctor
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

MANAGED_KEYS="COMPOSE_FILE HOST_IP ATVLOADLY_PORT ANISETTE_PORT ANISETTE_HOST_PORT EXPOSE_ANISETTE ATVLOADLY_DATA_DIR"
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
  if [ -n "${AUTO_UPDATE_SCHEDULE:-}" ]; then
    echo "AUTO_UPDATE_SCHEDULE=\"${AUTO_UPDATE_SCHEDULE}\""
  fi
} > .env.new
if [ -n "${AUTO_UPDATE_SCHEDULE:-}" ]; then
  MANAGED_KEYS="${MANAGED_KEYS} AUTO_UPDATE_SCHEDULE"
fi
if [ -f .env ]; then
  # Keep extra keys the user added (ANISETTE_URL, PLUMESIGN_MAX_RETRIES, AUTO_UPDATE_SCHEDULE, ...).
  awk -v keylist="${MANAGED_KEYS}" '
    BEGIN { n = split(keylist, keys, " "); for (i = 1; i <= n; i++) managed[keys[i]] = 1 }
    /^[[:space:]]*#/ { print; next }
    /^[[:space:]]*$/ { next }
    {
      key = $0
      sub(/=.*/, "", key)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
      if (!(key in managed)) print
    }
  ' .env >> .env.new
fi
mv .env.new .env

echo "==> Platform: ${PLATFORM} (${COMPOSE_FILE})"
EFFECTIVE_AUTO_UPDATE="${AUTO_UPDATE}"
if [ "${EFFECTIVE_AUTO_UPDATE}" = "true" ]; then
  case "${PLATFORM}" in
    linux|openwrt)
      if [ ! -S /var/run/docker.sock ]; then
        echo "Warning: /var/run/docker.sock not found — skipping Watchtower auto-updater."
        EFFECTIVE_AUTO_UPDATE=false
      fi
      ;;
  esac
fi

PROFILE_ARGS=""
if [ "${EFFECTIVE_AUTO_UPDATE}" = "true" ]; then
  PROFILE_ARGS="--profile auto-update"
  echo "==> Auto-updates enabled (Watchtower label-scoped check every 6 hours)."
elif [ "${AUTO_UPDATE}" = "false" ]; then
  echo "==> Auto-updates disabled (--no-auto-update)."
  ${COMPOSE} -f "${COMPOSE_FILE}" --profile auto-update rm -sf watchtower >/dev/null 2>&1 || true
fi
if [ "${FORCE_BUILD}" = "true" ]; then
  echo "==> Building & starting avtloadly-patch + local Appleseum Anisette v3 server from source..."
  ${COMPOSE} -f "${COMPOSE_FILE}" ${PROFILE_ARGS} up -d --build --remove-orphans --force-recreate
else
  echo "==> Pulling prebuilt multi-arch image (falling back to local build if unavailable)..."
  if ${COMPOSE} -f "${COMPOSE_FILE}" ${PROFILE_ARGS} pull atvloadly; then
    if [ "${EFFECTIVE_AUTO_UPDATE}" = "true" ]; then
      ${COMPOSE} -f "${COMPOSE_FILE}" ${PROFILE_ARGS} pull watchtower || true
    fi
    ${COMPOSE} -f "${COMPOSE_FILE}" ${PROFILE_ARGS} up -d --no-build --remove-orphans --force-recreate
  else
    echo "==> Prebuilt image unavailable — building locally from source..."
    ${COMPOSE} -f "${COMPOSE_FILE}" ${PROFILE_ARGS} up -d --build --remove-orphans --force-recreate
  fi
fi

if [ "${CLEAR_OLD_ANISETTE}" = "true" ]; then
  echo "==> Clearing old cached Anisette state..."
  docker exec atvloadly sh -c 'rm -rf /data/PlumeImpactor/anisette/*'
fi

echo ""
echo "=================================================================="
echo "  avtloadly-patch + Appleseum Anisette v3 is running!"
echo "  (Originally based on bitxeno/atvloadly)"
echo "  avtloadly-patch Web UI: http://${HOST_IP}:${WEB_PORT}"
if [ "${EXPOSE_ANI}" = "true" ]; then
  echo "  Use this Anisette URL:  http://${HOST_IP}:${ANI_PORT}"
  echo "  (Inside container, auto-set to: http://127.0.0.1:${ANI_PORT})"
else
  echo "  Anisette (private):     http://127.0.0.1:${ANI_PORT} (loopback only)"
fi
if [ "${EFFECTIVE_AUTO_UPDATE}" = "true" ]; then
  echo "  Auto-updates:           Enabled (every 6h via Watchtower; opt out: --no-auto-update)"
else
  echo "  Auto-updates:           Disabled (enable with ./setup.sh --auto-update)"
fi
echo "=================================================================="
echo "Tip: After clicking Login in avtloadly-patch, wait ~5-15s while the wrapper silently retries any initial -29004 responses."
