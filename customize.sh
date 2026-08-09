#!/system/bin/sh

# Magisk/KernelSU module installer options.
SKIPMOUNT=true
PROPFILE=false
POSTFSDATA=true
LATESTARTSERVICE=true

print_modname() {
  ui_print " "
  ui_print "*******************************"
  ui_print "      Auto Cache Cleaner       "
  ui_print "*******************************"
  ui_print " "
}

on_install() {
  ui_print "- Extracting module files"
  unzip -o "$ZIPFILE" 'module.prop' -d "$MODPATH" >&2
  unzip -o "$ZIPFILE" 'post-fs-data.sh' -d "$MODPATH" >&2
  unzip -o "$ZIPFILE" 'service.sh' -d "$MODPATH" >&2
  unzip -o "$ZIPFILE" 'system.prop' -d "$MODPATH" >&2
  unzip -o "$ZIPFILE" 'config/*' -d "$MODPATH" >&2
  unzip -o "$ZIPFILE" 'scripts/*' -d "$MODPATH" >&2
  unzip -o "$ZIPFILE" 'webroot/*' -d "$MODPATH" >&2
  unzip -o "$ZIPFILE" 'README.md' -d "$MODPATH" >&2
}

set_permissions() {
  set_perm_recursive "$MODPATH" 0 0 0755 0644
  set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
  set_perm "$MODPATH/service.sh" 0 0 0755
  set_perm "$MODPATH/scripts/cacheclean_daemon.sh" 0 0 0755
  set_perm "$MODPATH/scripts/webui.sh" 0 0 0755
}
