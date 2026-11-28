#!/usr/bin/env bash
#
# pulse: check de verificación (SSD-745, modelado sobre ops/verify.sh de Maestro).
# Imprime PASS o FAIL en la última línea y sale con 0 o 1. Corre desde la raíz del repo.
# No usa red ni llaves: nada aquí lee un .env ni un archivo de credenciales.
#
#   bash ops/verify.sh
#     1 · archivos sensibles: ningún .env, llave o archivo de credenciales en lo que git versionaría
#     2 · barrido anti-secretos: patrones de tokens conocidos (solo imprime archivo y patrón)
#     3 · JSON y TOML: todo *.json (y .firebaserc) parsea; tsconfig y similares se leen como JSONC;
#         todo *.toml parsea con tomllib
#     4 · Python: compile() de todo *.py, sin escribir __pycache__
#     5 · JavaScript: node --check de todo *.js, *.mjs y *.cjs
#     6 · shell: bash -n de todo *.sh
#     7 · tests: node server/scores.selftest.js (cuentas hechas a mano, sin dependencias)
#     8 · AGENTS.md: si existe, 40 líneas o menos
#
# Los archivos salen de `git ls-files -co --exclude-standard`: lo ignorado no se abre.
# Los enlaces simbólicos no se siguen (salvo AGENTS.md para contar líneas).
#
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || { echo "no pude entrar a la raíz"; echo "FAIL"; exit 1; }

fail=0
step() { printf '\n== %s\n' "$*"; }
ok()   { printf '  ok    %s\n' "$*"; }
bad()  { printf '  FALLA %s\n' "$*"; fail=1; }

# run "<nombre>" <comando...>: corre el comando y muestra la cola de la salida si falla
run() {
  local name="$1"; shift
  local out rc=0
  out=$("$@" 2>&1) || rc=$?
  if [ "$rc" -eq 0 ]; then
    ok "$name"
    printf '%s\n' "$out" | grep -E '^([0-9]+ (json|toml|py|js|sh) ok|ok:|[0-9]+ passed|Ran [0-9]+ tests|OK)' | sed 's/^/        /' || true
  else
    bad "$name (rc=$rc)"
    printf '%s\n' "$out" | tail -40
  fi
}

# Sin las variables GIT_* heredadas, git ls-files lista este repo y no otro.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_NAMESPACE GIT_COMMON_DIR GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_SSH_COMMAND GIT_EXTERNAL_DIFF

GIT_OK=1
git ls-files -co --exclude-standard >/dev/null 2>&1 || GIT_OK=0
ARCHIVOS=(); ENLACES=()
while IFS= read -r -d '' f; do
  if [ -L "$f" ]; then ENLACES+=("$f")
  elif [ -f "$f" ]; then ARCHIVOS+=("$f")
  fi
done < <(git ls-files -co --exclude-standard -z 2>/dev/null)

# por_ext <ext...>: imprime los archivos con esas extensiones, separados por NUL, con ./ delante
por_ext() {
  local f e
  for f in "${ARCHIVOS[@]}"; do
    for e in "$@"; do
      case "$f" in *."$e") printf './%s\0' "$f"; break ;; esac
    done
  done
}
JSONS=(); while IFS= read -r -d '' f; do JSONS+=("$f"); done < <(por_ext json jsonc)
for f in "${ARCHIVOS[@]}"; do case "$f" in .firebaserc|*/.firebaserc) JSONS+=("./$f") ;; esac; done
TOMLS=(); while IFS= read -r -d '' f; do TOMLS+=("$f"); done < <(por_ext toml)
PYS=();   while IFS= read -r -d '' f; do PYS+=("$f"); done < <(por_ext py)
JSS=();   while IFS= read -r -d '' f; do JSS+=("$f"); done < <(por_ext js mjs cjs)
SHS=();   while IFS= read -r -d '' f; do SHS+=("$f"); done < <(por_ext sh)

step "1 · archivos sensibles (${#ARCHIVOS[@]} archivos, ${#ENLACES[@]} enlaces)"
if [ "$GIT_OK" -eq 0 ]; then bad "git ls-files falló"; fi
sensibles=0
for f in "${ARCHIVOS[@]}" "${ENLACES[@]}"; do
  b="${f##*/}"
  case "$b" in
    .env.example|.env.sample|.env.template|.env.dist|.env.*.example) continue ;;
    .env|.env.*|*.pem|*.key|*.p12|*.pfx|*.jks|*.keystore|id_rsa|id_dsa|id_ecdsa|id_ed25519|\
    credentials.json|client_secret*.json|*service-account*.json|*serviceAccount*.json|*firebase-adminsdk*.json)
      bad "archivo sensible versionado: $f"; sensibles=$((sensibles + 1)) ;;
  esac
done
if [ "$sensibles" -eq 0 ] && [ "$GIT_OK" -eq 1 ]; then ok "ningún .env, llave ni credencial"; fi

step "2 · barrido anti-secretos"
# Cada patrón lleva una clase de caracteres para que este script no se encuentre a sí mismo.
PATRONES=(
  'tske[y]-[A-Za-z0-9]{10,}'
  'lin_ap[i]_[A-Za-z0-9]{20,}'
  'sk-an[t]-[A-Za-z0-9_-]{20,}'
  'sk-pro[j]-[A-Za-z0-9_-]{20,}'
  'gh[p]_[A-Za-z0-9]{20,}'
  'gh[osur]_[A-Za-z0-9]{20,}'
  'github_pa[t]_'
  'AKIA[0-9A-Z]{16}'
  'AIza[0-9A-Za-z_-]{20,}'
  'xox[abp]-[A-Za-z0-9-]{10,}'
  '(^|[^A-Za-z0-9+/])EAA[A-Za-z0-9]{20,}'
  'BEGIN .*PRIVAT[E] KEY'
)
BARRER=("${ARCHIVOS[@]}")
hallazgos=0
if [ "${#BARRER[@]}" -gt 0 ]; then
  for p in "${PATRONES[@]}"; do
    # -l: solo el nombre, nunca la línea. -I: salta binarios. rc >= 2: error de lectura (FALLA).
    rc=0
    salida=$(grep -IlE -e "$p" -- "${BARRER[@]}" 2>/dev/null) || rc=$?
    if [ "$rc" -ge 2 ]; then bad "grep no pudo leer (patrón $p, rc=$rc)"; fi
    if [ -n "$salida" ]; then
      while IFS= read -r f; do
        # La apiKey del cliente web de Firebase es pública por diseño (la protegen las reglas),
        # así que AIza en el archivo de config de Firebase del front no cuenta.
        if [ "$p" = 'AIza[0-9A-Za-z_-]{20,}' ]; then
          case "${f##*/}" in *[Ff]irebase[-_]config*|*[Ff]irebase[Cc]onfig*) printf '  info  apiKey web de Firebase (pública) en %s\n' "$f"; continue ;; esac
        fi
        bad "posible secreto en $f (patrón $p)"; hallazgos=$((hallazgos + 1))
      done <<<"$salida"
    fi
  done
  if [ "$hallazgos" -eq 0 ]; then ok "sin patrones de secretos en ${#BARRER[@]} archivos"; fi
else
  ok "no hay archivos para barrer"
fi

step "3 · JSON y TOML"
if [ "${#JSONS[@]}" -gt 0 ]; then
  run "json (${#JSONS[@]} archivos)" python3 -I -c '
import json, os, re, sys
# tsconfig, jsconfig, .oxlintrc y *.jsonc admiten comentarios y comas finales (JSONC).
JSONC = re.compile(r"^(tsconfig.*|jsconfig.*|\.oxlintrc|.*\.jsonc|devcontainer|settings|extensions|launch|tasks)(\.json)?$")
def sin_comentarios(t):
    out, i, n, cad = [], 0, len(t), False
    while i < n:
        c = t[i]
        if cad:
            out.append(c)
            if c == "\\" and i + 1 < n: out.append(t[i + 1]); i += 2; continue
            if c == "\"": cad = False
            i += 1; continue
        if c == "\"": cad = True; out.append(c); i += 1; continue
        if t.startswith("//", i):
            j = t.find("\n", i); i = n if j < 0 else j; continue
        if t.startswith("/*", i):
            j = t.find("*/", i + 2); i = n if j < 0 else j + 2; continue
        out.append(c); i += 1
    return re.sub(r",(\s*[}\]])", r"\1", "".join(out))
errores = 0
for p in sys.argv[1:]:
    with open(p, encoding="utf-8-sig") as fh: t = fh.read()
    try:
        json.loads(t); continue
    except ValueError as e:
        primero = e
    if JSONC.match(os.path.basename(p)):
        try:
            json.loads(sin_comentarios(t)); continue
        except ValueError as e:
            primero = e
    print("  %s: %s" % (p, primero)); errores += 1
if errores: sys.exit(1)
print("%d json ok" % (len(sys.argv) - 1))' "${JSONS[@]}"
else
  ok "no hay *.json, se salta"
fi
if [ "${#TOMLS[@]}" -gt 0 ]; then
  run "toml (${#TOMLS[@]} archivos)" python3 -I -c '
import sys, tomllib
for p in sys.argv[1:]:
    with open(p, "rb") as fh: tomllib.load(fh)
print("%d toml ok" % (len(sys.argv) - 1))' "${TOMLS[@]}"
else
  ok "no hay *.toml, se salta"
fi

step "4 · Python"
if [ "${#PYS[@]}" -gt 0 ]; then
  # compile() revisa la sintaxis igual que py_compile, pero no escribe __pycache__ en el árbol.
  run "compilación (${#PYS[@]} archivos)" python3 -I -c '
import sys
errores = 0
for p in sys.argv[1:]:
    try:
        with open(p, "rb") as fh: compile(fh.read(), p, "exec", dont_inherit=True)
    except (SyntaxError, ValueError) as e:
        print("  %s: %s" % (p, e)); errores += 1
if errores: sys.exit(1)
print("%d py ok" % (len(sys.argv) - 1))' "${PYS[@]}"
else
  ok "no hay *.py, se salta"
fi

step "5 · JavaScript"
if [ "${#JSS[@]}" -gt 0 ]; then
  if command -v node >/dev/null 2>&1; then
    malos=0
    for f in "${JSS[@]}"; do
      out=$(node --check "$f" 2>&1) || { bad "node --check $f"; printf '%s\n' "$out" | head -8; malos=$((malos + 1)); }
    done
    if [ "$malos" -eq 0 ]; then ok "node --check (${#JSS[@]} archivos)"; fi
  else
    bad "hay ${#JSS[@]} archivos JS y no hay node"
  fi
else
  ok "no hay *.js, *.mjs ni *.cjs, se salta"
fi

step "6 · shell"
if [ "${#SHS[@]}" -gt 0 ]; then
  malos=0
  for f in "${SHS[@]}"; do
    out=$(bash -n "$f" 2>&1) || { bad "bash -n $f"; printf '%s\n' "$out" | head -8; malos=$((malos + 1)); }
  done
  if [ "$malos" -eq 0 ]; then ok "bash -n (${#SHS[@]} archivos)"; fi
else
  ok "no hay *.sh, se salta"
fi

step "7 · tests (selftest de puntajes)"
if [ -f server/scores.selftest.js ]; then
  run "node server/scores.selftest.js" node server/scores.selftest.js
else
  bad "falta server/scores.selftest.js"
fi

step "8 · AGENTS.md"
if [ -e AGENTS.md ]; then
  # Si es un enlace, se cuentan las líneas del archivo al que apunta.
  lineas=$(wc -l <AGENTS.md)
  if [ "$lineas" -le 40 ]; then ok "AGENTS.md tiene $lineas líneas (tope 40)"; else bad "AGENTS.md tiene $lineas líneas, el tope es 40"; fi
else
  ok "no hay AGENTS.md, se salta"
fi

echo
if [ "$fail" -eq 0 ]; then echo "PASS"; exit 0; else echo "FAIL"; exit 1; fi
