# socket-proxy

## Qué es
[socket-proxy](https://github.com/linuxserver/docker-socket-proxy) (de
LinuxServer.io) es un HAProxy delante de `/var/run/docker.sock` que **solo
deja pasar** los endpoints de la API de Docker que se habilitan.

## Para qué se usa aquí
Montar `docker.sock` en un contenedor equivale a dar root sobre el host. Alloy,
Dozzle y Homepage solo necesitan **leer** (listar contenedores, logs,
eventos), así que hablan con `tcp://socket-proxy:2375` en lugar de montar el
socket.

## Acceso
`tcp://socket-proxy:2375`, solo en `infra-backend`. No se publica.

## Configuración
`compose/observability.yml`:

| Variable | Valor | Permite |
|---|---|---|
| `CONTAINERS` | 1 | `GET /containers/...` (lista, inspección, estadísticas) |
| `ALLOW_LOGS` | 1 | `GET /containers/{id}/logs` |
| `EVENTS` | 1 | `GET /events` (descubrimiento en tiempo real) |
| `INFO`, `VERSION`, `PING` | 1 | Información del daemon |
| `NETWORKS` | 1 | `GET /networks` (Alloy usa la IP de `infra-shared`) |
| `POST` | **0** | Ninguna operación de escritura (crear, parar, borrar...) |

El socket que se monta es `DOCKER_SOCKET` (por defecto `/var/run/docker.sock`;
con Podman rootless, `/run/user/<uid>/podman/podman.sock`, ver
[podman.md](../podman.md)). El contenedor es `read_only` con `/run` en tmpfs. `TIMEOUT_CLIENT` y
`TIMEOUT_SERVER` (60 s) mantienen abiertos los *streams* de logs.

## Cómo añadir elementos
Un servicio nuevo que necesite leer de Docker:
```yaml
services:
  mi-herramienta:
    environment:
      DOCKER_HOST: tcp://socket-proxy:2375
    networks: [backend]
    depends_on: [socket-proxy]
```
Si necesita otra sección de la API (por ejemplo `IMAGES=1` o `VOLUMES=1`),
actívala en socket-proxy **solo en lectura**. Si necesita escribir, valora si
de verdad debe hacerlo. Portainer es la excepción documentada: monta el socket
directamente porque su función es gestionar contenedores.

## Ejemplos
```bash
# Desde un contenedor de la red backend
docker compose exec homepage wget -qO- http://socket-proxy:2375/version
docker compose exec homepage wget -qO- 'http://socket-proxy:2375/containers/json?all=1'
# Escritura denegada (403)
docker compose exec homepage wget -qO- --post-data='' http://socket-proxy:2375/containers/infra-redis-1/restart
```

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| `403 Forbidden` en una herramienta | Usa un endpoint no habilitado. Revisa sus logs y activa la sección necesaria |
| `docker.sock: permission denied` | El socket no está en `/var/run/docker.sock` (Docker rootless o Podman: `$XDG_RUNTIME_DIR/...`) |

## Referencias
- https://github.com/linuxserver/docker-socket-proxy
- API de Docker: https://docs.docker.com/reference/api/engine/
