# Grafana

## Qué es
[Grafana](https://grafana.com/oss/grafana/) es una plataforma de visualización
y exploración de métricas, logs y trazas, con dashboards, alertas y
*Explore*.

## Para qué se usa aquí
Es la interfaz única de observabilidad del entorno. Trae los datasources
Prometheus, Loki y Alertmanager ya configurados, el dashboard *Entorno PRE /
Resumen*, los dashboards de la comunidad, y SSO con Keycloak (realm `infra`).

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
| `GRAFANA_COMMUNITY_DASHBOARDS` | IDs de grafana.com para `make dashboards` (por defecto `1860 14282 9628 763`) |

Grafana sale a Internet (catálogo de plugins) por el proxy corporativo y
confía en el bundle de CAs, incluida la CA local para hablar con Keycloak en
`https://auth.${DOMAIN}`.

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

### Un dashboard de grafana.com
```bash
# .env: GRAFANA_COMMUNITY_DASHBOARDS="1860 14282 9628 763 12345"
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
| Dashboard de la comunidad sin datos | Las métricas o labels no coinciden con las que espera (algunos asumen `job="node"`, que sí existe aquí) |
| Una alerta de Grafana no llega a Teams o al correo | Le faltan las labels `severity`/`compose_project`, o el canal no está activo en Alertmanager |
| Cambios en un datasource que no se aplican | Hace falta reiniciar Grafana. Con `prune: true` se borran los que no están en el fichero |

## Referencias
- https://grafana.com/docs/grafana/latest/
- Provisioning: https://grafana.com/docs/grafana/latest/administration/provisioning/
- OAuth genérico: https://grafana.com/docs/grafana/latest/setup-grafana/configure-security/configure-authentication/generic-oauth/
