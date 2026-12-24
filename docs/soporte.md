# Herramientas de soporte

Scripts, `Makefile`, utilidades de build e integración continua que acompañan
a los contenedores.

## Estructura del repositorio

```text
.
├── docker-compose.yml        # include de compose/*.yml + redes
├── .env.example              # todas las variables (make env → .env)
├── Makefile                  # punto de entrada de las operaciones
├── compose/                  # un fichero por grupo de servicios
│   ├── common.yml            # servicios base corp / corp-env (proxy + CAs)
│   └── podman.yml            # override para Podman rootless (COMPOSE_FILE)
├── config/<servicio>/        # configuración montada en cada contenedor
├── certs/
│   ├── corporate/            # CAs corporativas (no versionadas)
│   ├── local/                # CA local root.{crt,key} (generada, no versionada)
│   └── generated/            # ca-bundle.pem (generado)
├── scripts/                  # init-env, certs, trust-ca, new-project, remove-project, backup, fetch-dashboards, check-loki-rules, podman-check
├── projects/                 # <proyecto>.env con credenciales y bajas (no versionado)
├── backups/                  # salida de make backup (no versionado)
├── docker/corp-ca/           # instalar CAs en builds de imágenes propias
├── examples/project/         # compose de ejemplo de un proyecto
├── tests/ci/                 # pruebas que ejecuta GitHub Actions
└── docs/                     # esta documentación
```

## Makefile

`make help` lista los objetivos. `S=` limita la acción a uno o varios servicios.

| Objetivo | Qué hace |
|---|---|
| `make init` | `env` + `certs` (idempotente). Lo invocan `up`, `restart`, `config` y `validate` |
| `make env` | Crea `.env` o le añade las variables nuevas de `.env.example` |
| `make certs` | Genera la CA local (si no existe) y regenera el bundle de CAs |
| `make up [S=...]` | Arranca el entorno o los servicios indicados |
| `make down` | Para el entorno (conserva los datos) |
| `make restart [S=...]` | Reinicia |
| `make ps` / `make logs [S=...]` | Estado / logs en vivo |
| `make pull` | Descarga las imágenes de las versiones fijadas |
| `make config` / `make validate` | Muestra la configuración final de Compose / la valida |
| `make new-project NAME=miapp [ARGS=...]` | Alta de un proyecto ([new-project.sh](#new-projectsh)) |
| `make remove-project NAME=miapp` | Retira la configuración de un proyecto sin borrar datos ([remove-project.sh](#remove-projectsh)) |
| `make backup` | Copia de seguridad ([backup.sh](#backupsh)) |
| `make trust-ca` | Instrucciones para confiar en la CA local |
| `make caddy-validate` / `caddy-reload` | Valida el Caddyfile / lo recarga sin cortes |
| `make prom-check` / `prom-reload` | `promtool check` / recarga de Prometheus |
| `make rules-check` | Valida las reglas de Prometheus (`promtool`, con pruebas unitarias) y las de Loki ([check-loki-rules.sh](#check-loki-rulessh)), incluidas las de los proyectos |
| `make am-check` / `am-reload` | Genera la configuración de Alertmanager desde la plantilla y la valida con `amtool` / además la recarga. Los cambios de canales en `.env` requieren `make up S=alertmanager` |
| `make podman-check` | Comprueba que el host está listo para Podman rootless ([podman.md](podman.md)) |
| `make dashboards` | Descarga dashboards de la comunidad (grafana.com o URLs) |

Ejemplos:
```bash
make up S="postgres redis"          # solo bases de datos
make logs S=keycloak
COMPOSE_PROFILES= make up            # sin herramientas de gestión
```

## Scripts

Todos usan `scripts/lib.sh`, con utilidades comunes: lectura de `.env`
(`env_get`), secretos aleatorios con `openssl`, el envoltorio `compose` y
mensajes. Son Bash con `set -euo pipefail` y se pueden ejecutar directamente.

### init-env.sh
- Crea `.env` desde `.env.example` sustituyendo cada `CHANGE_ME` por una
  contraseña aleatoria.
- Si `.env` ya existe, **solo añade** las variables que falten y no modifica
  las existentes.
- **Variable nueva**: añádela a `.env.example` (con `CHANGE_ME` si es secreta)
  y ejecuta `make env`.

### certs.sh
1. **CA local** `certs/local/root.{crt,key}` (EC P-256, 10 años),
   que Caddy usa como raíz para emitir `*.DOMAIN`. Se genera una sola vez; para
   regenerarla, borra `certs/local/` y el volumen `caddy_data`.
2. **Bundle** `certs/generated/ca-bundle.pem` = CAs del sistema
   (`SYSTEM_CA_BUNDLE` o autodetectado) + `certs/corporate/*` (PEM o DER,
   `.crt`/`.pem`/`.cer`) + CA local. Se regenera siempre.

Tras añadir una CA corporativa:
```bash
cp ~/Descargas/proxy-ca.cer certs/corporate/
make certs && make restart
```

### trust-ca.sh
Muestra (sin ejecutar nada con `sudo`) los comandos para instalar
`certs/local/root.crt` en el almacén del sistema (Debian/Ubuntu, Fedora/RHEL,
Arch, macOS, Windows) y en Firefox/NSS.

### new-project.sh
```bash
scripts/new-project.sh <proyecto> [--no-db] [--no-redis] [--no-s3] [--no-keycloak] [--no-observability]
                       [--alerts-teams <url>] [--alerts-email <destinos>] [--alerts-severities <regex>]
```
| Recurso | Qué crea |
|---|---|
| PostgreSQL | Rol y BBDD `<proyecto>` (los guiones se convierten en `_`), sin acceso para `PUBLIC` |
| Redis | Usuario ACL `<proyecto>` limitado a `<proyecto>:*`, persistido con `ACL SAVE` |
| RustFS | Bucket `<proyecto>`, política `project-<proyecto>` y usuario `<proyecto>-xxxx` |
| Keycloak | Realm `<proyecto>` (SMTP de Mailpit) y cliente confidencial `<proyecto>` (PKCE) |
| Observabilidad | `config/prometheus/rules/project-<proyecto>.yml` (`ProjectHttp5xx`), `config/loki/rules/fake/project-<proyecto>.yml` (`ProjectFatalLog`) y la plantilla `config/prometheus/scrape.d/project-<proyecto>.yml`; los valida y recarga Prometheus |
| Avisos (opcional) | Con `--alerts-teams`/`--alerts-email`: `config/alertmanager/projects/<proyecto>.routes.yml` y `.receivers.yml`; regenera y recarga Alertmanager |

- Es **idempotente**: si `projects/<proyecto>.env` existe, reutiliza sus
  credenciales y repara lo que falte. Las reglas ya generadas no se
  sobrescriben; los avisos se regeneran solo si se pasan opciones `--alerts-*`.
- Si algo generado no fuese válido, lo mueve a `projects/<proyecto>.*.invalido.yml`
  para no romper la carga del resto de reglas.
- El nombre debe cumplir `^[a-z][a-z0-9-]{2,30}$`.
- Resultado: `projects/<proyecto>.env` (modo 600) con `DATABASE_URL`,
  `REDIS_URL`, `S3_*`, `OIDC_*`, `SMTP_*`, `CLAMAV_*` y `OTEL_*`. Ver
  [proyectos.md](proyectos.md).
- Para añadir otro recurso por proyecto (por ejemplo, una cola), añade una
  sección `--- Recurso ---` con su opción `--no-x` y sus variables en el
  fichero de salida.

### remove-project.sh
```bash
scripts/remove-project.sh <proyecto>      # make remove-project NAME=<proyecto>
```
Mueve a `projects/<proyecto>.baja-<fecha>/` las reglas, objetivos de scrape,
avisos y vhost de Caddy del proyecto, y recarga Prometheus, Alertmanager y
Caddy. No borra datos (ver [proyectos.md](proyectos.md#5-baja-de-un-proyecto)).

### podman-check.sh
```bash
scripts/podman-check.sh      # make podman-check
```
Comprueba, sin cambiar nada, que el host puede arrancar el entorno con Podman
rootless: versión, cgroups v2 con `memory`, sesión systemd y linger, socket de
la API, CLI `docker` y `docker compose` apuntando a Podman, `COMPOSE_FILE` con
`compose/podman.yml`, `ip_unprivileged_port_start` y puertos del host libres.
Para cada problema indica el comando que lo corrige. Ver [podman.md](podman.md).

### check-loki-rules.sh
```bash
scripts/check-loki-rules.sh [ficheros...]   # por defecto config/loki/rules/fake/*.yml
```
Ejecuta cada expresión LogQL de las reglas contra Loki (en marcha) para
detectar errores antes de que el *ruler* las cargue: un fichero con errores
impide que Loki cargue todas las reglas. Lo usa `make rules-check`.

### backup.sh
```bash
make backup                       # backups/AAAAMMDD-HHMMSS/
scripts/backup.sh /mnt/copias     # otro destino
```
| Fichero | Contenido |
|---|---|
| `postgres.sql.gz` | `pg_dumpall`: todas las BBDD y roles |
| `redis.rdb`, `redis-users.acl` | Snapshot y usuarios ACL |
| `rustfs.tar.gz` | Volumen de datos S3 |
| `grafana.tar.gz`, `uptime-kuma.tar.gz`, `portainer.tar.gz`, `pgadmin.tar.gz` | Volúmenes de esas herramientas |
| `SHA256SUMS` | Sumas de comprobación |

Se hace en caliente (adecuado para PRE) y omite los servicios parados. No
incluye Prometheus, Loki ni ClamAV (datos regenerables). La restauración se
describe en [proyectos.md](proyectos.md#copias-de-seguridad).

### fetch-dashboards.sh
Descarga dashboards de la comunidad a `config/grafana/dashboards/community/`
(no se versionan). Cada fuente puede ser un **ID de grafana.com** o la **URL de
un JSON** (por ejemplo, un dashboard publicado en GitHub). Sin argumentos usa
`GRAFANA_COMMUNITY_DASHBOARDS` o, si no está definida, la lista por defecto:

| Fuente | Dashboard |
|---|---|
| 1860 | Node Exporter Full |
| 14282 | cAdvisor |
| 9628 | PostgreSQL |
| 763 | Redis |
| 22870 | Caddy |
| 25751 | RustFS (OTLP) |
| keycloak/keycloak-grafana-dashboard | Keycloak *troubleshooting* y *capacity planning* (oficiales) |

Adaptaciones automáticas:
- `${DS_*}` y las variables de tipo datasource pasan a los `uid` fijos
  (`prometheus`, `loki`).
- La variable `namespace` de los dashboards pensados para Kubernetes se
  convierte en una constante vacía (aquí las series no tienen esa label).
- Ajustes concretos de labels (job de RustFS y de Keycloak), en `PATCHES`.

Usa el proxy y el bundle de CAs del `.env`.
```bash
scripts/fetch-dashboards.sh 1860 763
scripts/fetch-dashboards.sh https://raw.githubusercontent.com/org/repo/main/dashboard.json
```

## docker/corp-ca: CAs en imágenes propias

`install-ca.sh` instala un bundle de CAs dentro de una imagen **durante el
build**, para que `apt`, `apk`, `dnf`, `pip`, `npm`, Maven y otros funcionen
tras un proxy con inspección TLS. Es compatible con Alpine, Debian/Ubuntu y
RHEL/UBI/Fedora.

```dockerfile
# Dockerfile del proyecto (ver docker/corp-ca/Dockerfile.example)
FROM eclipse-temurin:21-jre
COPY --from=corp-ca install-ca.sh /usr/local/bin/install-ca.sh
COPY --from=corp-certs ca-bundle.pem /tmp/ca-bundle.pem
RUN sh /usr/local/bin/install-ca.sh /tmp/ca-bundle.pem
```
```yaml
# compose del proyecto
services:
  api:
    build:
      context: .
      additional_contexts:
        corp-ca: ../entorno-pre/docker/corp-ca
        corp-certs: ../entorno-pre/certs/generated
      args:
        HTTP_PROXY: ${HTTP_PROXY:-}
        HTTPS_PROXY: ${HTTPS_PROXY:-}
```
Detalle en [proxy-corporativo.md](proxy-corporativo.md#2-builds).

## Integración continua

`.github/workflows/ci.yml` se ejecuta en cada PR, en cada *push* a `main` y bajo demanda:

| Job | Qué comprueba | Script |
|---|---|---|
| **lint** | `docker compose config`, rotación de logs en todos los servicios, `caddy validate`, `promtool check config` / `check rules` / `test rules`, `amtool` sobre la configuración generada con varias combinaciones de canales, `alloy validate`/`fmt`, Loki `-verify-config`, JSON y `uid` de datasources de los dashboards, número de servicios por profile, `shellcheck`; documentación: enlaces y anclas internos y de los runbooks (`check-links.py`), catálogo de alertas completo en `observabilidad.md` y secciones comunes de las guías | `tests/ci/lint.sh` |
| **smoke** | Arranca todo salvo ClamAV con `--wait` y prueba cada servicio: salud, HTTPS por Caddy con la CA local, basic auth, OIDC y SSO de Grafana, objetivos, sondas y reglas de Prometheus, *scrape* por labels, logs en Loki (etiquetas, niveles, multilínea, OTLP), dashboards (todas sus consultas), alertas de extremo a extremo (receptor HTTP de prueba `ci-receiver` para Teams, webhook y heartbeat; Mailpit para el correo), ACL de Redis, `new-project.sh` (aislamiento, idempotencia, reglas y avisos del proyecto), `remove-project.sh` y `backup.sh` | `tests/ci/smoke.sh` |
| | ClamAV con EICAR (`continue-on-error`: el CDN de firmas limita a los *runners*) | `tests/ci/clamav.sh` |
| **podman** | Podman rootless en el runner (sysctl, delegación de cgroups, linger, `podman.socket`), `make podman-check`, arranque con `compose/podman.yml` y las mismas pruebas de humo | `tests/ci/smoke.sh` |
| **corp-proxy** | Con mitmproxy como proxy con inspección TLS: sin la CA falla y con ella funciona, `NO_PROXY`, freshclam y build con `docker/corp-ca` | `tests/ci/corp-proxy.sh` |

- `tests/ci/lib.sh` define `check`, `retry`, `summary` y `https` (curl con
  `--resolve` de los subdominios hacia 127.0.0.1 y `--cacert` de la CA local).
- Si hay secretos `DOCKERHUB_USERNAME`/`DOCKERHUB_TOKEN`, se hace login para
  evitar el límite de descargas.
- Los logs y el estado se suben como artefacto (`smoke-logs`, `corp-proxy-logs`).

Ejecutar en local (Docker disponible):
```bash
tests/ci/lint.sh
make up && tests/ci/smoke.sh
```
> `corp-proxy.sh` modifica `.env` y `certs/corporate`: está pensado para CI.

**Al añadir un servicio**, añade sus comprobaciones a `smoke.sh` (con
`check "descripción" comando` o `retry`) y, si tiene configuración propia, su
validación a `lint.sh`. Para revisar los enlaces de la documentación sin
Docker: `tests/ci/check-links.py`.
