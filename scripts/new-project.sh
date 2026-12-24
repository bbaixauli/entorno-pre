#!/usr/bin/env bash
# Da de alta un proyecto en el entorno compartido:
#   - PostgreSQL: usuario y BBDD propios (sin acceso a las de otros)
#   - Redis: usuario ACL restringido a las claves/canales <proyecto>:*
#   - RustFS: bucket <proyecto> y usuario con política limitada a ese bucket
#   - Keycloak: realm <proyecto> con un cliente confidencial <proyecto>
#   - Observabilidad: reglas de alerta propias (Prometheus y Loki), fichero de
#     objetivos de scrape y, opcionalmente, receptor de avisos del proyecto
# Las credenciales se guardan en projects/<proyecto>.env (ignorado por git).
# Es idempotente: si el fichero ya existe se reutilizan sus credenciales, y las
# reglas ya generadas no se sobrescriben.
#
# Uso: scripts/new-project.sh <proyecto> [opciones]
#   --no-db --no-redis --no-s3 --no-keycloak --no-observability
#   --alerts-teams <url>          avisos del proyecto a su canal de Teams (Workflows)
#   --alerts-email <destinos>     avisos del proyecto por correo (SMTP corporativo de .env)
#   --alerts-severities <regex>   severidades de esos avisos (por defecto critical|warning)
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

name="${1:-}"; shift || true
[[ -n "$name" ]] || usage
[[ "$name" =~ ^[a-z][a-z0-9-]{2,30}$ ]] ||
  die "Nombre no válido: usa minúsculas, números y guiones (3-31 caracteres, empezando por letra)"

do_db=true do_redis=true do_s3=true do_kc=true do_obs=true
alerts_teams="" alerts_email="" alerts_sev="critical|warning"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-db) do_db=false ;;
    --no-redis) do_redis=false ;;
    --no-s3) do_s3=false ;;
    --no-keycloak) do_kc=false ;;
    --no-observability) do_obs=false ;;
    --alerts-teams) alerts_teams="${2:?falta la URL}"; shift ;;
    --alerts-email) alerts_email="${2:?faltan los destinatarios}"; shift ;;
    --alerts-severities) alerts_sev="${2:?faltan las severidades}"; shift ;;
    *) usage ;;
  esac
  shift
done

[[ -f "$ENV_FILE" ]] || die "No existe .env: ejecuta make init"
domain="$(env_get DOMAIN pre.localhost)"
pg_name="${name//-/_}"          # identificador válido en Postgres
out="${ROOT_DIR}/projects/${name}.env"
mkdir -p "${ROOT_DIR}/projects"

# Credenciales: se reutilizan si el proyecto ya existía
prev() { [[ -f "$out" ]] && grep -E "^$1=" "$out" | tail -n1 | cut -d= -f2- || true; }
db_pass="$(prev POSTGRES_PASSWORD)";  db_pass="${db_pass:-$(random_secret 24)}"
redis_pass="$(prev REDIS_PASSWORD)";  redis_pass="${redis_pass:-$(random_secret 24)}"
s3_key="$(prev S3_ACCESS_KEY)";       s3_key="${s3_key:-${name}-$(random_secret 8 | tr 'A-Z' 'a-z')}"
s3_secret="$(prev S3_SECRET_KEY)";    s3_secret="${s3_secret:-$(random_secret 32)}"
oidc_secret="$(prev OIDC_CLIENT_SECRET)"; oidc_secret="${oidc_secret:-$(random_secret 32)}"

running() { compose ps --status running --services 2>/dev/null | grep -qx "$1"; }
need() { running "$1" || die "El servicio $1 no está arrancado (make up)"; }

# --- PostgreSQL -------------------------------------------------------------------
if $do_db; then
  need postgres
  info "PostgreSQL: usuario y BBDD ${pg_name}"
  compose exec -T postgres psql -q -v ON_ERROR_STOP=1 \
    -U "$(env_get POSTGRES_ADMIN_USER postgres)" -d postgres \
    -v name="$pg_name" -v pass="$db_pass" >/dev/null <<'SQL'
SELECT format('CREATE ROLE %I LOGIN', :'name')
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'name') \gexec
SELECT format('ALTER ROLE %I WITH LOGIN PASSWORD %L', :'name', :'pass') \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'name', :'name')
  WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'name') \gexec
SELECT format('REVOKE ALL ON DATABASE %I FROM PUBLIC', :'name') \gexec
SELECT format('GRANT ALL ON DATABASE %I TO %I', :'name', :'name') \gexec
SQL
  ok "PostgreSQL listo"
fi

# --- Redis ------------------------------------------------------------------------
if $do_redis; then
  need redis
  info "Redis: usuario ACL ${name} (claves ${name}:*)"
  # redis-cli devuelve 0 aunque la respuesta sea un error: se comprueba "OK"
  rcli() { compose exec -T -e REDISCLI_AUTH="$(env_get REDIS_ADMIN_PASSWORD)" redis redis-cli --no-auth-warning --user admin "$@"; }
  res="$(rcli ACL SETUSER "$name" reset on ">${redis_pass}" "~${name}:*" "&${name}:*" +@all -@admin -@dangerous)"
  [[ "$res" == OK ]] || die "ACL SETUSER falló: $res"
  res="$(rcli ACL SAVE)"
  [[ "$res" == OK ]] || die "ACL SAVE falló (¿permisos de /data/acl?): $res"
  ok "Redis listo"
fi

# --- RustFS -----------------------------------------------------------------------
if $do_s3; then
  need rustfs
  info "RustFS: bucket ${name} y usuario ${s3_key}"
  root_url="$(python3 -I -c 'import sys, urllib.parse as u; print("http://%s:%s@127.0.0.1:9000" % (u.quote(sys.argv[1], safe=""), u.quote(sys.argv[2], safe="")))' \
    "$(env_get RUSTFS_ACCESS_KEY)" "$(env_get RUSTFS_SECRET_KEY)")"
  rc() { compose exec -T -e RC_HOST_infra="$root_url" rustfs rc "$@"; }

  if ! out_mb="$(rc mb "infra/${name}" 2>&1)"; then
    grep -qiE "exist|owned" <<<"$out_mb" || die "No se pudo crear el bucket: ${out_mb}"
  fi
  policy="project-${name}"
  # RustFS no admite comodines parciales en las acciones (p. ej. s3:*Object*)
  compose exec -T rustfs sh -c "cat > /tmp/${policy}.json" <<JSON
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow",
      "Action": ["s3:GetBucketLocation", "s3:ListBucket", "s3:ListBucketMultipartUploads", "s3:ListBucketVersions"],
      "Resource": ["arn:aws:s3:::${name}"] },
    { "Effect": "Allow",
      "Action": ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:GetObjectVersion", "s3:DeleteObjectVersion",
                 "s3:GetObjectTagging", "s3:PutObjectTagging", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"],
      "Resource": ["arn:aws:s3:::${name}/*"] }
  ]
}
JSON
  # rc_ok <patrón de error tolerado> <args...>: falla salvo error esperado
  rc_ok() {
    local tolerated="$1" out_rc; shift
    out_rc="$(rc "$@" 2>&1)" && return 0
    grep -qiE "$tolerated" <<<"$out_rc" && return 0
    die "rc $*: ${out_rc}"
  }
  rc_ok "exist" admin policy create infra/ "$policy" "/tmp/${policy}.json"
  rc_ok "exist" admin user add infra/ "$s3_key" "$s3_secret"
  rc_ok "already" admin policy attach infra/ "$policy" --user "$s3_key"
  compose exec -T rustfs rm -f "/tmp/${policy}.json"
  ok "RustFS listo"
fi

# --- Keycloak ---------------------------------------------------------------------
if $do_kc; then
  need keycloak
  info "Keycloak: realm ${name} y cliente ${name}"
  kc_user="$(env_get KEYCLOAK_ADMIN_USER admin)"
  kc_pass="$(env_get KEYCLOAK_ADMIN_PASSWORD)"
  compose exec -T -e KC_USER="$kc_user" -e KC_PASS="$kc_pass" \
    -e NAME="$name" -e DOMAIN="$domain" -e SECRET="$oidc_secret" keycloak bash -s <<'KC'
set -euo pipefail
kcadm() { /opt/keycloak/bin/kcadm.sh "$@" --config /tmp/kcadm-$$.config; }
trap 'rm -f /tmp/kcadm-$$.config' EXIT
kcadm config credentials --server http://localhost:8080 --realm master \
  --user "$KC_USER" --password "$KC_PASS" >/dev/null
if ! kcadm get "realms/$NAME" >/dev/null 2>&1; then
  kcadm create realms -s realm="$NAME" -s enabled=true \
    -s 'smtpServer={"host":"mailpit","port":"1025","from":"keycloak@entorno-pre.local"}' >/dev/null
fi
if [[ -z "$(kcadm get clients -r "$NAME" -q clientId="$NAME" --fields id --format csv --noquotes)" ]]; then
  kcadm create clients -r "$NAME" \
    -s clientId="$NAME" -s enabled=true -s publicClient=false \
    -s secret="$SECRET" -s standardFlowEnabled=true -s directAccessGrantsEnabled=false \
    -s "rootUrl=https://${NAME}.${DOMAIN}" \
    -s "redirectUris=[\"https://${NAME}.${DOMAIN}/*\",\"http://localhost:*\"]" \
    -s "webOrigins=[\"+\"]" \
    -s 'attributes={"post.logout.redirect.uris":"+","pkce.code.challenge.method":"S256"}' >/dev/null
fi
KC
  ok "Keycloak listo"
fi

# --- Observabilidad ---------------------------------------------------------------
if $do_obs; then
  info "Observabilidad: reglas, objetivos y avisos de ${name}"
  # Rutas relativas a la raíz del entorno (siempre bajo config/)
  prom_rules="config/prometheus/rules/project-${name}.yml"
  loki_rules="config/loki/rules/fake/project-${name}.yml"
  scrape="config/prometheus/scrape.d/project-${name}.yml"
  am_routes="config/alertmanager/projects/${name}.routes.yml"
  am_receivers="config/alertmanager/projects/${name}.receivers.yml"
  dom_re="${domain//./\\\\.}"     # pre.localhost -> pre\\.localhost (regex dentro de PromQL)
  runbook="https://github.com/bbaixauli/entorno-pre/blob/main/docs/proyectos.md#4-observabilidad-del-proyecto"
  cd "$ROOT_DIR" || die "No se puede entrar en $ROOT_DIR"

  # write_new <fichero>: escribe la entrada estándar solo si el fichero no existe
  write_new() {
    if [[ -f "$1" ]]; then cat >/dev/null; info "Se conserva $1"; return 1; fi
    (umask 022; cat >"$1"); ok "Creado $1"
  }

  prom_new=false loki_new=false
  write_new "$prom_rules" <<YAML && prom_new=true
# Reglas de alerta del proyecto ${name} (generadas por scripts/new-project.sh).
# Edítalas libremente: new-project.sh no sobrescribe este fichero.
#
# Las reglas generales del entorno ya cubren a todos los proyectos, con su
# etiqueta compose_project: objetivos caídos (TargetDown), sondas
# (EndpointDown), reinicios, OOM y memoria de contenedores, picos de errores y
# falta de memoria en los logs. Aquí van las propias del proyecto.
# Validar y aplicar: make rules-check && make prom-reload
groups:
  - name: proyecto-${name}
    rules:
      # Respuestas 5xx de su vhost en Caddy (https://${name}.${domain} y subdominios).
      # Sustituye a la alerta general CaddyHigh5xxRate para estos hosts.
      - alert: ProjectHttp5xx
        expr: |
          (
            sum by (host) (rate(caddy_http_request_duration_seconds_count{host=~"(.+\\\\.)?${name}\\\\.${dom_re}", code=~"5.."}[5m]))
              / sum by (host) (rate(caddy_http_request_duration_seconds_count{host=~"(.+\\\\.)?${name}\\\\.${dom_re}"}[5m]))
          ) > 0.05
        for: 5m
        labels:
          severity: warning
          compose_project: ${name}
        annotations:
          summary: "{{ \$labels.host }}: más del 5 % de respuestas 5xx"
          description: "Valor actual: {{ \$value | humanizePercentage }}. Revisa los logs del proyecto."
          runbook_url: "${runbook}"
          dashboard: entorno-pre-logs

      # Ejemplo: latencia p95 de la API por encima de 1 s (requiere sus métricas)
      # - alert: ProjectApiLenta
      #   expr: |
      #     histogram_quantile(0.95, sum by (le, compose_project, service) (
      #       rate(http_server_requests_seconds_bucket{compose_project="${name}"}[5m]))) > 1
      #   for: 10m
      #   labels:
      #     severity: warning
      #   annotations:
      #     summary: "{{ \$labels.service }}: p95 de {{ \$value | humanizeDuration }}"
YAML

  write_new "$loki_rules" <<YAML && loki_new=true
# Reglas sobre los logs del proyecto ${name} (ruler de Loki), generadas por
# scripts/new-project.sh. Edítalas libremente: no se sobrescriben.
# Un error en este fichero impide que Loki cargue TODAS las reglas: valida con
# make rules-check (Loki lo recarga solo en un minuto).
groups:
  - name: proyecto-${name}
    interval: 1m
    rules:
      # Cualquier línea de nivel fatal (contenedores y OTLP)
      - alert: ProjectFatalLog
        expr: sum by (compose_project, service) (count_over_time({compose_project="${name}"} | level="fatal" [5m])) > 0
        labels:
          severity: critical
        annotations:
          summary: "{{ \$labels.compose_project }}/{{ \$labels.service }} ha registrado un error fatal"
          description: "{{ \$value }} línea(s) de nivel fatal en los últimos 5 minutos."
          runbook_url: "${runbook}"
          dashboard: entorno-pre-logs

      # Ejemplo: pico de errores con un umbral propio (la regla general
      # LogErrorRateHigh avisa a partir de 50 errores en 5 minutos)
      # - alert: ProjectErroresEnLogs
      #   expr: sum by (compose_project, service) (count_over_time({compose_project="${name}"} | level="error" [5m])) > 10
      #   for: 5m
      #   labels:
      #     severity: warning
      #   annotations:
      #     summary: "{{ \$labels.service }}: {{ \$value }} errores en 5 minutos"
YAML

  write_new "$scrape" <<YAML || true
# Objetivos de scrape del proyecto ${name} que Alloy no puede descubrir por
# labels (servicios fuera de Docker u otras máquinas). Prometheus está en la
# red infra-backend: el destino debe ser accesible desde ella.
# Aplicar: make prom-reload
scrape_configs: []
# scrape_configs:
#   - job_name: ${name}-externo
#     static_configs:
#       - targets: ["host.docker.internal:9100"]
#         labels:
#           compose_project: ${name}
#           service: externo
YAML

  # Receptor de avisos propio (opcional): se regenera cada vez que se pasan
  # opciones --alerts-*; sin ellas se conserva el que hubiera
  am_changed=false
  if [[ -n "${alerts_teams}${alerts_email}" ]]; then
    mkdir -p config/alertmanager/projects
    cat >"$am_routes" <<YAML
# Ruta de los avisos de ${name} (new-project.sh). Siguen llegando también a
# Mailpit y a los canales generales (continue: true).
- matchers: ['compose_project="${name}"', 'severity=~"${alerts_sev}"']
  receiver: proyecto-${name}
  continue: true
YAML
    {
      echo "# Receptor de avisos de ${name} (new-project.sh). No se versiona."
      echo "- name: proyecto-${name}"
      if [[ -n "$alerts_teams" ]]; then
        cat <<YAML
  msteamsv2_configs:
    - webhook_url: "${alerts_teams}"
      send_resolved: true
      title: '{{ template "infra.titulo" . }}'
      text: '{{ template "infra.teams.texto" . }}'
      http_config:
        proxy_from_environment: true
YAML
      fi
      if [[ -n "$alerts_email" ]]; then
        # ${ALERTS_EMAIL_*} los sustituye el entrypoint de Alertmanager
        cat <<YAML
  email_configs:
    - to: "${alerts_email}"
      from: "\${ALERTS_EMAIL_FROM}"
      smarthost: "\${ALERTS_EMAIL_SMARTHOST}"
      require_tls: \${ALERTS_EMAIL_REQUIRE_TLS}
YAML
        if [[ -n "$(env_get ALERTS_EMAIL_USERNAME)" ]]; then
          cat <<'YAML'
      auth_username: "${ALERTS_EMAIL_USERNAME}"
      auth_password_file: /tmp/alertmanager/smtp-password
YAML
        fi
        cat <<'YAML'
      send_resolved: true
      headers:
        Subject: '{{ template "infra.titulo" . }}'
      html: ""
      text: '{{ template "infra.texto" . }}'
YAML
      fi
    } >"$am_receivers"
    # Lo lee el usuario sin privilegios de Alertmanager (puede contener la URL de Teams)
    chmod 644 "$am_routes" "$am_receivers"
    am_changed=true
    ok "Avisos de ${name} -> ${alerts_teams:+Teams }${alerts_email:+correo (${alerts_email}) }[${alerts_sev}]"
  fi

  # Aplicar en los servicios que estén en marcha. Si algo generado no fuese
  # válido se retira, para no romper la carga del resto de reglas.
  if $prom_new && running prometheus; then
    if compose exec -T prometheus promtool check rules "/etc/prometheus/rules/project-${name}.yml" >/dev/null &&
       compose exec -T prometheus wget -q -Y off -O /dev/null --post-data='' http://127.0.0.1:9090/-/reload; then
      ok "Prometheus recargado"
    else
      mv -f "$prom_rules" "projects/${name}.prometheus-rules.invalido.yml"
      die "Las reglas generadas de Prometheus no son válidas: movidas a projects/${name}.prometheus-rules.invalido.yml"
    fi
  fi
  if $loki_new && running loki && running prometheus; then
    if scripts/check-loki-rules.sh "$loki_rules" >/dev/null; then
      ok "Reglas de Loki válidas (Loki las carga en un minuto)"
    else
      # Loki carga cualquier fichero de su directorio: se saca de él
      mv -f "$loki_rules" "projects/${name}.loki-rules.invalido.yml"
      die "Las reglas generadas de Loki no son válidas: movidas a projects/${name}.loki-rules.invalido.yml"
    fi
  fi
  if $am_changed && running alertmanager; then
    if compose exec -T alertmanager sh /etc/alertmanager/entrypoint.sh render >/dev/null &&
       compose exec -T alertmanager amtool check-config /tmp/alertmanager/alertmanager.yml >/dev/null &&
       compose exec -T alertmanager wget -q -Y off -O /dev/null --post-data='' http://127.0.0.1:9093/-/reload; then
      ok "Alertmanager recargado"
    else
      mv -f "$am_routes" "projects/${name}.routes.invalido.yml"
      mv -f "$am_receivers" "projects/${name}.receivers.invalido.yml"
      compose exec -T alertmanager sh /etc/alertmanager/entrypoint.sh render >/dev/null || true
      die "La configuración de avisos de ${name} no es válida: movida a projects/${name}.*.invalido.yml"
    fi
  fi
fi

# --- Fichero de credenciales -----------------------------------------------------
umask 077
cat >"$out" <<EOF
# Proyecto ${name} en el entorno PRE - generado por scripts/new-project.sh ($(date +%F))
# Conecta el proyecto a la red externa infra-shared (ver docs/proyectos.md).
PROJECT=${name}

# PostgreSQL
POSTGRES_HOST=postgres
POSTGRES_PORT=5432
POSTGRES_DB=${pg_name}
POSTGRES_USER=${pg_name}
POSTGRES_PASSWORD=${db_pass}
DATABASE_URL=postgresql://${pg_name}:${db_pass}@postgres:5432/${pg_name}

# Redis (solo claves y canales con prefijo "${name}:")
REDIS_HOST=redis
REDIS_PORT=6379
REDIS_USERNAME=${name}
REDIS_PASSWORD=${redis_pass}
REDIS_KEY_PREFIX=${name}:
REDIS_URL=redis://${name}:${redis_pass}@redis:6379/0

# S3 (RustFS) - path-style desde contenedores
S3_ENDPOINT=http://rustfs:9000
S3_PUBLIC_ENDPOINT=https://s3.${domain}
S3_REGION=us-east-1
S3_BUCKET=${name}
S3_ACCESS_KEY=${s3_key}
S3_SECRET_KEY=${s3_secret}
S3_FORCE_PATH_STYLE=true

# OIDC (Keycloak). Issuer público, también resoluble desde contenedores.
OIDC_ISSUER=https://auth.${domain}/realms/${name}
OIDC_CLIENT_ID=${name}
OIDC_CLIENT_SECRET=${oidc_secret}

# Correo (Mailpit), antivirus y telemetría
SMTP_HOST=mailpit
SMTP_PORT=1025
CLAMAV_HOST=clamav
CLAMAV_PORT=3310
OTEL_EXPORTER_OTLP_ENDPOINT=http://alloy:4318
OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
# service.namespace = proyecto: en Loki y Prometheus aparece como compose_project
# (define OTEL_SERVICE_NAME en cada servicio: pasa a ser la etiqueta service)
OTEL_RESOURCE_ATTRIBUTES=service.namespace=${name},deployment.environment=pre
EOF
ok "Credenciales en projects/${name}.env"
