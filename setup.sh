#!/usr/bin/env bash
# Interactive / one-command setup for atvloadly-appleseum-patch.
#
# Usage:
#   ./setup.sh                        # Default: single self-contained container (loopback Anisette)
#   ./setup.sh --selfhosted-anisette  # Optional: also launch a dedicated self-hosted Anisette v3 container on :6969
#   ./setup.sh --data-dir /path/data  # Reuse an existing atvloadly ./data directory
set -euo pipefail

SELFHOSTED=false
DATA_DIR=""
WEB_PORT="${ATVLOADLY_PORT:-5533}"
ANI_PORT="${ANISETTE_HOST_PORT:-6969}"
CLEAR_OLD_ANISETTE=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --selfhosted-anisette)
      SELFHOSTED=true
      shift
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

Options:
  --selfhosted-anisette   Also start a dedicated self-hosted Appleseum Anisette v3
                          Docker container exposed on port 6969 (http://<ip>:6969)
                          and auto-configure atvloadly to use it.
  --data-dir <path>       Use an existing atvloadly data directory (default: ./data).
  --port <port>           Host port for atvloadly web UI (default: 5533).
  --anisette-port <port>  Host port for optional self-hosted Anisette (default: 6969).
  --reset-anisette        Clear cached /data/PlumeImpactor/anisette/* before login.
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $1 (use --help)" >&2
      exit 1
      ;;
  esac
done

command -v docker >/dev/null 2>&1 || { echo "Error: docker is not installed." >&2; exit 1; }
docker compose version >/dev/null 2>&1 || { echo "Error: docker compose plugin is required." >&2; exit 1; }

if [[ ! -S /var/run/avahi-daemon/socket ]]; then
  echo "Warning: /var/run/avahi-daemon/socket not found. Install & start avahi-daemon on the host for Apple TV discovery:"
  echo "  sudo apt-get update && sudo apt-get install -y avahi-daemon && sudo systemctl enable --now avahi-daemon"
fi

# Write .env so future `docker compose up -d` commands remember your choices
{
  echo "ATVLOADLY_PORT=${WEB_PORT}"
  echo "ANISETTE_HOST_PORT=${ANI_PORT}"
  if [[ -n "${DATA_DIR}" ]]; then
    echo "ATVLOADLY_DATA_DIR=${DATA_DIR}"
  else
    echo "ATVLOADLY_DATA_DIR=./data"
  fi
  if [[ "${SELFHOSTED}" == "true" ]]; then
    echo "ANISETTE_URL=http://appleseum-anisette:6969"
    echo "COMPOSE_PROFILES=selfhosted-anisette"
  else
    echo "ANISETTE_URL="
    echo "COMPOSE_PROFILES="
  fi
} > .env

if [[ "${SELFHOSTED}" == "true" ]]; then
  echo "==> Building & starting atvloadly + dedicated self-hosted Appleseum Anisette v3 container..."
  docker compose --profile selfhosted-anisette up -d --build --force-recreate
else
  echo "==> Building & starting single self-contained atvloadly container (embedded loopback Anisette)..."
  docker compose up -d --build --remove-orphans --force-recreate
fi

if [[ "${CLEAR_OLD_ANISETTE}" == "true" ]]; then
  echo "==> Clearing old cached Anisette state..."
  docker exec atvloadly sh -c 'rm -rf /data/PlumeImpactor/anisette/*'
fi

HOST_IP=$(hostname -I 2>/dev/null | awk '{print $1}' || echo "127.0.0.1")
echo ""
echo "Done!"
echo "  atvloadly Web UI: http://${HOST_IP}:${WEB_PORT}"
if [[ "${SELFHOSTED}" == "true" ]]; then
  echo "  Self-hosted Anisette v3 URL (LAN/other apps): http://${HOST_IP}:${ANI_PORT}"
  echo "  atvloadly internal Anisette URL: http://appleseum-anisette:6969 (auto-configured)"
else
  echo "  Anisette mode: embedded loopback inside atvloadly (http://127.0.0.1:6969, no extra port exposed)"
fi
echo ""
echo "Tip: After clicking Login in atvloadly, wait ~5-15s while the wrapper silently retries any initial -29004 responses."
