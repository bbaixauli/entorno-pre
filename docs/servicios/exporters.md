# Exporters: node-exporter, cAdvisor, postgres-exporter, redis-exporter

## Qué es
Los exporters traducen el estado de un sistema a métricas en formato
Prometheus, servidas en `/metrics`.

| Exporter | Imagen | Métricas |
|---|---|---|
| [node-exporter](https://github.com/prometheus/node_exporter) | `prom/node-exporter` | Host: CPU, memoria, disco, red, carga, sistemas de ficheros |
| [cAdvisor](https://github.com/google/cadvisor) | `ghcr.io/google/cadvisor` | Por contenedor: CPU, memoria, red, E/S, reinicios |
| [postgres-exporter](https://github.com/prometheus-community/postgres_exporter) | `prometheuscommunity/postgres-exporter` | PostgreSQL: conexiones, transacciones, bloqueos, tamaño, replicación |
| [redis_exporter](https://github.com/oliver006/redis_exporter) | `oliver006/redis_exporter` | Redis: memoria, clientes, comandos, *keyspace*, latencia |

## Para qué se usa aquí
Alimentan el dashboard *Entorno PRE / Resumen*, los dashboards de la
comunidad (`make dashboards`: 1860 Node Exporter Full, 14282 cAdvisor, 9628
PostgreSQL y 763 Redis) y las alertas de host, contenedores, Postgres y Redis.

## Acceso
Solo internos, en `infra-backend`:

| Exporter | Objetivo de Prometheus | Job |
|---|---|---|
| node-exporter | `node-exporter:9100` | `node` (`instance="host"`) |
| cAdvisor | `cadvisor:8080` | `cadvisor` |
| postgres-exporter | `postgres-exporter:9187` | `postgres` |
| redis-exporter | `redis-exporter:9121` | `redis` |

## Configuración
| Exporter | Detalles (`compose/monitoring.yml`) |
|---|---|
| node-exporter | `pid: host` y `/` del host montado de solo lectura en `/host` (`--path.rootfs=/host`). Excluye los puntos de montaje de Docker y de sistema |
| cAdvisor | `privileged`, `/dev/kmsg` y montajes de `/sys`, `/var/run`, `/var/lib/docker` y `/dev/disk`. Métricas costosas desactivadas para reducir CPU |
| postgres-exporter | Usuario `postgres_exporter` (rol `pg_monitor`, contraseña `POSTGRES_EXPORTER_PASSWORD`). Por defecto vigila la BBDD `postgres` (los datos de `pg_stat_database` cubren todas) |
| redis-exporter | Usuario ACL `monitor` (`REDIS_EXPORTER_PASSWORD`) con los permisos mínimos |

Versiones: `NODE_EXPORTER_VERSION`, `CADVISOR_VERSION`,
`POSTGRES_EXPORTER_VERSION` y `REDIS_EXPORTER_VERSION`.

## Cómo añadir elementos
- **Sondas HTTP(S)/TCP**: ya hay un blackbox-exporter; basta con las labels
  `probe.http` / `probe.tcp` ([blackbox-exporter.md](blackbox-exporter.md)).
- **Otro exporter** (por ejemplo, para un servicio externo):
  añádelo a `compose/monitoring.yml` en la red `backend` (y en `shared` si
  tiene que llegar a los proyectos), crea un job en `prometheus.yml` y ejecuta
  `make prom-reload`. Ejemplo:
  ```yaml
  blackbox:
    image: prom/blackbox-exporter:${BLACKBOX_VERSION:?}
    extends: { file: common.yml, service: corp }
    networks: [backend, shared]
  ```
  ```yaml
  - job_name: blackbox-https
    metrics_path: /probe
    params: { module: [http_2xx] }
    static_configs:
      - targets: ["https://grafana.pre.localhost", "https://auth.pre.localhost/realms/infra"]
    relabel_configs:
      - { source_labels: [__address__], target_label: __param_target }
      - { source_labels: [__param_target], target_label: instance }
      - { target_label: __address__, replacement: blackbox:9115 }
  ```
- **Consultas SQL propias en postgres-exporter**: las *custom queries*
  están obsoletas en el exporter. Es mejor exponer las métricas desde la
  aplicación o usar [`sql_exporter`](https://github.com/burningalchemist/sql_exporter).
- **Exporters de los proyectos**: basta con las labels `prometheus.io/*`
  ([alloy.md](alloy.md)).

## Ejemplos
```promql
100 * (1 - avg(rate(node_cpu_seconds_total{mode="idle"}[5m])))                # % CPU del host
node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"}
topk(5, container_memory_working_set_bytes{name!=""})                          # contenedores con más memoria
pg_database_size_bytes                                                         # tamaño por BBDD
rate(pg_stat_database_xact_commit{datname="miapp"}[5m])
redis_memory_used_bytes / redis_memory_max_bytes
sum by (cmd) (rate(redis_commands_total[5m]))
```

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| cAdvisor no arranca en Docker rootless o Podman | Requiere privilegios, `/dev/kmsg` y `/var/lib/docker`. No arranques ese servicio en esos entornos |
| node-exporter muestra el disco del contenedor | Falta el montaje `/:/host:ro,rslave` |
| `pg_up 0` | La contraseña de `postgres_exporter` en la BBDD no coincide con la del `.env`. Corrígela con `ALTER ROLE postgres_exporter PASSWORD '...'` |
| `redis_up 0` con `NOPERM` | El fichero ACL no tiene el usuario `monitor`. Reinicia Redis para que lo regenere |

> Con Podman rootless (`compose/podman.yml`), cAdvisor no se arranca y
> node-exporter funciona sin `pid: host` ni `rslave`; Prometheus descubre
> cAdvisor por DNS, así que su ausencia no genera `TargetDown`
> ([podman.md](../podman.md)).

## Referencias
- Exporters oficiales y de la comunidad: https://prometheus.io/docs/instrumenting/exporters/
