#!/usr/bin/env bash
# Retira del entorno la configuración de un proyecto, sin borrar sus datos:
#   - reglas de alerta (Prometheus y Loki) y objetivos de scrape
#   - ruta y receptor de avisos en Alertmanager
#   - vhost de Caddy (config/caddy/projects/<proyecto>.caddy)
# Los ficheros se mueven a projects/<proyecto>.baja-<fecha>/ (ignorado por git)
# y se recargan los servicios en marcha. Los datos (BBDD, usuario de Redis,
# bucket y realm) y projects/<proyecto>.env se eliminan a mano: ver
# docs/proyectos.md, "Baja de un proyecto".
#
# Uso: scripts/remove-project.sh <proyecto>
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

name="${1:-}"
[[ "$name" =~ ^[a-z][a-z0-9-]{2,30}$ ]] || { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
cd "$ROOT_DIR" || die "No se puede entrar en $ROOT_DIR"

dest="projects/${name}.baja-$(date +%Y%m%d-%H%M%S)"
moved=()
for f in "config/prometheus/rules/project-${name}.yml" \
         "config/loki/rules/fake/project-${name}.yml" \
         "config/prometheus/scrape.d/project-${name}.yml" \
         "config/alertmanager/projects/${name}.routes.yml" \
         "config/alertmanager/projects/${name}.receivers.yml" \
         "config/caddy/projects/${name}.caddy"; do
  [[ -f "$f" ]] || continue
  mkdir -p "$dest"
  mv "$f" "$dest/"
  moved+=("$f")
done

if [[ ${#moved[@]} -eq 0 ]]; then
  info "No hay configuración de ${name} en el entorno"
  exit 0
fi
for f in "${moved[@]}"; do ok "Retirado $f"; done

running() { compose ps --status running --services 2>/dev/null | grep -qx "$1"; }
if running prometheus; then
  compose exec -T prometheus wget -q -Y off -O /dev/null --post-data='' http://127.0.0.1:9090/-/reload &&
    ok "Prometheus recargado"
fi
if running alertmanager; then
  compose exec -T alertmanager sh /etc/alertmanager/entrypoint.sh render >/dev/null &&
    compose exec -T alertmanager wget -q -Y off -O /dev/null --post-data='' http://127.0.0.1:9093/-/reload &&
    ok "Alertmanager recargado"
fi
if running caddy && [[ " ${moved[*]} " == *" config/caddy/projects/${name}.caddy "* ]]; then
  # El Caddyfile necesita el hash de la contraseña de basic auth (como make caddy-reload)
  compose exec -T caddy sh -c 'ADMIN_BASIC_AUTH_HASH="$(caddy hash-password --plaintext "$ADMIN_BASIC_AUTH_PASSWORD")" caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile' >/dev/null 2>&1 &&
    ok "Caddy recargado"
fi
info "Loki deja de evaluar sus reglas en un minuto"
ok "Configuración de ${name} guardada en ${dest}/"
warn "Los datos del proyecto siguen en el entorno: ver docs/proyectos.md (Baja de un proyecto)"
