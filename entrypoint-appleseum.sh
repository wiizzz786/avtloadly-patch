#!/bin/sh
set -e

PORT="${ANISETTE_PORT:-6969}"
WEB_PORT="${ATVLOADLY_PORT:-5533}"
HOST_PORT="${ANISETTE_HOST_PORT:-${PORT}}"
DISPLAY_HOST="${HOST_IP:-<your-server-ip>}"
EXTERNAL_URL="${ANISETTE_URL:-}"
EXPOSE="${EXPOSE_ANISETTE:-true}"

mkdir -p /data/PlumeImpactor

# Keep /data/appleseum-adi.log bounded (trim to last 500 lines if > 1 MB).
# Rewrite in place so running loggers keep writing to the same file.
LOG_FILE="/data/appleseum-adi.log"
trim_log() {
    if [ -f "${LOG_FILE}" ] && [ "$(wc -c < "${LOG_FILE}" 2>/dev/null || echo 0)" -gt 1048576 ]; then
        if tail -n 500 "${LOG_FILE}" > "${LOG_FILE}.tmp" 2>/dev/null; then
            cat "${LOG_FILE}.tmp" > "${LOG_FILE}" || true
        fi
        rm -f "${LOG_FILE}.tmp"
    fi
}
trim_log
(
    while true; do
        sleep 3600
        trim_log
    done
) &

if [ -n "${EXTERNAL_URL}" ]; then
    CLEAN_URL="${EXTERNAL_URL%/}"
    TARGET_ANISETTE_URL="${CLEAN_URL}"
    export PLUME_GSA_URL="${PLUME_GSA_URL:-${CLEAN_URL}/grandslam/GsService2}"
else
    if [ "${EXPOSE}" = "true" ]; then
        BIND_ADDR="0.0.0.0:${PORT}"
    else
        BIND_ADDR="127.0.0.1:${PORT}"
    fi
    TARGET_ANISETTE_URL="http://127.0.0.1:${PORT}"
    export PLUME_GSA_URL="${PLUME_GSA_URL:-http://127.0.0.1:${PORT}/grandslam/GsService2}"

    # Watchdog: restart appleseum-anisette if it exits, with backoff (1s -> 30s)
    # so a port conflict cannot spin CPU or fill disk. Resets to 1s after 10s uptime.
    (
        set +e
        BACKOFF=1
        while true; do
            START_TS="$(date +%s)"
            LISTEN_ADDR="${BIND_ADDR}" /usr/local/bin/appleseum-anisette >>"${LOG_FILE}" 2>&1
            RC=$?
            END_TS="$(date +%s)"
            UPTIME=$((END_TS - START_TS))
            if [ "${UPTIME}" -ge 10 ]; then
                BACKOFF=1
            fi
            echo "$(date -u '+%Y/%m/%d %H:%M:%S') entrypoint: appleseum-anisette exited (code ${RC}, uptime ${UPTIME}s); restarting in ${BACKOFF}s" >>"${LOG_FILE}"
            sleep "${BACKOFF}"
            if [ "${UPTIME}" -lt 10 ]; then
                BACKOFF=$((BACKOFF * 2))
                [ "${BACKOFF}" -gt 30 ] && BACKOFF=30
            fi
        done
    ) &

    # Wait up to 3s until embedded Anisette server responds on /health
    READY=0
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
        if command -v curl >/dev/null 2>&1; then
            if curl -sf "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
                READY=1
                break
            fi
        elif [ -r /proc/net/tcp ]; then
            PORT_HEX=$(printf '%04X' "${PORT}")
            # Accept 0.0.0.0 (EXPOSE_ANISETTE=true) and 127.0.0.1 (private).
            if grep -qi ":${PORT_HEX} 00000000:0000 0A" /proc/net/tcp || grep -qi ":${PORT_HEX} 0100007F:[0-9A-F]* 0A" /proc/net/tcp; then
                READY=1
                break
            fi
        fi
        sleep 0.1
    done
    if [ "${READY}" != "1" ]; then
        echo "WARNING: embedded appleseum-anisette did not become ready on ${BIND_ADDR} (watchdog keeps restarting it; check ${LOG_FILE})" >&2
    fi
fi

# Auto-configure avtloadly-patch's Anisette URL
if [ "${FORCE_LOCAL_ANISETTE:-true}" = "true" ] || [ ! -f /data/PlumeImpactor/anisette.json ]; then
    printf '{\n  "url": "%s"\n}\n' "${TARGET_ANISETTE_URL}" > /data/PlumeImpactor/anisette.json
fi

echo "=================================================================="
echo "  avtloadly-patch + Appleseum Anisette v3 started!"
echo "  (Originally based on bitxeno/atvloadly)"
echo "  avtloadly-patch Web UI: http://${DISPLAY_HOST}:${WEB_PORT}"
if [ -n "${EXTERNAL_URL}" ]; then
    echo "  Use this Anisette URL:  ${TARGET_ANISETTE_URL}"
elif [ "${EXPOSE}" = "true" ]; then
    echo "  Use this Anisette URL:  http://${DISPLAY_HOST}:${HOST_PORT}"
    echo "  (Inside container, auto-set to: http://127.0.0.1:${PORT})"
else
    echo "  Anisette (private):     http://127.0.0.1:${PORT} (loopback only)"
fi
echo "=================================================================="

exec /entrypoint.sh "$@"
