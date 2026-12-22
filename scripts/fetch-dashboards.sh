#!/usr/bin/env bash
# Descarga dashboards de grafana.com a config/grafana/dashboards/community/
# (no se versionan) y los adapta para provisioning: los inputs ${DS_*} se
# sustituyen por los uid fijos de los datasources (prometheus, loki).
# Usa el proxy corporativo de .env y el bundle de CAs del entorno.
#
#   make dashboards                       # lista por defecto (GRAFANA_COMMUNITY_DASHBOARDS)
#   scripts/fetch-dashboards.sh 1860 763  # IDs concretos
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

OUT_DIR="${ROOT_DIR}/config/grafana/dashboards/community"
BUNDLE="${ROOT_DIR}/certs/generated/ca-bundle.pem"
mkdir -p "$OUT_DIR"
[[ -f "$BUNDLE" ]] || die "Falta el bundle de CAs: ejecuta make certs"

ids=("$@")
if [[ ${#ids[@]} -eq 0 ]]; then
  read -r -a ids <<<"$(env_get GRAFANA_COMMUNITY_DASHBOARDS '1860 14282 9628 763')"
fi

export HTTPS_PROXY="${HTTPS_PROXY:-$(env_get HTTPS_PROXY)}"
export HTTP_PROXY="${HTTP_PROXY:-$(env_get HTTP_PROXY)}"
export https_proxy="$HTTPS_PROXY" http_proxy="$HTTP_PROXY"

python3 -I - "$OUT_DIR" "$BUNDLE" "${ids[@]}" <<'PY'
import json, re, ssl, sys, urllib.request

out_dir, bundle, ids = sys.argv[1], sys.argv[2], sys.argv[3:]
ctx = ssl.create_default_context(cafile=bundle)
opener = urllib.request.build_opener(
    urllib.request.ProxyHandler(),            # HTTP(S)_PROXY del entorno
    urllib.request.HTTPSHandler(context=ctx),
)
opener.addheaders = [("User-Agent", "entorno-pre-dashboards")]
UIDS = {"prometheus": "prometheus", "loki": "loki"}
failed = 0

for gid in ids:
    try:
        meta = json.load(opener.open(f"https://grafana.com/api/dashboards/{gid}", timeout=30))
        raw = opener.open(f"https://grafana.com/api/dashboards/{gid}/revisions/latest/download", timeout=60).read().decode()
    except Exception as e:  # noqa: BLE001
        print(f"  ✘ {gid}: {e}", file=sys.stderr)
        failed += 1
        continue
    dash = json.loads(raw)
    # ${DS_XXX} -> uid del datasource según su tipo
    for inp in dash.get("__inputs", []):
        if inp.get("type") == "datasource" and inp.get("pluginId") in UIDS:
            raw = raw.replace("${%s}" % inp["name"], UIDS[inp["pluginId"]])
    dash = json.loads(raw)
    dash.pop("__inputs", None)
    dash.pop("__requires", None)
    dash["id"] = None
    dash["uid"] = f"community-{gid}"
    name = re.sub(r"[^a-z0-9]+", "-", meta.get("name", str(gid)).lower()).strip("-")
    path = f"{out_dir}/{gid}-{name}.json"
    with open(path, "w") as f:
        json.dump(dash, f, indent=2)
    print(f"  ✔ {gid}: {meta.get('name')} (rev {meta.get('revision')})")

sys.exit(1 if failed else 0)
PY
ok "Dashboards en config/grafana/dashboards/community (Grafana los carga en ~1 min)"
