# Mailpit: SMTP de pruebas

## Qué es
[Mailpit](https://mailpit.axllent.org) es un servidor SMTP de pruebas con
interfaz web y API REST. Acepta cualquier correo y **no lo entrega**: lo
guarda para que se pueda revisar.

## Para qué se usa aquí
- Es el servidor SMTP de los proyectos (registro, contraseña olvidada,
  notificaciones) sin riesgo de enviar correos reales.
- Recibe el correo de Keycloak (los realms de proyecto), de Grafana y de
  Alertmanager (alertas).

## Acceso
| Qué | Dirección |
|---|---|
| SMTP (sin TLS; acepta cualquier usuario/contraseña o ninguno) | `mailpit:1025` (redes `infra-shared` y `infra-backend`) |
| UI (basic auth) | `https://mail.pre.localhost` |
| API REST | `https://mail.pre.localhost/api/v1/...` (basic auth) o `http://mailpit:8025/api/v1/...` en la red interna |

## Configuración
| Variable | Uso |
|---|---|
| `MAILPIT_VERSION` | Imagen `axllent/mailpit` |
| `MAILPIT_MAX_MESSAGES` | 5000: se borran los más antiguos |

Mensajes persistentes en el volumen `mailpit_data` (SQLite). Las opciones
extra van como variables `MP_*` en `compose/monitoring.yml` (por ejemplo,
`MP_SMTP_RELAY_*` para reenviar a un SMTP real). Con `MP_SMTP_AUTH_ACCEPT_ANY`
acepta cualquier credencial, así que sirve tanto a las aplicaciones que se
autentican como a las que no.

## Métricas
`MP_ENABLE_PROMETHEUS=0.0.0.0:9091` publica las métricas en un puerto aparte,
sin el basic auth de la UI (job `mailpit`): `mailpit_messages`,
`mailpit_messages_unread`, `mailpit_smtp_accepted_total`,
`mailpit_smtp_rejected_total`, `mailpit_database_size_bytes`... Sondas: la UI
(`/livez`) y el puerto SMTP (TCP 1025).

## Cómo añadir elementos
- **Reenvío selectivo a un servidor real**: `MP_SMTP_RELAY_HOST`,
  `MP_SMTP_RELAY_PORT` y `MP_SMTP_RELAY_ALL=false`, más la opción "Release" de
  la UI para enviar mensajes concretos.
- **Etiquetas automáticas**: `MP_TAG="miapp=to:@miapp.local"` (etiqueta = búsqueda; ver la documentación de *tags*).

## Ejemplos
```yaml
# Spring Boot
spring.mail: { host: ${SMTP_HOST}, port: ${SMTP_PORT}, properties.mail.smtp.auth: false }
```
```python
import smtplib
from email.message import EmailMessage
m = EmailMessage(); m["From"] = "app@miapp.local"; m["To"] = "ana@example.local"
m["Subject"] = "Hola"; m.set_content("Prueba")
smtplib.SMTP("mailpit", 1025).send_message(m)
```
```bash
# Tests E2E: buscar el último correo de un destinatario y leerlo
curl -s http://mailpit:8025/api/v1/search?query=to:ana@example.local | jq '.messages[0].ID'
curl -s http://mailpit:8025/api/v1/message/<ID> | jq -r .Text
curl -s -X DELETE http://mailpit:8025/api/v1/messages        # vaciar el buzón
```

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| La aplicación exige STARTTLS | Desactívalo en la aplicación, o configura `MP_SMTP_TLS_CERT`/`KEY` |
| No aparece el correo | Comprueba que la aplicación está en `infra-shared` y usa el puerto 1025 (no 25) |

## Referencias
- https://mailpit.axllent.org/docs/
- API: https://mailpit.axllent.org/docs/api-v1/
