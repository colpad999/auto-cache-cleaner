#!/system/bin/sh

MODID="auto_cache_cleaner"
MODDIR="${0%/*}"
DATA_DIR="/data/adb/$MODID"
LOG_DIR="$DATA_DIR/logs"
DAEMON="$MODDIR/scripts/cacheclean_daemon.sh"

mkdir -p "$LOG_DIR" "$DATA_DIR/run" 2>/dev/null
chmod 0700 "$DATA_DIR" "$DATA_DIR/run" "$LOG_DIR" 2>/dev/null

(
  # late_start service already runs after boot services, but a small delay keeps
  # package manager and app process accounting settled on custom ROMs.
  sleep 45

  if [ -f "$MODDIR/config/disable" ] || [ -f "$DATA_DIR/disable" ]; then
    printf '%s service disabled by config\n' "$(date '+%F %T' 2>/dev/null)" >> "$LOG_DIR/service.log"
    exit 0
  fi

  if [ ! -r "$DAEMON" ]; then
    printf '%s daemon script missing: %s\n' "$(date '+%F %T' 2>/dev/null)" "$DAEMON" >> "$LOG_DIR/service.log"
    exit 0
  fi

  sh "$DAEMON" "$MODDIR" >> "$LOG_DIR/service.log" 2>&1 &
) &

exit 0
