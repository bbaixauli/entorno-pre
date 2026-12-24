#!/usr/bin/env bash
# Validación estática: Compose, scripts, JSON y cada configuración con la
# herramienta oficial de su propia imagen (misma versión que en .env).
# Requiere: make init, docker, jq, shellcheck.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$ROOT_DIR" || exit 1

step "Docker Compose"
check "config con profile tools"  compose config --quiet
check "config sin profiles"       env COMPOSE_PROFILES= docker compose --project-directory "$ROOT_DIR" config --quiet
check "23 servicios con tools"    test "$(compose config --services | wc -l)" -eq 23
check "rotación de logs en todos los servicios" bash -c \
  "[ \"\$(docker compose --project-directory '$ROOT_DIR' config --format json | jq '[.services[] | select(.logging.options[\"max-size\"] == null)] | length')\" = 0 ]"

step "Scripts"
check "shellcheck" shellcheck -x -S warning \
  scripts/*.sh tests/ci/*.sh config/clamav/entrypoint.sh \
  config/postgres/init/*.sh docker/corp-ca/install-ca.sh

step "JSON"
for f in config/keycloak/import/*.json config/grafana/dashboards/infra/*.json config/pgadmin/servers.json; do
  check "$f" jq empty "$f"
done
check "realm infra con placeholders de entorno" \
  grep -q '"secret": "${GRAFANA_OIDC_CLIENT_SECRET}"' config/keycloak/import/infra-realm.json

step "Configuraciones (herramientas oficiales)"
hash="$(docker run --rm --quiet "$(image_of caddy)" caddy hash-password --plaintext ci)"
check "caddy validate" docker run --rm --quiet \
  -v "$ROOT_DIR/config/caddy:/etc/caddy:ro" -v "$ROOT_DIR/certs/local:/certs/local:ro" \
  -e DOMAIN=pre.localhost -e LOCAL_CA_NAME="CI CA" \
  -e ADMIN_BASIC_AUTH_USER=admin -e ADMIN_BASIC_AUTH_HASH="$hash" \
  "$(image_of caddy)" caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile

check "promtool check config (+ reglas)" docker run --rm --quiet \
  -v "$ROOT_DIR/config/prometheus:/etc/prometheus:ro" --entrypoint promtool \
  "$(image_of prometheus)" check config /etc/prometheus/prometheus.yml

check "amtool check-config" docker run --rm --quiet \
  -v "$ROOT_DIR/config/alertmanager:/etc/alertmanager:ro" --entrypoint amtool \
  "$(image_of alertmanager)" check-config /etc/alertmanager/alertmanager.yml

check "loki -verify-config" docker run --rm --quiet \
  -v "$ROOT_DIR/config/loki/loki.yml:/etc/loki/loki.yml:ro" \
  "$(image_of loki)" -config.file=/etc/loki/loki.yml -config.expand-env=true -verify-config

if docker run --rm --quiet "$(image_of alloy)" --help 2>&1 | grep -qE '^\s+validate'; then
  check "alloy validate" docker run --rm --quiet -v "$ROOT_DIR/config/alloy:/etc/alloy:ro" \
    "$(image_of alloy)" validate /etc/alloy/config.alloy
else
  check "alloy fmt (sintaxis)" docker run --rm --quiet -v "$ROOT_DIR/config/alloy:/etc/alloy:ro" \
    "$(image_of alloy)" fmt /etc/alloy/config.alloy
fi

summary
