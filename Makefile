# =============================================================================
# Entorno PRE compartido - tareas habituales.   `make help` para ver la lista.
# =============================================================================
SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

COMPOSE := docker compose
# Servicio(s) opcional(es): make logs S=postgres
S ?=

.PHONY: help
help: ## Muestra esta ayuda
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z0-9_-]+:.*?## / {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

# --- Preparación --------------------------------------------------------------
.PHONY: init env certs
init: env certs ## Prepara .env y certificados (idempotente)

env: ## Crea .env o añade las variables nuevas de .env.example
	@scripts/init-env.sh

certs: ## Genera la CA local y el bundle de CAs (sistema + corporativas + local)
	@scripts/certs.sh

# --- Ciclo de vida -------------------------------------------------------------
.PHONY: up down restart ps logs pull config validate
up: init ## Arranca el entorno (o los servicios de S)
	$(COMPOSE) up -d --remove-orphans $(S)

down: ## Para el entorno (los datos se conservan)
	$(COMPOSE) down $(S)

restart: init ## Reinicia el entorno (o los servicios de S)
	$(COMPOSE) restart $(S)

ps: ## Estado de los servicios
	$(COMPOSE) ps --format 'table {{.Service}}\t{{.Status}}\t{{.Ports}}'

logs: ## Logs en vivo (todos o S)
	$(COMPOSE) logs -f --tail=100 $(S)

pull: ## Descarga las imágenes fijadas en .env
	$(COMPOSE) pull $(S)

config: init ## Muestra la configuración final de Compose
	$(COMPOSE) config

validate: init ## Valida la sintaxis de Compose
	@$(COMPOSE) config --quiet && echo "docker compose config: OK"

# --- Proyectos y copias de seguridad ----------------------------------------------
.PHONY: podman-check
podman-check: ## Comprueba que el host está listo para Podman rootless (docs/podman.md)
	@scripts/podman-check.sh

.PHONY: new-project remove-project backup
new-project: ## Alta de un proyecto (BBDD, Redis, S3, realm, reglas y avisos): make new-project NAME=miapp [ARGS="--alerts-email x@y"]
	@test -n "$(NAME)" || { echo "Uso: make new-project NAME=<proyecto> [ARGS=...]"; exit 1; }
	@scripts/new-project.sh $(NAME) $(ARGS)

remove-project: ## Retira la configuración de un proyecto (reglas, avisos, vhost) sin borrar datos
	@test -n "$(NAME)" || { echo "Uso: make remove-project NAME=<proyecto>"; exit 1; }
	@scripts/remove-project.sh $(NAME)

backup: ## Copia de seguridad en backups/<fecha>/
	@scripts/backup.sh

# --- Proxy HTTPS -----------------------------------------------------------------
# El hash de la basic auth solo existe en el proceso principal de Caddy: se
# recalcula para validar/recargar el Caddyfile.
CADDY_EXEC = $(COMPOSE) exec caddy sh -c 'ADMIN_BASIC_AUTH_HASH="$$(caddy hash-password --plaintext "$$ADMIN_BASIC_AUTH_PASSWORD")" caddy $(1) --config /etc/caddy/Caddyfile --adapter caddyfile'

.PHONY: trust-ca caddy-validate caddy-reload
trust-ca: certs ## Instrucciones para confiar en la CA local (navegador/sistema)
	@scripts/trust-ca.sh

caddy-validate: ## Valida el Caddyfile dentro del contenedor
	$(call CADDY_EXEC,validate)

caddy-reload: caddy-validate ## Recarga la configuración de Caddy sin cortes
	$(call CADDY_EXEC,reload)

# --- Supervisión -----------------------------------------------------------------
.PHONY: prom-check rules-check prom-reload am-check am-reload dashboards
prom-check: ## Valida la configuración y reglas de Prometheus (promtool)
	$(COMPOSE) exec prometheus promtool check config /etc/prometheus/prometheus.yml

rules-check: ## Valida las reglas de Prometheus (promtool, con pruebas unitarias) y de Loki (incluidas las de proyectos)
	$(COMPOSE) exec prometheus sh -c 'promtool check rules /etc/prometheus/rules/*.yml && promtool test rules /etc/prometheus/tests/*.yml'
	@scripts/check-loki-rules.sh

prom-reload: prom-check ## Recarga la configuración de Prometheus
	$(COMPOSE) exec prometheus wget -q -Y off -O /dev/null --post-data='' http://127.0.0.1:9090/-/reload && echo "Prometheus recargado"

am-check: ## Genera y valida la configuración de Alertmanager (amtool)
	$(COMPOSE) exec alertmanager sh /etc/alertmanager/entrypoint.sh render
	$(COMPOSE) exec alertmanager amtool check-config /tmp/alertmanager/alertmanager.yml

dashboards: certs ## Descarga dashboards de la comunidad: grafana.com o URLs (GRAFANA_COMMUNITY_DASHBOARDS)
	@scripts/fetch-dashboards.sh

# Los canales (ALERTS_* de .env) se leen al crear el contenedor: si cambias
# .env usa `make up S=alertmanager`. am-reload aplica cambios de la plantilla.
am-reload: am-check ## Regenera y recarga la configuración de Alertmanager
	$(COMPOSE) exec alertmanager wget -q -Y off -O /dev/null --post-data='' http://127.0.0.1:9093/-/reload && echo "Alertmanager recargado"
