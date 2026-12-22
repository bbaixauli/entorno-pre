# Alertmanager

## Qué es
[Alertmanager](https://prometheus.io/docs/alerting/latest/alertmanager/) recibe
las alertas de Prometheus (y de Loki o Grafana), las agrupa, elimina
duplicados, aplica silencios e inhibiciones y las envía por correo, *webhook*,
Slack, Teams y otros canales.

## Para qué se usa aquí
Envía las alertas del entorno por **correo a Mailpit**, de modo que se pueden
ver en `https://mail.pre.localhost` sin un servidor de correo real. Está
preparado para añadir canales reales.

## Acceso
| Qué | Dirección |
|---|---|
| UI (basic auth) | `https://alertmanager.pre.localhost` |
| Interno | `http://alertmanager:9093` |
| En Grafana | *Alerting → Alert rules / Silences*, datasource `Alertmanager` |

## Configuración
`config/alertmanager/alertmanager.yml`:
- `global.smtp_smarthost: mailpit:1025` (sin TLS).
- Ruta por defecto → receptor `mailpit`, agrupando por `alertname` y
  `severity` (espera 30 s, intervalo 5 min, repetición 4 h).
- Inhibición: una alerta `critical` silencia la `warning` con el mismo
  `alertname` e `instance`.

Se ejecuta en modo de un solo nodo (`--cluster.listen-address=`), sale a
Internet por el proxy corporativo y confía en el bundle de CAs (`extends: corp`).

## Cómo añadir elementos

### Un canal de notificación
```yaml
route:
  receiver: mailpit
  routes:
    - matchers: [severity="critical"]
      receiver: teams
      continue: true          # se sigue enviando también a Mailpit

receivers:
  - name: mailpit
    email_configs:
      - to: alertas@entorno-pre.local
        send_resolved: true
  - name: teams
    msteamsv2_configs:
      - webhook_url_file: /etc/alertmanager/secrets/teams-url   # o webhook_url
        send_resolved: true
  - name: webhook
    webhook_configs:
      - url: https://hooks.miempresa.local/alertmanager
  - name: correo-real
    email_configs:
      - to: equipo@miempresa.com
        smarthost: smtp.miempresa.com:587
        auth_username: alertas@miempresa.com
        auth_password_file: /etc/alertmanager/secrets/smtp
```
```bash
make am-reload     # valida con amtool y recarga
```
> No versiones URLs de *webhook* ni contraseñas: este repositorio es público.
> Usa `*_file` con un fichero montado que esté fuera de git.

### Rutas por proyecto
Las alertas de los proyectos llevan las labels que les ponga la regla
(`compose_project`, `job`...). Con ellas se enruta:
```yaml
routes:
  - matchers: [compose_project="miapp"]
    receiver: equipo-miapp
```

## Ejemplos
```bash
# Alerta de prueba (llega a Mailpit en ~30 s)
docker compose exec alertmanager amtool alert add PruebaManual severity=warning \
  --annotation=summary="Alerta de prueba" --alertmanager.url=http://127.0.0.1:9093

# Silenciar durante 2 h
docker compose exec alertmanager amtool silence add alertname=HostHighCpu \
  --duration=2h --comment="Carga prevista" --alertmanager.url=http://127.0.0.1:9093

# Comprobar qué receptor recibiría una alerta
docker compose exec alertmanager amtool config routes test --config.file=/etc/alertmanager/alertmanager.yml severity=critical
```

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| No llegan correos | Comprueba `AlertmanagerNotificationsFailing` y `make logs S=alertmanager`, y que Mailpit está en marcha |
| Un *webhook* externo falla por TLS | La CA no está en el bundle. Cópiala en `certs/corporate/` y ejecuta `make certs` |
| Demasiadas notificaciones | Ajusta `group_by`, `group_interval` y `repeat_interval`, o añade inhibiciones |

## Referencias
- Configuración: https://prometheus.io/docs/alerting/latest/configuration/
- Editor visual de rutas: https://prometheus.io/webtools/alerting/routing-tree-editor/
