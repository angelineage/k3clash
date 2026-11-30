#!/usr/bin/env python3
"""通过软件中心「离线安装」的 Web 通道把离线包装进真机。

这是唯一能验证包结构是否合规的测试方式：ks_tar_install.sh 会校验
/tmp/<插件名>/webs/Module_<插件名>.asp，扁平打包（install.sh 在包顶层）
在这里必然失败。SSH 直跑 install.sh **绕过**这两处校验，测不出问题。

流程：POST /login.cgi -> POST /_upload(multipart, 字段名=文件名)
     -> POST /_api/ {method: ks_tar_install.sh} -> 轮询 /_temp/soft_log.txt

用法：
    K3_PASS=xxx python tools/web_install.py dist/k3clash-offline-install-X.tar.gz
    可选环境变量：K3_HOST（默认 http://192.168.10.232）、K3_USER（默认 Nao）

退出码：0 安装成功 / 1 登录失败 / 2 超时 / 3 安装失败（软件中心日志报错）
"""
import base64
import http.cookiejar
import json
import os
import sys
import time
import urllib.parse
import urllib.request
import uuid

HOST = os.environ.get("K3_HOST", "http://192.168.10.232").rstrip("/")
USER = os.environ.get("K3_USER", "Nao")


def _read_pass():
    """密码来源：K3_PASS 环境变量，其次本机 ~/.k3pass（不进仓库、不进发布包）。"""
    pwd = os.environ.get("K3_PASS", "")
    if pwd:
        return pwd
    try:
        with open(os.path.expanduser("~/.k3pass"), encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return ""


PWD = _read_pass()

if len(sys.argv) < 2:
    print(__doc__)
    sys.exit(1)
pkg = sys.argv[1]
if not PWD:
    print("没有可用密码：设置 K3_PASS 环境变量，或写入 ~/.k3pass")
    sys.exit(1)
NAME = os.path.basename(pkg)
SIZE = os.path.getsize(pkg)

cj = http.cookiejar.CookieJar()
# 内网直连：环境里的 http_proxy/https_proxy 会把 192.168.10.232 也送去代理，
# 拿到代理自己的 200 页面，永远等不到 Set-Cookie。
op = urllib.request.build_opener(
    urllib.request.ProxyHandler({}),
    urllib.request.HTTPCookieProcessor(cj),
)
op.addheaders = [("User-Agent", "Mozilla/5.0 (k3clash web install)")]


def req(path, data=None, headers=None, timeout=120):
    r = urllib.request.Request(HOST + path, data=data, headers=headers or {})
    return op.open(r, timeout=timeout)


# ---------- 1. 登录 ----------
# 必须按 Main_Login.asp 表单把全部 hidden 字段一起提交，只发 login_authorization
# 会被 httpd 当成非法提交，302 回登录页且不发 cookie。
auth = base64.b64encode(f"{USER}:{PWD}".encode()).decode()
body = urllib.parse.urlencode({
    "group_id": "",
    "action_mode": "",
    "action_script": "",
    "action_wait": "5",
    "current_page": "Main_Login.asp",
    "next_page": "Main_Login.asp",
    "login_authorization": auth,
    "login_captcha": "",
}).encode()
resp = req("/login.cgi", body, {
    "Content-Type": "application/x-www-form-urlencoded",
    "Referer": HOST + "/Main_Login.asp",
    "Origin": HOST,
}, timeout=30)
cookie_names = [c.name for c in cj]
print(f"[1/4] 登录 HTTP {resp.status} cookie={cookie_names}")
if not any(c in ("asus_token", "asus_token_v2") for c in cookie_names):
    print("登录失败：未拿到会话 cookie（密码错误，或设备的 /tmp 运行时状态已损坏）")
    sys.exit(1)

# ---------- 2. 上传 ----------
boundary = "----k3clash" + uuid.uuid4().hex
with open(pkg, "rb") as f:
    payload = f.read()
head = (
    f"--{boundary}\r\n"
    f'Content-Disposition: form-data; name="{NAME}"; filename="{NAME}"\r\n'
    "Content-Type: application/gzip\r\n\r\n"
).encode()
data = head + payload + f"\r\n--{boundary}--\r\n".encode()
t0 = time.time()
resp = req("/_upload", data, {
    "Content-Type": "multipart/form-data; boundary=" + boundary,
    "Content-Length": str(len(data)),
}, timeout=600)
print(f"[2/4] 上传 {NAME} ({SIZE/1048576:.1f}MB) HTTP {resp.status} "
      f"耗时 {time.time()-t0:.1f}s")

# ---------- 3. 触发安装 ----------
mid = int(time.time() * 1000) % 100000000
post = {"id": mid, "method": "ks_tar_install.sh", "params": [],
        "fields": {"soft_name": NAME}}
resp = req("/_api/", json.dumps(post).encode(),
           {"Content-Type": "application/json"}, timeout=60)
print(f"[3/4] 触发安装 HTTP {resp.status} -> "
      f"{resp.read().decode('utf-8', 'replace')[:120]}")

# ---------- 4. 轮询日志 ----------
print("[4/4] 等待安装完成（轮询 /_temp/soft_log.txt）")
deadline = time.time() + 300
log = ""
while time.time() < deadline:
    try:
        log = req("/_temp/soft_log.txt", timeout=30).read().decode("utf-8", "replace")
        if "XU6J03M6" in log:
            break
    except Exception as exc:  # 上传/安装期间 httpd 可能短暂忙
        log = log or str(exc)
    time.sleep(2)
else:
    print("超时：日志里没有结束标记")
    print(log[-2000:])
    sys.exit(2)

text = log.replace("XU6J03M6", "").replace("\r\n", "\n").strip()
print("-" * 60)
print(text[-4000:])
print("-" * 60)

ok = "安装完成" in text and "安装失败" not in text
print("结果：", "安装成功" if ok else "安装失败（见上方日志）")
sys.exit(0 if ok else 3)
