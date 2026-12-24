# Uptime Kuma

## Qué es
[Uptime Kuma](https://uptime.kuma.pet) es una herramienta de monitorización de
disponibilidad: comprobaciones HTTP(S), TCP, DNS, ping, Docker, bases de datos
y otras, con notificaciones y páginas de estado públicas.

## Para qué se usa aquí
- Comprobaciones **desde fuera** de cada servicio: lo que ve el usuario, por
  ejemplo que `https://miapp.pre.localhost/health` devuelva 200 con un
  certificado válido. Complementa a Prometheus.
- Páginas de estado por proyecto o equipo.

## Acceso
`https://status.pre.localhost`. El administrador se crea en el primer acceso
(asistente). Profile `tools`.

## Configuración
| Elemento | Detalle |
|---|---|
| Redes | `infra-shared` (para llegar a los proyectos y a `https://*.DOMAIN`, que resuelven a Caddy) y `infra-backend` |
| CA | `extends: corp`: confía en la CA local y en las corporativas |
| Proxy | `HTTP(S)_PROXY` **anulados** a propósito: Node/axios no entiende los CIDR de `NO_PROXY` y enviaría los monitores internos al proxy. Para monitores externos, configura el proxy **por monitor** (*Settings → Proxies*) |
| Datos | SQLite en el volumen `uptime_kuma_data` |

### Métricas en Prometheus
Uptime Kuma publica en `/metrics` `monitor_status` (1 = up, 0 = down,
2 = pending, 3 = maintenance), `monitor_response_time` y los días que quedan
al certificado de cada monitor. Prometheus los lee con una API key, así que los
monitores creados en la UI acaban también en Prometheus y Grafana:

1. En Uptime Kuma: *Settings → API Keys → Generate*.
2. En `.env`: `UPTIME_KUMA_API_KEY=uk1_...`
3. `make up S=prometheus`: al arrancar, `config/prometheus/entrypoint.sh` activa
   el job `uptime-kuma` (`config/prometheus/optional/uptime-kuma.yml`).

> Al crear la primera API key, Uptime Kuma deja de aceptar usuario y contraseña
> en `/metrics`.

Las sondas de la infraestructura las hace blackbox-exporter
([blackbox-exporter.md](blackbox-exporter.md)), de forma declarativa.

## Cómo añadir elementos
### Un monitor HTTP
*Add New Monitor*:
- **HTTP(s)** con `https://miapp.pre.localhost/health`. Comprueba también el
  certificado y avisa antes de que caduque.
- Para una URL interna sin TLS: `http://miapp-web:8080/health`.
- **HTTP(s) - Keyword**: además del código, busca un texto en la respuesta.

### Otros tipos útiles
| Tipo | Ejemplo |
|---|---|
| TCP Port | `postgres` : `5432`, `clamav` : `3310` |
| PostgreSQL | `postgres://miapp:PASS@postgres:5432/miapp` |
| Redis | `redis://miapp:PASS@redis:6379` |
| Docker Container | Requiere un *Docker Host*. Uptime Kuma no está conectado a socket-proxy por defecto; puedes añadir `tcp://socket-proxy:2375` como host |

### Notificaciones
*Settings → Notifications*: correo (SMTP `mailpit:1025` para pruebas),
Teams, Slack, Telegram, *webhook*... Para destinos externos, asigna un proxy.

### Página de estado
*Status Pages → New*: elige los monitores y publícala en
`https://status.pre.localhost/status/<slug>`.

## Ejemplos
- Monitor de la API de un proyecto con palabra clave: *HTTP(s) - Keyword*,
  `https://miapp.pre.localhost/health`, palabra `"status":"UP"`.
- Monitor de la BBDD de un proyecto: tipo *PostgreSQL* con la `DATABASE_URL`
  de `projects/miapp.env`.
- Ver los monitores en Grafana (con `UPTIME_KUMA_API_KEY`):
  `monitor_status{monitor_name="miapp"}` en Explore, o el dashboard
  *Entorno PRE - Observabilidad*.

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| Un monitor interno falla por el proxy | Los proxies están anulados a propósito; si has asignado un proxy al monitor, quítalo |
| Error de certificado en un monitor HTTPS | La CA no está en el bundle: cópiala en `certs/corporate/` y ejecuta `make certs` |
| Alerta `UptimeKumaMonitorDown` | Un monitor está caído. Revisa el detalle en `https://status.pre.localhost` |
| `TargetDown` del job `uptime-kuma` | La API key se ha borrado o no es válida. Genera otra, actualiza `UPTIME_KUMA_API_KEY` y ejecuta `make up S=prometheus` |

## Referencias
- https://github.com/louislam/uptime-kuma/wiki
