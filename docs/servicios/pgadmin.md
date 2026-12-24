# pgAdmin 4

## Qué es
[pgAdmin 4](https://www.pgadmin.org) es la herramienta web oficial de
administración de PostgreSQL: editor SQL, explorador de objetos, planes de
ejecución, copias de seguridad y gestión de roles.

## Para qué se usa aquí
Administrar el PostgreSQL compartido y que cada equipo pueda consultar la BBDD
de su proyecto desde el navegador.

## Acceso
`https://pgadmin.pre.localhost`. Login: `PGADMIN_EMAIL` / `PGADMIN_PASSWORD`.
Profile `tools`.

## Configuración
| Fichero / variable | Uso |
|---|---|
| `config/pgadmin/servers.json` | Servidor preconfigurado *Entorno PRE* (`postgres:5432`, usuario `postgres`). Pide la contraseña la primera vez |
| `PGADMIN_EMAIL`, `PGADMIN_PASSWORD` | Usuario inicial |
| `PGADMIN_CONFIG_*` | Opciones de `config.py` (literales Python). Por ejemplo, `ALLOW_SPECIAL_EMAIL_DOMAINS=['local']` permite el correo `@entorno-pre.local` |
| Volumen `pgadmin_data` | Usuarios, servidores guardados y preferencias |

`servers.json` solo se importa **la primera vez** que arranca pgAdmin con el
volumen vacío.

## Cómo añadir elementos
- **Un servidor para un proyecto**, con su usuario (sin acceso de
  administrador): en el árbol, *Register → Server*, host `postgres`,
  BBDD y usuario del proyecto (`projects/<p>.env`).
- **Más usuarios de pgAdmin**: *Object → Users* (requiere modo servidor, que
  es el que usa el contenedor). Cada usuario ve solo sus propios servidores.
- **Que el servidor aparezca preconfigurado en instalaciones nuevas**:
  añádelo a `servers.json`:
  ```json
  "2": { "Name": "miapp", "Group": "Proyectos", "Host": "postgres", "Port": 5432,
         "MaintenanceDB": "miapp", "Username": "miapp", "SSLMode": "disable" }
  ```
- **SSO con Keycloak**: pgAdmin admite OAuth2 (`PGADMIN_CONFIG_AUTHENTICATION_SOURCES`,
  `PGADMIN_CONFIG_OAUTH2_CONFIG`). Hay que crear un cliente en el realm `infra`.

## Ejemplos
- Plan de ejecución: en el *Query Tool*, F7 (*Explain*) o Shift+F7 (*Explain Analyze*).
- Copia de una BBDD: botón derecho en la BBDD → *Backup...* (formato *custom*).
  El fichero queda en el volumen. Descárgalo desde *Tools → Storage Manager*.

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| Un cambio en `servers.json` no aparece | Solo se importa con el volumen vacío. Impórtalo a mano (*Tools → Import/Export Servers*) |
| `password authentication failed` | Usa las credenciales de `projects/<p>.env` o `POSTGRES_ADMIN_PASSWORD`. Los fallos repetidos disparan la alerta `PostgresAuthFailures` |
| El correo de acceso no es válido | Dominio no admitido: revisa `PGADMIN_CONFIG_ALLOW_SPECIAL_EMAIL_DOMAINS` |

## Referencias
- https://www.pgadmin.org/docs/pgadmin4/latest/container_deployment.html
