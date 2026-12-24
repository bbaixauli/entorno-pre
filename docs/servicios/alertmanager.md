# Alertmanager

## Qué es
[Alertmanager](https://prometheus.io/docs/alerting/latest/alertmanager/) recibe
las alertas de Prometheus, Loki y Grafana, las agrupa, elimina duplicados,
aplica silencios e inhibiciones y las envía a los canales de notificación.

## Para qué se usa aquí
Es el **punto único de salida de las alertas** del entorno:

| Origen | Reglas | Ejemplos |
|---|---|---|
| Prometheus | `config/prometheus/rules/*.yml` (métricas) | servicio caído, disco lleno, certificado a punto de caducar |
| Loki | `config/loki/rules/fake/*.yml` (logs) | muchos errores en el log, fallos de autenticación en PostgreSQL |
| Grafana | reglas creadas en *Alerting → Alert rules* | las que definan los equipos |

Todas las alertas llegan siempre a **Mailpit** (`https://mail.pre.localhost`).
Además se pueden activar desde `.env`, sin tocar ficheros, estos canales:
**Microsoft Teams**, **correo corporativo**, **webhook genérico** y
**heartbeat externo**.

## Acceso
| Qué | Dirección |
|---|---|
| UI (basic auth) | `https://alertmanager.pre.localhost` |
| Interno | `http://alertmanager:9093` |
| En Grafana | *Alerting → Alert rules / Silences*, datasource `Alertmanager` |

## Configuración

### Cómo se genera
Alertmanager no expande variables de entorno, así que el contenedor arranca con
`config/alertmanager/entrypoint.sh`, que:

1. Lee la plantilla `config/alertmanager/alertmanager.tmpl.yml`.
2. Incluye los bloques `# >>> canal` … `# <<< canal` de los canales que tienen
   valor en `.env` (`# >>> !canal` se incluye solo si el canal **no** está
   configurado) y sustituye los `${ALERTS_*}`.
3. Escribe los secretos (URL de webhooks, contraseña SMTP) en ficheros de
   `/tmp/alertmanager` con permisos 600; la configuración solo los referencia
   con `*_file`, de modo que no aparecen en la UI ni en `/api/v2/status`.
4. Genera `/tmp/alertmanager/alertmanager.yml` y arranca `/bin/alertmanager`.

Al arrancar escribe en el log los canales activos:
```
alertmanager: canales activos: mailpit teams email heartbeat
```

### Canales
| Canal | Variable que lo activa | Severidades (por defecto) | Otras variables |
|---|---|---|---|
| Mailpit | siempre | todas | — |
| Microsoft Teams | `ALERTS_TEAMS_WEBHOOK_URL` | `ALERTS_TEAMS_SEVERITIES` (`critical\|warning`) | — |
| Correo corporativo | `ALERTS_EMAIL_TO` | `ALERTS_EMAIL_SEVERITIES` (`critical`) | `ALERTS_EMAIL_FROM`, `ALERTS_EMAIL_SMARTHOST`, `ALERTS_EMAIL_REQUIRE_TLS`, `ALERTS_EMAIL_USERNAME`, `ALERTS_EMAIL_PASSWORD` |
| Webhook genérico | `ALERTS_WEBHOOK_URL` | `ALERTS_WEBHOOK_SEVERITIES` (`critical\|warning`) | — |
| Heartbeat | `ALERTS_HEARTBEAT_URL` | solo la alerta `Watchdog` | — |

Las severidades son una expresión regular sobre la label `severity`
(`critical`, `warning`, `info`).

**Las variables se leen al crear el contenedor**: tras cambiar `.env` ejecuta
`make up S=alertmanager`. `make am-reload` solo sirve para cambios en la
plantilla o en `templates/`.

#### Microsoft Teams
Los conectores de Office 365 están retirados; se usa un flujo de **Workflows**:

1. En el canal de Teams: *⋯ → Workflows → "Post to a channel when a webhook
   request is received"* (o "Enviar alertas de webhook a un canal").
2. Copia la URL que genera el flujo en `ALERTS_TEAMS_WEBHOOK_URL`.
3. `make up S=alertmanager`.

Alertmanager usa el receptor `msteamsv2` (tarjeta adaptativa) y sale por
`HTTPS_PROXY`. Si el proxy inspecciona TLS, su CA debe estar en
`certs/corporate/` (ver [proxy corporativo](../proxy-corporativo.md)).

#### Correo corporativo
```dotenv
ALERTS_EMAIL_TO=equipo-pre@miempresa.com,guardia@miempresa.com
ALERTS_EMAIL_FROM=alertas-pre@miempresa.com
ALERTS_EMAIL_SMARTHOST=smtp.miempresa.com:587
ALERTS_EMAIL_REQUIRE_TLS=true       # STARTTLS; false para un relay interno en el puerto 25
ALERTS_EMAIL_USERNAME=alertas-pre   # vacío = sin autenticación
ALERTS_EMAIL_PASSWORD=...
```
El SMTP **no pasa por el proxy HTTP**: el servidor debe ser accesible
directamente desde el host. Si su certificado lo firma una CA interna, añádela
a `certs/corporate/` y ejecuta `make certs`.

#### Webhook genérico
Recibe el [JSON estándar de Alertmanager](https://prometheus.io/docs/alerting/latest/configuration/#webhook_config)
por POST. Sirve para sistemas de tickets, Slack (mediante un adaptador) o
herramientas propias. Las URL internas sin proxy deben estar en `NO_PROXY`.

#### Heartbeat
La alerta `Watchdog` está siempre activa. Con `ALERTS_HEARTBEAT_URL` se envía
cada 5 minutos a un servicio externo ([healthchecks.io](https://healthchecks.io),
un monitor *push* de Uptime Kuma…), que avisa si **deja** de llegar: así se
detecta que la cadena de alertas entera (Prometheus → Alertmanager → red) se ha
roto. Sin heartbeat, `Watchdog` se descarta.

### Enrutado
```
route (receptor por defecto: mailpit)
├── Watchdog                    → heartbeat (o descartada)
├── rutas de proyectos          (fragmentos, ver más abajo)
├── severity =~ TEAMS_SEVERITIES   → teams            (continue)
├── severity =~ EMAIL_SEVERITIES   → corporate-email  (continue)
├── severity =~ WEBHOOK_SEVERITIES → webhook          (continue)
└── todas                       → mailpit
```
- Agrupación por `alertname`, `compose_project` y `severity`: espera 30 s,
  intervalo 5 min y repetición cada 4 h.
- Inhibiciones: una alerta `critical` silencia la `warning` con el mismo
  `alertname`, `compose_project`, `service` e `instance`; `TargetDown` silencia
  las `warning` del mismo `compose_project` y `service`.

### Contenido de las notificaciones
Las plantillas están en `config/alertmanager/templates/infra.tmpl` (español):

- **Asunto / título**: `[ACTIVA:2] EndpointDown · infra/keycloak (critical)`.
- **Cuerpo**: resumen, descripción, proyecto, servicio, instancia, hora de
  inicio y enlaces a:
  - los **logs** del proyecto y servicio en Grafana Explore (última hora);
  - el **runbook** (anotación `runbook_url`, por defecto la sección de
    problemas habituales de la documentación del servicio);
  - el **dashboard** (anotación `dashboard`, UID de Grafana);
  - el **origen** (la expresión en Prometheus o Loki).

La URL de Grafana se deduce de la de Alertmanager (`alertmanager.` →
`grafana.`). Los correos son de texto plano.

### Rutas y receptores de proyectos
`scripts/new-project.sh miapp --alerts-teams <url> --alerts-email <destinos>`
genera `config/alertmanager/projects/miapp.routes.yml` y `miapp.receivers.yml`
(fuera de git) y recarga Alertmanager. El script de arranque los inserta
delante de las rutas generales (directorio `ALERTMANAGER_PROJECTS_DIR`, por
defecto `/etc/alertmanager/projects`). Se pueden escribir a mano con el mismo
formato: un fragmento de rutas es una lista de rutas y uno de receptores, una
lista de receptores; pueden usar `${ALERTS_EMAIL_*}`.
```yaml
# miapp.routes.yml
- matchers: ['compose_project="miapp"', 'severity=~"critical|warning"']
  receiver: proyecto-miapp
  continue: true          # sigue llegando también a Mailpit y a los canales generales
```
```yaml
# miapp.receivers.yml
- name: proyecto-miapp
  msteamsv2_configs:
    - webhook_url: "https://..."
  email_configs:
    - to: "equipo-miapp@miempresa.com"
      smarthost: "${ALERTS_EMAIL_SMARTHOST}"
      from: "${ALERTS_EMAIL_FROM}"
```
Tras editarlos a mano: `make am-reload`. Ver [proyectos.md](../proyectos.md#avisos).

Se ejecuta en modo de un solo nodo (`--cluster.listen-address=`), sale a
Internet por el proxy corporativo y confía en el bundle de CAs (`extends: corp`).

## Cómo añadir elementos

### Un canal que no está en `.env`
Añádelo a la plantilla, entre marcas para que sea opcional:
```yaml
# >>> webhook
    - matchers: [team="datos"]
      receiver: datos
# <<< webhook
```
y su receptor en `receivers:`. Valida y recarga:
```bash
make am-check      # genera la configuración y la valida con amtool
make am-reload     # además la recarga
```
> No versiones URLs de *webhook* ni contraseñas: este repositorio es público.
> Pásalas por variables de `.env` y ficheros `*_file`, como hace el script.

### Una alerta
Se definen en Prometheus (métricas), Loki (logs) o Grafana; ver
[Prometheus](prometheus.md#reglas-de-alerta) y [Loki](loki.md#reglas-sobre-logs-ruler).
Para que se enruten bien, ponles las labels `severity` y `compose_project`.

## Ejemplos
```bash
# Alerta de prueba (llega a Mailpit en ~30 s y a los canales de su severidad)
docker compose exec alertmanager amtool alert add PruebaManual severity=warning \
  compose_project=infra service=prueba \
  --annotation=summary="Alerta de prueba" --alertmanager.url=http://127.0.0.1:9093

# Silenciar durante 2 h
docker compose exec alertmanager amtool silence add alertname=HostHighCpu \
  --duration=2h --comment="Carga prevista" --alertmanager.url=http://127.0.0.1:9093

# Qué receptores recibirían una alerta
docker compose exec alertmanager amtool config routes test \
  --config.file=/tmp/alertmanager/alertmanager.yml severity=critical compose_project=infra

# Ver la configuración generada
docker compose exec alertmanager cat /tmp/alertmanager/alertmanager.yml
```

**Dashboard**: *Entorno PRE - Alertas* (alertas activas, histórico, silencios y notificaciones por canal).

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| No llegan correos a Mailpit | Revisa `AlertmanagerNotificationsFailing` y `make logs S=alertmanager`, y que Mailpit está en marcha |
| Un canal nuevo no se activa | Las variables se leen al crear el contenedor: `make up S=alertmanager`. El log de arranque muestra los canales activos |
| Teams devuelve 4xx | La URL del flujo ha caducado o se ha borrado el flujo. Crea otro y actualiza `ALERTS_TEAMS_WEBHOOK_URL` |
| Teams o el webhook fallan por TLS | El proxy inspecciona TLS y su CA no está en el bundle. Cópiala en `certs/corporate/` y ejecuta `make certs` |
| El correo corporativo falla con `x509` | CA interna del servidor SMTP: igual que el punto anterior |
| El correo corporativo falla con `connection refused` o un *timeout* | El SMTP no usa el proxy HTTP. Comprueba que el host llega a `ALERTS_EMAIL_SMARTHOST` |
| El heartbeat externo avisa | Alertmanager o Prometheus están caídos, o no hay salida a Internet |
| Demasiadas notificaciones | Sube las severidades de los canales, ajusta `group_interval` y `repeat_interval` en la plantilla, o crea silencios |

## Referencias
- Configuración: https://prometheus.io/docs/alerting/latest/configuration/
- Receptor de Teams (`msteamsv2`): https://prometheus.io/docs/alerting/latest/configuration/#msteamsv2_config
- Workflows de Teams: https://support.microsoft.com/office/creating-a-workflow-from-a-channel-in-teams-242eb8f2-f328-45be-b81f-9817b51a5f0e
- Editor visual de rutas: https://prometheus.io/webtools/alerting/routing-tree-editor/
