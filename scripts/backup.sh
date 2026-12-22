#!/usr/bin/env bash
# Copia de seguridad del entorno en backups/<fecha>/ (en caliente, sin parar
# servicios; adecuado para PRE):
#   postgres.sql.gz      pg_dumpall (todas las BBDD, roles y Keycloak)
#   redis.rdb            snapshot RDB + redis-users.acl (usuarios de proyectos)
#   rustfs.tar.gz        datos de S3
#   <servicio>.tar.gz    datos de Grafana, Uptime Kuma, Portainer y pgAdmin
# Los servicios que no estén arrancados se omiten.
#
# Uso: scripts/backup.sh [directorio_destino]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

dest="${1:-${ROOT_DIR}/backups/$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$dest"
chmod 700 "$dest"

running() { compose ps --status running --services 2>/dev/null | grep -qx "$1"; }
skip() { warn "$1 no está arrancado: se omite"; }

info "Copia de seguridad en ${dest#"$ROOT_DIR"/}"

# --- PostgreSQL -----------------------------------------------------------------
if running postgres; then
  compose exec -T postgres pg_dumpall -U "$(env_get POSTGRES_ADMIN_USER postgres)" --clean --if-exists |
    gzip -9 >"${dest}/postgres.sql.gz"
  ok "PostgreSQL ($(du -h "${dest}/postgres.sql.gz" | cut -f1))"
else skip postgres; fi

# --- Redis ------------------------------------------------------------------------
if running redis; then
  auth=(-e REDISCLI_AUTH="$(env_get REDIS_ADMIN_PASSWORD)")
  compose exec -T "${auth[@]}" redis redis-cli --no-auth-warning --user admin --rdb /tmp/backup.rdb >/dev/null
  compose cp redis:/tmp/backup.rdb "${dest}/redis.rdb" >/dev/null
  compose cp redis:/data/acl/users.acl "${dest}/redis-users.acl" >/dev/null
  compose exec -T redis rm -f /tmp/backup.rdb
  ok "Redis ($(du -h "${dest}/redis.rdb" | cut -f1))"
else skip redis; fi

# --- Volúmenes de datos (tar en streaming desde el propio contenedor) -------------
backup_dir() {
  local service="$1" path="$2"
  if running "$service"; then
    compose exec -T "$service" tar czf - -C "$path" . >"${dest}/${service}.tar.gz"
    ok "${service} ($(du -h "${dest}/${service}.tar.gz" | cut -f1))"
  else
    skip "$service"
  fi
}
backup_dir rustfs /data
backup_dir grafana /var/lib/grafana
backup_dir uptime-kuma /app/data
backup_dir portainer /data
backup_dir pgadmin /var/lib/pgadmin

( cd "$dest" && sha256sum -- * >SHA256SUMS )
ok "Copia completada: ${dest#"$ROOT_DIR"/} ($(du -sh "$dest" | cut -f1))"
