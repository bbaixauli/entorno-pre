#!/usr/bin/env bash
# Utilidades para las pruebas de CI.
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/lib.sh"
set +e   # las comprobaciones cuentan fallos en lugar de abortar

FAILED=0
PASSED=0

step() { printf '\n%s### %s%s\n' "$C_INFO" "$*" "$C_OFF"; }

# check "descripción" comando...   -> ejecuta y contabiliza
check() {
  local desc="$1"; shift
  local out
  if out="$("$@" 2>&1)"; then
    ok "$desc"; PASSED=$((PASSED + 1))
  else
    printf '%s ✘ %s %s\n' "$C_ERR" "$C_OFF" "$desc"
    printf '%s\n' "$out" | tail -n 60 | sed 's/^/      /'
    FAILED=$((FAILED + 1))
  fi
}

# retry <intentos> <espera_s> comando...
retry() {
  local tries="$1" wait="$2" i; shift 2
  for ((i = 1; i <= tries; i++)); do
    "$@" && return 0
    sleep "$wait"
  done
  "$@"
}

summary() {
  printf '\n%d correctas, %d fallidas\n' "$PASSED" "$FAILED"
  [[ $FAILED -eq 0 ]]
}

image_of() {
  compose config --format json | jq -r --arg s "$1" '.services[$s].image'
}

# Variables usadas por los scripts que cargan este fichero
# shellcheck disable=SC2034
DOMAIN="$(env_get DOMAIN pre.localhost)"
# shellcheck disable=SC2034
CA="${ROOT_DIR}/certs/local/root.crt"
# shellcheck disable=SC2034
BASIC_AUTH="$(env_get ADMIN_BASIC_AUTH_USER):$(env_get ADMIN_BASIC_AUTH_PASSWORD)"

# Todas las peticiones HTTPS van a Caddy en 127.0.0.1 y validan con la CA local
RESOLVE=()
for h in "" auth. s3. s3-console. grafana. prometheus. alertmanager. mail. portainer. logs. pgadmin. redis. status. alloy. demo.; do
  RESOLVE+=(--resolve "${h}${DOMAIN}:443:127.0.0.1" --resolve "${h}${DOMAIN}:80:127.0.0.1")
done
https() { curl -sS --max-time 20 --cacert "$CA" "${RESOLVE[@]}" "$@"; }

# http_code <url> [opciones curl] -> imprime el código HTTP
http_code() { local url="$1"; shift; https -o /dev/null -w '%{http_code}' "$@" "$url"; }

# expect_code <código(s) regex> <url> [opciones curl]
expect_code() {
  local want="$1" url="$2" got; shift 2
  got="$(http_code "$url" "$@")"
  [[ "$got" =~ ^($want)$ ]] || { echo "esperado $want, recibido $got"; return 1; }
}
