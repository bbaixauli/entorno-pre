#!/usr/bin/env bash
# Gestiona los certificados del entorno:
#   1. CA local (certs/local/root.{crt,key}) que Caddy usa para firmar *.DOMAIN.
#      Se genera una sola vez; bórrala para regenerarla.
#   2. Bundle de confianza (certs/generated/ca-bundle.pem) =
#        CAs del sistema + CAs corporativas (certs/corporate) + CA local.
#      Se monta en los contenedores para que confíen en proxies con inspección
#      TLS, servicios internos y en las URLs https://*.DOMAIN.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v openssl >/dev/null || die "Se necesita openssl en el host"

CERTS_DIR="${ROOT_DIR}/certs"
LOCAL_DIR="${CERTS_DIR}/local"
CORP_DIR="${CERTS_DIR}/corporate"
GEN_DIR="${CERTS_DIR}/generated"
BUNDLE="${GEN_DIR}/ca-bundle.pem"
mkdir -p "$LOCAL_DIR" "$GEN_DIR" "$CORP_DIR"

# --- 1. CA local -------------------------------------------------------------
if [[ ! -f "${LOCAL_DIR}/root.crt" || ! -f "${LOCAL_DIR}/root.key" ]]; then
  ca_name="$(env_get LOCAL_CA_NAME 'Entorno PRE Local CA')"
  info "Generando CA local '${ca_name}' (válida 10 años)"
  (
    umask 077
    openssl req -x509 -new -nodes \
      -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
      -keyout "${LOCAL_DIR}/root.key" -out "${LOCAL_DIR}/root.crt" \
      -days 3650 -sha256 \
      -subj "/CN=${ca_name}/O=entorno-pre" \
      -addext "basicConstraints=critical,CA:TRUE" \
      -addext "keyUsage=critical,keyCertSign,cRLSign" \
      -addext "subjectKeyIdentifier=hash" 2>/dev/null
  )
  # Caddy corre como root en el contenedor: basta con que sea legible por el propietario.
  chmod 600 "${LOCAL_DIR}/root.key"
  chmod 644 "${LOCAL_DIR}/root.crt"
  ok "CA local creada en certs/local/root.crt (confía en ella en tu navegador: make trust-ca)"
fi

# --- 2. Bundle -------------------------------------------------------------
system_bundle="$(env_get SYSTEM_CA_BUNDLE)"
if [[ -z "$system_bundle" ]]; then
  for candidate in \
    /etc/ssl/certs/ca-certificates.crt \
    /etc/pki/tls/certs/ca-bundle.crt \
    /etc/ssl/ca-bundle.pem \
    /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
    /etc/ssl/cert.pem; do
    if [[ -s "$candidate" ]]; then system_bundle="$candidate"; break; fi
  done
fi
[[ -n "$system_bundle" && -s "$system_bundle" ]] ||
  die "No se encuentra el bundle de CAs del sistema. Define SYSTEM_CA_BUNDLE en .env"

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

{
  echo "# Generado por scripts/certs.sh el $(date -Iseconds). No editar."
  echo "# --- CAs del sistema: ${system_bundle}"
  cat "$system_bundle"
  echo
} >"$tmp"

corp_count=0
shopt -s nullglob nocaseglob
for f in "$CORP_DIR"/*.crt "$CORP_DIR"/*.pem "$CORP_DIR"/*.cer; do
  if grep -q -- '-----BEGIN CERTIFICATE-----' "$f"; then
    pem="$(cat "$f")"
  elif pem="$(openssl x509 -inform DER -in "$f" 2>/dev/null)"; then
    :
  else
    warn "Ignorado (no es un certificado PEM/DER válido): ${f#"$ROOT_DIR"/}"
    continue
  fi
  if ! openssl x509 -noout <<<"$pem" 2>/dev/null; then
    warn "Ignorado (certificado no válido): ${f#"$ROOT_DIR"/}"
    continue
  fi
  subject="$(openssl x509 -noout -subject <<<"$pem" | sed 's/^subject=//')"
  enddate="$(openssl x509 -noout -enddate <<<"$pem" | sed 's/^notAfter=//')"
  if ! openssl x509 -noout -checkend 0 <<<"$pem" >/dev/null; then
    warn "Certificado corporativo CADUCADO: ${subject} (${enddate})"
  fi
  {
    echo "# --- Corporativa: $(basename "$f") | ${subject}"
    printf '%s\n\n' "$pem"
  } >>"$tmp"
  corp_count=$((corp_count + 1))
done
shopt -u nullglob nocaseglob

{
  echo "# --- CA local del entorno"
  cat "${LOCAL_DIR}/root.crt"
} >>"$tmp"

if [[ -f "$BUNDLE" ]] && cmp -s <(grep -v '^# Generado' "$tmp") <(grep -v '^# Generado' "$BUNDLE"); then
  ok "Bundle de CAs sin cambios (${corp_count} corporativas)"
else
  install -m 644 "$tmp" "$BUNDLE"
  ok "Bundle de CAs actualizado: certs/generated/ca-bundle.pem (${corp_count} corporativas)"
fi
cp -f "${LOCAL_DIR}/root.crt" "${GEN_DIR}/local-ca.crt"
