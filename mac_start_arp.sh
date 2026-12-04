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
PROXY_PORT="${PROXY_PORT:-8443}"   # 用高端口避让，pf 从 443 重定向过来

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
  echo "[INFO] ARP 欺骗 / pf 重定向需要 root，将请求 sudo..."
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
pkill -f "proxy_server.py" 2>/dev/null || true
"$VENV_PY" mac_pf.py teardown >/dev/null 2>&1 || true
sleep 1

# ---- 确保车机在 ARP 表中（先 ping 让它出现）----
echo "[INFO] 探测车机 $TARGET_IP ..."
ping -c 2 -t 3 "$TARGET_IP" >/dev/null 2>&1 || true

# ---- 渲染 pf 规则并内联进 /etc/pf.conf 的主规则集（按段位插入）----
echo "[INFO] 加载 pf 规则: 车机 tcp/443 -> $LOCAL_IP:$PROXY_PORT ..."
TMP_RULES="$(mktemp /tmp/mg4pf.XXXXXX)"
sed -e "s/__IFACE__/$IFACE/g" \
    -e "s/__TARGET_IP__/$TARGET_IP/g" \
    -e "s/__LOCAL_IP__/$LOCAL_IP/g" \
    -e "s/__PROXY_PORT__/$PROXY_PORT/g" \
    mac_pf.conf.template > "$TMP_RULES"

if ! "$VENV_PY" mac_pf.py setup --rules-file "$TMP_RULES"; then
  rm -f "$TMP_RULES"
  echo "[ERROR] pf 规则加载失败，已中止（未启动代理和 ARP）"
  exit 1
fi
rm -f "$TMP_RULES"

# ---- 启动代理（绑定本机局域网 IP，pf 把车机 443 转过来）----
echo "[INFO] 启动 HTTPS 代理 ($LOCAL_IP:$PROXY_PORT) ..."
PROXY_GATEWAY="$LOCAL_IP" PROXY_PORT="$PROXY_PORT" nohup "$VENV_PY" -u proxy_server.py > proxy.log 2>&1 &
echo $! > proxy.pid

# ---- 启动 ARP 欺骗 ----
echo "[INFO] 启动 ARP 欺骗 ..."
nohup "$VENV_PY" -u mac_arp.py --target "$TARGET_IP" --gateway "$GATEWAY_IP" --iface "$IFACE" > arp.log 2>&1 &
echo $! > arp.pid

sleep 3

# ---- 启动自检 ----
echo "===== 启动自检 ====="
if kill -0 "$(cat proxy.pid)" 2>/dev/null; then
  echo "[OK] 代理进程存活 (pid $(cat proxy.pid))"
else
  echo "[FAIL] 代理已退出，见 proxy.log："
  tail -20 proxy.log 2>/dev/null || true
fi
if kill -0 "$(cat arp.pid)" 2>/dev/null; then
  echo "[OK] ARP 进程存活 (pid $(cat arp.pid))"
else
  echo "[FAIL] ARP 进程已退出，见 arp.log："
  tail -20 arp.log 2>/dev/null || true
fi
echo ""
echo "===== 启动完成 ====="
echo "代理日志: proxy.log   ARP 日志: arp.log"
echo ""
echo "现在去车机：应用商店 → 清除数据 → 搜「最美天气」→ 安装"
echo "停止请运行: ./mac_stop_arp.sh"
