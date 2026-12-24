# Keycloak: identidad y SSO

## Qué es
[Keycloak](https://www.keycloak.org) es un servidor de identidad y acceso de
código abierto (proyecto de la CNCF). Implementa OpenID Connect, OAuth 2.0 y
SAML, y ofrece usuarios, grupos, roles, federación LDAP/AD, *identity
brokering* y MFA.

## Para qué se usa aquí
- Realm **`infra`**: SSO de las herramientas del entorno (Grafana). Tiene los
  roles `admin`, `editor` y `viewer` y los grupos `infra-admins`,
  `infra-editors` e `infra-viewers`.
- **Un realm por proyecto** (`make new-project`) con un cliente OIDC
  confidencial, para que cada aplicación pruebe su login real.
- Correo saliente (verificación, contraseña olvidada) hacia Mailpit.

## Acceso
| Qué | Dirección |
|---|---|
| Consola de administración | `https://auth.pre.localhost/admin/` (realm `master`: `KEYCLOAK_ADMIN_USER` / `KEYCLOAK_ADMIN_PASSWORD`) |
| Issuer OIDC de un realm | `https://auth.pre.localhost/realms/<realm>` |
| Discovery | `https://auth.pre.localhost/realms/<realm>/.well-known/openid-configuration` |
| Health y métricas (interno) | `http://keycloak:9000/health/ready`, `/metrics` |

El issuer es **el mismo** desde el navegador y desde los contenedores, porque
`auth.pre.localhost` es un alias de red de Caddy. Por eso la validación del
`iss` de los tokens funciona en ambos lados.

## Métricas
`http://keycloak:9000/metrics` (job `keycloak`), con las métricas de eventos de
usuario activadas (`KC_EVENT_METRICS_USER_ENABLED`, etiquetas `realm` y
`client_id`):

```promql
sum by (realm, event) (rate(keycloak_user_events_total[5m]))                       # eventos por realm
sum by (realm, client_id) (rate(keycloak_user_events_total{event="login", error!=""}[10m]))  # logins fallidos
keycloak_user_events_total{error="user_temporarily_disabled"}                      # bloqueos por fuerza bruta
```

## Configuración
| Fichero / variable | Uso |
|---|---|
| `compose/identity.yml` | `start --import-realm`, BBDD Postgres, `KC_HOSTNAME=https://auth.${DOMAIN}`, cabeceras del proxy, truststore |
| `config/keycloak/import/infra-realm.json` | Realm `infra`. Admite `${VAR}` (`DOMAIN`, `INFRA_ADMIN_*`, `GRAFANA_OIDC_CLIENT_SECRET`) |
| `KEYCLOAK_ADMIN_USER` / `_PASSWORD` | Admin inicial del realm `master` (solo se crea la primera vez) |
| `INFRA_ADMIN_USER` / `_EMAIL` / `_PASSWORD` | Usuario del realm `infra` en `infra-admins` |
| `GRAFANA_OIDC_CLIENT_SECRET` | Secreto del cliente `grafana` |
| `KEYCLOAK_LOG_LEVEL`, `KEYCLOAK_MEMORY_LIMIT` | Log y memoria |

- **Importación**: un realm del directorio de importación solo se importa
  **si no existe**. Los cambios posteriores en el JSON no se aplican a un realm
  existente (usa la consola o `kcadm`).
- **Confianza TLS**: `KC_TRUSTSTORE_PATHS=/certs/ca-bundle.pem` incluye las
  CAs corporativas y la local (LDAPS, IdPs externos, *webhooks*).
- **Proxy**: `HTTPS_PROXY` y `NO_PROXY` se aplican a las llamadas salientes
  (IdPs externos, por ejemplo).

## Cómo añadir elementos

### Realm y cliente para un proyecto
```bash
make new-project NAME=miapp
```
Crea el realm `miapp` con SMTP hacia Mailpit y el cliente confidencial
`miapp`, con *standard flow*, PKCE S256 y redirect `https://miapp.pre.localhost/*`
y `http://localhost:*`. Deja `OIDC_ISSUER`, `OIDC_CLIENT_ID` y
`OIDC_CLIENT_SECRET` en `projects/miapp.env`.

### Usuarios, roles y grupos con `kcadm`
```bash
docker compose exec keycloak bash
kcadm() { /opt/keycloak/bin/kcadm.sh "$@" --config /tmp/kcadm.config; }
kcadm config credentials --server http://localhost:8080 --realm master --user admin --password "$KC_PASS"

kcadm create users -r miapp -s username=ana -s email=ana@example.local -s enabled=true -s emailVerified=true
kcadm set-password -r miapp --username ana --new-password 'Temporal123!' --temporary
kcadm create roles -r miapp -s name=gestor
kcadm add-roles -r miapp --uusername ana --rolename gestor
```

### Dar acceso de administrador a Grafana
Añade el usuario al grupo `infra-admins` del realm `infra` (rol `admin` →
`GrafanaAdmin`). `infra-editors` da `Editor` y el resto entra como `Viewer`.

### Federación LDAP/AD
En el realm, **User federation → Add LDAP provider**. Para `ldaps://` con una
CA corporativa, copia la CA en `certs/corporate/`, ejecuta `make certs` y
reinicia Keycloak.

### Exportar un realm para versionarlo
```bash
docker compose exec keycloak /opt/keycloak/bin/kc.sh export --realm miapp --file /tmp/miapp.json --users skip
docker compose cp keycloak:/tmp/miapp.json ./miapp-realm.json
```
> `kc.sh export` con el servidor en marcha puede fallar al abrir puertos
> ocupados. En ese caso usa **Realm settings → Action → Partial export** en la consola.

## Ejemplos
```python
# Python: validación de un access token (PyJWT)
import jwt, os
jwks = jwt.PyJWKClient(os.environ["OIDC_ISSUER"] + "/protocol/openid-connect/certs")
key = jwks.get_signing_key_from_jwt(token)
claims = jwt.decode(token, key.key, algorithms=["RS256"], audience="account",
                    issuer=os.environ["OIDC_ISSUER"])
```
```yaml
# Spring Boot
spring.security.oauth2:
  client.registration.keycloak:
    client-id: ${OIDC_CLIENT_ID}
    client-secret: ${OIDC_CLIENT_SECRET}
    scope: openid,profile,email
  client.provider.keycloak.issuer-uri: ${OIDC_ISSUER}
  resourceserver.jwt.issuer-uri: ${OIDC_ISSUER}
```
```bash
# Token de prueba con client credentials (activa "Service accounts" en el cliente)
curl -s --cacert certs/generated/ca-bundle.pem \
  -d grant_type=client_credentials -d client_id=miapp -d client_secret=$OIDC_CLIENT_SECRET \
  https://auth.pre.localhost/realms/miapp/protocol/openid-connect/token
```
Para que una aplicación en contenedor confíe en la CA local, monta
`certs/generated/ca-bundle.pem` o usa `extends: corp` (ver [proyectos.md](../proyectos.md)).

**Dashboards**: los oficiales *Keycloak troubleshooting* y *Keycloak capacity planning* (repositorio keycloak/keycloak-grafana-dashboard) se descargan con `make dashboards`, adaptados a este entorno (sin `namespace` de Kubernetes).

## Operación y problemas habituales
| Síntoma | Causa / solución |
|---|---|
| `Invalid parameter: redirect_uri` | Añade la URL a *Valid redirect URIs* del cliente |
| `PKIX path building failed` | Una CA no está en el bundle. Cópiala en `certs/corporate/`, ejecuta `make certs` y reinicia Keycloak |
| El token tiene un `iss` distinto del esperado | La aplicación usa `http://keycloak:8080`. Debe usar `https://auth.${DOMAIN}` |
| Cambios en `infra-realm.json` que no se aplican | El realm ya existe. Bórralo en la consola para que se vuelva a importar, o aplica el cambio a mano |
| Arranque lento (1-2 min) | Normal en el primer arranque (migraciones de BBDD) |

## Referencias
- Documentación del servidor: https://www.keycloak.org/guides#server
- Configuración tras un proxy: https://www.keycloak.org/server/reverseproxy
- Admin CLI: https://www.keycloak.org/docs/latest/server_admin/#admin-cli
