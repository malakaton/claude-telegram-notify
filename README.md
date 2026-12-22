# claude-telegram-notify

Aviso al móvil por Telegram cuando Claude Code termina, hace una pregunta, presenta un plan o pide permiso.

Solo envía avisos: desde Telegram no se puede responder al agente ni ejecutar nada en el equipo.

## Requisitos

Linux con systemd, `bash`, `jq`, `curl` y Claude Code. La detección de actividad usa `gdbus` y solo funciona en Cinnamon; en otros escritorios se envían todos los avisos.

## Instalación

1. En Telegram, crea un bot con `@BotFather` (`/newbot`) y copia el token.
2. Ejecuta `./install.sh`.
3. Ejecuta `~/.claude/hooks/telegram-notify.sh setup`, pega el token y envía `/start` a tu bot.

Cada persona necesita su propio bot. Para actualizar, vuelve a ejecutar `./install.sh`. Para quitarlo, `./install.sh --uninstall`.

## Uso

| Dónde | Comandos |
|---|---|
| Telegram | `/on`, `/off`, `/estado` |
| Claude Code | `/movil on`, `/movil off`, `/movil estado` |
| Terminal | `telegram-notify.sh on`, `off`, `status`, `test` |

- Espera 60 segundos y no avisa si ha habido teclado o ratón en ese tiempo.
- Las sesiones `claude -p` no generan avisos.

## Configuración

`~/.config/claude-telegram/config`, creado por `setup`. **Contiene el token: no lo subas a git.**

- `INCLUDE_SUMMARY`: `1` incluye un extracto de hasta unos 1.000 caracteres, que pasa por los servidores de Telegram; `0` envía solo proyecto y estado.
- `IDLE_WAIT`: segundos de espera antes de enviar.

Los errores se registran en `~/.local/state/claude-telegram/notify.log`.
