#!/bin/bash
# Mac 同网段方案（ARP 版）一键启动
# 适用：车机 WiFi 不能手动改 DNS 的情况
# 用法: ./mac_start_arp.sh <车机IP> [网关IP] [本机IP]
#   e.g. ./mac_start_arp.sh 192.168.0.101 192.168.0.1 192.168.0.102
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

TARGET_IP="${1:-}"
if [ -z "$TARGET_IP" ]; then
  echo "[ERROR] 请传入车机 IP: ./mac_start_arp.sh 192.168.0.101"
  exit 1
fi
GATEWAY_IP="${2:-192.168.0.1}"
LOCAL_IP="${3:-$(ipconfig getifaddr en0)}"
IFACE="en0"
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
  echo "[INFO] 检查依赖 (cryptography / brotli / scapy) ..."
  "$VENV_PY" -m pip install --quiet cryptography brotli scapy
  echo "[INFO] ARP 欺骗 / pf 重定向需要 root，将请求 sudo..."
  exec sudo "$0" "$@"
fi

# root 下不再重复装依赖（上面普通用户已装好）
echo "[INFO] root 模式，venv: $VENV_PY"

# ---- 清理旧进程和旧规则（直接内联，不递归调用自身）----
pkill -f "mac_arp.py" 2>/dev/null || true
pkill -f "proxy_server.py" 2>/dev/null || true
pfctl -a com.mg4inject -F all 2>/dev/null || true
sleep 1

# ---- 确保车机在 ARP 表中（先 ping 让它出现）----
echo "[INFO] 探测车机 $TARGET_IP ..."
ping -c 2 -t 3 "$TARGET_IP" >/dev/null 2>&1 || true

# ---- 生成并加载 pf 规则（独立 anchor，不动系统默认）----
PF_ANCHOR="com.mg4inject"
mkdir -p /etc/pf.anchors
sed -e "s/__IFACE__/$IFACE/g" \
    -e "s/__TARGET_IP__/$TARGET_IP/g" \
    -e "s/__PROXY_PORT__/$PROXY_PORT/g" \
    mac_pf.conf.template > /etc/pf.anchors/$PF_ANCHOR
pfctl -a "$PF_ANCHOR" -f /etc/pf.anchors/$PF_ANCHOR
# 在主规则里挂 anchor（幂等）
if ! grep -q "anchor \"$PF_ANCHOR\"" /etc/pf.conf; then
  cp /etc/pf.conf /etc/pf.conf.mg4bak
  printf '\nrdr-anchor "%s/*"\nanchor "%s/*"\nload anchor "%s" from "/etc/pf.anchors/%s"\n' \
    "$PF_ANCHOR" "$PF_ANCHOR" "$PF_ANCHOR" "$PF_ANCHOR" >> /etc/pf.conf
  pfctl -f /etc/pf.conf
fi
pfctl -e 2>/dev/null || true
echo "[INFO] pf 规则已加载: 车机 tcp/443 -> 127.0.0.1:$PROXY_PORT"

# ---- 启动代理（监听高端口，pf 从 443 转过来）----
echo "[INFO] 启动 HTTPS 代理 (127.0.0.1:$PROXY_PORT) ..."
PROXY_GATEWAY=127.0.0.1 PROXY_PORT="$PROXY_PORT" nohup "$VENV_PY" proxy_server.py > proxy.log 2>&1 &
echo $! > proxy.pid

# ---- 启动 ARP 欺骗 ----
echo "[INFO] 启动 ARP 欺骗 ..."
nohup "$VENV_PY" mac_arp.py --target "$TARGET_IP" --gateway "$GATEWAY_IP" --iface "$IFACE" > arp.log 2>&1 &
echo $! > arp.pid

sleep 3
echo "===== 启动完成 ====="
echo "代理日志: proxy.log   ARP 日志: arp.log"
echo ""
echo "现在去车机：应用商店 → 清除数据 → 搜「最美天气」→ 安装"
echo "停止请运行: ./mac_stop_arp.sh"
