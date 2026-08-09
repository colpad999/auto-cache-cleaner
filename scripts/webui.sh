#!/system/bin/sh

# Backend for KernelSU WebUI. Keep it dependency-light for Android /system/bin/sh.

MODID="auto_cache_cleaner"
SCRIPT_DIR="${0%/*}"
MODDIR="$(cd "$SCRIPT_DIR/.." 2>/dev/null && pwd)"
[ -n "$MODDIR" ] || MODDIR="/data/adb/modules/$MODID"

CONFIG_DIR="$MODDIR/config"
SETTINGS_FILE="$CONFIG_DIR/settings.conf"
WHITELIST_FILE="$CONFIG_DIR/whitelist.txt"
BLACKLIST_FILE="$CONFIG_DIR/blacklist.txt"
DAEMON="$MODDIR/scripts/cacheclean_daemon.sh"

DATA_DIR="/data/adb/$MODID"
RUN_DIR="$DATA_DIR/run"
LOG_DIR="$DATA_DIR/logs"
LOG_FILE="$LOG_DIR/daemon.log"
SERVICE_LOG="$LOG_DIR/service.log"
PID_FILE="$RUN_DIR/daemon.pid"
TARGETS_FILE="$RUN_DIR/targets.list"

CORE_DENY_PACKAGES="
com.android.systemui
com.android.providers.downloads
com.android.providers.media.module
com.google.android.gms
com.google.android.gsf
com.android.vending
com.miui.home
com.miui.securitycenter
"

mkdir -p "$CONFIG_DIR" "$RUN_DIR" "$LOG_DIR" 2>/dev/null

json_escape() {
  awk '
    BEGIN { ORS = "" }
    {
      if (NR > 1) printf "\\n"
      gsub(/\\/, "\\\\")
      gsub(/"/, "\\\"")
      gsub(/\t/, "\\t")
      gsub(/\r/, "\\r")
      printf "%s", $0
    }
  ' 2>/dev/null
}

json_string() {
  printf '"'
  printf '%s' "$1" | json_escape
  printf '"'
}

json_bool() {
  [ "$1" = "1" ] || [ "$1" = "true" ] && printf 'true' || printf 'false'
}

ok_json() {
  printf '{"ok":true'
  [ -n "$1" ] && printf ',"message":' && json_string "$1"
  printf '}\n'
}

error_json() {
  printf '{"ok":false,"message":'
  json_string "$1"
  printf '}\n'
  exit 1
}

valid_pkg() {
  case "$1" in
    ''|*[!A-Za-z0-9_abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.]*|*..*|.*|*.) return 1 ;;
  esac
  printf '%s\n' "$1" | awk '/^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/ { found = 1 } END { exit(found ? 0 : 1) }'
}

as_uint() {
  value="$1"
  default="$2"
  minimum="$3"
  maximum="$4"

  case "$value" in
    ''|*[!0-9]*) value="$default" ;;
  esac
  [ "$value" -lt "$minimum" ] && value="$minimum"
  [ "$value" -gt "$maximum" ] && value="$maximum"
  printf '%s\n' "$value"
}

conf_get() {
  key="$1"
  default="$2"

  [ -r "$SETTINGS_FILE" ] || {
    printf '%s\n' "$default"
    return 0
  }

  value="$(
    awk -F= -v wanted="$key" '
      /^[ \t]*#/ || /^[ \t]*$/ { next }
      {
        name = $1
        gsub(/^[ \t]+|[ \t]+$/, "", name)
        if (name == wanted) {
          val = substr($0, index($0, "=") + 1)
          sub(/[ \t]*#.*/, "", val)
          gsub(/\r$/, "", val)
          gsub(/^[ \t]+|[ \t]+$/, "", val)
          print val
        }
      }
    ' "$SETTINGS_FILE" 2>/dev/null | tail -n 1
  )"

  [ -n "$value" ] || value="$default"
  printf '%s\n' "$value"
}

load_config() {
  ENABLED="$(as_uint "$(conf_get enabled 1)" 1 0 1)"

  MODE="$(conf_get mode whitelist)"
  case "$MODE" in
    whitelist|blacklist) ;;
    *) MODE="whitelist" ;;
  esac

  TARGET_SCOPE="$(conf_get target_scope user)"
  case "$TARGET_SCOPE" in
    user|system|all) ;;
    *) TARGET_SCOPE="user" ;;
  esac

  SCAN_INTERVAL="$(as_uint "$(conf_get scan_interval_seconds 5)" 5 3 300)"
  CLEAN_DELAY="$(as_uint "$(conf_get clean_delay_seconds 15)" 15 5 3600)"
  TARGET_REFRESH_SECONDS="$(as_uint "$(conf_get target_refresh_seconds 60)" 60 10 3600)"
  INCLUDE_CODE_CACHE="$(as_uint "$(conf_get include_code_cache 1)" 1 0 1)"
  INCLUDE_EXTERNAL_CACHE="$(as_uint "$(conf_get include_external_cache 0)" 0 0 1)"
  LOG_MAX_KB="$(as_uint "$(conf_get log_max_kb 256)" 256 32 4096)"
}

write_settings() {
  tmp="$SETTINGS_FILE.$$"

  {
    printf '%s\n' '# Auto Cache Cleaner settings'
    printf '%s\n' '# Edit from KSU WebUI, or edit this file manually.'
    printf '\n'
    printf '%s\n' '# 1 = active, 0 = paused. You can also create config/disable to pause.'
    printf 'enabled=%s\n' "$ENABLED"
    printf '\n'
    printf '%s\n' '# whitelist = only packages listed in whitelist.txt are monitored.'
    printf '%s\n' '# blacklist = packages in target_scope are monitored except blacklist.txt.'
    printf 'mode=%s\n' "$MODE"
    printf '\n'
    printf '%s\n' '# user = third-party apps, system = preinstalled/system apps, all = both.'
    printf 'target_scope=%s\n' "$TARGET_SCOPE"
    printf '\n'
    printf '%s\n' '# Daemon cadence. Lower values react faster but wake the shell more often.'
    printf 'scan_interval_seconds=%s\n' "$SCAN_INTERVAL"
    printf '\n'
    printf '%s\n' '# Wait this long after a process disappears before cleaning cache.'
    printf 'clean_delay_seconds=%s\n' "$CLEAN_DELAY"
    printf '\n'
    printf '%s\n' '# Refresh installed package list this often in blacklist mode.'
    printf 'target_refresh_seconds=%s\n' "$TARGET_REFRESH_SECONDS"
    printf '\n'
    printf '%s\n' '# Clean /data/user/0/<package>/code_cache in addition to cache.'
    printf 'include_code_cache=%s\n' "$INCLUDE_CODE_CACHE"
    printf '\n'
    printf '%s\n' '# External cache under /storage/emulated/*/Android/data/<package>/cache.'
    printf '%s\n' '# Default is off because some apps keep offline media there.'
    printf 'include_external_cache=%s\n' "$INCLUDE_EXTERNAL_CACHE"
    printf '\n'
    printf '%s\n' '# Runtime log rotation size.'
    printf 'log_max_kb=%s\n' "$LOG_MAX_KB"
  } > "$tmp" || error_json "gagal menulis settings"

  mv -f "$tmp" "$SETTINGS_FILE" 2>/dev/null || error_json "gagal menyimpan settings"
  chmod 0644 "$SETTINGS_FILE" 2>/dev/null
}

pkg_list_from_file() {
  file="$1"
  [ -r "$file" ] || return 0

  awk '
    {
      sub(/\r$/, "")
      sub(/[ \t]*#.*/, "")
      gsub(/^[ \t]+|[ \t]+$/, "")
      if ($0 ~ /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/) print $0
    }
  ' "$file" 2>/dev/null
}

pkg_in_file() {
  file="$1"
  pkg="$2"
  [ -r "$file" ] || return 1
  pkg_list_from_file "$file" | awk -v wanted="$pkg" '$0 == wanted { found = 1 } END { exit(found ? 0 : 1) }'
}

pkg_is_core_denied() {
  pkg="$1"
  for denied in $CORE_DENY_PACKAGES; do
    [ "$pkg" = "$denied" ] && return 0
  done
  return 1
}

normalize_pkg_file() {
  file="$1"
  tmp="$file.$$"
  pkg_list_from_file "$file" | sort -u > "$tmp" 2>/dev/null || return 1
  mv -f "$tmp" "$file" 2>/dev/null || return 1
  chmod 0644 "$file" 2>/dev/null
}

ensure_core_blacklist() {
  touch "$BLACKLIST_FILE" 2>/dev/null
  for pkg in $CORE_DENY_PACKAGES; do
    if ! pkg_in_file "$BLACKLIST_FILE" "$pkg"; then
      printf '%s\n' "$pkg" >> "$BLACKLIST_FILE"
    fi
  done
  normalize_pkg_file "$BLACKLIST_FILE" 2>/dev/null
}

set_pkg_file_state() {
  file="$1"
  pkg="$2"
  enabled="$3"

  valid_pkg "$pkg" || error_json "package tidak valid"

  tmp="$file.$$"
  pkg_list_from_file "$file" | awk -v remove="$pkg" '$0 != remove { print }' > "$tmp" 2>/dev/null
  if [ "$enabled" = "1" ]; then
    printf '%s\n' "$pkg" >> "$tmp"
  fi

  sort -u "$tmp" > "$file" 2>/dev/null || error_json "gagal menulis daftar package"
  rm -f "$tmp" 2>/dev/null
  chmod 0644 "$file" 2>/dev/null
}

list_installed_packages() {
  scope="$1"
  option=""

  case "$scope" in
    system) option="-s" ;;
    all) option="" ;;
    *) option="-3" ;;
  esac

  if command -v pm >/dev/null 2>&1; then
    if [ -n "$option" ]; then
      pm list packages "$option" 2>/dev/null
    else
      pm list packages 2>/dev/null
    fi | sed 's/^package://'
    return 0
  fi

  if command -v cmd >/dev/null 2>&1; then
    if [ -n "$option" ]; then
      cmd package list packages "$option" 2>/dev/null
    else
      cmd package list packages 2>/dev/null
    fi | sed 's/^package://'
    return 0
  fi

  return 0
}

poke_daemon() {
  rm -f "$TARGETS_FILE" 2>/dev/null
}

json_array_from_file() {
  file="$1"
  pkg_list_from_file "$file" | awk '
    BEGIN { printf "[" }
    {
      if (count > 0) printf ","
      printf "\"%s\"", $0
      count++
    }
    END { printf "]" }
  '
}

load_stats() {
  CLEANUP_COUNT=0
  FAILED_COUNT=0
  TOTAL_FREED_KB=0
  LAST_CLEANUP=""
  LAST_PACKAGE=""
  LAST_FREED_KB=0
  if [ -r "$DATA_DIR/state/stats.conf" ]; then
    while IFS='=' read -r key val; do
      case "$key" in
        cleanup_count) CLEANUP_COUNT="$val" ;;
        failed_count) FAILED_COUNT="$val" ;;
        total_freed_kb) TOTAL_FREED_KB="$val" ;;
        last_cleanup) LAST_CLEANUP="$val" ;;
        last_package) LAST_PACKAGE="$val" ;;
        last_freed_kb) LAST_FREED_KB="$val" ;;
      esac
    done < "$DATA_DIR/state/stats.conf" 2>/dev/null
  fi
}

history_json() {
  max=20
  printf '['
  if [ -r "$DATA_DIR/state/history.log" ]; then
    sep=''
    tail -n "$max" "$DATA_DIR/state/history.log" 2>/dev/null | while IFS='\t' read -r when pkg freed status; do
      printf '%s{"when":' "$sep"
      json_string "$when"
      printf ',"package":'
      json_string "$pkg"
      printf ',"freed_kb":%s,"status":' "$freed"
      json_string "$status"
      printf '}'
      sep=','
    done
  fi
  printf ']'
}

daemon_running() {
  [ -r "$PID_FILE" ] || return 1
  pid="$(sed -n '1p' "$PID_FILE" 2>/dev/null)"
  case "$pid" in
    ''|*[!0-9]*) return 1 ;;
  esac
  kill -0 "$pid" 2>/dev/null
}

print_state() {
  load_config
  ensure_core_blacklist

  pid=""
  running=0
  if daemon_running; then
    pid="$(sed -n '1p' "$PID_FILE" 2>/dev/null)"
    running=1
  fi

  whitelist_count="$(pkg_list_from_file "$WHITELIST_FILE" | wc -l | tr -d ' ')"
  blacklist_count="$(pkg_list_from_file "$BLACKLIST_FILE" | wc -l | tr -d ' ')"
  target_count=0
  [ -r "$TARGETS_FILE" ] && target_count="$(wc -l < "$TARGETS_FILE" 2>/dev/null | tr -d ' ')"
  case "$target_count" in ''|*[!0-9]*) target_count=0 ;; esac
  log_tail="$(tail -n 80 "$LOG_FILE" 2>/dev/null)"

  printf '{"ok":true,'
  printf '"settings":{'
  printf '"enabled":%s,' "$ENABLED"
  printf '"mode":' && json_string "$MODE" && printf ','
  printf '"target_scope":' && json_string "$TARGET_SCOPE" && printf ','
  printf '"scan_interval_seconds":%s,' "$SCAN_INTERVAL"
  printf '"clean_delay_seconds":%s,' "$CLEAN_DELAY"
  printf '"target_refresh_seconds":%s,' "$TARGET_REFRESH_SECONDS"
  printf '"include_code_cache":%s,' "$INCLUDE_CODE_CACHE"
  printf '"include_external_cache":%s,' "$INCLUDE_EXTERNAL_CACHE"
  printf '"log_max_kb":%s' "$LOG_MAX_KB"
  printf '},'
  printf '"daemon":{"running":' && json_bool "$running" && printf ',"pid":' && json_string "$pid" && printf ',"target_count":%s},' "$target_count"
  printf '"counts":{"whitelist":%s,"blacklist":%s},' "$whitelist_count" "$blacklist_count"
  load_stats
  printf '"stats":{'
  printf '"cleanup_count":%s,' "$CLEANUP_COUNT"
  printf '"failed_count":%s,' "$FAILED_COUNT"
  printf '"total_freed_kb":%s,' "$TOTAL_FREED_KB"
  printf '"last_cleanup":' && json_string "$LAST_CLEANUP" && printf ','
  printf '"last_package":' && json_string "$LAST_PACKAGE" && printf ','
  printf '"last_freed_kb":%s' "$LAST_FREED_KB"
  printf '},'
  printf '"history":' && history_json && printf ','
  printf '"whitelist":' && json_array_from_file "$WHITELIST_FILE" && printf ','
  printf '"blacklist":' && json_array_from_file "$BLACKLIST_FILE" && printf ','
  printf '"core_blacklist":['
  first=1
  for pkg in $CORE_DENY_PACKAGES; do
    [ "$first" = "1" ] || printf ','
    first=0
    json_string "$pkg"
  done
  printf '],'
  printf '"log":' && json_string "$log_tail"
  printf '}\n'
}

print_packages() {
  scope="$1"
  case "$scope" in
    user|system|all) ;;
    *) scope="user" ;;
  esac

  ensure_core_blacklist
  system_tmp="$RUN_DIR/webui.system.$$"
  list_installed_packages system | sort -u > "$system_tmp" 2>/dev/null

  printf '{"ok":true,"scope":'
  json_string "$scope"
  printf ',"packages":['

  first=1
  list_installed_packages "$scope" | sort -u | while read -r pkg; do
    valid_pkg "$pkg" || continue

    if [ "$first" = "1" ]; then
      first=0
    else
      printf ','
    fi

    is_system=0
    awk -v wanted="$pkg" '$0 == wanted { found = 1 } END { exit(found ? 0 : 1) }' "$system_tmp" 2>/dev/null && is_system=1
    selected=0
    blocked=0
    protected=0
    pkg_in_file "$WHITELIST_FILE" "$pkg" && selected=1
    pkg_in_file "$BLACKLIST_FILE" "$pkg" && blocked=1
    pkg_is_core_denied "$pkg" && protected=1

    printf '{"packageName":'
    json_string "$pkg"
    printf ',"appLabel":'
    json_string "$pkg"
    printf ',"isSystem":' && json_bool "$is_system"
    printf ',"selected":' && json_bool "$selected"
    printf ',"blocked":' && json_bool "$blocked"
    printf ',"protected":' && json_bool "$protected"
    printf '}'
  done

  printf ']}\n'
  rm -f "$system_tmp" 2>/dev/null
}

apply_settings_args() {
  load_config

  while [ "$#" -gt 0 ]; do
    pair="$1"
    shift
    key="${pair%%=*}"
    value="${pair#*=}"

    [ "$key" != "$pair" ] || error_json "format setting tidak valid"

    case "$key" in
      enabled) ENABLED="$(as_uint "$value" "$ENABLED" 0 1)" ;;
      mode)
        case "$value" in whitelist|blacklist) MODE="$value" ;; *) error_json "mode tidak valid" ;; esac
        ;;
      target_scope)
        case "$value" in user|system|all) TARGET_SCOPE="$value" ;; *) error_json "scope tidak valid" ;; esac
        ;;
      scan_interval_seconds) SCAN_INTERVAL="$(as_uint "$value" "$SCAN_INTERVAL" 3 300)" ;;
      clean_delay_seconds) CLEAN_DELAY="$(as_uint "$value" "$CLEAN_DELAY" 5 3600)" ;;
      target_refresh_seconds) TARGET_REFRESH_SECONDS="$(as_uint "$value" "$TARGET_REFRESH_SECONDS" 10 3600)" ;;
      include_code_cache) INCLUDE_CODE_CACHE="$(as_uint "$value" "$INCLUDE_CODE_CACHE" 0 1)" ;;
      include_external_cache) INCLUDE_EXTERNAL_CACHE="$(as_uint "$value" "$INCLUDE_EXTERNAL_CACHE" 0 1)" ;;
      log_max_kb) LOG_MAX_KB="$(as_uint "$value" "$LOG_MAX_KB" 32 4096)" ;;
      *) error_json "setting tidak dikenal: $key" ;;
    esac
  done

  write_settings
  poke_daemon
  ok_json "settings tersimpan"
}

apply_preset() {
  preset="$1"
  load_config
  ENABLED=1

  case "$preset" in
    manual)
      MODE="whitelist"
      TARGET_SCOPE="user"
      ;;
    user)
      MODE="blacklist"
      TARGET_SCOPE="user"
      ;;
    system)
      MODE="blacklist"
      TARGET_SCOPE="system"
      ;;
    all)
      MODE="blacklist"
      TARGET_SCOPE="all"
      ;;
    *) error_json "preset tidak valid" ;;
  esac

  write_settings
  poke_daemon
  ok_json "mode diterapkan"
}

set_scope_file_state() {
  file="$1"
  scope="$2"
  enabled="$3"

  case "$scope" in
    user|system|all) ;;
    *) error_json "scope tidak valid" ;;
  esac

  tmp="$file.$$"
  current="$file.current.$$"
  scope_pkgs="$file.scope.$$"

  pkg_list_from_file "$file" | sort -u > "$current" 2>/dev/null
  list_installed_packages "$scope" | awk '/^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/ { print }' | sort -u > "$scope_pkgs" 2>/dev/null

  if [ "$enabled" = "1" ]; then
    cat "$current" "$scope_pkgs" 2>/dev/null | sort -u > "$tmp"
  else
    awk '
      NR == FNR { remove[$0] = 1; next }
      !($0 in remove) { print }
    ' "$scope_pkgs" "$current" > "$tmp" 2>/dev/null
  fi

  mv -f "$tmp" "$file" 2>/dev/null || error_json "gagal menyimpan daftar package"
  rm -f "$current" "$scope_pkgs" 2>/dev/null
  chmod 0644 "$file" 2>/dev/null
}

cache_paths_for_pkg() {
  pkg="$1"

  if [ -d "/data/user/0/$pkg" ]; then
    base="/data/user/0/$pkg"
  elif [ -d "/data/data/$pkg" ]; then
    base="/data/data/$pkg"
  else
    base=""
  fi

  if [ -n "$base" ]; then
    [ -d "$base/cache" ] && printf '%s\n' "$base/cache"
    [ "$INCLUDE_CODE_CACHE" = "1" ] && [ -d "$base/code_cache" ] && printf '%s\n' "$base/code_cache"
  fi

  if [ "$INCLUDE_EXTERNAL_CACHE" = "1" ]; then
    for dir in /storage/emulated/[0-9]*/Android/data/"$pkg"/cache; do
      [ -d "$dir" ] && printf '%s\n' "$dir"
    done
  fi
}

safe_cache_dir() {
  dir="$1"

  case "$dir" in
    /data/user/[0-9]*/*/cache|\
    /data/user/[0-9]*/*/code_cache|\
    /data/data/*/cache|\
    /data/data/*/code_cache|\
    /storage/emulated/[0-9]*/Android/data/*/cache)
      return 0
      ;;
  esac

  return 1
}

cache_kb_for_pkg() {
  pkg="$1"
  total=0

  for dir in $(cache_paths_for_pkg "$pkg"); do
    safe_cache_dir "$dir" || continue
    kb="$(du -sk "$dir" 2>/dev/null | awk '{print $1}')"
    case "$kb" in
      ''|*[!0-9]*) kb=0 ;;
    esac
    total=$((total + kb))
  done

  printf '%s\n' "$total"
}

clean_now() {
  pkg="$1"
  valid_pkg "$pkg" || error_json "package tidak valid"
  load_config

  before_kb="$(cache_kb_for_pkg "$pkg")"
  case "$before_kb" in
    ''|*[!0-9]*) before_kb=0 ;;
  esac

  for dir in $(cache_paths_for_pkg "$pkg"); do
    safe_cache_dir "$dir" || continue
    for item in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
      [ -e "$item" ] || [ -L "$item" ] || continue
      rm -rf -- "$item" 2>/dev/null
    done
  done

  after_kb="$(cache_kb_for_pkg "$pkg")"
  case "$after_kb" in
    ''|*[!0-9]*) after_kb=0 ;;
  esac
  freed_kb=$((before_kb - after_kb))
  [ "$freed_kb" -lt 0 ] && freed_kb=0

  printf '%s [webui] clean-now %s: before=%sKB after=%sKB freed=%sKB\n' "$(date '+%F %T' 2>/dev/null)" "$pkg" "$before_kb" "$after_kb" "$freed_kb" >> "$LOG_FILE"
  printf '{"ok":true,"packageName":'
  json_string "$pkg"
  printf ',"before_kb":%s,"after_kb":%s,"freed_kb":%s}\n' "$before_kb" "$after_kb" "$freed_kb"
}

restart_daemon() {
  if [ -r "$PID_FILE" ]; then
    old_pid="$(sed -n '1p' "$PID_FILE" 2>/dev/null)"
    case "$old_pid" in
      ''|*[!0-9]*) old_pid="" ;;
    esac
    [ -n "$old_pid" ] && kill "$old_pid" 2>/dev/null
    sleep 1
  fi

  if [ ! -r "$DAEMON" ]; then
    error_json "daemon tidak ditemukan"
  fi

  sh "$DAEMON" "$MODDIR" >> "$SERVICE_LOG" 2>&1 &
  ok_json "daemon direstart"
}

print_log() {
  log_tail="$(tail -n "${1:-120}" "$LOG_FILE" 2>/dev/null)"
  printf '{"ok":true,"log":'
  json_string "$log_tail"
  printf '}\n'
}

clear_log() {
  : > "$LOG_FILE" 2>/dev/null || error_json "gagal menghapus log"
  ok_json "log dibersihkan"
}

ensure_core_blacklist

cmd="$1"
shift 2>/dev/null || true

case "$cmd" in
  state|'')
    print_state
    ;;
  packages)
    print_packages "${1:-user}"
    ;;
  set)
    apply_settings_args "$@"
    ;;
  preset)
    apply_preset "${1:-manual}"
    ;;
  select)
    pkg="$1"
    state="$2"
    [ "$state" = "1" ] || state=0
    set_pkg_file_state "$WHITELIST_FILE" "$pkg" "$state"
    poke_daemon
    ok_json "pilihan aplikasi tersimpan"
    ;;
  block)
    pkg="$1"
    state="$2"
    [ "$state" = "1" ] || state=0
    if [ "$state" = "0" ] && pkg_is_core_denied "$pkg"; then
      error_json "package inti tetap diproteksi"
    fi
    set_pkg_file_state "$BLACKLIST_FILE" "$pkg" "$state"
    ensure_core_blacklist
    poke_daemon
    ok_json "proteksi aplikasi tersimpan"
    ;;
  select-scope)
    scope="$1"
    state="$2"
    [ "$state" = "1" ] || state=0
    set_scope_file_state "$WHITELIST_FILE" "$scope" "$state"
    poke_daemon
    ok_json "pilihan scope tersimpan"
    ;;
  block-scope)
    scope="$1"
    state="$2"
    [ "$state" = "1" ] || state=0
    set_scope_file_state "$BLACKLIST_FILE" "$scope" "$state"
    ensure_core_blacklist
    poke_daemon
    ok_json "proteksi scope tersimpan"
    ;;
  clean-now)
    clean_now "$1"
    ;;
  restart)
    restart_daemon
    ;;
  log)
    print_log "${1:-120}"
    ;;
  clear-log)
    clear_log
    ;;
  *)
    error_json "command tidak dikenal: $cmd"
    ;;
esac
