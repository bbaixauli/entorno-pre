# Homepage: portal de inicio

## Qué es
[Homepage](https://gethomepage.dev) es un panel de inicio estático y muy
configurable (YAML), con integración con Docker y *widgets* para cientos de
servicios.

## Para qué se usa aquí
Es la página de entrada del entorno (`https://pre.localhost`), con enlaces a
todas las UIs agrupados, el estado de cada contenedor (*running*, *healthy*,
CPU y memoria) y la comprobación de su endpoint de salud.

## Acceso
`https://pre.localhost` (basic auth del entorno). Profile `tools`.

## Configuración
`config/homepage/` se monta **en solo lectura**:

| Fichero | Contenido |
|---|---|
| `settings.yaml` | Título, tema y disposición de los grupos |
| `services.yaml` | Tarjetas de servicios: Datos, Identidad y seguridad, Supervisión (incluidas las sondas), Gestión |
| `widgets.yaml` | *Widgets* de cabecera (CPU, memoria y disco del host, búsqueda, fecha) |
| `bookmarks.yaml` | Enlaces a los dashboards de Grafana (Alertas, Logs, Resumen, Observabilidad), al repositorio y a la documentación |
| `docker.yaml` | Servidor Docker `local` → `socket-proxy:2375` |
| `custom.css`, `custom.js`, `kubernetes.yaml`, `proxmox.yaml` | Vacíos o mínimos: existen para que Homepage no intente crearlos |

Variables disponibles en los YAML: `{{HOMEPAGE_VAR_DOMAIN}}` y
`{{HOMEPAGE_VAR_PROJECT}}` (prefijo de los nombres de contenedor).
`HOMEPAGE_ALLOWED_HOSTS=${DOMAIN},homepage:3000` es obligatorio desde la v1 (el segundo valor permite la sonda interna de blackbox-exporter).

## Cómo añadir elementos
### Un servicio de un proyecto
```yaml
# config/homepage/services.yaml
- Proyectos:
    - Miapp:
        icon: mdi-application
        description: Frontal de miapp
        href: https://miapp.{{HOMEPAGE_VAR_DOMAIN}}
        siteMonitor: http://miapp-web:8080/health   # URL interna
        server: local
        container: miapp-web-1                       # nombre del contenedor
```
Para que `siteMonitor` funcione, Homepage debe llegar al contenedor. Está solo
en `infra-backend`: añade `shared` a sus redes o usa `container:` (estado vía
socket-proxy) sin `siteMonitor`.

Homepage relee los ficheros al refrescar la página, así que no hace falta
reiniciar.

### Un widget de servicio
```yaml
    - Grafana:
        href: https://grafana.{{HOMEPAGE_VAR_DOMAIN}}
        widget:
          type: grafana
          url: http://grafana:3000
          username: admin
          password: "{{HOMEPAGE_VAR_GRAFANA_PASSWORD}}"   # añade HOMEPAGE_VAR_GRAFANA_PASSWORD en compose
```
> No escribas contraseñas en los YAML (el repositorio es público): usa
> `HOMEPAGE_VAR_*` o `HOMEPAGE_FILE_*`.

## Ejemplos
- Marcadores a los dashboards de Grafana (`bookmarks.yaml`, grupo *Grafana*):
  Alertas, Logs, Resumen y Observabilidad.
- Un marcador al dashboard de un proyecto:
  ```yaml
  - Proyectos:
      - Miapp:
          - icon: mdi-chart-line
            href: https://grafana.{{HOMEPAGE_VAR_DOMAIN}}/d/miapp
  ```

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| `Host validation failed` | Accedes con un host que no está en `HOMEPAGE_ALLOWED_HOSTS` |
| Tarjeta sin estado | El nombre del contenedor en `container:` no coincide (`docker ps --format '{{.Names}}'`) |
| Error de permisos al arrancar | Falta un fichero de configuración y Homepage intenta crearlo en un montaje de solo lectura |

## Referencias
- https://gethomepage.dev/configs/services/
- Widgets: https://gethomepage.dev/widgets/
- Iconos: https://github.com/homarr-labs/dashboard-icons y `mdi-*` / `si-*`
