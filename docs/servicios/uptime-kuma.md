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

## Referencias
- https://github.com/louislam/uptime-kuma/wiki
