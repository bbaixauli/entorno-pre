#!/usr/bin/env bash
# Valida las reglas del ruler de Loki ejecutando cada expresión LogQL contra
# Loki (en marcha). Un fichero con errores impide que Loki cargue TODAS las
# reglas, así que conviene validarlas antes de guardarlas en
# config/loki/rules/fake/.
#
#   scripts/check-loki-rules.sh                     # todas
#   scripts/check-loki-rules.sh config/loki/rules/fake/project-miapp.yml
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$ROOT_DIR" || exit 1

files=("$@")
[[ ${#files[@]} -gt 0 ]] || files=(config/loki/rules/fake/*.yml)
compose ps --status running --services 2>/dev/null | grep -qx loki || die "Loki no está arrancado (make up)"
compose ps --status running --services 2>/dev/null | grep -qx prometheus || die "Prometheus no está arrancado (make up)"

# Extrae "fichero<TAB>expresión URL-codificada" (admite expr en línea y bloques | >)
exprs="$(python3 -I - "${files[@]}" <<'PY'
import re, sys, urllib.parse
for path in sys.argv[1:]:
    lines = open(path, encoding="utf-8").read().split("\n")
    if not any(re.match(r"^groups:", l) for l in lines):
        print(f"{path}\t", end="\n"); continue
    i = 0
    while i < len(lines):
        m = re.match(r"^(\s*)(?:-\s+)?expr:\s*(.*?)\s*$", lines[i])
        i += 1
        if not m:
            continue
        indent, value = len(m.group(1)), m.group(2)
        if value[:1] in ("|", ">"):
            block = []
            while i < len(lines) and (not lines[i].strip() or len(lines[i]) - len(lines[i].lstrip()) > indent):
                block.append(lines[i].strip()); i += 1
            value = " ".join(b for b in block if b)
        elif value[:1] == '"' and value[-1:] == '"':
            value = value[1:-1].replace('\\"', '"').replace("\\\\", "\\")
        elif value[:1] == "'" and value[-1:] == "'":
            value = value[1:-1].replace("''", "'")
        print(f"{path}\t{urllib.parse.quote(value, safe='')}")
PY
)" || die "No se pudieron leer las reglas"

failed=0 total=0
while IFS=$'\t' read -r file enc; do
  [[ -n "$file" ]] || continue
  if [[ -z "$enc" ]]; then
    warn "${file}: no empieza por 'groups:'"; failed=$((failed + 1)); continue
  fi
  total=$((total + 1))
  if ! compose exec -T prometheus wget -q -Y off -O /dev/null \
      "http://loki:3100/loki/api/v1/query?query=${enc}&limit=1" 2>/dev/null; then
    warn "${file}: expresión no válida: $(python3 -I -c 'import sys, urllib.parse as u; print(u.unquote(sys.argv[1]))' "$enc")"
    failed=$((failed + 1))
  fi
done <<<"$exprs"

[[ $failed -eq 0 ]] || die "${failed} problema(s) en las reglas de Loki (prueba la expresión en Grafana → Explore → Loki para ver el detalle)"
ok "Reglas de Loki válidas (${total} expresiones)"
