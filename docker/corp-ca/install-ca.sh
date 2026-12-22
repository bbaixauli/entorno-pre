#!/bin/sh
# Instala un bundle de CAs (corporativas + local) en una imagen durante el build,
# para que apt/apk/dnf, curl, pip, npm, Java... confíen en el proxy corporativo
# con inspección TLS y en los repositorios internos.
#
# Uso en un Dockerfile (ver Dockerfile.example):
#   COPY --from=corp-ca install-ca.sh /usr/local/bin/install-ca.sh
#   COPY --from=corp-certs ca-bundle.pem /tmp/ca-bundle.pem
#   RUN sh /usr/local/bin/install-ca.sh /tmp/ca-bundle.pem
#
# Compatible con Alpine, Debian/Ubuntu y RHEL/UBI/Fedora. POSIX sh.
set -eu

BUNDLE="${1:-/tmp/ca-bundle.pem}"
[ -s "$BUNDLE" ] || { echo "install-ca: no existe $BUNDLE" >&2; exit 1; }

# Separa el bundle en ficheros individuales (necesario para update-ca-*).
work="$(mktemp -d)"
awk -v dir="$work" '
  /-----BEGIN CERTIFICATE-----/ { n++; out = sprintf("%s/corp-ca-%03d.crt", dir, n) }
  out != "" { print > out }
  /-----END CERTIFICATE-----/ { close(out); out = "" }
' "$BUNDLE"

if [ -d /etc/pki/ca-trust/source/anchors ] && command -v update-ca-trust >/dev/null 2>&1; then
  # RHEL / UBI / Fedora
  cp "$work"/*.crt /etc/pki/ca-trust/source/anchors/
  update-ca-trust extract
  system_bundle=/etc/pki/tls/certs/ca-bundle.crt
elif command -v update-ca-certificates >/dev/null 2>&1; then
  # Debian / Ubuntu / Alpine con el paquete ca-certificates
  mkdir -p /usr/local/share/ca-certificates
  cp "$work"/*.crt /usr/local/share/ca-certificates/
  update-ca-certificates >/dev/null 2>&1 || update-ca-certificates
  system_bundle=/etc/ssl/certs/ca-certificates.crt
else
  # Imágenes mínimas sin herramientas: se sustituye el bundle directamente
  # (el bundle generado ya incluye las CAs públicas del host).
  mkdir -p /etc/ssl/certs
  cp "$BUNDLE" /etc/ssl/certs/ca-certificates.crt
  system_bundle=/etc/ssl/certs/ca-certificates.crt
  # Si después se instala el paquete ca-certificates (apt/apk), regenerará el
  # bundle incluyendo estos ficheros, así que las CAs no se pierden.
  mkdir -p /usr/local/share/ca-certificates
  cp "$work"/*.crt /usr/local/share/ca-certificates/
fi

# Java: importa en el cacerts de la JVM si existe.
if command -v keytool >/dev/null 2>&1; then
  for crt in "$work"/*.crt; do
    alias="corp-$(basename "$crt" .crt)"
    keytool -importcert -noprompt -cacerts -storepass changeit \
      -alias "$alias" -file "$crt" >/dev/null 2>&1 || true
  done
fi

rm -rf "$work"
echo "install-ca: CAs instaladas (bundle del sistema: $system_bundle)"
