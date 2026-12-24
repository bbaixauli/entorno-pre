# Reglas de alerta de Prometheus

Un fichero por área. Convenciones (ver `docs/servicios/prometheus.md`):

- Etiquetas: `severity` (`critical` | `warning` | `info`), `compose_project` y
  `service` (de la serie o fijas si la expresión agrega).
- Anotaciones: `summary` y `description` en español, `runbook_url` (guía del
  servicio) y `dashboard` (uid del dashboard de Grafana).
- Pruebas unitarias en `config/prometheus/tests/` (`make rules-check`).

Las reglas sobre logs están en `config/loki/rules/fake/` (ruler de Loki).
