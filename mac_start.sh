#!/bin/bash
# Mac 版一键启动：DNS 劫持 + HTTPS 代理
# 用法: ./mac_start.sh [本机IP]   不传则自动用 en0 的 IP
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

LOCAL_IP="${1:-$(ipconfig getifaddr en0)}"
if [ -z "$LOCAL_IP" ]; then
  echo "[ERROR] 无法确定本机 IP，请手动传入: ./mac_start.sh 192.168.x.x"
  exit 1
fi
echo "[INFO] 本机 IP: $LOCAL_IP"

# ---- 准备项目内虚拟环境（不依赖系统 Python 的 site-packages）----
# macOS 系统 Python 受 PEP 668 保护不能直接 pip install；
# 用 venv 隔离后无论 sudo 与否都能可靠找到依赖。
if [ ! -x .venv/bin/python ]; then
  echo "[INFO] 创建虚拟环境 .venv ..."
  PY="$(command -v python3 || true)"
  if [ -z "$PY" ]; then
    echo "[ERROR] 找不到 python3，请先安装（brew install python@3.11）"
    exit 1
  fi
  "$PY" -m venv .venv
fi
VENV_PY="$SCRIPT_DIR/.venv/bin/python"

echo "[INFO] 检查依赖 (cryptography / brotli) ..."
"$VENV_PY" -m pip install --quiet cryptography brotli

# ---- 提权（53/443 是特权端口）----
if [ "$EUID" -ne 0 ]; then
  echo "[INFO] 需要 root 权限绑定 53/443，将请求 sudo..."
  exec sudo "$0" "$LOCAL_IP"
fi

# ---- 清理旧进程 ----
pkill -f "mac_dns.py" 2>/dev/null || true
pkill -f "proxy_server.py" 2>/dev/null || true
sleep 1

echo "[INFO] 启动 DNS 劫持服务..."
nohup "$VENV_PY" -u mac_dns.py --local-ip "$LOCAL_IP" > dns.log 2>&1 &
echo $! > dns.pid

echo "[INFO] 启动 HTTPS 代理..."
PROXY_GATEWAY="$LOCAL_IP" nohup "$VENV_PY" -u proxy_server.py > proxy.log 2>&1 &
echo $! > proxy.pid

sleep 2
echo "===== 启动完成 ====="
echo "DNS 日志: dns.log"
echo "代理日志: proxy.log"
echo "Python:   $VENV_PY"
echo ""
echo "下一步：在车机 WiFi 设置里，把 DNS 手动改为 $LOCAL_IP"
echo "停止请运行: ./mac_stop.sh"
