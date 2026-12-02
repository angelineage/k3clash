#!/bin/sh
# 总开关就是总开关：关闭时不注册巡检、不执行任何检查、不留任何进程。
root=/koolshare/k3clash
enabled=0
[ -r "$root/data/settings" ] && . "$root/data/settings"
[ "$enabled" = 1 ] || { /usr/sbin/cru d K3CLASHWatch >/dev/null 2>&1; exit 0; }
case "${0##*/}" in
    K3CLASHWatch*|hook.sh) : ;;
    *) /usr/sbin/cru a K3CLASHWatch '* * * * * /koolshare/k3clash/hook.sh' >/dev/null 2>&1 ;;
esac
[ -f /tmp/k3clash-run/update.lock ] && exit 0
"$root/control.sh" watch >/dev/null 2>&1
