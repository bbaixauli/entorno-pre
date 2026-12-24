# entorno-pre

[![CI](https://github.com/bbaixauli/entorno-pre/actions/workflows/ci.yml/badge.svg)](https://github.com/bbaixauli/entorno-pre/actions/workflows/ci.yml)

Entorno de preproducción **compartido por varios proyectos**, levantado con Docker Compose:
bases de datos, almacenamiento S3, proxy HTTPS, supervisión y logs, antivirus,
identidad y herramientas de gestión.

Está preparado para hosts en **redes corporativas con proxy** y con **CAs no estándar**
(inspección TLS, CAs internas o autofirmadas), tanto en los builds como en la ejecución.
Ver [docs/proxy-corporativo.md](docs/proxy-corporativo.md).

## Documentación

| | |
|---|---|
| [Índice de la documentación](docs/README.md) | Punto de partida |
| [Arquitectura](docs/arquitectura.md) | Componentes, redes, flujos, certificados, persistencia, seguridad y cómo añadir un servicio |
| [Guías por servicio](docs/README.md#servicios) | Qué es, para qué se usa, configuración, cómo añadir elementos y ejemplos de cada herramienta |
| [Herramientas de soporte](docs/soporte.md) | Makefile, scripts, `docker/corp-ca` y CI |
| [Uso desde los proyectos](docs/proyectos.md) | Alta, conexión, HTTPS, logs, métricas, alertas y avisos, baja y backups |
| [Observabilidad](docs/observabilidad.md) | Logs, métricas, sondas, alertas y avisos: etiquetas comunes, catálogo de alertas, canales y límites |
| [Proxy corporativo y CAs](docs/proxy-corporativo.md) | Docker, builds y contenedores detrás de un proxy con inspección TLS |
| [Podman rootless](docs/podman.md) | Arrancar el entorno con Podman en lugar de Docker: requisitos, pasos y diferencias |

## Requisitos

- Docker Engine 26+ y Docker Compose v2.30+ (se usan `include`, `extends` entre ficheros y `secrets` desde variables de entorno), **o Podman rootless** 4.9+ con el mismo `docker compose` contra su API: ver [docs/podman.md](docs/podman.md) y `make podman-check`
- `openssl`, `bash` y `make` en el host
- ~8 GB de RAM libres para el entorno completo (ClamAV consume ~1,5 GB)

## Puesta en marcha

```bash
make init        # crea .env con contraseñas aleatorias + CA local + bundle de CAs
$EDITOR .env     # revisa DOMAIN, proxy corporativo, versiones...
make up          # arranca el entorno
make ps          # estado
```

`make help` lista todas las tareas.

## Alta de un proyecto

```bash
make new-project NAME=miapp   # BBDD + usuario Redis + bucket S3 + realm Keycloak + reglas de alerta
cat projects/miapp.env        # credenciales listas para el env_file del proyecto
make new-project NAME=miapp ARGS="--alerts-email equipo@miempresa.com"   # avisos propios (también --alerts-teams)
make remove-project NAME=miapp   # baja de su configuración (los datos se borran a mano)
```

Guía completa (red compartida, HTTPS, logs, métricas, OTLP, alertas y avisos, baja y backups):
[docs/proyectos.md](docs/proyectos.md). Copias de seguridad: `make backup`.

## Estructura

```
├── docker-compose.yml   # compose raíz: include de compose/*.yml + redes
├── .env.example         # configuración (copiada a .env por `make env`)
├── compose/             # un fichero por grupo de servicios
│   └── common.yml       # servicios base (proxy corporativo + CAs) para `extends`
├── config/              # configuración montada en los contenedores
├── certs/
│   ├── corporate/       # ← deja aquí las CAs corporativas (no se versionan)
│   ├── local/           # CA local del dominio (generada, no se versiona)
│   └── generated/       # ca-bundle.pem montado en los contenedores
├── docker/corp-ca/      # helper para instalar las CAs en Dockerfiles propios
├── scripts/             # init-env, certs, alta de proyectos, backups...
└── docs/              # documentación (empieza por docs/README.md)
```

## Acceso HTTPS

Todas las UIs se publican en `https://<servicio>.${DOMAIN}` (por defecto
`pre.localhost`, que el navegador resuelve a 127.0.0.1) a través de **Caddy**,
con certificados firmados por la CA local del entorno. Para evitar avisos en el
navegador, confía en ella una vez: `make trust-ca` muestra cómo.

Las UIs sin login propio (Prometheus, Alertmanager, Dozzle...) están protegidas
con basic auth: `ADMIN_BASIC_AUTH_USER` / `ADMIN_BASIC_AUTH_PASSWORD` de `.env`.

| URL | Servicio |
|---|---|
| `https://pre.localhost` | Portal de inicio: Homepage, con enlaces y estado de todos los servicios (basic auth) |
| `https://s3.pre.localhost` | API S3 (RustFS) |
| `https://s3-console.pre.localhost` | Consola de RustFS (`RUSTFS_ACCESS_KEY` / `RUSTFS_SECRET_KEY`) |
| `https://auth.pre.localhost` | Keycloak (`KEYCLOAK_ADMIN_USER` / `KEYCLOAK_ADMIN_PASSWORD`) |
| `https://prometheus.pre.localhost` | Prometheus (basic auth) |
| `https://alertmanager.pre.localhost` | Alertmanager (basic auth) |
| `https://mail.pre.localhost` | Mailpit: correos de alertas, Keycloak y proyectos (basic auth) |
| `https://grafana.pre.localhost` | Grafana: login con Keycloak (realm `infra`, `INFRA_ADMIN_USER`) o local (`GRAFANA_ADMIN_USER`) |
| `https://alloy.pre.localhost` | UI de depuración de Alloy (basic auth) |
| `https://portainer.pre.localhost` | Portainer CE (`admin` / `PORTAINER_ADMIN_PASSWORD`) |
| `https://logs.pre.localhost` | Dozzle: logs en tiempo real (basic auth) |
| `https://pgadmin.pre.localhost` | pgAdmin (`PGADMIN_EMAIL` / `PGADMIN_PASSWORD`) |
| `https://redis.pre.localhost` | Redis Commander (basic auth) |
| `https://status.pre.localhost` | Uptime Kuma (el admin se crea en el primer acceso) |

Las herramientas de gestión van en el profile `tools`, activo por defecto
(`COMPOSE_PROFILES=tools`). Para no arrancarlas, deja `COMPOSE_PROFILES=` vacío en `.env`.

Los proyectos pueden publicar sus propios vhosts en `config/caddy/projects/`
(ver [su README](config/caddy/projects/README.md)) y aplicarlos con `make caddy-reload`.

## Servicios para los proyectos

Desde cualquier contenedor conectado a `infra-shared`:

| Servicio | Dirección | Notas |
|---|---|---|
| PostgreSQL 18 | `postgres:5432` | Una BBDD y un usuario por proyecto. Admin: `POSTGRES_ADMIN_USER`. Desde el host: `127.0.0.1:${POSTGRES_HOST_PORT}`. |
| Redis 8 | `redis:6379` | Usuarios ACL por proyecto restringidos a `<proyecto>:*`. El usuario `default` está deshabilitado. Desde el host: `127.0.0.1:${REDIS_HOST_PORT}`. |
| Keycloak | `https://auth.${DOMAIN}` | Un realm por proyecto. El issuer es siempre la URL pública (también resuelve dentro de los contenedores, vía Caddy). Las llamadas backchannel pueden ir a `http://keycloak:8080`. |
| RustFS (S3) | `http://rustfs:9000` | Path-style desde contenedores (`force_path_style`). Desde el host: `https://s3.${DOMAIN}` (también virtual-hosted: `https://<bucket>.s3.${DOMAIN}`). |
| SMTP (Mailpit) | `mailpit:1025` | Sin TLS, acepta cualquier usuario/contraseña. Los correos no salen del entorno: se ven en `https://mail.${DOMAIN}`. |
| ClamAV | `clamav:3310` | Protocolo clamd (`INSTREAM`). Límite por fichero `CLAMAV_MAX_SIZE`. La primera descarga de firmas tarda unos minutos. Desde el host: `127.0.0.1:${CLAMAV_HOST_PORT}`. |

### Logs, métricas y OTLP

- **Logs**: Alloy recoge automáticamente la salida de **todos** los contenedores
  del host y la envía a Loki con las etiquetas `compose_project`, `service`, `container`
  y `level` (nivel normalizado). Para excluir un contenedor, ponle la label `logging=false`;
  para agrupar trazas de pila, `logging.multiline=true`.
- **Métricas**: para que Prometheus recoja las métricas de un contenedor conectado a `infra-shared`, añade estas labels:

  ```yaml
  labels:
    prometheus.io/scrape: "true"
    prometheus.io/port: "8080"
    prometheus.io/path: /metrics      # opcional
  ```

- **Sondas activas** (blackbox-exporter): label `probe.http: "https://miapp.pre.localhost/health"`
  o `probe.tcp: "miapp-db:5432"` en el contenedor ([guía](docs/servicios/blackbox-exporter.md)).
- **OTLP**: logs y métricas a `http://alloy:4318` (HTTP) o `alloy:4317` (gRPC), con
  `service.namespace=<proyecto>` para que lleguen con `compose_project`.
- **Alertas**: unas 40 alertas de la infraestructura (Prometheus) y de los
  logs (Loki), con enlaces a los logs y al runbook. Llegan siempre a Mailpit y,
  activándolos en `.env` (`ALERTS_*`), a **Microsoft Teams**, al **correo
  corporativo**, a un webhook y a un heartbeat externo
  ([guía](docs/servicios/alertmanager.md)).
- **Grafana**: dashboards *Entorno PRE* (Resumen, Alertas, Logs, Sondas, ClamAV y
  Observabilidad) con enlaces de cada gráfica a los logs del mismo servicio.
  `make dashboards` añade los de la comunidad (Node Exporter, cAdvisor,
  PostgreSQL, Redis, Caddy, RustFS y Keycloak).
- **SSO**: en el primer arranque Keycloak importa el realm `infra`, con el cliente
  `grafana` y los grupos `infra-admins`, `infra-editors` e `infra-viewers`.

> No conectes a `infra-shared` servicios de tus proyectos con el mismo nombre
> que los de la infraestructura (`postgres`, `redis`...): el DNS de Docker los
> mezclaría.

## Redes

| Red | Uso |
|---|---|
| `infra-shared` | Compartida con los proyectos. Declárala como `external: true` en el compose del proyecto y accede a los servicios por nombre. |
| `infra-backend` | Interna de la infraestructura (supervisión, herramientas). |

## CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) se ejecuta en cada PR y push a `main`:

| Job | Qué prueba |
|---|---|
| Validación | `docker compose config`, shellcheck, JSON, dashboards, cada configuración con la herramienta oficial de su imagen (`caddy validate`, `promtool` con pruebas unitarias de las reglas, `amtool` sobre varias combinaciones de canales, `loki -verify-config`, `alloy`) y la documentación (enlaces y anclas, runbooks, catálogo de alertas, secciones de las guías) |
| Arranque y pruebas de humo | Entorno completo con `up --wait`: vhosts HTTPS con la CA local y basic auth, targets y sondas, logs en Loki (Docker, OTLP, niveles, multilínea), scrape de contenedores etiquetados, consultas de todos los dashboards, **entrega de alertas** de Prometheus, Loki y de un proyecto a Mailpit, correo corporativo, Teams, webhook y heartbeat, realm `infra` y **login SSO real en Grafana**, ACL de Redis, alta y baja de proyecto, backups y ClamAV con EICAR |
| Podman rootless | El mismo arranque y las mismas pruebas de humo con Podman rootless y `compose/podman.yml` |
| Proxy corporativo | mitmproxy como proxy con inspección TLS: sin su CA en `certs/corporate` los contenedores no salen; con ella sí (curl y Go), `NO_PROXY` respeta el tráfico interno, freshclam recibe el proxy y un build con `docker/corp-ca` funciona |

Los scripts están en [`tests/ci/`](tests/ci/). `tests/ci/lint.sh` y `tests/ci/smoke.sh` también se pueden ejecutar en local con el entorno arrancado.

## Seguridad

- `.env`, `certs/local/` (clave privada de la CA), `certs/corporate/` y `projects/` están en `.gitignore`.
- Solo el proxy HTTPS publica puertos en el host; el resto de servicios se publican, si acaso, en `BIND_ADDRESS` (127.0.0.1 por defecto).
