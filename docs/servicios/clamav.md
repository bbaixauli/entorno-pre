# ClamAV: antivirus

## Qué es
[ClamAV](https://www.clamav.net) es un motor antivirus de código abierto
(Cisco Talos). La imagen oficial incluye `clamd`, el demonio de escaneo, y
`freshclam`, que actualiza las firmas.

## Para qué se usa aquí
Es un servicio de escaneo compartido: las aplicaciones envían los ficheros que
suben los usuarios a `clamd` por TCP antes de guardarlos (por ejemplo, en S3).

## Acceso
| Desde | Dirección |
|---|---|
| Contenedores en `infra-shared` | `clamav:3310` (protocolo clamd) |
| Host | `127.0.0.1:${CLAMAV_HOST_PORT}` (3310) |

No tiene autenticación: no publiques el puerto fuera de 127.0.0.1.

## Configuración
| Variable | Por defecto | Uso |
|---|---|---|
| `CLAMAV_VERSION` | 1.5.5 | Imagen `clamav/clamav` |
| `CLAMAV_FRESHCLAM_CHECKS` | 12 | Actualizaciones de firmas al día |
| `CLAMAV_PRIVATE_MIRROR` | vacío | Mirror interno de firmas (redes sin salida a Internet) |
| `CLAMAV_MAX_SIZE` | 100M | Tamaño máximo por fichero o *stream* (`StreamMaxLength`, `MaxFileSize`) |
| `CLAMAV_MAX_SCAN_SIZE` | 400M | Máximo descomprimido por escaneo |
| `CLAMAV_MAX_THREADS` | 10 | Escaneos concurrentes |
| `CLAMAV_MEMORY_LIMIT` | 3G | Necesita ~1,5 GB, y el doble durante la recarga de firmas |

- `config/clamav/entrypoint.sh` envuelve el entrypoint oficial: calcula
  `HTTPProxyServer`/`Port`/`Username`/`Password` de freshclam a partir de
  `HTTPS_PROXY` (decodificando `%XX`) y aplica `CLAMAV_PRIVATE_MIRROR`.
- Cualquier opción de `clamd.conf` se puede añadir con
  `CLAMD_CONF_<Opción>` en `compose/security.yml`, y las de `freshclam.conf`
  con `FRESHCLAM_CONF_<Opción>`.
- **Primer arranque**: descarga ~300 MB de firmas antes de quedar sano
  (`start_period` de 10 min). El volumen `clamav_db` las conserva.

## Métricas
ClamAV no publica métricas. Alloy las **calcula a partir de sus logs** y las
expone en su `/metrics` (job `alloy`, con `compose_project` y `service` del
contenedor):

| Métrica | Se incrementa con |
|---|---|
| `clamav_detections_total` | cada `instream(...): <firma> FOUND` |
| `clamav_freshclam_success_total` | cada base de firmas actualizada o al día |
| `clamav_freshclam_errors_total` | descargas o actualizaciones fallidas |

Los escaneos limpios no se registran en el log (`LogClean` desactivado), así
que no se cuentan. La sonda `probe.tcp` comprueba el puerto 3310.

```promql
increase(clamav_detections_total[1h])                       # detecciones en la última hora
time() - timestamp(clamav_freshclam_success_total)          # aproximación al tiempo desde la última actualización
```

## Cómo añadir elementos
- **Firmas propias** (`.ndb`, `.hdb`, `.yara`...): cópialas al volumen de
  firmas y recarga:
  ```bash
  docker compose cp mis-firmas.ndb clamav:/var/lib/clamav/
  docker compose exec clamav sh -c 'echo RELOAD | nc 127.0.0.1 3310'
  ```
- **Firmas de terceros** (por ejemplo, Sanesecurity): usa un `DatabaseCustomURL`
  con `FRESHCLAM_CONF_DatabaseCustomURL=...`.

## Ejemplos
```bash
# Prueba con la cadena EICAR (inofensiva, la detectan todos los antivirus)
printf 'X5O!P%%@AP[4\\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*' > /tmp/eicar.txt
docker compose exec -T clamav clamdscan --stream - < /tmp/eicar.txt
#   stream: Win.Test.EICAR_HDB-1 FOUND

echo PING    | nc 127.0.0.1 3310     # PONG
echo VERSION | nc 127.0.0.1 3310     # ClamAV 1.5.5/<versión de firmas>/<fecha>
```
```python
# Python sin dependencias: protocolo INSTREAM
import socket, struct
def scan(data: bytes, host="clamav", port=3310) -> str:
    with socket.create_connection((host, port), timeout=60) as s:
        s.sendall(b"zINSTREAM\0")
        for i in range(0, len(data), 64 * 1024):
            chunk = data[i:i + 64 * 1024]
            s.sendall(struct.pack("!L", len(chunk)) + chunk)
        s.sendall(struct.pack("!L", 0))
        return s.recv(4096).decode().strip("\0\n")   # "stream: OK" o "stream: <virus> FOUND"
```
```js
// Node: paquete clamscan (modo clamdscan por TCP)
const NodeClam = require("clamscan");
const clam = await new NodeClam().init({ clamdscan: { host: "clamav", port: 3310 } });
const { isInfected, viruses } = await clam.scanStream(readableStream);
```
Java/Spring: [`xyz.capybara:clamav-client`](https://github.com/cdarras/clamav-client).

**Dashboard**: *Entorno PRE - ClamAV* (estado de clamd, detecciones, actualizaciones de firmas y ficheros infectados).

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| `unhealthy` durante varios minutos tras el primer arranque | Está descargando firmas. Sigue el progreso con `make logs S=clamav` |
| freshclam: `Certificate verification failed` | El proxy inspecciona TLS y su CA no está en `certs/corporate/`. Ejecuta `make certs` y reinicia |
| freshclam: `403` o `Can't download` | El CDN limita por IP (es frecuente en redes compartidas o CI). Reintenta más tarde o usa `CLAMAV_PRIVATE_MIRROR` |
| `INSTREAM size limit exceeded` | Fichero mayor que `CLAMAV_MAX_SIZE` |
| OOM kill al recargar firmas | Sube `CLAMAV_MEMORY_LIMIT` |

Mirror privado: ver [`cvdupdate`](https://github.com/Cisco-Talos/cvdupdate)
para servir las firmas desde la red interna.

## Referencias
- https://docs.clamav.net
- Imagen Docker: https://docs.clamav.net/manual/Installing/Docker.html
- Protocolo clamd: `man clamd` (sección COMMANDS)
