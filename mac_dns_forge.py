#!/usr/bin/env python3
"""
ARP 模式下的 DNS 伪造器（车机无法改 DNS 时使用）

背景
----
车机不能手动设置 DNS，但 ARP 欺骗已经让 Mac 冒充网关，车机的 DNS 查询
（发往网关 :53）实际都会先到 Mac。因为目标 IP 还是网关地址，本机 53 端口的
socket 收不到这些包，所以这里用 scapy 在二层嗅探，命中商店域名就**立即抢答**，
赶在真实网关的回包之前把结果改成 Mac 的 IP。

效果
----
车机把商店域名解析成 Mac 的局域网 IP，随后**主动**连到 Mac:443。
这条连接是正常的 TCP（源、目的地址都合法），不依赖 pf 的任何地址改写，
所以不会出现 rdr 那种"回程地址对不上导致握手卡死"的问题。

用法
----
    sudo .venv/bin/python mac_dns_forge.py \
        --target 192.168.0.101 --local-ip 192.168.0.102 --iface en0
"""
import argparse
import json
import os
import sys
import time

BASE = os.path.dirname(os.path.abspath(__file__))
RULES_PATH = os.path.join(BASE, "store_rules.json")


def log(msg, level="INFO"):
    print(f"[{time.strftime('%H:%M:%S')}] [{level}] {msg}", flush=True)


def load_suffixes(path=RULES_PATH):
    """需要伪造的域名后缀（含子域）。"""
    with open(path, "r", encoding="utf-8") as f:
        rules = json.load(f)
    out = set()
    for sec in ("serve", "patch"):
        for r in rules.get(sec) or []:
            h = (r.get("host") or "").rstrip(".").lower()
            if h:
                out.add(h)
    # 证书 SAN 里是 *.z-onesoft.com，通配覆盖所有子域
    out.add("z-onesoft.com")
    return sorted(out)


def matches(qname, suffixes):
    q = qname.rstrip(".").lower()
    for s in suffixes:
        if q == s or q.endswith("." + s):
            return True
    return False


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--target", required=True, help="车机 IP")
    ap.add_argument("--local-ip", required=True, help="Mac 的局域网 IP")
    ap.add_argument("--iface", default="en0")
    ap.add_argument("--rules", default=RULES_PATH)
    args = ap.parse_args()

    try:
        from scapy.all import DNS, DNSRR, IP, UDP, send, sniff
    except ImportError:
        log("缺少 scapy，请先安装: .venv/bin/python -m pip install scapy", "ERROR")
        return 2

    suffixes = load_suffixes(args.rules)
    log(f"DNS 伪造已启动: 监听 {args.iface} 上车机 {args.target} 的 :53 查询")
    log(f"命中域名 -> {args.local_ip}")
    for s in suffixes:
        log(f"  -> {s}")
    log("未命中的域名不处理，由真实网关正常应答")

    n = {"ok": 0}

    def handle(pkt):
        try:
            if not pkt.haslayer(DNS) or not pkt.haslayer(IP):
                return
            dns = pkt[DNS]
            if dns.qr != 0 or dns.qd is None:
                return
            qname = dns.qd.qname.decode("ascii", "replace").rstrip(".")
            if not matches(qname, suffixes):
                return

            qtype = dns.qd.qtype
            # 只有 A 记录给出本机 IP；AAAA(28) 与 HTTPS(65) 一律回空答案，
            # 否则车机会优先走 IPv6 / 拿到真实 ipv4hint 从而绕过代理。
            if qtype == 1:
                an = DNSRR(rrname=dns.qd.qname, type="A", ttl=60, rdata=args.local_ip)
                desc = f"A {args.local_ip}"
            else:
                an = None
                desc = "NODATA"

            resp = (
                IP(src=pkt[IP].dst, dst=pkt[IP].src)
                / UDP(sport=53, dport=pkt[UDP].sport)
                / DNS(id=dns.id, qr=1, aa=1, rd=dns.rd, ra=1, qd=dns.qd, an=an)
            )
            send(resp, verbose=0)
            n["ok"] += 1
            log(f"[forge] #{n['ok']} {qname} type={qtype} -> {desc}")
        except Exception as e:
            log(f"[forge] 处理失败: {type(e).__name__}: {e}", "WARN")

    sniff(iface=args.iface,
          filter=f"udp port 53 and src host {args.target}",
          prn=handle, store=0)
    return 0


if __name__ == "__main__":
    sys.exit(main())
