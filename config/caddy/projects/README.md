# Vhosts de proyectos

Cada proyecto puede publicar sus servicios a través del proxy HTTPS del entorno
añadiendo aquí un fichero `<proyecto>.caddy`. El contenedor del proyecto debe
estar conectado a la red `infra-shared`.

```caddy
# config/caddy/projects/miapp.caddy
miapp.{$DOMAIN} {
	import common
	reverse_proxy miapp-web:8080
}

# API con autenticación básica del entorno
api.miapp.{$DOMAIN} {
	import common
	import admin_auth
	reverse_proxy miapp-api:3000
}
```

Aplica los cambios sin cortar el servicio:

```bash
make caddy-reload
```

Notas:

- `*.localhost` resuelve a 127.0.0.1 en el navegador, así que `https://miapp.pre.localhost` funciona sin tocar DNS.
- Dentro de los contenedores `*.localhost` resuelve al propio contenedor. Si un
  contenedor tiene que llamar a la URL pública de un proyecto (p. ej. callbacks
  OIDC), apúntala a la IP fija de Caddy en `infra-shared` (`CADDY_SHARED_IP`):

  ```yaml
  services:
    miapp-worker:
      extra_hosts:
        - "miapp.pre.localhost:172.30.250.10"
  ```

  Los subdominios de la propia infraestructura (`auth.`, `grafana.`, `s3.`...)
  ya resuelven a Caddy sin hacer nada.
