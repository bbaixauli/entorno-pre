#!/bin/sh
# Arranque de Prometheus: activa los ficheros de scrape opcionales antes de
# delegar en el binario oficial (los argumentos llegan de `command:`).
#   UPTIME_KUMA_API_KEY -> /tmp/scrape.d/uptime-kuma.yml + /tmp/uptime-kuma.key
set -eu

mkdir -p /tmp/scrape.d
rm -f /tmp/scrape.d/*.yml /tmp/uptime-kuma.key

if [ -n "${UPTIME_KUMA_API_KEY:-}" ]; then
  (umask 077; printf '%s' "$UPTIME_KUMA_API_KEY" > /tmp/uptime-kuma.key)
  cp /etc/prometheus/optional/uptime-kuma.yml /tmp/scrape.d/
  echo "prometheus: métricas de Uptime Kuma activadas"
fi
unset UPTIME_KUMA_API_KEY

exec /bin/prometheus "$@"
