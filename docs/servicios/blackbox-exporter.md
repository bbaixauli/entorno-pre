# blackbox-exporter: sondas activas

## Qué es
[blackbox_exporter](https://github.com/prometheus/blackbox_exporter) es el
exporter oficial de Prometheus para **sondear desde fuera** un servicio:
peticiones HTTP(S), conexiones TCP, ICMP, DNS o gRPC. Para cada sonda devuelve
métricas como `probe_success`, la duración por fases o la caducidad del
certificado TLS.

## Para qué se usa aquí
- Comprobar que cada servicio **responde de verdad**, incluidos los que no
  publican métricas (Portainer, pgAdmin, Dozzle, Homepage, Redis Commander) y
  los puertos de Postgres, Redis, ClamAV y SMTP.
- Validar las URLs públicas `https://*.DOMAIN` igual que un navegador: pasan
  por Caddy y el certificado se valida con la CA local.
- Ofrecer a los proyectos sondas declarativas con una simple label.

Las alertas basadas en estas sondas se definen en la issue de alertas
centralizadas. Uptime Kuma sigue disponible para las comprobaciones manuales y
las páginas de estado ([uptime-kuma.md](uptime-kuma.md)).

## Acceso
| Qué | Dirección |
|---|---|
| Exporter (interno) | `http://blackbox-exporter:9115` (`/probe`, `/metrics`, `/-/healthy`) |
| Resultados | Prometheus/Grafana: `probe_success{job="probe"}` |

## Cómo funciona

```mermaid
flowchart LR
  c[contenedor con labels probe.*] -.labels.-> a[Alloy discovery.docker]
  a -->|/probe?target=...&module=...| b[blackbox-exporter]
  b -->|HTTP o TCP| t[objetivo]
  a -->|remote write| p[Prometheus]
```

1. Cada contenedor declara sus sondas con labels.
2. Alloy las descubre (cada 15 s) y llama a
   `blackbox-exporter:9115/probe?target=<objetivo>&module=<módulo>` cada 30 s.
3. Las métricas llegan a Prometheus con `job="probe"`, `instance=<objetivo>`,
   `module`, `compose_project` y `service`.

Solo se sondean los contenedores **en marcha**. Si un servicio desaparece, lo
detecta la supervisión de contenedores y no la sonda.

## Configuración
| Fichero / variable | Uso |
|---|---|
| `compose/monitoring.yml` | Servicio (redes `shared` y `backend`, `extends: corp` para confiar en la CA local) |
| `config/blackbox/blackbox.yml` | Módulos de sonda |
| `config/alloy/config.alloy` | Descubrimiento (`discovery.relabel "probe_*"`, `prometheus.scrape "probes"`) |
| `BLACKBOX_EXPORTER_VERSION` | Imagen `prom/blackbox-exporter` |

Labels de los contenedores:

| Label | Módulo | Ejemplo |
|---|---|---|
| `probe.http` | `http_2xx` (o el de `probe.module`) | `https://miapp.pre.localhost/health` |
| `probe.tcp` | `tcp_connect` | `miapp-db:5432` |
| `probe.module` | sustituye al módulo de `probe.http` | `http_2xx_or_auth` |

Módulos incluidos:

| Módulo | Comprueba |
|---|---|
| `http_2xx` | HTTP(S) con respuesta 2xx; sigue redirecciones y valida el certificado |
| `http_2xx_or_auth` | Igual, pero acepta también 401/403: sirve para URLs protegidas en las que solo interesa comprobar TLS y el proxy |
| `tcp_connect` | Que el puerto acepta conexiones |

Sondas de la infraestructura: Postgres, Redis, ClamAV y SMTP de Mailpit por
TCP. Keycloak, RustFS, Grafana, Portainer, pgAdmin y Uptime Kuma por su URL
pública. Prometheus, Alertmanager, Loki, Alloy, Mailpit, Homepage, Dozzle y
Redis Commander por su URL interna: sus URLs públicas tienen basic auth y no
probarían el servicio.

## Cómo añadir elementos

### Una sonda para un servicio de un proyecto
```yaml
services:
  web:
    labels:
      probe.http: "https://miapp.pre.localhost/health"   # pasa por Caddy y valida el certificado
  db:
    labels:
      probe.tcp: "db:5432"                               # nombre resoluble desde infra-shared
    networks: [default, infra-shared]
```
Si el objetivo es un nombre de contenedor, el contenedor debe estar en
`infra-shared` para que blackbox-exporter lo resuelva. Las URLs
`https://*.DOMAIN` se resuelven siempre a Caddy.

### Un módulo nuevo
```yaml
# config/blackbox/blackbox.yml
modules:
  http_json_ok:
    prober: http
    timeout: 10s
    http:
      fail_if_body_not_matches_regexp: ['"status":\s*"UP"']
```
Reinicia el servicio (`make restart S=blackbox-exporter`) y úsalo con
`probe.module: http_json_ok`.

## Ejemplos
Consultas PromQL útiles:

```promql
probe_success == 0                                          # sondas fallando
probe_success{compose_project="miapp"}                      # estado de un proyecto
probe_duration_seconds{service="keycloak"}                  # latencia de la sonda
(probe_ssl_earliest_cert_expiry - time()) / 86400           # días hasta que caduca cada certificado
probe_http_status_code{job="probe"}                         # último código HTTP
```

```bash
# Probar una sonda a mano desde la red interna
docker compose exec grafana wget -qO- \
  'http://blackbox-exporter:9115/probe?module=http_2xx&target=https://auth.pre.localhost/realms/infra&debug=true'
```

**Dashboard**: *Entorno PRE - Sondas* (estado por sonda, latencia, código HTTP y caducidad de certificados).

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| `probe_success 0` con un error de certificado (`debug=true`) | La CA no está en el bundle: cópiala en `certs/corporate/`, ejecuta `make certs` y reinicia |
| `no such host` | El contenedor objetivo no está en `infra-shared`, o el nombre está mal |
| No aparece la sonda | El contenedor no está en marcha o las labels están mal escritas. Consulta la UI de Alloy (`prometheus.scrape.probes`) |
| Falla por timeout | El objetivo tarda más de 10 s. Crea un módulo con un `timeout` mayor |

## Referencias
- https://github.com/prometheus/blackbox_exporter
- Configuración de módulos: https://github.com/prometheus/blackbox_exporter/blob/master/CONFIGURATION.md
