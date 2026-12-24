# Podman rootless

El entorno arranca también con **Podman rootless**. Se usa el mismo `docker
compose` (v2) contra la API compatible de Podman: no hace falta el daemon de
Docker. La CI lo prueba en cada PR (job *Podman rootless*).

> `podman-compose` **no sirve**: no soporta bien `include` ni `extends` entre
> ficheros, que el entorno usa en todos los servicios.

## Diferencias con Docker

| Aspecto | Docker | Podman rootless |
|---|---|---|
| Métricas por contenedor (cAdvisor) | ✔ | **No**: cAdvisor necesita `privileged`, `/dev/kmsg` y el almacenamiento de Docker. Sin ellas, los paneles de CPU y memoria por servicio del dashboard *Resumen* quedan vacíos y no saltan `ContainerRestarting`, `ContainerOomKilled`, `ContainerMemoryNearLimit` ni `ContainerDisappeared` |
| Métricas del host (node-exporter) | ✔ | ✔ sin `pid: host` ni propagación `rslave`: CPU, memoria, disco y red siguen siendo los del host |
| Logs, sondas, alertas, resto de métricas | ✔ | ✔ igual (Alloy lee la API de Podman a través de socket-proxy) |
| Puertos 80/443 | ✔ | requiere un `sysctl` (ver abajo) |
| Healthchecks y `up --wait` | ✔ | requieren la sesión systemd del usuario |

El resto es igual: subredes fijas, IP fija y alias de Caddy (netavark), límites
de memoria (cgroups v2), volúmenes y `make` / scripts.

Los ajustes están en [`compose/podman.yml`](../compose/podman.yml), un fichero
de *override* que se activa con `COMPOSE_FILE`. Quien usa Docker no tiene que
cambiar nada.

## Requisitos

- Podman 4.9 o posterior (recomendado 5.x) en modo rootless, con netavark y
  aardvark-dns (DNS entre contenedores).
- El CLI `docker` y el plugin `docker compose` v2, sin el daemon (paquetes
  `docker-cli` y `docker-compose`, o equivalentes de tu distribución).
- cgroups v2 con el controlador `memory` delegado al usuario.
- Sesión systemd de usuario (inicio de sesión normal; no `su` ni `sudo -u`).

`make podman-check` comprueba todo lo anterior y dice cómo corregir lo que
falte. No cambia nada en el sistema.

## Puesta en marcha

1. **Socket de la API de Podman** para tu usuario:
   ```bash
   systemctl --user enable --now podman.socket
   ls /run/user/$(id -u)/podman/podman.sock
   ```
2. **El CLI docker contra Podman**, con un contexto (lo usan `make`, los scripts
   y las pruebas):
   ```bash
   docker context create podman --docker host=unix:///run/user/$(id -u)/podman/podman.sock
   docker context use podman
   docker version        # Server: Podman Engine
   ```
3. **Puertos 80 y 443** sin privilegios:
   ```bash
   echo 'net.ipv4.ip_unprivileged_port_start=80' | sudo tee /etc/sysctl.d/90-unprivileged-ports.conf
   sudo sysctl --system
   ```
   La alternativa es `HTTP_PORT=8080` y `HTTPS_PORT=8443` en `.env`, pero
   entonces todas las URLs públicas llevan el puerto (Keycloak, redirecciones
   OIDC de Grafana, enlaces de las alertas...) y hay que ajustarlas.
4. **Límites de memoria**, si `make podman-check` dice que el controlador
   `memory` no está delegado:
   ```bash
   sudo mkdir -p /etc/systemd/system/user@.service.d
   printf '[Service]\nDelegate=cpu cpuset io memory pids\n' | sudo tee /etc/systemd/system/user@.service.d/delegate.conf
   sudo systemctl daemon-reload     # y vuelve a iniciar sesión
   ```
5. **Que los contenedores sigan al cerrar sesión** (opcional, recomendado):
   ```bash
   sudo loginctl enable-linger $USER
   ```
6. **`.env`**: `make init` y después ajusta:
   ```dotenv
   COMPOSE_FILE=docker-compose.yml:compose/podman.yml
   DOCKER_SOCKET=/run/user/1000/podman/podman.sock    # tu uid: id -u
   ```
   Si otros contenedores ya usan los puertos 5432, 6379 o 3310 del host,
   cambia `POSTGRES_HOST_PORT`, `REDIS_HOST_PORT` o `CLAMAV_HOST_PORT`.
7. Comprueba y arranca:
   ```bash
   make podman-check
   make up
   make ps
   ```

## Convivencia con otros proyectos de Podman

El entorno crea contenedores, volúmenes y redes con el prefijo
`COMPOSE_PROJECT_NAME` (`infra-` por defecto) y las redes `infra-shared` e
`infra-backend` con subredes fijas (`INFRA_SHARED_SUBNET`,
`INFRA_BACKEND_SUBNET`). No toca los contenedores de otros proyectos, pero sí
compite con ellos por los puertos del host: `make podman-check` avisa de los
que estén ocupados.

Los proyectos que quieran usar el entorno se conectan igual que con Docker
(red externa `infra-shared`, ver [proyectos.md](proyectos.md)), arrancados con
el mismo `docker compose` contra Podman. Un proyecto arrancado con
`podman-compose` o `podman run` también puede unirse a la red con
`--network infra-shared`, pero sus logs solo llevan `compose_project` si tiene
la label `com.docker.compose.project`.

## Operación y problemas habituales

| Síntoma | Causa / solución |
|---|---|
| `rootlessport cannot expose privileged port 80` | Falta el `sysctl` del paso 3 |
| `up --wait` no termina y los servicios siguen en `starting` | Los healthchecks no se ejecutan: no hay sesión systemd de usuario. Entra con un inicio de sesión normal o `machinectl shell $USER@` |
| `the requested cgroup controller memory is not available` | El controlador `memory` no está delegado (paso 4) |
| Los contenedores se paran al cerrar sesión | Activa linger (paso 5) |
| Alloy, Dozzle o Homepage no ven contenedores | `DOCKER_SOCKET` no apunta al socket de Podman, o `podman.socket` no está activo |
| `docker compose` usa el daemon de Docker en lugar de Podman | Contexto incorrecto: `docker context use podman` (o `DOCKER_HOST=unix:///run/user/$(id -u)/podman/podman.sock`) |
| Los contenedores no se resuelven por nombre entre sí | Falta aardvark-dns (con el backend CNI no hay DNS): instala netavark y aardvark-dns y ejecuta `podman system reset` (borra contenedores e imágenes de Podman) |
| Paneles de CPU y memoria por servicio vacíos | Es lo esperado sin cAdvisor (ver [Diferencias](#diferencias-con-docker)) |

## Referencias
- API compatible con Docker: https://docs.podman.io/en/latest/markdown/podman-system-service.1.html
- Rootless: https://github.com/containers/podman/blob/main/docs/tutorials/rootless_tutorial.md
- Overrides de Compose (`!reset`, `!override`): https://docs.docker.com/reference/compose-file/merge/
