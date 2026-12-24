#!/usr/bin/env bash
# Descarga dashboards de la comunidad a config/grafana/dashboards/community/
# (no se versionan) y los adapta para provisioning:
#   - los inputs ${DS_*} y las variables de tipo datasource se sustituyen por
#     los uid fijos de los datasources (prometheus, loki);
#   - la variable "namespace" de los dashboards pensados para Kubernetes pasa a
#     ser una constante vacía (aquí las series no tienen esa label);
#   - algunos ajustes de labels para dashboards concretos (ver PATCHES).
# Cada fuente puede ser un ID de grafana.com o la URL de un JSON.
# Usa el proxy corporativo de .env y el bundle de CAs del entorno.
#
#   make dashboards                         # lista por defecto (GRAFANA_COMMUNITY_DASHBOARDS)
#   scripts/fetch-dashboards.sh 1860 763    # IDs concretos
#   scripts/fetch-dashboards.sh https://raw.githubusercontent.com/org/repo/main/dash.json
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

OUT_DIR="${ROOT_DIR}/config/grafana/dashboards/community"
BUNDLE="${ROOT_DIR}/certs/generated/ca-bundle.pem"
DEFAULT_SOURCES="1860 14282 9628 763 22870 25751 \
https://raw.githubusercontent.com/keycloak/keycloak-grafana-dashboard/main/dashboards/keycloak-troubleshooting-dashboard.json \
https://raw.githubusercontent.com/keycloak/keycloak-grafana-dashboard/main/dashboards/keycloak-capacity-planning-dashboard.json"
mkdir -p "$OUT_DIR"
[[ -f "$BUNDLE" ]] || die "Falta el bundle de CAs: ejecuta make certs"

sources=("$@")
if [[ ${#sources[@]} -eq 0 ]]; then
  read -r -a sources <<<"$(env_get GRAFANA_COMMUNITY_DASHBOARDS "$DEFAULT_SOURCES")"
fi

export HTTPS_PROXY="${HTTPS_PROXY:-$(env_get HTTPS_PROXY)}"
export HTTP_PROXY="${HTTP_PROXY:-$(env_get HTTP_PROXY)}"
export https_proxy="$HTTPS_PROXY" http_proxy="$HTTP_PROXY"

python3 -I - "$OUT_DIR" "$BUNDLE" "${sources[@]}" <<'PY'
import json, re, ssl, sys, urllib.request

out_dir, bundle, sources = sys.argv[1], sys.argv[2], sys.argv[3:]
ctx = ssl.create_default_context(cafile=bundle)
opener = urllib.request.build_opener(
    urllib.request.ProxyHandler(),            # HTTP(S)_PROXY del entorno
    urllib.request.HTTPSHandler(context=ctx),
)
opener.addheaders = [("User-Agent", "entorno-pre-dashboards")]
UIDS = {"prometheus": "prometheus", "loki": "loki"}

# Ajustes de texto por fuente (subcadena de la fuente -> [(buscar, reemplazar)])
PATCHES = {
    # RustFS envía por OTLP: el job es "infra/rustfs"; se filtra por service
    "25751": [('job=\\"rustfs\\"', 'service=\\"rustfs\\"')],
    # El job de Keycloak aquí es "keycloak"
    "keycloak-grafana-dashboard": [("|keycloak-service\\\"", "|keycloak-service|keycloak\\\"")],
}


def slug(text):
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")


def fetch(source):
    """Devuelve (texto JSON, nombre, uid por defecto, descripción)."""
    if re.fullmatch(r"\d+", source):
        meta = json.load(opener.open(f"https://grafana.com/api/dashboards/{source}", timeout=30))
        raw = opener.open(f"https://grafana.com/api/dashboards/{source}/revisions/latest/download",
                          timeout=60).read().decode()
        name = meta.get("name", source)
        return raw, f"{source}-{slug(name)}", f"community-{source}", f"{name} (rev {meta.get('revision')})"
    if source.startswith(("https://", "http://")):
        raw = opener.open(source, timeout=60).read().decode()
        name = json.loads(raw).get("title") or source.rsplit("/", 1)[-1]
        return raw, slug(name), None, f"{name} ({source})"
    raise ValueError("ni ID de grafana.com ni URL")


failed = 0
for source in sources:
    try:
        raw, filename, default_uid, desc = fetch(source)
    except Exception as e:  # noqa: BLE001
        print(f"  ✘ {source}: {e}", file=sys.stderr)
        failed += 1
        continue
    dash = json.loads(raw)
    # ${DS_XXX} -> uid del datasource según su tipo
    for inp in dash.get("__inputs", []):
        if inp.get("type") == "datasource" and inp.get("pluginId") in UIDS:
            raw = raw.replace("${%s}" % inp["name"], UIDS[inp["pluginId"]])
    for key, patches in PATCHES.items():
        if key in source:
            for old, new in patches:
                raw = raw.replace(old, new)
    dash = json.loads(raw)
    for var in dash.get("templating", {}).get("list", []):
        if var.get("type") == "datasource" and var.get("query") in UIDS:
            var["current"] = {"text": UIDS[var["query"]], "value": UIDS[var["query"]]}
        elif var.get("name") == "namespace" and var.get("type") == "query":
            var.clear()
            var.update({"name": "namespace", "type": "constant", "query": "", "hide": 2})
    dash.pop("__inputs", None)
    dash.pop("__requires", None)
    dash.pop("__elements", None)
    dash["id"] = None
    dash["uid"] = (dash.get("uid") if default_uid is None else None) or default_uid or f"community-{filename}"[:40]
    with open(f"{out_dir}/{filename}.json", "w") as f:
        json.dump(dash, f, indent=2)
    print(f"  ✔ {desc}")

sys.exit(1 if failed else 0)
PY
ok "Dashboards en config/grafana/dashboards/community (Grafana los carga en ~1 min)"
