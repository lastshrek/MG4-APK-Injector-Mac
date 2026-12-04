#!/bin/bash
# 停止 ARP 版方案：停进程 + 卸载 pf 规则 + 还原配置
cd "$(dirname "$0")"

if [ "$1" = "--cleanup" ]; then
  pkill -f "mac_arp.py" 2>/dev/null || true
  pkill -f "proxy_server.py" 2>/dev/null || true
  pfctl -a com.mg4inject -F all 2>/dev/null || true
  exit 0
fi

if [ "$EUID" -ne 0 ]; then
  echo "[INFO] 需要 root 清理 pf 规则，将请求 sudo..."
  exec sudo "$0" "$@"
fi

echo "[INFO] 停止 ARP 欺骗（会自动恢复车机 ARP 表）..."
pkill -INT -f "mac_arp.py" 2>/dev/null || true
sleep 2

echo "[INFO] 停止代理..."
pkill -f "proxy_server.py" 2>/dev/null || true

echo "[INFO] 卸载 pf 规则..."
pfctl -a com.mg4inject -F all 2>/dev/null || true
rm -f /etc/pf.anchors/com.mg4inject
if [ -f /etc/pf.conf.mg4bak ]; then
  mv /etc/pf.conf.mg4bak /etc/pf.conf
  pfctl -f /etc/pf.conf 2>/dev/null || true
fi

rm -f arp.pid proxy.pid
echo "[INFO] 已全部停止并还原。"
