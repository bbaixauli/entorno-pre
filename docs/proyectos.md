# Usar el entorno desde un proyecto

Guía para conectar una aplicación al entorno PRE compartido. Hay un ejemplo
completo en [`examples/project/docker-compose.yml`](../examples/project/docker-compose.yml).

## 1. Alta del proyecto

```bash
make new-project NAME=miapp
```

Crea, de forma idempotente:

| Recurso | Qué se crea | Aislamiento |
|---|---|---|
| PostgreSQL | usuario y BBDD `miapp` (con `-` → `_`) | Sin `CONNECT` a otras BBDD |
| Redis | usuario ACL `miapp` | Solo claves y canales `miapp:*`; sin comandos `@admin` ni `@dangerous` |
| RustFS | bucket `miapp` y un usuario S3 propio | La política solo da acceso a ese bucket |
| Keycloak | realm `miapp` con el cliente confidencial `miapp` (PKCE) | Realm independiente |
| Observabilidad | reglas de alerta propias (Prometheus y Loki) y plantilla de objetivos de scrape | Ficheros `project-miapp.yml` fuera de git ([sección 4](#4-observabilidad-del-proyecto)) |

Las credenciales quedan en `projects/miapp.env` (fuera de git). Si vuelves a
ejecutarlo se reutilizan, y las reglas ya generadas no se sobrescriben, así que
puedes repetirlo sin romper nada. Para omitir partes:
`scripts/new-project.sh miapp --no-s3 --no-keycloak --no-observability`.

Para que los avisos del proyecto lleguen también a su equipo:
```bash
scripts/new-project.sh miapp \
  --alerts-teams "https://...logic.azure.com/workflows/..." \
  --alerts-email "equipo-miapp@miempresa.com" \
  --alerts-severities "critical|warning"
# o: make new-project NAME=miapp ARGS="--alerts-email equipo-miapp@miempresa.com"
```

## 2. Conectar el compose del proyecto

```yaml
services:
  web:
    env_file: .env.pre          # copia de projects/miapp.env
    networks: [default, infra-shared]

networks:
  infra-shared:
    external: true
```

Desde los contenedores conectados a `infra-shared`:

| Servicio | Dirección |
|---|---|
| PostgreSQL | `postgres:5432` |
| Redis | `redis:6379` (con usuario: `redis://miapp:<pass>@redis:6379/0`) |
| S3 | `http://rustfs:9000` con **path-style** (`forcePathStyle` / `s3_use_path_style`) |
| OIDC | issuer `https://auth.${DOMAIN}/realms/miapp` |
| SMTP | `mailpit:1025`, sin TLS (los correos se ven en `https://mail.${DOMAIN}`) |
| Antivirus | `clamav:3310` (protocolo clamd, comando `INSTREAM`) |
| OTLP | `http://alloy:4318` (HTTP) / `alloy:4317` (gRPC) |

> ⚠️ No conectes a `infra-shared` servicios propios con nombres de la
> infraestructura (`postgres`, `redis`, `grafana`...): el DNS de Docker
> devolvería varias IPs para el mismo nombre.

### Confiar en la CA local y en las corporativas

Las URLs `https://*.${DOMAIN}` usan la CA local del entorno. Si tu aplicación
las llama (p. ej. el issuer OIDC), monta el bundle del entorno:

```yaml
    volumes:
      - ../entorno-pre/certs/generated/ca-bundle.pem:/etc/ssl/certs/ca-certificates.crt:ro
    environment:
      NODE_EXTRA_CA_CERTS: /etc/ssl/certs/ca-certificates.crt   # Node
      REQUESTS_CA_BUNDLE: /etc/ssl/certs/ca-certificates.crt    # Python
```

Para Java, importa el bundle en el truststore o usa
`-Djavax.net.ssl.trustStore` con un PKCS12 generado a partir de él. Si haces
build detrás del proxy corporativo, consulta [proxy-corporativo.md](proxy-corporativo.md#2-builds).

### Llamar a URLs públicas desde contenedores

Los subdominios de la infraestructura (`auth.`, `s3.`, `grafana.`...) ya
resuelven a Caddy dentro de `infra-shared`. Para los del proyecto, apunta el
nombre a la IP fija de Caddy:

```yaml
    extra_hosts:
      - "miapp.pre.localhost:172.30.250.10"   # CADDY_SHARED_IP
```

## 3. Publicar el proyecto por HTTPS

Crea `config/caddy/projects/miapp.caddy` en el entorno:

```caddy
miapp.{$DOMAIN} {
	import common
	reverse_proxy miapp-web-1:8080
}
```

y aplica con `make caddy-reload`. Más opciones en
[config/caddy/projects/README.md](../config/caddy/projects/README.md).

## 4. Observabilidad del proyecto

Todo lo del proyecto se ve en Grafana sin tocar la configuración base del
entorno. Las etiquetas comunes son `compose_project` (el `name:` del compose, o
`service.namespace` en OTLP) y `service`.

### Logs
Se recogen automáticamente de la salida estándar de **todos** los contenedores
y aparecen en Grafana (dashboards *Entorno PRE - Logs* y *Resumen*, o Explore →
Loki) con las etiquetas `compose_project`, `service`, `container`, `stream` y
`level`: `{compose_project="miapp", level="error"}`.

- Escribe en stdout/stderr, **mejor en JSON** con un campo `level` (o `severity`)
  y `msg`. También se reconoce `level=info` (logfmt) y una palabra de nivel en
  mayúsculas al principio de la línea (`2026-01-01 10:00:00 ERROR ...`).
  Si no se reconoce, `level="unknown"`.
- **Trazas de pila** (Java, Python): label `logging.multiline: "true"` en el
  contenedor. Cada entrada debe empezar por fecha, hora, `{`, `[` o una palabra
  de nivel; las demás líneas se unen a la anterior.
- **Rotación local**: añade a cada servicio `logging` con `max-size`/`max-file`
  (ver `examples/project/docker-compose.yml`) o configúralo en el daemon
  (`/etc/docker/daemon.json`: `"log-opts": {"max-size": "10m", "max-file": "3"}`).
- Para excluir un contenedor, ponle la label `logging=false`.
- Todos los usuarios de Grafana ven los logs de todos los proyectos (Loki sin
  multi-tenancy): no escribas secretos en los logs.

### Métricas
Añade estas labels al contenedor conectado a `infra-shared`; Alloy las descubre
y envía a Prometheus con `compose_project` y `service`:

```yaml
labels:
  prometheus.io/scrape: "true"
  prometheus.io/port: "8080"
  prometheus.io/path: /metrics       # opcional
  prometheus.io/job: miapp-web       # opcional (por defecto el servicio compose)
```

Objetivos que Alloy no puede descubrir (servicios fuera de Docker u otras
máquinas): `config/prometheus/scrape.d/project-miapp.yml`, generado como
plantilla por `new-project.sh`. Pon a sus objetivos las labels
`compose_project` y `service`, y aplica con `make prom-reload`. Prometheus está
en `infra-backend`: el destino debe ser accesible desde esa red.

### OTLP (logs y métricas)
`OTEL_EXPORTER_OTLP_ENDPOINT=http://alloy:4318` y
`OTEL_RESOURCE_ATTRIBUTES=service.namespace=miapp` (ya en `projects/miapp.env`),
más `OTEL_SERVICE_NAME` en cada servicio. Alloy copia `service.namespace` a
`compose_project` y `service.name` a `service`, así que los datos OTLP se
filtran igual que los de los contenedores. En los logs OTLP el nivel va como
metadato: `{compose_project="miapp"} | level="error"`. Las trazas no se
almacenan, porque el entorno no incluye un backend de trazas.

### Sondas de disponibilidad
Label `probe.http: "https://miapp.pre.localhost/health"` (o `probe.tcp:
"miapp-db:5432"`) en el contenedor: blackbox-exporter la comprueba cada 30 s y
la alerta general `EndpointDown` avisa si falla
([blackbox-exporter.md](servicios/blackbox-exporter.md)).

### Alertas
**Ya cubiertas por las reglas generales**, con la etiqueta `compose_project`
del proyecto: objetivo de métricas caído (`TargetDown`), sonda fallando
(`EndpointDown`), reinicios, OOM y memoria cerca del límite de sus contenedores,
picos de errores (`LogErrorRateHigh`) y falta de memoria (`LogOutOfMemory`) en
sus logs.

**Reglas propias** (generadas por `new-project.sh`, fuera de git, editables):

| Fichero | Reglas generadas |
|---|---|
| `config/prometheus/rules/project-miapp.yml` | `ProjectHttp5xx`: más del 5 % de respuestas 5xx en su vhost (`miapp.DOMAIN` y subdominios) durante 5 min. Sustituye a la general `CaddyHigh5xxRate` para esos hosts. Ejemplo comentado de latencia p95 |
| `config/loki/rules/fake/project-miapp.yml` | `ProjectFatalLog`: cualquier línea de nivel `fatal`. Ejemplo comentado de umbral de errores propio |

Añade las tuyas en esos mismos ficheros, manteniendo `compose_project` en el
`by (...)` o en `labels`, y valida y aplica:
```bash
make rules-check     # promtool (Prometheus) y ejecución de cada expresión LogQL contra Loki
make prom-reload     # Loki recarga sus reglas solo, en un minuto
```
> Un error en un fichero de reglas de Loki impide que Loki cargue **todas** las
> reglas (también las del entorno): ejecuta siempre `make rules-check`.

### Avisos
Todas las alertas llegan a Mailpit y, según su severidad, a los canales
generales del entorno (Teams, correo corporativo...; ver
[alertmanager.md](servicios/alertmanager.md)). Con `--alerts-teams` y/o
`--alerts-email`, `new-project.sh` añade además una **ruta y un receptor del
proyecto** (`config/alertmanager/projects/miapp.*.yml`, fuera de git) que envía
las alertas con `compose_project="miapp"` y las severidades elegidas a su canal
de Teams o a su correo (por el SMTP corporativo de `ALERTS_EMAIL_*`). Volver a
ejecutarlo con otras opciones los regenera; sin opciones se conservan.

> Los ficheros de `config/alertmanager/projects/` tienen permisos 644 (los lee
> el usuario sin privilegios de Alertmanager) y pueden contener la URL del
> webhook de Teams: cualquier usuario del host puede leerla.

### Dashboards
- *Entorno PRE - Logs*: elige el proyecto en la variable *Proyecto*.
- *Entorno PRE - Resumen*: CPU, memoria y errores por servicio, con enlace de
  cada serie a sus logs.
- *Entorno PRE - Alertas*: alertas activas filtrables por `compose_project`.
- Dashboards propios del proyecto: créalos en Grafana (carpeta *General* u otra
  nueva) o versiónalos en el repositorio del proyecto e impórtalos.

## 5. Baja de un proyecto

```bash
make remove-project NAME=miapp
```
Retira la configuración del proyecto (reglas, objetivos de scrape, avisos y
vhost de Caddy), la guarda en `projects/miapp.baja-<fecha>/` y recarga los
servicios. **No borra datos**. Borrarlos no está automatizado a propósito; estos
son los pasos manuales:

```bash
# PostgreSQL
docker compose exec postgres psql -U postgres -c 'DROP DATABASE miapp' -c 'DROP ROLE miapp'
# Redis (las claves miapp:* hay que borrarlas aparte)
docker compose exec redis redis-cli --user admin --askpass ACL DELUSER miapp
docker compose exec redis redis-cli --user admin --askpass ACL SAVE
# RustFS y Keycloak: desde sus consolas (bucket/usuario/política y realm)
rm projects/miapp.env
```

## Copias de seguridad

`make backup` deja en `backups/<fecha>/` el volcado de PostgreSQL (incluye
Keycloak), el snapshot y el ACL de Redis, y los datos de RustFS, Grafana, Uptime Kuma,
Portainer y pgAdmin, junto con sus `SHA256SUMS`. Restauración básica:

```bash
gunzip -c backups/<fecha>/postgres.sql.gz | docker compose exec -T postgres psql -U postgres -d postgres
docker compose exec -T rustfs sh -c 'tar xzf - -C /data' < backups/<fecha>/rustfs.tar.gz
```
