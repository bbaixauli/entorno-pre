#!/bin/sh
# Wrapper del entrypoint oficial de ClamAV (/init).
#
# El entrypoint oficial vuelca las variables FRESHCLAM_CONF_<Opción> en
# freshclam.conf, pero una variable vacía genera una línea inválida. Aquí solo
# se exportan cuando hay valor:
#   - Proxy: se deriva de HTTPS_PROXY / HTTP_PROXY (http://[user:pass@]host[:port])
#   - Mirror privado de firmas: CLAMAV_PRIVATE_MIRROR (redes sin salida a Internet)
set -eu

# Decodifica %XX (las credenciales del proxy suelen ir codificadas en la URL)
urldecode() {
  printf '%s' "$1" | awk '
    BEGIN { hex = "0123456789abcdef" }
    {
      out = ""; s = $0
      while (match(s, /%[0-9A-Fa-f][0-9A-Fa-f]/)) {
        h = tolower(substr(s, RSTART + 1, 2))
        out = out substr(s, 1, RSTART - 1) sprintf("%c", (index(hex, substr(h, 1, 1)) - 1) * 16 + index(hex, substr(h, 2, 1)) - 1)
        s = substr(s, RSTART + 3)
      }
      printf "%s", out s
    }'
}

proxy="${HTTPS_PROXY:-${HTTP_PROXY:-}}"
if [ -n "$proxy" ]; then
  hostport="${proxy#*://}"
  hostport="${hostport%%/*}"
  case "$hostport" in
    *@*)
      cred="${hostport%@*}"
      hostport="${hostport##*@}"
      FRESHCLAM_CONF_HTTPProxyUsername="$(urldecode "${cred%%:*}")"
      export FRESHCLAM_CONF_HTTPProxyUsername
      case "$cred" in
        *:*)
          FRESHCLAM_CONF_HTTPProxyPassword="$(urldecode "${cred#*:}")"
          export FRESHCLAM_CONF_HTTPProxyPassword
          ;;
      esac
      ;;
  esac
  case "$hostport" in
    *:*) host="${hostport%:*}"; port="${hostport##*:}" ;;
    *) host="$hostport"; port=80 ;;
  esac
  export FRESHCLAM_CONF_HTTPProxyServer="$host"
  export FRESHCLAM_CONF_HTTPProxyPort="$port"
  echo "clamav: freshclam usará el proxy ${host}:${port}"
fi

if [ -n "${CLAMAV_PRIVATE_MIRROR:-}" ]; then
  export FRESHCLAM_CONF_PrivateMirror="$CLAMAV_PRIVATE_MIRROR"
  echo "clamav: mirror privado de firmas ${CLAMAV_PRIVATE_MIRROR}"
fi

exec /init "$@"
