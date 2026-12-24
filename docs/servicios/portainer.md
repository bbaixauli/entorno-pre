# Portainer CE

## Qué es
[Portainer Community Edition](https://www.portainer.io) es una interfaz web
para gestionar Docker: contenedores, imágenes, volúmenes, redes y *stacks*
Compose.

## Para qué se usa aquí
Gestión visual del host para quien no use la línea de comandos: ver el estado,
reiniciar contenedores, abrir una consola, inspeccionar volúmenes y redes, o
limpiar imágenes.

## Acceso
`https://portainer.pre.localhost`. Usuario `admin`, contraseña
`PORTAINER_ADMIN_PASSWORD` (mínimo 12 caracteres). Profile `tools`.

## Configuración
| Elemento | Detalle |
|---|---|
| Socket | Monta `DOCKER_SOCKET` (por defecto `/var/run/docker.sock`; con Podman, su socket) **con escritura** (`-H unix:///var/run/docker.sock`): es el único servicio con ese privilegio |
| Contraseña inicial | Secret de Compose `portainer_admin_password`, que sale de la variable `PORTAINER_ADMIN_PASSWORD` (`--admin-password-file`) |
| Datos | Volumen `portainer_data` (usuarios, ajustes) |
| Proxy y CA | `extends: corp`, para consultar registros y plantillas a través del proxy corporativo |

> La contraseña de `.env` solo se aplica en el **primer arranque**. Después se
> cambia en la UI (*My account*). Si se pierde, borra el volumen
> `portainer_data`; se pierden también los usuarios y ajustes.

## Cómo añadir elementos
- **Usuarios y equipos**: *Settings → Users / Teams*. En CE, todos los
  usuarios no administradores ven los recursos que se les asignen.
- **Registro privado** (por ejemplo, el de la empresa): *Registries → Add
  registry*, para poder hacer *pull* desde la UI. La CA debe estar en el bundle.
- **Otro host Docker**: *Environments → Add environment → Agent*.

## Ejemplos
- Reiniciar Keycloak: *Containers →* `infra-keycloak-1` *→ Restart*.
- Consola en Postgres: *Containers →* `infra-postgres-1` *→ Console → /bin/bash*.
- Liberar espacio: *Images → Unused → Remove*.

> Los cambios de configuración del entorno se hacen en este repositorio y con
> `make up`, no desde Portainer: lo que se edite en la UI se pierde al recrear
> el contenedor.

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| *Your Portainer instance timed out for security purposes* | No se creó el admin en los 5 primeros minutos. No debería pasar con `--admin-password-file`; reinicia el contenedor |
| `Failure: password too short` en el arranque | `PORTAINER_ADMIN_PASSWORD` tiene menos de 12 caracteres |

## Referencias
- https://docs.portainer.io
