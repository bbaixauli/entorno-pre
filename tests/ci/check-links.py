#!/usr/bin/env python3
"""Comprueba los enlaces internos de la documentación.

- Markdown (*.md): enlaces relativos [texto](ruta#ancla) a ficheros del
  repositorio y anclas de títulos (algoritmo de GitHub).
- Reglas y plantillas (config/**/*.yml|*.tmpl, scripts/*.sh): URLs
  https://github.com/<repo>/blob/main/<ruta>#<ancla> (runbooks), que deben
  apuntar a un fichero y un título existentes en el repositorio.

Uso: tests/ci/check-links.py [raíz]   (sale con 1 si hay enlaces rotos)
"""
import pathlib
import re
import sys
import urllib.parse

ROOT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
REPO_URL = re.compile(r"https://github\.com/bbaixauli/entorno-pre/blob/main/([^\s\"')#]+)(?:#([^\s\"')]+))?")
MD_LINK = re.compile(r"(?<!!)\[[^\]]*\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
SKIP_DIRS = {".git", "node_modules", "backups", "projects"}


def files(patterns):
    for pattern in patterns:
        for p in ROOT.glob(pattern):
            if p.is_file() and not SKIP_DIRS.intersection(p.relative_to(ROOT).parts):
                yield p


def slug(title):
    """Ancla de un título según GitHub (minúsculas, sin puntuación, espacios -> -)."""
    title = re.sub(r"<[^>]+>", "", title)                     # etiquetas HTML
    title = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", title)    # enlaces -> texto
    title = title.strip().lower()
    title = re.sub(r"[^\w\- ]", "", title)                    # \w incluye letras con tilde
    return title.replace(" ", "-")


_anchors = {}


def anchors(path):
    if path not in _anchors:
        found, seen, fence = set(), {}, False
        for line in path.read_text(encoding="utf-8").splitlines():
            if re.match(r"^\s*(```|~~~)", line):
                fence = not fence
                continue
            m = None if fence else re.match(r"^#{1,6}\s+(.*?)\s*#*\s*$", line)
            if m:
                s = slug(m.group(1))
                n = seen.get(s, 0)
                found.add(s if n == 0 else f"{s}-{n}")
                seen[s] = n + 1
        _anchors[path] = found
    return _anchors[path]


errors = []


def check(source, line_no, target_path, anchor):
    target = target_path.resolve()
    where = f"{source.relative_to(ROOT)}:{line_no}"
    try:
        target.relative_to(ROOT)
    except ValueError:
        errors.append(f"{where}: fuera del repositorio: {target_path}"); return
    if not target.exists():
        errors.append(f"{where}: no existe {target.relative_to(ROOT)}"); return
    if anchor:
        anchor = urllib.parse.unquote(anchor).lower()
        if target.is_dir() or target.suffix != ".md":
            if not re.fullmatch(r"L\d+(-L\d+)?", anchor, re.I):
                errors.append(f"{where}: ancla #{anchor} en un fichero que no es Markdown")
            return
        if anchor not in anchors(target):
            errors.append(f"{where}: no existe el ancla #{anchor} en {target.relative_to(ROOT)}")


# Markdown
for md in files(["*.md", "**/*.md"]):
    fence = False
    for n, line in enumerate(md.read_text(encoding="utf-8").splitlines(), 1):
        if re.match(r"^\s*(```|~~~)", line):
            fence = not fence
            continue
        if fence:
            continue
        line = re.sub(r"`[^`]*`", "", line)                      # código en línea
        for m in MD_LINK.finditer(line):
            url = m.group(1).strip("<>")
            if re.match(r"^[a-z][a-z0-9+.-]*:", url, re.I):       # http:, https:, mailto:...
                r = REPO_URL.match(url)
                if r:
                    check(md, n, ROOT / r.group(1), r.group(2))
                continue
            path, _, anchor = url.partition("#")
            target = md if not path else md.parent / urllib.parse.unquote(path)
            check(md, n, target, anchor)
        for r in REPO_URL.finditer(line):
            if f"]({r.group(0)}" not in line:                   # URLs sueltas
                check(md, n, ROOT / r.group(1), r.group(2))

# URLs al repositorio en reglas, plantillas y scripts (runbooks)
for f in files(["config/**/*.yml", "config/**/*.tmpl", "config/**/*.json", "scripts/*.sh"]):
    for n, line in enumerate(f.read_text(encoding="utf-8").splitlines(), 1):
        for r in REPO_URL.finditer(line):
            check(f, n, ROOT / r.group(1), r.group(2))

for e in errors:
    print(f"  ✘ {e}")
print(f"{len(errors)} enlace(s) roto(s)" if errors else "Enlaces internos correctos")
sys.exit(1 if errors else 0)
