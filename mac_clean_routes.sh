#!/bin/bash
# 清理 TUN/VPN 残留路由（Clash/Surge 等退出后遗留的 utun 接口与拆分路由）
#
# 背景：macOS 不允许 destroy 别人用套接字创建的 utun，
#       `ifconfig utunN destroy` 会报 SIOCIFDESTROY: Invalid argument。
#       但这些接口上的路由可以逐条删除，删完出网就恢复了。
#
# 用法:
#   ./mac_clean_routes.sh              # 需要 sudo（会自动请求）
#   ./mac_clean_routes.sh --dry-run    # 只打印将要删除什么，不动手
#   ./mac_clean_routes.sh --iface utun5   # 只处理指定接口
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

DRY=0
ONLY=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --iface)   shift; ONLY="${1:-}" ;;
    *)         echo "[ERROR] 未知参数: $1"; exit 1 ;;
  esac
  shift
done

LAN_IFACE="${IFACE:-en0}"
PROBE_IP="${PROBE_IP:-223.5.5.5}"

if [ "$EUID" -ne 0 ] && [ "$DRY" -eq 0 ]; then
  echo "[INFO] 删除路由需要 root，将请求 sudo..."
  exec sudo "$0" "$@"
fi

probe() {
  route -n get "$PROBE_IP" 2>/dev/null | awk '/interface:/{i=$2} /gateway:/{g=$2} END{printf "%s %s", (i?i:"?"), (g?g:"no-gateway")}'
}

echo "[INFO] 当前出网探测: $PROBE_IP -> $(probe)"
echo ""

# 收集路由表里出现的、非本机 LAN 接口的隧道类接口
CANDIDATES="$(
  netstat -rn -f inet 2>/dev/null \
    | awk -v lan="$LAN_IFACE" '$NF != lan && $NF != "lo0" && $NF ~ /^(utun|tun|tap|ppp|ipsec)/ {print $NF}' \
    | sort -u
)"

if [ -n "$ONLY" ]; then
  CANDIDATES="$ONLY"
fi

if [ -z "$CANDIDATES" ]; then
  echo "[OK] 路由表里没有隧道类接口残留"
  echo "     $PROBE_IP -> $(probe)"
  exit 0
fi

TOTAL=0
for i in $CANDIDATES; do
  N="$(netstat -rn -f inet 2>/dev/null | awk -v d="$i" '$NF == d' | wc -l | tr -d ' ')"
  ADDR="$(ifconfig "$i" 2>/dev/null | awk '/inet /{print $2; exit}')"
  echo "[FOUND] $i  地址: ${ADDR:-无}  路由: $N 条"

  if [ "$N" -eq 0 ]; then
    continue
  fi

  if [ "$DRY" -eq 1 ]; then
    netstat -rn -f inet 2>/dev/null | awk -v d="$i" '$NF == d {printf "         route delete -net %s\n", $1}' | head -8
    [ "$N" -gt 8 ] && echo "         ...（共 $N 条）"
    continue
  fi

  # 先尝试销毁接口（对 ifconfig 创建的 utun 有效，对进程持有的会失败，忽略即可）
  ifconfig "$i" destroy 2>/dev/null || true

  # 逐条删除仍指向该接口的路由
  # netstat 会省略末尾零（如 "1" 表示 1.0.0.0/8、"2/7" 表示 2.0.0.0/7），
  # 先用 python 归一化成标准 CIDR，route 才稳定识别。
  DEL=0
  while read -r p; do
    [ -z "$p" ] && continue
    if route delete -net "$p" >/dev/null 2>&1; then
      DEL=$((DEL + 1))
    fi
  done < <(
    netstat -rn -f inet 2>/dev/null \
      | awk -v d="$i" '$NF == d {print $1}' \
      | python3 -c '
import sys
for line in sys.stdin:
    s = line.strip()
    if not s:
        continue
    if "/" in s:
        print(s)
    else:
        parts = s.split(".")
        print("%s/%d" % (".".join(parts + ["0"] * (4 - len(parts))), 8 * len(parts)))
'
  )

  LEFT="$(netstat -rn -f inet 2>/dev/null | awk -v d="$i" '$NF == d' | wc -l | tr -d ' ')"
  echo "[DONE]  $i  已删除 $DEL 条，剩余 $LEFT 条"
  TOTAL=$((TOTAL + DEL))
done

echo ""
echo "===== 结果 ====="
echo "[INFO] $PROBE_IP -> $(probe)"
echo "[INFO] 默认路由: $(route -n get default 2>/dev/null | awk '/gateway:/{g=$2} /interface:/{i=$2} END{printf "%s via %s", i, g}')"

case "$(probe)" in
  "$LAN_IFACE "*) echo "[OK] 出网已回到 ${LAN_IFACE}" ;;
  *) echo "[WARN] 出网仍未走 ${LAN_IFACE}" ;;
esac

if [ "$TOTAL" -eq 0 ] && [ "$DRY" -eq 0 ]; then
  echo ""
  echo "[提示] 一条路由都没删掉，通常是仍有进程持有该隧道并立即重建。"
  echo "       最可靠的清理方式是重启 Mac（重启后残留接口和路由一定会消失）。"
fi
