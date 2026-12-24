# Objetivos de scrape de los proyectos

`scripts/new-project.sh <proyecto>` crea aquí `project-<proyecto>.yml` (ignorado
por git) para los objetivos que Alloy no puede descubrir por labels: servicios
fuera de Docker o en otras máquinas. Prometheus los carga con
`scrape_config_files` (ver `docs/proyectos.md`).

Prometheus solo está en la red `infra-backend`: los contenedores de los
proyectos se publican con las labels `prometheus.io/*`, no aquí.
