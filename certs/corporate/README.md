# CAs corporativas

Copia aquí los certificados raíz / intermedios de tu organización (proxy con
inspección TLS, CAs internas, registros privados...).

- Formato: PEM (`-----BEGIN CERTIFICATE-----`) o DER. Extensiones `.crt`, `.pem` o `.cer`.
- Un fichero puede contener varios certificados.
- Este directorio está en `.gitignore`: los certificados **no** se versionan.

Después ejecuta `make certs` (o `make up`, que lo hace automáticamente) para
regenerar `certs/generated/ca-bundle.pem`, que se monta en los contenedores.
Reinicia los servicios afectados (`make restart`) para que lo recarguen.
