#!/usr/bin/env bash
# Muestra cómo confiar en la CA local del entorno (certificados de *.DOMAIN)
# en el sistema operativo y en los navegadores. No ejecuta nada con sudo.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CA="${ROOT_DIR}/certs/local/root.crt"
[[ -f "$CA" ]] || die "No existe la CA local. Ejecuta antes: make certs"

domain="$(env_get DOMAIN pre.localhost)"
fp="$(openssl x509 -noout -fingerprint -sha256 -in "$CA" | cut -d= -f2)"
subject="$(openssl x509 -noout -subject -in "$CA" | sed 's/^subject=//')"

cat <<EOF
CA local del entorno
  Fichero : ${CA}
  Sujeto  : ${subject}
  SHA-256 : ${fp}

Firma los certificados de https://*.${domain}. Para que el navegador y las
herramientas del host confíen en ellos, instálala en el almacén del sistema:

  Arch / CachyOS / Manjaro:
    sudo trust anchor --store "${CA}"

  Debian / Ubuntu:
    sudo cp "${CA}" /usr/local/share/ca-certificates/entorno-pre-local-ca.crt
    sudo update-ca-certificates

  Fedora / RHEL:
    sudo cp "${CA}" /etc/pki/ca-trust/source/anchors/entorno-pre-local-ca.crt
    sudo update-ca-trust

  macOS:
    sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "${CA}"

  Windows (PowerShell como administrador):
    Import-Certificate -FilePath root.crt -CertStoreLocation Cert:\\LocalMachine\\Root

Navegadores:
  - Chrome/Chromium/Edge usan el almacén del sistema (en Linux, también NSS:
      certutil -d sql:\$HOME/.pki/nssdb -A -t "C,," -n "entorno-pre" -i "${CA}").
  - Firefox: Ajustes > Privacidad y seguridad > Certificados > Ver certificados >
    Autoridades > Importar (o activa security.enterprise_roots.enabled).

Comprobación:
  curl -I https://${domain}
EOF
