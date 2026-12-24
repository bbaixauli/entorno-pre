# Documentación del entorno PRE

## Visión general

| Documento | Contenido |
|---|---|
| [Arquitectura](arquitectura.md) | Componentes, redes, flujos (HTTPS, logs, métricas, OIDC), certificados, persistencia, seguridad y cómo añadir un servicio nuevo |
| [Herramientas de soporte](soporte.md) | `Makefile`, scripts (`init-env`, `certs`, `new-project`, `remove-project`, `backup`, `fetch-dashboards`, `check-loki-rules`...), estructura del repositorio y CI |
| [Podman rootless](podman.md) | Arrancar el entorno con Podman: `compose/podman.yml`, puertos, cgroups, sesión systemd y diferencias (sin cAdvisor) |
| [Proxy corporativo y CAs](proxy-corporativo.md) | Daemon Docker, builds y contenedores detrás de un proxy con inspección TLS |
| [Uso desde los proyectos](proyectos.md) | Alta de un proyecto, conexión, HTTPS, observabilidad (logs, métricas, alertas y avisos), baja y backups |
| [Observabilidad](observabilidad.md) | Logs, métricas, sondas, alertas y avisos de conjunto: etiquetas comunes, cobertura por elemento, catálogo de alertas, canales y límites conocidos |

## Servicios

Cada guía sigue la misma estructura: **qué es**, **para qué se usa aquí**,
**acceso**, **configuración**, **cómo añadir elementos**, **ejemplos**,
**operación y problemas habituales** y **referencias**.

### Datos y almacenamiento
| Servicio | Guía | Dirección interna | URL |
|---|---|---|---|
| PostgreSQL | [postgres.md](servicios/postgres.md) | `postgres:5432` | — (pgAdmin) |
| Redis | [redis.md](servicios/redis.md) | `redis:6379` | — (Redis Commander) |
| RustFS (S3) | [rustfs.md](servicios/rustfs.md) | `http://rustfs:9000` | `https://s3-console.pre.localhost` |

### Proxy, identidad y seguridad
| Servicio | Guía | Dirección interna | URL |
|---|---|---|---|
| Caddy | [caddy.md](servicios/caddy.md) | `caddy` (IP fija `172.30.250.10`) | `https://*.pre.localhost` |
| Keycloak | [keycloak.md](servicios/keycloak.md) | `http://keycloak:8080` | `https://auth.pre.localhost` |
| ClamAV | [clamav.md](servicios/clamav.md) | `clamav:3310` | — |

### Supervisión y logs
| Servicio | Guía | Dirección interna | URL |
|---|---|---|---|
| Prometheus | [prometheus.md](servicios/prometheus.md) | `http://prometheus:9090` | `https://prometheus.pre.localhost` |
| Exporters (node, cAdvisor, Postgres, Redis) | [exporters.md](servicios/exporters.md) | `*-exporter`, `cadvisor` | — |
| blackbox-exporter (sondas activas) | [blackbox-exporter.md](servicios/blackbox-exporter.md) | `blackbox-exporter:9115` | — |
| Alertmanager | [alertmanager.md](servicios/alertmanager.md) | `http://alertmanager:9093` | `https://alertmanager.pre.localhost` |
| Mailpit | [mailpit.md](servicios/mailpit.md) | `mailpit:1025` (SMTP) | `https://mail.pre.localhost` |
| Loki | [loki.md](servicios/loki.md) | `http://loki:3100` | — (Grafana) |
| Alloy | [alloy.md](servicios/alloy.md) | `alloy:4317/4318` (OTLP) | `https://alloy.pre.localhost` |
| Grafana | [grafana.md](servicios/grafana.md) | `http://grafana:3000` | `https://grafana.pre.localhost` |

### Herramientas de gestión (profile `tools`)
| Servicio | Guía | URL |
|---|---|---|
| socket-proxy | [socket-proxy.md](servicios/socket-proxy.md) | — (interno) |
| Homepage | [homepage.md](servicios/homepage.md) | `https://pre.localhost` |
| Portainer CE | [portainer.md](servicios/portainer.md) | `https://portainer.pre.localhost` |
| Dozzle | [dozzle.md](servicios/dozzle.md) | `https://logs.pre.localhost` |
| pgAdmin 4 | [pgadmin.md](servicios/pgadmin.md) | `https://pgadmin.pre.localhost` |
| Redis Commander | [redis-commander.md](servicios/redis-commander.md) | `https://redis.pre.localhost` |
| Uptime Kuma | [uptime-kuma.md](servicios/uptime-kuma.md) | `https://status.pre.localhost` |

> Las URLs usan el dominio por defecto `pre.localhost`; cambia según `DOMAIN` en `.env`.
