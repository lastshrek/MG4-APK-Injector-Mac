#!/bin/bash
# 停止 Mac 版 DNS + 代理服务
cd "$(dirname "$0")"

echo "[INFO] 停止服务..."
pkill -f "mac_dns.py" 2>/dev/null || true
pkill -f "proxy_server.py" 2>/dev/null || true
rm -f dns.pid proxy.pid
echo "[INFO] 已停止。车机 WiFi 的 DNS 记得改回自动（如 192.168.0.1）"
