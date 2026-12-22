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
# 用户自定义分流名单（JFFS 持久化）：每行一个域名/IP/CIDR 或 Clash 规则表达式
rules_direct=$data/rules-direct
rules_proxy=$data/rules-proxy
# 大陆直连绕过：网段列表缓存与 ipset 名
chn_list=$data/china_ip_list.txt
chn_time=$data/china_ip_list.time
chn_set=k3clash_chn
# UI 直连名单里的 IP/CIDR：内核直通 ipset。在 TCP REDIRECT 之前 RETURN，
# 让这些目标根本不进 mihomo（用户态 IP-CIDR 规则仅作 SOCKS 模式兜底）。
direct_set=k3clash_direct
# 规则数据库版本记录（由独立脚本 geo-update.sh 维护）
geo_ver=$data/geo-version
geo_check=$data/geo-lastcheck
geo_script=$root/geo-update.sh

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
    bypass_chn=0
    # DNS 分流：0=插件托管（阿里 DoH），1=国内用上游网关 DNS / 国外用 Google+CF DoH 经代理
    dns_split=0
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
    case "$bypass_chn" in 1) ;; *) bypass_chn=0 ;; esac
    case "$dns_split" in 1) ;; *) dns_split=0 ;; esac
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
        printf "bypass_chn=%s\n" "$bypass_chn" >> "$data/settings.new" &&
        printf "dns_split=%s\n" "$dns_split" >> "$data/settings.new" &&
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
# 用 grep -q 判断占用：命中返回 0（真，继续递增），未命中/文件缺失返回非零
# （假，停止）。此前用 `awk ... END{exit !found}`，未命中时返回 1，配合 while
# 的 `||` 会把「空闲」误判成「占用」，同一秒内连续导入会拿到相同 id 覆盖配置。
next_id() {
    local id
    id=$(date +%s)
    while [ -e "$data/yamls/$id.yaml" ] ||
        grep -qE "^$id[[:space:]]" "$data/subs" 2>/dev/null; do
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

# /proc/net/tcp 十六进制端口探测（避免 netstat）。只查 TCP LISTEN（st=0A）：
# 放弃 UDP TPROXY 后已没有 UDP 探测的调用者，旧代码靠 `FILENAME !~ /tcp/`
# 区分协议——既晦涩又依赖文件命名，且谁要是传 udp 进来会因为 st 列语义不同
# 而静默返回「没在监听」。这里把协议写死成 TCP，参数只留端口。
has_listener() { # $1=端口
    local hex
    hex=$(printf '%04X' "${1:-$mixed_port}")
    awk -v port=":$hex" '$2 ~ port "$" && $4 == "0A" {found=1}
        END {exit !found}' /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

ports_free() {
    has_listener "$mixed_port" && return 1
    has_listener "$controller_port" && return 1
    has_listener "$dns_port" && return 1
    if [ "$(effective_mode)" = gateway ]; then
        has_listener "$redir_port" && return 1
    fi
    return 0
}

# 端口是不是「这个 pid」在监听：从 /proc/net/tcp{,6} 取 LISTEN 的 socket inode，
# 再到 /proc/<pid>/fd 里比对。has_listener 只回答「有没有人在听」，并发启动时
# 抢不到端口的那一个会被它误判成启动成功 —— 抢输的 mihomo 只往日志里写一行
# "bind: address already in use"，进程自己并不退出，照样占着 70MB+ 内存空转。
pid_listens() { # $1=pid $2=端口
    local hex inode
    hex=$(printf '%04X' "${2:-$mixed_port}")
    inode=$(awk -v port=":$hex" '$2 ~ port "$" && $4 == "0A" {print $10; exit}' \
        /proc/net/tcp /proc/net/tcp6 2>/dev/null)
    [ -n "$inode" ] || return 1
    ls -l "/proc/$1/fd" 2>/dev/null | grep -q "socket:\[$inode\]"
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
    # geodata-mode/geoip-format/geodata-path 由插件统一托管：用户 YAML 里的
    # geodata-path 可能指向不存在的目录，geoip-format 也可能写成 dat/mmdb，
    # 组合起来会让 mihomo 找错文件甚至联网下载超时。剥掉后统一在
    # write_managed 里声明 geodata-mode: true + 插件数据目录。
    if ($0 ~ /^(geodata-mode|geoip-format|geodata-path):/) next
    if ($0 ~ /^(dns|tun|profile):/) { skip = 1; next }
    print
}'

write_managed() { # $1=effective_mode
    local eff=$1 geo=0
    # 判断依据必须是 GeoIP.dat：GEOIP 规则走 geodata 模式，只认这个文件。
    # 旧代码看的是 geoip.metadb（其实是 geosite 数据，已废弃），一旦该文件被
    # 清理，这里会误判成「没有库」而漏掉 GEOIP,CN 规则，国内流量全走代理。
    [ -f "$data/GeoIP.dat" ] && geo=1
    printf '\n# ==== 以下参数由插件托管（端口 / 外部控制 / DNS） ====\n'
    # GEOIP 规则只认 geodata 模式下的 GeoIP.dat：实测 geoip-format: metadb
    # 那个 408KB 文件里是 geosite 数据，规则 size=0、静默不匹配；缺 GeoIP.dat
    # 时 mihomo 还会联网下载并超时。统一声明 geodata 模式，路径指向插件数据目录。
    printf 'geodata-mode: true\n'
    printf 'geodata-path: /koolshare/k3clash/data\n'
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
    # 大陆绕过开启时，大陆域名先于其它条目拿真实 IP，配合 ipset RETURN 直通
    if bypass_chn_on; then
        printf '    - "geosite:cn"\n'
    fi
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
    # 直连名单里的域名也用真实 IP 解析：拿到 fake IP 时 IP-CIDR 直连规则
    # 匹配不到，DNS 层先放行更稳；强制代理名单不需要，保持 fake-ip 提速。
    fake_ip_filter_entries
    printf '  default-nameserver:\n'
    printf '    - 223.5.5.5\n'
    printf '    - 119.29.29.29\n'
    # DNS 分流（dns_split=1）：国内域名用上游网关下发的 DNS，国外域名用
    # Google/Cloudflare DoH 经代理出口。直连不通 Google/CF（实测两端点均超时），
    # 所以国外 DoH 必须带 #代理组名 走已有代理，否则解析必然失败。
    if [ "$dns_split" = 1 ]; then
        # 上游网关 DNS：优先取 WAN 口下发的（wan0_dns），回退 wan_dns、resolv.conf。
        # 注意不能用第二台 192.18.1.13 / 公网 218.2.135.1 解析内网域名：
        # 实测只有第一台 192.18.1.11 返回内网地址，其余返回公网错 IP。
        local upstream_dns primary_dns
        upstream_dns=$(nvram get wan0_dns 2>/dev/null | awk '{print $1}')
        [ -n "$upstream_dns" ] || upstream_dns=$(nvram get wan_dns 2>/dev/null | awk '{print $1}')
        [ -n "$upstream_dns" ] || upstream_dns=$(awk '/^nameserver/{print $2;exit}' /etc/resolv.conf 2>/dev/null)
        case "$upstream_dns" in *[!0-9.]*) upstream_dns=192.18.1.11 ;; esac
        [ -n "$upstream_dns" ] || upstream_dns=192.18.1.11
        primary_dns=$upstream_dns

        printf '  nameserver-policy:\n'
        # 国内域名 → 上游 DNS（明文 UDP；内网 DNS 直连可达，不经过本机劫持）
        printf '    "geosite:cn,private": "%s"\n' "$primary_dns"
        # 直连名单里的域名强制走上游内网 DNS，覆盖 geosite:cn 的优先级；
        # 这里用 string 值（单值），写入的是上面挑出的第一台内网 DNS。
        local dline darg dkey
        [ -f "$rules_direct" ] && while IFS= read -r dline || [ -n "$dline" ]; do
            dline=$(rules_clean_line "$dline")
            case "$dline" in ''|'#'*) continue ;; esac
            case "$dline" in
                *,*)
                    dkey=${dline%%,*}; darg=${dline#*,}; darg=${darg%%,*}
                    case "$dkey" in DOMAIN|DOMAIN-SUFFIX) printf '    "+.%s": "%s"\n' "$darg" "$primary_dns" ;; esac
                    ;;
                *)
                    printf '%s' "$dline" | grep -qE '^[0-9]+(\.[0-9]+){3}(/[0-9]+)?$' && continue
                    printf '%s' "$dline" | grep -qE '^[0-9A-Fa-f:]+(/[0-9]+)?$' && continue
                    case "$dline" in '*.'*) dline=${dline#*.} ;; esac
                    printf '    "+.%s": "%s"\n' "$dline" "$primary_dns"
                    ;;
            esac
        done < "$rules_direct"

        # 国外域名 → Google/Cloudflare DoH，经代理组出口（#代理组名 语法）
        local proxy_group
        proxy_group=$(proxy_policy_name)
        printf '  nameserver:\n'
        printf "    - 'https://8.8.8.8/dns-query#%s'\n" "$proxy_group"
        printf "    - 'https://1.1.1.1/dns-query#%s'\n" "$proxy_group"
    else
        # 默认：两个端点都在 223.0.0.0/8，实测 TLS 直连可通（~50ms）。此前用的
        # 120.53.53.53 在上层（光猫 / 上层代理）被接管，返回 502，等于一半查询
        # 打空，重启后前十秒还会因 TLS 未就绪拖出解析失败。
        printf '  nameserver:\n'
        printf '    - https://223.5.5.5/dns-query\n'
        printf '    - https://223.6.6.6/dns-query\n'
    fi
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
            # 缓存文件必须按订阅 id 隔离：共用一个 sub.yaml 时，切换订阅后
            # mihomo 看文件 mtime 还在 interval（86400s）内就不重新拉取，
            # 会拿着上一个订阅的节点继续跑最多一整天。
            printf '    path: providers/sub-%s.yaml\n' \
                "$(printf '%s' "$active_id" | tr -cd '0-9A-Za-z')"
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

# ---------- 用户自定义分流名单 ----------
# 两个名单都是 JFFS 上的纯文本，每行一个条目：
#   example.com                 → DOMAIN-SUFFIX（含子域）
#   1.2.3.0/24                  → IP-CIDR(...,no-resolve)
#   DOMAIN-SUFFIX,example.com   → 按 Clash 规则类型透传，策略由所在名单决定
# # 开头是注释，空行忽略。直连名单始终排在强制代理名单前面。

rules_clean_line() {
    printf '%s' "$1" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

# YAML 订阅的代理组名不固定（当前配置叫「代理选择」），从现有 rules 之前的
# proxy-groups 里取第一个 select 组；subscription 模式由 write_managed 生成 Proxy。
proxy_policy_name() {
    local name=
    if [ "$active_type" = yaml ]; then
        name=$(awk '
            /^[[:space:]]*proxy-groups:[[:space:]]*$/ { inpg=1; next }
            inpg && /^[A-Za-z]/ && $0 !~ /^[[:space:]]/ { exit }
            inpg && $0 ~ /^[[:space:]]*-[[:space:]]*name:/ {
                sub(/^[[:space:]]*-[[:space:]]*name:[[:space:]]*/, "")
                sub(/[[:space:]]+#.*$/, "")
                print; exit
            }
        ' "$cfg" 2>/dev/null)
        name=$(printf '%s' "$name" | tr -d '"')
    fi
    [ -n "$name" ] || name=Proxy
    printf '%s' "$name"
}

# 把名单文件展开成 rules 列表项（缩进与现有 rules: 对齐由 inject 处理）
rules_expand() {
    local file=$1 policy=$2 line key arg
    [ -f "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        line=$(rules_clean_line "$line")
        case "$line" in ''|'#'*) continue ;; esac
        case "$line" in
            *,*)
                key=${line%%,*}
                arg=${line#*,}
                case "$key" in
                    DOMAIN|DOMAIN-SUFFIX|DOMAIN-KEYWORD|GEOSITE|GEOIP|IP-CIDR|IP-CIDR6|PROCESS-NAME|DST-PORT|SRC-PORT)
                        printf -- '- %s,%s,%s\n' "$key" "$arg" "$policy"
                        ;;
                esac
                ;;
            *)
                case "$line" in
                    *.*|*:*)
                        if printf '%s' "$line" | grep -qE '^[0-9]+(\.[0-9]+){3}(/[0-9]+)?$'; then
                            printf -- '- IP-CIDR,%s,%s,no-resolve\n' "$line" "$policy"
                        elif printf '%s' "$line" | grep -qE '^[0-9A-Fa-f:]+(/[0-9]+)?$'; then
                            printf -- '- IP-CIDR6,%s,%s,no-resolve\n' "$line" "$policy"
                        else
                            case "$line" in '*.'*) line=${line#*.} ;; esac
                            printf -- '- DOMAIN-SUFFIX,%s,%s\n' "$line" "$policy"
                        fi
                        ;;
                    *) printf -- '- DOMAIN,%s,%s\n' "$line" "$policy" ;;
                esac
                ;;
        esac
    done < "$file"
}

# 直连域名不走 fake-ip：否则 DNS 返回 198.18.x.x，IP-CIDR 直连规则匹配不到。
fake_ip_filter_entries() {
    local line key arg
    [ -f "$rules_direct" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        line=$(rules_clean_line "$line")
        case "$line" in ''|'#'*) continue ;; esac
        case "$line" in
            *,*)
                key=${line%%,*}
                arg=${line#*,}
                arg=${arg%%,*}
                case "$key" in
                    DOMAIN|DOMAIN-SUFFIX) printf '    - "+.%s"\n' "$arg" ;;
                esac
                ;;
            *)
                printf '%s' "$line" | grep -qE '^[0-9]+(\.[0-9]+){3}(/[0-9]+)?$' && continue
                printf '%s' "$line" | grep -qE '^[0-9A-Fa-f:]+(/[0-9]+)?$' && continue
                case "$line" in '*.'*) line=${line#*.} ;; esac
                printf '    - "+.%s"\n' "$line"
                ;;
        esac
    done < "$rules_direct"
}

# 在现有 rules: 后面插入自定义规则；没有 rules: 时追加一个顶层 rules 块。
inject_custom_rules() {
    local proxy_policy rules tmp_rules tmp_cfg rule_indent
    proxy_policy=$(proxy_policy_name)
    # 订阅生成的规则缩进两个空格，YAML 订阅里的规则常在列 0；混用缩进会让
    # yaml.v3 报「did not find expected key」，所以按现有第一条规则对齐。
    rule_indent=$(awk '
        /^rules:/ { inrules=1; next }
        inrules && /^[ \t]*-[ \t]/ { match($0, /^[ \t]*/); print substr($0, 1, RLENGTH); exit }
        inrules && /^[A-Za-z]/ { exit }
    ' "$cfg" 2>/dev/null)
    rules=$( { rules_expand "$rules_direct" DIRECT; rules_expand "$rules_proxy" "$proxy_policy"; } |
        sed "s/^/$rule_indent/" )
    [ -n "$rules" ] || return 0
    tmp_rules=$run/custom-rules.$$
    tmp_cfg=$run/config.custom.$$
    printf '%s\n' "$rules" > "$tmp_rules" 2>/dev/null || return 1
    awk -v f="$tmp_rules" '
        BEGIN { while ((getline l < f) > 0) ins = ins l "\n" }
        !done && $0 ~ /^rules:[[:space:]]*(\[\][[:space:]]*)?(#.*)?$/ {
            # 兼容 `rules: []` / `rules: # 注释`：原样保留会在 END 里再补一个
            # rules:，YAML 出现重复键，mihomo 直接拒绝启动。这里统一改写成
            # 标准的块式 rules:，空数组成员的语义本来就等价于「暂时没有规则」。
            print "rules:"
            printf "%s", ins
            done = 1
            next
        }
        { print }
        END { if (!done) { print "rules:"; printf "%s", ins } }
    ' "$cfg" > "$tmp_cfg" 2>/dev/null || {
        rm -f "$tmp_rules" "$tmp_cfg"
        return 1
    }
    mv -f "$tmp_cfg" "$cfg" 2>/dev/null || {
        rm -f "$tmp_rules" "$tmp_cfg"
        return 1
    }
    rm -f "$tmp_rules"
    return 0
}

rules_validate_file() {
    local f=$1 line key
    [ -f "$f" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        line=$(rules_clean_line "$line")
        case "$line" in ''|'#'*) continue ;; esac
        case "$line" in *'"'*|*"'"*|*'`'*|*'\'*|*$'\t'*) return 1 ;; esac
        [ "${#line}" -le 512 ] || return 1
        case "$line" in
            *,*)
                key=${line%%,*}
                case "$key" in
                    DOMAIN|DOMAIN-SUFFIX|DOMAIN-KEYWORD|GEOSITE|GEOIP|IP-CIDR|IP-CIDR6|PROCESS-NAME|DST-PORT|SRC-PORT) ;;
                    *) return 1 ;;
                esac
                ;;
        esac
    done < "$f"
    return 0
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
    inject_custom_rules || { fail storage; return 1; }
    return 0
}

# ---------- 防火墙（仅网关透明代理模式）----------
# 一条 nat 链：TCP 全量 REDIRECT 到 redir_port；UDP 53 REDIRECT 到 dns_port。
# 本机流量走 OUTPUT 链不受影响，内核出站无回环；私有网段先 RETURN。

fw_lan() { nvram get lan_ifname 2>/dev/null; }

# ---------- 大陆直连绕过 ----------
# 思路：DNS 层给大陆域名回真实 IP（fake-ip-filter 加 geosite:cn），防火墙层把
# 大陆网段灌进 ipset 并在 TCP REDIRECT 之前 RETURN —— 这部分连接由内核 NAT
# 直通，不再进 mihomo 用户态。强制代理名单里的大陆域名会拿到真实 IP 而被绕过，
# 这是本功能与强制代理名单的已知冲突（海外目标不受影响）。

chn_urls='https://fastly.jsdelivr.net/gh/17mon/china_ip_list@master/china_ip_list.txt
https://testingcf.jsdelivr.net/gh/17mon/china_ip_list@master/china_ip_list.txt'

bypass_chn_on() {
    [ "$bypass_chn" = 1 ] && [ -s "$chn_list" ]
}

chn_refresh() {
    local now ts url ok=0 n
    now=$(date +%s)
    ts=$(cat "$chn_time" 2>/dev/null)
    case "$ts" in ''|*[!0-9]*) ts=0 ;; esac
    # 缓存 7 天内直接用；下载失败但缓存还在也继续用旧数据
    if [ -s "$chn_list" ] && [ $((now - ts)) -lt 604800 ]; then
        return 0
    fi
    for url in $chn_urls; do
        rm -f "$run/chn.new"
        curl -s -m 25 -o "$run/chn.new" "$url" 2>/dev/null || continue
        [ -s "$run/chn.new" ] || continue
        n=$(awk '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+$/ {c++} END{print c+0}' "$run/chn.new" 2>/dev/null)
        [ "${n:-0}" -ge 1000 ] || continue
        mv -f "$run/chn.new" "$chn_list" 2>/dev/null || continue
        printf '%s\n' "$now" > "$chn_time" 2>/dev/null
        log_plugin 信息 "大陆绕过网段列表已更新（$n 条）"
        ok=1
        break
    done
    rm -f "$run/chn.new"
    if [ "$ok" = 0 ] && [ ! -s "$chn_list" ]; then
        log_plugin 警告 "大陆绕过：网段列表下载失败且无缓存，本次按不绕过运行"
        return 1
    fi
    return 0
}

chn_ipset_load() {
    ipset -exist create "$chn_set" hash:net family inet maxelem 16384 2>/dev/null || return 1
    awk -v s="$chn_set" '{print "add", s, $1}' "$chn_list" 2>/dev/null |
        ipset -exist restore 2>/dev/null || return 1
    return 0
}

# 从 UI 直连名单构建内核直通 ipset。名单里两种条目都直通：
#   IP / CIDR（整行或 IP-CIDR,... 表达式） → 直接进 ipset
#   域名（整行或 DOMAIN(-SUFFIX),... 表达式）→ 用上游 DNS 解析 A 记录，
#       把解析出的 IPv4 也进 ipset；DNS 会变，watch 每分钟刷新（见下）。
# 这样 UI 白名单里手动加的 IP 或网址都在内核层 RETURN，不进 mihomo。
direct_ipset_load() {
    local dns tmp
    # 旧版本可能用不同的 maxelem 建过同名 set；-exist create 遇到几何不一致会
    # 直接失败。先销毁重建，确保参数一致（销毁期间的短暂空窗无害，随后立即灌入）。
    ipset destroy "$direct_set" 2>/dev/null || :
    ipset -exist create "$direct_set" hash:net family inet maxelem 4096 2>/dev/null || return 1
    tmp=$run/direct-ipset.$$
    # 上游内网 DNS（与 dns_split 的国内 DNS 同源）；解析域名用，确保拿到真实 IP
    dns=$(nvram get wan0_dns 2>/dev/null | awk '{print $1}')
    case "$dns" in ''|*[!0-9.]*) dns=192.18.1.11 ;; esac
    {
        # 1) IP / CIDR 条目
        awk -v s="$direct_set" '
            {
                line=$0; sub(/\r$/, "", line)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
                if (line=="" || line ~ /^#/) next
                net=""
                if (line ~ /^IP-CIDR,/) { split(line, a, ","); net=a[2] }
                else if (line ~ /^[0-9]/ && line !~ /,/) { net=line }
                if (net ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/[0-9]+)?$/) print "add", s, net
            }
        ' "$rules_direct" 2>/dev/null
        # 2) 域名条目 → 解析 A 记录 → IPv4
        awk '
            {
                line=$0; sub(/\r$/, "", line)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
                if (line=="" || line ~ /^#/) next
                host=""
                if (line ~ /^DOMAIN-SUFFIX,/ || line ~ /^DOMAIN,/) { split(line, a, ","); host=a[2] }
                else if (line !~ /,/ && line !~ /^[0-9]/ && line ~ /\./) { host=line }
                if (host != "") print host
            }
        ' "$rules_direct" 2>/dev/null | sort -u | while IFS= read -r host; do
            [ -n "$host" ] || continue
            busybox nslookup "$host" "$dns" 2>/dev/null |
                awk '/^Name:/{f=1;next} f && /^Address [0-9]+:/{print $3}' |
                grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' |
                awk -v s="$direct_set" '{print "add", s, $1}'
        done
    } > "$tmp" 2>/dev/null
    # 先清空再加：名单里删掉的网段/IP 不能残留在内核直通里
    ipset flush "$direct_set" 2>/dev/null || { rm -f "$tmp"; return 1; }
    if [ -s "$tmp" ]; then
        ipset -exist restore < "$tmp" 2>/dev/null
        rc=$?
        rm -f "$tmp"
        [ "$rc" = 0 ] || return 1
    else
        rm -f "$tmp"
    fi
    return 0
}

# 每 5 分钟刷新一次名单里域名的解析结果（DNS 变化/续期后仍直通）。
# 由 watch 每分钟调用，内部用时间戳节流，不解析时零开销。
direct_ipset_refresh() {
    local now ts
    now=$(date +%s)
    ts=$(cat "$run/direct-refresh.time" 2>/dev/null)
    case "$ts" in ''|*[!0-9]*) ts=0 ;; esac
    [ $((now - ts)) -ge 300 ] || return 0
    direct_ipset_load || return 1
    printf '%s\n' "$now" > "$run/direct-refresh.time"
    return 0
}

fw_add() {
    local lan cidr lan_ip
    lan=$(fw_lan)
    case "$lan" in ''|*[!a-zA-Z0-9_.-]*) return 1 ;; esac
    lan_ip=$(nvram get lan_ipaddr 2>/dev/null)
    iptables -t nat -N "$fw_chain" 2>/dev/null || iptables -t nat -F "$fw_chain"
    # DNS to the router itself must be redirected before the private-range
    # RETURN rules, otherwise clients resolve through dnsmasq and get poisoned IPs.
    case "$lan_ip" in ''|*[!0-9.]*) ;; *)
        iptables -t nat -A "$fw_chain" -d "$lan_ip" -p udp --dport 53 -j REDIRECT --to-ports "$dns_port" || return 1
        iptables -t nat -A "$fw_chain" -d "$lan_ip" -p tcp --dport 53 -j REDIRECT --to-ports "$dns_port" || return 1 ;;
    esac
    for cidr in 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 \
        172.16.0.0/12 192.168.0.0/16 224.0.0.0/4 240.0.0.0/4; do
        iptables -t nat -A "$fw_chain" -d "$cidr" -j RETURN || return 1
    done
    # 大陆网段先 RETURN（内核 NAT 直通），必须在 TCP REDIRECT 之前
    if bypass_chn_on; then
        if chn_ipset_load; then
            iptables -t nat -A "$fw_chain" -m set --match-set "$chn_set" dst -j RETURN || return 1
        else
            log_plugin 警告 "大陆绕过：ipset 加载失败，本次 TCP 全量进内核"
        fi
    fi
    # UI 直连名单里的 IP/CIDR：内核层直接 RETURN。必须在 TCP REDIRECT 之前，
    # 否则包先进了 mihomo，用户态再判 DIRECT 也无法到达 WAN 侧同网段设备。
    if direct_ipset_load; then
        iptables -t nat -A "$fw_chain" -m set --match-set "$direct_set" dst -j RETURN || return 1
    else
        log_plugin 警告 "直连名单：ipset 加载失败，名单 IP 本次仍会进入内核代理"
    fi
    iptables -t nat -A "$fw_chain" -p tcp -j REDIRECT --to-ports "$redir_port" || return 1
    iptables -t nat -A "$fw_chain" -p udp --dport 53 -j REDIRECT --to-ports "$dns_port" || return 1
    iptables -t nat -C PREROUTING -i "$lan" -j "$fw_chain" 2>/dev/null ||
        iptables -t nat -I PREROUTING 1 -i "$lan" -j "$fw_chain" || return 1
    printf '%s\n' "$lan" > "$run/firewall"
    return 0
}

fw_del() {
    local lan rule
    # 不能因为 $run/firewall 丢了就直接返回：tmpfs 被清（手动删除、空间告急、
    # 安装器清 /tmp）后链还挂在 PREROUTING 上，内核一停，全 LAN 的 TCP 会被
    # REDIRECT 到没人监听的 redir_port，表现就是「插件关了但全网断网」。
    lan=
    [ -f "$run/firewall" ] && { read -r lan < "$run/firewall" 2>/dev/null; }
    [ -n "$lan" ] || lan=$(fw_lan)
    case "$lan" in ''|*[!a-zA-Z0-9_.-]*) lan= ;; esac
    if [ -n "$lan" ]; then
        while iptables -t nat -D PREROUTING -i "$lan" -j "$fw_chain" 2>/dev/null; do :; done
    fi
    # 兜底：按链名把所有指向本链的跳转全删掉（接口名变了也清得掉）
    if iptables -t nat -S PREROUTING 2>/dev/null | grep -qF -- "-j $fw_chain"; then
        iptables -t nat -S PREROUTING 2>/dev/null | grep -F -- "-j $fw_chain" |
            while IFS= read -r rule; do
                iptables -t nat -D ${rule#-A } 2>/dev/null
            done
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
    # 串行化：cron 巡检与用户操作并发时只允许一个实例拉起内核（mkdir 原子锁）。
    # 必须先建 $run：它在 tmpfs 上，开机后第一次启动（正好是用户点「开启」那一下）
    # 时目录还不存在，此时 mkdir "$run/start.lock" 因父目录缺失返回 ENOENT，被
    # 当成「已有别的实例在启动」空等 20 秒，然后 rm -rf 掉锁自己冲进去 —— 锁在
    # 最需要它的时候恰好是个摆设（0.1.9 双内核事故的根因）。
    ensure_run >/dev/null 2>&1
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
    # 订阅缓存已按 id 隔离（providers/sub-<id>.yaml）：启动时清掉非当前订阅的
    # 缓存与旧版共用的 sub.yaml，防止 JFFS 被废弃缓存吃掉。正在使用的绝不删，
    # 否则每次启动都强制重新拉订阅。
    for f in "$data/providers"/sub*.yaml; do
        [ -f "$f" ] || continue
        if [ "$active_type" = sub ] &&
            [ "$f" = "$data/providers/sub-$(printf '%s' "$active_id" | tr -cd '0-9A-Za-z').yaml" ]; then
            continue
        fi
        rm -f "$f"
    done
    if ! ports_free; then
        # 端口被占但 running() 为假：多半是上次异常退出留下的孤儿内核
        # （pid 文件随 /tmp 丢失，进程还占着 7890/9090/1053）。kill_orphans
        # 按 argv[0] 精确匹配二进制，只清理本插件的内核，不会误杀别的进程。
        kill_orphans
        ports_free || { fail port; return 1; }
    fi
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
        has_listener "$controller_port" && has_listener "$mixed_port" && break
        attempt=$((attempt + 1))
        sleep 1
    done
    if ! kill -0 "$pid" 2>/dev/null ||
        ! pid_listens "$pid" "$controller_port" ||
        ! pid_listens "$pid" "$mixed_port"; then
        # 自己没抢到端口：如果另一个实例正在正常服务，让它继续跑，只收掉自己。
        # 绝不能走 stop_runtime —— 它的 kill_orphans 会把正在服务的那个一起杀掉。
        other=$(pidof mihomo 2>/dev/null | tr ' ' '\n' | grep -v "^$pid$" | head -n 1)
        if [ -n "$other" ] && pid_listens "$other" "$mixed_port"; then
            kill -9 "$pid" 2>/dev/null
            printf '%s\n' "$other" > "$run/pid"
            log_plugin 警告 "并发启动：内核已由 PID $other 接管，本次实例退出"
            return 0
        fi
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
        if [ "$bypass_chn" = 1 ]; then
            chn_refresh || :
        fi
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

# 只给 api_sub_update 用（前端读它返回的 data.nodes 做「订阅已更新：N 个节点」
# 的反馈）。status 不再调它：那边填的字段没有任何消费者，白付一次 HTTP。
provider_meta() {
    sub_nodes=0
    sub_updated=
    local resp
    resp=$(api_call GET /providers/proxies/sub)
    [ -n "$resp" ] || return 1
    # 节点数：mihomo v1.19.x 的 provider 响应里每个节点对象带一个 "alive" 字段，
    # 顶层 provider 对象没有。旧代码数 "id":，但该版本节点字段叫 "name" 不是
    # "id"，导致 sub_nodes 恒为 0，「订阅已更新：0 个节点」的反馈是错的。
    sub_nodes=$(printf '%s' "$resp" | grep -o '"alive":' | wc -l)
    sub_updated=$(printf '%s' "$resp" | sed -n 's/.*"updatedAt":"\([^"]*\)".*/\1/p')
    # 本地/兼容型 provider 没有真实拉取时间，updatedAt 是 Go 零值
    # 0001-01-01T00:00:00Z，直接当「未知」处理，别把这个零时间塞给前端。
    case "$sub_updated" in ''|0001-01-01T00:00:00Z) sub_updated= ;; esac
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
    # 这里不再调 provider_meta：它要向内核发一次 HTTP（最长 5s 超时）外加几个
    # fork，只为填 sub.nodes / sub.updated，而前端全仓库零引用这两个字段
    # （ASP 里 .sub-line / .sub-updated 只剩 CSS，DOM 元素早已不在）。
    # 页面开着时 status 每 30 秒轮询一次，白白付出这部分开销。节点数仍由
    # sub-update 按需返回（前端那里才真的读 data.nodes）。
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
    chn_entries=0
    [ -s "$chn_list" ] && chn_entries=$(wc -l < "$chn_list" 2>/dev/null | tr -d ' ')
    case "$chn_entries" in ''|*[!0-9]*) chn_entries=0 ;; esac
    # 规则库版本（由 geo-update.sh 维护）：date|geoip条数|geosite条数
    local gv gdate gip gsite gcheck gbusy
    gv=$(cat "$geo_ver" 2>/dev/null)
    gdate=${gv%%|*}; gip=${gv#*|}; gip=${gip%%|*}; gsite=${gv##*|}
    case "$gdate" in ''|*[0-9]*) ;; *) gdate= ;; esac
    [ -n "$gdate" ] || gdate=$(date -r "$data/GeoSite.dat" +%Y-%m-%d 2>/dev/null || echo "-")
    case "$gip" in ''|*[!0-9]*) gip=0 ;; esac
    case "$gsite" in ''|*[!0-9]*) gsite=0 ;; esac
    gcheck=$(cat "$geo_check" 2>/dev/null)
    case "$gcheck" in ''|*[!0-9]*) gcheck=0 ;; esac
    [ -f "$run/geo-update.lock" ] && gbusy=true || gbusy=false
    printf '{"ok":true,"enabled":%s,"running":%s,"error":"%s","mode":"%s","effective":"%s","router_mode":"%s","router_sw":"%s","plugin":"%s","core":"%s","secret":"%s","lan_ip":"%s","last_log":"%s","active":{"type":"%s","id":"%s","name":"%s"},"subs":[%s],"yamls":[%s],"fw":%s,"bypass_chn":%s,"chn_entries":%s,"dns_split":%s,"geo":{"date":"%s","geoip":%s,"geosite":%s,"checked":%s,"busy":%s},"ports":{"mixed":%s,"redir":%s,"controller":%s,"dns":%s}}' \
        "$(jbool "$enabled")" "$(jbool "$run_state")" "$(jstr "${err:-}")" "$proxy_mode" "$eff" \
        "$(router_mode)" "$(nvram get sw_mode 2>/dev/null)" "$(jstr "$plugin_version")" \
        "$(jstr "$core_version")" "$(jstr "$secret")" "$(jstr "$lan_ip")" "$(jstr "$last_log")" \
        "$active_type" "$(jstr "$active_id")" "$(jstr "$active_name")" \
        "$subs_json" "$yamls_json" \
        "$(fw_present && printf true || printf false)" \
        "$(jbool "$bypass_chn")" "$chn_entries" "$(jbool "$dns_split")" \
        "$(jstr "$gdate")" "$gip" "$gsite" "$gcheck" "$gbusy" \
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

api_save_bypass() {
    local want=$1
    case "$want" in 0|1) ;; *) printf '{"ok":false,"error":"mode"}'; return 1 ;; esac
    load_settings
    if [ "$bypass_chn" = "$want" ]; then
        printf '{"ok":true}'
        return 0
    fi
    bypass_chn=$want
    write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
    if [ "$want" = 1 ]; then
        [ "$(effective_mode)" = gateway ] && chn_refresh || :
    else
        # 关闭时清空集合，释放几百 KB 内存
        ipset flush "$chn_set" 2>/dev/null
    fi
    log_plugin 信息 "大陆直连绕过内核：$([ "$want" = 1 ] && echo 开启 || echo 关闭)"
    restart_if_running || { printf '{"ok":false,"error":"restart"}'; return 1; }
    printf '{"ok":true}'
}

api_save_dns_split() {
    local want=$1 upstream
    case "$want" in 0|1) ;; *) printf '{"ok":false,"error":"mode"}'; return 1 ;; esac
    load_settings
    if [ "$dns_split" = "$want" ]; then
        printf '{"ok":true}'
        return 0
    fi
    if [ "$want" = 1 ]; then
        # 上游必须能解析内网域名：取 WAN 下发的首台，为空则用已知的网关地址
        upstream=$(nvram get wan0_dns 2>/dev/null | awk '{print $1}')
        case "$upstream" in *[!0-9.]*|'') upstream=$(nvram get wan_dns 2>/dev/null | awk '{print $1}') ;; esac
        case "$upstream" in *[!0-9.]*|'') upstream=192.18.1.11 ;; esac
    fi
    dns_split=$want
    write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
    log_plugin 信息 "DNS 国内外分流：$([ "$want" = 1 ] && echo 开启 || echo 关闭)（上游 ${upstream:-原配置}）"
    restart_if_running || { printf '{"ok":false,"error":"restart"}'; return 1; }
    printf '{"ok":true}'
}

# 触发规则库检查更新：启动独立脚本（后台），立即返回，不阻塞面板
api_geo_update() {
    if [ ! -x "$geo_script" ]; then
        printf '{"ok":false,"error":"internal"}'
        return 1
    fi
    if [ -f "$run/geo-update.lock" ]; then
        printf '{"ok":false,"error":"busy"}'
        return 1
    fi
    ( "$geo_script" >/dev/null 2>&1 ) &
    printf '{"ok":true,"msg":"后台检查已启动"}'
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
    # 该订阅的节点缓存一起清掉，别在 JFFS 上留孤儿文件
    rm -f "$data/providers/sub-$id.yaml" 2>/dev/null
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
    awk -F '\t' -v id="$id" '$1==id{found=1} END{exit !found}' "$data/subs" 2>/dev/null ||
        { printf '{"ok":false,"error":"notfound"}'; return 1; }
    # 不必在这里解析名称：write_settings 并不持久化 active_name，
    # 每次 load_settings + resolve_active 都会从 subs / yamls 文件重新读出来。
    active_type=sub
    active_id=$id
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
    # 编辑的就是当前使用的配置才需要重启生效；原来没有任何配置则自动启用。
    # 预检通过但重启失败也回滚（与 rules-save 同策略）：宁可保留旧 YAML，
    # 也不能让代理停着、还把坏配置留在 active 上。
    if [ "$old_type" = yaml ] && [ "$old_id" = "$id" ]; then
        if ! restart_if_running; then
            mv -f "$backup" "$data/yamls/$id.yaml" 2>/dev/null
            gen_config >/dev/null 2>&1 || :
            start_runtime >/dev/null 2>&1 || :
            log_plugin 错误 "YAML 应用失败，已回滚并尝试恢复内核"
            printf '{"ok":false,"error":"restart"}'; return 1
        fi
    elif [ -z "$old_type" ]; then
        write_settings || { printf '{"ok":false,"error":"storage"}'; return 1; }
        restart_if_running || return 1
    fi
    rm -f "$backup"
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
    # 同 api_sub_use：active_name 不持久化，resolve_active 每次重读 .name 文件。
    active_type=yaml
    active_id=$id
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

# ---------- 自定义分流名单 API ----------

api_rules_get() {
    local direct= proxy=
    [ -f "$rules_direct" ] && direct=$(cat "$rules_direct" 2>/dev/null)
    [ -f "$rules_proxy" ] && proxy=$(cat "$rules_proxy" 2>/dev/null)
    printf '{"ok":true,"direct":"%s","proxy":"%s"}' "$(jlog "$direct")" "$(jlog "$proxy")"
}

api_rules_save() {
    # 名单正文经 /_upload 传入：软件中心拼 API 参数时不会给含换行/# 的文本加引号，
    # 直接当参数传会被 shell 截断。这里只接收两个上传令牌与字节数。
    local dtok=$1 dsize=$2 ptok=$3 psize=$4
    local du=/tmp/upload/k3clash-yaml-$dtok.yaml pu=/tmp/upload/k3clash-yaml-$ptok.yaml
    local dt=$data/rules-direct.new pt=$data/rules-proxy.new
    local dbak=$run/rules-direct.bak pbak=$run/rules-proxy.bak
    local test_out rc=1 reason
    case "$dtok$ptok" in ''|*[!0-9A-Za-z]*) printf '{"ok":false,"error":"invalid"}'; return 1 ;; esac
    case "$dsize$psize" in ''|*[!0-9]*) printf '{"ok":false,"error":"invalid"}'; return 1 ;; esac
    [ "$dsize" -ge 0 ] && [ "$dsize" -le 16384 ] &&
        [ "$psize" -ge 0 ] && [ "$psize" -le 16384 ] || {
        rm -f "$du" "$pu"
        printf '{"ok":false,"error":"invalid"}'; return 1
    }
    [ -f "$du" ] && [ ! -L "$du" ] && [ "$dsize" = "$(wc -c < "$du" 2>/dev/null | tr -d ' ')" ] &&
        [ -f "$pu" ] && [ ! -L "$pu" ] && [ "$psize" = "$(wc -c < "$pu" 2>/dev/null | tr -d ' ')" ] || {
        rm -f "$du" "$pu"
        printf '{"ok":false,"error":"upload"}'; return 1
    }
    cp -f "$du" "$dt" 2>/dev/null || {
        rm -f "$du" "$pu"; printf '{"ok":false,"error":"storage"}'; return 1
    }
    cp -f "$pu" "$pt" 2>/dev/null || {
        rm -f "$du" "$pu" "$dt"; printf '{"ok":false,"error":"storage"}'; return 1
    }
    rm -f "$du" "$pu"
    [ "$(wc -l < "$dt" 2>/dev/null | tr -d ' ')" -le 200 ] &&
        [ "$(wc -l < "$pt" 2>/dev/null | tr -d ' ')" -le 200 ] &&
        rules_validate_file "$dt" && rules_validate_file "$pt" || {
        rm -f "$dt" "$pt"
        printf '{"ok":false,"error":"invalid"}'; return 1
    }
    if [ -f "$rules_direct" ]; then
        cp -p "$rules_direct" "$dbak" 2>/dev/null || {
            rm -f "$dt" "$pt"; printf '{"ok":false,"error":"storage"}'; return 1
        }
    else
        : > "$dbak" 2>/dev/null || {
            rm -f "$dt" "$pt"; printf '{"ok":false,"error":"storage"}'; return 1
        }
    fi
    if [ -f "$rules_proxy" ]; then
        cp -p "$rules_proxy" "$pbak" 2>/dev/null || {
            rm -f "$dt" "$pt"; printf '{"ok":false,"error":"storage"}'; return 1
        }
    else
        : > "$pbak" 2>/dev/null || {
            rm -f "$dt" "$pt"; printf '{"ok":false,"error":"storage"}'; return 1
        }
    fi
    mv -f "$dt" "$rules_direct" 2>/dev/null || {
        rm -f "$dt" "$pt"; printf '{"ok":false,"error":"storage"}'; return 1
    }
    mv -f "$pt" "$rules_proxy" 2>/dev/null || {
        rm -f "$pt"
        if [ -s "$dbak" ]; then mv -f "$dbak" "$rules_direct" 2>/dev/null
        else rm -f "$rules_direct"; fi
        printf '{"ok":false,"error":"storage"}'; return 1
    }
    if gen_config; then
        test_out=$("$core" -t -d "$data" -f "$cfg" 2>&1) && rc=0
    else
        rc=1
    fi
    if [ "$rc" != 0 ]; then
        if [ -s "$dbak" ]; then mv -f "$dbak" "$rules_direct" 2>/dev/null
        else rm -f "$rules_direct"; fi
        if [ -s "$pbak" ]; then mv -f "$pbak" "$rules_proxy" 2>/dev/null
        else rm -f "$rules_proxy"; fi
        gen_config >/dev/null 2>&1 || :
        reason=$(printf '%s\n' "$test_out" | grep -E 'level=(error|fatal)' | tail -n 1 |
            sed -e 's/^.*msg="//' -e 's/"$//' | cut -c1-200)
        [ -n "$reason" ] || reason=$(printf '%s\n' "$test_out" | grep -v '^$' | tail -n 1 | cut -c1-200)
        log_plugin 错误 "自定义分流名单预检失败，已保留原名单"
        printf '{"ok":false,"error":"invalid","reason":"%s"}' "$(jstr "$reason")"
        return 1
    fi
    log_plugin 信息 "自定义分流名单已保存（直连 $(wc -l < "$rules_direct" | tr -d ' ') 行，代理 $(wc -l < "$rules_proxy" | tr -d ' ') 行）"
    if ! restart_if_running; then
        # 预检通过但重启失败也回滚：宁可保留旧名单，也不能把代理停掉。
        if [ -s "$dbak" ]; then mv -f "$dbak" "$rules_direct" 2>/dev/null
        else rm -f "$rules_direct"; fi
        if [ -s "$pbak" ]; then mv -f "$pbak" "$rules_proxy" 2>/dev/null
        else rm -f "$rules_proxy"; fi
        gen_config >/dev/null 2>&1 || :
        start_runtime >/dev/null 2>&1 || :
        rm -f "$dbak" "$pbak"
        log_plugin 错误 "自定义分流名单应用失败，已回滚并尝试恢复内核"
        printf '{"ok":false,"error":"restart"}'; return 1
    fi
    rm -f "$dbak" "$pbak"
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
            # UI 直连名单里域名的解析结果会变，定期刷新内核直通 ipset
            if [ "$(runtime_mode)" = gateway ] && fw_present; then
                direct_ipset_refresh || :
            fi
            # 规则库自动检查：每 7 天由独立脚本后台执行，失败不影响运行
            if [ -x "$geo_script" ] && [ ! -f "$run/geo-update.lock" ]; then
                gc=$(cat "$geo_check" 2>/dev/null)
                case "$gc" in ''|*[!0-9]*) gc=0 ;; esac
                if [ $(($(date +%s) - gc)) -ge 604800 ]; then
                    ( "$geo_script" >/dev/null 2>&1 ) &
                fi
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
    rules-get) api_rules_get ;;
    rules-save) api_rules_save "$1" "$2" "$3" "$4" ;;
    update-apply)
        if update_apply "$1" "$2"; then exit 0; fi ;;
    update-status) update_status ;;
    toggle) api_toggle "$1" ;;
    sub-update) api_sub_update ;;
    log) api_log "$1" ;;
    log-clear) api_log_clear ;;
    save-mode) api_save_mode "$1" ;;
    save-secret) api_save_secret "$1" ;;
    save-bypass) api_save_bypass "$1" ;;
    save-dns-split) api_save_dns_split "$1" ;;
    geo-update) api_geo_update ;;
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
