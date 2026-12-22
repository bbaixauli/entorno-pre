#!/usr/bin/env bash
# Inicialización de PostgreSQL (solo se ejecuta con el volumen de datos vacío).
#   - BBDD y usuario de Keycloak
#   - Usuario de monitorización para postgres-exporter (rol pg_monitor)
#   - pg_stat_statements
#   - Nadie salvo los propietarios puede conectarse a cada BBDD
set -euo pipefail

psql -v ON_ERROR_STOP=1 \
  --username "$POSTGRES_USER" --dbname postgres \
  -v kc_pass="$KEYCLOAK_DB_PASSWORD" \
  -v exporter_pass="$POSTGRES_EXPORTER_PASSWORD" <<'EOSQL'
-- Las BBDD nuevas no permiten conexiones de PUBLIC por defecto
REVOKE CONNECT, TEMPORARY ON DATABASE template1 FROM PUBLIC;
REVOKE CONNECT, TEMPORARY ON DATABASE postgres FROM PUBLIC;

-- Keycloak
CREATE ROLE keycloak LOGIN PASSWORD :'kc_pass';
CREATE DATABASE keycloak OWNER keycloak;
REVOKE ALL ON DATABASE keycloak FROM PUBLIC;

-- Monitorización
CREATE ROLE postgres_exporter LOGIN PASSWORD :'exporter_pass' IN ROLE pg_monitor;
GRANT CONNECT ON DATABASE postgres TO postgres_exporter;

CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
EOSQL

echo "infra: BBDD keycloak y usuario postgres_exporter creados"
