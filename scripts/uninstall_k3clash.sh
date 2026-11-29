#!/bin/sh
set -eu
export PATH=/koolshare/bin:/koolshare/scripts:/sbin:/usr/sbin:/bin:/usr/bin
touch /tmp/k3clash/update.lock 2>/dev/null || :
target=/koolshare/k3clash
[ ! -x "$target/control.sh" ] || "$target/control.sh" stop >/dev/null 2>&1 || :
cru d K3CLASHWatch 2>/dev/null || :
rm -f /koolshare/init.d/V98k3clash.sh /koolshare/init.d/N98k3clash.sh \
    /koolshare/webs/Module_k3clash.asp \
    /koolshare/res/k3clash-ui.js /koolshare/res/k3clash-logo.png /koolshare/res/icon-k3clash.png \
    /www/res/k3clash-ui.js /www/res/k3clash-logo.png /www/res/icon-k3clash.png \
    /koolshare/scripts/k3clash_api.sh /koolshare/scripts/uninstall_k3clash.sh
rm -rf "$target"
rm -rf /tmp/k3clash
for key in name title description version install; do dbus remove "softcenter_module_k3clash_$key" 2>/dev/null || :; done
rm -f /tmp/k3clash/update.lock
echo "K3 Clash uninstalled."
