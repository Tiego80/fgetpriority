#!/system/bin/sh
SKIPUNZIP=0

# Phone-specific bundle: ko/fgetpriority.ko is built directly against the
# Samsung A05m OSS CXF4 + KSUN/SUSFS non-GKI Image, not a GKI KMI matrix.
ui_print "- Installing fgetpriority for Samsung Galaxy A05m (SM-A055F)"
ui_print "- Kernel target: Linux 4.19.191 non-GKI (OSS A055FXXS5CXF4)"

if [ ! -f "$MODPATH/ko/fgetpriority.ko" ]; then
  abort "! Package is missing ko/fgetpriority.ko; do not install a generic GKI zip"
fi

EXPECTED_RELEASE="4.19.191"
if [ -f "$MODPATH/ko/target-release" ]; then
  EXPECTED_RELEASE="$(cat "$MODPATH/ko/target-release" | tr -d '\r\n')"
fi
ACTUAL_RELEASE="$(uname -r)"

if [ "$ACTUAL_RELEASE" != "$EXPECTED_RELEASE" ]; then
  abort "! Refusing to install: running kernel is '$ACTUAL_RELEASE', expected '$EXPECTED_RELEASE'. GKI/other 4.19 builds will not load."
fi

ui_print "- uname -r matched: $ACTUAL_RELEASE"
ui_print "- service.sh will load ko/fgetpriority.ko at boot (with kallsyms_lookup_name_fn)"

set_perm_recursive "$MODPATH" 0 0 0755 0644
for f in "$MODPATH"/*.sh; do
  [ -f "$f" ] && chmod 0755 "$f"
done
chmod 0644 "$MODPATH/ko/fgetpriority.ko"
