#!/usr/bin/env bash
# Da de alta un proyecto en el entorno compartido:
#   - PostgreSQL: usuario y BBDD propios (sin acceso a las de otros)
#   - Redis: usuario ACL restringido a las claves/canales <proyecto>:*
#   - RustFS: bucket <proyecto> y usuario con política limitada a ese bucket
#   - Keycloak: realm <proyecto> con un cliente confidencial <proyecto>
# Las credenciales se guardan en projects/<proyecto>.env (ignorado por git).
# Es idempotente: si el fichero ya existe se reutilizan sus credenciales.
#
# Uso: scripts/new-project.sh <proyecto> [--no-db] [--no-redis] [--no-s3] [--no-keycloak]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

name="${1:-}"; shift || true
[[ -n "$name" ]] || usage
[[ "$name" =~ ^[a-z][a-z0-9-]{2,30}$ ]] ||
  die "Nombre no válido: usa minúsculas, números y guiones (3-31 caracteres, empezando por letra)"

do_db=true do_redis=true do_s3=true do_kc=true
for arg in "$@"; do
  case "$arg" in
    --no-db) do_db=false ;;
    --no-redis) do_redis=false ;;
    --no-s3) do_s3=false ;;
    --no-keycloak) do_kc=false ;;
    *) usage ;;
  esac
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
