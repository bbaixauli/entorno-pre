# Observabilidad: logs, métricas, alertas y avisos

Visión de conjunto de cómo el entorno centraliza los logs, las métricas y los
avisos de la infraestructura y de los proyectos. El detalle de cada pieza está
en su guía: [Alloy](servicios/alloy.md), [Loki](servicios/loki.md),
[Prometheus](servicios/prometheus.md), [blackbox-exporter](servicios/blackbox-exporter.md),
[Alertmanager](servicios/alertmanager.md) y [Grafana](servicios/grafana.md).

## Visión general

```mermaid
flowchart LR
  subgraph fuentes[Contenedores de infraestructura y proyectos]
    out[stdout / stderr]
    lbl[labels prometheus.io/* y probe.*]
    otlp[apps OTLP · RustFS]
  end
  out -->|Docker API| alloy[Alloy]
  lbl -.descubrimiento.-> alloy
  otlp -->|4317 / 4318| alloy
  alloy -->|logs con level, compose_project, service| loki[Loki]
  alloy -->|remote write| prom[Prometheus]
  alloy -->|/probe| bb[blackbox-exporter]
  prom -->|scrape| exp[exporters · Caddy · Keycloak · Mailpit · ...]
  loki -->|reglas de registro| prom
  prom -->|alertas| am[Alertmanager]
  loki -->|alertas sobre logs| am
  graf[Grafana] -->|alertas de Grafana| am
  graf --> loki
  graf --> prom
  am -->|siempre| mail[Mailpit]
  am -.->|según severidad| ch[Teams · correo corporativo · webhook]
  am -.->|Watchdog| hb[heartbeat externo]
```

| Señal | Cómo se recoge | Dónde se guarda | Dónde se ve |
|---|---|---|---|
| **Logs** | Alloy lee la salida de **todos** los contenedores del host (y OTLP) | Loki, 30 días | Grafana: *Entorno PRE - Logs*, *Resumen*, Explore, Logs Drilldown |
| **Métricas** | Prometheus hace *scrape* de la infraestructura; Alloy, de los contenedores con labels `prometheus.io/*` y de OTLP; algunas se derivan de los logs (ClamAV) | Prometheus, 30 días o 20 GB | Grafana: dashboards *Entorno PRE* y de la comunidad |
| **Disponibilidad** | blackbox-exporter comprueba cada 30 s las URLs y puertos de las labels `probe.http` / `probe.tcp` | Prometheus (`probe_*`) | *Entorno PRE - Sondas* |
| **Alertas** | Reglas de Prometheus (métricas), de Loki (logs) y de Grafana | Estado en Alertmanager; histórico en la serie `ALERTS` | *Entorno PRE - Alertas*, Alertmanager |
| **Avisos** | Alertmanager agrupa, silencia, inhibe y envía | — | Mailpit, Teams, correo corporativo, webhook |

## Cobertura por elemento

| Elemento | Logs | Métricas | Sonda | Alertas específicas | Dashboard |
|---|---|---|---|---|---|
| PostgreSQL | ✔ (nivel propio) | postgres-exporter | TCP 5432 | `PostgresDown`, `PostgresTooManyConnections`, `PostgresDeadlocks`, `PostgresAuthFailures` (logs) | PostgreSQL (comunidad) |
| Redis | ✔ (nivel propio) | redis-exporter | TCP 6379 | `RedisDown`, `RedisMemoryHigh`, `RedisRejectedConnections` | Redis (comunidad) |
| RustFS | ✔ | OTLP vía Alloy | HTTPS | `RustfsHighErrorRate`, `RustfsDrivesOffline` | RustFS (comunidad) |
| Caddy | ✔ (JSON) | `/metrics` | todas las URLs públicas pasan por él | `CaddyHigh5xxRate`, `CaddyUpstreamErrors`, `CertificateRenewalFailing` | Caddy (comunidad), *Sondas* |
| Keycloak | ✔ | `/metrics` (incluidos los eventos de usuario) | HTTPS | `KeycloakLoginFailuresHigh`, `KeycloakUserLockedOut` | Keycloak (oficiales) |
| ClamAV | ✔ (nivel propio) | derivadas de los logs (detecciones, freshclam) | TCP 3310 | `ClamavVirusDetected`, `ClamavDown`, `ClamavFreshclamErrors`, `ClamavSignaturesOld` (logs) | *ClamAV* |
| Mailpit | ✔ | `/metrics` | HTTP y SMTP | `MailpitSmtpRejected` | — |
| Prometheus, Alertmanager, Loki, Alloy, Grafana | ✔ | `/metrics` | HTTP | ver [Observabilidad](#observabilidad-de-la-propia-cadena) | *Observabilidad*, *Alertas* |
| Exporters, cAdvisor, blackbox-exporter | ✔ | `/metrics` | — (`TargetDown`) | — | Node Exporter Full, cAdvisor (comunidad) |
| Homepage, Portainer, Dozzle, pgAdmin, Redis Commander, Uptime Kuma | ✔ | Uptime Kuma (opcional, `UPTIME_KUMA_API_KEY`) | HTTP(S) | `EndpointDown`, `UptimeKumaMonitorDown` | *Sondas* |
| Host | — | node-exporter | — | `HostHighCpu`, `HostMemoryLow`, `HostDiskSpaceLow`, `HostDiskSpaceCritical` | *Resumen*, Node Exporter Full |
| Contenedores (todos) | ✔ | cAdvisor | — | `ContainerRestarting`, `ContainerOomKilled`, `ContainerMemoryNearLimit`, `ContainerDisappeared` (infra) | *Resumen*, cAdvisor |
| Proyectos | ✔ | labels `prometheus.io/*`, OTLP, `scrape.d` | labels `probe.*` | generales + `ProjectHttp5xx`, `ProjectFatalLog` ([proyectos](proyectos.md#4-observabilidad-del-proyecto)) | *Logs*, *Resumen*, *Alertas* |

## Convención de etiquetas

Las mismas etiquetas sirven para filtrar logs, métricas y alertas, y para
saltar de unas a otras.

| Etiqueta | Valores | Origen |
|---|---|---|
| `compose_project` | `infra` para el entorno; el `name:` del compose de cada proyecto | Label `com.docker.compose.project` del contenedor, o `service.namespace` en OTLP. En los objetivos estáticos de Prometheus, fija a `infra` |
| `service` | nombre del servicio (`postgres`, `web`...) | Label `com.docker.compose.service`, o `service.name` en OTLP |
| `level` | `debug`, `info`, `warn`, `error`, `fatal`, `unknown` | Normalizado por Alloy a partir de JSON (`level`, `severity`), logfmt, palabras de nivel (`ERROR`, `WRN`, `E1224`...) y formatos propios de PostgreSQL, Redis y ClamAV. En OTLP, de la severidad (como metadato: `| level="error"`) |
| `severity` | `critical`, `warning`, `info`, `none` | Reglas de alerta. Decide los canales de aviso |
| `container`, `stream` | nombre del contenedor; `stdout`/`stderr` | Solo logs |
| `instance`, `job` | objetivo y trabajo de *scrape*; URL o `host:puerto` en las sondas | Solo métricas |
| `environment` | `pre` | `external_labels` de Prometheus |

Buenas prácticas para los proyectos:
- Logs en JSON con `level` y `msg`, o con el nivel al principio de la línea.
- `logging.multiline: "true"` si hay trazas de pila.
- En las reglas propias, conservar `compose_project` y `service` en el
  `by (...)`: con ellas se enruta el aviso y se construye el enlace a los logs.

## Catálogo de alertas

Cada notificación incluye enlaces a los **logs** del proyecto y servicio, al
**runbook** (la sección de problemas habituales de la guía indicada) y, si
procede, al **dashboard**. *Para* es el tiempo que debe cumplirse la condición
antes de avisar.

### Disponibilidad
| Alerta | Severidad | Para | Cuándo salta | Guía |
|---|---|---|---|---|
| `TargetDown` | critical | 2m | Prometheus o Alloy no pueden obtener métricas de un objetivo | [prometheus](servicios/prometheus.md#operación-y-problemas-habituales) |
| `EndpointDown` | critical | 3m | Una sonda HTTP o TCP falla (salvo ClamAV, que tiene la suya) | [blackbox-exporter](servicios/blackbox-exporter.md#operación-y-problemas-habituales) |
| `CertificateExpiringSoon` | warning | 1h | Un certificado de larga duración caduca en menos de 14 días | [blackbox-exporter](servicios/blackbox-exporter.md#operación-y-problemas-habituales) |
| `CertificateRenewalFailing` | critical | 10m | Un certificado caduca en menos de 1 hora (Caddy no renueva) | [caddy](servicios/caddy.md#operación-y-problemas-habituales) |
| `UptimeKumaMonitorDown` | warning | 2m | Un monitor de Uptime Kuma está caído (si hay `UPTIME_KUMA_API_KEY`) | [uptime-kuma](servicios/uptime-kuma.md#operación-y-problemas-habituales) |

### Host y contenedores
| Alerta | Severidad | Para | Cuándo salta | Guía |
|---|---|---|---|---|
| `HostHighCpu` | warning | 15m | CPU del host por encima del 90 % | [exporters](servicios/exporters.md#operación-y-problemas-habituales) |
| `HostMemoryLow` | warning | 5m | Menos del 10 % de memoria disponible | [exporters](servicios/exporters.md#operación-y-problemas-habituales) |
| `HostDiskSpaceLow` | warning | 10m | Poco espacio libre en un sistema de ficheros | [exporters](servicios/exporters.md#operación-y-problemas-habituales) |
| `HostDiskSpaceCritical` | critical | 5m | Espacio casi agotado | [exporters](servicios/exporters.md#operación-y-problemas-habituales) |
| `ContainerRestarting` | warning | — | Más de 2 reinicios en 15 minutos (cualquier proyecto) | [arquitectura](arquitectura.md) |
| `ContainerOomKilled` | warning | — | El kernel ha matado un contenedor por falta de memoria | [arquitectura](arquitectura.md) |
| `ContainerMemoryNearLimit` | warning | 5m | Un contenedor usa más del 90 % de su límite de memoria | [arquitectura](arquitectura.md) |
| `ContainerDisappeared` | warning | — | Un contenedor de la infraestructura deja de existir | [arquitectura](arquitectura.md) |

### Servicios
| Alerta | Severidad | Para | Cuándo salta | Guía |
|---|---|---|---|---|
| `PostgresDown` | critical | 1m | postgres-exporter no conecta con PostgreSQL | [postgres](servicios/postgres.md#operación-y-problemas-habituales) |
| `PostgresTooManyConnections` | warning | 5m | Más del 80 % de `max_connections` | [postgres](servicios/postgres.md#operación-y-problemas-habituales) |
| `PostgresDeadlocks` | warning | — | Deadlocks en una BBDD | [postgres](servicios/postgres.md#operación-y-problemas-habituales) |
| `PostgresAuthFailures` | warning | — | Más de 10 fallos de contraseña en 5 minutos (logs) | [postgres](servicios/postgres.md#operación-y-problemas-habituales) |
| `RedisDown` | critical | 1m | redis-exporter no conecta con Redis | [redis](servicios/redis.md#operación-y-problemas-habituales) |
| `RedisMemoryHigh` | warning | 5m | Redis cerca de `maxmemory` | [redis](servicios/redis.md#operación-y-problemas-habituales) |
| `RedisRejectedConnections` | warning | — | Redis rechaza conexiones (`maxclients`) | [redis](servicios/redis.md#operación-y-problemas-habituales) |
| `CaddyHigh5xxRate` | warning | 10m | Más del 5 % de respuestas 5xx en un vhost | [caddy](servicios/caddy.md#operación-y-problemas-habituales) |
| `CaddyUpstreamErrors` | warning | 5m | 502/503/504: el backend de un vhost no responde | [caddy](servicios/caddy.md#operación-y-problemas-habituales) |
| `KeycloakLoginFailuresHigh` | warning | — | Muchos logins fallidos en un realm | [keycloak](servicios/keycloak.md#operación-y-problemas-habituales) |
| `KeycloakUserLockedOut` | warning | — | Usuarios bloqueados por la protección contra fuerza bruta | [keycloak](servicios/keycloak.md#operación-y-problemas-habituales) |
| `RustfsHighErrorRate` | warning | 10m | Más del 5 % de peticiones S3 con error 5xx | [rustfs](servicios/rustfs.md#operación-y-problemas-habituales) |
| `RustfsDrivesOffline` | critical | 5m | Discos de RustFS fuera de línea | [rustfs](servicios/rustfs.md#operación-y-problemas-habituales) |
| `ClamavVirusDetected` | warning | — | clamd ha detectado un fichero infectado | [clamav](servicios/clamav.md#operación-y-problemas-habituales) |
| `ClamavDown` | critical | 15m | clamd no acepta conexiones (el arranque inicial tarda) | [clamav](servicios/clamav.md#operación-y-problemas-habituales) |
| `ClamavFreshclamErrors` | warning | — | freshclam falla repetidamente al actualizar firmas | [clamav](servicios/clamav.md#operación-y-problemas-habituales) |
| `ClamavSignaturesOld` | warning | — | Las firmas tienen más de 7 días (logs) | [clamav](servicios/clamav.md#operación-y-problemas-habituales) |
| `MailpitSmtpRejected` | warning | — | Mailpit rechaza correos | [mailpit](servicios/mailpit.md#operación-y-problemas-habituales) |

### Logs (cualquier proyecto)
| Alerta | Severidad | Para | Cuándo salta | Guía |
|---|---|---|---|---|
| `LogErrorRateHigh` | warning | 5m | Más de 50 líneas `error`/`fatal` en 5 minutos en un servicio | [loki](servicios/loki.md#operación-y-problemas-habituales) |
| `LogOutOfMemory` | warning | — | Mensajes de memoria agotada en el log | [loki](servicios/loki.md#operación-y-problemas-habituales) |

### Observabilidad de la propia cadena
| Alerta | Severidad | Para | Cuándo salta | Guía |
|---|---|---|---|---|
| `Watchdog` | none | — | **Siempre activa**: si deja de llegar al heartbeat, la cadena está rota | [alertmanager](servicios/alertmanager.md#heartbeat) |
| `PrometheusConfigReloadFailed` | warning | 5m | Falló la recarga de la configuración o de las reglas | [prometheus](servicios/prometheus.md#operación-y-problemas-habituales) |
| `PrometheusRuleEvaluationFailures` | warning | — | Errores al evaluar reglas | [prometheus](servicios/prometheus.md#operación-y-problemas-habituales) |
| `PrometheusStorageNearRetentionSize` | warning | 30m | Más del 90 % de `PROMETHEUS_RETENTION_SIZE` | [prometheus](servicios/prometheus.md#operación-y-problemas-habituales) |
| `AlertmanagerNotificationsFailing` | warning | 10m | Alertmanager no consigue enviar a un canal | [alertmanager](servicios/alertmanager.md#operación-y-problemas-habituales) |
| `LokiRequestErrors` | warning | 10m | Loki devuelve errores 5xx | [loki](servicios/loki.md#operación-y-problemas-habituales) |
| `LokiDiscardingLogs` | warning | — | Loki descarta logs (límites, retención) | [loki](servicios/loki.md#operación-y-problemas-habituales) |
| `AlloyComponentUnhealthy` | warning | 10m | Un componente de Alloy no está sano | [alloy](servicios/alloy.md#operación-y-problemas-habituales) |
| `AlloyRemoteWriteFailing` | warning | 10m | Alloy no consigue enviar métricas a Prometheus | [alloy](servicios/alloy.md#operación-y-problemas-habituales) |
| `AlloyLogsDropped` | warning | 10m | Alloy descarta logs que no puede enviar a Loki | [alloy](servicios/alloy.md#operación-y-problemas-habituales) |
| `AlloyOtlpExportFailing` | warning | 10m | Alloy no consigue reenviar datos OTLP | [alloy](servicios/alloy.md#operación-y-problemas-habituales) |

### Reglas de los proyectos
Generadas por `new-project.sh` en cada proyecto ([detalle](proyectos.md#alertas)):
`ProjectHttp5xx` (5xx de su vhost, warning) y `ProjectFatalLog` (línea de
nivel fatal, critical).

Las reglas están en `config/prometheus/rules/` (métricas, con pruebas
unitarias en `config/prometheus/tests/`) y `config/loki/rules/fake/` (logs).
Para cambiarlas: [Prometheus](servicios/prometheus.md#reglas-de-alerta) y
[Loki](servicios/loki.md#reglas-sobre-logs-ruler).

## Canales de aviso

| Canal | Qué recibe | Cómo se activa |
|---|---|---|
| Mailpit | todas las alertas | siempre |
| Microsoft Teams | `critical` y `warning` | `ALERTS_TEAMS_WEBHOOK_URL` (flujo de Workflows) |
| Correo corporativo | `critical` | `ALERTS_EMAIL_TO` y `ALERTS_EMAIL_*` |
| Webhook genérico | `critical` y `warning` | `ALERTS_WEBHOOK_URL` |
| Heartbeat externo | `Watchdog` cada 5 minutos | `ALERTS_HEARTBEAT_URL` |
| Equipo de un proyecto | alertas con su `compose_project` | `new-project.sh --alerts-teams/--alerts-email` |

Las severidades de cada canal se ajustan con `ALERTS_*_SEVERITIES`. Tras cambiar
`.env`: `make up S=alertmanager`. Detalle, Teams paso a paso y problemas
habituales: [alertmanager.md](servicios/alertmanager.md#canales).

## Comprobaciones

| Qué | Cómo |
|---|---|
| Reglas de Prometheus y sus pruebas unitarias, reglas de Loki | `make rules-check` |
| Configuración de Alertmanager generada | `make am-check` |
| Qué receptores recibirían una alerta | `amtool config routes test` ([ejemplos](servicios/alertmanager.md#ejemplos)) |
| Toda la cadena | La CI (`tests/ci/smoke.sh`) dispara alertas de prueba de Prometheus, Loki y un proyecto, y comprueba que llegan a Mailpit, al correo corporativo, a Teams, al webhook y al heartbeat |

## Límites conocidos

- **Logs visibles para todos**: Loki funciona con un único *tenant*, así que
  cualquier usuario de Grafana ve los logs de todos los proyectos. No escribas
  secretos ni datos personales en los logs.
- **Sin trazas**: Alloy acepta OTLP, pero el entorno no incluye un backend de
  trazas (Tempo); solo se conservan logs y métricas.
- **Reglas de Loki frágiles**: un fichero de reglas con errores impide que Loki
  cargue todas las reglas. Usa `make rules-check` antes de guardar.
- **Canales de aviso**: los cambios en `.env` requieren recrear Alertmanager
  (`make up S=alertmanager`). El SMTP corporativo no pasa por el proxy HTTP.
- **Certificados de 12 horas**: los de la CA interna de Caddy se renuevan
  solos; por eso `CertificateExpiringSoon` solo mira certificados de más de un
  día y `CertificateRenewalFailing` avisa si quedan menos de 1 hora.
- **Métricas de ClamAV**: salen de sus logs; los contadores se reinician si se
  reinicia Alloy (las consultas con `increase()` lo tienen en cuenta).
- **Uptime Kuma**: sus métricas solo se recogen si se crea una API key
  (`UPTIME_KUMA_API_KEY`).
- **Podman rootless**: sin cAdvisor no hay métricas por contenedor ni las
  alertas `Container*` ([podman.md](podman.md#diferencias-con-docker)).
- **Retención**: 30 días de logs (`LOKI_RETENTION_PERIOD`) y 30 días o 20 GB de
  métricas (`PROMETHEUS_RETENTION_*`). No se incluyen en `make backup`.
