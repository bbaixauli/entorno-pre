# Prometheus: métricas y alertas

## Qué es
[Prometheus](https://prometheus.io) es una base de datos de series temporales
y un sistema de monitorización (proyecto graduado de la CNCF). Recoge métricas
por *scrape* HTTP, evalúa reglas de alerta y se consulta con PromQL.

## Para qué se usa aquí
- Hace *scrape* de la infraestructura: exporters, Caddy, Keycloak, Loki,
  Alloy, Grafana, Alertmanager y el propio Prometheus.
- **Recibe** las métricas de los proyectos sin configurar nada en él: Alloy las
  envía por *remote write* (contenedores con labels `prometheus.io/*`) y por
  OTLP.
- Evalúa las reglas de alerta y las envía a Alertmanager.

## Acceso
| Qué | Dirección |
|---|---|
| UI (basic auth) | `https://prometheus.pre.localhost` |
| Interno | `http://prometheus:9090` (solo en `infra-backend`) |
| Remote write | `http://prometheus:9090/api/v1/write` |
| OTLP | `http://prometheus:9090/api/v1/otlp/v1/metrics` |

Los proyectos **no** acceden directamente: envían a Alloy.

## Configuración
| Fichero / variable | Uso |
|---|---|
| `config/prometheus/prometheus.yml` | Jobs de *scrape*, Alertmanager, `external_labels: {environment: pre}` |
| `config/prometheus/rules/*.yml` | Reglas de alerta (y de *recording*) |
| `config/prometheus/entrypoint.sh` | Activa los scrapes opcionales en `/tmp/scrape.d` antes de arrancar (`scrape_config_files`) |
| `config/prometheus/optional/*.yml` | Jobs opcionales: `uptime-kuma.yml` si hay `UPTIME_KUMA_API_KEY` |
| `PROMETHEUS_RETENTION_TIME` / `_SIZE` | 30d / 20GB: se aplica el primer límite que se alcance |
| `PROMETHEUS_MEMORY_LIMIT` | 2G |

Jobs: `prometheus`, `alertmanager`, `node`, `cadvisor`, `postgres`, `redis`,
`caddy`, `keycloak`, `loki`, `alloy` (con `honor_labels`, para las métricas
derivadas de logs como `clamav_*`), `grafana`, `mailpit`, `blackbox-exporter`
y, opcionalmente, `uptime-kuma`. Por *remote write* llegan además las
métricas de los contenedores con labels `prometheus.io/*`, las sondas
(`job="probe"`, [blackbox-exporter.md](blackbox-exporter.md)) y OTLP (RustFS y
proyectos).

Etiquetas comunes: todos los objetivos de la infraestructura llevan
`compose_project="infra"` y `service="<servicio>"`; las métricas de cAdvisor
toman `compose_project` y `service` de las labels de Docker de cada contenedor;
las de los proyectos los traen de Alloy (labels o OTLP, gracias a
`otlp.promote_resource_attributes`). Úsalas en consultas y alertas para
filtrar por proyecto.

Opciones activas: `--web.enable-remote-write-receiver`,
`--web.enable-otlp-receiver`, `--web.enable-lifecycle` (recarga por HTTP) y
`--web.external-url=https://prometheus.${DOMAIN}` (enlaces de las alertas).

Alertas incluidas (`rules/infra.yml`):

| Grupo | Alertas |
|---|---|
| targets | `TargetDown` |
| host | `HostHighCpu`, `HostMemoryLow`, `HostDiskSpaceLow`, `HostDiskSpaceCritical` |
| containers | `ContainerRestarting`, `ContainerMemoryNearLimit` |
| postgres | `PostgresDown`, `PostgresTooManyConnections`, `PostgresDeadlocks` |
| redis | `RedisDown`, `RedisMemoryHigh`, `RedisRejectedConnections` |
| monitoring | `PrometheusConfigReloadFailed`, `AlertmanagerNotificationsFailing` |

## Cómo añadir elementos

### Métricas de un proyecto (recomendado: sin tocar Prometheus)
```yaml
services:
  api:
    labels:
      prometheus.io/scrape: "true"
      prometheus.io/port: "8080"
      prometheus.io/path: /actuator/prometheus   # opcional, por defecto /metrics
      prometheus.io/job: miapp-api               # opcional, por defecto el nombre del servicio
    networks: [infra-shared]
```
Ver [alloy.md](alloy.md).

### Un job estático (servicio de la infraestructura o externo)
```yaml
# config/prometheus/prometheus.yml
  - job_name: miservicio
    metrics_path: /metrics
    static_configs:
      - targets: ["miservicio:8080"]
```
```bash
make prom-reload     # valida con promtool y recarga
```
Un objetivo fuera de Docker solo es alcanzable si Prometheus puede llegar a él
(Prometheus está solo en `infra-backend`). Para el host, usa
`host.docker.internal` con `extra_hosts: ["host.docker.internal:host-gateway"]`.

### Una regla de alerta
```yaml
# config/prometheus/rules/miapp.yml
groups:
  - name: miapp
    rules:
      - alert: MiappErrores5xx
        expr: |
          sum(rate(http_server_requests_seconds_count{job="miapp-api", status=~"5.."}[5m]))
            / sum(rate(http_server_requests_seconds_count{job="miapp-api"}[5m])) > 0.05
        for: 10m
        labels:
          severity: warning
        annotations:
          summary: "miapp-api: más del 5 % de respuestas 5xx"
```
```bash
make prom-reload
```

## Ejemplos de PromQL
```promql
up == 0                                                    # objetivos caídos
sum by (name) (rate(container_cpu_usage_seconds_total{name!=""}[5m]))   # CPU por contenedor
sum by (service) (container_memory_working_set_bytes{compose_project="infra"})   # memoria de la infraestructura
sum by (service) (rate(container_cpu_usage_seconds_total{compose_project="miapp"}[5m]))  # CPU de un proyecto
sum by (host) (rate(caddy_http_requests_total[5m]))        # peticiones por vhost en Caddy
histogram_quantile(0.95, sum by (le, host) (rate(caddy_http_request_duration_seconds_bucket[5m])))
pg_stat_database_numbackends{datname="miapp"}              # conexiones a la BBDD de un proyecto
redis_connected_clients
```

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| Un objetivo aparece `DOWN` en *Status → Targets* | Puerto o red incorrectos. El error se ve en la propia página |
| No llegan las métricas de un proyecto | Revisa las labels, la red `infra-shared` y la UI de Alloy (`prometheus.scrape.containers`) |
| `out of order samples` en remote write | Hay dos emisores con la misma serie. Revisa los `job`/`instance` duplicados |
| Disco lleno | Baja `PROMETHEUS_RETENTION_SIZE`. Busca las series con más cardinalidad en *Status → TSDB Status* |

## Referencias
- https://prometheus.io/docs/
- PromQL: https://prometheus.io/docs/prometheus/latest/querying/basics/
- Reglas: https://prometheus.io/docs/prometheus/latest/configuration/alerting_rules/
