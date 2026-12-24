# Caddy: proxy HTTPS

## Qué es
[Caddy](https://caddyserver.com) es un servidor web y proxy inverso escrito en
Go que gestiona TLS de forma automática. Puede emitir certificados con su
propia CA interna, además de obtenerlos por ACME.

## Para qué se usa aquí
- Es el **único punto de entrada HTTPS** (`https://*.pre.localhost`) a las UIs
  y APIs de la infraestructura y de los proyectos.
- Emite los certificados de `*.DOMAIN` con la **CA local** del entorno
  (`certs/local/root.crt`). Nunca usa Let's Encrypt.
- Protege con **basic auth** las UIs sin login propio (Prometheus,
  Alertmanager, Mailpit, Alloy, Dozzle, Redis Commander y Homepage).
- Gracias a su IP fija y a sus alias de red, los contenedores pueden llamar a
  las URLs públicas (`https://auth.pre.localhost`) igual que el navegador.

## Acceso
| Qué | Dónde |
|---|---|
| HTTP → redirige a HTTPS | `PROXY_BIND_ADDRESS:HTTP_PORT` (127.0.0.1:80) |
| HTTPS (TCP y HTTP/3 por UDP) | `PROXY_BIND_ADDRESS:HTTPS_PORT` (127.0.0.1:443) |
| Métricas y healthcheck (interno) | `http://caddy:2020/metrics`, `/health` |
| API de administración | `localhost:2019`, solo dentro del contenedor |

## Configuración
| Fichero / variable | Uso |
|---|---|
| `compose/proxy.yml` | Servicio, puertos, IP fija y alias de red |
| `config/caddy/Caddyfile` | Opciones globales (CA local, métricas, logs JSON), snippets `(common)` y `(admin_auth)` |
| `config/caddy/sites/NN-*.caddy` | Un fichero por grupo de servicios de la infraestructura |
| `config/caddy/projects/*.caddy` | Vhosts de los proyectos (no se versionan, salvo el README) |
| `DOMAIN` | Dominio base. En el Caddyfile se usa como `{$DOMAIN}` |
| `ADMIN_BASIC_AUTH_USER` / `_PASSWORD` | Credenciales del basic auth. El hash bcrypt se calcula al arrancar (`caddy hash-password`) |
| `LOCAL_CA_NAME` | Nombre de la CA intermedia que muestra el certificado |
| `CADDY_SHARED_IP` | IP fija en `infra-shared` |
| `PROXY_BIND_ADDRESS` | `127.0.0.1` (solo este equipo) o `0.0.0.0` (la red) |

Snippets disponibles:
- `import common`: compresión zstd/gzip, HSTS, `nosniff`, `Referrer-Policy` y log JSON.
- `import admin_auth`: basic auth con las credenciales del entorno.
- `rustfs_upstream` / `rustfs_headers` (en `10-rustfs.caddy`): ajustes para
  S3, que no debe comprimirse ni transformarse.

## Cómo añadir elementos

### Un vhost para un proyecto
```caddy
# config/caddy/projects/miapp.caddy
miapp.{$DOMAIN} {
	import common
	reverse_proxy miapp-web:8080
}
```
```bash
make caddy-reload     # valida y recarga sin cortes
```
El contenedor `miapp-web` debe estar en la red `infra-shared`.

### Un vhost para un servicio de la infraestructura
1. Crea `config/caddy/sites/60-miservicio.caddy`.
2. Añade `miservicio.${DOMAIN}` a los `aliases` de Caddy en `compose/proxy.yml`
   si algún contenedor debe llegar a esa URL.
3. Ejecuta `make caddy-reload`. Si cambiaste los alias, ejecuta `make up S=caddy`.

## Ejemplos
```caddy
# Ruta por prefijo hacia dos backends
miapp.{$DOMAIN} {
	import common
	handle_path /api/* {
		reverse_proxy miapp-api:3000
	}
	handle {
		reverse_proxy miapp-front:80
	}
}

# Varios backends con balanceo y healthcheck activo
api.miapp.{$DOMAIN} {
	import common
	reverse_proxy miapp-api-1:3000 miapp-api-2:3000 {
		lb_policy round_robin
		health_uri /health
	}
}

# WebSockets: funcionan sin configuración extra con reverse_proxy.
# Subidas grandes: limita el tamaño del cuerpo.
upload.miapp.{$DOMAIN} {
	import common
	request_body {
		max_size 500MB
	}
	reverse_proxy miapp-upload:8080
}
```

Llamar a un proyecto por su URL pública desde otro contenedor (`*.localhost`
resuelve a 127.0.0.1 dentro del contenedor):
```yaml
services:
  worker:
    extra_hosts:
      - "miapp.pre.localhost:172.30.250.10"   # CADDY_SHARED_IP
```

**Dashboard**: *Caddy* (grafana.com, ID 22870) con `make dashboards`. La disponibilidad y los certificados de cada vhost están en *Entorno PRE - Sondas*.

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| El navegador avisa de un certificado no confiable | Ejecuta `make trust-ca` e importa `certs/local/root.crt`. Firefox usa su propio almacén |
| `bind: permission denied` en 80/443 | Docker rootless o Podman: hay que bajar `net.ipv4.ip_unprivileged_port_start` o usar otros puertos (`HTTP_PORT=8080`, `HTTPS_PORT=8443`) |
| 502 Bad Gateway | El backend no está en `infra-shared` o el nombre o puerto no son correctos. Comprueba con `docker compose exec caddy wget -qO- http://miapp-web:8080` |
| La recarga falla | `make caddy-validate` muestra el error y la línea |
| Cambiaste la CA local | Borra el volumen `caddy_data` para que vuelva a emitir la intermedia |

```bash
make logs S=caddy                           # logs JSON de acceso y errores
docker compose exec caddy caddy list-modules
```

## Referencias
- Documentación: https://caddyserver.com/docs/
- `reverse_proxy`: https://caddyserver.com/docs/caddyfile/directives/reverse_proxy
- PKI interna: https://caddyserver.com/docs/caddyfile/options#pki-options
