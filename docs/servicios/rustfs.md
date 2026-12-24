# RustFS: almacenamiento S3

## Qué es
[RustFS](https://rustfs.com) es un servidor de almacenamiento de objetos
compatible con la API de Amazon S3, escrito en Rust y con licencia Apache 2.0.
Es una alternativa a MinIO. Incluye consola web y el cliente de línea de
comandos `rc`.

## Para qué se usa aquí
Proporciona buckets S3 para los proyectos: ficheros subidos por usuarios,
adjuntos, exportaciones o artefactos. Cada proyecto tiene un bucket y un usuario
cuya política solo da acceso a ese bucket.

## Acceso
| Desde | Dirección |
|---|---|
| Contenedores (API S3) | `http://rustfs:9000` (path-style) |
| Navegador / host (API S3) | `https://s3.pre.localhost` (path-style) o `https://<bucket>.s3.pre.localhost` (virtual-hosted) |
| Consola web | `https://s3-console.pre.localhost/rustfs/console/` |

Usuario root: `RUSTFS_ACCESS_KEY` / `RUSTFS_SECRET_KEY`. Los proyectos
**nunca** deben usarlo.

## Configuración
| Variable | Uso |
|---|---|
| `RUSTFS_VERSION` | Imagen `rustfs/rustfs` |
| `RUSTFS_ACCESS_KEY` / `RUSTFS_SECRET_KEY` | Credenciales root |
| `RUSTFS_LOG_LEVEL` | `info`, `debug`... |
| `RUSTFS_MEMORY_LIMIT` | Límite del contenedor |

En `compose/storage.yml`:
- `RUSTFS_SERVER_DOMAINS=s3.${DOMAIN}` activa el estilo virtual-hosted.
- `RUSTFS_CONSOLE_CORS_ALLOWED_ORIGINS` permite a la consola llamar a su propio origen.
- `RUSTFS_TRUSTED_PROXY_NETWORKS` acepta las cabeceras `X-Forwarded-*` de Caddy.

El vhost (`config/caddy/sites/10-rustfs.caddy`) **no comprime** y usa HTTP/1.1
con *keepalive* de 30 s, porque si el proxy altera los cuerpos o las cabeceras
las firmas SigV4 y las subidas multipart dejan de funcionar.

## Cómo añadir elementos

### Bucket y usuario para un proyecto
```bash
make new-project NAME=miapp     # bucket "miapp", usuario miapp-xxxx y política project-miapp
```

### Con `rc` (incluido en la imagen)
```bash
# Alias "infra" con el usuario root (URL con credenciales codificadas)
docker compose exec rustfs sh
export RC_HOST_infra="http://s3admin:SECRETO@127.0.0.1:9000"
rc mb infra/otro-bucket
rc ls infra/
rc admin user add infra/ lector CLAVE_LARGA
rc admin policy create infra/ solo-lectura /tmp/politica.json
rc admin policy attach infra/ solo-lectura --user lector
```
Ejemplo de política de solo lectura:
```json
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": ["s3:ListBucket", "s3:GetBucketLocation"], "Resource": ["arn:aws:s3:::otro-bucket"] },
    { "Effect": "Allow", "Action": ["s3:GetObject"], "Resource": ["arn:aws:s3:::otro-bucket/*"] }
  ]
}
```
> RustFS no admite comodines parciales en las acciones (`s3:*Object*`).
> Enumera las acciones explícitamente.

### Desde la consola
En **Buckets** se crea el bucket; en **Users** el usuario; en **Policies** se
crea la política y se asigna al usuario.

## Métricas
RustFS **no tiene endpoint `/metrics`**: envía sus métricas por OTLP
(`RUSTFS_OBS_ENDPOINT=http://alloy:4318`, cada 30 s) y Alloy las reenvía a
Prometheus con `compose_project="infra"` y `service="rustfs"`. Los logs siguen
saliendo por stdout (`RUSTFS_OBS_LOGS_EXPORT_ENABLED=false`, para no
duplicarlos) y las trazas están desactivadas porque no hay backend de trazas.
El dashboard de la comunidad *RustFS Overview* (grafana.com, ID 25751) se
descarga con `make dashboards`, adaptado para filtrar por `service="rustfs"`.

```promql
count by (__name__) ({__name__=~"rustfs_.+"})       # métricas disponibles
```

La sonda `probe.http` comprueba `https://s3.DOMAIN/health` a través de Caddy.

## Ejemplos
```python
# Python (boto3)
import os, boto3
from botocore.config import Config
s3 = boto3.client("s3",
    endpoint_url=os.environ["S3_ENDPOINT"],              # http://rustfs:9000
    aws_access_key_id=os.environ["S3_ACCESS_KEY"],
    aws_secret_access_key=os.environ["S3_SECRET_KEY"],
    region_name="us-east-1",
    config=Config(s3={"addressing_style": "path"}))
s3.upload_file("informe.pdf", os.environ["S3_BUCKET"], "informes/informe.pdf")

# URL prefirmada para el navegador: firmarla con el endpoint PÚBLICO
pub = boto3.client("s3", endpoint_url=os.environ["S3_PUBLIC_ENDPOINT"], ...)
url = pub.generate_presigned_url("get_object",
        Params={"Bucket": "miapp", "Key": "informes/informe.pdf"}, ExpiresIn=600)
```
```js
// Node (AWS SDK v3)
import { S3Client, PutObjectCommand } from "@aws-sdk/client-s3";
const s3 = new S3Client({
  endpoint: process.env.S3_ENDPOINT, region: "us-east-1", forcePathStyle: true,
  credentials: { accessKeyId: process.env.S3_ACCESS_KEY, secretAccessKey: process.env.S3_SECRET_KEY },
});
await s3.send(new PutObjectCommand({ Bucket: "miapp", Key: "a.txt", Body: "hola" }));
```
```bash
# AWS CLI desde el host (confía en la CA local)
AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=... \
aws --endpoint-url https://s3.pre.localhost --ca-bundle certs/generated/ca-bundle.pem \
    s3 ls s3://miapp/
```

> **URLs prefirmadas**: la firma incluye el host. Una URL firmada con
> `http://rustfs:9000` no sirve en el navegador, y una firmada con
> `https://s3.pre.localhost` no sirve desde dentro de un contenedor (allí
> `*.localhost` es el propio contenedor). Usa `S3_PUBLIC_ENDPOINT` para las
> URLs del navegador.

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| `SignatureDoesNotMatch` a través de Caddy | El proxy alteró la petición. No añadas `import common` al vhost de S3 |
| `AccessDenied` | La política del usuario no cubre el bucket o la acción |
| La raíz de la consola responde XML | En `/` el puerto de consola actúa como S3. Entra por `/rustfs/console/` (Caddy ya redirige a los navegadores) |
| Error de CORS desde una SPA | Configura CORS en el bucket (`PutBucketCors`) con el origen de la aplicación |

Copias de seguridad: `make backup` incluye un tar del volumen `rustfs_data`.

## Referencias
- https://docs.rustfs.com
- Proxy inverso: https://github.com/rustfs/rustfs/blob/main/docs/operations/reverse-proxy.md
