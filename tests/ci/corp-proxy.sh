#!/usr/bin/env bash
# Prueba del soporte de red corporativa con mitmproxy como proxy con
# inspección TLS (CA desconocida):
#   1. Sin su CA en certs/corporate, los contenedores NO pueden salir por HTTPS
#   2. Con la CA (make certs), los contenedores salen por el proxy (Go y curl)
#   3. NO_PROXY: el tráfico interno no pasa por el proxy
#   4. freshclam recibe la configuración de proxy derivada de HTTPS_PROXY
#   5. Un build con docker/corp-ca funciona detrás del proxy
# ATENCIÓN: modifica .env (proxy) y certs/corporate; pensado para CI.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$ROOT_DIR" || exit 1

cp_() { docker compose --project-directory "$ROOT_DIR" -f docker-compose.yml -f tests/ci/corp-proxy.yml "$@"; }
MITM_CA=/home/mitmproxy/.mitmproxy/mitmproxy-ca-cert.pem
URL=https://grafana.com/api/dashboards/1860

step "Preparación"
sed -i -e 's|^HTTP_PROXY=.*|HTTP_PROXY=http://mitmproxy:8080|' \
       -e 's|^HTTPS_PROXY=.*|HTTPS_PROXY=http://mitmproxy:8080|' .env
cp_ up -d mitmproxy >/dev/null 2>&1
check "mitmproxy genera su CA" retry 30 2 cp_ exec -T mitmproxy test -s "$MITM_CA"

step "1. Sin la CA corporativa"
cp_ up -d --no-deps rustfs >/dev/null 2>&1
check "curl (rustfs) falla: certificado no confiable" bash -c \
  "! docker compose exec -T rustfs curl -fsS -o /dev/null $URL 2>&1"
check "el error es de certificado" bash -c \
  "docker compose exec -T rustfs curl -fsS -o /dev/null $URL 2>&1 | grep -qiE 'certificate|SSL'"

step "2. Con la CA corporativa en certs/corporate"
cp_ cp "mitmproxy:${MITM_CA}" certs/corporate/mitmproxy.crt >/dev/null
check "make certs incluye la CA corporativa" bash -c "scripts/certs.sh | grep -q '1 corporativas'"
cp_ up -d --no-deps --force-recreate rustfs >/dev/null 2>&1
check "curl (rustfs, Alpine) sale por el proxy" retry 3 5 \
  compose exec -T rustfs curl -fsS -o /dev/null "$URL"
# Los healthchecks (wget a 127.0.0.1) no deben pasar por el proxy
check "servicios healthy con proxy (caddy, prometheus, alertmanager, grafana)" \
  cp_ up -d --wait --wait-timeout 300 caddy prometheus alertmanager grafana
check "Go (grafana cli) sale por el proxy" retry 3 5 \
  compose exec -T grafana grafana cli plugins list-remote
check "el proxy vio el tráfico a grafana.com" bash -c \
  "docker compose -f docker-compose.yml -f tests/ci/corp-proxy.yml logs mitmproxy | grep -q 'grafana.com'"

step "3. NO_PROXY"
GRAFANA_AUTH="$(env_get GRAFANA_ADMIN_USER):$(env_get GRAFANA_ADMIN_PASSWORD)"
check "Grafana consulta Prometheus" bash -c \
  "docker compose exec -T grafana wget -q -Y off -O - 'http://$GRAFANA_AUTH@127.0.0.1:3000/api/datasources/proxy/uid/prometheus/api/v1/query?query=up' | grep -q success"
check "el tráfico interno no pasó por el proxy" bash -c \
  "! docker compose -f docker-compose.yml -f tests/ci/corp-proxy.yml logs mitmproxy | grep -qE 'prometheus:9090|loki:3100'"

step "4. ClamAV (freshclam)"
conf="$(cp_ run --rm --no-deps clamav sh -c 'grep -E "^HTTPProxy(Server|Port) " /etc/clamav/freshclam.conf' 2>/dev/null)"
check "freshclam.conf: HTTPProxyServer mitmproxy" grep -q 'HTTPProxyServer mitmproxy' <<<"$conf"
check "freshclam.conf: HTTPProxyPort 8080"        grep -q 'HTTPProxyPort 8080' <<<"$conf"

step "5. Build detrás del proxy (docker/corp-ca)"
check "docker build con install-ca.sh + HTTPS vía proxy" docker build --network host \
  --build-arg HTTP_PROXY=http://127.0.0.1:8080 --build-arg HTTPS_PROXY=http://127.0.0.1:8080 \
  --build-context corp-ca=docker/corp-ca --build-context corp-certs=certs/generated \
  -f tests/ci/Dockerfile.corp-build -t entorno-pre/ci-corp-build tests/ci

summary
