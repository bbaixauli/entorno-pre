# Arquitectura

El entorno PRE es un conjunto de servicios de infraestructura que corren en un
único host con Docker Compose y que **comparten varios proyectos**. Cada
proyecto tiene su propio `docker-compose.yml` y se conecta a la red
`infra-shared` para usar las bases de datos, el almacenamiento S3, la identidad,
el antivirus, el correo de pruebas y la observabilidad.

## 1. Componentes

```mermaid
flowchart TB
  user([Navegador / host]) -->|"https://*.pre.localhost :443"| caddy

  subgraph shared["red infra-shared (proyectos + infraestructura)"]
    caddy[Caddy<br/>proxy HTTPS]
    pg[(PostgreSQL)]
    redis[(Redis)]
    rustfs[(RustFS S3)]
    kc[Keycloak]
    clam[ClamAV]
    mail[Mailpit SMTP]
    alloy[Alloy<br/>recolector]
    proj1[[Proyecto A]]
    proj2[[Proyecto B]]
  end

  subgraph backend["red infra-backend (solo infraestructura)"]
    prom[Prometheus]
    am[Alertmanager]
    loki[Loki]
    graf[Grafana]
    exp[Exporters<br/>node · cAdvisor · pg · redis]
    bb[blackbox-exporter<br/>sondas]
    sp[socket-proxy]
    tools[Homepage · Portainer · Dozzle<br/>pgAdmin · Redis Commander · Kuma]
  end

  proj1 & proj2 --> pg & redis & rustfs & kc & clam & mail
  proj1 & proj2 -.OTLP / logs / métricas.-> alloy
  kc --> pg
  alloy -->|logs| loki
  alloy -->|remote write| prom
  alloy --> sp
  prom --> exp
  alloy -->|sondas| bb
  loki -->|alertas sobre logs| am
  prom --> am --> mail
  graf --> prom & loki & am
  caddy --> kc & rustfs & graf & prom & am & mail & tools
  sp -->|solo lectura| docker[(docker.sock)]
```

| Grupo | Fichero | Servicios |
|---|---|---|
| Proxy | `compose/proxy.yml` | caddy |
| Datos | `compose/data.yml` | postgres, redis |
| Almacenamiento | `compose/storage.yml` | rustfs |
| Identidad | `compose/identity.yml` | keycloak |
| Seguridad | `compose/security.yml` | clamav |
| Supervisión | `compose/monitoring.yml` | prometheus, alertmanager, mailpit, blackbox-exporter, node-exporter, cadvisor, postgres-exporter, redis-exporter |
| Observabilidad | `compose/observability.yml` | socket-proxy, loki, alloy, grafana |
| Gestión (profile `tools`) | `compose/tools.yml` | homepage, portainer, dozzle, pgadmin, redis-commander, uptime-kuma |
| Base reutilizable | `compose/common.yml` | `base` (rotación de logs), `corp-env` y `corp` (proxy y CAs); no arrancan, se usan con `extends` |

El `docker-compose.yml` raíz solo contiene `include:` de esos ficheros y la
definición de las redes. Todos los ficheros comparten el `.env` de la raíz.

## 2. Redes

| Red | Subred por defecto | Quién está | Para qué |
|---|---|---|---|
| `infra-shared` | `172.30.250.0/24` (`INFRA_SHARED_SUBNET`) | Servicios que usan los proyectos + Caddy, Alloy, Grafana, Uptime Kuma + **los proyectos** | Los proyectos la declaran `external: true` y acceden por nombre (`postgres`, `redis`...) |
| `infra-backend` | `172.30.251.0/24` (`INFRA_BACKEND_SUBNET`) | Toda la infraestructura | Supervisión y herramientas que los proyectos no deben ver |

- Las subredes son **fijas y configurables** para evitar colisiones con rangos
  corporativos (VPN, sedes).
- Caddy tiene **IP fija** en `infra-shared` (`CADDY_SHARED_IP`, `172.30.250.10`)
  y **alias de red** con todos los subdominios de la infraestructura
  (`auth.pre.localhost`, `grafana.pre.localhost`...). Así un contenedor que
  llama a `https://auth.pre.localhost` llega a Caddy y obtiene el mismo
  certificado y el mismo issuer OIDC que el navegador.
- **Solo Caddy publica puertos de uso general** (80/443, en `PROXY_BIND_ADDRESS`).
  Postgres, Redis y ClamAV publican además un puerto en `BIND_ADDRESS`
  (127.0.0.1) para acceder desde el host.

## 3. Flujos principales

### 3.1 Petición HTTPS desde el navegador

```mermaid
sequenceDiagram
  participant B as Navegador
  participant C as Caddy
  participant S as Servicio (p. ej. Grafana)
  B->>B: grafana.pre.localhost → 127.0.0.1 (*.localhost)
  B->>C: TLS (certificado emitido por la CA local)
  C->>C: basic auth (solo UIs sin login propio)
  C->>S: HTTP en la red Docker (X-Forwarded-*)
  S-->>B: respuesta
```

`*.localhost` resuelve a 127.0.0.1 en navegadores y en systemd-resolved, por lo
que no hace falta tocar DNS. El certificado lo emite Caddy con una CA
intermedia firmada por la **CA local** (`certs/local/root.crt`), en la que hay
que confiar una vez (`make trust-ca`).

### 3.2 Logs

```mermaid
flowchart LR
  c1[contenedor infra] & c2[contenedor proyecto] -->|stdout/stderr| d[(Docker)]
  d -->|API solo lectura| sp[socket-proxy] --> a[Alloy loki.source.docker]
  app[app con OpenTelemetry] -->|OTLP 4317/4318| a2[Alloy otelcol] -->|/otlp| l
  a -->|push| l[Loki] --> g[Grafana]
```

Alloy descubre todos los contenedores del host y envía su salida a Loki con
las etiquetas `container`, `compose_project`, `service`, `stream`,
`environment` y `level` (nivel normalizado: `debug`, `info`, `warn`, `error`,
`fatal` o `unknown`). Un contenedor con la label `logging=false` se excluye, y
con `logging.multiline=true` sus trazas de pila se agrupan en una entrada.

**Etiquetas comunes.** `compose_project` y `service` identifican el origen de
todos los datos: logs y métricas de contenedores (labels de Docker), objetivos
de la infraestructura en Prometheus (`compose_project="infra"`), métricas de
cAdvisor por contenedor y datos OTLP (Alloy las rellena desde
`service.namespace` y `service.name`). Así se filtra y se alerta por proyecto
y servicio con independencia del origen.

Los logs locales de Docker rotan (`LOG_MAX_SIZE`, `LOG_MAX_FILE`, servicio base
`base` de `compose/common.yml`): el histórico está en Loki.

### 3.3 Métricas y alertas

```mermaid
flowchart LR
  p[Prometheus] -->|scrape| e[exporters · Caddy · Keycloak · Loki · Alloy · Grafana · Mailpit]
  proj[contenedor con labels prometheus.io/*] -->|scrape| a[Alloy] -->|remote write| p
  probe[contenedor con labels probe.*] -.descubrimiento.-> a
  a -->|/probe| bb[blackbox-exporter] -->|HTTP/TCP| probe
  otlp[app OTLP · RustFS] --> a2[Alloy] -->|OTLP| p
  logs[logs de ClamAV] --> a3[Alloy stage.metrics] -->|scrape| p
  p -->|reglas| am[Alertmanager]
  l[Loki ruler] -->|alertas sobre logs| am
  l -->|reglas de registro| p
  g[Grafana] -->|alertas de Grafana| am
  am -->|siempre| m[Mailpit]
  am -.->|opcionales| ch[Teams · correo corporativo · webhook · heartbeat]
```

Las alertas de Prometheus, Loki y Grafana salen todas por Alertmanager, que
las envía siempre a Mailpit y, según la severidad, a los canales activados en
`.env` ([alertmanager.md](servicios/alertmanager.md)).

Orígenes de métricas de la infraestructura:

| Origen | Servicios |
|---|---|
| Scrape directo de Prometheus | Prometheus, Alertmanager, node-exporter, cAdvisor, postgres-exporter, redis-exporter, Caddy, Keycloak (incluidos los eventos de usuario), Loki, Alloy, Grafana, Mailpit, blackbox-exporter, Uptime Kuma (si hay `UPTIME_KUMA_API_KEY`) |
| OTLP a través de Alloy | RustFS (no tiene endpoint `/metrics`) |
| Derivadas de los logs (Alloy) | ClamAV: detecciones y actualizaciones de firmas |
| Sondas (blackbox-exporter) | Todos los servicios con labels `probe.http` / `probe.tcp`, incluidas las herramientas sin métricas propias |

### 3.4 Inicio de sesión (OIDC)

```mermaid
sequenceDiagram
  participant B as Navegador
  participant G as Grafana
  participant K as Keycloak (realm infra)
  B->>G: /login/generic_oauth
  G-->>B: 302 a https://auth.pre.localhost/realms/infra/...auth
  B->>K: login usuario/contraseña
  K-->>B: 302 a Grafana con code
  B->>G: /login/generic_oauth?code=...
  G->>K: token + userinfo (https://auth.pre.localhost vía alias → Caddy, CA del bundle)
  G-->>B: sesión (rol según el claim roles)
```

Los proyectos siguen el mismo patrón con su propio realm (`new-project.sh`).

## 4. Certificados y confianza

| Fichero | Origen | Uso |
|---|---|---|
| `certs/local/root.{crt,key}` | `make certs` (una vez, 10 años) | Raíz de la CA de Caddy para `*.DOMAIN`. **La clave no se versiona.** |
| `certs/corporate/*.crt` | Lo copias tú | CAs corporativas (proxy con inspección TLS, servicios internos) |
| `certs/generated/ca-bundle.pem` | `make certs` | CAs del sistema + corporativas + CA local. Se monta en los contenedores |

El bundle se monta mediante los servicios base de `compose/common.yml`:

- **`corp`**: en `/etc/ssl/certs/ca-certificates.crt` (sustituye el almacén
  del sistema en Alpine/Debian/Ubuntu/busybox) y en `/certs/ca-bundle.pem`, más
  `SSL_CERT_FILE`, `CURL_CA_BUNDLE`, `REQUESTS_CA_BUNDLE` y `NODE_EXTRA_CA_CERTS`.
- **`corp-env`**: igual pero sin sustituir el almacén del sistema (para
  imágenes RHEL/UBI como Keycloak, que usa `KC_TRUSTSTORE_PATHS`).

Ambos inyectan también `HTTP_PROXY`, `HTTPS_PROXY` y un `NO_PROXY` que siempre
incluye los nombres de los servicios, las subredes internas, `localhost` y
`*.DOMAIN`. Detalle en [proxy-corporativo.md](proxy-corporativo.md).

## 5. Persistencia

Todos los datos viven en **volúmenes con nombre** (`infra_<volumen>`):

| Volumen | Servicio | Contenido |
|---|---|---|
| `postgres_data` | postgres | Todas las BBDD (incluidas Keycloak y proyectos) |
| `redis_data` | redis | AOF/RDB y `acl/users.acl` (usuarios de proyectos) |
| `rustfs_data`, `rustfs_logs` | rustfs | Objetos S3, metadatos, IAM |
| `clamav_db` | clamav | Firmas de virus |
| `prometheus_data` | prometheus | Series temporales |
| `alertmanager_data` | alertmanager | Silencios y estado de notificaciones |
| `mailpit_data` | mailpit | Correos recibidos |
| `loki_data` | loki | Logs |
| `alloy_data` | alloy | WAL y posiciones de lectura |
| `grafana_data` | grafana | BBDD SQLite de Grafana (usuarios, preferencias) |
| `caddy_data`, `caddy_config` | caddy | CA intermedia y certificados emitidos |
| `portainer_data`, `pgadmin_data`, `uptime_kuma_data` | herramientas | Configuración propia |

`make down` conserva los volúmenes. `docker compose down -v` **los borra**.
Copias de seguridad: `make backup` ([soporte.md](soporte.md#backupsh)).

## 6. Seguridad

- `.env`, `certs/local/`, `certs/corporate/` y `projects/` no se versionan.
- Credenciales generadas aleatoriamente (`make env`), nunca valores por defecto.
- Aislamiento entre proyectos:
  - PostgreSQL: cada proyecto tiene su usuario y su BBDD, sin `CONNECT` para `PUBLIC`.
  - Redis: ACL limitada al prefijo `<proyecto>:*`, con el usuario `default` deshabilitado.
  - S3: una política por bucket.
  - Keycloak: un realm por proyecto.
- UIs sin login propio protegidas con basic auth en Caddy.
- La API de Docker se expone en **solo lectura** mediante socket-proxy;
  únicamente Portainer (que gestiona contenedores) monta el socket con escritura.
- Puertos directos solo en 127.0.0.1 por defecto.

## 7. Profiles y arranque

- `COMPOSE_PROFILES=tools` (por defecto) arranca también las herramientas de
  gestión. Si se deja vacío, solo se arranca la infraestructura (18 servicios en lugar de 24).
- Las dependencias usan `depends_on` con `condition: service_healthy` cuando
  importa el orden (Keycloak espera a Postgres; los exporters, a sus servicios).
- Todos los servicios tienen `restart: unless-stopped` y límite de memoria.
- Healthcheck: lo definen en Compose los servicios de los que dependen otros o
  que la CI espera con `--wait`. Algunas imágenes traen el suyo propio
  (cAdvisor, Mailpit, Uptime Kuma). Loki, Alloy y los exporters usan imágenes
  mínimas sin `wget`: los vigila Prometheus (alerta `TargetDown`) y la CI
  comprueba que responden.

## 8. Recursos

Orden de magnitud con el entorno en reposo: 5-6 GB de RAM. Los mayores
consumidores son ClamAV (~1,5 GB, que se duplica al recargar firmas), Keycloak
(~700 MB), Prometheus, RustFS y Postgres. Los límites se ajustan con las
variables `*_MEMORY_LIMIT`.

## 9. Añadir un servicio nuevo a la infraestructura

1. **Compose**: crea `compose/<grupo>.yml` (o añádelo a uno existente) con la
   imagen fijada mediante una variable de `.env`:

   ```yaml
   services:
     miservicio:
       image: vendor/miservicio:${MISERVICIO_VERSION:?}
       extends:                    # corp si sale a Internet o llama a https://*.DOMAIN;
         file: common.yml          # base en otro caso (rotación de logs)
         service: corp
       restart: unless-stopped
       environment:
         TZ: ${TZ:-UTC}
       volumes:
         - miservicio_data:/data
       networks: [backend]         # + shared si lo usan los proyectos
       healthcheck:
         test: ["CMD", "wget", "-q", "-Y", "off", "-O", "/dev/null", "http://127.0.0.1:8080/health"]
       deploy:
         resources:
           limits:
             memory: 256M
   volumes:
     miservicio_data:
   ```

   > Usa `wget -Y off` en los healthchecks: el `wget` de busybox ignora
   > `no_proxy` y, detrás de un proxy corporativo, enviaría al proxy incluso
   > las peticiones a 127.0.0.1.

2. **`docker-compose.yml`**: añade el fichero a `include:` si es nuevo.
3. **`.env.example`**: versión y variables (`CHANGE_ME` para los secretos).
   `make env` las incorpora a los `.env` existentes.
4. **`NO_PROXY`**: añade el nombre del servicio a la lista de `compose/common.yml`.
5. **HTTPS**: `config/caddy/sites/NN-miservicio.caddy` y el alias
   `miservicio.${DOMAIN}` en `compose/proxy.yml` si otros contenedores tienen que
   llegar a la URL pública.
6. **Observabilidad** ([observabilidad.md](observabilidad.md)):
   - Logs: automáticos. Si su formato de nivel no se reconoce, añade un
     `stage.match` para el servicio en `config/alloy/config.alloy` (como
     PostgreSQL, Redis o ClamAV); si escribe trazas de varias líneas, la label
     `logging.multiline: "true"`.
   - Métricas: job en `config/prometheus/prometheus.yml` si expone `/metrics`
     (con `compose_project: infra` y `service`), o OTLP a `alloy:4318`.
   - Sonda: label `probe.http` o `probe.tcp` (y `probe.module` si hace falta).
   - Alertas: un fichero en `config/prometheus/rules/` con `severity`,
     `runbook_url` (la sección de problemas habituales de su guía) y
     `dashboard`, pruebas en `config/prometheus/tests/` (`make rules-check`) y
     su fila en el catálogo de [observabilidad.md](observabilidad.md#catálogo-de-alertas)
     (la CI comprueba que no falte).
   - Homepage: entrada en `config/homepage/services.yaml`.
7. **Pruebas**: comprobación en `tests/ci/smoke.sh` y, si aplica, validación de
   su configuración en `tests/ci/lint.sh`.
8. **Documentación**: `docs/servicios/miservicio.md` con las secciones comunes
   (la CI comprueba que estén) y su fila en `docs/README.md`.
