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

# ---- 清理旧进程和旧规则（直接内联，不递归调用自身）----
pkill -f "mac_arp.py" 2>/dev/null || true
pkill -f "proxy_server.py" 2>/dev/null || true
"$VENV_PY" mac_pf.py teardown >/dev/null 2>&1 || true
sleep 1

# ---- 确保车机在 ARP 表中（先 ping 让它出现）----
echo "[INFO] 探测车机 $TARGET_IP ..."
ping -c 2 -t 3 "$TARGET_IP" >/dev/null 2>&1 || true

# ---- 渲染并加载 pf anchor（按 pf 语法插入到正确段位，不破坏系统 pf.conf）----
echo "[INFO] 加载 pf 规则: 车机 tcp/443 -> $LOCAL_IP:$PROXY_PORT ..."
TMP_ANCHOR="$(mktemp /tmp/mg4pf.XXXXXX)"
sed -e "s/__IFACE__/$IFACE/g" \
    -e "s/__TARGET_IP__/$TARGET_IP/g" \
    -e "s/__LOCAL_IP__/$LOCAL_IP/g" \
    -e "s/__PROXY_PORT__/$PROXY_PORT/g" \
    mac_pf.conf.template > "$TMP_ANCHOR"

if ! "$VENV_PY" mac_pf.py setup --anchor-file "$TMP_ANCHOR"; then
  rm -f "$TMP_ANCHOR"
  echo "[ERROR] pf 规则加载失败，已中止（未启动代理和 ARP）"
  exit 1
fi
rm -f "$TMP_ANCHOR"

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
