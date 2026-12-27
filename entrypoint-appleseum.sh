#!/bin/sh
set -e

PORT="${ANISETTE_PORT:-6969}"
EXTERNAL_URL="${ANISETTE_URL:-}"
EXPOSE="${EXPOSE_ANISETTE:-false}"

if [ -n "${EXTERNAL_URL}" ]; then
    # Use a separate self-hosted Appleseum Anisette container/URL (strip trailing slash)
    CLEAN_URL="${EXTERNAL_URL%/}"
    TARGET_ANISETTE_URL="${CLEAN_URL}"
    export PLUME_GSA_URL="${PLUME_GSA_URL:-${CLEAN_URL}/grandslam/GsService2}"
else
    # Run embedded Appleseum ADI + AuthKit GSA relay inside this container
    if [ "${EXPOSE}" = "true" ]; then
        BIND_ADDR="0.0.0.0:${PORT}"
    else
        BIND_ADDR="127.0.0.1:${PORT}"
    fi
    TARGET_ANISETTE_URL="http://127.0.0.1:${PORT}"
    export PLUME_GSA_URL="${PLUME_GSA_URL:-http://127.0.0.1:${PORT}/grandslam/GsService2}"

    LISTEN_ADDR="${BIND_ADDR}" /usr/local/bin/appleseum-anisette >/data/appleseum-adi.log 2>&1 &

    # Wait up to 2s until the local helper is listening
    PORT_HEX=$(printf '%04X' "${PORT}")
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        if [ -r /proc/net/tcp ] && grep -qi ":${PORT_HEX} 00000000:0000 0A" /proc/net/tcp; then
            break
        fi
        sleep 0.1
    done
fi

# Auto-configure atvloadly's Anisette URL
mkdir -p /data/PlumeImpactor
if [ "${FORCE_LOCAL_ANISETTE:-true}" = "true" ] || [ ! -f /data/PlumeImpactor/anisette.json ]; then
    printf '{\n  "url": "%s"\n}\n' "${TARGET_ANISETTE_URL}" > /data/PlumeImpactor/anisette.json
fi

exec /entrypoint.sh "$@"
