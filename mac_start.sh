#!/bin/bash
# Mac 版一键启动：DNS 劫持 + HTTPS 代理
# 用法: ./mac_start.sh 192.168.0.102
set -e

cd "$(dirname "$0")"

LOCAL_IP="${1:-$(ipconfig getifaddr en0)}"
if [ -z "$LOCAL_IP" ]; then
  echo "[ERROR] 无法确定本机 IP，请手动传入: ./mac_start.sh 192.168.0.102"
  exit 1
fi
echo "[INFO] 本机 IP: $LOCAL_IP"

if [ "$EUID" -ne 0 ]; then
  echo "[INFO] 需要 root 权限绑定 53/443，将请求 sudo..."
  exec sudo "$0" "$LOCAL_IP"
fi

echo "[INFO] 依赖检查..."
python3 -c "import cryptography, brotli" || python3 -m pip install cryptography brotli

# 清理旧进程
pkill -f "mac_dns.py" 2>/dev/null || true
pkill -f "proxy_server.py" 2>/dev/null || true
sleep 1

echo "[INFO] 启动 DNS 劫持服务..."
nohup python3 mac_dns.py --local-ip "$LOCAL_IP" > dns.log 2>&1 &
echo $! > dns.pid

echo "[INFO] 启动 HTTPS 代理..."
PROXY_GATEWAY="$LOCAL_IP" nohup python3 proxy_server.py > proxy.log 2>&1 &
echo $! > proxy.pid

sleep 2
echo "===== 启动完成 ====="
echo "DNS 日志: dns.log"
echo "代理日志: proxy.log"
echo ""
echo "下一步：在车机 WiFi 设置里，把 DNS 手动改为 $LOCAL_IP"
echo "停止请运行: ./mac_stop.sh"
