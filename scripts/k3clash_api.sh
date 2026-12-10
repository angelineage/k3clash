#!/bin/sh
case "$1" in ''|*[!0-9]*) exit 1 ;; esac
export PATH=/koolshare/bin:/sbin:/usr/sbin:/bin:/usr/bin
action=$2
handler=/koolshare/k3clash/control.sh
case "$action" in
    status|toggle|sub-update|log|log-clear|restart|update-apply|update-status) ;;
    save-mode|save-secret|save-bypass|save-dns-split|geo-update|sub-add|sub-del|sub-use|yaml-import|yaml-get|yaml-edit|yaml-del|yaml-use) ;;
    rules-get|rules-save) ;;
    *) exit 1 ;;
esac
response=$("$handler" "$action" "$3" "$4" "$5" "$6" 2>/dev/null)
[ -n "$response" ] || response='{"ok":false,"error":"internal"}'
payload=$(printf '%s' "$response" | base64 | tr -d '\r\n')
# 经本机 80 端口回传，避免 curl 重复加载闪存中的库
printf 'POST /_resp/%s HTTP/1.0\r\nHost: 127.0.0.1\r\nContent-Length: %s\r\nConnection: close\r\n\r\n%s' \
    "$1" "${#payload}" "$payload" | nc -w 5 127.0.0.1 80 >/dev/null 2>&1
