#!/usr/bin/env bash
# Instala o actualiza los avisos. Uso: ./install.sh [--uninstall]
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"

CLAUDE="$HOME/.claude"
SETTINGS="$CLAUDE/settings.json"
UNITS="$HOME/.config/systemd/user"
UNIT=claude-telegram.service

for c in jq curl setsid systemctl; do
  command -v "$c" >/dev/null || { echo "Falta la dependencia: $c" >&2; exit 1; }
done

# Quita los hooks propios (para no duplicarlos) y, si $1 = add, los vuelve a añadir
update_settings() {
  local new
  mkdir -p "$CLAUDE"
  [ -f "$SETTINGS" ] || (umask 077; echo '{}' >"$SETTINGS")
  new=$(jq --arg mode "$1" '
    {type: "command", command: "~/.claude/hooks/telegram-notify.sh hook", timeout: 10} as $h
    | def clean: map(.hooks |= map(select((.command // "") | contains("telegram-notify.sh") | not)))
                 | map(select(.hooks | length > 0));
    (if .hooks then .hooks |= (map_values(clean) | with_entries(select(.value | length > 0))) else . end)
    | if $mode == "add" then
        .hooks.Stop += [{hooks: [$h]}]
        | .hooks.Notification += [{matcher: "permission_prompt|agent_needs_input", hooks: [$h]}]
        | .hooks.PreToolUse += [{matcher: "AskUserQuestion|ExitPlanMode", hooks: [$h]}]
      elif .hooks == {} then del(.hooks) else . end' "$SETTINGS")
  if [ "$(jq -S . <<<"$new")" != "$(jq -S . "$SETTINGS")" ]; then
    cp -p "$SETTINGS" "$SETTINGS.bak-telegram-$(date +%Y%m%d%H%M%S)"
    printf '%s\n' "$new" >"$SETTINGS"
  fi
}

if [ "${1:-}" = "--uninstall" ]; then
  systemctl --user disable --now "$UNIT" 2>/dev/null || true
  update_settings remove
  rm -f "$CLAUDE/hooks/telegram-notify.sh" "$CLAUDE/skills/movil/SKILL.md" "$UNITS/$UNIT"
  rmdir "$CLAUDE/skills/movil" 2>/dev/null || true
  systemctl --user daemon-reload
  echo "Desinstalado. Se conserva ~/.config/claude-telegram, que contiene el token."
  exit 0
fi

mkdir -p "$CLAUDE/hooks" "$CLAUDE/skills/movil" "$UNITS"
install -m 755 hooks/telegram-notify.sh "$CLAUDE/hooks/telegram-notify.sh"
sed "s#__HOME__#$HOME#g" skills/movil/SKILL.md >"$CLAUDE/skills/movil/SKILL.md"
install -m 644 "systemd/$UNIT" "$UNITS/$UNIT"
update_settings add
systemctl --user daemon-reload

if [ -f "$HOME/.config/claude-telegram/config" ]; then
  systemctl --user enable "$UNIT"
  systemctl --user restart "$UNIT"
  echo "Actualizado."
else
  echo "Instalado. Ahora conecta tu bot: ~/.claude/hooks/telegram-notify.sh setup"
fi
