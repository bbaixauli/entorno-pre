# Dozzle: logs en tiempo real

## Qué es
[Dozzle](https://dozzle.dev) es un visor web ligero de logs de contenedores en
tiempo real. No almacena nada: lee directamente de la API de Docker.

## Para qué se usa aquí
Para ver al momento qué está escribiendo un contenedor (arranques, errores),
como un `docker logs -f` en el navegador. Para buscar en el histórico o
correlacionar, usa Grafana y Loki.

## Acceso
`https://logs.pre.localhost` (basic auth del entorno). Profile `tools`.

## Configuración
| Variable | Valor |
|---|---|
| `DOCKER_HOST` | `tcp://socket-proxy:2375` (solo lectura) |
| `DOZZLE_HOSTNAME` | `entorno-pre` (nombre que se muestra) |
| `DOZZLE_NO_ANALYTICS` | `true` |

Al usar socket-proxy con `POST=0`, las acciones de Dozzle (*start*, *stop*,
*restart*) **no están disponibles**.

## Cómo añadir elementos
- **Filtrar qué contenedores se muestran**: `DOZZLE_FILTER=label=com.docker.compose.project=miapp`.
- **Agrupar por proyecto**: Dozzle agrupa automáticamente por proyecto de
  Compose. También se puede usar la label `dev.dozzle.group`.
- **Otro host**: añade un agente de Dozzle remoto con `DOZZLE_REMOTE_AGENT`.

## Ejemplos
- Buscar en el *stream*: tecla `/` o Ctrl+F dentro de un contenedor.
- Vista combinada: selecciona varios contenedores (*Merge*) para ver sus logs
  intercalados.
- Los logs JSON se muestran formateados y con colores por nivel.

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| Los botones *start*, *stop* o *restart* no hacen nada | A propósito: socket-proxy tiene `POST=0` (solo lectura). Usa `make restart S=...` o Portainer |
| Faltan logs antiguos | Dozzle solo muestra lo que Docker conserva (rotación `max-size`/`max-file`). El histórico de 30 días está en Loki: dashboard *Entorno PRE - Logs* en Grafana |
| No aparece un contenedor | Revisa `DOZZLE_FILTER`, o que socket-proxy esté en marcha (`make ps`) |

## Referencias
- https://dozzle.dev/guide/getting-started
