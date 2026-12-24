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

Las credenciales quedan en `projects/miapp.env` (fuera de git). Si vuelves a
ejecutarlo se reutilizan, así que puedes repetirlo sin romper nada. Para omitir
partes: `scripts/new-project.sh miapp --no-s3 --no-keycloak`.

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

## 4. Logs y métricas

- **Logs**: se recogen automáticamente de la salida estándar y aparecen en Grafana
  (dashboards *Entorno PRE - Logs* y *Resumen*, o Explore → Loki) con las etiquetas
  `compose_project`, `service`, `container`, `stream` y `level`:
  `{compose_project="miapp", level="error"}`.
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
- **Métricas** Prometheus: añade estas labels al contenedor:

  ```yaml
  labels:
    prometheus.io/scrape: "true"
    prometheus.io/port: "8080"
    prometheus.io/path: /metrics       # opcional
    prometheus.io/job: miapp-web       # opcional (por defecto el servicio compose)
  ```

- **OTLP** (logs y métricas): `OTEL_EXPORTER_OTLP_ENDPOINT=http://alloy:4318` y
  `OTEL_RESOURCE_ATTRIBUTES=service.namespace=miapp` (ya en `projects/miapp.env`),
  más `OTEL_SERVICE_NAME` en cada servicio. Alloy copia `service.namespace` a
  `compose_project` y `service.name` a `service`, así que los datos OTLP se
  filtran igual que los de los contenedores. En los logs OTLP el nivel va como
  metadato: `{compose_project="miapp"} | level="error"`.
  Las trazas no se almacenan, porque el entorno no incluye un backend de trazas.
- **Alertas**: las reglas propias del proyecto van en `config/prometheus/rules/<proyecto>.yml`
  del entorno y se aplican con `make prom-reload`.
- **Disponibilidad**: añade los endpoints a Uptime Kuma (`https://status.${DOMAIN}`).

## 5. Baja de un proyecto

No está automatizada a propósito, porque borra datos. Pasos manuales:

```bash
# PostgreSQL
docker compose exec postgres psql -U postgres -c 'DROP DATABASE miapp' -c 'DROP ROLE miapp'
# Redis (las claves miapp:* hay que borrarlas aparte)
docker compose exec redis redis-cli --user admin --askpass ACL DELUSER miapp
docker compose exec redis redis-cli --user admin --askpass ACL SAVE
# RustFS y Keycloak: desde sus consolas (bucket/usuario/política y realm)
rm projects/miapp.env config/caddy/projects/miapp.caddy && make caddy-reload
```

## Copias de seguridad

`make backup` deja en `backups/<fecha>/` el volcado de PostgreSQL (incluye
Keycloak), el snapshot y el ACL de Redis, y los datos de RustFS, Grafana, Uptime Kuma,
Portainer y pgAdmin, junto con sus `SHA256SUMS`. Restauración básica:

```bash
gunzip -c backups/<fecha>/postgres.sql.gz | docker compose exec -T postgres psql -U postgres -d postgres
docker compose exec -T rustfs sh -c 'tar xzf - -C /data' < backups/<fecha>/rustfs.tar.gz
```
