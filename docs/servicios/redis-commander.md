# Redis Commander

## Qué es
[Redis Commander](https://github.com/joeferner/redis-commander) es una
interfaz web sencilla para Redis: explorar claves en árbol, ver y editar
valores, lanzar comandos y consultar `INFO`.

## Para qué se usa aquí
Para inspeccionar las claves de los proyectos (`miapp:*`) y depurar sesiones,
cachés o colas.

## Acceso
`https://redis.pre.localhost` (basic auth del entorno). Profile `tools`.

## Configuración
| Variable | Valor |
|---|---|
| `REDIS_HOST` / `REDIS_PORT` | `redis` / `6379` |
| `REDIS_USERNAME` / `REDIS_PASSWORD` | `admin` / `REDIS_ADMIN_PASSWORD` |

Se conecta con el usuario **admin**: quien tenga el basic auth ve y puede
modificar **todas** las claves de todos los proyectos.

## Cómo añadir elementos
- **Conexión limitada a un proyecto**: Redis Commander admite varias
  conexiones con `REDIS_HOSTS=etiqueta:host:puerto:db:password`, pero esa
  sintaxis no tiene campo de usuario ACL. Para el usuario de un proyecto, añade
  la conexión desde la UI (*More → Add server*, con *username*).
- **Otra instancia de solo lectura**: otro servicio `redis-commander` con
  `READ_ONLY=true`.

## Ejemplos
- Árbol de claves: el separador `:` agrupa `miapp:sesion:42` bajo `miapp → sesion`.
- Consola: la barra inferior acepta comandos (`TTL miapp:sesion:42`, `SCAN 0 MATCH miapp:* COUNT 100`).

## Referencias
- https://github.com/joeferner/redis-commander
