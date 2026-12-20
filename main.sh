#!/usr/bin/env bash
# Ubuntu Manager: only menu, module orchestration, and interface.
# Requires Bash 4+; no sudo and no system configuration changes here.
set -u

if ! PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"; then
  printf '[ОШИБКА] Не удалось определить каталог main.sh\n' >&2
  exit 1
fi

# Registry: add one register_module line for each future menu item.
MODULE_IDS=()
MODULE_NAMES=()
MODULE_PATHS=()
register_module() {
  local id="$1" name="$2" rel="$3" prev
  [[ "$id" =~ ^[1-9][0-9]*$ && -n "$name" ]] || return 1
  # Paths must be fixed, project-relative, and contain no traversal.
  [[ "$rel" =~ ^[a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+\.sh$ && "$rel" != *'..'* ]] || return 1
  for prev in "${MODULE_IDS[@]}"; do
    [[ "$prev" != "$id" ]] || return 1
  done
  MODULE_IDS+=("$id")
  MODULE_NAMES+=("$name")
  MODULE_PATHS+=("$rel")
}

register_module '1' 'Настройка подключения по SSH' '01_SSH/ssh_setup.sh' || {
  printf '[ОШИБКА] Неверная регистрация модуля SSH\n' >&2
  exit 1
}

USE_COLOR=0
if [[ -n "${NO_COLOR:-}" ]]; then
  USE_COLOR=0
elif [[ -n "${FORCE_COLOR:-}" ]]; then
  USE_COLOR=1
elif [[ -t 1 && "${TERM:-}" != dumb ]]; then
  USE_COLOR=1
fi
GREEN='' YELLOW='' RED='' CYAN='' RESET=''
if (( USE_COLOR )); then
  GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RED=$'\033[31m'
  CYAN=$'\033[36m'; RESET=$'\033[0m'
fi

msg() {
  local kind="$1" text="$2" color='' label=''
  case "$kind" in
    ok) color="$GREEN"; label='[OK]' ;;
    warn) color="$YELLOW"; label='[ВНИМАНИЕ]' ;;
    error) color="$RED"; label='[ОШИБКА]' ;;
    *) printf '[ОШИБКА] Неизвестный тип сообщения\n' >&2; return 1 ;;
  esac
  printf '%s%s%s %s\n' "$color" "$label" "$RESET" "$text"
}

# Optional activity log: plain text, no secret input and no ANSI codes.
LOG_FILE="${XDG_STATE_HOME:-${HOME:-/tmp}/.local/state}/ubuntu-manager/menu.log"
LOG_READY=0
init_log() {
  local log_dir
  log_dir="$(dirname -- "$LOG_FILE")"
  if mkdir -p -- "$log_dir" 2>/dev/null && touch -- "$LOG_FILE" 2>/dev/null; then
    LOG_READY=1
  else
    msg warn 'Журнал недоступен. Работа без журналирования.' >&2
  fi
}
log_event() {
  (( LOG_READY )) || return 0
  printf '%(%Y-%m-%dT%H:%M:%S%z)T | %s\n' -1 "$1" >> "$LOG_FILE" 2>/dev/null || LOG_READY=0
}

module_ready() {
  local rel="$1" dir
  dir="${rel%/*}"
  [[ -d "$PROJECT_DIR/$dir" && ! -L "$PROJECT_DIR/$dir" &&
     -f "$PROJECT_DIR/$rel" && ! -L "$PROJECT_DIR/$rel" &&
     -r "$PROJECT_DIR/$rel" ]]
}

print_header() {
  printf '\n%s========================================%s\n' "$CYAN" "$RESET"
  printf '%s             UBUNTU MANAGER             %s\n' "$CYAN" "$RESET"
  printf '%s========================================%s\n\n' "$CYAN" "$RESET"
}

print_menu() {
  local i
  print_header
  for i in "${!MODULE_IDS[@]}"; do
    printf '  [%s] %s' "${MODULE_IDS[$i]}" "${MODULE_NAMES[$i]}"
    if module_ready "${MODULE_PATHS[$i]}"; then
      printf '  %s[OK]%s\n' "$GREEN" "$RESET"
    else
      printf '  %s[ВНИМАНИЕ] модуль не установлен%s\n' "$YELLOW" "$RESET"
    fi
  done
  printf '\n  [0] Выход\n\n'
}

print_list() {
  local i
  for i in "${!MODULE_IDS[@]}"; do
    printf '[%s] %s: ' "${MODULE_IDS[$i]}" "${MODULE_NAMES[$i]}"
    if module_ready "${MODULE_PATHS[$i]}"; then
      msg ok 'готов'
    else
      msg warn "не найден (${MODULE_PATHS[$i]})"
    fi
  done
}

check_modules() {
  local i failed=0
  for i in "${!MODULE_IDS[@]}"; do
    if module_ready "${MODULE_PATHS[$i]}"; then
      msg ok "${MODULE_NAMES[$i]}: ${MODULE_PATHS[$i]}"
    else
      msg warn "${MODULE_NAMES[$i]}: отсутствует или недоступен ${MODULE_PATHS[$i]}"
      failed=1
    fi
  done
  return "$failed"
}

pause_menu() {
  local ignored
  printf '\nНажмите Enter для возврата в меню... '
  IFS= read -r ignored || return 1
}

run_module() {
  local i="$1" rel path dir rc=0
  rel="${MODULE_PATHS[$i]}"
  path="$PROJECT_DIR/$rel"
  dir="${path%/*}"
  if ! module_ready "$rel"; then
    msg error "Модуль отсутствует или недоступен: $rel"
    log_event "unavailable | $rel"
    return 1
  fi
  printf '\n%sЗапуск: %s%s\n\n' "$CYAN" "${MODULE_NAMES[$i]}" "$RESET"
  log_event "start | $rel"
  # Execute in a child shell, NOT via source. Child gets its own cwd.
  # Ctrl+C during a module should interrupt the child, not close the menu.
  trap ':' INT
  ( cd -- "$dir" && bash -- "$path" ) || rc=$?
  trap 'on_interrupt' INT
  log_event "finish | $rel | exit=$rc"
  case "$rc" in
    0) msg ok "Модуль завершён успешно (код $rc)." ;;
    130) msg warn 'Модуль прерван пользователем (код 130).' ;;
    *) msg error "Модуль завершился с кодом $rc." ;;
  esac
  return 0
}

usage() {
  cat <<'HELP'
Ubuntu Manager
  bash main.sh            интерактивное меню (нужен терминал)
  bash main.sh --list     список зарегистрированных модулей
  bash main.sh --check    проверка доступности модулей
  bash main.sh --help     эта справка
Оформление: NO_COLOR=1 отключает цвета, FORCE_COLOR=1 включает их.
HELP
}

if (( $# > 1 )); then
  msg error 'Слишком много аргументов.' >&2
  exit 2
fi

case "${1:-}" in
  --help|-h) usage; exit 0 ;;
  --list) print_list; exit 0 ;;
  --check) check_modules; exit $? ;;
  '') ;;
  *) printf '[ОШИБКА] Неизвестный аргумент: %s\n' "$1" >&2; usage >&2; exit 2 ;;
esac
if [[ ! -t 0 || ! -t 1 ]]; then
  msg error 'Для меню требуется интерактивный терминал. Используйте --list или --check.' >&2
  exit 2
fi

init_log
log_event 'menu started'
# Bash signal handling is context-sensitive; Ctrl+C at menu exits cleanly.
on_interrupt() {
  printf '\n'
  msg warn 'Остановка меню по Ctrl+C.'
  log_event 'menu interrupted'
  exit 130
}
trap 'on_interrupt' INT
trap 'log_event "menu terminated"; exit 143' TERM

while :; do
  print_menu
  printf 'Выберите действие: '
  choice=''
  if ! IFS= read -r choice; then
    msg warn 'Ввод закрыт. Выход.'
    break
  fi
  if [[ "$choice" == '0' ]]; then
    msg ok 'Завершение работы.'
    break
  fi
  selected=-1
  for i in "${!MODULE_IDS[@]}"; do
    if [[ "$choice" == "${MODULE_IDS[$i]}" ]]; then
      selected="$i"
      break
    fi
  done
  if (( selected < 0 )); then
    msg warn 'Неизвестный пункт меню.'
  else
    run_module "$selected"
  fi
  pause_menu || break
done
log_event 'menu closed'
exit 0
