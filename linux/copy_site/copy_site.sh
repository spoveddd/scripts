#!/bin/bash
# Site Copy Script v5.1 — FastPanel / Hestia / ispmanager
# Автор: Vladislav Pavlovich | Telegram: @sysadminctl
# Standalone: the Python helper is embedded below; CMS PHP is never evaluated to read credentials.
set -Eeuo pipefail
umask 077

DRY_RUN=false FORCE=false NO_SSL=false FORCED_PANEL='' FORCED_PHP=''
SOURCE='' TARGET='' CONTROL_PANEL='' RUN_DIR='' LOG_FILE=''
MGRCTL=/usr/local/mgr5/sbin/mgrctl
MAIN_PID=$BASHPID
SITE_CREATED=false DB_CREATED=false FILES_TOUCHED=false COMMITTED=false
USER_CREATED=false USER_PASS=''
CREATED_SITE_ID='' TARGET_PATH='' STAGE='' BACKUP_DIR='' STORAGE_PATH=''
ACTUAL_DB='' ACTUAL_USER='' DB_NAME='' DB_USER='' DB_PASS='' OWNER=''
DNS_OK=false DNS_SKIP=false DNS_RESOLVED_IP='' SSL_STATUS=skipped
DB_SERVER='' PHP_BIN='' WP_CLI='' DB_OWNER=''
MYSQL_BIN=mysql MYSQLDUMP_BIN=mysqldump
STEP=0
BOLD='' RESET='' BLUE='' CYAN='' GREEN='' YELLOW='' RED=''

setup_ui() {
    if [[ -t 2 && "${TERM:-dumb}" != dumb && -z "${NO_COLOR:-}" ]]; then
        BOLD=$'\033[1m'; RESET=$'\033[0m'; BLUE=$'\033[34m'; CYAN=$'\033[36m'
        GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RED=$'\033[31m'
    fi
}

_log() {
    local level="$1" icon="$2" color="$3" message="$4"
    printf '%s%s%s %s\n' "$color" "$icon" "$RESET" "$message" >&2
    [[ -z "$LOG_FILE" ]] || printf '[%s] [%-5s] %s\n' "$(date '+%H:%M:%S')" "$level" "$message" >>"$LOG_FILE"
}
log_info() { _log INFO ' ·' "$BLUE" "$*"; }
log_success() { _log OK ' ✓' "$GREEN" "$*"; }
log_warning() { _log WARN ' ⚠' "$YELLOW" "$*"; }
log_error() { _log ERROR ' ✗' "$RED" "$*"; }
log_step() {
    STEP=$((STEP + 1))
    printf '\n%s%s━━ [%s] %s%s\n' "$BOLD" "$CYAN" "$STEP" "$*" "$RESET" >&2
    [[ -z "$LOG_FILE" ]] || printf '\n[%s] [STEP %s] %s\n' "$(date '+%H:%M:%S')" "$STEP" "$*" >>"$LOG_FILE"
}
show_header() {
    printf '\n%s%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n' "$BOLD" "$GREEN" "$RESET" >&2
    printf '  %scopy_site.sh v5.1%s — копирование сайтов\n' "$BOLD" "$RESET" >&2
    printf '  %sFastPanel · ISPManager · Hestia%s\n' "$CYAN" "$RESET" >&2
    printf '  Vladislav Pavlovich · @sysadminctl\n' >&2
    printf '%s%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n\n' "$BOLD" "$GREEN" "$RESET" >&2
    log_info "Лог: $LOG_FILE"
    if $DRY_RUN; then log_warning 'DRY-RUN: только проверки и план, без изменения сайта и БД'; fi
}
summary_row() {
    local label="$1" value="$2" color="${3:-}"
    printf '  %s%s:%s %s%s%s\n' "$BOLD" "$label" "$RESET" "$color" "$value" "$RESET" >&2
}
show_summary() {
    printf '\n%s%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n' "$BOLD" "$GREEN" "$RESET" >&2
    printf '  %s%s✓ Копирование завершено успешно%s\n' "$BOLD" "$GREEN" "$RESET" >&2
    printf '%s%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n\n' "$BOLD" "$GREEN" "$RESET" >&2
    summary_row 'Сайт' "https://$TARGET" "$CYAN"
    summary_row 'Панель / CMS' "$CONTROL_PANEL / $CMS"
    summary_row 'Директория' "$TARGET_PATH"
    summary_row 'Владелец' "$OWNER"
    if [[ -n "$ACTUAL_DB" ]]; then
        printf '\n' >&2
        summary_row 'База данных' "$ACTUAL_DB"
        summary_row 'Пользователь БД' "$ACTUAL_USER"
        summary_row 'Пароль БД' "$DB_PASS" "$YELLOW"
    fi
    if $USER_CREATED; then
        printf '\n' >&2
        summary_row 'Новый пользователь FastPanel' "$OWNER"
        summary_row 'Пароль пользователя' "$USER_PASS" "$YELLOW"
    fi
    printf '\n' >&2
    summary_row 'Резервная копия файлов' "$BACKUP_DIR"
    if ! $SITE_CREATED && [[ -n "$ACTUAL_DB" ]]; then log_info 'Прежняя БД назначения сохранена'; fi
    summary_row 'Лог' "$LOG_FILE"
}
die() { log_error "$*"; exit 1; }

usage() {
    cat <<'HELP'
copy_site.sh v5.1 [OPTIONS] [SOURCE TARGET]
  --dry-run          Только проверки и план; без изменения сайта, БД и пакетов
  --force            Без подтверждения замены существующего сайта
  --no-ssl           Не запрашивать сертификат
  --panel=PANEL      fastpanel | hestia | ispmanager
  --php=VERSION      PHP для wp-cli, например 8.2 (должен быть установлен)
  -h, --help         Справка

Существующий сайт: старая БД сохраняется, файлы резервируются вне document root.
Для CMS создаётся новая уникальная БД при каждом копировании.
Без DNS на выбранный IP сертификат НЕ запрашивается. HTTPS в CMS сохраняется.
HELP
}

parse_args() {
    local positional=()
    while (($#)); do
        case "$1" in
            --dry-run) DRY_RUN=true;; --force) FORCE=true;; --no-ssl) NO_SSL=true;;
            --panel=*) FORCED_PANEL=${1#*=};; --php=*) FORCED_PHP=${1#*=};;
            -h|--help) usage; exit 0;; --) shift; positional+=("$@"); break;;
            -*) die "Неизвестный флаг: $1";; *) positional+=("$1");;
        esac
        shift
    done
    ((${#positional[@]} == 0 || ${#positional[@]} == 2)) || die 'Укажите SOURCE и TARGET'
    [[ -z "$FORCED_PANEL" || "$FORCED_PANEL" =~ ^(fastpanel|hestia|ispmanager)$ ]] || die 'Неизвестная панель'
    [[ -z "$FORCED_PHP" || "$FORCED_PHP" =~ ^[0-9]+\.[0-9]+$ ]] || die 'Версия PHP должна иметь вид 8.2'
    if ((${#positional[@]} == 2)); then SOURCE=${positional[0]}; TARGET=${positional[1]}; fi
}

read_input() {
    local var="$1" prompt="$2"
    if [[ -t 0 ]]; then read -r -p "$prompt" "$var"
    elif [[ -r /dev/tty ]]; then read -r -p "$prompt" "$var" </dev/tty
    else die "Требуется ввод: $prompt"; fi
}

normalize_domain() {
    python3 - "$1" <<'PY'
import re,sys
s=sys.argv[1].strip().rstrip('.').encode('idna').decode('ascii').lower()
if len(s)>253 or len(s)<1 or any(not re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', p) for p in s.split('.')):
    sys.exit('Недопустимый домен')
print(s)
PY
}

validate_owner() { [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || { log_error "Недопустимый владелец: $1"; return 1; }; }
random_hex() { od -An -N16 -tx1 /dev/urandom | tr -d ' \n'; }
suggest_fastpanel_owner() {
    local base=${TARGET//[.-]/_} suffix candidate
    [[ "$base" =~ ^[a-z] ]] || base="s_$base"
    while :; do
        suffix=$(random_hex); candidate="${base:0:7}_${suffix:0:7}"
        if ! id "$candidate" >/dev/null 2>&1; then printf '%s\n' "$candidate"; return 0; fi
    done
}
field() { helper field "$@"; }
canonical() { realpath -m -- "$1"; }

require_tools() {
    local cmd
    for cmd in python3 rsync realpath flock getent id find chmod chown du df mktemp od install grep awk tr cat sleep cut; do
        command -v "$cmd" >/dev/null || die "Нет утилиты: $cmd"
    done
    [[ ${BASH_VERSINFO[0]} -ge 4 ]] || die 'Нужен Bash 4+'
    python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' || die 'Нужен Python 3.8+'
}

require_root() { [[ $EUID == 0 ]] || die 'Запустите от root'; }

select_db_clients() {
    if command -v mariadb >/dev/null; then MYSQL_BIN=mariadb
    elif command -v mysql >/dev/null; then MYSQL_BIN=mysql
    else die 'Не найден клиент БД: mariadb или mysql'; fi
    if command -v mariadb-dump >/dev/null; then MYSQLDUMP_BIN=mariadb-dump
    elif command -v mysqldump >/dev/null; then MYSQLDUMP_BIN=mysqldump
    else die 'Не найдена утилита дампа: mariadb-dump или mysqldump'; fi
}

# Keep query results clean, and retain every real client diagnostic in the log.
db_query() { "$MYSQL_BIN" "$@" 2>>"$LOG_FILE"; }
db_dump() { "$MYSQLDUMP_BIN" "$@" 2>>"$LOG_FILE"; }

init_runtime() {
    RUN_DIR=$(mktemp -d "${TMPDIR:-/var/tmp}/copy_site.XXXXXXXX")
    trap finish EXIT
    LOG_FILE=$(mktemp /var/log/site_copy_XXXXXXXX.log)
}

lock_run() {
    install -d -m 700 /run/copy_site
    exec 9>/run/copy_site/copy_site.lock
    flock -n 9 || die 'Другой copy_site уже работает'
}

safe_paths() {
    [[ "$1" == /* && "$2" == /* ]] || die 'Пути должны быть абсолютными'
    helper paths "$1" "$2"
    case "$1" in /|/home|/var|/var/www|/etc|/usr|/root) die 'Небезопасный корень источника';; esac
    [[ -d "$1" ]] || die "Нет директории источника: $1"
    [[ "$2" != / && "$2" != /home && "$2" != /var/www && "$2" != /var ]] || die 'Небезопасный путь назначения'
    # Also refuse a mount as document root: rollback must not cross mount points.
    if command -v mountpoint >/dev/null && mountpoint -q "$2"; then die 'Document root назначения является точкой монтирования'; fi
}

check_target_home() {
    local home
    home=$(getent passwd "$OWNER" | cut -d: -f6)
    [[ -n "$home" && "$home" != / && "$home" != /home && "$home" != /var/www ]] || die 'Не удалось определить домашнюю директорию владельца'
    home=$(canonical "$home")
    [[ "$TARGET_PATH" == "$home/"* ]] || die "Document root назначения вне home владельца ($home); автоматическая замена запрещена"
}

check_dns() {
    DNS_OK=false DNS_SKIP=false DNS_RESOLVED_IP=''
    local tld=${TARGET##*.} host
    case "$tld" in local|test|localhost|lan|internal|example|corp|copy|isp|hestia) DNS_SKIP=true; return 0;; esac
    if ! command -v dig >/dev/null; then
        log_warning 'Нет dig: DNS не подтверждён, выпуск SSL пропущен. Установите dnsutils/bind-utils для проверки.'
        return 0
    fi
    # The www alias is created by all panel adapters, so validate it as well.
    for host in "$TARGET" "www.$TARGET"; do
        if ! dig +short +timeout=3 +tries=1 A "$host" @8.8.8.8 >"$RUN_DIR/dns" 2>>"$LOG_FILE"; then return 0; fi
        DNS_RESOLVED_IP=$(tr '\n' ' ' <"$RUN_DIR/dns")
        if ! helper dns "$TARGET_IP" "$RUN_DIR/dns" 2>/dev/null; then
            log_info "DNS: $host → ${DNS_RESOLVED_IP:-нет A-записи}; SSL будет пропущен"
            return 0
        fi
        # A conflicting AAAA record can break ACME even when A is correct.
        if ! dig +short +timeout=3 +tries=1 AAAA "$host" @8.8.8.8 >"$RUN_DIR/dns6" 2>>"$LOG_FILE"; then return 0; fi
        if grep -q ':' "$RUN_DIR/dns6"; then
            log_warning "Есть AAAA у $host; IPv6 не проверен, автоматический выпуск SSL пропущен"
            return 0
        fi
    done
    DNS_OK=true
}

find_php() {
    local version="$1" nodot p detected
    if [[ "$version" =~ ^[0-9]{2}$ ]]; then version="${version:0:1}.${version:1}"; fi
    [[ "$version" =~ ([0-9]+\.[0-9]+) ]] && version=${BASH_REMATCH[1]}
    nodot=${version//./}
    for p in "/opt/php${nodot}/bin/php" "/opt/php${version}/bin/php" "/usr/bin/php${version}" "/usr/local/bin/php${version}"; do
        if [[ -x "$p" ]]; then printf '%s\n' "$p"; return 0; fi
    done
    if command -v php >/dev/null; then
        detected=$(php -r 'echo PHP_MAJOR_VERSION,".",PHP_MINOR_VERSION;')
        if [[ -z "$version" || "$version" == '-' || "$version" == default || "$version" == native || "$version" == "$detected" ]]; then command -v php; return 0; fi
    fi
    log_error "Не найден PHP $version. Установите нужную CLI-версию или задайте --php"
    return 1
}

detect_cms() {
    if [[ -f "$1/wp-config.php" ]]; then echo wordpress
    elif [[ -f "$1/engine/data/dbconfig.php" ]]; then echo dle
    elif [[ -f "$1/configuration.php" && -d "$1/administrator" ]]; then echo joomla
    elif [[ -f "$1/config.php" && -f "$1/system/startup.php" ]]; then echo opencart
    else echo other; fi
}

db_exists() {
    local count
    count=$(db_query -Nse "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='$1';") || return 2
    [[ "$count" != 0 ]]
}

db_user_exists() {
    local count
    count=$(db_query -Nse "SELECT COUNT(*) FROM mysql.user WHERE User='$1';") || return 2
    [[ "$count" != 0 ]]
}

validate_db_identifiers() {
    local db="$1" user="$2" prefix='' db_max=64 user_max="$ENGINE_USER_MAX"
    [[ "$db" =~ ^[a-z][a-z0-9_]*$ && "$user" =~ ^[a-z][a-z0-9_]*$ ]] || { log_error 'Имена БД/пользователя: a-z, 0-9, _, начало с буквы'; return 1; }
    case "$CONTROL_PANEL" in
        fastpanel) ((user_max > 16)) && user_max=16;;
        hestia) prefix="${OWNER}_"; db_max=63; ((user_max > 32)) && user_max=32;;
        ispmanager) ((user_max > 32)) && user_max=32;;
    esac
    ((${#prefix} + ${#db} <= db_max && ${#prefix} + ${#user} <= user_max)) || {
        log_error "Слишком длинные имена: БД ≤$db_max, пользователь ≤$user_max с префиксом '$prefix'"; return 1;
    }
    return 0
}

choose_db_names() {
    local base suffix max=15 prefix='' answer inp rc
    ENGINE_USER_MAX=$(db_query -Nse "SELECT CHARACTER_MAXIMUM_LENGTH FROM information_schema.columns WHERE table_schema='mysql' AND table_name='user' AND column_name='User';")
    [[ "$ENGINE_USER_MAX" =~ ^[0-9]+$ ]] || die 'Не удалось определить длину имени пользователя MySQL'
    case "$CONTROL_PANEL" in
        hestia) prefix="${OWNER}_"; max=$((32 - ${#prefix}));;
        ispmanager) max=32;;
    esac
    ((max > ENGINE_USER_MAX - ${#prefix})) && max=$((ENGINE_USER_MAX - ${#prefix}))
    ((max >= 9)) || die 'Префикс владельца не оставляет места для уникального пользователя БД'
    base=${TARGET//[.-]/_}; [[ "$base" =~ ^[a-z] ]] || base="s_$base"
    while :; do
        suffix=$(random_hex); suffix=${suffix:0:7}
        DB_NAME="${base:0:$((max - 8))}_$suffix"; DB_USER="$DB_NAME"
        ACTUAL_DB="$prefix$DB_NAME"; ACTUAL_USER="$prefix$DB_USER"
        if db_exists "$ACTUAL_DB"; then continue; else rc=$?; [[ $rc == 1 ]] || die 'Не удалось проверить наличие БД'; fi
        if db_user_exists "$ACTUAL_USER"; then continue; else rc=$?; [[ $rc == 1 ]] || die 'Не удалось проверить пользователя БД'; fi
        break
    done
    DB_PASS=$(random_hex)
    if ! $FORCE && ! $DRY_RUN; then
        read_input answer "Новая БД/пользователь: $ACTUAL_DB. Enter — принять, n — изменить: "
        if [[ "${answer,,}" == n ]]; then
            read_input inp "Имя БД без префикса [$DB_NAME]: "; DB_NAME=${inp:-$DB_NAME}
            read_input inp "Пользователь без префикса [$DB_USER]: "; DB_USER=${inp:-$DB_USER}
            # Keep a generated password; do not echo user-supplied secrets into the terminal/log.
        fi
    fi
    validate_db_identifiers "$DB_NAME" "$DB_USER" || die 'Неверные имена БД'
    ACTUAL_DB="$prefix$DB_NAME"; ACTUAL_USER="$prefix$DB_USER"
    if db_exists "$ACTUAL_DB"; then die "БД уже существует: $ACTUAL_DB"; else rc=$?; [[ $rc == 1 ]] || die 'Ошибка проверки БД'; fi
    if db_user_exists "$ACTUAL_USER"; then die "Пользователь БД уже существует: $ACTUAL_USER"; else rc=$?; [[ $rc == 1 ]] || die 'Ошибка проверки пользователя БД'; fi
    COPY_SITE_PASSWORD="$DB_PASS" helper credentials "$ACTUAL_DB" "$ACTUAL_USER" >"$RUN_DIR/target-db.json"
    helper defaults "$RUN_DIR/target-db.json" "$RUN_DIR/target.cnf"
}

prepare_wp_cli() {
    local candidate=''
    log_info "Подготавливаю wp-cli для PHP: $PHP_BIN"
    if command -v wp >/dev/null; then candidate=$(command -v wp); fi
    if [[ -n "$candidate" ]] && "$PHP_BIN" "$candidate" --info >"$RUN_DIR/wp-info" 2>&1 && grep -q 'WP-CLI version' "$RUN_DIR/wp-info"; then
        WP_CLI="$candidate"
    else
        command -v curl >/dev/null || die 'Для загрузки wp-cli нужен curl'
        WP_CLI="$RUN_DIR/wp-cli.phar"
        curl --fail --silent --show-error --location --connect-timeout 15 --max-time 180 \
            https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar -o "$WP_CLI"
        "$PHP_BIN" "$WP_CLI" --info >"$RUN_DIR/wp-info" 2>&1 || die 'wp-cli несовместим с выбранным PHP'
        chmod 644 "$WP_CLI"
    fi
    # Only the PHAR is readable. JSON credentials, dumps and logs remain mode 600.
    chmod 711 "$RUN_DIR"
    command -v runuser >/dev/null || die 'Нужен runuser для wp-cli от владельца сайта'
    log_success "wp-cli готов; запуск от владельца $OWNER через $PHP_BIN"
}

run_wp() {
    runuser -u "$OWNER" -- "$PHP_BIN" "$WP_CLI" "--path=$STAGE" --skip-plugins --skip-themes --skip-packages "$@" >>"$LOG_FILE" 2>&1
}

verify_new_credentials() {
    local actual expected
    db_query --defaults-file="$RUN_DIR/target.cnf" "$ACTUAL_DB" -Nse 'SELECT 1' >"$RUN_DIR/db-probe" 2>>"$LOG_FILE"
    expected=$(db_query -Nse "SELECT CONCAT(@@hostname,':',@@port,':',@@datadir);")
    actual=$(db_query --defaults-file="$RUN_DIR/target.cnf" -Nse "SELECT CONCAT(@@hostname,':',@@port,':',@@datadir);")
    [[ "$actual" == "$expected" ]] || die 'Панель создала БД на другом MySQL-сервере; локальный импорт запрещён'
}

create_dump() {
    local source_db local_fingerprint source_fingerprint source_host
    source_db=$(field "$RUN_DIR/source-db.json" db)
    source_host=$(field "$RUN_DIR/source-db.json" host)
    helper defaults "$RUN_DIR/source-db.json" "$RUN_DIR/source.cnf"
    local args=("--defaults-file=$RUN_DIR/source.cnf")
    source_fingerprint=$(db_query "${args[@]}" -Nse "SELECT CONCAT(@@hostname,':',@@port,':',@@datadir);")
    local_fingerprint=$(db_query -Nse "SELECT CONCAT(@@hostname,':',@@port,':',@@datadir);")
    # For a local source, panel/root credentials allow dumping routines and events.
    # A remote source always uses its own host/port/socket and credentials.
    if [[ "$source_fingerprint" == "$local_fingerprint" && "$source_host" =~ ^(localhost|127\.0\.0\.1)(:.*)?$ ]]; then args=(); fi
    db_dump "${args[@]}" --single-transaction --routines --triggers --events --hex-blob -- "$source_db" >"$RUN_DIR/database.sql" 2>>"$LOG_FILE"
    [[ -s "$RUN_DIR/database.sql" ]] || die 'Пустой дамп'
    helper sanitize "$RUN_DIR/database.sql" "$source_db" "$ACTUAL_DB"
}

copy_tree() {
    # Capture rsync itself; logging is not a pipeline that can mask its exit code.
    rsync -a -- "$1/" "$2/" >>"$LOG_FILE" 2>&1
}

prepare_files() {
    STAGE=$(mktemp -d "$(dirname "$TARGET_PATH")/.copy_site-stage.XXXXXXXX")
    local excludes=(--exclude=/wp-config.php.bak --exclude=/configuration.php.bak --exclude=/config.php.bak \
        --exclude='/*/config.php.bak' --exclude=/engine/data/dbconfig.php.bak --exclude=/engine/data/config.php.bak)
    rsync -a "${excludes[@]}" -- "$SOURCE_PATH/" "$STAGE/" >>"$LOG_FILE" 2>&1
    if [[ -n "$SOURCE_STORAGE" ]]; then
        STORAGE_PATH=$(mktemp -d "$(dirname "$TARGET_PATH")/.copy_site-storage.XXXXXXXX")
        copy_tree "$SOURCE_STORAGE" "$STORAGE_PATH"
        helper symlinks "$STORAGE_PATH" "$SOURCE_STORAGE" "$STORAGE_PATH" "$SOURCE_PATH" "$TARGET_PATH"
        chown -hR "$OWNER:$OWNER_GROUP" "$STORAGE_PATH"
        chmod 750 "$STORAGE_PATH"
    fi
    helper symlinks "$STAGE" "$SOURCE_PATH" "$STAGE" "$SOURCE_STORAGE" "$STORAGE_PATH"
    chown -hR "$OWNER:$OWNER_GROUP" "$STAGE"
    # Preserve executable and private modes. No blanket chmod 644.
    find "$STAGE" -type d -exec chmod u+rwx,go-w {} +
    find "$STAGE" -type f -exec chmod u+rw,go-w {} +
    chmod 755 "$STAGE"
}

check_space() {
    local src old storage=0 free need base backup_base=/var/backups
    base=$(dirname "$TARGET_PATH")
    src=$(du -sk -- "$SOURCE_PATH" | awk '{print $1}')
    old=$(du -sk -- "$TARGET_PATH" | awk '{print $1}')
    [[ -z "$SOURCE_STORAGE" ]] || storage=$(du -sk -- "$SOURCE_STORAGE" | awk '{print $1}')
    free=$(df -Pk -- "$base" | awk 'END {print $4}')
    need=$(((src * 2 + old + storage) * 12 / 10))
    ((free >= need)) || die "Недостаточно места для копии и отката: нужно ~$((need/1024)) MiB"
    [[ -d "$backup_base" ]] || backup_base=/var
    free=$(df -Pk -- "$backup_base" | awk 'END {print $4}')
    ((free >= old * 12 / 10)) || die 'Недостаточно места в /var/backups для старых файлов'
    if [[ "$CMS" != other ]]; then
        free=$(df -Pk -- "$RUN_DIR" | awk 'END {print $4}')
        # Dump plus sanitized copy coexist briefly; hexadecimal/escaped data can expand.
        need=$((SOURCE_DB_BYTES / 1024 * 6 + 2048))
        ((free >= need)) || die 'Недостаточно места для дампа и его обработки во временном каталоге'
    fi
}

make_backup() {
    # Backup directory is private and outside every website document root.
    install -d -m 700 /var/backups/copy_site
    BACKUP_DIR=$(mktemp -d "/var/backups/copy_site/${TARGET}.XXXXXXXX")
}

commit_files() {
    make_backup
    mkdir "$BACKUP_DIR/files"
    copy_tree "$TARGET_PATH" "$BACKUP_DIR/files"
    printf 'source=%s\ntarget=%s\nowner=%s\nnew_database=%s\n' "$SOURCE_PATH" "$TARGET_PATH" "$OWNER" "$ACTUAL_DB" >"$BACKUP_DIR/manifest.txt"
    # All preflight, dump/import and CMS verification completed before touching live files.
    FILES_TOUCHED=true
    rsync -a --delete -- "$STAGE/" "$TARGET_PATH/" >>"$LOG_FILE" 2>&1
    COMMITTED=true
}

rollback() {
    local restored=true site_removed=true
    log_warning 'Ошибка: восстанавливаю изменения этого запуска'
    if $FILES_TOUCHED; then
        if [[ -n "$BACKUP_DIR" && -d "$BACKUP_DIR/files" ]]; then
            rsync -a --delete -- "$BACKUP_DIR/files/" "$TARGET_PATH/" >>"$LOG_FILE" 2>&1 || restored=false
        else restored=false; fi
    fi
    # If restore failed, preserve the new DB/storage: live files may still depend on them.
    if ! $restored; then
        log_error "Не удалось восстановить файлы. БД/сайт/storage сохранены. Резервная копия: $BACKUP_DIR"
        return 1
    fi
    if $DB_CREATED; then delete_panel_db || log_error "Не удалось удалить новую БД $ACTUAL_DB; удалите её через панель"; fi
    if $SITE_CREATED; then delete_panel_site || { site_removed=false; log_error "Не удалось удалить созданный сайт $TARGET"; }; fi
    if $USER_CREATED; then
        if ! $site_removed || ! delete_panel_user; then
            log_warning "Созданный пользователь $OWNER сохранён; удалите его через панель после проверки. Пароль записан в приватном логе $LOG_FILE"
            printf '[CREATED USER] login=%s password=%s\n' "$OWNER" "$USER_PASS" >>"$LOG_FILE"
        fi
    fi
    if [[ -n "$STORAGE_PATH" && -d "$STORAGE_PATH" ]]; then rm -rf -- "$STORAGE_PATH"; fi
}

finish() {
    local rc=$?
    [[ "$BASHPID" == "$MAIN_PID" ]] || return "$rc"
    trap - EXIT INT TERM
    set +e
    if ((rc != 0)) && ! $COMMITTED && ! $DRY_RUN; then rollback; fi
    if [[ -n "$STAGE" && -d "$STAGE" ]]; then rm -rf -- "$STAGE"; fi
    if [[ -n "$RUN_DIR" && -d "$RUN_DIR" ]]; then rm -rf -- "$RUN_DIR"; fi
    if ((rc != 0)); then log_error "Копирование не завершено. Лог: ${LOG_FILE:-не создан}"; fi
    exit "$rc"
}

next_steps() {
    if $DNS_SKIP; then
        printf '\nЛокальный/тестовый домен: SSL не запрашивался. Для проверки добавьте в hosts:\n%s  %s www.%s\n' "$TARGET_IP" "$TARGET" "$TARGET"
    elif ! $DNS_OK; then
        printf '\nДомен ещё не подтверждён в DNS. Сертификат НЕ запрашивался.\n'
        printf 'Направьте A-записи %s и www.%s на %s.\n' "$TARGET" "$TARGET" "$TARGET_IP"
        printf 'После обновления DNS выпустите Let\047s Encrypt в панели.\n'
        printf 'HTTPS в настройках CMS сохранён; до выпуска сертификата он может быть недоступен.\n'
    elif [[ "$SSL_STATUS" == issued ]]; then printf '\nSSL выпущен.\n'
    elif [[ "$SSL_STATUS" == requested ]]; then printf '\nЗапрос SSL принят панелью; проверьте завершение выпуска.\n'
    elif $NO_SSL; then printf '\nSSL пропущен по --no-ssl.\n'
    else printf '\nSSL не выпущен — проверьте лог и выпустите в панели.\n'; fi
}

main() {
    setup_ui
    parse_args "$@"
    require_root
    require_tools
    init_runtime
    show_header
    trap 'exit 130' INT
    trap 'exit 143' TERM
    log_step 'Инициализация'
    if [[ -z "$SOURCE" ]]; then read_input SOURCE 'Исходный домен: '; read_input TARGET 'Новый домен: '; fi
    SOURCE=$(normalize_domain "$SOURCE"); TARGET=$(normalize_domain "$TARGET")
    [[ "$SOURCE" != "$TARGET" ]] || die 'Источник и назначение совпадают'
    # A root-owned, global lock also serializes source/target chains and DB name checks.
    lock_run
    detect_control_panel
    check_panel_compatibility
    log_success "Панель: $CONTROL_PANEL; необходимые CLI-команды доступны"
    log_step 'Анализ исходного сайта и назначения'
    lookup_site "$SOURCE" >"$RUN_DIR/source-site.json" || die 'Не удалось однозначно получить исходный сайт из панели'
    SOURCE_PATH=$(canonical "$(field "$RUN_DIR/source-site.json" path)")
    log_info "Исходный сайт: $SOURCE → $SOURCE_PATH"
    local source_owner target_exists=false rc answer inp
    source_owner=$(field "$RUN_DIR/source-site.json" owner)
    validate_owner "$source_owner"
    if lookup_site "$TARGET" >"$RUN_DIR/target-site.json"; then
        target_exists=true
        log_info "Сайт $TARGET уже существует; перед заменой будет сохранена резервная копия"
        [[ "$(field "$RUN_DIR/target-site.json" name)" == "$TARGET" ]] || die 'Назначение является алиасом другого сайта'
        TARGET_PATH=$(canonical "$(field "$RUN_DIR/target-site.json" path)")
        OWNER=$(field "$RUN_DIR/target-site.json" owner)
        safe_paths "$SOURCE_PATH" "$TARGET_PATH"
        if ! $FORCE && ! $DRY_RUN; then
            read_input answer "Существующий сайт $TARGET будет заменён с резервной копией. Продолжить? [y/N]: "
            [[ "${answer,,}" == y ]] || die 'Отменено'
        fi
    else
        rc=$?; [[ $rc == 3 ]] || die 'Ошибка чтения списка сайтов; создание запрещено'
        OWNER=$source_owner
        [[ "$CONTROL_PANEL" != fastpanel ]] || OWNER=$(suggest_fastpanel_owner)
        if ! $FORCE && ! $DRY_RUN; then read_input inp "Владелец нового сайта [$OWNER]: "; OWNER=${inp:-$OWNER}; fi
        case "$CONTROL_PANEL" in
            hestia) TARGET_PATH="/home/$OWNER/web/$TARGET/public_html";;
            *) TARGET_PATH="/var/www/$OWNER/data/www/$TARGET";;
        esac
        safe_paths "$SOURCE_PATH" "$TARGET_PATH"
        [[ ! -e "$TARGET_PATH" && ! -L "$TARGET_PATH" ]] || die 'Путь назначения существует, но не зарегистрирован как сайт; автоматическая замена запрещена'
    fi
    validate_owner "$OWNER"
    if ! id "$OWNER" >/dev/null 2>&1; then
        [[ "$CONTROL_PANEL" == fastpanel && "$target_exists" == false ]] || die 'Владелец сайта должен существовать в панели'
    fi
    if $target_exists; then check_target_home; fi
    log_info "Назначение: $TARGET_PATH; владелец: $OWNER"
    TARGET_IP=$(field "$RUN_DIR/source-site.json" ip)
    python3 - "$TARGET_IP" <<'PY'
import ipaddress,sys
if ipaddress.ip_address(sys.argv[1]).version != 4: sys.exit('Нужен IPv4 сайта')
PY
    log_step 'Проверка DNS и параметров CMS'
    log_info "Проверяю DNS: $TARGET и www.$TARGET → $TARGET_IP"
    check_dns
    if $DNS_OK; then log_success 'DNS подтверждён: домен и www направлены на сервер'
    elif $DNS_SKIP; then log_info 'Локальный/тестовый домен: выпуск SSL пропущен'
    else log_info 'DNS не подтверждён: сертификат запрашиваться не будет'; fi
    CMS=$(detect_cms "$SOURCE_PATH")
    log_success "CMS: $CMS"
    SOURCE_STORAGE=''
    if [[ "$CMS" != other ]]; then
        select_db_clients
        log_info "Клиенты БД: $MYSQL_BIN / $MYSQLDUMP_BIN"
        helper read "$CMS" "$SOURCE_PATH" >"$RUN_DIR/source-db.json"
        helper defaults "$RUN_DIR/source-db.json" "$RUN_DIR/source.cnf"
        local source_db
        source_db=$(field "$RUN_DIR/source-db.json" db)
        log_info "Исходная БД: $source_db; хост: $(field "$RUN_DIR/source-db.json" host)"
        SOURCE_DB_BYTES=$(db_query --defaults-file="$RUN_DIR/source.cnf" -Nse "SELECT COALESCE(SUM(data_length + index_length),0) FROM information_schema.tables WHERE table_schema='$source_db';")
        [[ "$SOURCE_DB_BYTES" =~ ^[0-9]+$ ]] || die 'Не удалось прочитать размер/проверить подключение к исходной БД'
        SOURCE_STORAGE=$(field "$RUN_DIR/source-db.json" storage)
        if [[ -n "$SOURCE_STORAGE" ]]; then
            [[ -d "$SOURCE_STORAGE" ]] || die 'Нет OpenCart storage'
            helper paths "$SOURCE_STORAGE" "$TARGET_PATH"
        fi
        db_query -Nse 'SELECT 1;' >/dev/null || die 'Нет административного подключения к локальному MySQL'
        log_success 'Подключения к исходной БД и локальному серверу проверены'
        select_db_server
        choose_db_names
        log_info "Новая БД: $ACTUAL_DB; пользователь: $ACTUAL_USER; пароль сгенерирован"
        if [[ "$CMS" == wordpress ]]; then
            PHP_BIN=$(find_php "${FORCED_PHP:-$(field "$RUN_DIR/source-site.json" php)}")
            log_info "PHP для wp-cli: $PHP_BIN"
        fi
    else
        log_warning 'CMS не определена: копируются только файлы, конфигурация приложения и БД не переносятся'
        if ! $FORCE && ! $DRY_RUN; then read_input answer 'Продолжить копирование только файлов? [y/N]: '; [[ "${answer,,}" == y ]] || die 'Отменено'; fi
    fi
    if $DRY_RUN; then
        log_info '[DRY-RUN] Создание/замена сайта, уникальная БД, подготовка файлов и проверка CMS; без выполнения'
        next_steps
        return 0
    fi
    log_step 'Подготовка сайта в панели'
    if ! $target_exists; then
        log_info "Создаю сайт $TARGET (владелец: $OWNER)"
        create_panel_site
        SITE_CREATED=true
        # Preserve a known ID even if the subsequent metadata refresh fails.
        [[ "$CONTROL_PANEL" == fastpanel ]] || CREATED_SITE_ID=$TARGET
        local attempt
        for attempt in {1..15}; do
            if lookup_site "$TARGET" >"$RUN_DIR/target-site.json"; then
                CREATED_SITE_ID=$(field "$RUN_DIR/target-site.json" id)
                TARGET_PATH=$(canonical "$(field "$RUN_DIR/target-site.json" path)")
                [[ -d "$TARGET_PATH" ]] && break
            else rc=$?; [[ $rc == 3 ]] || die 'Ошибка чтения созданного сайта'; fi
            sleep 1
        done
        [[ -d "$TARGET_PATH" ]] || die 'Панель не создала document root'
        [[ "$(field "$RUN_DIR/target-site.json" owner)" == "$OWNER" ]] || die 'Неожиданный владелец созданного сайта'
        safe_paths "$SOURCE_PATH" "$TARGET_PATH"
        log_success "Сайт создан: $TARGET_PATH"
    else
        log_success "Использую существующий сайт $TARGET; прежняя БД не изменяется"
    fi
    OWNER_GROUP=$(id -gn "$OWNER")
    check_target_home
    check_space
    log_success 'Свободного места достаточно для копии, дампа и восстановления'
    if [[ "$CMS" == wordpress ]]; then prepare_wp_cli; fi
    log_step 'Копирование файлов'
    log_info "$SOURCE_PATH → подготовленная копия для $TARGET"
    prepare_files
    log_success 'Файлы подготовлены; права и внутренние ссылки обработаны'
    if [[ "$CMS" != other ]]; then
        log_step 'Копирование базы данных'
        log_info "Создаю дамп исходной БД $source_db"
        create_dump
        log_success 'Дамп создан; старые DEFINER в SQL-определениях удалены'
        log_info "Создаю БД $ACTUAL_DB и пользователя $ACTUAL_USER через $CONTROL_PANEL"
        if create_panel_db; then DB_CREATED=true
        else
            if db_query --defaults-file="$RUN_DIR/target.cnf" "$ACTUAL_DB" -Nse 'SELECT 1' >/dev/null 2>&1; then DB_CREATED=true; fi
            die 'Ошибка создания новой БД через панель'
        fi
        verify_new_credentials
        log_success 'Новая БД создана; пароль, доступ пользователя и сервер подключения проверены'
        log_info "Импортирую дамп в $ACTUAL_DB"
        # Import as the NEW database user. Definers become that user, not root/source.
        db_query --defaults-file="$RUN_DIR/target.cnf" "$ACTUAL_DB" <"$RUN_DIR/database.sql" 2>>"$LOG_FILE"
        log_success 'Импорт БД завершён'
        log_step 'Обновление конфигурации CMS'
        local config_root="$TARGET_PATH"
        [[ "$CMS" != wordpress ]] || config_root=$STAGE
        helper rewrite "$RUN_DIR/source-db.json" "$STAGE" "$config_root" "$RUN_DIR/target-db.json" "$TARGET" "$STORAGE_PATH"
        if [[ "$CMS" != wordpress ]]; then
            log_success "Конфиг $CMS обновлён и проверен: новая БД, пользователь, пароль и host"
        fi
        # New config and database have been verified before wp-cli is permitted to run.
        if [[ "$CMS" == wordpress ]]; then
            [[ "$(helper read wordpress "$STAGE" | python3 -c 'import json,sys; print(json.load(sys.stdin)["db"])')" == "$ACTUAL_DB" ]] || die 'WordPress указывает не на новую БД'
            log_success 'wp-config.php обновлён и проверен: новая БД, пользователь, пароль и host'
            log_info "wp-cli: заменяю $SOURCE → $TARGET с учётом сериализации"
            run_wp search-replace "$SOURCE" "$TARGET" --all-tables-with-prefix --skip-columns=guid --precise --report-changed-only
            log_success "wp-cli: домен $SOURCE заменён на $TARGET"
            run_wp search-replace "http://$TARGET" "https://$TARGET" --all-tables-with-prefix --skip-columns=guid --precise --report-changed-only
            log_success 'wp-cli: URL нового домена переведены на HTTPS'
            helper rewrite "$RUN_DIR/source-db.json" "$STAGE" "$TARGET_PATH" "$RUN_DIR/target-db.json" "$TARGET" "$STORAGE_PATH"
        fi
    fi
    # Rebase internal symlinks to the final document root after stage-only operations.
    helper symlinks "$STAGE" "$STAGE" "$TARGET_PATH" "$STORAGE_PATH" "$STORAGE_PATH"
    chown -hR "$OWNER:$OWNER_GROUP" "$STAGE"
    log_step 'Сохранение старых файлов и запуск копии'
    log_info 'Сохраняю файлы назначения вне document root и применяю подготовленную копию'
    commit_files
    log_success "Файлы сайта заменены; резервная копия: $BACKUP_DIR"
    # Certificate failure never pretends that the completed file/database copy failed.
    log_step 'SSL и итоговый отчёт'
    request_ssl
    show_summary
    next_steps
}

# Panel adapters. A missing object returns 3; a CLI/read failure returns 1.
detect_control_panel() {
    if [[ -n "$FORCED_PANEL" ]]; then CONTROL_PANEL="$FORCED_PANEL"
    elif [[ -x /usr/local/hestia/bin/v-list-users ]]; then CONTROL_PANEL=hestia
    elif command -v mogwai >/dev/null; then CONTROL_PANEL=fastpanel
    elif [[ -x "$MGRCTL" ]]; then CONTROL_PANEL=ispmanager
    else die 'Панель не обнаружена; укажите --panel'; fi
    export PATH="/usr/local/hestia/bin:$PATH"
}

check_panel_compatibility() {
    local cmd
    case "$CONTROL_PANEL" in
        fastpanel)
            for cmd in 'sites list' 'sites create' 'sites delete' 'users create' 'databases create' 'databases servers list'; do
                # shellcheck disable=SC2086
                mogwai $cmd --help >"$RUN_DIR/panel-cli-help" 2>&1 || {
                    cat "$RUN_DIR/panel-cli-help" >>"$LOG_FILE"
                    die "Нет CLI FastPanel: $cmd"
                }
            done
            ;;
        hestia)
            for cmd in v-list-users v-list-web-domains v-list-web-domain v-add-web-domain v-delete-web-domain v-add-database v-delete-database; do
                command -v "$cmd" >/dev/null || die "Нет Hestia CLI: $cmd"
            done
            ;;
        ispmanager)
            [[ -x "$MGRCTL" ]] || die "Нет mgrctl: $MGRCTL"
            # Use the supported site form. Do not retry a failed mutation with another API.
            "$MGRCTL" -m ispmgr -i site.edit >"$RUN_DIR/isp-site-help" 2>>"$LOG_FILE"
            grep -q site_name "$RUN_DIR/isp-site-help" || die 'В этой версии ispmanager нет поддерживаемой site.edit'
            "$MGRCTL" -m ispmgr -i db.edit >"$RUN_DIR/isp-db-help" 2>>"$LOG_FILE"
            ;;
    esac
}

isp_read() {
    "$MGRCTL" -m ispmgr -o json "$@" >"$RUN_DIR/isp-response" 2>>"$LOG_FILE" || return 1
    helper isp "$RUN_DIR/isp-response"
}

isp_write() {
    "$MGRCTL" -m ispmgr -o json "$@" >"$RUN_DIR/isp-response" 2>>"$LOG_FILE" || return 1
    helper isp "$RUN_DIR/isp-response" >>"$LOG_FILE"
}

lookup_site() {
    local domain="$1" owner name rc matches=0
    case "$CONTROL_PANEL" in
        fastpanel)
            mogwai sites list >"$RUN_DIR/sites-table" 2>>"$LOG_FILE" || return 1
            helper fp-site "$RUN_DIR/sites-table" "$domain"
            ;;
        hestia)
            v-list-users json >"$RUN_DIR/hestia-users" 2>>"$LOG_FILE" || return 1
            helper keys "$RUN_DIR/hestia-users" >"$RUN_DIR/hestia-user-names" || return 1
            while IFS= read -r owner; do
                validate_owner "$owner" || return 1
                v-list-web-domains "$owner" json >"$RUN_DIR/hestia-sites" 2>>"$LOG_FILE" || return 1
                if helper hestia-site "$RUN_DIR/hestia-sites" "$domain" "$owner" >"$RUN_DIR/hestia-match"; then
                    matches=$((matches + 1))
                    # Individual listing contains the real/custom DOCUMENT_ROOT.
                    name=$(helper field "$RUN_DIR/hestia-match" name) || return 1
                    v-list-web-domain "$owner" "$name" json >"$RUN_DIR/hestia-site" 2>>"$LOG_FILE" || return 1
                    helper hestia-site "$RUN_DIR/hestia-site" "$name" "$owner" >"$RUN_DIR/site-match" || return 1
                else rc=$?; [[ $rc == 3 ]] || return 1; fi
            done <"$RUN_DIR/hestia-user-names"
            [[ $matches -le 1 ]] || { log_error 'Домен найден у нескольких владельцев'; return 1; }
            [[ $matches == 1 ]] || return 3
            cat "$RUN_DIR/site-match"
            ;;
        ispmanager)
            isp_read webdomain >"$RUN_DIR/isp-sites" || return 1
            name=$(helper isp-record "$RUN_DIR/isp-sites" "$domain") || return $?
            isp_read site.edit "elid=$name" >"$RUN_DIR/isp-site" || return 1
            helper isp-record "$RUN_DIR/isp-site"
            ;;
    esac
}

select_db_server() {
    local choice count
    DB_SERVER=''
    if [[ "$CONTROL_PANEL" == fastpanel ]]; then
        mogwai databases servers list >"$RUN_DIR/db-servers" 2>>"$LOG_FILE"
        helper fp-servers "$RUN_DIR/db-servers" >"$RUN_DIR/local-db-servers"
        count=$(wc -l <"$RUN_DIR/local-db-servers")
        if [[ $count == 1 ]]; then read -r DB_SERVER <"$RUN_DIR/local-db-servers"
        else
            cat "$RUN_DIR/db-servers" >&2
            read_input choice 'ID локального MySQL-сервера: '
            grep -Fxq -- "$choice" "$RUN_DIR/local-db-servers" || die 'Нужен ID доступного локального MySQL-сервера'
            DB_SERVER="$choice"
        fi
    fi
}

create_panel_site() {
    local mode ver
    case "$CONTROL_PANEL" in
        fastpanel)
            if ! id "$OWNER" >/dev/null 2>&1; then
                log_info "Создаю пользователя FastPanel $OWNER"
                USER_PASS=$(random_hex)
                mogwai users create "--username=$OWNER" "--password=$USER_PASS" >>"$LOG_FILE" 2>&1 || return 1
                USER_CREATED=true
                log_success "Пользователь $OWNER создан; пароль будет в итоговом отчёте"
            fi
            local args=(sites create "--server-name=$TARGET" "--owner=$OWNER" "--ip=$TARGET_IP" "--alias=www.$TARGET")
            mode=$(helper field "$RUN_DIR/source-site.json" handler)
            ver=$(helper field "$RUN_DIR/source-site.json" php)
            case "$mode" in cgi|fcgi|php_fpm|mpm_itk) ;; *) die "Неподдерживаемый PHP handler FastPanel: $mode";; esac
            args+=("--handler=$mode")
            [[ -z "$ver" || "$ver" == '-' ]] || args+=("--handler_version=$ver")
            mogwai "${args[@]}" >>"$LOG_FILE" 2>&1
            ;;
        hestia)
            v-add-web-domain "$OWNER" "$TARGET" "$TARGET_IP" yes >>"$LOG_FILE" 2>&1
            SITE_CREATED=true CREATED_SITE_ID="$TARGET"
            mode=$(helper field "$RUN_DIR/source-site.json" handler)
            if [[ -n "$mode" && "$mode" != default && "$mode" != '-' ]]; then
                command -v v-change-web-domain-backend-tpl >/dev/null || die 'Нет команды установки PHP backend Hestia'
                v-change-web-domain-backend-tpl "$OWNER" "$TARGET" "$mode" yes >>"$LOG_FILE" 2>&1
            fi
            ;;
        ispmanager)
            local args=(site.edit sok=ok "site_name=$TARGET" "site_owner=$OWNER" "site_ipaddrs=$TARGET_IP" "site_aliases=www.$TARGET" site_ssl_cert=ssl_not_used lp_db_source=db_not_use)
            mode=$(helper field "$RUN_DIR/source-site.json" handler)
            ver=$(helper field "$RUN_DIR/source-site.json" php)
            [[ -z "$mode" ]] || args+=("site_php_mode=$mode")
            if [[ -n "$ver" ]]; then
                case "$mode" in
                    php_mode_cgi) args+=("site_php_cgi_version=$ver");;
                    php_mode_fcgi*) args+=("site_php_fpm_version=$ver");;
                    php_mode_mod) args+=("site_php_apache_version=$ver");;
                esac
            fi
            isp_write "${args[@]}"
            ;;
    esac
}

delete_panel_user() {
    # Older mogwai versions do not expose user removal. Never use userdel behind
    # the panel's back or guess a user ID. Leave a clearly reported account instead.
    local help
    help=$(mogwai users delete --help 2>/dev/null) || return 1
    [[ "$help" == *'--username'* ]] || return 1
    mogwai users delete "--username=$OWNER" >>"$LOG_FILE" 2>&1
}

create_panel_db() {
    case "$CONTROL_PANEL" in
        fastpanel)
            mogwai databases create "--server=$DB_SERVER" -n "$DB_NAME" -o "$OWNER" -s "$TARGET" \
                -c utf8mb4 -u "$DB_USER" -p "$DB_PASS" >>"$LOG_FILE" 2>&1
            ;;
        hestia)
            v-add-database "$OWNER" "$DB_NAME" "$DB_USER" "$DB_PASS" mysql localhost utf8mb4 >>"$LOG_FILE" 2>&1
            ;;
        ispmanager)
            isp_write db.edit sok=ok "name=$DB_NAME" "owner=$OWNER" type=mysql user=new \
                "username=$DB_USER" "password=$DB_PASS" "confirm=$DB_PASS" charset=utf8mb4
            ;;
    esac
}

delete_panel_site() {
    # Only called for a site created in this run, using its confirmed panel ID.
    [[ -n "$CREATED_SITE_ID" ]] || return 1
    case "$CONTROL_PANEL" in
        fastpanel) mogwai sites delete "--id=$CREATED_SITE_ID" >>"$LOG_FILE" 2>&1;;
        hestia) v-delete-web-domain "$OWNER" "$TARGET" >>"$LOG_FILE" 2>&1;;
        ispmanager) isp_write webdomain.delete "elid=$CREATED_SITE_ID" remove_directory=on confirm=on sok=ok;;
    esac
}

delete_panel_db() {
    case "$CONTROL_PANEL" in
        hestia) v-delete-database "$OWNER" "$ACTUAL_DB" >>"$LOG_FILE" 2>&1;;
        ispmanager)
            # db identifiers are database->server, not just the database name.
            isp_read db >"$RUN_DIR/isp-dbs" || return 1
            local key
            key=$(python3 - "$RUN_DIR/isp-dbs" "$ACTUAL_DB" <<'PY'
import json,sys
d=json.load(open(sys.argv[1])).get('elem',[])
def s(v):
    if isinstance(v,list): return s(v[0]) if v else ''
    if isinstance(v,dict): return s(v.get('$',''))
    return str(v)
rows=[r for r in d if s(r.get('name',''))==sys.argv[2]]
if len(rows)!=1: sys.exit(1)
print(s(rows[0].get('pair',rows[0].get('key',''))))
PY
            ) || return 1
            [[ -n "$key" ]] || return 1
            isp_write db.delete "elid=$key" sok=ok
            ;;
        fastpanel)
            # Not all mogwai versions have databases delete. Never guess its ID.
            if mogwai databases delete --help >/dev/null 2>&1; then
                mogwai databases list >"$RUN_DIR/db-list" 2>>"$LOG_FILE" || return 1
                helper table "$RUN_DIR/db-list" >"$RUN_DIR/db-list.json" || return 1
                local dbid
                dbid=$(python3 - "$RUN_DIR/db-list.json" "$ACTUAL_DB" <<'PY'
import json,sys
r=[x for x in json.load(open(sys.argv[1])) if x.get('NAME')==sys.argv[2]]
if len(r)!=1: sys.exit(1)
print(r[0]['ID'])
PY
                ) || return 1
                mogwai databases delete "--id=$dbid" >>"$LOG_FILE" 2>&1
            else
                # Names are newly generated, prechecked and restricted to [a-z0-9_].
                db_query -e "DROP DATABASE IF EXISTS \`$ACTUAL_DB\`; DROP USER IF EXISTS '$ACTUAL_USER'@'localhost';" >>"$LOG_FILE" 2>&1 || return 1
                mogwai databases sync >>"$LOG_FILE" 2>&1
            fi
            ;;
    esac
}

request_ssl() {
    SSL_STATUS=skipped
    if $NO_SSL; then log_info 'SSL: пропущен по --no-ssl'; return 0; fi
    if ! $DNS_OK || $DNS_SKIP; then log_info 'SSL: запрос не выполняется, DNS не подтверждён'; return 0; fi
    log_info "Запрашиваю Let's Encrypt для $TARGET"
    local email="admin@$TARGET"
    case "$CONTROL_PANEL" in
        fastpanel)
            if mogwai certificates create-le "--server-name=$TARGET" "--email=$email" >>"$LOG_FILE" 2>&1; then SSL_STATUS=requested; fi;;
        hestia)
            if v-add-letsencrypt-domain "$OWNER" "$TARGET" '' no >>"$LOG_FILE" 2>&1; then SSL_STATUS=issued; fi;;
        ispmanager)
            if isp_write letsencrypt.generate sok=ok "domain_name=$TARGET" "email=$email" "username=$OWNER" "crtname=${TARGET}_le" "domain=$TARGET"; then SSL_STATUS=requested; fi;;
    esac
    if [[ "$SSL_STATUS" == skipped ]]; then
        SSL_STATUS=failed
        log_warning "SSL не выпущен. После проверки DNS выпустите сертификат в панели. Лог: $LOG_FILE"
    elif [[ "$SSL_STATUS" == issued ]]; then log_success "SSL выпущен для $TARGET"
    else log_success 'Запрос SSL принят панелью; завершение выпуска проверьте в панели'
    fi
}

helper() {
    python3 - "$@" <<'COPY_SITE_PYTHON'
"""Embedded helper: PHP is parsed as text, never executed."""
import ipaddress
import json
import os
import re
import sys
from pathlib import Path


def fail(message):
    raise ValueError(message)


def tokens(text):
    result = []
    pattern = re.compile(r"\s+|/\*.*?\*/|//[^\n]*|\#[^\n]*|'(?:\\.|[^'\\])*'|\"(?:\\.|[^\"\\])*\"|\$[A-Za-z_][\w]*|[A-Za-z_][\w]*|[0-9]+|=>|.", re.S)
    for m in pattern.finditer(text):
        s = m.group()
        if s.isspace() or s.startswith(('/*', '//', '#')):
            continue
        result.append((s, m.start(), m.end()))
    return result


def unquote(s):
    if len(s) < 2 or s[0] not in "'\"" or s[-1] != s[0]:
        fail('Expected a PHP string literal')
    quote, value = s[0], s[1:-1]
    if quote == "'":
        return re.sub(r"\\([\\'])", r'\1', value)
    if re.search(r'(?<!\\)(?:\\\\)*\$', value):
        fail('Interpolated PHP strings are not supported')
    escapes = {'n': '\n', 'r': '\r', 't': '\t', 'v': '\v', 'e': '\x1b', 'f': '\f', '\\': '\\', '$': '$', '"': '"'}
    return re.sub(r'\\([nrtvef\\$" ]|x[0-9a-fA-F]{1,2}|[0-7]{1,3})',
                  lambda m: chr(int(m[1][1:], 16)) if m[1].startswith('x') else chr(int(m[1], 8)) if m[1][0].isdigit() else escapes.get(m[1], '\\' + m[1]), value)


def literal(value):
    return "'" + str(value).replace('\\', '\\\\').replace("'", "\\'") + "'"


def expression(items, constants, file):
    ts = [t[0] for t in items]
    i = 0

    def atom():
        nonlocal i
        if i >= len(ts):
            fail('Incomplete PHP expression')
        s = ts[i]
        i += 1
        if s.startswith(("'", '"')):
            return unquote(s)
        if s.isdigit():
            return s
        if s == '__DIR__':
            return str(Path(file).parent)
        if s == '__FILE__':
            return str(file)
        if s == 'DIRECTORY_SEPARATOR':
            return '/'
        if s in constants:
            return constants[s]
        if s.lower() == 'dirname' and i < len(ts) and ts[i] == '(':
            i += 1
            v = concat()
            if i >= len(ts) or ts[i] != ')':
                fail('Unsupported dirname expression')
            i += 1
            return str(Path(v).parent)
        if s == '(':
            v = concat()
            if i >= len(ts) or ts[i] != ')':
                fail('Unbalanced PHP expression')
            i += 1
            return v
        fail('Dynamic PHP configuration: ' + s)

    def concat():
        nonlocal i
        v = atom()
        while i < len(ts) and ts[i] == '.':
            i += 1
            v += atom()
        return v

    value = concat()
    if i != len(ts):
        fail('Unsupported PHP expression')
    if '\x00' in value:
        fail('NUL in configuration')
    return value


def parse(file, logical_file=None):
    text = Path(file).read_text(encoding='utf-8-sig')
    ts = tokens(text)
    entries, constants = {}, {}

    def save(key, start, end):
        if start >= end:
            fail('Empty value: ' + key)
        if key in entries:
            fail('Ambiguous duplicate configuration key: ' + key)
        try:
            val = expression(ts[start:end], constants, logical_file or file)
        except ValueError:
            val = None
        entries[key] = (ts[start][1], ts[end - 1][2], val)
        if val is not None:
            constants[key] = val

    for i, t in enumerate(ts):
        if t[0].lower() == 'define' and i + 4 < len(ts) and ts[i + 1][0] == '(' and ts[i + 3][0] == ',':
            try:
                key = unquote(ts[i + 2][0])
            except ValueError:
                continue
            j, depth = i + 4, 0
            while j < len(ts):
                s = ts[j][0]
                if depth == 0 and s in (')', ','):
                    break
                depth += (s in ('(', '[')) - (s in (')', ']'))
                j += 1
            if key.startswith(('DB', 'DIR_', 'HTTP_', 'HTTPS_', 'WP_')) or key == 'ABSPATH':
                save(key, i + 4, j)
        elif t[0].startswith('$') and i + 1 < len(ts) and ts[i + 1][0] == '=':
            key = t[0][1:]
            if key not in ('db', 'user', 'password', 'host', 'dbprefix', 'live_site', 'log_path', 'tmp_path', 'table_prefix'):
                continue
            j, depth = i + 2, 0
            while j < len(ts):
                s = ts[j][0]
                if depth == 0 and s == ';':
                    break
                depth += (s in ('(', '[')) - (s in (')', ']'))
                j += 1
            save(key, i + 2, j)
        elif t[0].startswith(("'", '"')) and i + 1 < len(ts) and ts[i + 1][0] == '=>':
            if unquote(t[0]) == 'http_home_url':
                j, depth = i + 2, 0
                while j < len(ts):
                    s = ts[j][0]
                    if depth == 0 and s in (',', ')', ']'):
                        break
                    depth += (s in ('(', '[')) - (s in (')', ']'))
                    j += 1
                save('http_home_url', i + 2, j)
    return text, entries


KEYS = {
    'wordpress': ('DB_NAME', 'DB_USER', 'DB_PASSWORD', 'DB_HOST'),
    'dle': ('DBNAME', 'DBUSER', 'DBPASS', 'DBHOST'),
    'joomla': ('db', 'user', 'password', 'host'),
    'opencart': ('DB_DATABASE', 'DB_USERNAME', 'DB_PASSWORD', 'DB_HOSTNAME'),
}


def cms_files(cms, root):
    if cms == 'wordpress':
        return [root / 'wp-config.php']
    if cms == 'dle':
        return [root / 'engine/data/dbconfig.php', root / 'engine/data/config.php']
    if cms == 'joomla':
        return [root / 'configuration.php']
    if cms == 'opencart':
        files = [root / 'config.php']
        # Supports renamed admin directories; no recursive walk into extensions.
        files += sorted(p for p in root.glob('*/config.php') if (p.parent / 'index.php').is_file() and (p.parent / 'controller').is_dir())
        if (root / 'admin/config.php').is_file() and root / 'admin/config.php' not in files:
            files.append(root / 'admin/config.php')
        return files
    return []


def under(path, parent):
    return path == parent or parent in path.parents


def read_cms(cms, root):
    root = Path(root).resolve()
    files = cms_files(cms, root)
    if not files or not files[0].is_file():
        fail('CMS configuration missing')
    parsed = [(f, parse(f)[1]) for f in files if f.is_file()]
    fields = KEYS[cms]
    values = []
    for key in fields:
        entry = parsed[0][1].get(key)
        if not entry or entry[2] is None:
            fail('Cannot safely read ' + key + '; use a static configuration')
        values.append(entry[2])
    db, user, password, host = values
    if not db or not user or not host:
        fail('Empty database name/user/host')
    if not re.fullmatch(r'[A-Za-z0-9_$-]{1,64}', db):
        fail('Unsupported source database identifier')
    prefix_key = 'table_prefix' if cms == 'wordpress' else 'dbprefix'
    prefix = parsed[0][1].get(prefix_key, (0, 0, ''))[2]
    if cms == 'wordpress' and (not prefix or not re.fullmatch(r'[A-Za-z0-9_]+', prefix)):
        fail('Cannot safely read WordPress table prefix')
    storage = ''
    if cms == 'opencart':
        for file, entries in parsed:
            if [entries.get(k, (0, 0, None))[2] for k in fields] != values:
                fail('OpenCart configurations use different database credentials')
            entry = entries.get('DIR_STORAGE')
            if entry and entry[2] is None:
                fail('Dynamic OpenCart DIR_STORAGE is not supported')
            if entry:
                candidate = Path(entry[2]).resolve()
                if not under(candidate, root):
                    if storage and storage != str(candidate):
                        fail('Different OpenCart storage directories')
                    if str(candidate) in ('/', '/var', '/var/www', '/home') or under(root, candidate):
                        fail('Unsafe OpenCart storage directory')
                    storage = str(candidate)
        for file, entries in parsed:
            for key, entry in entries.items():
                if key.startswith('DIR_'):
                    if entry[2] is None:
                        fail('Dynamic OpenCart path: ' + key)
                    p = Path(entry[2]).resolve()
                    if not under(p, root) and not (storage and under(p, Path(storage))):
                        fail('Unmapped external OpenCart path: ' + key)
    port = parsed[0][1].get('DB_PORT', (0, 0, ''))[2] or ''
    paths = {}
    if cms == 'wordpress':
        for key in ('ABSPATH', 'WP_CONTENT_DIR', 'WP_PLUGIN_DIR', 'WPMU_PLUGIN_DIR'):
            if key in parsed[0][1]:
                val = parsed[0][1][key][2]
                if val is None or not under(Path(val).resolve(), root):
                    fail('Unsupported external/dynamic WordPress path: ' + key)
                paths[key] = val
    return dict(cms=cms, root=str(root), db=db, user=user, password=password, host=host, port=port,
                prefix=prefix, storage=storage, paths=paths, files=[str(f.relative_to(root)) for f, _ in parsed])


def rewrite(info, stage, target, credentials, domain, storage):
    cms, root = info['cms'], Path(info['root'])
    target, stage = Path(target), Path(stage)
    fields = KEYS[cms]
    for rel in info['files']:
        f = stage / rel
        text, entries = parse(f, root / rel)
        replacements = dict(zip(fields, (credentials['db'], credentials['user'], credentials['password'], 'localhost')))
        if cms == 'wordpress':
            replacements.update(WP_HOME='https://' + domain, WP_SITEURL='https://' + domain)
            for key, val in info.get('paths', {}).items():
                replacements[key] = str(target / Path(val).resolve().relative_to(root)) + ('/' if val.endswith('/') else '')
        elif cms == 'dle':
            replacements['http_home_url'] = 'https://' + domain + '/'
        elif cms == 'joomla':
            replacements['live_site'] = 'https://' + domain
            for key, fallback in (('log_path', 'administrator/logs'), ('tmp_path', 'tmp')):
                original = entries.get(key, (0, 0, None))[2]
                p = Path(original).resolve() if original else None
                relative = p.relative_to(root) if p and under(p, root) else Path(fallback)
                replacements[key] = str(target / relative)
                (stage / relative).mkdir(parents=True, exist_ok=True)
        elif cms == 'opencart':
            admin = Path(rel).parent.as_posix()
            suffix = '' if admin == '.' else admin + '/'
            replacements.update(HTTP_SERVER='https://' + domain + '/' + suffix, HTTPS_SERVER='https://' + domain + '/' + suffix,
                                HTTP_CATALOG='https://' + domain + '/', HTTPS_CATALOG='https://' + domain + '/', DB_PORT='3306')
            for key, (_, _, val) in entries.items():
                if key.startswith('DIR_'):
                    if val is None:
                        fail('Dynamic path: ' + key)
                    p = Path(val).resolve()
                    if under(p, root):
                        dest = target / p.relative_to(root)
                    elif info['storage'] and under(p, Path(info['storage'])) and storage:
                        dest = Path(storage) / p.relative_to(info['storage'])
                    else:
                        fail('Unmapped path: ' + key)
                    replacements[key] = str(dest) + ('/' if val.endswith('/') else '')
        if cms != 'dle' or rel.endswith('dbconfig.php'):
            if any(k not in entries for k in fields):
                fail('Required configuration keys missing: ' + rel)
        edits = [(entries[k][0], entries[k][1], literal(v)) for k, v in replacements.items() if k in entries]
        for start, end, value in sorted(edits, reverse=True):
            text = text[:start] + value + text[end:]
        with f.open('w', encoding='utf-8', newline='\n') as output:
            output.write(text)
        # Verify the exact scalar values without running CMS code.
        check = parse(f, root / rel)[1]
        for key, value in replacements.items():
            if key in entries and check[key][2] != value:
                fail('Configuration verification failed: ' + key)
        os.chmod(f, 0o640)


def table(file):
    lines = [s.expandtabs(8) for s in Path(file).read_text().splitlines() if s.strip()]
    if not lines:
        fail('Empty panel list: cannot distinguish failure from absence')
    heads = list(re.finditer(r'\S+', lines[0]))
    names = [h.group().upper() for h in heads]
    records = []
    for line in lines[1:]:
        if set(line.strip()) <= set('-+= '):
            continue
        row = {name: line[heads[i].start():heads[i + 1].start() if i + 1 < len(heads) else None].strip() for i, name in enumerate(names)}
        if not row.get('ID', '').isdigit():
            fail('Unsupported panel table layout')
        records.append(row)
    return records


def mysql_defaults(info, file):
    host = info['host']
    port = str(info.get('port') or '')
    socket = ''
    if host.startswith('localhost:/'):
        socket, host = host[len('localhost:'):], 'localhost'
    elif re.fullmatch(r'[^:]+:[0-9]+', host):
        host, port = host.rsplit(':', 1)
    elif host.startswith('[') and ']' in host:
        suffix = host[host.index(']') + 1:]
        host = host[1:host.index(']')]
        if suffix:
            port = suffix[1:] if suffix.startswith(':') else suffix
    if port and (not port.isdigit() or not 1 <= int(port) <= 65535):
        fail('Invalid database port')
    def esc(s):
        return '"' + str(s).replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n').replace('\r', '\\r') + '"'
    data = '[client]\n' + ''.join(k + '=' + esc(v) + '\n' for k, v in [('user', info['user']), ('password', info['password']), ('host', host)] + ([('port', port)] if port else []) + ([('socket', socket)] if socket else []))
    Path(file).write_text(data)
    os.chmod(file, 0o600)


def sanitize_dump(file, source, target):
    # Streaming SQL lexer: never replace DEFINER-like text inside INSERT data,
    # strings, quoted identifiers or non-executable comments.
    destination = str(file) + '.sanitized'
    state = ''
    defin = re.compile(r"DEFINER\s*=\s*(?:`(?:``|[^`])*`|'(?:\\.|[^'])*'|[\w.-]+)\s*@\s*(?:`(?:``|[^`])*`|'(?:\\.|[^'])*'|[\w.%:-]+)\s*", re.I)
    with open(file, encoding='utf-8', errors='surrogateescape') as inp, open(destination, 'w', encoding='utf-8', errors='surrogateescape', newline='') as out:
        for line in inp:
            i = 0
            while i < len(line):
                c = line[i]
                if state in ("'", '"'):
                    out.write(c)
                    if c == '\\' and i + 1 < len(line):
                        i += 1
                        out.write(line[i])
                    elif c == state:
                        if i + 1 < len(line) and line[i + 1] == state:
                            i += 1
                            out.write(line[i])
                        else:
                            state = ''
                    i += 1
                    continue
                if state == 'comment':
                    if line.startswith('*/', i):
                        out.write('*/'); i += 2; state = ''
                    else:
                        out.write(c); i += 1
                    continue
                if line.startswith('-- ', i) or c == '#':
                    out.write(line[i:]); break
                if line.startswith('/*', i) and not line.startswith('/*!', i):
                    state = 'comment'; out.write('/*'); i += 2; continue
                if c in ("'", '"'):
                    state = c; out.write(c); i += 1; continue
                m = defin.match(line, i) if (i == 0 or not (line[i - 1].isalnum() or line[i - 1] == '_')) else None
                if m:
                    i = m.end(); continue
                if c == '`':
                    m = re.match(r'`(?:``|[^`])*`', line[i:])
                    if not m:
                        fail('Multiline quoted identifier in dump')
                    token = m.group()
                    after = line[i + len(token):]
                    before = line[:i]
                    if token == '`' + source.replace('`', '``') + '`' and (re.match(r'\s*\.', after) or re.search(r'\bUSE\s*$', before, re.I)):
                        token = '`' + target + '`'
                    out.write(token); i += len(m.group()); continue
                out.write(c); i += 1
    os.replace(destination, file)


def main(args):
    mode, *a = args
    if mode == 'read':
        print(json.dumps(read_cms(*a), ensure_ascii=False))
    elif mode == 'field':
        data = json.loads(Path(a[0]).read_text())
        for key in a[1].split('.'):
            data = data[int(key)] if isinstance(data, list) else data[key]
        print(data if isinstance(data, (str, int)) else json.dumps(data))
    elif mode == 'keys':
        print('\n'.join(json.loads(Path(a[0]).read_text()).keys()))
    elif mode == 'fp-site':
        found = [r for r in table(a[0]) if r.get('SERVER_NAME', '').lower() == a[1] or a[1] in r.get('ALIASES', '').replace(',', ' ').split()]
        if not found:
            sys.exit(3)
        if len(found) != 1:
            fail('Ambiguous FASTPANEL site')
        r = found[0]
        if not re.fullmatch(r'[a-z_][a-z0-9_-]{0,31}', r.get('OWNER', '')) or not r.get('DOCUMENT_ROOT', '').startswith('/'):
            fail('Unsupported FASTPANEL site table layout')
        print(json.dumps(dict(name=r['SERVER_NAME'].lower(), owner=r['OWNER'], path=r['DOCUMENT_ROOT'], id=r['ID'],
                              handler=r.get('MODE', ''), php=r.get('PHP_VERSION', ''), ip=r.get('IPS', '').split(',')[0].split()[0])))
    elif mode == 'fp-servers':
        rows = [r for r in table(a[0]) if r.get('TYPE', '').lower() in ('mysql', 'mariadb') and r.get('LOCAL', '').lower() in ('true', 'yes', '1') and r.get('AVAIL', 'true').lower() not in ('false', 'no', '0')]
        if not rows:
            fail('No available local MySQL server in FASTPANEL')
        print('\n'.join(r['ID'] for r in rows))
    elif mode == 'hestia-site':
        data = json.loads(Path(a[0]).read_text())
        matches = [(k, v) for k, v in data.items() if k.lower() == a[1] or a[1] in v.get('ALIAS', '').replace(',', ' ').split()]
        if not matches:
            sys.exit(3)
        name, r = matches[0]
        path = r.get('DOCUMENT_ROOT') or '/home/' + a[2] + '/web/' + name + '/public_html'
        backend = r.get('BACKEND', '')
        version = re.search(r'(?:PHP[-_]?)?([0-9]+)[_.]([0-9]+)', backend, re.I)
        if not version:
            version = re.fullmatch(r'PHP[-_]?([0-9])([0-9])', backend, re.I)
        php = '.'.join(version.groups()) if version else backend
        print(json.dumps(dict(name=name, owner=a[2], path=path, id=name, handler=backend, php=php, ip=r['IP'])))
    elif mode == 'isp-record':
        doc = json.loads(Path(a[0]).read_text())
        def scalar(v):
            if isinstance(v, list):
                return scalar(v[0]) if v else ''
            if isinstance(v, dict):
                return scalar(v.get('$', ''))
            return str(v)
        def get(r, *keys):
            return next((scalar(r[k]) for k in keys if k in r and scalar(r[k])), '')
        if len(a) > 1:
            rows = doc.get('elem', [])
            rows = rows if isinstance(rows, list) else [rows]
            matches = [r for r in rows if get(r, 'name', 'site_name') == a[1] or a[1] in get(r, 'aliases', 'site_aliases').replace(',', ' ').split()]
            if not matches:
                sys.exit(3)
            print(get(matches[0], 'name', 'site_name'))
        else:
            owner, name = get(doc, 'site_owner', 'owner'), get(doc, 'site_name', 'name')
            path = get(doc, 'site_home', 'home', 'path')
            if not path.startswith('/'):
                import pwd
                path = str(Path(pwd.getpwnam(owner).pw_dir) / path)
            handler = get(doc, 'site_php_mode')
            php_key = 'site_php_fpm_version' if handler.startswith('php_mode_fcgi') else 'site_php_cgi_version' if handler == 'php_mode_cgi' else 'site_php_apache_version'
            php = get(doc, php_key)
            print(json.dumps(dict(name=name, owner=owner, path=path, id=name, handler=handler, php=php,
                                  ip=get(doc, 'site_ipaddrs', 'ip').replace(',', ' ').split()[0])))
    elif mode == 'rewrite':
        rewrite(json.loads(Path(a[0]).read_text()), a[1], a[2], json.loads(Path(a[3]).read_text()), a[4], a[5])
    elif mode == 'table':
        print(json.dumps(table(a[0])))
    elif mode == 'defaults':
        mysql_defaults(json.loads(Path(a[0]).read_text()), a[1])
    elif mode == 'sanitize':
        sanitize_dump(*a)
    elif mode == 'credentials':
        print(json.dumps(dict(db=a[0], user=a[1], password=os.environ['COPY_SITE_PASSWORD'], host='localhost')))
    elif mode == 'paths':
        src, dst = (Path(s).resolve() for s in a)
        if src == dst or under(src, dst) or under(dst, src):
            fail('Source and target paths must not coincide or contain each other')
        if str(dst) in ('/', '/var', '/var/www', '/home'):
            fail('Unsafe target root')
    elif mode == 'symlinks':
        stage, source, target = map(Path, a[:3])
        old_storage, new_storage = a[3:]
        for base, dirs, files in os.walk(stage, followlinks=False):
            for name in dirs + files:
                p = Path(base) / name
                if not p.is_symlink():
                    continue
                original = source / p.relative_to(stage)
                resolved = (original.parent / os.readlink(p)).resolve()
                if under(resolved, source):
                    dest = target / resolved.relative_to(source)
                elif old_storage and new_storage and under(resolved, Path(old_storage)):
                    dest = Path(new_storage) / resolved.relative_to(old_storage)
                else:
                    fail('External symlink requires a separate migration: ' + str(original))
                p.unlink()
                p.symlink_to(str(dest))
    elif mode == 'isp':
        def dec(x):
            if isinstance(x, dict):
                if set(x) == {'$'}:
                    return x['$']
                return {k: dec(v) for k, v in x.items()}
            if isinstance(x, list):
                return [dec(v) for v in x]
            return x
        data = dec(json.loads(Path(a[0]).read_text()))
        doc = data.get('doc', data)
        if 'error' in doc:
            fail('ispmanager returned an API error')
        print(json.dumps(doc))
    elif mode == 'dns':
        expected = ipaddress.ip_address(a[0])
        ips = {ipaddress.ip_address(s) for s in Path(a[1]).read_text().split() if re.fullmatch(r'[0-9.]+|[0-9a-fA-F:]+', s)}
        if not ips or ips != {expected}:
            fail('DNS must resolve only to the selected server IP')
    else:
        fail('Unknown helper mode')


if __name__ == '__main__':
    try:
        main(sys.argv[1:])
    except (ValueError, KeyError, OSError, IndexError) as error:
        print('copy_site: ' + str(error), file=sys.stderr)
        sys.exit(1)

COPY_SITE_PYTHON
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
