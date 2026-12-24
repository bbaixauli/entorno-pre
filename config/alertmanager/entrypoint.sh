#!/bin/sh
# Genera la configuración de Alertmanager a partir de la plantilla y arranca
# el binario oficial (los argumentos llegan de `command:`).
#
#   entrypoint.sh [args...]   genera /tmp/alertmanager/alertmanager.yml y arranca
#   entrypoint.sh render      solo genera (make am-check / make am-reload)
#
# Canales opcionales (variables de .env, vacías = desactivado):
#   ALERTS_TEAMS_WEBHOOK_URL   Microsoft Teams (Workflows)
#   ALERTS_EMAIL_TO            correo corporativo (+ ALERTS_EMAIL_*)
#   ALERTS_WEBHOOK_URL         webhook genérico
#   ALERTS_HEARTBEAT_URL       destino de la alerta Watchdog (heartbeat externo)
# Rutas y receptores de proyectos (new-project.sh --alerts-*):
#   PROJECTS_DIR/*.routes.yml y *.receivers.yml; pueden usar ${ALERTS_EMAIL_*}
set -eu

SRC=/etc/alertmanager/alertmanager.tmpl.yml
OUT=/tmp/alertmanager
PROJECTS_DIR="${ALERTMANAGER_PROJECTS_DIR:-/etc/alertmanager/projects}"
mkdir -p "$OUT"
chmod 700 "$OUT"

# secret <fichero> <valor>: los secretos no van en la configuración
secret() { (umask 077; printf '%s' "$2" > "$OUT/$1"); }

enabled=" "
if [ -n "${ALERTS_TEAMS_WEBHOOK_URL:-}" ]; then
  secret teams-url "$ALERTS_TEAMS_WEBHOOK_URL"; enabled="${enabled}teams "
fi
# La contraseña SMTP también la usan los receptores de correo de los proyectos
if [ -n "${ALERTS_EMAIL_USERNAME:-}" ]; then
  secret smtp-password "${ALERTS_EMAIL_PASSWORD:-}"
fi
if [ -n "${ALERTS_EMAIL_TO:-}" ]; then
  enabled="${enabled}email "
  [ -n "${ALERTS_EMAIL_USERNAME:-}" ] && enabled="${enabled}emailauth "
fi
if [ -n "${ALERTS_WEBHOOK_URL:-}" ]; then
  secret webhook-url "$ALERTS_WEBHOOK_URL"; enabled="${enabled}webhook "
fi
if [ -n "${ALERTS_HEARTBEAT_URL:-}" ]; then
  secret heartbeat-url "$ALERTS_HEARTBEAT_URL"; enabled="${enabled}heartbeat "
fi

# Fragmentos de proyectos (sangría de 4 espacios para rutas y 2 para receptores)
indent() { sed -e "s/^/$1/"; }
routes="$OUT/project-routes.yml"; receivers="$OUT/project-receivers.yml"
: > "$routes"; : > "$receivers"
for f in "$PROJECTS_DIR"/*.routes.yml; do
  [ -f "$f" ] && indent '    ' < "$f" >> "$routes"
done
for f in "$PROJECTS_DIR"/*.receivers.yml; do
  [ -f "$f" ] && indent '  ' < "$f" >> "$receivers"
done
[ -s "$routes" ] && enabled="${enabled}projects "

# Escapa un valor para el reemplazo de sed
esc() { printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'; }

awk -v enabled="$enabled" -v routes="$routes" -v receivers="$receivers" '
  /^# >>> !?[a-z]+$/ {
    blk = $3; neg = (substr(blk, 1, 1) == "!"); if (neg) blk = substr(blk, 2)
    on = index(enabled, " " blk " ") > 0; keep = neg ? !on : on
    depth++; stack[depth] = keep; next
  }
  /^# <<< !?[a-z]+$/ { depth--; next }
  {
    for (i = 1; i <= depth; i++) if (!stack[i]) next
    if ($1 == "__PROJECT_ROUTES__") { while ((getline l < routes) > 0) print l; next }
    if ($1 == "__PROJECT_RECEIVERS__") { while ((getline l < receivers) > 0) print l; next }
    print
  }
' "$SRC" | sed \
  -e "s|\${ALERTS_TEAMS_SEVERITIES}|$(esc "${ALERTS_TEAMS_SEVERITIES:-critical|warning}")|g" \
  -e "s|\${ALERTS_EMAIL_SEVERITIES}|$(esc "${ALERTS_EMAIL_SEVERITIES:-critical}")|g" \
  -e "s|\${ALERTS_WEBHOOK_SEVERITIES}|$(esc "${ALERTS_WEBHOOK_SEVERITIES:-critical|warning}")|g" \
  -e "s|\${ALERTS_EMAIL_TO}|$(esc "${ALERTS_EMAIL_TO:-}")|g" \
  -e "s|\${ALERTS_EMAIL_FROM}|$(esc "${ALERTS_EMAIL_FROM:-alertmanager@entorno-pre.local}")|g" \
  -e "s|\${ALERTS_EMAIL_SMARTHOST}|$(esc "${ALERTS_EMAIL_SMARTHOST:-}")|g" \
  -e "s|\${ALERTS_EMAIL_REQUIRE_TLS}|$(esc "${ALERTS_EMAIL_REQUIRE_TLS:-true}")|g" \
  -e "s|\${ALERTS_EMAIL_USERNAME}|$(esc "${ALERTS_EMAIL_USERNAME:-}")|g" \
  > "$OUT/alertmanager.yml"

echo "alertmanager: canales activos: mailpit${enabled% }" | sed 's/  */ /g'

[ "${1:-}" = render ] && exit 0

unset ALERTS_TEAMS_WEBHOOK_URL ALERTS_EMAIL_PASSWORD ALERTS_WEBHOOK_URL ALERTS_HEARTBEAT_URL
exec /bin/alertmanager --config.file="$OUT/alertmanager.yml" "$@"
