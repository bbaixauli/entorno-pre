#!/usr/bin/env bash
# Utilidades comunes para los scripts del entorno.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ROOT_DIR}/.env"

if [[ -t 1 ]]; then
  C_INFO=$'\e[34m'; C_OK=$'\e[32m'; C_WARN=$'\e[33m'; C_ERR=$'\e[31m'; C_OFF=$'\e[0m'
else
  C_INFO=''; C_OK=''; C_WARN=''; C_ERR=''; C_OFF=''
fi

info() { printf '%s==>%s %s\n' "$C_INFO" "$C_OFF" "$*"; }
ok()   { printf '%s ✔ %s %s\n' "$C_OK" "$C_OFF" "$*"; }
warn() { printf '%s ! %s %s\n' "$C_WARN" "$C_OFF" "$*" >&2; }
die()  { printf '%s ✘ %s %s\n' "$C_ERR" "$C_OFF" "$*" >&2; exit 1; }

# Lee una variable del .env (sin evaluar el fichero como shell).
env_get() {
  local key="$1" default="${2:-}" value
  [[ -f "$ENV_FILE" ]] || { printf '%s' "$default"; return; }
  value="$(grep -E "^${key}=" "$ENV_FILE" | tail -n1 | cut -d= -f2- || true)"
  # Quita comillas envolventes si las hay
  value="${value%\"}"; value="${value#\"}"; value="${value%\'}"; value="${value#\'}"
  printf '%s' "${value:-$default}"
}

# Genera una contraseña aleatoria alfanumérica (sin caracteres problemáticos
# para URLs, YAML o interpolación de Compose).
random_secret() {
  # Sin `tr </dev/urandom | head`: con pipefail, el SIGPIPE de tr abortaría el script.
  local len="${1:-24}" s=""
  while [[ ${#s} -lt $len ]]; do
    s+="$(openssl rand -base64 48 | LC_ALL=C tr -dc 'A-Za-z0-9')"
  done
  printf '%s' "${s:0:len}"
}

compose() {
  docker compose --project-directory "$ROOT_DIR" "$@"
}
