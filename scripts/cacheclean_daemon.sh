#!/system/bin/sh

# Auto Cache Cleaner daemon
# POSIX shell for Android /system/bin/sh.

MODID="auto_cache_cleaner"
MODDIR="$1"
[ -n "$MODDIR" ] || MODDIR="$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)"

CONFIG_DIR="$MODDIR/config"
SETTINGS_FILE="$CONFIG_DIR/settings.conf"
WHITELIST_FILE="$CONFIG_DIR/whitelist.txt"
BLACKLIST_FILE="$CONFIG_DIR/blacklist.txt"

DATA_DIR="/data/adb/$MODID"
RUN_DIR="$DATA_DIR/run"
SEEN_DIR="$RUN_DIR/seen"
PENDING_DIR="$RUN_DIR/pending"
LOG_DIR="$DATA_DIR/logs"
STATE_DIR="$DATA_DIR/state"
LOG_FILE="$LOG_DIR/daemon.log"
PID_FILE="$RUN_DIR/daemon.pid"
TARGETS_FILE="$RUN_DIR/targets.list"
RUNNING_NOW="$RUN_DIR/running.now"
STATS_FILE="$STATE_DIR/stats.conf"
HISTORY_FILE="$STATE_DIR/history.log"

CORE_DENY_PACKAGES="
com.android.systemui
com.android.providers.downloads
com.android.providers.media.module
com.google.android.gms
com.android.gsf
com.android.vending
com.miui.home
com.miui.securitycenter
"

mkdir -p "$SEEN_DIR" "$PENDING_DIR" "$LOG_DIR" "$STATE_DIR" 2>/dev/null
chmod 0700 "$DATA_DIR" "$RUN_DIR" "$SEEN_DIR" "$PENDING_DIR" "$LOG_DIR" "$STATE_DIR" 2>/dev/null

rotate_log() {
  [ -f "$LOG_FILE" ] || return 0
  size_bytes="$(wc -c < "$LOG_FILE" 2>/dev/null | tr -d ' ')"
  case "$size_bytes" in
    ''|*[!0-9]*) size_bytes=0 ;;
  esac
  if [ "$size_bytes" -gt "$((LOG_MAX_KB * 1024))" ] && [ "$LOG_MAX_KB" -gt 0 ]; then
    mv -f "$LOG_FILE" "$LOG_FILE.1" 2>/dev/null
  fi
}

log_msg() {
  rotate_log
  printf '[%s] INFO %s\n' "$(date '+%T' 2>/dev/null)" "$*" >> "$LOG_FILE"
}

log_error() {
  rotate_log
  printf '[%s] ERROR %s\n' "$(date '+%T' 2>/dev/null)" "$*" >> "$LOG_FILE"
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
  printf '%s' "$value"
}

conf_get() {
  key="$1"
  default="$2"
  [ -r "$SETTINGS_FILE" ] || { printf '%s' "$default"; return 0; }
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
  CLEAN_DELAY="$(as_uint "$(conf_get clean_delay_seconds 15)" 0 0 3600)"
  TARGET_REFRESH_SECONDS="$(as_uint "$(conf_get target_refresh_seconds 60)" 60 10 3600)"
  INCLUDE_CODE_CACHE="$(as_uint "$(conf_get include_code_cache 1)" 1 0 1)"
  INCLUDE_EXTERNAL_CACHE="$(as_uint "$(conf_get include_external_cache 0)" 0 0 1)"
  LOG_MAX_KB="$(as_uint "$(conf_get log_max_kb 256)" 256 32 4096)"
  MAX_HISTORY="$(as_uint "$(conf_get max_history 100)" 100 1 200)"
}

disabled_by_config() {
  [ "$ENABLED" = "0" ] && return 0
  [ -f "$CONFIG_DIR/disable" ] && return 0
  [ -f "$DATA_DIR/disable" ] && return 0
  return 1
}

valid_pkg() {
  case "$1" in
    ''|*[!A-Za-z0-9_abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.]*|*..*|.*|*.) return 1 ;;
  esac
  printf '%s' "$1" | awk '/^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/ { exit 0 } END { exit 1 }'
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
  pkg_list_from_file "$file" | awk -v wanted="$pkg" '$0 == wanted { found=1 } END { exit(found ? 0 : 1) }'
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
  valid_pkg "$pkg" || return 1
  tmp="$file.$$"
  pkg_list_from_file "$file" | awk -v remove="$pkg" '$0 != remove { print }' > "$tmp" 2>/dev/null
  if [ "$enabled" = "1" ]; then
    printf '%s\n' "$pkg" >> "$tmp"
  fi
  sort -u "$tmp" > "$file" 2>/dev/null || return 1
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

refresh_targets() {
  raw="$RUN_DIR/targets.raw.$$"
  bl="$RUN_DIR/blacklist.$$"
  out="$RUN_DIR/targets.out.$$"
  case "$MODE" in
    blacklist)
      list_installed_packages "$TARGET_SCOPE" | awk '/^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/ {print}' | sort -u > "$raw"
      ;;
    *)
      pkg_list_from_file "$WHITELIST_FILE" | sort -u > "$raw"
      ;;
  esac
  pkg_list_from_file "$BLACKLIST_FILE" | sort -u > "$bl"
  awk 'NR == FNR { denied[$0]=1; next } !($0 in denied) { print }' "$bl" "$raw" > "$out" 2>/dev/null
  mv -f "$out" "$TARGETS_FILE" 2>/dev/null
  rm -f "$raw" "$bl" 2>/dev/null
}

target_exists() {
  pkg="$1"
  [ -r "$TARGETS_FILE" ] || return 1
  awk -v wanted="$pkg" '$0 == wanted { found=1 } END { exit(found ? 0 : 1) }' "$TARGETS_FILE"
}

build_running_snapshot() {
  tmp="$RUN_DIR/running.now.$$"
  : > "$tmp"
  for piddir in /proc/[0-9]*; do
    pid="${piddir##*/}"
    [ -r "$piddir/cmdline" ] || continue
    cmdline="$(tr '\000' '\n' < "$piddir/cmdline" 2>/dev/null | sed -n '1p')"
    case "$cmdline" in
      *.*)
        pkg="${cmdline%%:*}"
        if valid_pkg "$pkg"; then
          uid="$(awk '/^Uid:/ { print $2; exit }' "$piddir/status" 2>/dev/null)"
          case "$uid" in
            ''|*[!0-9]*) uid=0 ;;
          esac
          printf '%s %s %s\n' "$pkg" "$uid" "$pid" >> "$tmp"
        fi
        ;;
    esac
  done
  sort -u "$tmp" > "$RUNNING_NOW" 2>/dev/null
  rm -f "$tmp" 2>/dev/null
}

pkg_running_from_snapshot() {
  pkg="$1"
  [ -r "$RUNNING_NOW" ] || return 1
  awk -v wanted="$pkg" '$1 == wanted { found=1; exit } END { exit(found ? 0 : 1) }' "$RUNNING_NOW"
}

pkg_running_fresh() {
  pkg="$1"
  pkg_running_from_snapshot "$pkg" && return 0
  if command -v pidof >/dev/null 2>/dev/null; then
    pidof "$pkg" >/dev/null 2>/dev/null && return 0
  fi
  return 1
}

cache_paths_for_pkg() {
  pkg="$1"
  [ -z "$pkg" ] && return 0
  for user_dir in /data/user/[0-9]*; do
    [ -d "$user_dir/$pkg" ] || continue
    [ -d "$user_dir/$pkg/cache" ] && printf '%s\n' "$user_dir/$pkg/cache"
    [ "$INCLUDE_CODE_CACHE" = "1" ] && [ -d "$user_dir/$pkg/code_cache" ] && printf '%s\n' "$user_dir/$pkg/code_cache"
  done
  if [ -d "/data/data/$pkg" ]; then
    [ -d "/data/data/$pkg/cache" ] && printf '%s\n' "/data/data/$pkg/cache"
    [ "$INCLUDE_CODE_CACHE" = "1" ] && [ -d "/data/data/$pkg/code_cache" ] && printf '%s\n' "/data/data/$pkg/code_cache"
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
    /data/user/[0-9]*/*/cache|/data/user/[0-9]*/*/code_cache|/data/data/*/cache|/data/data/*/code_cache|/storage/emulated/[0-9]*/Android/data/*/cache) ;;
    *) return 1 ;;
  esac
  [ -d "$dir" ] || return 1
  parent="$(dirname "$dir")"
  pkg="$(basename "$parent")"
  valid_pkg "$pkg" || return 1
  return 0
}

dir_has_contents() {
  dir="$1"
  [ -d "$dir" ] || return 1
  set -- "$dir"/* "$dir"/.[!.]* "$dir"/..?*
  for item in "$@"; do
    [ -e "$item" ] && return 0
  done
  return 1
}

remove_dir_contents() {
  dir="$1"
  [ -d "$dir" ] || return 0
  safe_cache_dir "$dir" || { log_error "refused unsafe path: $dir"; return 1; }
  status=0
  for item in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
    [ -e "$item" ] || [ -L "$item" ] || continue
    rm -rf -- "$item" 2>/dev/null || status=1
  done
  return "$status"
}

cleanup_dir_with_retries() {
  dir="$1"
  attempts=1
  while [ "$attempts" -le 3 ]; do
    remove_dir_contents "$dir"
    result="$?"
    if [ "$result" -eq 0 ] && ! dir_has_contents "$dir"; then
      return 0
    fi
    if [ "$attempts" -eq 3 ]; then
      return 1
    fi
    if [ "$attempts" -eq 1 ]; then
      sleep 0.3
    else
      sleep 0.5
    fi
    attempts=$((attempts + 1))
  done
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
  printf '%s' "$total"
}

load_stats() {
  CLEANUP_COUNT=0
  FAILED_COUNT=0
  TOTAL_FREED_KB=0
  LAST_CLEANUP=""
  LAST_PACKAGE=""
  LAST_FREED_KB=0
  [ -r "$STATS_FILE" ] || return 0
  while IFS='=' read -r key val; do
    case "$key" in
      cleanup_count) CLEANUP_COUNT="$val" ;;
      failed_count) FAILED_COUNT="$val" ;;
      total_freed_kb) TOTAL_FREED_KB="$val" ;;
      last_cleanup) LAST_CLEANUP="$val" ;;
      last_package) LAST_PACKAGE="$val" ;;
      last_freed_kb) LAST_FREED_KB="$val" ;;
    esac
  done < "$STATS_FILE" 2>/dev/null
}

write_stats() {
  tmp="$STATS_FILE.$$"
  {
    printf 'cleanup_count=%s\n' "$CLEANUP_COUNT"
    printf 'failed_count=%s\n' "$FAILED_COUNT"
    printf 'total_freed_kb=%s\n' "$TOTAL_FREED_KB"
    printf 'last_cleanup=%s\n' "$LAST_CLEANUP"
    printf 'last_package=%s\n' "$LAST_PACKAGE"
    printf 'last_freed_kb=%s\n' "$LAST_FREED_KB"
  } > "$tmp" 2>/dev/null && mv -f "$tmp" "$STATS_FILE" 2>/dev/null && chmod 0644 "$STATS_FILE" 2>/dev/null
}

append_history() {
  pkg="$1"
  freed_kb="$2"
  status="$3"
  ts="$(date '+%F %T' 2>/dev/null)"
  printf '%s\t%s\t%s\t%s\n' "$ts" "$pkg" "$freed_kb" "$status" >> "$HISTORY_FILE" 2>/dev/null
  if [ -f "$HISTORY_FILE" ] && [ "$MAX_HISTORY" -gt 0 ]; then
    tail -n "$MAX_HISTORY" "$HISTORY_FILE" 2>/dev/null > "$HISTORY_FILE.tmp" && mv -f "$HISTORY_FILE.tmp" "$HISTORY_FILE" 2>/dev/null
  fi
}

json_escape() {
  awk 'BEGIN { ORS = "" } { gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); gsub(/\t/, "\\t"); gsub(/\r/, "\\r"); gsub(/\n/, "\\n"); printf "%s", $0 }' 2>/dev/null
}

json_string() {
  printf '"'
  printf '%s' "$1" | json_escape
  printf '"'
}

error_json() {
  message="$1"
  printf '{"ok":false,"error":' 
  json_string "$message"
  printf '}'
  printf '\n'
  exit 1
}

daemon_running() {
  [ -r "$PID_FILE" ] || return 1
  pid="$(sed -n '1p' "$PID_FILE" 2>/dev/null)"
  case "$pid" in
    ''|*[!0-9]*) return 1 ;;
  esac
  kill -0 "$pid" 2>/dev/null
}

history_json() {
  max=30
  printf '['
  if [ -f "$HISTORY_FILE" ]; then
    sep=''
    tail -n "$max" "$HISTORY_FILE" 2>/dev/null | while IFS='\t' read -r when pkg freed status; do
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

json_array_from_file() {
  file="$1"
  printf '['
  sep=''
  pkg_list_from_file "$file" | while IFS= read -r pkg; do
    printf '%s"%s"' "$sep" "$pkg"
    sep=','
  done
  printf ']'
}

print_state() {
  load_config
  ensure_core_blacklist
  load_stats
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
  printf '"mode":"%s",' "$MODE"
  printf '"target_scope":"%s",' "$TARGET_SCOPE"
  printf '"scan_interval_seconds":%s,' "$SCAN_INTERVAL"
  printf '"clean_delay_seconds":%s,' "$CLEAN_DELAY"
  printf '"target_refresh_seconds":%s,' "$TARGET_REFRESH_SECONDS"
  printf '"include_code_cache":%s,' "$INCLUDE_CODE_CACHE"
  printf '"include_external_cache":%s,' "$INCLUDE_EXTERNAL_CACHE"
  printf '"max_history":%s,' "$MAX_HISTORY"
  printf '"log_max_kb":%s' "$LOG_MAX_KB"
  printf '},'
  printf '"daemon":{"running":%s,"pid":"%s","target_count":%s},' "$running" "$pid" "$target_count"
  printf '"counts":{"whitelist":%s,"blacklist":%s},' "$whitelist_count" "$blacklist_count"
  printf '"stats":{' 
  printf '"cleanup_count":%s,' "$CLEANUP_COUNT"
  printf '"failed_count":%s,' "$FAILED_COUNT"
  printf '"total_freed_kb":%s,' "$TOTAL_FREED_KB"
  printf '"last_cleanup":"%s",' "$LAST_CLEANUP"
  printf '"last_package":"%s",' "$LAST_PACKAGE"
  printf '"last_freed_kb":%s' "$LAST_FREED_KB"
  printf '},'
  printf '"whitelist":' && json_array_from_file "$WHITELIST_FILE" && printf ','
  printf '"blacklist":' && json_array_from_file "$BLACKLIST_FILE" && printf ','
  printf '"core_blacklist":['
  first=1
  for pkg in $CORE_DENY_PACKAGES; do
    [ "$first" = "1" ] || printf ','
    first=0
    printf '"%s"' "$pkg"
  done
  printf '],' 
  printf '"history":' && history_json && printf ','
  printf '"log":' && json_string "$log_tail"
  printf '}'
}

print_packages() {
  scope="$1"
  case "$scope" in user|system|all) ;; *) scope="user" ;; esac
  ensure_core_blacklist
  system_tmp="$RUN_DIR/webui.system.$$"
  list_installed_packages system | sort -u > "$system_tmp" 2>/dev/null
  printf '{"ok":true,"scope":"%s","packages":[' "$scope"
  first=1
  list_installed_packages "$scope" | sort -u | while read -r pkg; do
    valid_pkg "$pkg" || continue
    [ "$first" = "1" ] || printf ','
    first=0
    is_system=0
    awk -v wanted="$pkg" '$0 == wanted { found=1 } END { exit(found ? 0 : 1) }' "$system_tmp" 2>/dev/null && is_system=1
    selected=0
    blocked=0
    protected=0
    pkg_in_file "$WHITELIST_FILE" "$pkg" && selected=1
    pkg_in_file "$BLACKLIST_FILE" "$pkg" && blocked=1
    pkg_is_core_denied "$pkg" && protected=1
    printf '{"packageName":"%s","appLabel":"%s","isSystem":%s,"selected":%s,"blocked":%s,"protected":%s}' "$pkg" "$pkg" "$is_system" "$selected" "$blocked" "$protected"
  done
  printf ']}'
  rm -f "$system_tmp" 2>/dev/null
}

clean_pkg_directories() {
  pkg="$1"
  [ -n "$pkg" ] || return 1
  found=0
  for dir in $(cache_paths_for_pkg "$pkg"); do
    found=1
    cleanup_dir_with_retries "$dir" || return 1
  done
  [ "$found" -eq 1 ]
}

clean_now() {
  pkg="$1"
  valid_pkg "$pkg" || error_json "package tidak valid"
  load_config
  ensure_core_blacklist
  if pkg_is_core_denied "$pkg"; then
    error_json "package inti tetap diproteksi"
  fi
  if pkg_in_file "$BLACKLIST_FILE" "$pkg"; then
    error_json "package diblacklist"
  fi
  before_kb="$(cache_kb_for_pkg "$pkg")"
  case "$before_kb" in ''|*[!0-9]*) before_kb=0 ;; esac
  if ! clean_pkg_directories "$pkg"; then
    after_kb="$(cache_kb_for_pkg "$pkg")"
    case "$after_kb" in ''|*[!0-9]*) after_kb=0 ;; esac
    freed_kb=$((before_kb - after_kb))
    [ "$freed_kb" -lt 0 ] && freed_kb=0
    log_error "cleanup failed: $pkg before=${before_kb}KB after=${after_kb}KB"
    load_stats
    FAILED_COUNT=$((FAILED_COUNT + 1))
    LAST_CLEANUP="$(date '+%F %T' 2>/dev/null)"
    LAST_PACKAGE="$pkg"
    LAST_FREED_KB="$freed_kb"
    write_stats
    append_history "$pkg" "$freed_kb" "FAILED"
    error_json "cleanup gagal: $pkg"
  fi
  after_kb="$(cache_kb_for_pkg "$pkg")"
  case "$after_kb" in ''|*[!0-9]*) after_kb=0 ;; esac
  freed_kb=$((before_kb - after_kb))
  [ "$freed_kb" -lt 0 ] && freed_kb=0
  load_stats
  CLEANUP_COUNT=$((CLEANUP_COUNT + 1))
  TOTAL_FREED_KB=$((TOTAL_FREED_KB + freed_kb))
  LAST_CLEANUP="$(date '+%F %T' 2>/dev/null)"
  LAST_PACKAGE="$pkg"
  LAST_FREED_KB="$freed_kb"
  write_stats
  append_history "$pkg" "$freed_kb" "SUCCESS"
  printf '{"ok":true,"packageName":"%s","before_kb":%s,"after_kb":%s,"freed_kb":%s}\n' "$pkg" "$before_kb" "$after_kb" "$freed_kb"
}

clean_all() {
  load_config
  ensure_core_blacklist
  [ -r "$TARGETS_FILE" ] || error_json "tidak ada paket target"
  total_before=0
  total_after=0
  cleaned=0
  while read -r pkg; do
    [ -n "$pkg" ] || continue
    valid_pkg "$pkg" || continue
    if pkg_is_core_denied "$pkg" || pkg_in_file "$BLACKLIST_FILE" "$pkg"; then
      continue
    fi
    before_kb="$(cache_kb_for_pkg "$pkg")"
    case "$before_kb" in ''|*[!0-9]*) before_kb=0 ;; esac
    if clean_pkg_directories "$pkg"; then
      after_kb="$(cache_kb_for_pkg "$pkg")"
      case "$after_kb" in ''|*[!0-9]*) after_kb=0 ;; esac
      freed_kb=$((before_kb - after_kb))
      [ "$freed_kb" -lt 0 ] && freed_kb=0
      total_before=$((total_before + before_kb))
      total_after=$((total_after + after_kb))
      cleaned=$((cleaned + 1))
      load_stats
      CLEANUP_COUNT=$((CLEANUP_COUNT + 1))
      TOTAL_FREED_KB=$((TOTAL_FREED_KB + freed_kb))
      LAST_CLEANUP="$(date '+%F %T' 2>/dev/null)"
      LAST_PACKAGE="$pkg"
      LAST_FREED_KB="$freed_kb"
      append_history "$pkg" "$freed_kb" "SUCCESS"
    else
      load_stats
      FAILED_COUNT=$((FAILED_COUNT + 1))
      LAST_CLEANUP="$(date '+%F %T' 2>/dev/null)"
      LAST_PACKAGE="$pkg"
      LAST_FREED_KB=0
      append_history "$pkg" 0 "FAILED"
    fi
  done < "$TARGETS_FILE"
  write_stats
  printf '{"ok":true,"cleaned":%s,"total_before_kb":%s,"total_after_kb":%s,"total_freed_kb":%s}\n' "$cleaned" "$total_before" "$total_after" "$((total_before - total_after))"
}

process_pending_cleanup() {
  pkg="$1"
  [ -n "$pkg" ] || return 0
  if ! target_exists "$pkg"; then
    rm -f "$PENDING_DIR/$pkg" "$SEEN_DIR/$pkg" 2>/dev/null
    return 0
  fi
  closed_at="$(sed -n '1p' "$PENDING_DIR/$pkg" 2>/dev/null)"
  case "$closed_at" in
    ''|*[!0-9]*) rm -f "$PENDING_DIR/$pkg" 2>/dev/null ; return 0 ;;
  esac
  now="$(date '+%s' 2>/dev/null)"
  case "$now" in ''|*[!0-9]*) now=0 ;; esac
  if [ $((now - closed_at)) -lt "$CLEAN_DELAY" ]; then
    return 0
  fi
  if pkg_running_fresh "$pkg"; then
    touch "$SEEN_DIR/$pkg" 2>/dev/null
    rm -f "$PENDING_DIR/$pkg" 2>/dev/null
    log_msg "cancelled cleanup: $pkg restarted before delay"
    return 0
  fi
  log_msg "cleanup started: $pkg"
  if clean_pkg_directories "$pkg"; then
    log_msg "cleanup success: $pkg"
  else
    log_error "cleanup failed: $pkg"
  fi
  rm -f "$PENDING_DIR/$pkg" 2>/dev/null
}

process_pending() {
  for pending in "$PENDING_DIR"/*; do
    [ -f "$pending" ] || continue
    pkg="${pending##*/}"
    process_pending_cleanup "$pkg"
  done
}

mark_transitions() {
  now="$1"
  while read -r pkg; do
    [ -n "$pkg" ] || continue
    if pkg_running_from_snapshot "$pkg"; then
      touch "$SEEN_DIR/$pkg" 2>/dev/null
      rm -f "$PENDING_DIR/$pkg" 2>/dev/null
      continue
    fi
    if [ -f "$SEEN_DIR/$pkg" ]; then
      rm -f "$SEEN_DIR/$pkg" 2>/dev/null
      if [ ! -f "$PENDING_DIR/$pkg" ]; then
        printf '%s\n' "$now" > "$PENDING_DIR/$pkg"
        log_msg "scheduled $pkg: closed, cleaning after ${CLEAN_DELAY}s"
      fi
    fi
  done < "$TARGETS_FILE"
}

cleanup_runtime_state() {
  rm -f "$PENDING_DIR"/* "$SEEN_DIR"/* 2>/dev/null
}

if [ -f "$PID_FILE" ]; then
  old_pid="$(sed -n '1p' "$PID_FILE" 2>/dev/null)"
  case "$old_pid" in
    ''|*[!0-9]*) old_pid="" ;;
  esac
  if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
    exit 0
  fi
fi

printf '%s\n' "$$" > "$PID_FILE" 2>/dev/null
trap 'rm -f "$PID_FILE" 2>/dev/null' EXIT HUP INT TERM

load_config
log_msg "daemon started: mode=$MODE scope=$TARGET_SCOPE scan=${SCAN_INTERVAL}s delay=${CLEAN_DELAY}s"

while :; do
  load_config
  if disabled_by_config; then
    if [ "$WAS_DISABLED" != "1" ]; then
      log_msg "paused by config"
      WAS_DISABLED=1
    fi
    cleanup_runtime_state
    sleep "$SCAN_INTERVAL"
    continue
  fi
  if [ "$WAS_DISABLED" = "1" ]; then
    log_msg "resumed"
    WAS_DISABLED=0
  fi
  now="$(date '+%s' 2>/dev/null)"
  case "$now" in ''|*[!0-9]*) now=0 ;; esac
  target_key="$MODE:$TARGET_SCOPE"
  if [ "$MODE" = "whitelist" ] || [ "$target_key" != "$LAST_TARGET_KEY" ] || [ ! -f "$TARGETS_FILE" ] || [ $((now - LAST_TARGET_REFRESH)) -ge "$TARGET_REFRESH_SECONDS" ]; then
    refresh_targets
    LAST_TARGET_REFRESH="$now"
    LAST_TARGET_KEY="$target_key"
  fi
  if [ ! -s "$TARGETS_FILE" ]; then
    if [ "$NO_TARGET_LOGGED" != "1" ]; then
      log_msg "no target packages; add package names to config/whitelist.txt or set mode=blacklist target_scope=user/system/all"
      NO_TARGET_LOGGED=1
    fi
    sleep "$SCAN_INTERVAL"
    continue
  fi
  NO_TARGET_LOGGED=0
  build_running_snapshot
  mark_transitions "$now"
  process_pending
  sleep "$SCAN_INTERVAL"
 done
EOF
chmod 0755 scripts/cacheclean_daemon.sh