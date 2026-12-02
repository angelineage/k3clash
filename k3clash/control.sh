#!/bin/sh
# K3 Clash — Clash.Meta (mihomo) 控制脚本
# 订阅：proxy-providers 原生拉取；工作模式：网关透明代理 / SOCKS；
# 外部控制：external-controller + external-ui (zashboard)。
# ash 注意：本机 [ / test / printf 均为外部程序，只在控制路径使用，无热循环。

export PATH=/koolshare/bin:/koolshare/scripts:/sbin:/usr/sbin:/bin:/usr/bin

root=/koolshare/k3clash
data=$root/data
# 运行目录必须与离线包解压目录区分开：软件中心把包解到 /tmp/<插件名>，
# 安装完会 rm -rf 掉；若运行目录同名，pid 与 config.yaml 会被连带删除，
# 内核成了孤儿（端口还占着），插件却认为自己没启动。
run=/tmp/k3clash-run
core=$root/mihomo
cfg=$run/config.yaml
service_log=$run/service.log
plugin_log=$run/plugin.log

mixed_port=7890
redir_port=7892
controller_port=9090
dns_port=1053

action=$1
shift 2>/dev/null

fw_chain=K3CLASH
plugin_version=$(cat "$root/version" 2>/dev/null)
# 内核版本串由安装/升级时写入 data/core-version 缓存，运行时只读文件。
# 绝不在运行时执行 mihomo -v：那会短暂拉起 argv[0] 为内核路径的进程，
# 被 k3xray 的互斥检测当成运行中的 Clash 内核，导致对方每分钟误杀自己。
core_version=$(cat "$data/core-version" 2>/dev/null)

# ---------- settings ----------
# 多订阅：$data/subs 每行 id<TAB>名称<TAB>URL；
# 多 YAML：$data/yamls/<id>.yaml（+.name/.time）。
# active_type/active_id 指向当前生效的配置（sub 或 yaml），空 = 无配置（全直连）。

load_settings() {
    enabled=0
    proxy_mode=auto
    sub_name=
    sub_url=
    secret=
    # 内核日志级别：info 对每个连接输出一行，高并发时是纯 CPU/IO 浪费。
    # 默认 warning；排障需要在 data/settings 里写 log_level=info。
    log_level=warning
    active_type=
    active_id=
    [ -r "$data/settings" ] && . "$data/settings"
    case "$proxy_mode" in auto|socks|gateway) ;; *) proxy_mode=auto ;; esac
    [ "$enabled" = 1 ] || enabled=0
    case "$log_level" in info|warning|error|silent) ;; *) log_level=warning ;; esac
    case "$active_type" in sub|yaml) ;; *) active_type=; active_id= ;; esac
    # 老版本迁移：单个订阅字段收进订阅列表并设为当前配置
    if [ ! -s "$data/subs" ] && [ -n "$sub_url" ]; then
        printf 's1\t%s\t%s\n' \
            "$(printf '%s' "$sub_name" | tr -d '\t\\')" \
            "$(printf '%s' "$sub_url" | tr -d '\t\\')" > "$data/subs" 2>/dev/null && {
            sub_name=
            sub_url=
            active_type=sub
            active_id=s1
            write_settings
        }
    fi
}

write_settings() {
    printf "enabled=%s\n" "$enabled" > "$data/settings.new" &&
        printf "proxy_mode=%s\n" "$proxy_mode" >> "$data/settings.new" &&
        printf "sub_name='%s'\n" "$sub_name" >> "$data/settings.new" &&
        printf "sub_url='%s'\n" "$sub_url" >> "$data/settings.new" &&
        printf "secret='%s'\n" "$secret" >> "$data/settings.new" &&
        printf "active_type='%s'\n" "$active_type" >> "$data/settings.new" &&
        printf "active_id='%s'\n" "$active_id" >> "$data/settings.new" &&
        mv -f "$data/settings.new" "$data/settings"
}

# 值里不许出现引号 / 反引号 / 反斜杠 / 换行 / 制表符（存储与 JSON 转义都依赖这一点）
bad_chars() {
    case "$1" in
        *"'"*|*'"'*|*'`'*|*'\'*|*$'\n'*|*$'\r'*|*$'\t'*) return 0 ;;
        *) return 1 ;;
    esac
}

# 生成一个未占用的数字 id（秒级时间戳，冲突则递增）
next_id() {
    local id
    id=$(date +%s)
    while [ -e "$data/yamls/$id.yaml" ] ||
        awk -F '\t' -v x="$id" '$1==x{found=1} END{exit !found}' "$data/subs" 2>/dev/null; do
        id=$((id + 1))
    done
    printf '%s' "$id"
}

# 依 active_type/active_id 解析当前配置：active_url（订阅）或 yaml_file（本地）
resolve_active() {
    active_name=
    active_url=
    yaml_file=
    case "$active_type" in
        sub)
            active_url=$(awk -F '\t' -v id="$active_id" '$1==id {print $3; exit}' "$data/subs" 2>/dev/null)
            active_name=$(awk -F '\t' -v id="$active_id" '$1==id {print $2; exit}' "$data/subs" 2>/dev/null)
            [ -n "$active_url" ] || active_type=
            ;;
        yaml)
            [ -f "$data/yamls/$active_id.yaml" ] || { active_type=; return 0; }
            yaml_file=$data/yamls/$active_id.yaml
            active_name=$(cat "$data/yamls/$active_id.name" 2>/dev/null)
            ;;
    esac
    return 0
}

make_secret() {
    printf '%s' "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)$(date +%s)$$" |
        md5sum 2>/dev/null | cut -c1-16
}

# ---------- 工作模式 ----------
# 梅林 sw_mode：1=无线路由器（网关），2=中继，3=接入点，4=媒体桥接。
# auto：网关模式用透明代理，AP/中继/未知用 SOCKS（二层桥接下 tproxy 不会生效）。

router_mode() {
    case "$(nvram get sw_mode 2>/dev/null)" in
        1) echo gateway ;;
        2|3|4) echo ap ;;
        *) echo unknown ;;
    esac
}

effective_mode() {
    case "$proxy_mode" in
        gateway|socks) echo "$proxy_mode" ;;
        *)
            case "$(router_mode)" in
                gateway) echo gateway ;;
                *) echo socks ;;
            esac ;;
    esac
}

runtime_mode() {
    local recorded=
    [ -f "$run/effective-mode" ] && recorded=$(cat "$run/effective-mode" 2>/dev/null)
    case "$recorded" in
        gateway|socks) echo "$recorded" ;;
        *) effective_mode ;;
    esac
}

# ---------- 进程 ----------

running() {
    local pid cmd
    [ -r "$run/pid" ] || return 1
    read -r pid < "$run/pid" 2>/dev/null
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$pid" 2>/dev/null || return 1
    cmd=$(tr '\000' '\n' < "/proc/$pid/cmdline" 2>/dev/null | head -n 1)
    [ "$cmd" = "$core" ]
}

# ---------- 插件互斥 ----------
# k3xray 与本插件都接管代理端口与 DNS，同时运行必然冲突
xray_running() {
    # 精确匹配：进程 argv[0] 必须恰为 xray 二进制路径。
    # 不用 ps|grep：k3xray 的 hook.sh/live-metrics.sh 守护及任何包含该路径
    # 字样的诊断命令行都会被撞上造成互斥误报。
    local d argv1 argv2
    for d in /proc/[0-9]*; do
        argv1=$(tr '\000' '\n' < "$d/cmdline" 2>/dev/null | head -n 1)
        [ "$argv1" = "/koolshare/k3xray/xray" ] || continue
        # 对称防御：xray -v 之类的版本查询不是代理内核。
        argv2=$(tr '\000' '\n' < "$d/cmdline" 2>/dev/null | sed -n '2p')
        case "$argv2" in
            -v|--version|version) continue ;;
        esac
        return 0
    done
    return 1
}

# /proc/net/tcp 十六进制端口探测（避免 netstat）
has_listener() {
    local hex
    hex=$(printf '%04X' "${2:-$mixed_port}")
    awk -v port=":$hex" '$2 ~ port "$" && (FILENAME !~ /tcp/ || $4 == "0A") {found=1}
        END {exit !found}' "/proc/net/$1" "/proc/net/${1}6" 2>/dev/null
}

ports_free() {
    has_listener tcp "$mixed_port" && return 1
    has_listener tcp "$controller_port" && return 1
    has_listener tcp "$dns_port" && return 1
    if [ "$(effective_mode)" = gateway ]; then
        has_listener tcp "$redir_port" && return 1
    fi
    return 0
}

# ---------- 配置生成 ----------

# 导入 YAML 时剥离用户配置里的托管键，避免与下面注入的重复键冲突
# （yaml.v3 遇到重复键直接报错）。dns/tun/profile 是块级键，整块跳过。
strip_awk='
{ sub(/\r$/, "") }
{
    if (skip) {
        if ($0 == "" || $0 ~ /^[ \t#]/) next
        skip = 0
    }
    if ($0 ~ /^(mixed-port|port|socks-port|redir-port|tproxy-port|allow-lan|bind-address|mode|log-level|ipv6|external-controller|external-ui|external-ui-name|external-ui-url|secret):/) next
    if ($0 ~ /^(dns|tun|profile):/) { skip = 1; next }
    print
}'

write_managed() { # $1=effective_mode
    local eff=$1 geo=0
    [ -f "$data/geoip.metadb" ] && geo=1
    printf '\n# ==== 以下参数由插件托管（端口 / 外部控制 / DNS） ====\n'
    printf 'mixed-port: %s\n' "$mixed_port"
    printf 'allow-lan: true\n'
    printf 'bind-address: "*"\n'
    printf 'mode: rule\n'
    printf 'log-level: %s\n' "${log_level:-warning}"
    printf 'ipv6: false\n'
    printf 'external-controller: 0.0.0.0:%s\n' "$controller_port"
    printf 'secret: "%s"\n' "$secret"
    printf 'external-ui: ui\n'
    printf 'profile:\n'
    printf '  store-selected: true\n'
    if [ "$eff" = gateway ]; then
        printf 'redir-port: %s\n' "$redir_port"
    fi
    printf 'dns:\n'
    printf '  enable: true\n'
    printf '  listen: 0.0.0.0:%s\n' "$dns_port"
    printf '  enhanced-mode: fake-ip\n'
    printf '  fake-ip-range: 198.18.0.1/16\n'
    # 以下域名不分配 fake-ip，强制走真实解析。分三类，加之前都想清楚：
    #   1) 时间同步：NTP 走 UDP 123，拿到 198.18.x.x 就连不上，时间一错
    #      所有 TLS 跟着崩，属于必须真实 IP 的硬需求；
    #   2) 系统联网探测：Windows / iOS 靠这几条判断有没有网，假 IP 会让
    #      系统误报「无 Internet」，进而断掉自动更新与推送；
    #   3) P2P 与主机联机：STUN 要拿真实公网映射，假 IP 直接打不通。
    # 其余域名一律走 fake-ip —— 越多真实解析，DNS 延迟和泄漏面越大。
    printf '  fake-ip-filter:\n'
    printf '    - "*.lan"\n'
    printf '    - "*.local"\n'
    printf '    - "+.local"\n'
    printf '    - "localhost.ptlogin2.qq.com"\n'
    printf '    - "+.msftconnecttest.com"\n'
    printf '    - "+.msftncsi.com"\n'
    printf '    - "+.push.apple.com"\n'
    printf '    - "+.stun.*.*"\n'
    printf '    - "+.stun.*.*.*"\n'
    printf '    - "+.srv.nintendo.net"\n'
    printf '    - "+.stun.playstation.net"\n'
    printf '    - "+.xboxlive.com"\n'
    printf '    - "+.battlenet.com.cn"\n'
    printf '    - "+.blizzard.com"\n'
    printf '    - "time.*.com"\n'
    printf '    - "time.*.gov"\n'
    printf '    - "time.*.edu.cn"\n'
    printf '    - "time.*.apple.com"\n'
    printf '    - "time1.*.com"\n'
    printf '    - "time2.*.com"\n'
    printf '    - "ntp.*.com"\n'
    printf '    - "ntp1.*.com"\n'
    printf '    - "ntp2.*.com"\n'
    printf '    - "+.pool.ntp.org"\n'
    printf '    - "+.ntp.aliyun.com"\n'
    printf '    - "+.market.xiaomi.com"\n'
    printf '  default-nameserver:\n'
    printf '    - 223.5.5.5\n'
    printf '    - 119.29.29.29\n'
    # 两个端点都在 223.0.0.0/8，实测 TLS 直连可通（~50ms）。此前用的
    # 120.53.53.53 在上层（光猫 / 上层代理）被接管，返回 502，等于一半查询
    # 打空，重启后前十秒还会因 TLS 未就绪拖出解析失败。
    printf '  nameserver:\n'
    printf '    - https://223.5.5.5/dns-query\n'
    printf '    - https://223.6.6.6/dns-query\n'
    # 节点域名解析单独走一条：必须在「本机直连」阶段完成，不能经代理，
    # 否则就是先有代理还是先有节点地址的循环。这条必须用 DoH 而不是明文
    # UDP 53 —— 上层网关自己跑着 fake-ip 分流，UDP 查询会被它劫持并回一个
    # 198.18.x.x 假地址，节点域名解析出来是假 IP，代理直接连不上。
    printf '  proxy-server-nameserver:\n'
    printf '    - https://223.5.5.5/dns-query\n'
    printf '    - https://223.6.6.6/dns-query\n'
    # YAML 导入模式：节点 / 分组 / 规则全部来自用户配置，插件不再追加。
    if [ "$active_type" != yaml ]; then
        if [ -n "$active_url" ]; then
            printf 'proxy-providers:\n'
            printf '  sub:\n'
            printf '    type: http\n'
            printf '    url: "%s"\n' "$active_url"
            printf '    interval: 86400\n'
            printf '    path: providers/sub.yaml\n'
            printf '    health-check:\n'
            printf '      enable: true\n'
            printf '      url: http://www.gstatic.com/generate_204\n'
            printf '      interval: 600\n'
        fi
        printf 'proxy-groups:\n'
        printf '  - name: Proxy\n'
        printf '    type: select\n'
        if [ -n "$active_url" ]; then
            printf '    use:\n'
            printf '      - sub\n'
        else
            printf '    proxies:\n'
            printf '      - DIRECT\n'
        fi
        printf 'rules:\n'
        printf '  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve\n'
        printf '  - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve\n'
        printf '  - IP-CIDR,169.254.0.0/16,DIRECT,no-resolve\n'
        printf '  - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve\n'
        printf '  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve\n'
        printf '  - IP-CIDR,100.64.0.0/10,DIRECT,no-resolve\n'
        printf '  - IP-CIDR,224.0.0.0/4,DIRECT,no-resolve\n'
        printf '  - IP-CIDR,240.0.0.0/4,DIRECT,no-resolve\n'
        if [ "$geo" = 1 ]; then
            printf '  - GEOIP,CN,DIRECT\n'
        fi
        printf '  - MATCH,Proxy\n'
    fi
}

gen_config() {
    local eff
    ensure_run || { fail storage; return 1; }
    eff=$(effective_mode)
    resolve_active
    if [ "$active_type" = yaml ]; then
        awk "$strip_awk" "$yaml_file" > "$cfg" 2>/dev/null || { fail storage; return 1; }
    else
        : > "$cfg" 2>/dev/null || { fail storage; return 1; }
    fi
    write_managed "$eff" >> "$cfg" 2>/dev/null || { fail storage; return 1; }
    return 0
}

# ---------- 防火墙（仅网关透明代理模式）----------
# 一条 nat 链：TCP 全量 REDIRECT 到 redir_port；UDP 53 REDIRECT 到 dns_port。
# 本机流量走 OUTPUT 链不受影响，内核出站无回环；私有网段先 RETURN。

fw_lan() { nvram get lan_ifname 2>/dev/null; }

fw_add() {
    local lan cidr
    lan=$(fw_lan)
    case "$lan" in ''|*[!a-zA-Z0-9_.-]*) return 1 ;; esac
    iptables -t nat -N "$fw_chain" 2>/dev/null || iptables -t nat -F "$fw_chain"
    for cidr in 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 \
        172.16.0.0/12 192.168.0.0/16 224.0.0.0/4 240.0.0.0/4; do
        iptables -t nat -A "$fw_chain" -d "$cidr" -j RETURN || return 1
    done
    iptables -t nat -A "$fw_chain" -p tcp -j REDIRECT --to-ports "$redir_port" || return 1
    iptables -t nat -A "$fw_chain" -p udp --dport 53 -j REDIRECT --to-ports "$dns_port" || return 1
    iptables -t nat -C PREROUTING -i "$lan" -j "$fw_chain" 2>/dev/null ||
        iptables -t nat -I PREROUTING 1 -i "$lan" -j "$fw_chain" || return 1
    printf '%s\n' "$lan" > "$run/firewall"
    return 0
}

fw_del() {
    local lan
    [ -f "$run/firewall" ] || return 0
    read -r lan < "$run/firewall" 2>/dev/null || lan=
    if [ -n "$lan" ]; then
        while iptables -t nat -D PREROUTING -i "$lan" -j "$fw_chain" 2>/dev/null; do :; done
    fi
    while iptables -t nat -D PREROUTING -j "$fw_chain" 2>/dev/null; do :; done
    iptables -t nat -F "$fw_chain" 2>/dev/null
    iptables -t nat -X "$fw_chain" 2>/dev/null
    rm -f "$run/firewall"
    return 0
}

fw_present() {
    local lan
    lan=$(fw_lan)
    [ -n "$lan" ] || return 1
    iptables -t nat -C PREROUTING -i "$lan" -j "$fw_chain" 2>/dev/null
}

# ---------- 生命周期 ----------

# 插件日志：UI 日志页只看这里；级别：信息/警告/错误。超 600 行自动收敛到 300 行。
log_plugin() {
    printf '%s [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2" >> "$plugin_log" 2>/dev/null
    local lines
    lines=$(wc -l < "$plugin_log" 2>/dev/null | tr -d ' ')
    case "$lines" in ''|*[!0-9]*) return 0 ;; esac
    if [ "$lines" -gt 600 ]; then
        tail -n 300 "$plugin_log" > "$plugin_log.tmp" 2>/dev/null &&
            mv -f "$plugin_log.tmp" "$plugin_log" 2>/dev/null
    fi
}

# 运行目录在 tmpfs 上：重启或首次安装（尚未启动过内核）时 $run 可能不存在。
# 所有写路径都先确保它可用，否则重定向失败会被误报成「YAML 有误」。
ensure_run() {
    mkdir -p "$run" 2>/dev/null && [ -w "$run" ]
}

fail() {
    ensure_run >/dev/null 2>&1
    printf '%s\n' "${1:-internal}" > "$run/error" 2>/dev/null
    log_plugin 错误 "启动失败：$1（详细原因见下方内核输出）"
    return 1
}

# 残留内核清理：pid 文件丢失（/tmp 被清、进程被手动 kill）时不再有句柄可停，
# 会留下占着 7890/9090 的孤儿导致下次启动失败。按 argv[0] 精确匹配二进制路径。
kill_orphans() {
    local d pid
    for d in /proc/[0-9]*; do
        [ "$(tr '\000' '\n' < "$d/cmdline" 2>/dev/null | head -n 1)" = "$core" ] || continue
        pid=${d#/proc/}
        case "$pid" in ''|*[!0-9]*) continue ;; esac
        kill "$pid" 2>/dev/null
        sleep 1
        kill -9 "$pid" 2>/dev/null
    done
}

stop_runtime() {
    fw_del
    if [ -r "$run/pid" ]; then
        local pid
        read -r pid < "$run/pid" 2>/dev/null
        case "$pid" in ''|*[!0-9]*) ;; *)
            kill "$pid" 2>/dev/null
            local pause
            for pause in 1 2 3; do
                kill -0 "$pid" 2>/dev/null || break
                sleep 1
            done
            kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null
            ;;
        esac
    fi
    kill_orphans
    rm -f "$run/pid" "$run/effective-mode" "$run/error" "$cfg"
    log_plugin 信息 "内核已停止"
    return 0
}

start_runtime() {
    # 串行化：cron 巡检与用户操作并发时只允许一个实例拉起内核（mkdir 原子锁）
    if ! mkdir "$run/start.lock" 2>/dev/null; then
        local attempt=0
        while [ "$attempt" -lt 20 ]; do
            running && return 0
            sleep 1
            attempt=$((attempt + 1))
        done
        rm -rf "$run/start.lock"   # 锁残留（异常退出/断电），清掉重试
    fi
    start_runtime_locked
    local rc=$?
    rm -rf "$run/start.lock"
    return "$rc"
}

start_runtime_locked() {
    local eff attempt pid test_out
    load_settings
    [ "$enabled" = 1 ] || return 0
    running && return 0
    if xray_running; then
        log_plugin 错误 "检测到 k3xray 内核正在运行，两者互斥：请先停用 k3xray 再启用 K3 Clash"
        fail conflict
        return 1
    fi
    [ -x "$core" ] || { fail core; return 1; }
    if [ -z "$secret" ]; then
        secret=$(make_secret)
        write_settings
    fi
    mkdir -p "$run" "$data/providers"
    ports_free || { fail port; return 1; }
    gen_config || { fail storage; return 1; }
    test_out=$("$core" -t -d "$data" -f "$cfg" 2>&1) || {
        fail config
        printf '%s\n' "$test_out" | tail -n 8 >> "$plugin_log" 2>/dev/null
        return 1
    }
    # GOGC=50：实测 RSS 稳态 ~89MB（默认 ~100MB），CPU 代价可忽略
    GOGC=50 nohup "$core" -d "$data" -f "$cfg" </dev/null >"$service_log" 2>&1 &
    pid=$!
    printf '%s\n' "$pid" > "$run/pid"
    attempt=0
    while [ "$attempt" -lt 15 ]; do
        kill -0 "$pid" 2>/dev/null || break
        has_listener tcp "$controller_port" && has_listener tcp "$mixed_port" && break
        attempt=$((attempt + 1))
        sleep 1
    done
    if ! kill -0 "$pid" 2>/dev/null ||
        ! has_listener tcp "$controller_port" ||
        ! has_listener tcp "$mixed_port"; then
        log_plugin 错误 "内核进程异常退出，最后输出："
        tail -n 5 "$service_log" >> "$plugin_log" 2>/dev/null
        stop_runtime
        fail core
        return 1
    fi
    eff=$(effective_mode)
    if [ "$eff" = gateway ] && [ "$(router_mode)" != gateway ]; then
        # AP/中继模式下 tproxy 不会生效，禁止透明代理
        log_plugin 警告 "AP/中继模式下透明代理不可用，本次按 SOCKS 运行"
        eff=socks
    fi
    printf '%s\n' "$eff" > "$run/effective-mode"
    if [ "$eff" = gateway ]; then
        fw_add || { stop_runtime; fail firewall; return 1; }
    fi
    rm -f "$run/error"
    log_plugin 信息 "内核已启动（配置：${active_name:-$active_id}，模式：$eff）"
    return 0
}

# ---------- 订阅 / 外部控制查询 ----------

api_call() { # $1=method $2=path
    curl -s -m 5 -X "$1" -H "Authorization: Bearer $secret" \
        "http://127.0.0.1:$controller_port$2" 2>/dev/null
}

provider_meta() {
    sub_nodes=0
    sub_updated=
    local resp
    resp=$(api_call GET /providers/proxies/sub)
    [ -n "$resp" ] || return 1
    # 每个节点对象都有唯一的 "id" 字段（顶层 provider 对象没有）
    sub_nodes=$(printf '%s' "$resp" | grep -o '"id":' | wc -l)
    sub_updated=$(printf '%s' "$resp" | sed -n 's/.*"updatedAt":"\([^"]*\)".*/\1/p')
    return 0
}

# ---------- JSON 工具 ----------

jstr() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr -d '\r\n\t'
}

# 日志专用 JSON 转义：换行转成字面量 \n（jstr 的 tr -d 会把换行删掉导致日志连成一行）
jlog() {
    printf '%s\n' "$1" | tr -d '\r' | awk '
        { gsub(/\\/, "\\\\\\\\"); gsub(/"/, "\\\""); gsub(/\t/, "\\t");
          if (NR > 1) printf "\\n"; printf "%s", $0 }
        END { printf "\\n" }'
}

jbool() { [ "$1" = 1 ] && echo true || echo false; }

# ---------- API ----------

api_status() {
    local run_state=0 eff err lan_ip subs_json yamls_json f bid yname ysize ytime
    load_settings
    resolve_active
    running && run_state=1
    eff=$(runtime_mode)
    err=$(cat "$run/error" 2>/dev/null)
    sub_nodes=0
    sub_updated=
    [ "$run_state" = 1 ] && [ "$active_type" = sub ] && provider_meta
    subs_json=$(awk -F '\t' '{printf "%s{\"id\":\"%s\",\"name\":\"%s\",\"url\":\"%s\"}", (n++?",":""), $1, $2, $3}' "$data/subs" 2>/dev/null)
    yamls_json=
    for f in "$data"/yamls/*.yaml; do
        [ -f "$f" ] || continue
        bid=${f##*/}; bid=${bid%.yaml}
        yname=$(cat "$data/yamls/$bid.name" 2>/dev/null)
        ysize=$(wc -c < "$f" 2>/dev/null | tr -d ' ')
        ytime=$(cat "$data/yamls/$bid.time" 2>/dev/null)
        case "$ysize" in ''|*[!0-9]*) ysize=0 ;; esac
        case "$ytime" in ''|*[!0-9]*) ytime=0 ;; esac
        yamls_json="$yamls_json${yamls_json:+,}{\"id\":\"$bid\",\"name\":\"$yname\",\"size\":$ysize,\"time\":$ytime}"
    done
    lan_ip=$(nvram get lan_ipaddr 2>/dev/null)
    last_log=$(tail -n 1 "$plugin_log" 2>/dev/null)
    printf '{"ok":true,"enabled":%s,"running":%s,"error":"%s","mode":"%s","effective":"%s","router_mode":"%s","router_sw":"%s","plugin":"%s","core":"%s","secret":"%s","lan_ip":"%s","last_log":"%s","active":{"type":"%s","id":"%s","name":"%s"},"subs":[%s],"yamls":[%s],"sub":{"url":"%s","url_set":%s,"nodes":%s,"updated":"%s"},"fw":%s,"ports":{"mixed":%s,"redir":%s,"controller":%s,"dns":%s}}' \
        "$(jbool "$enabled")" "$(jbool "$run_state")" "$(jstr "${err:-}")" "$proxy_mode" "$eff" \
        "$(router_mode)" "$(nvram get sw_mode 2>/dev/null)" "$(jstr "$plugin_version")" \
        "$(jstr "$core_version")" "$(jstr "$secret")" "$(jstr "$lan_ip")" "$(jstr "$last_log")" \
        "$active_type" "$(jstr "$active_id")" "$(jstr "$active_name")" \
        "$subs_json" "$yamls_json" \
        "$(jstr "$active_url")" "$(jbool "${active_url:+1}")" "$sub_nodes" "$(jstr "$sub_updated")" \
        "$(fw_present && printf true || printf false)" \
        "$mixed_port" "$redir_port" "$controller_port" "$dns_port"
}

restart_if_running() {
    load_settings
    [ "$enabled" = 1 ] || return 0
    stop_runtime
    start_runtime || { printf '{"ok":false,"error":"restart"}'; return 1; }
    return 0
}

api_save_mode() {
    local mode=$1
    case "$mode" in auto|socks|gateway) ;; *) printf '{"ok":false,"error":"mode"}'; return 1 ;; esac
    if [ "$mode" = gateway ] && [ "$(router_mode)" != gateway ]; then
        log_plugin 错误 "AP/中继模式下不允许透明代理（gateway），工作模式未保存"
        printf '{"ok":false,"error":"ap"}'
        return 1
    fi
    load_settings
    proxy_mode=$mode
    write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
    log_plugin 信息 "工作模式切换为：$mode"
    restart_if_running || return 1
    printf '{"ok":true}'
}

api_save_secret() {
    local new=$1
    if [ -n "$new" ]; then
        case "$new" in *[!a-zA-Z0-9]*) printf '{"ok":false,"error":"secret"}'; return 1 ;; esac
        [ "${#new}" -ge 6 ] || { printf '{"ok":false,"error":"secret"}'; return 1; }
        [ "${#new}" -le 63 ] || { printf '{"ok":false,"error":"secret"}'; return 1; }
    fi
    load_settings
    [ -n "$new" ] && secret=$new
    write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
    log_plugin 信息 "外部控制密钥已更新"
    restart_if_running || return 1
    printf '{"ok":true}'
}

api_sub_add() {
    local name=$1 url=$2 id
    case "$url" in
        http://*|https://*) ;;
        *) printf '{"ok":false,"error":"url"}'; return 1 ;;
    esac
    bad_chars "$name$url" && { printf '{"ok":false,"error":"invalid"}'; return 1; }
    load_settings
    id=$(next_id)
    printf '%s\t%s\t%s\n' "$id" "$name" "$url" >> "$data/subs" 2>/dev/null ||
        { printf '{"ok":false,"error":"storage"}'; return 1; }
    # 首个订阅自动设为当前配置
    resolve_active
    if [ -z "$active_type" ]; then
        active_type=sub
        active_id=$id
        write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
        restart_if_running || return 1
    fi
    log_plugin 信息 "添加订阅：$name"
    printf '{"ok":true,"id":"%s"}' "$id"
}

api_sub_del() {
    local id=$1
    case "$id" in ''|*[!0-9A-Za-z]*) printf '{"ok":false,"error":"invalid"}'; return 1 ;; esac
    load_settings
    [ -f "$data/subs" ] || { printf '{"ok":false,"error":"notfound"}'; return 1; }
    local name
    name=$(awk -F '\t' -v id="$id" '$1==id{print $2; exit}' "$data/subs" 2>/dev/null)
    awk -F '\t' -v id="$id" '$1 != id' "$data/subs" > "$data/subs.new" 2>/dev/null &&
        mv -f "$data/subs.new" "$data/subs" 2>/dev/null ||
        { printf '{"ok":false,"error":"storage"}'; return 1; }
    if [ "$active_type" = sub ] && [ "$active_id" = "$id" ]; then
        active_type=
        active_id=
        write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
        restart_if_running || return 1
    fi
    log_plugin 信息 "删除订阅：${name:-$id}"
    printf '{"ok":true}'
}

api_sub_use() {
    local id=$1
    case "$id" in ''|*[!0-9A-Za-z]*) printf '{"ok":false,"error":"invalid"}'; return 1 ;; esac
    load_settings
    local name
    name=$(awk -F '\t' -v id="$id" '$1==id{print $2; exit}' "$data/subs" 2>/dev/null)
    awk -F '\t' -v id="$id" '$1==id{found=1} END{exit !found}' "$data/subs" 2>/dev/null ||
        { printf '{"ok":false,"error":"notfound"}'; return 1; }
    active_type=sub
    active_id=$id
    active_name=$name
    write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
    restart_if_running || return 1
    printf '{"ok":true}'
}

yaml_limit=8388608

api_yaml_import() { # $1=上传令牌 $2=大小 $3=名称
    local token=$1 size=$2 name=$3 upload id old_type old_id
    case "$token" in ''|*[!0-9A-Za-z]*) printf '{"ok":false,"error":"invalid"}'; return 1 ;; esac
    case "$size" in ''|*[!0-9]*) printf '{"ok":false,"error":"invalid"}'; return 1 ;; esac
    bad_chars "$name" && { printf '{"ok":false,"error":"invalid"}'; return 1; }
    [ -n "$name" ] || name=粘贴配置
    upload=/tmp/upload/k3clash-yaml-$token.yaml
    [ "$size" -gt 0 ] && [ "$size" -le "$yaml_limit" ] || {
        rm -f "$upload"
        printf '{"ok":false,"error":"yaml"}'
        return 1
    }
    # /_upload 落盘的文件必须原样存在（大小一致、非软链）
    [ -f "$upload" ] && [ ! -L "$upload" ] &&
        [ "$size" = "$(wc -c < "$upload" 2>/dev/null | tr -d ' ')" ] || {
        rm -f "$upload"
        printf '{"ok":false,"error":"yaml"}'
        return 1
    }
    grep -q -E '^(proxies|proxy-providers|proxy-groups):' "$upload" 2>/dev/null || {
        rm -f "$upload"
        printf '{"ok":false,"error":"yaml"}'
        return 1
    }
    load_settings
    # 首次安装未启动时 $run 与 data/yamls 都可能不存在：先建好并确认可写，
    # 否则 gen_config 重定向失败会被笼统地报成「YAML 有误」（见 issue #1）。
    ensure_run && mkdir -p "$data/yamls" 2>/dev/null && [ -w "$data/yamls" ] || {
        rm -f "$upload"
        printf '{"ok":false,"error":"storage"}'
        return 1
    }
    id=$(next_id)
    mkdir -p "$data/yamls"
    mv -f "$upload" "$data/yamls/$id.yaml" 2>/dev/null || {
        rm -f "$upload"
        printf '{"ok":false,"error":"storage"}'
        return 1
    }
    printf '%s\n' "$name" > "$data/yamls/$id.name"
    date +%s > "$data/yamls/$id.time"
    # 用内核试编译合并后的配置，解析不过就整体回滚
    old_type=$active_type
    old_id=$active_id
    active_type=yaml
    active_id=$id
    if gen_config; then
        test_out=$("$core" -t -d "$data" -f "$cfg" 2>&1) && rc=0 || rc=$?
    else
        rc=1
        test_out=
    fi
    if [ "$rc" != 0 ]; then
        log_plugin 错误 "YAML 导入预检失败（$name）"
        printf '%s\n' "$test_out" | tail -n 8 >> "$plugin_log" 2>/dev/null
        rm -f "$data/yamls/$id.yaml" "$data/yamls/$id.name" "$data/yamls/$id.time"
        active_type=$old_type
        active_id=$old_id
        # 优先取 level=error/fatal 行并剥掉 logrus 外壳作为原因回显
        reason=$(printf '%s\n' "$test_out" |
            grep -E 'level=(error|fatal)' | tail -n 1 |
            sed -e 's/^.*msg="//' -e 's/"$//' | cut -c1-200)
        [ -n "$reason" ] || reason=$(printf '%s\n' "$test_out" | grep -v '^$' | tail -n 1 | cut -c1-200)
        printf '{"ok":false,"error":"yaml","reason":"%s"}' "$(jstr "$reason")"
        return 1
    fi
    # 当前没有任何配置时自动启用导入项
    if [ -z "$old_type" ]; then
        write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
        restart_if_running || return 1
    fi
    log_plugin 信息 "YAML 导入成功（$name，$size 字节）"
    printf '{"ok":true,"id":"%s"}' "$id"
}

api_yaml_get() { # $1=id：读取原始 YAML（供编辑器与导出）
    local id=$1 name content
    case "$id" in ''|*[!0-9]*) printf '{"ok":false,"error":"invalid"}'; return 1 ;; esac
    load_settings
    [ -f "$data/yamls/$id.yaml" ] || { printf '{"ok":false,"error":"notfound"}'; return 1; }
    name=$(cat "$data/yamls/$id.name" 2>/dev/null)
    content=$(cat "$data/yamls/$id.yaml" 2>/dev/null)
    printf '{"ok":true,"id":"%s","name":"%s","content":"%s"}' "$id" "$(jstr "$name")" "$(jlog "$content")"
}

api_yaml_edit() { # $1=id $2=上传令牌 $3=大小：编辑保存，预检失败整体回滚
    local id=$1 token=$2 size=$3 upload backup rc=1 test_out=
    case "$id" in ''|*[!0-9]*) printf '{"ok":false,"error":"invalid"}'; return 1 ;; esac
    case "$token" in ''|*[!0-9A-Za-z]*) printf '{"ok":false,"error":"invalid"}'; return 1 ;; esac
    case "$size" in ''|*[!0-9]*) printf '{"ok":false,"error":"invalid"}'; return 1 ;; esac
    upload=/tmp/upload/k3clash-yaml-$token.yaml
    backup=/tmp/k3clash-run-edit-$id.yaml
    [ -f "$data/yamls/$id.yaml" ] || { rm -f "$upload"; printf '{"ok":false,"error":"notfound"}'; return 1; }
    [ "$size" -gt 0 ] && [ "$size" -le "$yaml_limit" ] &&
        [ -f "$upload" ] && [ ! -L "$upload" ] &&
        [ "$size" = "$(wc -c < "$upload" 2>/dev/null | tr -d ' ')" ] || {
        rm -f "$upload"
        printf '{"ok":false,"error":"yaml"}'
        return 1
    }
    grep -q -E '^(proxies|proxy-providers|proxy-groups):' "$upload" 2>/dev/null || {
        rm -f "$upload"
        printf '{"ok":false,"error":"yaml"}'
        return 1
    }
    load_settings
    # 同 yaml-import：运行目录不在时 gen_config 无法写 config.yaml
    ensure_run || { rm -f "$upload"; printf '{"ok":false,"error":"storage"}'; return 1; }
    name=$(cat "$data/yamls/$id.name" 2>/dev/null)
    # 备份 → 替换 → 用内核试编译；失败整体回滚
    cp -f "$data/yamls/$id.yaml" "$backup" 2>/dev/null || {
        rm -f "$upload"
        printf '{"ok":false,"error":"storage"}'
        return 1
    }
    old_type=$active_type
    old_id=$active_id
    active_type=yaml
    active_id=$id
    mv -f "$upload" "$data/yamls/$id.yaml" 2>/dev/null &&
        date +%s > "$data/yamls/$id.time" || {
        rm -f "$backup"
        printf '{"ok":false,"error":"storage"}'
        return 1
    }
    if gen_config; then
        test_out=$("$core" -t -d "$data" -f "$cfg" 2>&1) && rc=0 || rc=$?
    else
        rc=1
        test_out=
    fi
    if [ "$rc" != 0 ]; then
        log_plugin 错误 "YAML 编辑预检失败（$name），已保留原配置"
        printf '%s\n' "$test_out" | tail -n 8 >> "$plugin_log" 2>/dev/null
        mv -f "$backup" "$data/yamls/$id.yaml" 2>/dev/null
        active_type=$old_type
        active_id=$old_id
        reason=$(printf '%s\n' "$test_out" |
            grep -E 'level=(error|fatal)' | tail -n 1 |
            sed -e 's/^.*msg="//' -e 's/"$//' | cut -c1-200)
        [ -n "$reason" ] || reason=$(printf '%s\n' "$test_out" | grep -v '^$' | tail -n 1 | cut -c1-200)
        printf '{"ok":false,"error":"yaml","reason":"%s"}' "$(jstr "$reason")"
        return 1
    fi
    rm -f "$backup"
    # 编辑的就是当前使用的配置才需要重启生效；原来没有任何配置则自动启用
    if [ "$old_type" = yaml ] && [ "$old_id" = "$id" ]; then
        restart_if_running || return 1
    elif [ -z "$old_type" ]; then
        write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
        restart_if_running || return 1
    fi
    log_plugin 信息 "YAML 编辑保存成功（$name，$size 字节）"
    printf '{"ok":true}'
}

api_yaml_del() {
    local id=$1
    case "$id" in ''|*[!0-9]*) printf '{"ok":false,"error":"invalid"}'; return 1 ;; esac
    load_settings
    [ -f "$data/yamls/$id.yaml" ] || { printf '{"ok":false,"error":"notfound"}'; return 1; }
    local name
    name=$(cat "$data/yamls/$id.name" 2>/dev/null)
    rm -f "$data/yamls/$id.yaml" "$data/yamls/$id.name" "$data/yamls/$id.time" 2>/dev/null ||
        { printf '{"ok":false,"error":"storage"}'; return 1; }
    if [ "$active_type" = yaml ] && [ "$active_id" = "$id" ]; then
        active_type=
        active_id=
        write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
        restart_if_running || return 1
    fi
    log_plugin 信息 "删除 YAML：${name:-$id}"
    printf '{"ok":true}'
}

api_yaml_use() {
    local id=$1
    case "$id" in ''|*[!0-9]*) printf '{"ok":false,"error":"invalid"}'; return 1 ;; esac
    load_settings
    [ -f "$data/yamls/$id.yaml" ] || { printf '{"ok":false,"error":"notfound"}'; return 1; }
    active_type=yaml
    active_id=$id
    active_name=$(cat "$data/yamls/$id.name" 2>/dev/null)
    write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
    restart_if_running || return 1
    printf '{"ok":true}'
}

# 巡检 cron 由总开关驱动：开则注册，关则注销且不留任何巡检进程。
sync_watch_cron() {
    if [ "${1:-$enabled}" = 1 ]; then
        /usr/sbin/cru a K3CLASHWatch '* * * * * /koolshare/k3clash/hook.sh' >/dev/null 2>&1
    else
        /usr/sbin/cru d K3CLASHWatch >/dev/null 2>&1
    fi
}

api_toggle() {
    local want=$1
    load_settings
    case "$want" in 1) enabled=1 ;; *) enabled=0 ;; esac
    write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
    sync_watch_cron "$enabled"
    if [ "$enabled" = 1 ]; then
        log_plugin 信息 "启用代理"
        start_runtime || { printf '{"ok":false,"error":"start"}'; return 1; }
    else
        log_plugin 信息 "停用代理"
        stop_runtime
    fi
    printf '{"ok":true}'
}

api_sub_update() {
    local code
    load_settings
    resolve_active
    running || { printf '{"ok":false,"error":"notrun"}'; return 1; }
    [ "$active_type" = sub ] || { printf '{"ok":false,"error":"nosub"}'; return 1; }
    code=$(curl -s -m 120 -o /dev/null -w '%{http_code}' -X PUT \
        -H "Authorization: Bearer $secret" \
        "http://127.0.0.1:$controller_port/providers/proxies/sub" 2>/dev/null)
    case "$code" in
        200|204) ;;
        *) log_plugin 错误 "订阅更新失败（${active_name:-$active_id}，HTTP $code）"
           printf '{"ok":false,"error":"provider"}'; return 1 ;;
    esac
    provider_meta || { printf '{"ok":false,"error":"provider"}'; return 1; }
    log_plugin 信息 "订阅已更新：${active_name:-$active_id}，$sub_nodes 个节点"
    printf '{"ok":true,"nodes":%s,"updated":"%s"}' "$sub_nodes" "$(jstr "$sub_updated")"
}

api_log() {
    # 增量协议：$1 = 已消费行数。返回 {"ok":true,"log":"...","offset":N}
    # offset 取「读文本前一刻」的总行数 ⇒ 竞态只会造成少量重复，绝不丢行。
    local off total text
    case "$1" in ''|*[!0-9]*) off=0 ;; *) off=$1 ;; esac
    if [ ! -r "$plugin_log" ]; then
        printf '{"ok":true,"log":"","offset":0,"reset":false}'
        return 0
    fi
    total=$(wc -l < "$plugin_log" 2>/dev/null | tr -d ' ')
    case "$total" in ''|*[!0-9]*) total=0 ;; esac
    reset=0
    if [ "$off" -gt "$total" ]; then
        off=0       # 日志被清空/内核重启：整体重发
        reset=1
    fi
    if [ "$off" -eq 0 ]; then
        text=$(tail -n 80 "$plugin_log" 2>/dev/null)
    else
        text=$(sed -n "$((off + 1)),\$p" "$plugin_log" 2>/dev/null)
    fi
    printf '{"ok":true,"log":"%s","offset":%s,"reset":%s}' "$(jlog "$text")" "$total" "$(jbool "$reset")"
}

api_log_clear() {
    : > "$plugin_log" 2>/dev/null
    log_plugin 信息 "插件日志已清空"
    printf '{"ok":true}'
}

# ---------- 插件自更新 ----------
# 浏览器从 GitHub release 下载离线包并经 /_upload 传到这里；本函数只做
# 校验、解包和拉起安装器（detached），真正安装由包内 install.sh 在后台完成
# ——它会把 control.sh 自己也替换掉，绝不能在本进程同步执行（脚本被覆盖时
# ash 可能读到半新半旧的指令）。进度看 update-install.log，完成与否以
# dbus softcenter_module_k3clash_version 为准。
update_limit=67108864

update_apply() {
    local id=$1 size=$2 upload stage inode pkg entry
    case "$id" in ''|*[!0-9]*) fail_update; return 1 ;; esac
    case "$size" in ''|*[!0-9]*) fail_update; return 1 ;; esac
    upload=/tmp/upload/k3clash-update-$id.tar.gz
    stage=/tmp/k3clash-update-$id
    [ "$size" -gt 0 ] && [ "$size" -le "$update_limit" ] || { fail_update; return 1; }
    [ -f "$upload" ] && [ ! -L "$upload" ] &&
        [ "$size" = "$(wc -c < "$upload" | tr -d ' ')" ] || { fail_update; return 1; }
    tar -tzf "$upload" >/dev/null 2>&1 || { fail_update; return 1; }
    rm -rf "$stage"
    mkdir -p "$stage" || { printf '{"ok":false,"error":"storage"}'; return 1; }
    tar -xzf "$upload" -C "$stage" 2>/dev/null || { fail_update; return 1; }
    # 官方离线包按 Koolshare 惯例多包一层：顶层 k3clash/ 是包根（install.sh
    # 在里面），里面又有一个同名 k3clash/ 放插件代码。目标布局是 install.sh
    # 与插件目录都在 stage 根。注意两层同名，只能逐项搬。
    if [ ! -f "$stage/install.sh" ] && [ -f "$stage/k3clash/install.sh" ]; then
        pkg=$stage/k3clash
        for entry in "$pkg"/.[!.]* "$pkg"/*; do
            case ${entry##*/} in k3clash) continue ;; esac
            mv "$entry" "$stage/" 2>/dev/null
        done
        for entry in "$pkg"/k3clash/.[!.]* "$pkg"/k3clash/*; do
            mv "$entry" "$stage/k3clash/" 2>/dev/null
        done
        rmdir "$pkg/k3clash" "$pkg" 2>/dev/null || true
    fi
    [ -f "$stage/install.sh" ] || { rm -rf "$stage"; fail_update; return 1; }
    [ -f "$stage/k3clash/control.sh" ] || [ -f "$stage/control.sh" ] || {
        rm -rf "$stage"; fail_update; return 1;
    }
    chmod 755 "$stage/install.sh" 2>/dev/null || true
    rm -f "$run/update-install.log"
    # update.lock 挡住 hook.sh 的 watch：安装期间别把代理拉起来。
    : > "$run/update.lock"
    (
        sh "$stage/install.sh" > "$run/update-install.log" 2>&1 < /dev/null
        rc=$?
        rm -rf "$stage" "$run/update.lock"
        echo "installer exit=$rc" >> "$run/update-install.log"
    # 关掉继承来的 fd，避免安装器带着锁去跑 install.sh 里的 control.sh stop。
    ) 7>&- 8>&- 9>&- &
    echo $! > "$run/update.pid"
    printf '{"ok":true,"started":true}'
}

fail_update() {
    printf '{"ok":false,"error":"update"}'
}

update_status() {
    local running=0 pid version logtail
    pid=$(cat "$run/update.pid" 2>/dev/null)
    case "$pid" in ''|*[!0-9]*) ;; *) kill -0 "$pid" 2>/dev/null && running=1 ;; esac
    version=$(dbus get softcenter_module_k3clash_version 2>/dev/null)
    logtail=$(tail -c 600 "$run/update-install.log" 2>/dev/null | tr -d '\r' | tr '\n' ' ' | tail -c 200)
    printf '{"ok":true,"version":"%s","running":%s,"log":"%s"}' \
        "$(jstr "$version")" "$running" "$(jstr "$logtail")"
}

# ---------- 主入口 ----------

case "$action" in
    start) start_runtime ;;
    stop) stop_runtime ;;
    restart) stop_runtime; sleep 1; start_runtime ;;
    watch)
        # cru 每分钟巡检：自愈内核与防火墙；安装期让路。
        [ -f "$run/update.lock" ] && exit 0
        load_settings
        # 软件中心的裸开关位 k3clash_enable 与本插件真实状态无关（真实开关是
        # data/settings 的 enabled）。它一旦为 1，软件中心会以「插件已经开启」
        # 为由拒绝卸载，且没有任何界面能把它改回来 —— 这里每分钟自愈。
        if [ "$(dbus get k3clash_enable 2>/dev/null)" = 1 ]; then
            dbus set k3clash_enable=0 2>/dev/null
        fi
        [ "$enabled" = 1 ] || exit 0
        # 内核日志是 nohup 直写 tmpfs 的，info 级每个连接一行、没有上界，
        # 长期跑会把 tmpfs（等于内存）吃掉。超过 1MB 只留尾部 500 行。
        if [ -f "$service_log" ] &&
            [ "$(wc -c < "$service_log" 2>/dev/null || echo 0)" -gt 1048576 ]; then
            tail -n 500 "$service_log" > "$service_log.tmp" 2>/dev/null &&
                mv -f "$service_log.tmp" "$service_log" 2>/dev/null
        fi
        if running; then
            if [ "$(runtime_mode)" = gateway ] && ! fw_present; then
                fw_add || :
            fi
        else
            # 开机前 30 秒不拉起（系统服务就绪期），由 delayed-start 定时接管
            up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
            case "$up" in ''|*[!0-9]*) up=999 ;; esac
            if [ "$up" -lt 30 ]; then
                exit 0
            fi
            start_runtime
        fi
        ;;
    delayed-start)
        # 开机钩子：延迟 30 秒后巡检启动（后台执行，不阻塞开机流程）
        ( sleep 30; "$0" watch >/dev/null 2>&1 ) &
        ;;
    status) api_status ;;
    update-apply)
        if update_apply "$1" "$2"; then exit 0; fi ;;
    update-status) update_status ;;
    toggle) api_toggle "$1" ;;
    sub-update) api_sub_update ;;
    log) api_log "$1" ;;
    log-clear) api_log_clear ;;
    save-mode) api_save_mode "$1" ;;
    save-secret) api_save_secret "$1" ;;
    sub-add) api_sub_add "$1" "$2" ;;
    sub-del) api_sub_del "$1" ;;
    sub-use) api_sub_use "$1" ;;
    yaml-import) api_yaml_import "$1" "$2" "$3" ;;
    yaml-get) api_yaml_get "$1" ;;
    yaml-edit) api_yaml_edit "$1" "$2" "$3" ;;
    yaml-del) api_yaml_del "$1" ;;
    yaml-use) api_yaml_use "$1" ;;
    *) exit 1 ;;
esac
