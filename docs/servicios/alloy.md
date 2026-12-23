# Grafana Alloy: recolector de telemetría

## Qué es
[Grafana Alloy](https://grafana.com/oss/alloy-opentelemetry-collector/) es un
recolector de telemetría que combina componentes de Prometheus, Loki y
OpenTelemetry Collector. Sucede a Grafana Agent y Promtail. Se configura con
un lenguaje declarativo de componentes conectados entre sí.

## Para qué se usa aquí
Es el **punto de entrada único de telemetría** de los proyectos:
1. **Logs** de todos los contenedores del host → Loki.
2. **Métricas** de los contenedores con labels `prometheus.io/*` → Prometheus
   (*remote write*).
3. **Receptor OTLP** (gRPC 4317, HTTP 4318) para métricas y logs de
   aplicaciones instrumentadas con OpenTelemetry → Prometheus y Loki.

Descubre los contenedores a través de **socket-proxy**, en solo lectura.

## Acceso
| Qué | Dirección |
|---|---|
| OTLP gRPC | `alloy:4317` (`infra-shared`) |
| OTLP HTTP | `http://alloy:4318` (`infra-shared`) |
| UI de depuración (basic auth) | `https://alloy.pre.localhost`: grafo de componentes, objetivos y estado |

## Configuración
| Fichero / variable | Uso |
|---|---|
| `config/alloy/config.alloy` | Pipeline completo |
| `ALLOY_VERSION`, `ALLOY_MEMORY_LIMIT` | Imagen y memoria |
| `ALLOY_ENVIRONMENT` (en compose: `pre`) | Etiqueta `environment` de los logs |

Componentes:

```mermaid
flowchart LR
  dd[discovery.docker] --> rl[discovery.relabel logs] --> lsd[loki.source.docker] --> lp[loki.process] --> lw[loki.write]
  dd --> rm[discovery.relabel metrics] --> ps[prometheus.scrape] --> rw[prometheus.remote_write]
  otlp[otelcol.receiver.otlp] --> b[otelcol.processor.batch] --> ep[otlphttp → Prometheus] & el[otlphttp → Loki]
```

Se ejecuta con `--stability.level=generally-available`: no se pueden usar
componentes experimentales sin cambiar esa opción.

## Cómo añadir elementos

### Métricas de un contenedor por labels
```yaml
services:
  api:
    labels:
      prometheus.io/scrape: "true"     # obligatorio
      prometheus.io/port: "8080"       # puerto de métricas
      prometheus.io/path: /metrics     # opcional
      prometheus.io/job: miapp-api     # opcional (por defecto, el nombre del servicio)
    networks: [infra-shared]           # obligatorio: se usa la IP de esta red
```
Las series llegan con `job`, `instance` (nombre del contenedor) y `compose_project`.
Cada 15 s se refresca el descubrimiento, así que no hay que reiniciar nada.

### Excluir los logs de un contenedor
```yaml
labels:
  logging: "false"
```

### OTLP
Variables estándar del SDK de OpenTelemetry (ya incluidas en `projects/<p>.env`):
```bash
OTEL_EXPORTER_OTLP_ENDPOINT=http://alloy:4318
OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
OTEL_SERVICE_NAME=miapp-api
OTEL_RESOURCE_ATTRIBUTES=service.namespace=miapp,deployment.environment=pre
OTEL_TRACES_EXPORTER=none          # el entorno no tiene backend de trazas
OTEL_METRICS_EXPORTER=otlp
OTEL_LOGS_EXPORTER=otlp
```
Java (agente de OpenTelemetry):
```dockerfile
ADD https://github.com/open-telemetry/opentelemetry-java-instrumentation/releases/latest/download/opentelemetry-javaagent.jar /otel.jar
ENV JAVA_TOOL_OPTIONS="-javaagent:/otel.jar"
```
Node: `@opentelemetry/auto-instrumentations-node` con
`node --require @opentelemetry/auto-instrumentations-node/register app.js`.
Python: `opentelemetry-distro`, con `opentelemetry-bootstrap -a install` y
`opentelemetry-instrument python app.py`.

> Si una aplicación envía logs por OTLP **y** también los escribe en stdout,
> se duplicarán en Loki. Elige una vía o excluye el contenedor con `logging=false`.

### Un nuevo pipeline (por ejemplo, trazas)
El entorno no incluye un backend de trazas. Para añadir Tempo:
1. Añade el servicio `tempo` a `compose/observability.yml`.
2. En `config.alloy`, añade `otelcol.exporter.otlp "tempo" { client { endpoint = "tempo:4317" tls { insecure = true } } }`
   y `traces = [otelcol.processor.batch.default.input]` en el receptor, más
   `traces = [otelcol.exporter.otlp.tempo.input]` en el *batch*.
3. Añade el datasource en `config/grafana/provisioning/datasources/`.

Recarga en caliente tras editar `config.alloy`:
```bash
docker compose exec alloy wget -qO- -Y off --post-data='' http://127.0.0.1:12345/-/reload
# o: make restart S=alloy
```

## Ejemplos
```bash
# Enviar una métrica OTLP de prueba en JSON
curl -s -X POST http://alloy:4318/v1/metrics -H 'Content-Type: application/json' -d '{
 "resourceMetrics":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"prueba"}}]},
 "scopeMetrics":[{"metrics":[{"name":"prueba_total","sum":{"aggregationTemporality":2,"isMonotonic":true,
 "dataPoints":[{"asInt":"1","timeUnixNano":"'$(date +%s%N)'"}]}}]}]}]}'
# En Prometheus: prueba_total{job="prueba"}
```

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| No aparecen logs de un contenedor | ¿Tiene `logging=false`? ¿socket-proxy está sano? Revisa `loki.source.docker` en la UI |
| No aparecen métricas | El contenedor no está en `infra-shared`, falta `prometheus.io/port` o el puerto no es el de las métricas. Revisa `prometheus.scrape.containers` en la UI |
| Componente en rojo en la UI | Al pinchar en él se ven el error y los argumentos evaluados |
| Métricas OTLP con nombres distintos | Prometheus traduce los nombres OTLP (puntos → `_`, sufijos de unidad y `_total`) |

## Referencias
- https://grafana.com/docs/alloy/latest/
- Referencia de componentes: https://grafana.com/docs/alloy/latest/reference/components/
- OpenTelemetry: https://opentelemetry.io/docs/languages/
