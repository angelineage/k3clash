#!/usr/bin/env bash
# k3clash 一键发布脚本
#
#   ./release.sh                 # 用 k3clash/version 里的版本直接发布
#   ./release.sh 0.1.5           # 升版本（同步 version + asp 缓存参数）后发布
#   ./release.sh --dry-run       # 只做检查 + 打包，不 push / 不建 Release
#   ./release.sh --device-test   # 打包后走软件中心 web 通道真机安装验证，再发布
#                                # 需要环境变量 K3_PASS=路由器登录密码
#
# 前置条件（本机已一次性配置好）：
#   - ~/.curlrc 含 ssl-no-revoke、git http.sslNoRevoke=true（schannel 吊销检查）
#   - core.sshCommand 走 K3 SOCKS 隧道（push 用）
#   - git credential helper 里有 github.com 的 PAT（建 Release 用）
#
# 可用环境变量覆盖：PROXY / K3_HOST / K3_USER / K3_PASS / K3_KEY / OWNER / REPO / COMMIT_MSG

set -euo pipefail
cd "$(dirname "$0")"
export PYTHONIOENCODING=utf-8   # Windows Python 输出中文 JSON 必须是 UTF-8

# ---------- 配置 ----------
# PROXY 显式置空（PROXY=""）表示本机直连 GitHub；未设置时走默认代理
PROXY="${PROXY-socks5h://192.168.50.1:7890}"
K3_HOST="${K3_HOST:-Nao@192.168.50.1}"
K3_KEY="${K3_KEY:-$HOME/.ssh/id_ed25519_k3xray}"
OWNER="${OWNER:-angelineage}"
REPO="${REPO:-k3clash}"
COMMIT_MSG="${COMMIT_MSG:-}"

PACK_ITEMS="install.sh .valid k3clash res scripts webs jffs"
IG_SSH="ssh -i $K3_KEY -o BatchMode=yes -o ConnectTimeout=8"

# ---------- 工具函数 ----------
log()  { printf '\n\033[36m==>\033[0m %s\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }
die()  { printf '\n\033[31m错误:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
    sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
}

# ---------- 参数 ----------
VER_ARG=""
DRY_RUN=0
DEVICE_TEST=0
for arg in "$@"; do
    case "$arg" in
        --dry-run|--check-only) DRY_RUN=1 ;;
        --device-test) DEVICE_TEST=1 ;;
        -h|--help) usage ;;
        -*) die "未知选项: $arg" ;;
        *) [ -z "$VER_ARG" ] || die "只能指定一个版本号"; VER_ARG="$arg" ;;
    esac
done

VER="${VER_ARG:-$(tr -d '[:space:]' < k3clash/version)}"
case "$VER" in
    [0-9]*.[0-9]*.[0-9]*) ;;
    *) die "版本号格式不对: '$VER'（应为 x.y.z）" ;;
esac

TAG="v$VER"
PKG="k3clash-offline-install-$VER.tar.gz"
TARBALL="dist/$PKG"

log "发布目标 $OWNER/$REPO $TAG"
[ "$DRY_RUN" = 1 ] && warn "DRY-RUN: 仍会同步版本号与打包（会改源文件），但不 push / 不建 Release"

# ---------- 0. 前置检查 ----------
log "0/6 前置检查"
for t in git curl tar python node ssh scp; do
    command -v "$t" >/dev/null 2>&1 || die "缺少工具: $t"
done
ok "工具齐全"
[ "$(git branch --show-current)" = main ] || warn "当前不在 main 分支"
git remote get-url origin >/dev/null 2>&1 || die "git remote origin 未配置"
grep -q 'ssl-no-revoke' ~/.curlrc 2>/dev/null && ok "curl 吊销检查已关闭" || warn "~/.curlrc 缺少 ssl-no-revoke（可能 TLS 失败）"
[ "$(git config --get http.sslNoRevoke)" = true ] && ok "git 吊销检查已关闭" || warn "git http.sslNoRevoke 未设"

# ---------- 1. 版本同步 ----------
log "1/6 版本同步"
CUR="$(tr -d '[:space:]' < k3clash/version)"
if [ "$VER" != "$CUR" ]; then
    printf '%s\n' "$VER" > k3clash/version
    python - "$VER" <<'PY'
import re, sys
v = sys.argv[1]
p = "webs/Module_k3clash.asp"
s = open(p, encoding="utf-8").read()
s2 = re.sub(r'(k3clash-ui\.js\?v=)[^"\']+', lambda m: m.group(1) + v, s)
if s2 == s:
    print("  ! asp 未找到缓存参数，请手动检查"); sys.exit(0)
open(p, "w", encoding="utf-8", newline="\n").write(s2)

# README 顶部「当前版本 **x.y.z**」一并同步
try:
    r = open("README.md", encoding="utf-8").read()
    r2 = re.sub(r'当前版本 \*\*[0-9.]+\*\*', '当前版本 **%s**' % v, r)
    if r2 != r:
        open("README.md", "w", encoding="utf-8", newline="\n").write(r2)
except OSError:
    pass
PY
    ok "version 与 asp 缓存参数已升到 $VER"
else
    ok "版本已是 $VER（未改动源文件）"
fi

# ---------- 2. 查错 ----------
log "2/6 查错（语法 / 交叉引用 / 泄漏审查）"
for f in install.sh k3clash/*.sh scripts/*.sh jffs/scripts/*; do
    [ -f "$f" ] || continue
    bash -n "$f" || die "Shell 语法错误: $f"
done
node --check res/k3clash-ui.js || die "JS 语法错误"
ok "语法校验通过"

# 软件中心的反恶意脚本扫描：install.sh 里出现这两个词（哪怕只是注释）
# 会被判成「会对软件中心文件进行修改」直接拒绝安装。
if grep -qE 'ks_tar_install|detect_package' install.sh 2>/dev/null; then
    die "install.sh 含软件中心禁用词（ks_tar_install / detect_package），离线安装会被拒绝"
fi
ok "无软件中心禁用词"

python - <<'PY'
import re, glob, sys
asp = open("webs/Module_k3clash.asp", encoding="utf-8").read()
js = open("res/k3clash-ui.js", encoding="utf-8").read()
api = open("scripts/k3clash_api.sh", encoding="utf-8").read()
errs = []

# JS 引用的 id 必须在 ASP
missing = [m for m in set(re.findall(r'element\("([\w-]+)"\)', js))
           if 'id="%s"' % m not in asp]
if missing: errs.append("JS 引用但 ASP 缺失 id: %s" % missing)

# JS 调用的 action 必须在 API 脚本中出现
acts = set(re.findall(r'api\(\s*"([\w-]+)"', js) + re.findall(r"api\(\s*'([\w-]+)'", js))
for a in sorted(acts):
    if not re.search(r'\b%s\b' % re.escape(a), api):
        errs.append("JS 调用的 action 不在 API 白名单: %s" % a)

# HTML 标签配平
for tag in ('section','div','span','label','button','select','textarea','p','h2','h3'):
    o = len(re.findall(r'<%s[\s>]' % tag, asp)); c = len(re.findall(r'</%s>' % tag, asp))
    if o != c: errs.append("标签不配平 %s: open=%d close=%d" % (tag, o, c))

# dev 残留
for name, s in (("asp", asp), ("js", js)):
    devs = set(re.findall(r'dev\d+', s))
    if devs: errs.append("%s 残留 dev 标记: %s" % (name, sorted(devs)))

# 凭据泄漏（不扫 data/ui/assets 前端资源）
patterns = [
    ("节点分享链接", r'(?:vless|trojan|vmess|ss)://'),
    ("UUID", r'\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b'),
    ("GitHub token", r'gh[pousr]_[A-Za-z0-9]{20,}'),
    ("已知密码", r'Qaz@12321|12345678'),
]
for f in ["install.sh", "k3clash/control.sh", "k3clash/hook.sh",
          "res/k3clash-ui.js", "scripts/k3clash_api.sh", "webs/Module_k3clash.asp"]:
    try: s = open(f, encoding="utf-8").read()
    except OSError: continue
    for label, pat in patterns:
        m = re.search(pat, s, re.I)
        if m: errs.append("疑似泄漏 %s 在 %s: %s" % (label, f, m.group(0)[:40]))

if errs:
    print("\n".join("  ✗ " + e for e in errs)); sys.exit(1)
print("  ✓ 交叉引用 / 标签配平 / 泄漏审查通过")
PY

grep -q "^$VER " CHANGELOG.txt || warn "CHANGELOG.txt 没有 $VER 条目（发行说明将用旧内容）"
ok "查错完成"

# ---------- 3. 打包 ----------
# koolshare 离线安装包必须有一层与插件同名的顶层目录：
# ks_tar_install.sh 解压后按 /tmp/<插件名>/install.sh 判断包名，
# 扁平打包（install.sh 在顶层）会被 find 到 /tmp/install.sh，
# 包名被推成 "tmp"，随后报「没有找到插件的web页面」直接退出。
log "3/6 打包"
mkdir -p dist
# --transform 在压缩时统一加一层 k3clash/ 前缀，不需要 staging 目录
# （Windows 上 rm -rf 临时目录会被安全策略拦下，导致脚本中断）。
tar czf "$TARBALL" --transform 's,^,k3clash/,' $PACK_ITEMS
ok "$TARBALL ($(du -h "$TARBALL" | cut -f1), $(tar -tzf "$TARBALL" | wc -l) 项)"
# 先把清单读进变量：tar | grep -q 会因 grep 提前退出触发 SIGPIPE，
# 在 set -o pipefail 下整个管道变成失败，误报"包内缺少"。
TAR_LIST=$(tar -tzf "$TARBALL")
printf '%s\n' "$TAR_LIST" | grep -qx 'k3clash/install.sh' ||
    die "包内缺少 k3clash/install.sh，软件中心离线安装会失败"
printf '%s\n' "$TAR_LIST" | grep -qx 'k3clash/webs/Module_k3clash.asp' ||
    die "包内缺少 k3clash/webs/Module_k3clash.asp，软件中心会报「没有找到插件的web页面」"
SHA=$(sha256sum "$TARBALL" | cut -d' ' -f1)
ok "sha256 $SHA"

# ---------- 4. 真机验证（可选） ----------
# 必须走软件中心「离线安装」的 web 通道：ks_tar_install.sh 解压后会校验
# /tmp/<插件名>/install.sh 和 webs/Module_<插件名>.asp，只有这条路径能暴露
# 包结构问题。SSH 直跑 install.sh 绕过了这两处校验，测不出来。
if [ "$DEVICE_TEST" = 1 ]; then
    log "4/6 真机验证（软件中心离线安装通道 $K3_HOST）"
    if [ -z "${K3_PASS:-}" ] && [ ! -f "$HOME/.k3pass" ]; then
        die "没有可用密码：设置 K3_PASS，或把密码写入 ~/.k3pass"
    fi
    python tools/web_install.py "$TARBALL" || die "软件中心离线安装失败（检查包结构与 install.sh 输出）"
    ok "web 通道安装成功"
    if $IG_SSH "$K3_HOST" 'echo ok' >/dev/null 2>&1; then
        $IG_SSH "$K3_HOST" "
            echo \"  版本: \$(dbus get softcenter_module_k3clash_version)\"
            echo \"  卸载保护位 k3clash_enable: [\$(dbus get k3clash_enable)]\"
            ls -l /koolshare/k3clash/mihomo /koolshare/webs/Module_k3clash.asp \
                  /koolshare/init.d/V98k3clash.sh 2>/dev/null | sed 's/^/  /'
            if [ -f /tmp/k3clash-run/update.lock ]; then echo '  ! update.lock 残留'; else echo '  ✓ 无残留锁'; fi
        " || warn "SSH 派生状态校验失败（不影响安装结论）"
    else
        warn "SSH 不可用，跳过派生状态校验"
    fi
else
    log "4/6 真机验证（跳过；加 --device-test 开启，密码取 K3_PASS 或 ~/.k3pass）"
fi

if [ "$DRY_RUN" = 1 ]; then
    log "DRY-RUN 结束，未 push / 未建 Release"
    exit 0
fi

# ---------- 5. Git 提交与推送 ----------
log "5/6 Git 提交与推送"
if [ -n "$(git status --porcelain)" ]; then
    [ -n "$COMMIT_MSG" ] || COMMIT_MSG="release: $TAG"
    git add -A
    git commit -m "$COMMIT_MSG" -q
    ok "已提交: $COMMIT_MSG"
else
    ok "工作区干净，无需提交"
fi
git tag -a "$TAG" -m "$TAG" 2>/dev/null && ok "已打 tag $TAG" || warn "tag $TAG 已存在，复用"
git push -q origin main && ok "push main"
git push -q origin "$TAG" && ok "push $TAG"

# ---------- 6. GitHub Release ----------
log "6/6 GitHub Release"
# token 来源优先级：GITHUB_TOKEN 环境变量 → git credential helper。
# GCM 在部分控制台（如 PowerShell 拉起的 bash）弹账号选择/确认时可能崩溃
# （「字符串绑定无效」），此时用环境变量绕过。
TOKEN="${GITHUB_TOKEN:-}"
if [ -z "$TOKEN" ]; then
    TOKEN="$(printf 'protocol=https\nhost=github.com\n\n' | git credential fill 2>/dev/null \
             | awk -F= '/^password=/{print substr($0,10)}')"
fi
[ -n "$TOKEN" ] || die "拿不到 GitHub token（设置 GITHUB_TOKEN 环境变量，或检查 git credential helper）"
trap 'unset TOKEN' EXIT
api() { curl -sS --ssl-no-revoke -m 40 -x "$PROXY" -H "Authorization: token $TOKEN" "$@"; }
json_id() { python -c 'import sys,json; d=json.loads(sys.stdin.buffer.read().decode("utf-8","replace")); print(d.get("id",""))'; }

# 发行说明：从 CHANGELOG 取本版本段落。
# 注意：JSON 必须经文件传给 curl——Windows Python 往管道写会把 \n 转成 \r\n，
# 命令替换剥掉 \n 后残留尾部 \r，GitHub 的 JSON 解析器会报
# 400 "Problems parsing JSON"（本地 json.loads 宽容、看不出来）。
BODY_FILE="dist/.release-body.json"
python - "$VER" "$BODY_FILE" <<'PY'
import sys, json, re
ver, path = sys.argv[1], sys.argv[2]
text = open("CHANGELOG.txt", encoding="utf-8").read().splitlines()
start = next((i for i,l in enumerate(text) if l.startswith(ver + " ")), None)
if start is None:
    notes = "见仓库 CHANGELOG.txt"
else:
    end = next((i for i in range(start+1, len(text)) if re.match(r'^\d+\.\d+\.\d+ ', text[i])), len(text))
    notes = "\n".join(text[start+1:end]).strip()
body = ("## K3 Clash %s\n\nKoolshare 梅林（RT-AC3100 / K3，armv7l）Clash.Meta 插件。\n\n"
        "### 本版变更\n%s\n\n"
        "### 安装\n软件中心 → 离线安装 → 上传 `k3clash-offline-install-%s.tar.gz`。\n"
        "安装保留已有订阅与配置；首次安装默认停用。\n\n"
        "### 说明\n- 透明代理仅路由器模式有效，AP 模式请用 SOCKS\n"
        "- 外部面板：`http://<K3 IP>:9090/ui/`\n") % (ver, notes, ver)
payload = {"tag_name": "v"+ver, "name": "v"+ver, "body": body,
           "draft": False, "prerelease": False}
with open(path, "w", encoding="utf-8", newline="\n") as f:
    json.dump(payload, f, ensure_ascii=False)
PY
# 发送前严格校验（尾部杂质也算失败）
python - "$BODY_FILE" <<'PY'
import json, sys
raw = open(sys.argv[1], "rb").read().decode("utf-8").strip()
json.loads(raw)
PY
ok "发行说明 JSON 已生成并校验：$BODY_FILE"

REL=$(api "https://api.github.com/repos/$OWNER/$REPO/releases/tags/$TAG")
RID=$(printf '%s' "$REL" | json_id 2>/dev/null || true)
if [ -z "$RID" ]; then
    REL=$(api -H 'Content-Type: application/json' --data-binary @"$BODY_FILE" \
          "https://api.github.com/repos/$OWNER/$REPO/releases")
    RID=$(printf '%s' "$REL" | json_id 2>/dev/null || true)
    [ -n "$RID" ] || die "创建 Release 失败: $(printf '%s' "$REL" | head -c 200)"
    ok "Release 已创建 (id=$RID)"
else
    ok "复用已有 Release (id=$RID)"
fi

# 同名附件先删再传（保证重跑幂等）
AID=$(api "https://api.github.com/repos/$OWNER/$REPO/releases/$RID/assets" \
      | python -c '
import sys, json
d = json.loads(sys.stdin.buffer.read().decode("utf-8","replace"))
print(next((a["id"] for a in d if a.get("name") == "'"$PKG"'"), ""))
' 2>/dev/null || true)
[ -z "$AID" ] || { api -X DELETE "https://api.github.com/repos/$OWNER/$REPO/releases/$RID/assets/$AID" >/dev/null; warn "已删除旧附件"; }

UP=$(curl -sS --ssl-no-revoke -m 300 -x "$PROXY" -H "Authorization: token $TOKEN" \
     -H 'Content-Type: application/gzip' --data-binary "@$TARBALL" \
     "https://uploads.github.com/repos/$OWNER/$REPO/releases/$RID/assets?name=$PKG")
printf '%s' "$UP" | python -c '
import sys, json
d = json.loads(sys.stdin.buffer.read().decode("utf-8","replace"))
if "message" in d and "browser_download_url" not in d:
    print("  ✗ 上传失败:", d["message"]); raise SystemExit(1)
print("  ✓ 附件:", d.get("name"), d.get("size"), "bytes")
print("  ✓", d.get("browser_download_url"))
' || die "附件上传失败"
unset TOKEN

log "发布完成"
printf '  Release: https://github.com/%s/%s/releases/tag/%s\n' "$OWNER" "$REPO" "$TAG"
printf '  安装包: %s\n' "$TARBALL"
printf '  sha256: %s\n' "$SHA"
