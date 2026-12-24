#!/usr/bin/env bash
# ClamAV: arranque (descarga inicial de firmas) y detección de EICAR.
# Va aparte porque depende de database.clamav.net, que puede limitar las
# descargas desde los runners de CI.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$ROOT_DIR" || exit 1

step "ClamAV"
compose up -d clamav >/dev/null 2>&1
healthy() { [[ "$(docker inspect -f '{{.State.Health.Status}}' "$(compose ps -q clamav)")" == healthy ]]; }
check "clamav healthy (firmas descargadas)" retry 60 15 healthy

# Fichero de prueba EICAR (se genera en tiempo de ejecución para no versionarlo)
eicar="$(echo 'WDVPIVAlQEFQWzRcUFpYNTQoUF4pN0NDKTd9JEVJQ0FSLVNUQU5EQVJELUFOVElWSVJVUy1URVNULUZJTEUhJEgrSCo=' | base64 -d)"
check "clamd detecta EICAR" bash -c 'printf "%s" "$1" | docker compose exec -T clamav clamdscan --no-summary - | grep -q FOUND' _ "$eicar"
check "clamd acepta un fichero limpio" bash -c 'echo hola | docker compose exec -T clamav clamdscan --no-summary - | grep -q OK'
check "clamd por TCP desde infra-shared (PING)" bash -c \
  "docker compose exec -T grafana sh -c 'printf \"zPING\\0\" | nc -w 5 clamav 3310' | grep -q PONG"

step "ClamAV: métricas derivadas de los logs y sonda"
check "detección contabilizada (clamav_detections_total)" retry 12 10 \
  prom_ge 'sum(clamav_detections_total{compose_project="infra", service="clamav"})' 1
check "actualización de firmas contabilizada (clamav_freshclam_success_total)" retry 6 10 \
  prom_ge 'sum(clamav_freshclam_success_total)' 1
check "sonda TCP de clamd" retry 12 10 prom_ge 'probe_success{service="clamav"}' 1

summary
