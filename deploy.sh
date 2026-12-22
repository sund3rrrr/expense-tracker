#!/usr/bin/env bash
# =============================================================================
#  deploy.sh — розгортання та запуск Expense Tracker (ЛР-1, середній рівень)
#
#  Початковий рівень:
#    ./deploy.sh local         запустити API локально на хості (SQLite)
#    ./deploy.sh container     зібрати образ і запустити API у контейнері
#  Середній рівень:
#    ./deploy.sh db            запустити PostgreSQL у контейнері (дані у volume)
#    ./deploy.sh host          БД у контейнері + API на хості, що до неї підключається
#    ./deploy.sh persist-test  довести, що дані переживають видалення контейнера
#  Службові:
#    ./deploy.sh demo [URL]    надіслати тестові запити до API
#    ./deploy.sh status        стан контейнерів і volume
#    ./deploy.sh logs [api|db] логи контейнера
#    ./deploy.sh stop          зупинити й видалити контейнери (volume лишаються)
#    ./deploy.sh clean         те саме + видалити volume та образи (УСІ ДАНІ!)
# =============================================================================
set -euo pipefail

# Git Bash на Windows перетворює шляхи на кшталт /data у C:/... — вимикаємо
export MSYS_NO_PATHCONV=1

# ---- налаштування (можна перевизначити змінними оточення) -------------------
# У Git Bash `pwd -W` дає шлях виду C:/..., зрозумілий і bash, і Windows-програмам
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && { pwd -W 2>/dev/null || pwd; })"
APP_IMAGE="${APP_IMAGE:-expense-tracker-api:1.0}"
DB_IMAGE="${DB_IMAGE:-expense-tracker-db:1.0}"
APP_CONTAINER="${APP_CONTAINER:-expense-api}"
DB_CONTAINER="${DB_CONTAINER:-expense-db}"
APP_VOLUME="${APP_VOLUME:-expense_app_data}"
DB_VOLUME="${DB_VOLUME:-expense_pg_data}"
APP_PORT_LOCAL="${APP_PORT_LOCAL:-8080}"       # API, запущений на хості
APP_PORT_CONTAINER="${APP_PORT_CONTAINER:-8081}" # API у контейнері (порт хоста)
DB_PORT="${DB_PORT:-5433}"                     # порт PostgreSQL на хості
DB_NAME="${DB_NAME:-expenses}"
DB_USER="${DB_USER:-tracker}"
DB_PASSWORD="${DB_PASSWORD:-tracker_pwd_2025}"

# ---- допоміжні функції -------------------------------------------------------
c_green=$'\e[32m'; c_yellow=$'\e[33m'; c_red=$'\e[31m'; c_cyan=$'\e[36m'; c_off=$'\e[0m'
info() { echo "${c_cyan}[INFO]${c_off} $*"; }
ok()   { echo "${c_green}[ OK ]${c_off} $*"; }
warn() { echo "${c_yellow}[WARN]${c_off} $*"; }
die()  { echo "${c_red}[FAIL]${c_off} $*" >&2; exit 1; }

require() { command -v "$1" >/dev/null 2>&1 || die "Не знайдено '$1'. $2"; }

require_docker() {
  require docker "Встановіть Docker: https://docs.docker.com/get-docker/"
  docker info >/dev/null 2>&1 || die "Docker daemon не запущено (запустіть Docker Desktop / sudo systemctl start docker)."
}

python_bin() {
  if command -v python3 >/dev/null 2>&1; then echo python3
  elif command -v python >/dev/null 2>&1; then echo python
  else die "Потрібен Python 3.10+"; fi
}

venv_python() {
  # Linux/macOS: .venv/bin/python, Windows (Git Bash): .venv/Scripts/python.exe
  if [[ -x "$PROJECT_DIR/.venv/bin/python" ]]; then echo "$PROJECT_DIR/.venv/bin/python"
  else echo "$PROJECT_DIR/.venv/Scripts/python.exe"; fi
}

container_exists()  { docker ps -a --format '{{.Names}}' | grep -qx "$1"; }
container_running() { docker ps    --format '{{.Names}}' | grep -qx "$1"; }

remove_container() {
  if container_exists "$1"; then
    docker rm -f "$1" >/dev/null && info "Контейнер '$1' видалено"
  fi
}

wait_http() { # wait_http URL [секунд]
  local url="$1" timeout="${2:-30}"
  for ((i = 0; i < timeout; i++)); do
    curl -fs "$url" >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

wait_db() {
  info "Очікую готовності PostgreSQL..."
  for ((i = 0; i < 40; i++)); do
    if docker exec "$DB_CONTAINER" pg_isready -U "$DB_USER" -d "$DB_NAME" >/dev/null 2>&1; then
      # pg_isready може відповісти ще під час init-скриптів — перевіряємо запитом
      docker exec "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -tAc "SELECT 1" >/dev/null 2>&1 \
        && { ok "PostgreSQL готовий"; return 0; }
    fi
    sleep 1
  done
  die "PostgreSQL не відповів за 40 с. Див.: ./deploy.sh logs db"
}

psql_exec() { docker exec "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -tAc "$1"; }

setup_venv() {
  local py; py="$(python_bin)"
  if [[ ! -d "$PROJECT_DIR/.venv" ]]; then
    info "Створюю віртуальне оточення .venv"
    "$py" -m venv "$PROJECT_DIR/.venv"
  fi
  info "Встановлюю залежності"
  "$(venv_python)" -m pip install -q --upgrade pip
  "$(venv_python)" -m pip install -q -r "$PROJECT_DIR/app/requirements.txt"
}

# ---- команди -----------------------------------------------------------------
cmd_local() {
  setup_venv
  ok "Запуск API на хості: http://localhost:${APP_PORT_LOCAL}/api/health (Ctrl+C — зупинити)"
  cd "$PROJECT_DIR/app"
  PORT="$APP_PORT_LOCAL" DATA_DIR="$PROJECT_DIR/app/data" exec "$(venv_python)" app.py
}

cmd_build() {
  require_docker
  info "Збираю образ $APP_IMAGE"
  docker build -t "$APP_IMAGE" "$PROJECT_DIR"
  ok "Образ $APP_IMAGE зібрано"
}

cmd_container() {
  cmd_build
  remove_container "$APP_CONTAINER"
  docker volume create "$APP_VOLUME" >/dev/null
  info "Запускаю контейнер $APP_CONTAINER (volume $APP_VOLUME -> /data)"
  docker run -d \
    --name "$APP_CONTAINER" \
    --restart unless-stopped \
    -p "${APP_PORT_CONTAINER}:8080" \
    -v "${APP_VOLUME}:/data" \
    "$APP_IMAGE" >/dev/null
  if wait_http "http://localhost:${APP_PORT_CONTAINER}/api/health" 30; then
    ok "API у контейнері працює: http://localhost:${APP_PORT_CONTAINER}/api/health"
  else
    docker logs --tail 30 "$APP_CONTAINER"
    die "API у контейнері не відповідає"
  fi
}

cmd_db() {
  require_docker
  info "Збираю образ БД $DB_IMAGE"
  docker build -t "$DB_IMAGE" "$PROJECT_DIR/db"

  if container_running "$DB_CONTAINER"; then
    ok "Контейнер $DB_CONTAINER вже працює"
    return 0
  fi
  remove_container "$DB_CONTAINER"

  if docker volume inspect "$DB_VOLUME" >/dev/null 2>&1; then
    info "Volume $DB_VOLUME вже існує — використовую наявні дані"
  else
    docker volume create "$DB_VOLUME" >/dev/null
    info "Створено новий volume $DB_VOLUME"
  fi

  info "Запускаю PostgreSQL у контейнері $DB_CONTAINER (localhost:${DB_PORT})"
  docker run -d \
    --name "$DB_CONTAINER" \
    --restart unless-stopped \
    -e POSTGRES_DB="$DB_NAME" \
    -e POSTGRES_USER="$DB_USER" \
    -e POSTGRES_PASSWORD="$DB_PASSWORD" \
    -p "${DB_PORT}:5432" \
    -v "${DB_VOLUME}:/var/lib/postgresql/data" \
    "$DB_IMAGE" >/dev/null
  wait_db
  info "Записів у таблиці expenses: $(psql_exec 'SELECT COUNT(*) FROM expenses')"
}

cmd_host() {
  cmd_db
  setup_venv
  local url="postgresql://${DB_USER}:${DB_PASSWORD}@localhost:${DB_PORT}/${DB_NAME}"
  ok "API на хості -> БД у контейнері ($DB_CONTAINER, localhost:${DB_PORT})"
  ok "Відкрийте http://localhost:${APP_PORT_LOCAL}/api/expenses  (Ctrl+C — зупинити)"
  cd "$PROJECT_DIR/app"
  PORT="$APP_PORT_LOCAL" DATABASE_URL="$url" exec "$(venv_python)" app.py
}

cmd_persist_test() {
  require_docker
  container_running "$DB_CONTAINER" || die "Спершу запустіть БД: ./deploy.sh db"

  local marker="persist-check-$(date +%s)"
  info "1) Додаю тестовий запис '$marker'"
  psql_exec "INSERT INTO expenses (title, amount, category, spent_on)
             VALUES ('$marker', 1.23, 'other', CURRENT_DATE)" >/dev/null
  local before; before="$(psql_exec 'SELECT COUNT(*) FROM expenses')"
  info "   Записів до видалення контейнера: $before"

  info "2) Видаляю контейнер $DB_CONTAINER (docker rm -f)"
  docker rm -f "$DB_CONTAINER" >/dev/null
  docker ps -a --format '{{.Names}}' | grep -qx "$DB_CONTAINER" && die "Контейнер не видалено"
  info "   Контейнера немає, volume лишився:"
  docker volume ls --filter "name=${DB_VOLUME}"

  info "3) Створюю контейнер заново з тим самим volume"
  cmd_db >/dev/null 2>&1
  wait_db >/dev/null

  local after; after="$(psql_exec 'SELECT COUNT(*) FROM expenses')"
  local found; found="$(psql_exec "SELECT COUNT(*) FROM expenses WHERE title = '$marker'")"
  info "   Записів після перестворення: $after"
  if [[ "$before" == "$after" && "$found" == "1" ]]; then
    ok "Дані збереглися: запис '$marker' на місці ($after записів)"
  else
    die "Дані втрачено (до: $before, після: $after)"
  fi
}

cmd_demo() {
  require curl "Встановіть curl."
  local base="${1:-http://localhost:${APP_PORT_LOCAL}}"
  wait_http "$base/api/health" 5 || die "API за адресою $base не відповідає"
  echo "--- GET  /api/health";   curl -s "$base/api/health"; echo
  echo "--- POST /api/expenses"
  curl -s -X POST "$base/api/expenses" -H 'Content-Type: application/json' \
       -d '{"title":"Coffee","amount":75,"category":"food"}'; echo
  echo "--- GET  /api/expenses"; curl -s "$base/api/expenses"; echo
  echo "--- GET  /api/stats";    curl -s "$base/api/stats"; echo
}

cmd_status() {
  require_docker
  echo "== Контейнери"
  docker ps -a --filter "name=^/(${APP_CONTAINER}|${DB_CONTAINER})$" \
    --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'
  echo; echo "== Volumes"
  docker volume ls --filter "name=expense_"
  if container_running "$DB_CONTAINER"; then
    echo; echo "== Записів у БД: $(psql_exec 'SELECT COUNT(*) FROM expenses')"
  fi
}

cmd_logs() {
  require_docker
  case "${1:-api}" in
    api) docker logs --tail 50 "$APP_CONTAINER" ;;
    db)  docker logs --tail 50 "$DB_CONTAINER" ;;
    *)   die "Використання: ./deploy.sh logs [api|db]" ;;
  esac
}

cmd_stop() {
  require_docker
  remove_container "$APP_CONTAINER"
  remove_container "$DB_CONTAINER"
  ok "Контейнери зупинено. Volume ($APP_VOLUME, $DB_VOLUME) збережено."
}

cmd_clean() {
  cmd_stop
  warn "Видаляю volume та образи — дані буде втрачено"
  docker volume rm "$APP_VOLUME" "$DB_VOLUME" >/dev/null 2>&1 || true
  docker image rm "$APP_IMAGE" "$DB_IMAGE" >/dev/null 2>&1 || true
  ok "Очищено"
}

usage() { sed -n '3,18p' "$0" | sed 's/^# \{0,1\}//'; }

case "${1:-help}" in
  local)        cmd_local ;;
  build)        cmd_build ;;
  container)    cmd_container ;;
  db)           cmd_db ;;
  host)         cmd_host ;;
  persist-test) cmd_persist_test ;;
  demo)         shift; cmd_demo "$@" ;;
  status)       cmd_status ;;
  logs)         shift; cmd_logs "$@" ;;
  stop)         cmd_stop ;;
  clean)        cmd_clean ;;
  help|-h|--help) usage ;;
  *) usage; exit 1 ;;
esac
