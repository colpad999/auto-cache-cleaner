#!/system/bin/sh

# Keep early-boot work tiny to avoid bootloop risk.
MODID="auto_cache_cleaner"
MODDIR="${0%/*}"
DATA_DIR="/data/adb/$MODID"

mkdir -p "$DATA_DIR"
mkdir -p "$DATA_DIR/run"
mkdir -p "$DATA_DIR/run/seen"
mkdir -p "$DATA_DIR/run/pending"
mkdir -p "$DATA_DIR/logs"

chmod 0700 "$DATA_DIR" "$DATA_DIR/run" "$DATA_DIR/run/seen" "$DATA_DIR/run/pending" "$DATA_DIR/logs" 2>/dev/null
chmod 0755 "$MODDIR/scripts/cacheclean_daemon.sh" "$MODDIR/scripts/webui.sh" "$MODDIR/service.sh" 2>/dev/null

exit 0
