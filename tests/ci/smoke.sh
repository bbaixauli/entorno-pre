#!/usr/bin/env bash
# Pruebas de humo sobre el entorno arrancado (salvo ClamAV, ver clamav.sh).
# Requiere: entorno levantado con `docker compose up --wait`, curl, jq.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$ROOT_DIR" || exit 1

GRAFANA_AUTH="$(env_get GRAFANA_ADMIN_USER):$(env_get GRAFANA_ADMIN_PASSWORD)"
D="$DOMAIN"

# --------------------------------------------------------------------------------
step "Estado de los contenedores"
unhealthy() {
  compose ps --format json | jq -rs 'flatten | .[] | select(.Service != "clamav")
    | select(.State != "running" or (.Health != "" and .Health != "healthy")) | "\(.Service): \(.State) \(.Health)"'
}
out="$(unhealthy)"
if [[ -z "$out" ]]; then ok "todos los servicios running/healthy"; PASSED=$((PASSED + 1))
else printf '%s ✘ %s servicios con problemas:\n%s\n' "$C_ERR" "$C_OFF" "$out"; FAILED=$((FAILED + 1)); fi

# Receptor HTTP de prueba para los canales de alerta (Teams, webhook y heartbeat
# apuntan a él en la CI): registra la ruta y el cuerpo de cada POST. Se arranca
# al principio para que reciba el Watchdog mientras corren las demás pruebas.
docker rm -f ci-receiver >/dev/null 2>&1
docker run -d --name ci-receiver --network infra-backend --entrypoint python3 \
  "$(image_of pgadmin)" -u -c '
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        print(self.path, body.decode("utf-8", "replace").replace("\n", " "), flush=True)
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers()
        self.wfile.write(b"{}")
    def log_message(self, *args):
        pass
http.server.HTTPServer(("", 8080), H).serve_forever()
' >/dev/null

# --------------------------------------------------------------------------------
step "Proxy HTTPS (Caddy + CA local)"
check "http -> https (308)"                 expect_code 308 "http://${D}/"
check "portal sin credenciales -> 401"      expect_code 401 "https://${D}/"
check "portal (Homepage) con basic auth"    expect_code 200 "https://${D}/" -u "$BASIC_AUTH"
check "basic auth incorrecta -> 401"        expect_code 401 "https://prometheus.${D}/-/healthy" -u admin:mal
check "prometheus"                          expect_code 200 "https://prometheus.${D}/-/healthy" -u "$BASIC_AUTH"
check "alertmanager"                        expect_code 200 "https://alertmanager.${D}/-/healthy" -u "$BASIC_AUTH"
check "mailpit"                             expect_code 200 "https://mail.${D}/livez" -u "$BASIC_AUTH"
check "alloy"                               expect_code 200 "https://alloy.${D}/-/ready" -u "$BASIC_AUTH"
check "dozzle"                              expect_code 200 "https://logs.${D}/" -u "$BASIC_AUTH"
check "redis commander"                     expect_code 200 "https://redis.${D}/" -u "$BASIC_AUTH"
check "keycloak"                            expect_code 200 "https://auth.${D}/realms/master"
check "grafana"                             expect_code 200 "https://grafana.${D}/api/health"
check "s3 (rustfs)"                         expect_code 200 "https://s3.${D}/health"
check "consola s3: navegador redirigido a la UI" expect_code 302 "https://s3-console.${D}/" -H 'Accept: text/html'
check "consola s3: UI"                      expect_code 200 "https://s3-console.${D}/rustfs/console/index.html"
check "portainer"                           expect_code 200 "https://portainer.${D}/api/system/status"
check "pgadmin"                             expect_code 200 "https://pgadmin.${D}/misc/ping"
check "uptime kuma"                         expect_code "200|30[0-9]" "https://status.${D}/"
check "cabecera HSTS" bash -c "curl -sS -I --cacert '$CA' --resolve 'grafana.${D}:443:127.0.0.1' 'https://grafana.${D}/api/health' | grep -qi strict-transport-security"

# --------------------------------------------------------------------------------
step "Prometheus"
targets_ok() {
  local total down
  total="$(prom_q 'count(up)')"; down="$(prom_q 'count(up == 0) or vector(0)')"
  [[ "$total" -ge "$MIN_TARGETS" && "$down" == "0" ]] || { echo "targets: $total, caídos: $down"; https -u "$BASIC_AUTH" -G "https://prometheus.${D}/api/v1/query" --data-urlencode 'query=up == 0' | jq -c '.data.result[].metric'; return 1; }
}
# Con Podman (compose/podman.yml) no hay cAdvisor: un objetivo menos
if compose config --services | grep -qx cadvisor; then HAS_CADVISOR=true MIN_TARGETS=13; else HAS_CADVISOR=false MIN_TARGETS=12; fi
check "todos los targets up (>= $MIN_TARGETS)" retry 20 10 targets_ok
check "reglas de alerta cargadas (17 grupos)" bash -c \
  "test \"\$(curl -sS --cacert '$CA' --resolve 'prometheus.${D}:443:127.0.0.1' -u '$BASIC_AUTH' https://prometheus.${D}/api/v1/rules | jq '.data.groups | length')\" -ge 17"

# Contenedor de "proyecto" con labels de scrape -> Alloy -> remote write
docker run -d --rm --name ci-metrics --network infra-shared \
  -l prometheus.io/scrape=true -l prometheus.io/port=9100 -l com.docker.compose.project=ci \
  -l probe.http=http://ci-metrics:9100/metrics \
  "$(image_of node-exporter)" >/dev/null
scraped() { [[ "$(prom_q 'up{instance="ci-metrics"}')" == "1" ]]; }
check "Alloy scrapea contenedores etiquetados (remote write)" retry 18 10 scraped
check "sonda declarada con la label probe.http en un proyecto" retry 12 10 \
  prom_ge 'probe_success{instance="http://ci-metrics:9100/metrics", compose_project="ci"}' 1
docker rm -f ci-metrics >/dev/null 2>&1

# Sondas de la infraestructura (labels probe.* en compose; ClamAV va aparte)
probes_ok() {
  local total failing
  total="$(prom_q 'count(probe_success{compose_project="infra"})')"
  failing="$(prom_q 'count(probe_success{compose_project="infra"} == 0) or vector(0)')"
  [[ "$total" -ge 17 && "$failing" == 0 ]] || {
    echo "sondas: $total, fallando: $failing"
    https -u "$BASIC_AUTH" -G "https://prometheus.${D}/api/v1/query" \
      --data-urlencode 'query=probe_success{compose_project="infra"} == 0' | jq -c '.data.result[].metric.instance'
    return 1
  }
}
check "sondas de infra correctas (>= 17)" retry 20 10 probes_ok
# Caddy emite certificados de 12 h con su CA interna y los renueva solo
check "sonda HTTPS valida el certificado de la CA local" \
  prom_ge 'probe_ssl_earliest_cert_expiry{service="grafana"} - time()' 600

step "Métricas de los servicios"
check "mailpit: métricas" retry 6 10 prom_ge 'count(mailpit_messages{compose_project="infra"})' 1
check "rustfs: métricas OTLP con compose_project" retry 12 10 \
  prom_ge 'count({__name__=~"rustfs_.+", compose_project="infra"})' 1

# --------------------------------------------------------------------------------
step "Logs (Alloy -> Loki, consultados vía Grafana)"
loki_q() {
  https -u "$GRAFANA_AUTH" -G "https://grafana.${D}/api/datasources/proxy/uid/loki/loki/api/v1/query" \
    --data-urlencode "query=$1" | jq -r '.data.result[0].value[1] // "0"'
}
has_logs() { local n; n="$(loki_q "$1")"; [[ "${n%.*}" -gt 0 ]] || { echo "0 líneas para $1"; return 1; }; }
check "logs de contenedores de infra" retry 12 10 has_logs 'sum(count_over_time({compose_project="infra"}[15m]))'
check "logs de keycloak con label service" retry 6 10 has_logs 'sum(count_over_time({service="keycloak"}[15m]))'

otlp_payload='{"resourceLogs":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"ci-otlp"}}]},"scopeLogs":[{"logRecords":[{"severityText":"INFO","body":{"stringValue":"hola desde OTLP"}}]}]}]}'
check "envío OTLP a alloy:4318" compose exec -T grafana wget -q -O /dev/null \
  --header 'Content-Type: application/json' --post-data "$otlp_payload" http://alloy:4318/v1/logs
check "log OTLP visible en Loki" retry 12 10 has_logs 'sum(count_over_time({service_name="ci-otlp"}[15m]))'

# --------------------------------------------------------------------------------
step "Etiquetas comunes: level, compose_project y service"
loki_n() { local n; n="$(loki_q "$1")"; echo "${n%.*}"; }
check "postgres: nivel info detectado" retry 6 10 has_logs 'sum(count_over_time({service="postgres", level="info"}[15m]))'
compose exec -T postgres psql -U "$(env_get POSTGRES_ADMIN_USER postgres)" -c 'SELECT 1/0' >/dev/null 2>&1
check "postgres: nivel error detectado" retry 12 10 has_logs 'sum(count_over_time({service="postgres", level="error"}[15m]))'
check "redis: nivel info detectado" retry 6 10 has_logs 'sum(count_over_time({service="redis", level="info"}[15m]))'
no_level_ok() {
  local n; n="$(loki_n 'sum(count_over_time({compose_project="infra", level=""}[15m]))')"
  [[ "$n" == 0 ]] && return 0
  echo "$n líneas sin level; ejemplos:"
  https -u "$GRAFANA_AUTH" -G "https://grafana.${D}/api/datasources/proxy/uid/loki/loki/api/v1/query_range" \
    --data-urlencode 'query={compose_project="infra", level=""}' --data-urlencode limit=10 --data-urlencode since=15m |
    jq -r '.data.result[] | "\(.stream.service): \(.values[0][1][0:200])"'
  return 1
}
check "todas las líneas de infra tienen level" no_level_ok

# Traza de pila: con logging.multiline=true llega como una sola entrada
docker run -d --rm --name ci-multiline --network none \
  -l logging.multiline=true -l com.docker.compose.project=ci-multiline -l com.docker.compose.service=app \
  "$(image_of redis)" sh -c 'sleep 30; printf "2026-12-24 10:00:00 ERROR Fallo procesando\n\tat a.b.C.m(C.java:1)\n\tat a.b.D.m(D.java:2)\nCaused by: java.lang.IllegalStateException: x\n\t... 2 more\n2026-12-24 10:00:01 INFO Siguiente\n"; sleep 600' >/dev/null
multiline_ok() {
  local errors total
  errors="$(loki_n 'sum(count_over_time({compose_project="ci-multiline", level="error"}[15m]))')"
  total="$(loki_n 'sum(count_over_time({compose_project="ci-multiline"}[15m]))')"
  [[ "$errors" == 1 && "$total" == 2 ]] || { echo "entradas: $total (error: $errors), esperado 2 (error: 1)"; return 1; }
}
check "multilínea: traza de pila agrupada en una entrada con level=error" retry 12 10 multiline_ok
docker rm -f ci-multiline >/dev/null 2>&1

# OTLP: service.namespace -> compose_project, service.name -> service, severidad -> level
otlp_res='{"attributes":[{"key":"service.name","value":{"stringValue":"ci-otlp-ns"}},{"key":"service.namespace","value":{"stringValue":"ci-ns"}}]}'
otlp_log='{"resourceLogs":[{"resource":'"$otlp_res"',"scopeLogs":[{"logRecords":[{"severityNumber":17,"severityText":"ERROR","body":{"stringValue":"error desde OTLP"}}]}]}]}'
otlp_metric='{"resourceMetrics":[{"resource":'"$otlp_res"',"scopeMetrics":[{"metrics":[{"name":"ci_otlp_gauge","gauge":{"dataPoints":[{"asInt":"1","timeUnixNano":"'"$(date +%s%N)"'"}]}}]}]}]}'
check "envío OTLP (log) con service.namespace" compose exec -T grafana wget -q -O /dev/null \
  --header 'Content-Type: application/json' --post-data "$otlp_log" http://alloy:4318/v1/logs
check "envío OTLP (métrica) con service.namespace" compose exec -T grafana wget -q -O /dev/null \
  --header 'Content-Type: application/json' --post-data "$otlp_metric" http://alloy:4318/v1/metrics
check "log OTLP con compose_project, service y level" retry 12 10 has_logs \
  'sum(count_over_time({compose_project="ci-ns", service="ci-otlp-ns"} | level="error" [15m]))'
otlp_metric_ok() { [[ "$(prom_q 'count({compose_project="ci-ns", service="ci-otlp-ns"})')" -ge 1 ]]; }
check "métrica OTLP con compose_project y service" retry 12 10 otlp_metric_ok

# 12 objetivos estáticos (cAdvisor recibe compose_project por contenedor)
infra_targets_ok() {
  local n; n="$(prom_q 'count(up{compose_project="infra", service!=""})')"
  [[ "$n" -ge 12 ]] || { echo "objetivos con compose_project=infra: $n (esperado >= 12)"; return 1; }
}
check "objetivos de infra con compose_project y service" infra_targets_ok
cadvisor_ok() { [[ "$(prom_q 'count(container_memory_working_set_bytes{compose_project="infra", service="postgres"})')" -ge 1 ]]; }
if $HAS_CADVISOR; then
  check "cAdvisor: compose_project y service por contenedor" retry 6 10 cadvisor_ok
else
  check "sin cAdvisor (Podman): no aparece como objetivo caído" bash -c "[ \"\$1\" = 0 ]" _ "$(prom_q 'count(up{job="cadvisor"}) or vector(0)')"
fi

# --------------------------------------------------------------------------------
step "Dashboards de Grafana"
dash_count() {
  local n
  n="$(https -u "$GRAFANA_AUTH" "https://grafana.${D}/api/search?tag=entorno-pre&type=dash-db" | jq length)"
  [[ "$n" -ge 6 ]] || { echo "dashboards con la etiqueta entorno-pre: $n (esperado >= 6)"; return 1; }
}
check "dashboards propios cargados (>= 6)" retry 6 10 dash_count

# Ejecuta todas las consultas de los paneles (variables sustituidas por "todo")
# contra Prometheus y Loki a través de Grafana: detecta errores de sintaxis
dash_queries_ok() {
  local f="$1" bad=0 ds expr q url end
  end="$(date +%s)"
  while IFS=$'\x1f' read -r ds expr; do
    q="$(sed -e 's/\$__range/1h/g; s/\$__auto/1m/g; s/\$__rate_interval/2m/g; s/\$__interval/1m/g' \
             -e 's/\$project/.+/g; s/\$service/.*/g; s/\$level/.*/g; s/\$search//g' <<<"$expr")"
    case "$ds" in
      prometheus) url="https://grafana.${D}/api/datasources/proxy/uid/prometheus/api/v1/query_range" ;;
      # Loki no admite consultas de logs instantáneas: siempre query_range
      loki)       url="https://grafana.${D}/api/datasources/proxy/uid/loki/loki/api/v1/query_range" ;;
      *) continue ;;
    esac
    if ! https -u "$GRAFANA_AUTH" -G "$url" --data-urlencode "query=$q" --data-urlencode limit=1 \
        --data-urlencode start=$((end - 600)) --data-urlencode end="$end" --data-urlencode step=60 |
        jq -e '.status == "success"' >/dev/null 2>&1; then
      echo "falla ($ds): $q"
      https -u "$GRAFANA_AUTH" -G "$url" --data-urlencode "query=$q" --data-urlencode limit=1 \
        --data-urlencode start=$((end - 600)) --data-urlencode end="$end" --data-urlencode step=60 | head -c 300; echo
      bad=1
    fi
  done < <(jq -r '.panels[] | .targets[]? | select(.expr) | "\(.datasource.uid)\u001f\(.expr | gsub("\n"; " "))"' "$f")
  return "$bad"
}
for f in config/grafana/dashboards/infra/*.json; do
  check "consultas válidas: $(basename "$f")" dash_queries_ok "$f"
done

# --------------------------------------------------------------------------------
step "Keycloak"
check "issuer del realm infra" bash -c \
  "curl -sS --cacert '$CA' --resolve 'auth.${D}:443:127.0.0.1' https://auth.${D}/realms/infra/.well-known/openid-configuration | jq -e '.issuer == \"https://auth.${D}/realms/infra\"'"

kc_token="$(https -X POST "https://auth.${D}/realms/master/protocol/openid-connect/token" \
  -d grant_type=password -d client_id=admin-cli \
  --data-urlencode "username=$(env_get KEYCLOAK_ADMIN_USER)" \
  --data-urlencode "password=$(env_get KEYCLOAK_ADMIN_PASSWORD)" | jq -r .access_token)"
kc_get() { https -H "Authorization: Bearer ${kc_token}" "https://auth.${D}/admin/realms/$1"; }
check "token de administración" test -n "$kc_token" -a "$kc_token" != null
check "placeholders del realm resueltos (redirect de grafana)" bash -c \
  "[ \"\$1\" = 'https://grafana.${D}/login/generic_oauth' ]" _ \
  "$(kc_get 'infra/clients?clientId=grafana' | jq -r '.[0].redirectUris[0]')"
check "usuario INFRA_ADMIN_USER importado" bash -c '[ "$1" = 1 ]' _ \
  "$(kc_get "infra/users?username=$(env_get INFRA_ADMIN_USER)&exact=true" | jq length)"
check "Grafana alcanza https://auth.${D} (alias + CA local)" compose exec -T grafana \
  wget -q -O /dev/null "https://auth.${D}/realms/infra/.well-known/openid-configuration"

# Login OIDC completo: Grafana -> Keycloak -> Grafana
oidc_login() {
  local jar page action user
  jar="$(mktemp)"
  page="$(https -L -c "$jar" -b "$jar" "https://grafana.${D}/login/generic_oauth")"
  action="$(grep -o 'action="[^"]*login-actions/authenticate[^"]*"' <<<"$page" | head -1 | sed -e 's/^action="//' -e 's/"$//' -e 's/&amp;/\&/g')"
  [[ -n "$action" ]] || { echo "no se encontró el formulario de login de Keycloak"; return 1; }
  https -L -c "$jar" -b "$jar" -o /dev/null "$action" \
    --data-urlencode "username=$(env_get INFRA_ADMIN_USER)" \
    --data-urlencode "password=$(env_get INFRA_ADMIN_PASSWORD)" -d credentialId=
  user="$(https -b "$jar" "https://grafana.${D}/api/user")"
  rm -f "$jar"
  jq -e --arg u "$(env_get INFRA_ADMIN_USER)" '.login == $u and .isGrafanaAdmin == true' <<<"$user" >/dev/null ||
    { echo "respuesta /api/user: $user"; return 1; }
}
check "login SSO en Grafana con usuario del realm infra (Server Admin)" oidc_login
check "keycloak: métricas de eventos de usuario (login)" retry 9 10 \
  prom_ge 'sum(keycloak_user_events_total{realm="infra", event="login"})' 1

# --------------------------------------------------------------------------------
step "PostgreSQL y Redis"
check "BBDD keycloak creada en el init" bash -c \
  "[ \"\$(docker compose exec -T postgres psql -U '$(env_get POSTGRES_ADMIN_USER postgres)' -tAc \"select 1 from pg_database where datname='keycloak'\")\" = 1 ]"
check "redis: usuario healthcheck solo PING" bash -c \
  "docker compose exec -T redis redis-cli --no-auth-warning --user healthcheck --pass x ping | grep -q PONG"
check "redis: usuario default deshabilitado" bash -c \
  "! docker compose exec -T redis redis-cli set k v | grep -q OK"
check "redis-exporter autenticado" bash -c "[ \"\$1\" = 1 ]" _ "$(prom_q 'redis_up')"
check "postgres-exporter autenticado" bash -c "[ \"\$1\" = 1 ]" _ "$(prom_q 'pg_up')"

# --------------------------------------------------------------------------------
step "Alta de proyecto (new-project.sh)"
# Con avisos propios: Teams al receptor de prueba y correo por el SMTP
# corporativo (en la CI, Mailpit)
check "new-project.sh demo" scripts/new-project.sh demo \
  --alerts-teams http://ci-receiver:8080/teams-demo --alerts-email equipo-demo@corp.ci
P="projects/demo.env"
pv() { grep -E "^$1=" "$P" | cut -d= -f2-; }
if [[ -f "$P" ]]; then
  check "postgres: demo accede a su BBDD" compose exec -T -e PGPASSWORD="$(pv POSTGRES_PASSWORD)" postgres \
    psql -h 127.0.0.1 -U demo -d demo -c 'create table ci(i int); drop table ci;'
  check "postgres: demo NO accede a la BBDD keycloak" bash -c \
    "! docker compose exec -T -e PGPASSWORD='$(pv POSTGRES_PASSWORD)' postgres psql -h 127.0.0.1 -U demo -d keycloak -c 'select 1' 2>&1"
  check "redis: demo escribe en demo:*" bash -c \
    "docker compose exec -T redis redis-cli --no-auth-warning --user demo --pass '$(pv REDIS_PASSWORD)' set demo:k v | grep -q OK"
  check "redis: demo NO escribe fuera de su prefijo" bash -c \
    "docker compose exec -T redis redis-cli --no-auth-warning --user demo --pass '$(pv REDIS_PASSWORD)' set otro:k v | grep -q NOPERM"
  s3url="http://$(pv S3_ACCESS_KEY):$(pv S3_SECRET_KEY)@127.0.0.1:9000"
  check "s3: demo sube un objeto a su bucket" compose exec -T -e RC_HOST_demo="$s3url" rustfs \
    sh -c 'echo hola > /tmp/ci.txt && rc cp /tmp/ci.txt demo/demo/ci.txt'
  check "s3: demo NO crea otros buckets" bash -c \
    "! docker compose exec -T -e RC_HOST_demo='$s3url' rustfs rc mb demo/otro-bucket >/dev/null 2>&1"
  check "keycloak: realm demo" expect_code 200 "https://auth.${D}/realms/demo/.well-known/openid-configuration"
  before="$(grep -v '^#' "$P")"
  check "new-project.sh es idempotente" scripts/new-project.sh demo
  check "credenciales reutilizadas" bash -c '[ "$1" = "$(grep -v "^#" "$2")" ]' _ "$before" "$P"
  check "avisos del proyecto conservados al repetir el alta" test -s config/alertmanager/projects/demo.receivers.yml
fi

# Observabilidad del proyecto: reglas generadas, cargadas y avisos enrutados
check "reglas de Prometheus del proyecto generadas" test -s config/prometheus/rules/project-demo.yml
check "reglas de Loki del proyecto generadas"       test -s config/loki/rules/fake/project-demo.yml
check "objetivos de scrape del proyecto (plantilla)" test -s config/prometheus/scrape.d/project-demo.yml
prom_group() {
  https -u "$BASIC_AUTH" "https://prometheus.${D}/api/v1/rules" | jq -e --arg g "$1" 'any(.data.groups[]; .name == $g)' >/dev/null ||
    { echo "Prometheus no tiene el grupo $1"; return 1; }
}
loki_group() {
  https -u "$GRAFANA_AUTH" "https://grafana.${D}/api/datasources/proxy/uid/loki/prometheus/api/v1/rules" |
    jq -e --arg g "$1" 'any(.data.groups[]; .name == $g)' >/dev/null || { echo "Loki no tiene el grupo $1"; return 1; }
}
check "prometheus: reglas del proyecto cargadas" retry 6 10 prom_group proyecto-demo
check "loki: reglas del proyecto cargadas"       retry 12 10 loki_group proyecto-demo
check "alertmanager: ruta y receptor del proyecto" bash -c \
  "curl -sS --cacert '$CA' --resolve 'alertmanager.${D}:443:127.0.0.1' -u '$BASIC_AUTH' https://alertmanager.${D}/api/v2/status | jq -r .config.original | grep -q 'receiver: proyecto-demo'"
check "promtool: reglas válidas (incluidas las del proyecto)" compose exec -T prometheus \
  sh -c 'promtool check rules /etc/prometheus/rules/*.yml && promtool test rules /etc/prometheus/tests/*.yml'
check "check-loki-rules.sh (incluidas las del proyecto)" scripts/check-loki-rules.sh

# Regla de prueba del proyecto (for: 0): el aviso va a su correo y a su Teams
cat > config/prometheus/rules/project-demo-ci.yml <<'YAML'
groups:
  - name: proyecto-demo-ci
    rules:
      - alert: DemoCITest
        expr: vector(1)
        labels: {severity: warning, compose_project: demo, service: web}
        annotations: {summary: "Aviso de prueba del proyecto demo"}
YAML
compose exec -T prometheus wget -q -Y off -O /dev/null --post-data='' http://127.0.0.1:9090/-/reload
check "aviso del proyecto en su correo (compose_project=demo)" retry 30 10 \
  mail_ge 'subject:DemoCITest to:equipo-demo@corp.ci' 1
check "aviso del proyecto en Mailpit con compose_project" bash -c \
  'grep -q "Proyecto: demo" <<<"$1"' _ "$(https -u "$BASIC_AUTH" "https://mail.${D}/api/v1/message/$(https -u "$BASIC_AUTH" -G "https://mail.${D}/api/v1/search" --data-urlencode 'query=subject:DemoCITest to:equipo-demo@corp.ci' | jq -r '.messages[0].ID')" | jq -r .Text)"
check "aviso del proyecto en su canal de Teams" retry 6 10 bash -c \
  'docker logs ci-receiver 2>&1 | grep -q "^/teams-demo .*DemoCITest"'
rm -f config/prometheus/rules/project-demo-ci.yml

# Baja: la configuración se retira (los datos se conservan)
check "remove-project.sh demo" scripts/remove-project.sh demo
check "reglas y avisos del proyecto retirados" bash -c \
  '! ls config/prometheus/rules/project-demo.yml config/loki/rules/fake/project-demo.yml config/alertmanager/projects/demo.* 2>/dev/null | grep -q .'
no_prom_group() { ! prom_group "$1" >/dev/null; }
check "prometheus: reglas del proyecto descargadas" retry 6 5 no_prom_group proyecto-demo
check "configuración guardada en projects/demo.baja-*" bash -c 'ls -d projects/demo.baja-* >/dev/null'

# --------------------------------------------------------------------------------
step "Alertas: reglas, canales y entrega"
received() { docker logs ci-receiver 2>&1 | grep -q "^$1 .*$2" || { echo "sin $2 en $1"; docker logs ci-receiver 2>&1 | cut -c1-200 | tail -5; return 1; }; }
am_config_has() {
  https -u "$BASIC_AUTH" "https://alertmanager.${D}/api/v2/status" | jq -r .config.original | grep -q "$1" ||
    { echo "la configuración de Alertmanager no contiene: $1"; return 1; }
}
check "alertmanager: canal Teams activo"        am_config_has 'name: teams'
check "alertmanager: canal correo corporativo"  am_config_has 'name: corporate-email'
check "alertmanager: canal webhook activo"      am_config_has 'name: webhook'
check "alertmanager: secretos fuera de la configuración" bash -c \
  "! curl -sS --cacert '$CA' --resolve 'alertmanager.${D}:443:127.0.0.1' -u '$BASIC_AUTH' https://alertmanager.${D}/api/v2/status | grep -q ci-receiver"
check "Watchdog entregado al heartbeat" retry 30 10 received /heartbeat Watchdog
check "grafana: punto de contacto Alertmanager provisionado" bash -c \
  "curl -sS --cacert '$CA' --resolve 'grafana.${D}:443:127.0.0.1' -u '$GRAFANA_AUTH' https://grafana.${D}/api/v1/provisioning/contact-points | jq -e 'any(.[]; .name == \"Alertmanager\")'"

# Regla temporal de Prometheus que dispara en el acto
cat > config/prometheus/rules/ci-test.yml <<'YAML'
groups:
  - name: ci-test
    rules:
      - alert: CITestAlert
        expr: vector(1)
        labels: {severity: critical, compose_project: ci, service: ci}
        annotations: {summary: "Alerta de prueba de la CI"}
YAML
check "prometheus: recarga con la regla de prueba" compose exec -T prometheus \
  wget -q -Y off -O /dev/null --post-data='' http://127.0.0.1:9090/-/reload

# Regla temporal de Loki sobre un contenedor que escribe errores
cat > config/loki/rules/fake/ci-test.yml <<'YAML'
groups:
  - name: ci-test
    interval: 1m
    rules:
      - alert: CILogAlert
        expr: sum by (compose_project, service) (count_over_time({compose_project="ci-logs", level="error"}[5m])) > 0
        labels: {severity: warning}
        annotations: {summary: "Alerta de prueba de la CI desde logs"}
YAML
docker run -d --rm --name ci-logs --network none \
  -l com.docker.compose.project=ci-logs -l com.docker.compose.service=app \
  "$(image_of redis)" sh -c 'while true; do echo "ERROR fallo de prueba de la CI"; sleep 5; done' >/dev/null

check "mailpit: CITestAlert recibida"                  retry 30 10 mail_ge 'subject:CITestAlert to:alertas@entorno-pre.local' 1
check "correo corporativo: CITestAlert (critical)"     retry 6 10 mail_ge 'subject:CITestAlert to:equipo@corp.ci' 1
mail_text() {
  local id
  id="$(https -u "$BASIC_AUTH" -G "https://mail.${D}/api/v1/search" --data-urlencode "query=$1" | jq -r '.messages[0].ID // empty')"
  [[ -n "$id" ]] && https -u "$BASIC_AUTH" "https://mail.${D}/api/v1/message/${id}" | jq -r .Text
}
check "correo: enlace a los logs en Grafana" bash -c \
  'grep -q "grafana\\.$1/explore" <<<"$2" && grep -q "^Logs: " <<<"$2"' _ "$D" "$(mail_text subject:CITestAlert)"
check "teams: CITestAlert recibida"                    retry 6 10 received /teams CITestAlert
check "webhook: CITestAlert recibida"                  retry 6 10 received /webhook CITestAlert
loki_rules_ok() {
  local n
  n="$(https -u "$GRAFANA_AUTH" "https://grafana.${D}/api/datasources/proxy/uid/loki/prometheus/api/v1/rules" |
    jq '[.data.groups[].name] | length')"
  [[ "$n" -ge 3 ]] || { echo "grupos de reglas en Loki: $n (esperado >= 3)"; return 1; }
}
check "loki: reglas cargadas (infra + prueba)"         retry 12 10 loki_rules_ok
check "loki: reglas de registro en Prometheus (remote write)" retry 18 10 prom_ge 'count(log:lines:rate5m)' 1
check "loki: alerta sobre logs entregada (CILogAlert)" retry 30 10 mail_ge 'subject:CILogAlert' 1
no_mail() { ! mail_ge "$@" >/dev/null; }
check "correo corporativo: warning NO enviada"         no_mail 'subject:CILogAlert to:equipo@corp.ci' 1
docker rm -f ci-logs >/dev/null 2>&1
rm -f config/prometheus/rules/ci-test.yml config/loki/rules/fake/ci-test.yml
compose exec -T prometheus wget -q -Y off -O /dev/null --post-data='' http://127.0.0.1:9090/-/reload

# --------------------------------------------------------------------------------
step "Copia de seguridad"
BK="$(mktemp -d)"
check "backup.sh" scripts/backup.sh "$BK"
for f in postgres.sql.gz redis.rdb redis-users.acl rustfs.tar.gz grafana.tar.gz SHA256SUMS; do
  check "backup contiene $f" test -s "$BK/$f"
done
check "volcado de postgres incluye keycloak" bash -c "gunzip -c '$BK/postgres.sql.gz' | grep -q 'CREATE DATABASE keycloak'"
check "ACL de redis incluye al usuario demo" grep -q '^user demo ' "$BK/redis-users.acl"
check "checksums correctos" bash -c "cd '$BK' && sha256sum -c --quiet SHA256SUMS"

summary
