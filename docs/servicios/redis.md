# Redis

## Qué es
[Redis](https://redis.io) es un almacén clave-valor en memoria con
persistencia. Se usa como caché, para sesiones, colas, pub/sub, *rate
limiting* y *locks*.

## Para qué se usa aquí
Es una instancia compartida. Cada proyecto tiene un **usuario ACL** que solo
puede usar las claves y canales con su prefijo (`miapp:*`) y no puede ejecutar
comandos administrativos ni peligrosos.

## Acceso
| Desde | Dirección |
|---|---|
| Contenedores en `infra-shared` | `redis:6379` |
| Host | `127.0.0.1:${REDIS_HOST_PORT}` (6379) |
| UI | Redis Commander: `https://redis.pre.localhost` ([redis-commander.md](redis-commander.md)) |

## Configuración
| Fichero / variable | Uso |
|---|---|
| `config/redis/redis.conf` | Persistencia AOF (`everysec`) + RDB, `aclfile`, slowlog y monitor de latencia |
| `compose/data.yml` | Genera el fichero ACL al arrancar y pasa `maxmemory` |
| `REDIS_ADMIN_PASSWORD` | Usuario `admin` (todos los permisos) |
| `REDIS_EXPORTER_PASSWORD` | Usuario `monitor` (solo lectura de métricas) |
| `REDIS_MAXMEMORY` | 768mb. Déjalo por debajo de `REDIS_MEMORY_LIMIT` |
| `REDIS_MAXMEMORY_POLICY` | `noeviction` (no se pierden datos) o `allkeys-lru` (solo caché) |

Usuarios del fichero `/data/acl/users.acl` (en el volumen):

| Usuario | Permisos |
|---|---|
| `default` | **deshabilitado**: no se puede conectar sin usuario |
| `admin` | `~* &* +@all` |
| `monitor` | lo justo para `redis_exporter` (`INFO`, `CLIENT`, `SLOWLOG`, `LATENCY`, `CONFIG GET`...) |
| `healthcheck` | solo `PING` |
| `<proyecto>` | `~<proyecto>:* &<proyecto>:* +@all -@admin -@dangerous` |

En cada arranque se **regeneran** `default`, `admin`, `monitor` y
`healthcheck` con las contraseñas del `.env`. Las líneas de los proyectos se
conservan.

## Cómo añadir elementos

### Usuario de un proyecto
```bash
make new-project NAME=miapp     # o: scripts/new-project.sh miapp --no-db --no-s3 --no-keycloak
```

### A mano
```bash
docker compose exec redis redis-cli --user admin --pass "$REDIS_ADMIN_PASSWORD" \
  ACL SETUSER miapp reset on '>SECRETO' '~miapp:*' '&miapp:*' +@all -@admin -@dangerous
docker compose exec redis redis-cli --user admin --pass "$REDIS_ADMIN_PASSWORD" ACL SAVE
```
Sin `ACL SAVE` el usuario se pierde al reiniciar.

## Ejemplos
```python
# Python (redis-py)
import os, redis
r = redis.Redis.from_url(os.environ["REDIS_URL"])   # redis://miapp:PASS@redis:6379/0
p = os.environ["REDIS_KEY_PREFIX"]                  # "miapp:"
r.set(p + "sesion:42", "datos", ex=3600)
```
```js
// Node (ioredis): keyPrefix aplica el prefijo a todas las claves
const Redis = require("ioredis");
const r = new Redis(process.env.REDIS_URL, { keyPrefix: process.env.REDIS_KEY_PREFIX });
```
```yaml
# Spring Boot
spring.data.redis:
  url: ${REDIS_URL}
# y un prefijo en la caché: spring.cache.redis.key-prefix=miapp:
```
Librerías de colas: configura el prefijo (`prefix: "miapp:bull"` en BullMQ,
`namespace` en Sidekiq, `key_prefix` en Celery/kombu).

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| `NOPERM this user has no permissions to access one of the keys` | La clave no lleva el prefijo del proyecto |
| `NOPERM ... KEYS/FLUSHALL/CONFIG` | Son comandos `@dangerous` o `@admin`. Usa `SCAN` con `MATCH miapp:*` |
| `NOAUTH` / `WRONGPASS` | Falta el usuario: la URL debe ser `redis://usuario:pass@...` |
| `OOM command not allowed` | Se alcanzó `maxmemory` con `noeviction`. Sube `REDIS_MAXMEMORY` o pon caducidad a las claves |
| `ACL SAVE` falla | Permisos de `/data/acl`. El arranque hace `chown redis:redis`, así que reinicia el servicio |

```bash
docker compose exec redis redis-cli --user admin --pass "$REDIS_ADMIN_PASSWORD" INFO memory
docker compose exec redis redis-cli --user admin --pass "$REDIS_ADMIN_PASSWORD" SLOWLOG GET 10
docker compose exec redis redis-cli --user admin --pass "$REDIS_ADMIN_PASSWORD" ACL LIST
```

> Redis Cluster no es compatible con varios usuarios separados por prefijo.
> Usa `SELECT` de BBDD solo si la librería no admite prefijos: las BBDD
> numeradas no aíslan nada en las ACL.

## Referencias
- ACL: https://redis.io/docs/latest/operate/oss_and_stack/management/security/acl/
- Persistencia: https://redis.io/docs/latest/operate/oss_and_stack/management/persistence/
