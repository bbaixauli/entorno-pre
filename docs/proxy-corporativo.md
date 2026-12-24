# Proxy corporativo y CAs no estándar

En redes corporativas es habitual que el tráfico a Internet pase por un proxy
y que este **inspeccione TLS**: presenta certificados firmados por una CA
interna que ni el host ni las imágenes Docker conocen. También puede haber
registros, repositorios o servicios internos con CAs propias o autofirmadas.

Esto afecta a tres momentos distintos y cada uno se resuelve de forma diferente:

| Momento | Quién se conecta | Cómo se configura |
|---|---|---|
| **Pull de imágenes** | el daemon `dockerd` del host | [1. Daemon Docker](#1-daemon-docker-pull-de-imágenes) |
| **Build de imágenes** | `RUN apt/apk/pip/npm...` dentro del build | [2. Builds](#2-builds) |
| **Ejecución** | los contenedores (freshclam, plugins de Grafana, Keycloak con IdPs externos, webhooks de Alertmanager...) | [3. Ejecución](#3-ejecución) |

## 0. Configuración en este repositorio

En `.env`:

```dotenv
HTTP_PROXY=http://usuario:pass@proxy.miempresa.local:8080
HTTPS_PROXY=http://usuario:pass@proxy.miempresa.local:8080
# Destinos que NO deben ir por el proxy (además de los servicios internos,
# localhost y *.DOMAIN, que ya se excluyen siempre)
EXTRA_NO_PROXY=.miempresa.local,10.0.0.0/8
```

Copia las CAs corporativas (PEM o DER, `.crt`/`.pem`/`.cer`) en `certs/corporate/` y ejecuta:

```bash
make certs     # regenera certs/generated/ca-bundle.pem
make restart   # los contenedores recargan el bundle
```

> Si la contraseña del proxy tiene caracteres especiales, codifícalos en la URL
> (`@` → `%40`, `:` → `%3A`, `#` → `%23`...). Evita `$` en `.env` o escríbelo como `$$`.

## 1. Daemon Docker (pull de imágenes)

El daemon no lee el `.env` del proyecto: hay que configurarlo en el host.

**Proxy** (systemd):

```bash
sudo mkdir -p /etc/systemd/system/docker.service.d
sudo tee /etc/systemd/system/docker.service.d/http-proxy.conf <<'EOF'
[Service]
Environment="HTTP_PROXY=http://proxy.miempresa.local:8080"
Environment="HTTPS_PROXY=http://proxy.miempresa.local:8080"
Environment="NO_PROXY=localhost,127.0.0.1,.miempresa.local"
EOF
sudo systemctl daemon-reload && sudo systemctl restart docker
```

O bien en `/etc/docker/daemon.json` (Docker 23+):

```json
{ "proxies": { "http-proxy": "http://proxy:8080", "https-proxy": "http://proxy:8080", "no-proxy": "localhost,127.0.0.1" } }
```

**CAs**: `dockerd` usa el almacén de confianza del host. Añade la CA corporativa al sistema:

| Distribución | Comandos |
|---|---|
| Debian/Ubuntu | `sudo cp ca.crt /usr/local/share/ca-certificates/ && sudo update-ca-certificates` |
| RHEL/Fedora | `sudo cp ca.crt /etc/pki/ca-trust/source/anchors/ && sudo update-ca-trust` |
| Arch/CachyOS | `sudo trust anchor --store ca.crt` |

Para un registro privado concreto también vale `/etc/docker/certs.d/<registro>[:puerto]/ca.crt`.
Reinicia Docker después: `sudo systemctl restart docker`.

> `scripts/certs.sh` parte del bundle del sistema del host, así que lo que
> confíes en el host también se propaga a los contenedores.

## 2. Builds

Este entorno usa imágenes oficiales sin build propio, pero los proyectos (y
futuros servicios) pueden necesitarlo. Pasos:

1. **Proxy**: `HTTP_PROXY`, `HTTPS_PROXY` y `NO_PROXY` son *build args predefinidos*
   de Docker: basta con pasarlos (`args:` en Compose o `--build-arg HTTP_PROXY`).
   No se guardan en el historial de la imagen.
2. **CAs**: instálalas **antes** de cualquier descarga con el helper
   [`docker/corp-ca/install-ca.sh`](../docker/corp-ca/install-ca.sh) (Alpine,
   Debian/Ubuntu, RHEL/UBI y JVM). Ver el ejemplo completo en
   [`docker/corp-ca/Dockerfile.example`](../docker/corp-ca/Dockerfile.example).

```yaml
services:
  mi-app:
    build:
      context: .
      additional_contexts:
        corp-ca: ../entorno-pre/docker/corp-ca
        corp-certs: ../entorno-pre/certs/generated
      args:
        HTTP_PROXY: ${HTTP_PROXY:-}
        HTTPS_PROXY: ${HTTPS_PROXY:-}
        NO_PROXY: ${NO_PROXY:-localhost,127.0.0.1}
```

> Si en `~/.docker/config.json` hay una sección `proxies`, el cliente Docker
> inyecta esas variables en todos los builds y contenedores automáticamente.
> Es cómodo, pero puede provocar que tráfico interno vaya por el proxy: revisa
> su `noProxy`.

## 3. Ejecución

Los servicios que pueden salir a Internet heredan, mediante `extends`, uno de
los servicios base de [`compose/common.yml`](../compose/common.yml):

- **`corp`**: variables de proxy + `ca-bundle.pem` montado sobre
  `/etc/ssl/certs/ca-certificates.crt` (Alpine, Debian, Ubuntu, busybox) y en
  `/certs/ca-bundle.pem`.
- **`corp-env`**: igual pero sin sustituir el almacén del sistema (imágenes RHEL/UBI
  como Keycloak, que configuran su truststore explícitamente).

Además se definen las variables que usan los distintos runtimes:

| Runtime | Variable |
|---|---|
| Go (Grafana, Prometheus, Alertmanager, Caddy, Alloy...) | `SSL_CERT_FILE` |
| OpenSSL / curl | `SSL_CERT_FILE`, `CURL_CA_BUNDLE` |
| Python | `REQUESTS_CA_BUNDLE` |
| Node.js | `NODE_EXTRA_CA_CERTS` |
| Java (Keycloak) | `KC_TRUSTSTORE_PATHS` |

Casos particulares:

- **ClamAV (freshclam)** no usa `HTTPS_PROXY`: [`config/clamav/entrypoint.sh`](../config/clamav/entrypoint.sh)
  lo traduce a `HTTPProxyServer`/`HTTPProxyPort`/`HTTPProxyUsername`/`HTTPProxyPassword`
  (decodificando `%XX`). El entrypoint oficial aplica estos valores con `sed`, así que
  evita `/`, `&` y `\` en la contraseña del proxy. Si no hay salida a Internet,
  usa un mirror interno con `CLAMAV_PRIVATE_MIRROR`.
- **Keycloak** (Java) usa `KC_TRUSTSTORE_PATHS` en lugar del almacén del sistema.
- **Alertmanager**: Teams, el webhook genérico y el heartbeat salen por
  `HTTPS_PROXY` (`proxy_from_environment`) y validan con el bundle de CAs. Un
  webhook interno que no deba pasar por el proxy necesita su host en
  `EXTRA_NO_PROXY`. El **correo corporativo** (SMTP) no usa el proxy: el
  servidor de `ALERTS_EMAIL_SMARTHOST` debe ser accesible directamente, y si
  su certificado lo firma una CA interna, esta debe estar en `certs/corporate/`.

`NO_PROXY` incluye siempre los nombres de los servicios internos, `localhost`,
`*.localhost`, `*.${DOMAIN}` y lo que añadas en `EXTRA_NO_PROXY`.

## 4. Colisiones de subredes

Docker asigna por defecto subredes `172.17.0.0/16`–`172.31.0.0/16` y
`192.168.0.0/16`, que a menudo coinciden con rangos corporativos (VPN, sedes) y
dejan servicios internos inalcanzables desde el host o los contenedores.

- Las redes del entorno tienen subred fija configurable en `.env`
  (`INFRA_SHARED_SUBNET`, `INFRA_BACKEND_SUBNET`, `CADDY_SHARED_IP`).
- Para el resto de redes (bridge por defecto, redes de los proyectos) define en
  `/etc/docker/daemon.json` un rango libre en tu organización:

```json
{
  "bip": "10.200.0.1/24",
  "default-address-pools": [{ "base": "10.201.0.0/16", "size": 24 }]
}
```

### Diagnóstico

```bash
# ¿Qué CA presenta realmente un destino? (ejecutar en el host)
openssl s_client -connect github.com:443 -proxy proxy.miempresa.local:8080 -showcerts </dev/null \
  | openssl x509 -noout -issuer

# ¿El contenedor sale por el proxy y confía en la CA?
docker compose exec grafana sh -c 'env | grep -i proxy; wget -qS -O /dev/null https://grafana.com'
```
