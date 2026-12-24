#!/usr/bin/env bash
# Comprueba que el host está preparado para arrancar el entorno con Podman
# rootless (docs/podman.md). No cambia nada: indica qué falta y cómo arreglarlo.
#
# Uso: scripts/podman-check.sh      (make podman-check)
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

problems=0
bad() { warn "$1"; [[ -n "${2:-}" ]] && printf '      → %s\n' "$2" >&2; problems=$((problems + 1)); }

# --- Podman ---------------------------------------------------------------------
if ! command -v podman >/dev/null; then
  die "Podman no está instalado"
fi
version="$(podman version --format '{{.Client.Version}}' 2>/dev/null)"
major="${version%%.*}"
if [[ "${major:-0}" -ge 5 ]]; then ok "Podman ${version}"
elif [[ "${major:-0}" -eq 4 ]]; then warn "Podman ${version}: funciona, pero se recomienda 5.x"
else bad "Podman ${version:-desconocido}: se necesita 4.9 o posterior"; fi

rootless="$(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null)"
[[ "$rootless" == true ]] && ok "Modo rootless" || info "Modo rootful (la guía cubre rootless; rootful también funciona con su socket)"

# --- cgroups y systemd ---------------------------------------------------------
controllers="$(podman info --format '{{.Host.CgroupControllers}}' 2>/dev/null)"
if [[ "$controllers" == *memory* ]]; then ok "cgroups v2 con el controlador memory (límites de memoria)"
else bad "El controlador memory de cgroups v2 no está delegado: los límites de memoria fallarán" \
  "crea /etc/systemd/system/user@.service.d/delegate.conf con [Service] Delegate=cpu cpuset io memory pids, y systemctl daemon-reload"; fi

if systemctl --user is-active --quiet default.target 2>/dev/null; then ok "Sesión systemd de usuario (healthchecks)"
else bad "No hay sesión systemd de usuario: los healthchecks no se ejecutan y 'up --wait' no termina" \
  "inicia sesión normalmente (no con su/sudo) o usa machinectl shell $USER@"; fi
if [[ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" == yes ]]; then ok "Linger activo (los contenedores siguen al cerrar sesión)"
else warn "Linger desactivado: los contenedores se paran al cerrar la sesión (sudo loginctl enable-linger $USER)"; fi

# --- Socket de la API y docker compose ---------------------------------------------
socket="$(env_get DOCKER_SOCKET "/run/user/$(id -u)/podman/podman.sock")"
if [[ -S "$socket" ]]; then ok "Socket de la API: $socket"
else bad "No existe el socket $socket" "systemctl --user enable --now podman.socket, y DOCKER_SOCKET=$socket en .env"; fi

command -v docker >/dev/null || bad "Falta el CLI docker (y su plugin compose): se usa contra la API de Podman" \
  "instala docker-cli y docker-compose (sin el daemon de Docker)"
if docker compose version >/dev/null 2>&1; then ok "$(docker compose version)"
else bad "Falta el plugin docker compose" "instala docker-compose (v2)"; fi
if docker version --format '{{range .Server.Components}}{{.Name}} {{end}}' 2>/dev/null | grep -qi podman; then
  ok "El CLI docker habla con Podman"
else
  bad "El CLI docker no apunta a Podman" \
    "docker context create podman --docker host=unix://$socket && docker context use podman"
fi

# --- .env ------------------------------------------------------------------------
if [[ -f "$ENV_FILE" ]]; then
  [[ "$(env_get COMPOSE_FILE)" == *compose/podman.yml* ]] && ok "COMPOSE_FILE incluye compose/podman.yml" ||
    bad "COMPOSE_FILE no incluye compose/podman.yml" "en .env: COMPOSE_FILE=docker-compose.yml:compose/podman.yml"
else
  warn "No hay .env todavía (make init); revisa COMPOSE_FILE y DOCKER_SOCKET al crearlo"
fi

# --- Puertos ---------------------------------------------------------------------
http_port="$(env_get HTTP_PORT 80)"; https_port="$(env_get HTTPS_PORT 443)"
start="$(sysctl -n net.ipv4.ip_unprivileged_port_start 2>/dev/null || echo 1024)"
lowest=$(( http_port < https_port ? http_port : https_port ))
if [[ "$start" -le "$lowest" ]]; then ok "Puertos ${http_port}/${https_port} permitidos (ip_unprivileged_port_start=${start})"
else bad "Rootless no puede abrir el puerto ${lowest} (ip_unprivileged_port_start=${start})" \
  "echo 'net.ipv4.ip_unprivileged_port_start=80' | sudo tee /etc/sysctl.d/90-unprivileged-ports.conf && sudo sysctl --system"; fi

busy=()
for var in HTTP_PORT:80 HTTPS_PORT:443 POSTGRES_HOST_PORT:5432 REDIS_HOST_PORT:6379 CLAMAV_HOST_PORT:3310; do
  port="$(env_get "${var%%:*}" "${var#*:}")"
  if command -v ss >/dev/null && ss -Hltn "sport = :${port}" 2>/dev/null | grep -q .; then
    # Si ya es el propio entorno, no es un conflicto
    podman ps --format '{{.Names}} {{.Ports}}' 2>/dev/null | grep -E "^$(env_get COMPOSE_PROJECT_NAME infra)-" | grep -q ":${port}->" ||
      busy+=("${var%%:*}=${port}")
  fi
done
if [[ ${#busy[@]} -eq 0 ]]; then ok "Puertos del host libres"
else bad "Puertos ocupados por otros procesos o contenedores: ${busy[*]}" "cambia esas variables en .env (por ejemplo POSTGRES_HOST_PORT=15432)"; fi

echo
[[ $problems -eq 0 ]] || die "${problems} problema(s): corrígelos y vuelve a ejecutar make podman-check"
ok "Host listo para Podman: make init && make up"
