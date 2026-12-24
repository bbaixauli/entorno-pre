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
| `config/loki/rules/fake/*.yml` | Reglas del *ruler* (alertas y reglas de registro sobre logs); `project-*.yml` son las de cada proyecto (`new-project.sh`, fuera de git) |
| `LOKI_RETENTION_PERIOD` | 30d (`-config.expand-env=true`) |
| `LOKI_MEMORY_LIMIT` | 1G |

Ajustes relevantes:
- `allow_structured_metadata: true`: los atributos OTLP que no son etiquetas
  se guardan como metadatos consultables.
- `volume_enabled` y `pattern_ingester`: la vista *Logs Drilldown* de Grafana.
- Límites de ingesta: 16 MB/s en total y 8 MB/s por *stream*.
- *Ruler* conectado a Alertmanager (alertas sobre logs) y a Prometheus por
  *remote write* (reglas de registro).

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

### Alertas sobre logs
Añade un fichero a `config/loki/rules/fake/` (o crea la regla en Grafana, ver
[grafana.md](grafana.md#alertas)). Ver [Reglas sobre logs](#reglas-sobre-logs-ruler).

## Reglas sobre logs (ruler)
El *ruler* de Loki evalúa cada minuto las reglas de
`config/loki/rules/fake/*.yml` (montado en `/etc/loki/rules`; `fake` es el
*tenant* por defecto cuando no hay autenticación). Detecta los cambios solo en
un minuto, sin reiniciar.

- **Alertas** (`alert`): se envían directamente a Alertmanager y siguen el
  mismo enrutado y las mismas plantillas que las de Prometheus.
- **Reglas de registro** (`record`): convierten una consulta LogQL en una serie
  que se envía a Prometheus por *remote write*, útil en paneles y en alertas
  con PromQL.

Incluidas (`infra.yml`):

| Regla | Tipo | Qué hace |
|---|---|---|
| `log:lines:rate5m` | record | Líneas por segundo por `compose_project`, `service` y `level` |
| `log:errors:rate5m` | record | Líneas `error`/`fatal` por segundo por `compose_project` y `service` |
| `LogErrorRateHigh` | alert (warning) | Más de 50 líneas de error en 5 min, durante 5 min, en cualquier proyecto |
| `LogOutOfMemory` | alert (warning) | Mensajes de memoria agotada (`out of memory`, `OutOfMemoryError`...) |
| `PostgresAuthFailures` | alert (warning) | Más de 10 fallos de contraseña en PostgreSQL en 5 min |
| `ClamavSignaturesOld` | alert (warning) | ClamAV avisa de que sus firmas tienen más de 7 días |

Ejemplo para un proyecto:
```yaml
# config/loki/rules/fake/miapp.yml
groups:
  - name: miapp-logs
    rules:
      - alert: MiappPagosFallidos
        expr: |
          sum by (compose_project, service) (
            count_over_time({compose_project="miapp", service="api"} |= "pago rechazado" [10m])
          ) > 5
        labels:
          severity: critical
        annotations:
          summary: "Pagos rechazados en miapp"
          runbook_url: "https://wiki.miempresa.com/miapp/pagos"
```
Agrupa siempre `by (compose_project, service)` para que la alerta se enrute por
proyecto y lleve el enlace a sus logs. Loki solo lee las reglas de un
directorio (ignora los subdirectorios), así que las de los proyectos conviven
con las del entorno como `project-<proyecto>.yml`. Un fichero con errores
impide que Loki cargue **todas** las reglas: valida antes con
`make rules-check`. Para comprobar que Loki la ha cargado:
*Alerting → Alert rules* en Grafana (datasource Loki) o
`curl http://loki:3100/prometheus/api/v1/rules` desde la red interna.

## Ejemplos
Consultas LogQL útiles:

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

**Dashboards**: *Entorno PRE - Logs* (volumen por nivel, errores frecuentes y búsqueda) y *Entorno PRE - Observabilidad* (ingesta, descartes y errores de Loki).

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| `429 Too Many Requests` en Alloy | Se superan los límites de ingesta. Sube `ingestion_rate_mb` o reduce el volumen de logs (nivel DEBUG) |
| `max_query_series` en una consulta | Filtra más (proyecto o servicio) o agrega |
| Logs antiguos que no aparecen | Ya superaron `LOKI_RETENTION_PERIOD` |
| Una regla de `rules/fake/` no aparece | Error de sintaxis LogQL: búscalo con `make logs S=loki` (`ruler`). Recuerda que las etiquetas indexadas (`level`, `service`...) van dentro de `{}` |
| Las series `log:*` no llegan a Prometheus | Revisa en el log de Loki los errores de `remote write` |
| No hay healthcheck en Compose | La imagen no trae shell. Usa `http://loki:3100/ready` (lo comprueba la CI) |

## Referencias
- https://grafana.com/docs/loki/latest/
- LogQL: https://grafana.com/docs/loki/latest/query/
- OTLP: https://grafana.com/docs/loki/latest/send-data/otel/
