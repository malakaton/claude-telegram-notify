#!/usr/bin/env bash
# Avisos al móvil por Telegram cuando Claude Code termina o espera respuesta.
# Uso: telegram-notify.sh setup|test|on|off|status|listen   (hook: lo llama settings.json)
# DRY_RUN=1 telegram-notify.sh hook < evento.json   imprime el aviso sin enviarlo.
set -uo pipefail
umask 077

SELF=$(readlink -f "$0")
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/claude-telegram"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/claude-telegram"
PENDING_DIR="${XDG_RUNTIME_DIR:-$STATE_DIR}/claude-telegram-pending"
CONF="$CONF_DIR/config"
DISABLED="$CONF_DIR/disabled"
LOG="$STATE_DIR/notify.log"
API="${TELEGRAM_API_BASE:-https://api.telegram.org}"
UNIT=claude-telegram.service
KEYBOARD='{"keyboard":[[{"text":"/on"},{"text":"/off"},{"text":"/estado"}]],"resize_keyboard":true,"is_persistent":true}'

BOT_TOKEN="" CHAT_ID="" INCLUDE_SUMMARY=1 IDLE_WAIT=60
# shellcheck disable=SC1090
[ -f "$CONF" ] && . "$CONF"

log() {
  local msg="$*"
  [ -n "$BOT_TOKEN" ] && msg="${msg//"$BOT_TOKEN"/<token>}"
  mkdir -p "$STATE_DIR"
  [ -f "$LOG" ] && [ "$(stat -c %s "$LOG")" -gt 200000 ] && mv -f "$LOG" "$LOG.1"
  printf '%s %s\n' "$(date '+%F %T')" "$msg" >>"$LOG"
}

# api <método> <timeout> [args de curl]. El token va por -K para que no aparezca en `ps`.
api() {
  local method=$1 max=$2 out; shift 2
  out=$(curl -sS -m "$max" -K <(printf 'url = "%s/bot%s/%s"\n' "$API" "$BOT_TOKEN" "$method") "$@" 2>&1)
  if ! jq -e '.ok == true' >/dev/null 2>&1 <<<"$out"; then
    log "ERROR $method: ${out:0:300}"
    return 1
  fi
  printf '%s' "$out"
}

send() { # texto por stdin
  api sendMessage 10 --retry 2 --retry-all-errors --data-urlencode "chat_id=$CHAT_ID" \
    --data-urlencode "reply_markup=$KEYBOARD" --data-urlencode text@- >/dev/null
}

set_on()  { rm -f "$DISABLED"; }
set_off() { mkdir -p "$CONF_DIR"; : >"$DISABLED"; }
status_text() {
  if [ -e "$DISABLED" ]; then echo "🔕 Avisos al móvil desactivados"; else echo "🔔 Avisos al móvil activados"; fi
}
switch() { # on|off|status -> aplica y describe
  case "$1" in on) set_on ;; off) set_off ;; esac
  status_text
}

build_message() { # JSON del hook -> texto; vacío si no hay nada que avisar
  jq -r --arg summary "$INCLUDE_SUMMARY" '
    def clip: if length > 1000 then .[:700] + "\n[…]\n" + .[-280:] else . end;
    def project: (.cwd // "") | split("/") | last // "" | if . == "" then "?" else . end;
    project as $p
    | (if .hook_event_name == "Stop" then
        { t: ("✅ Terminado · " + $p
              + (if ((.background_tasks // []) | length) > 0
                 then "\n⏳ Siguen tareas en segundo plano" else "" end)),
          b: (.last_assistant_message // "") }
      elif .hook_event_name == "PreToolUse" and .tool_name == "AskUserQuestion" then
        { t: ("❓ Pregunta pendiente · " + $p),
          b: ([.tool_input.questions[]?
               | (.question // "") + "\n"
                 + ([.options[]? | "  • " + (.label // "")] | join("\n"))] | join("\n\n")) }
      elif .hook_event_name == "PreToolUse" and .tool_name == "ExitPlanMode" then
        { t: ("📋 Plan pendiente de aprobación · " + $p), b: (.tool_input.plan // "") }
      elif .hook_event_name == "Notification" then
        { t: ("🔐 Necesita tu atención · " + $p), b: (.message // "") }
      else empty end)
    | .t + (if $summary == "1" and (.b | length) > 0 then "\n\n" + (.b | clip) else "" end)'
}

idle_ms() { # ms sin teclado ni ratón; vacío si no se puede leer
  gdbus call --session --dest org.cinnamon.Muffin.IdleMonitor \
    --object-path /org/cinnamon/Muffin/IdleMonitor/Core \
    --method org.cinnamon.Muffin.IdleMonitor.GetIdletime 2>/dev/null |
    sed -nE 's/^\(uint64 ([0-9]+),\)$/\1/p'
}

hook() {
  # Las sesiones `claude -p` (p. ej. el bot de PRs) no avisan
  case "${CLAUDE_CODE_ENTRYPOINT:-}" in sdk-*) return ;; esac
  local json event session msg pending id
  json=$(cat)
  if [ -n "${DRY_RUN:-}" ]; then build_message <<<"$json"; return; fi
  [ -n "$BOT_TOKEN" ] && [ -n "$CHAT_ID" ] && [ ! -e "$DISABLED" ] || return
  msg=$(build_message <<<"$json" 2>/dev/null)
  [ -n "$msg" ] || return
  event=$(jq -r '.hook_event_name' <<<"$json")
  session=$(jq -r '.session_id // "x"' <<<"$json" | tr -cd 'A-Za-z0-9_-')
  mkdir -p "$PENDING_DIR"
  # Restos de procesos interrumpidos
  find "$PENDING_DIR" -type f -mmin "+$((IDLE_WAIT / 60 + 2))" -delete 2>/dev/null
  pending="$PENDING_DIR/$session"
  [ "$event" = Notification ] && [ -e "$pending" ] && return
  id="$(date +%s%3N)-$$"
  { printf '%s\n' "$id"; printf '%s\n' "$msg"; } >"$pending.$$" && mv -f "$pending.$$" "$pending"
  setsid "$SELF" _worker "$session" "$id" </dev/null >/dev/null 2>&1 &
}

worker() { # espera; envía solo si sigue vigente, activado y sin actividad desde el evento
  local pending="$PENDING_DIR/$1" id=$2 idle elapsed msg
  sleep "$IDLE_WAIT"
  [ "$(head -n1 "$pending" 2>/dev/null)" = "$id" ] || return
  msg=$(tail -n +2 "$pending")
  rm -f "$pending"
  [ -e "$DISABLED" ] && return
  idle=$(idle_ms)
  elapsed=$(($(date +%s%3N) - ${id%%-*}))
  [ -n "$idle" ] && [ "$idle" -lt "$elapsed" ] && return
  send <<<"$msg"
}

listen() { # atiende /on, /off y /estado solo desde CHAT_ID; ignora todo lo demás
  [ -n "$BOT_TOKEN" ] && [ -n "$CHAT_ID" ] || { echo "Falta configurar: $SELF setup" >&2; exit 1; }
  local offset out id chat cmd
  mkdir -p "$STATE_DIR"
  while :; do
    offset=$(cat "$STATE_DIR/offset" 2>/dev/null || echo 0)
    if ! out=$(api getUpdates 65 -d timeout=50 -d "offset=$offset" --data-urlencode 'allowed_updates=["message"]'); then
      sleep 10; continue
    fi
    while IFS=$'\t' read -r id chat cmd; do
      [ -n "$id" ] || continue
      echo $((id + 1)) >"$STATE_DIR/offset"
      [ "$chat" = "$CHAT_ID" ] || continue
      case "$cmd" in
        /on) switch on | send ;;
        /off) switch off | send ;;
        /estado) switch status | send ;;
      esac
    done < <(jq -r '.result[] | [.update_id, (.message.chat.id // 0),
        ((.message.text // "-") | split("@")[0] | gsub("\\s+"; " "))] | @tsv' <<<"$out")
  done
}

setup() {
  local out chat="" name last="" ans i
  systemctl --user stop "$UNIT" 2>/dev/null
  read -rsp "Token de BotFather (no se mostrará): " BOT_TOKEN; echo
  [[ "$BOT_TOKEN" =~ ^[0-9]+:[A-Za-z0-9_-]{30,}$ ]] || { echo "El token no tiene el formato esperado."; exit 1; }
  out=$(api getMe 10) || { echo "Telegram rechaza el token o no hay red. Detalle: $LOG"; exit 1; }
  echo "Bot: @$(jq -r .result.username <<<"$out"). Envíale /start desde el móvil; espero hasta 2 minutos..."
  for ((i = 0; i < 12; i++)); do
    out=$(api getUpdates 20 -d timeout=10) || { sleep 5; continue; }
    IFS=$'\t' read -r last chat name < <(jq -r '[.result[] | select(.message.chat.type == "private")] | last // empty
      | [.update_id, .message.chat.id, ((.message.from.first_name // "") + " @" + (.message.from.username // "-"))] | @tsv' <<<"$out")
    [ -n "$chat" ] && break
  done
  [ -n "$chat" ] || { echo "No ha llegado ningún mensaje. Vuelve a intentarlo."; exit 1; }
  read -rp "Mensaje recibido de: $name. ¿Eres tú? [s/N] " ans
  [[ "$ans" =~ ^[sSyY] ]] || { echo "Cancelado."; exit 1; }
  CHAT_ID=$chat
  mkdir -p "$CONF_DIR" "$STATE_DIR"; chmod 700 "$CONF_DIR"
  printf 'BOT_TOKEN=%q\nCHAT_ID=%q\nINCLUDE_SUMMARY=%q\nIDLE_WAIT=%q\n' \
    "$BOT_TOKEN" "$CHAT_ID" "$INCLUDE_SUMMARY" "$IDLE_WAIT" >"$CONF"
  chmod 600 "$CONF"
  echo $((last + 1)) >"$STATE_DIR/offset"
  api setMyCommands 10 --data-urlencode 'commands=[{"command":"on","description":"Activar avisos"},{"command":"off","description":"Desactivar avisos"},{"command":"estado","description":"Ver estado"}]' >/dev/null
  systemctl --user daemon-reload
  systemctl --user enable --now "$UNIT" || echo "No se pudo arrancar $UNIT"
  echo "✅ Configurado. $(status_text)" | send && echo "Listo: revisa el móvil."
}

case "${1:-}" in
  hook) hook; exit 0 ;;
  _worker) worker "$2" "$3" ;;
  on|off|status) switch "$1" ;;
  movil) # para la skill /movil: tolera argumentos vacíos y nunca falla
    case "${2:-}" in
      on|off) switch "$2" ;;
      ""|estado|status) switch status ;;
      *) echo "Argumento no válido. Usa: on, off o estado. $(status_text)" ;;
    esac
    [ -f "$CONF" ] || echo "Falta configurar el bot: $SELF setup"
    exit 0 ;;
  test)
    [ -n "$BOT_TOKEN" ] || { echo "Falta configurar: $SELF setup"; exit 1; }
    if echo "🧪 Prueba de avisos. $(status_text)" | send; then echo "Enviado."; else echo "Error. Detalle: $LOG"; exit 1; fi ;;
  listen) listen ;;
  setup) setup ;;
  *) sed -n '2,4p' "$SELF"; exit 1 ;;
esac
