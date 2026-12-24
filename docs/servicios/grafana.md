# Grafana

## Qué es
[Grafana](https://grafana.com/oss/grafana/) es una plataforma de visualización
y exploración de métricas, logs y trazas, con dashboards, alertas y
*Explore*.

## Para qué se usa aquí
Es la interfaz única de observabilidad del entorno. Trae los datasources
Prometheus, Loki y Alertmanager ya configurados, los dashboards propios
(*Resumen*, *Alertas*, *Logs*, *Sondas*, *ClamAV* y *Observabilidad*), los de
la comunidad, y SSO con Keycloak (realm `infra`).

## Acceso
| Qué | Dirección |
|---|---|
| UI | `https://grafana.pre.localhost` |
| SSO | Botón **Keycloak**: usuario `INFRA_ADMIN_USER` (o cualquier usuario del realm `infra`) |
| Login local | `GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD` (emergencia) |

Roles en SSO, según el claim `roles` del token:

| Rol de Keycloak (grupo) | Rol en Grafana |
|---|---|
| `admin` (`infra-admins`) | `GrafanaAdmin` |
| `editor` (`infra-editors`) | `Editor` |
| otro (`infra-viewers`) | `Viewer` |

## Configuración
| Fichero / variable | Uso |
|---|---|
| `compose/observability.yml` | Variables `GF_*`: URL raíz, OAuth genérico contra `https://auth.${DOMAIN}/realms/infra`, SMTP de Mailpit, sin analítica |
| `config/grafana/provisioning/datasources/datasources.yml` | Datasources con `uid` fijo (`prometheus`, `loki`, `alertmanager`) y `prune: true` |
| `config/grafana/provisioning/alerting/alerting.yml` | Punto de contacto `Alertmanager` y política por defecto: las alertas de Grafana salen por Alertmanager |
| `config/grafana/provisioning/dashboards/dashboards.yml` | Proveedores `infra` (carpeta *Entorno PRE*) y `community` (carpeta *Comunidad*) |
| `config/grafana/dashboards/infra/*.json` | Dashboards versionados del entorno |
| `config/grafana/dashboards/community/*.json` | Descargados con `make dashboards` (no se versionan) |
| `GRAFANA_OIDC_ENABLED` | `false` desactiva el SSO |
| `GRAFANA_OIDC_CLIENT_SECRET` | Secreto del cliente `grafana` en Keycloak |
| `GRAFANA_COMMUNITY_DASHBOARDS` | IDs de grafana.com o URLs para `make dashboards` (sin definir: la lista por defecto, ver [soporte](../soporte.md#fetch-dashboardssh)) |

Grafana sale a Internet (catálogo de plugins) por el proxy corporativo y
confía en el bundle de CAs, incluida la CA local para hablar con Keycloak en
`https://auth.${DOMAIN}`.

## Dashboards

### Propios (carpeta *Entorno PRE*, versionados)
| Dashboard | UID | Contenido |
|---|---|---|
| **Resumen** | `entorno-pre-resumen` | Objetivos caídos, alertas activas, recursos del host, CPU y memoria por servicio, volumen de logs por nivel, errores por servicio y logs filtrables |
| **Alertas** | `entorno-pre-alertas` | Centro de alertas: activas (Prometheus, Loki y Grafana), detalle con enlace a los logs, histórico, silencios, estado de la cadena (Watchdog) y notificaciones por canal |
| **Logs** | `entorno-pre-logs` | Logs de todos los proyectos: volumen por nivel, servicios con más errores, errores más frecuentes agrupados por patrón, errores recientes y búsqueda. Variables: proyecto, servicio, nivel y texto |
| **Sondas** | `entorno-pre-sondas` | blackbox-exporter: estado por sonda, latencia, código HTTP y caducidad de certificados |
| **ClamAV** | `entorno-pre-clamav` | Estado de clamd, detecciones, actualizaciones y errores de freshclam, ficheros infectados |
| **Observabilidad** | `entorno-pre-observabilidad` | Autosupervisión: Prometheus (series, ingesta, reglas), Loki (líneas por proyecto, descartes, errores), Alloy (componentes, envíos a Loki y Prometheus, OTLP), Alertmanager y Grafana |

Todos llevan la etiqueta `entorno-pre` y un desplegable *Entorno PRE* para
saltar de uno a otro conservando el rango de tiempo. Las alertas enlazan a su
dashboard con la anotación `dashboard`.

### De la comunidad (carpeta *Comunidad*, `make dashboards`)
Node Exporter Full, cAdvisor, PostgreSQL, Redis, Caddy, RustFS y los dos
oficiales de Keycloak (*troubleshooting* y *capacity planning*). Se descargan
y adaptan con [fetch-dashboards.sh](../soporte.md#fetch-dashboardssh).

### Navegar entre métricas y logs
- **Desde una gráfica**: en los paneles por servicio (CPU, memoria, errores,
  sondas...) pulsa una serie y elige *Logs de proyecto/servicio*: se abre
  Explore con `{compose_project="…", service="…"}` y el mismo rango de tiempo.
- **Desde una tabla** (alertas activas, errores frecuentes, sondas): pulsa en
  la columna *service*.
- **Desde una notificación**: los correos y mensajes de Teams incluyen el
  enlace *Logs* con la misma consulta.
- **Logs Drilldown** (*Explore → Logs*, `/a/grafana-lokiexplore-app/explore`):
  volumen, patrones y campos sin escribir LogQL.
- **Logs en vivo**: abre el panel de logs en Explore (menú del panel →
  *Explore*) y pulsa *Live*.

## Cómo añadir elementos

### Un dashboard versionado
1. Créalo en la UI y expórtalo (*Share → Export → Export for sharing
   externally* desactivado, para mantener los `uid` de los datasources).
2. Guarda el JSON en `config/grafana/dashboards/infra/miapp.json`.
3. Grafana lo carga en ≤ 60 s. Los provisionados no se pueden guardar desde
   la UI (`allowUiUpdates: false`): se edita el JSON.

Usa los datasources por `uid`:
```json
"datasource": { "type": "prometheus", "uid": "prometheus" }
```

Para enlazar un panel con los logs de la serie, añade un *data link* con la
URL de Explore (cópiala de cualquier panel de *Resumen*: *Edit → Data links*),
que usa `${__field.labels.compose_project}` y `${__field.labels.service}`. Para
que la variable *Todos* funcione con Loki, el `allValue` de `project` debe ser
`.+` (Loki rechaza los selectores que aceptan la cadena vacía, como `=~".*"`).

### Un dashboard de la comunidad
```bash
# .env (ID de grafana.com o URL de un JSON)
GRAFANA_COMMUNITY_DASHBOARDS="1860 14282 9628 763 22870 25751 12345 https://raw.githubusercontent.com/org/repo/main/dash.json"
make dashboards     # descarga y sustituye ${DS_*} por los uid del entorno
```

### Un datasource
```yaml
# config/grafana/provisioning/datasources/datasources.yml
  - name: BBDD miapp
    uid: pg-miapp
    type: grafana-postgresql-datasource
    url: postgres:5432
    user: miapp_lectura
    secureJsonData: { password: $MIAPP_RO_PASSWORD }     # variable de entorno del contenedor
    jsonData: { database: miapp, sslmode: disable }
```
Reinicia con `make restart S=grafana`.

### Plugins
Los plugins preinstalados por defecto (Logs/Metrics Drilldown...) se descargan
de grafana.com a través del proxy. Para añadir otros, define
`GF_PLUGINS_PREINSTALL` en un `docker-compose.override.yml` local (Compose lo
carga automáticamente). La variable **reemplaza** la lista por defecto: incluye
también los plugins por defecto que quieras conservar.
```yaml
# docker-compose.override.yml
services:
  grafana:
    environment:
      GF_PLUGINS_PREINSTALL: grafana-lokiexplore-app,grafana-metricsdrilldown-app,grafana-clock-panel
```
> No la definas vacía: eliminaría todos los plugins preinstalados.

## Alertas
En *Alerting → Alert rules* se ven juntas las reglas de Prometheus y de Loki
(datasources con `manageAlerts`) y las creadas en Grafana. Las alertas de
Grafana se envían al punto de contacto **Alertmanager** (provisionado, política
por defecto), de modo que salen por los mismos canales que las demás (Mailpit,
Teams, correo corporativo...; ver [alertmanager.md](alertmanager.md)).

Al crear una regla en Grafana:
- Añade las labels `severity` (`critical`, `warning` o `info`),
  `compose_project` y `service`: sin ellas la alerta solo llega a Mailpit y la
  notificación no lleva el enlace a los logs.
- Para alertas que deban versionarse, es preferible un fichero en
  `config/prometheus/rules/` o `config/loki/rules/fake/`.

Los silencios se gestionan en *Alerting → Silences* eligiendo el datasource
`Alertmanager`.

## Ejemplos
- **Logs de un proyecto**: *Explore → Loki →* `{compose_project="miapp"} | json`.
- **Correlación**: en el dashboard *Resumen*, las variables `project` y
  `service` filtran métricas y logs a la vez, y `search` filtra el texto.
- **Alerta gestionada por Grafana** sobre una consulta Loki: *Alerting → Alert
  rules → New* (ver [Alertas](#alertas)).

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| `Login failed: failed to get token` (SSO) | Grafana no confía en la CA local (ejecuta `make certs` y reinicia), o el secreto no coincide con el del cliente en Keycloak |
| Usuario SSO entra como `Viewer` | No está en `infra-admins` ni en `infra-editors`, o el *mapper* de roles no está en el *client scope* |
| Un panel de logs da `queries require at least one regexp or equality matcher...` | La variable *Todos* genera `=~".*"`: pon `allValue: ".+"` en la variable del proyecto |
| Dashboard de la comunidad sin datos | Las métricas o labels no coinciden con las que espera (algunos asumen `job="node"`, que sí existe aquí) |
| Una alerta de Grafana no llega a Teams o al correo | Le faltan las labels `severity`/`compose_project`, o el canal no está activo en Alertmanager |
| Cambios en un datasource que no se aplican | Hace falta reiniciar Grafana. Con `prune: true` se borran los que no están en el fichero |

## Referencias
- https://grafana.com/docs/grafana/latest/
- Provisioning: https://grafana.com/docs/grafana/latest/administration/provisioning/
- OAuth genérico: https://grafana.com/docs/grafana/latest/setup-grafana/configure-security/configure-authentication/generic-oauth/
