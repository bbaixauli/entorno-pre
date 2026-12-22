# PostgreSQL

## Qué es
[PostgreSQL](https://www.postgresql.org) es una base de datos relacional de
código abierto (versión 18).

## Para qué se usa aquí
- **Servidor compartido** por todos los proyectos: cada proyecto tiene su
  propio usuario y su propia BBDD.
- La usa también Keycloak (BBDD `keycloak`).
- Trae `pg_stat_statements` activado para analizar consultas, y registra las
  consultas lentas y las esperas por bloqueos.

## Acceso
| Desde | Dirección |
|---|---|
| Contenedores en `infra-shared` | `postgres:5432` |
| Host | `127.0.0.1:${POSTGRES_HOST_PORT}` (5432) |
| UI | pgAdmin: `https://pgadmin.pre.localhost` ([pgadmin.md](pgadmin.md)) |

Administrador: `POSTGRES_ADMIN_USER` / `POSTGRES_ADMIN_PASSWORD`.

## Configuración
| Variable | Por defecto | Uso |
|---|---|---|
| `POSTGRES_VERSION` | `18.7-trixie` | Imagen |
| `POSTGRES_MAX_CONNECTIONS` | 200 | `max_connections` |
| `POSTGRES_SHARED_BUFFERS` | 512MB | `shared_buffers` (≈25 % de la memoria asignada) |
| `POSTGRES_EFFECTIVE_CACHE_SIZE` | 1536MB | Estimación de caché para el planificador |
| `POSTGRES_LOG_MIN_DURATION_MS` | 1000 | Se registran las consultas que tarden más |
| `POSTGRES_MEMORY_LIMIT` | 2G | Límite del contenedor |
| `KEYCLOAK_DB_PASSWORD`, `POSTGRES_EXPORTER_PASSWORD` | aleatorias | Usuarios creados en la primera inicialización |

Otros parámetros se pasan con `-c` en `command:` de `compose/data.yml`.
`config/postgres/init/01-infra.sh` solo se ejecuta con el volumen vacío y hace
lo siguiente:
- Crea el rol y la BBDD `keycloak`.
- Crea el rol `postgres_exporter` (miembro de `pg_monitor`).
- Retira `CONNECT` a `PUBLIC` en `postgres` y `template1`, con lo que las BBDD
  nuevas quedan cerradas por defecto.
- Crea la extensión `pg_stat_statements`.

> Cambiar después una contraseña en `.env` **no** la cambia en la BBDD. Usa
> `ALTER ROLE ... PASSWORD` y actualiza el `.env`.

## Cómo añadir elementos

### Una BBDD para un proyecto (recomendado)
```bash
make new-project NAME=miapp            # o: scripts/new-project.sh miapp --no-s3 --no-keycloak
```
Crea el rol y la BBDD `miapp` (los guiones se convierten en `_`), sin acceso
para el resto. Deja `DATABASE_URL` en `projects/miapp.env`.

### A mano
```sql
CREATE ROLE miapp LOGIN PASSWORD '...';
CREATE DATABASE miapp OWNER miapp;
REVOKE ALL ON DATABASE miapp FROM PUBLIC;
```

### Extensiones
Las extensiones incluidas en la imagen oficial (`pgcrypto`, `uuid-ossp`,
`pg_trgm`, `hstore`, `citext`, etc.) las activa el propietario de la BBDD.
Para las que exigen superusuario, conéctate como administrador:
```bash
docker compose exec postgres psql -U postgres -d miapp -c 'CREATE EXTENSION IF NOT EXISTS pg_trgm;'
```
Las que no vienen en la imagen (PostGIS, pgvector) requieren otra imagen. Por
ejemplo, `POSTGRES_VERSION` apuntando a una variante con la extensión, o un
`Dockerfile` propio (ver [proxy-corporativo.md](../proxy-corporativo.md#2-builds) para las CAs).

## Ejemplos
```bash
# Consola de administrador
docker compose exec postgres psql -U postgres

# Desde el host con la URL del proyecto
psql "postgresql://miapp:PASS@127.0.0.1:5432/miapp"
```
```sql
-- Consultas más costosas
SELECT calls, round(total_exec_time) ms, query
FROM pg_stat_statements ORDER BY total_exec_time DESC LIMIT 10;

-- Conexiones por BBDD y estado
SELECT datname, state, count(*) FROM pg_stat_activity GROUP BY 1, 2;
```
```yaml
# docker-compose.yml de un proyecto
services:
  web:
    env_file: ../entorno-pre/projects/miapp.env   # DATABASE_URL
    networks: [infra-shared]
networks:
  infra-shared:
    external: true
```

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| `port is already allocated` en 5432 | Hay otro Postgres en el host. Cambia `POSTGRES_HOST_PORT` |
| `permission denied for database` | Es lo esperado entre proyectos. Comprueba que usas el usuario del proyecto |
| `too many clients` | Sube `POSTGRES_MAX_CONNECTIONS` o usa un pool (PgBouncer, el pool de la aplicación). Avisa la alerta `PostgresTooManyConnections` |
| Actualizar a una versión mayor (18 → 19) | No basta con cambiar la imagen: haz un volcado (`make backup`) y restáuralo, o usa `pg_upgrade` |

Métricas: `postgres-exporter` ([exporters.md](exporters.md)). Alertas:
`PostgresDown`, `PostgresTooManyConnections` y `PostgresDeadlocks`. Copias
de seguridad: `make backup` (`pg_dumpall`).

## Referencias
- https://www.postgresql.org/docs/18/
- Imagen oficial: https://hub.docker.com/_/postgres
- `pg_stat_statements`: https://www.postgresql.org/docs/current/pgstatstatements.html
