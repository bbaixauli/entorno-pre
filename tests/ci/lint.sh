#!/usr/bin/env bash
# Validación estática: Compose, scripts, JSON y cada configuración con la
# herramienta oficial de su propia imagen (misma versión que en .env).
# Requiere: make init, docker, jq, shellcheck.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$ROOT_DIR" || exit 1

step "Docker Compose"
check "config con profile tools"  compose config --quiet
check "config sin profiles"       env COMPOSE_PROFILES= docker compose --project-directory "$ROOT_DIR" config --quiet
check "24 servicios con tools"    test "$(compose config --services | wc -l)" -eq 24
check "rotación de logs en todos los servicios" bash -c \
  "[ \"\$(docker compose --project-directory '$ROOT_DIR' config --format json | jq '[.services[] | select(.logging.options[\"max-size\"] == null)] | length')\" = 0 ]"

step "Scripts"
check "shellcheck" shellcheck -x -S warning \
  scripts/*.sh tests/ci/*.sh config/clamav/entrypoint.sh \
  config/alertmanager/entrypoint.sh config/prometheus/entrypoint.sh \
  config/postgres/init/*.sh docker/corp-ca/install-ca.sh

step "Documentación"
check "enlaces y anclas internos (Markdown y runbooks)" python3 -I tests/ci/check-links.py "$ROOT_DIR"
check "catálogo de alertas completo en docs/observabilidad.md" bash -c '
  missing=""
  for a in $(grep -ho "^ *- alert: [A-Za-z0-9]*" config/prometheus/rules/*.yml config/loki/rules/fake/*.yml | awk "{print \$3}" | sort -u); do
    grep -q "\`$a\`" docs/observabilidad.md || missing="$missing $a"
  done
  [ -z "$missing" ] || { echo "faltan en docs/observabilidad.md:$missing"; exit 1; }'

check "guías de servicios con las secciones comunes" bash -c '
  bad=""
  for f in docs/servicios/*.md; do
    for h in "Qué es" "Para qué se usa aquí" "Acceso" "Configuración" "Cómo añadir elementos" "Ejemplos" "Operación y problemas habituales" "Referencias"; do
      grep -q "^## $h\$" "$f" || bad="$bad\n$f: falta \"## $h\""
    done
  done
  [ -z "$bad" ] || { printf "%b\n" "$bad"; exit 1; }'

step "JSON"
for f in config/keycloak/import/*.json config/grafana/dashboards/infra/*.json config/pgadmin/servers.json; do
  check "$f" jq empty "$f"
done
# Dashboards propios: uid únicos y solo datasources provisionados (uid fijos)
check "dashboards: uid únicos" bash -c \
  '[ "$(jq -r .uid config/grafana/dashboards/infra/*.json | sort | uniq -d)" = "" ]'
for f in config/grafana/dashboards/infra/*.json; do
  check "$f: datasources con uid fijo" bash -c \
    "[ \"\$(jq -r '[.. | objects | .datasource? | objects | .uid] | unique - [\"prometheus\", \"loki\", \"alertmanager\", \"-- Grafana --\"] | length' '$f')\" = 0 ]"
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

check "promtool check rules" docker run --rm --quiet \
  -v "$ROOT_DIR/config/prometheus:/etc/prometheus:ro" --entrypoint sh \
  "$(image_of prometheus)" -c 'promtool check rules /etc/prometheus/rules/*.yml'

check "promtool test rules (pruebas unitarias)" docker run --rm --quiet \
  -v "$ROOT_DIR/config/prometheus:/etc/prometheus:ro" --entrypoint sh \
  "$(image_of prometheus)" -c 'promtool test rules /etc/prometheus/tests/*.yml'

# Alertmanager: la configuración se genera al arrancar a partir de la plantilla
# y de los canales de .env; se valida generada con varias combinaciones
am_check() {
  docker run --rm --quiet --entrypoint sh \
    -v "$ROOT_DIR/config/alertmanager:/etc/alertmanager:ro" \
    -v "$ROOT_DIR/tests/ci/fixtures/alertmanager:/ci-projects:ro" "$@" \
    "$(image_of alertmanager)" -c \
    'sh /etc/alertmanager/entrypoint.sh render && amtool check-config /tmp/alertmanager/alertmanager.yml'
}
check "amtool: solo Mailpit" am_check
check "amtool: todos los canales y proyectos" am_check \
  -e ALERTS_TEAMS_WEBHOOK_URL=https://teams.example/webhook \
  -e ALERTS_EMAIL_TO=equipo@example.com -e ALERTS_EMAIL_SMARTHOST=smtp.example.com:587 \
  -e ALERTS_EMAIL_USERNAME=usuario -e ALERTS_EMAIL_PASSWORD=secreto \
  -e ALERTS_WEBHOOK_URL=https://hooks.example/a -e ALERTS_HEARTBEAT_URL=https://hb.example/b \
  -e ALERTMANAGER_PROJECTS_DIR=/ci-projects
check "amtool: correo sin autenticación" am_check \
  -e ALERTS_EMAIL_TO=equipo@example.com -e ALERTS_EMAIL_SMARTHOST=smtp.example.com:25 \
  -e ALERTS_EMAIL_REQUIRE_TLS=false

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
