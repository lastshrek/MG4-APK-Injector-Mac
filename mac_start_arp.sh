#!/bin/bash
# Mac 同网段方案（ARP 版）一键启动
# 适用：车机 WiFi 不能手动改 DNS 的情况
# 用法: ./mac_start_arp.sh <车机IP> [网关IP] [本机IP]
#   e.g. ./mac_start_arp.sh 192.168.0.101 192.168.0.1 192.168.0.102
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# ---- 解析 --force / --fix-tun（其余参数按位置解释）----
FORCE_ROUTE=0
FIX_TUN=0
_ARGS=()
for _a in "$@"; do
  case "$_a" in
    --force)    FORCE_ROUTE=1 ;;
    --fix-tun)  FIX_TUN=1 ;;
    *)          _ARGS+=("$_a") ;;
  esac
done
if [ "${#_ARGS[@]}" -gt 0 ]; then set -- "${_ARGS[@]}"; else set --; fi

TARGET_IP="${1:-}"
if [ -z "$TARGET_IP" ]; then
  echo "[ERROR] 请传入车机 IP: ./mac_start_arp.sh 192.168.0.101"
  exit 1
fi
GATEWAY_IP="${2:-192.168.0.1}"
IFACE="${IFACE:-en0}"
LOCAL_IP="${3:-$(ipconfig getifaddr "$IFACE")}"
PROXY_PORT="${PROXY_PORT:-443}"   # 车机直连 Mac:443，无需 pf 重定向

echo "[INFO] 车机: $TARGET_IP  网关: $GATEWAY_IP  本机: $LOCAL_IP  接口: $IFACE"

# ---- venv 与依赖 ----
if [ ! -x .venv/bin/python ]; then
  echo "[INFO] 创建虚拟环境 .venv ..."
  python3 -m venv .venv
fi
VENV_PY="$SCRIPT_DIR/.venv/bin/python"

# ---- 提权（在 sudo 之前就把依赖装好，避免 root 下 pip 权限问题）----
if [ "$EUID" -ne 0 ]; then
  if ! "$VENV_PY" -c "import cryptography, brotli, scapy" 2>/dev/null; then
    echo "[INFO] 安装依赖 (cryptography / brotli / scapy) ..."
    "$VENV_PY" -m pip install --quiet cryptography brotli scapy
  fi
  echo "[INFO] ARP 欺骗 / DNS 伪造 / 监听 443 需要 root，将请求 sudo..."
  exec sudo "$0" "$@"
fi

echo "[INFO] root 模式，venv: $VENV_PY"

# ---- 前置检查：TUN/VPN 是否劫持了出网路由 ----
# 若 Clash/Surge 等开过 TUN 模式（哪怕进程已退出，接口和路由残留），
# 车机被重定向过来的包、以及代理自己回源 DNS，都会被丢进隧道后消失，
# 表现为 SYN 一直重传、代理日志一条连接都没有。
route_iface() {  # $1=IP -> "iface gateway"
  local out iface gw
  out="$(route -n get "$1" 2>/dev/null || true)"
  iface="$(printf '%s\n' "$out" | awk '/interface:/{print $2; exit}')"
  gw="$(printf '%s\n' "$out" | awk '/gateway:/{print $2; exit}')"
  echo "${iface:-?} ${gw:-?}"
}

find_tun_hijack() {
  local hits="" ip iface gw
  for ip in 223.5.5.5 119.29.29.29; do
    read -r iface gw <<EOF
$(route_iface "$ip")
EOF
    case "$iface" in
      utun*|tun*|tap*|ppp*|ipsec*) hits="$hits $iface" ;;
      *) [ "$iface" != "$IFACE" ] && [ -n "$iface" ] && hits="$hits $iface" ;;
    esac
  done
  # 去重
  printf '%s\n' $hits | sort -u | tr '\n' ' '
}

HIJACK="$(find_tun_hijack)"

if [ -n "${HIJACK// /}" ]; then
  echo ""
  echo "[WARN] 出网路由被其他接口劫持:$HIJACK"
  for i in $HIJACK; do
    echo "       $i -> $(ifconfig "$i" 2>/dev/null | awk '/inet /{print $2}')"
    echo "       路由条目: $(netstat -rn -f inet 2>/dev/null | awk -v d="$i" '$NF==d' | wc -l | tr -d ' ')"
  done
  echo "       探测: 223.5.5.5 -> $(route_iface 223.5.5.5)"
  echo ""

  if [ "$FIX_TUN" -eq 1 ]; then
    for i in $HIJACK; do
      case "$i" in
        utun*|tun*|tap*)
          echo "[FIX] 尝试销毁残留接口 $i ..."
          ifconfig "$i" destroy 2>/dev/null || echo "       destroy 被拒（进程持有的 utun 属正常），改删路由"
          ;;
        *) echo "[SKIP] $i 不是 utun 类接口，跳过" ;;
      esac
    done
    sleep 1
    HIJACK="$(find_tun_hijack)"

    # destroy 对别人用套接字创建的 utun 无效，退回删路由
    if [ -n "${HIJACK// /}" ] && [ -x ./mac_clean_routes.sh ]; then
      echo "[FIX] 接口仍在，改为逐条删除指向它的路由 ..."
      ./mac_clean_routes.sh || true
      HIJACK="$(find_tun_hijack)"
    fi
    if [ -z "${HIJACK// /}" ]; then
      echo "[OK] 路由已恢复，出网走 $IFACE / $GATEWAY_IP"
    fi
  fi

  if [ -n "${HIJACK// /}" ]; then
    cat <<EOF

[ERROR] 仍有接口劫持出网流量:$HIJACK
        这会让车机的包和代理的回源全部丢进黑洞（SYN 重传、无 SYN-ACK）。

处理办法（任选其一）：
  1) 在 Clash Verge / Surge / Stash 里关闭「TUN 模式」并退出应用
  2) 客户端已退出但接口残留，直接销毁接口：
$(for i in $HIJACK; do echo "       sudo ifconfig $i destroy"; done)
  3) 让本脚本自动处理（仅销毁 utun 类接口）：
       sudo ./mac_start_arp.sh $TARGET_IP $GATEWAY_IP $LOCAL_IP --fix-tun
  4) 确认无影响后可跳过检查（不推荐，通常会导致完全不通）：
       sudo ./mac_start_arp.sh $TARGET_IP $GATEWAY_IP $LOCAL_IP --force
EOF
    if [ "$FORCE_ROUTE" -eq 0 ] && [ "$FIX_TUN" -eq 0 ]; then
      exit 1
    fi
    echo ""
    echo "[WARN] 已按 --force 继续，若车机无流量请回头处理上面的路由问题"
  fi
fi

# ---- 清理旧进程和旧规则（直接内联，不递归调用自身）----
pkill -f "mac_arp.py" 2>/dev/null || true
pkill -f "mac_dns_forge.py" 2>/dev/null || true
pkill -f "proxy_server.py" 2>/dev/null || true
# 老版本可能残留 pf rdr 规则，必须清掉，否则车机的包会被改写去 8443
"$VENV_PY" mac_pf.py teardown >/dev/null 2>&1 || true
sleep 1

# ---- 确保车机在 ARP 表中（先 ping 让它出现）----
echo "[INFO] 探测车机 $TARGET_IP ..."
ping -c 2 -t 3 "$TARGET_IP" >/dev/null 2>&1 || true

# 说明：不再使用 pf rdr 重定向。
# macOS 上 rdr 把转发流量改写到本机端口后，代理回的 SYN-ACK 源地址仍是本机 IP，
# 车机当初是发往公网 IP 的，源地址对不上会直接丢弃，三次握手永远完不成
# （表现为 pf 计数在涨、但 netstat 无连接、代理无日志）。
# 改为：ARP 冒充网关 + 伪造 DNS 应答，让车机主动连 Mac:443。

# ---- 启动代理（直接监听 443，车机会连到这里）----
echo "[INFO] 启动 HTTPS 代理 ($LOCAL_IP:$PROXY_PORT) ..."
PROXY_GATEWAY="$LOCAL_IP" PROXY_PORT="$PROXY_PORT" nohup "$VENV_PY" -u proxy_server.py > proxy.log 2>&1 &
echo $! > proxy.pid

# ---- 启动 DNS 伪造（抢答车机发往网关的商店域名查询）----
echo "[INFO] 启动 DNS 伪造 ..."
nohup "$VENV_PY" -u mac_dns_forge.py --target "$TARGET_IP" --local-ip "$LOCAL_IP" --iface "$IFACE" > dns.log 2>&1 &
echo $! > dns.pid

# ---- 启动 ARP 欺骗 ----
echo "[INFO] 启动 ARP 欺骗 ..."
nohup "$VENV_PY" -u mac_arp.py --target "$TARGET_IP" --gateway "$GATEWAY_IP" --iface "$IFACE" > arp.log 2>&1 &
echo $! > arp.pid

sleep 3

# ---- 启动自检 ----
echo "===== 启动自检 ====="
if kill -0 "$(cat proxy.pid)" 2>/dev/null; then
  if lsof -nP -iTCP:"$PROXY_PORT" -sTCP:LISTEN 2>/dev/null | grep -q LISTEN; then
    echo "[OK] 代理存活且正在监听 $LOCAL_IP:$PROXY_PORT (pid $(cat proxy.pid))"
  else
    echo "[WARN] 代理进程存活但 $PROXY_PORT 未监听，见 proxy.log："
    tail -10 proxy.log 2>/dev/null || true
  fi
else
  echo "[FAIL] 代理已退出，见 proxy.log："
  tail -20 proxy.log 2>/dev/null || true
fi
if kill -0 "$(cat dns.pid)" 2>/dev/null; then
  echo "[OK] DNS 伪造进程存活 (pid $(cat dns.pid))"
else
  echo "[FAIL] DNS 伪造进程已退出，见 dns.log："
  tail -20 dns.log 2>/dev/null || true
fi
if kill -0 "$(cat arp.pid)" 2>/dev/null; then
  echo "[OK] ARP 进程存活 (pid $(cat arp.pid))"
else
  echo "[FAIL] ARP 进程已退出，见 arp.log："
  tail -20 arp.log 2>/dev/null || true
fi
echo ""
echo "===== 启动完成 ====="
echo "代理日志: proxy.log   DNS 日志: dns.log   ARP 日志: arp.log"
echo ""
echo "现在去车机：应用商店 → 搜「最美天气」→ 进详情页 → 安装"
echo "停止请运行: ./mac_stop_arp.sh"
