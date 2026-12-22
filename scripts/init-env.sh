#!/usr/bin/env bash
# Crea .env a partir de .env.example o le añade las variables que falten.
# Los valores CHANGE_ME se sustituyen por contraseñas aleatorias.
# Nunca modifica variables que ya existan en .env.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

EXAMPLE="${ROOT_DIR}/.env.example"
[[ -f "$EXAMPLE" ]] || die "No existe $EXAMPLE"

created=false
if [[ ! -f "$ENV_FILE" ]]; then
  info "Creando .env a partir de .env.example"
  : >"$ENV_FILE"
  chmod 600 "$ENV_FILE"
  created=true
fi

added=0
pending_comments=""
while IFS= read -r line || [[ -n "$line" ]]; do
  # Comentarios y líneas en blanco: se copian solo al crear el fichero, o
  # antes de una variable nueva al completarlo.
  if [[ ! "$line" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
    if $created; then
      printf '%s\n' "$line" >>"$ENV_FILE"
    else
      [[ -z "$line" ]] && pending_comments="" || pending_comments+="${line}"$'\n'
    fi
    continue
  fi

  key="${line%%=*}"
  value="${line#*=}"
  if grep -qE "^${key}=" "$ENV_FILE"; then
    pending_comments=""
    continue
  fi

  [[ "$value" == "CHANGE_ME" ]] && value="$(random_secret 24)"

  if ! $created; then
    [[ $added -eq 0 ]] && printf '\n# --- Añadido por make env (%s) ---\n' "$(date +%F)" >>"$ENV_FILE"
    printf '%s' "$pending_comments" >>"$ENV_FILE"
    pending_comments=""
  fi
  printf '%s=%s\n' "$key" "$value" >>"$ENV_FILE"
  added=$((added + 1))
done <"$EXAMPLE"

if $created; then
  ok ".env creado ($added variables). Revisa DOMAIN y el proxy corporativo."
elif [[ $added -gt 0 ]]; then
  ok "Añadidas $added variables nuevas a .env"
else
  ok ".env al día"
fi
