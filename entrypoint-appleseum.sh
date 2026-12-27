#!/bin/sh
set -e

PORT="${ANISETTE_PORT:-6969}"
export PLUME_GSA_URL="http://127.0.0.1:${PORT}/grandslam/GsService2"

# Start embedded pure-Go Appleseum ADI + AuthKit GSA relay strictly on loopback
LISTEN_ADDR="127.0.0.1:${PORT}" /usr/local/bin/appleseum-anisette >/data/appleseum-adi.log 2>&1 &

# Wait up to 2s until loopback port is listening
PORT_HEX=$(printf '%04X' "${PORT}")
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    if [ -r /proc/net/tcp ] && grep -qi "0100007F:${PORT_HEX}" /proc/net/tcp; then
        break
    fi
    sleep 0.1
done

# Point atvloadly at the embedded loopback Anisette server by default
mkdir -p /data/PlumeImpactor
if [ "${FORCE_LOCAL_ANISETTE:-true}" = "true" ] || [ ! -f /data/PlumeImpactor/anisette.json ]; then
    printf '{\n  "url": "http://127.0.0.1:%s"\n}\n' "${PORT}" > /data/PlumeImpactor/anisette.json
fi

exec /entrypoint.sh "$@"
