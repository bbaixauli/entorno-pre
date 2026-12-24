# Loki: logs

## Qué es
[Grafana Loki](https://grafana.com/oss/loki/) es un sistema de agregación de
logs. A diferencia de Elasticsearch, **solo indexa las etiquetas** (labels) y
guarda el contenido comprimido, por lo que es barato de operar. Se consulta
con LogQL desde Grafana.

## Para qué se usa aquí
Almacena los logs de **todos los contenedores del host** (infraestructura y
proyectos), que envía Alloy, y los logs OTLP de las aplicaciones.

## Acceso
| Qué | Dirección |
|---|---|
| Consulta | Grafana → *Explore* → datasource **Loki** (`uid: loki`) |
| Interno | `http://loki:3100` (`/loki/api/v1/push`, `/otlp/v1/logs`, `/ready`, `/metrics`) |

No hay UI propia ni acceso desde los proyectos: envían a través de Alloy.

## Configuración
| Fichero / variable | Uso |
|---|---|
| `config/loki/loki.yml` | Modo monolítico, almacenamiento en disco, esquema v13 TSDB, retención con el *compactor* |
| `LOKI_RETENTION_PERIOD` | 30d (`-config.expand-env=true`) |
| `LOKI_MEMORY_LIMIT` | 1G |

Ajustes relevantes:
- `allow_structured_metadata: true`: los atributos OTLP que no son etiquetas
  se guardan como metadatos consultables.
- `volume_enabled` y `pattern_ingester`: la vista *Logs Drilldown* de Grafana.
- Límites de ingesta: 16 MB/s en total y 8 MB/s por *stream*.
- Ruler conectado a Alertmanager (alertas sobre logs).

## Etiquetas disponibles

| Origen | Etiquetas |
|---|---|
| Contenedores (Alloy) | `container`, `compose_project`, `service`, `stream` (`stdout`/`stderr`), `environment`, `level` |
| OTLP | `compose_project`, `service`, `service_name`, `service_namespace`, `deployment_environment`... (atributos de recurso); `level` como structured metadata |

`level` vale `debug`, `info`, `warn`, `error`, `fatal` o `unknown` (ver
[alloy.md](alloy.md#nivel-de-log-level)). Como filtro de pipeline
(`| level="error"`) funciona igual para etiquetas y structured metadata, así
que vale para logs de contenedores y OTLP a la vez.

> Evita etiquetas de alta cardinalidad (ids de usuario, de petición): cada
> combinación es un *stream*. Para eso están el filtro `|=` y los metadatos.

## Cómo añadir elementos

### Logs de un proyecto
Nada que hacer: cualquier contenedor del host se recoge automáticamente. Para
excluir uno, ponle la label `logging: "false"`. Recomendaciones:
- Escribe en stdout/stderr, preferiblemente en JSON con un campo `level`.
- Trazas de pila: label `logging.multiline: "true"` ([alloy.md](alloy.md#multilínea)).
- Rotación de los logs locales de Docker: Loki es el histórico, en el host
  basta con poco (`max-size: 10m`, `max-file: 3`).
- Para OTLP, consulta [alloy.md](alloy.md#otlp).

### Alertas sobre logs (ruler)
Crea las reglas desde Grafana (*Alerting → New alert rule*, datasource Loki),
que es lo más sencillo, o con ficheros en `/loki/rules/fake/*.yml`:
```yaml
groups:
  - name: miapp-logs
    rules:
      - alert: MiappErroresFrecuentes
        expr: sum(count_over_time({compose_project="miapp"} |= "ERROR" [5m])) > 50
        for: 5m
        labels: { severity: warning }
```

## Ejemplos de LogQL
```logql
{compose_project="miapp"}                                   # todo un proyecto
{compose_project="miapp", level=~"error|fatal"}             # errores de un proyecto (contenedores)
{compose_project="miapp"} | level=~"error|fatal"            # ídem, incluidos los logs OTLP
sum by (compose_project, service) (count_over_time({level="error"}[5m]))   # errores por servicio
{service="postgres", level=~"error|fatal"}                  # errores de PostgreSQL
{service="api", compose_project="miapp"} |= "ERROR"         # contiene texto
{service="api"} | json | level="error" | line_format "{{.msg}}"
{compose_project="infra", service="caddy"} | json | status >= 500
sum by (service) (count_over_time({compose_project="miapp"} |= "Exception" [5m]))
topk(5, sum by (container) (bytes_over_time({stream="stderr"}[1h])))
{service_name="miapp-api"} | trace_id="4bf92f3577b34da6a3ce929d0e0e4736"   # logs OTLP
```
Desde la línea de comandos (`logcli`), dentro de la red interna:
```bash
docker run --rm --network infra-backend grafana/logcli:latest \
  --addr=http://loki:3100 query '{compose_project="miapp"}' --limit 20
```

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| `429 Too Many Requests` en Alloy | Se superan los límites de ingesta. Sube `ingestion_rate_mb` o reduce el volumen de logs (nivel DEBUG) |
| `max_query_series` en una consulta | Filtra más (proyecto o servicio) o agrega |
| Logs antiguos que no aparecen | Ya superaron `LOKI_RETENTION_PERIOD` |
| No hay healthcheck en Compose | La imagen no trae shell. Usa `http://loki:3100/ready` (lo comprueba la CI) |

## Referencias
- https://grafana.com/docs/loki/latest/
- LogQL: https://grafana.com/docs/loki/latest/query/
- OTLP: https://grafana.com/docs/loki/latest/send-data/otel/
