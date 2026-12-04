#!/bin/bash
# 停止 ARP 版方案：停进程 + 卸载 pf 规则 + 还原配置
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

VENV_PY="$SCRIPT_DIR/.venv/bin/python"

if [ "$EUID" -ne 0 ]; then
  echo "[INFO] 需要 root 清理 pf 规则，将请求 sudo..."
  exec sudo "$0" "$@"
fi

echo "[INFO] 停止 ARP 欺骗（会自动恢复车机 ARP 表）..."
pkill -INT -f "mac_arp.py" 2>/dev/null || true
sleep 2
pkill -f "mac_arp.py" 2>/dev/null || true

echo "[INFO] 停止代理和 DNS 伪造..."
pkill -f "proxy_server.py" 2>/dev/null || true
pkill -f "mac_dns_forge.py" 2>/dev/null || true

echo "[INFO] 卸载 pf 规则并还原 /etc/pf.conf（老版本可能留有 rdr）..."
"$VENV_PY" mac_pf.py teardown || true

rm -f arp.pid proxy.pid dns.pid
echo "[INFO] 已全部停止并还原。"
