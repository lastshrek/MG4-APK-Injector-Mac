#!/usr/bin/env python3
"""
Mac 版 DNS 劫持服务（同网段方案）

把 MG4 应用商店的三个域名解析到本机 IP，其余域名原样转发到上游 DNS。
车机 WiFi 里把 DNS 手动设为 Mac 的 IP，商店请求就会打到本机代理。

用法:
    sudo python3 mac_dns.py --local-ip 192.168.0.102

域名来源: store_rules.json 的 serve[].host + patch[].host（自动读取，无需手填）
上游 DNS: 默认 223.5.5.5（与 proxy_server.py 一致，避免本机 hosts 干扰）
"""
import argparse
import json
import os
import socket
import struct
import sys
import threading
import time

BASE = os.path.dirname(os.path.abspath(__file__))
RULES_PATH = os.path.join(BASE, "store_rules.json")


def load_hijack_domains(path=RULES_PATH):
    """从规则文件中收集所有需要劫持的 host。"""
    with open(path, "r", encoding="utf-8") as f:
        rules = json.load(f)
    hosts = set()
    for r in rules.get("serve", []):
        if r.get("host"):
            hosts.add(r["host"].rstrip(".").lower())
    for r in rules.get("patch", []):
        if r.get("host"):
            hosts.add(r["host"].rstrip(".").lower())
    # 下载域名可能有多个子域，追加常见变体（z-onesoft.com 通配由证书 SAN 覆盖）
    return sorted(hosts)


def parse_qname(data, off):
    """解析 DNS 问题名，返回 (域名字符串, 问题结束偏移 QTYPE+QCLASS 之后)。"""
    labels = []
    while off < len(data):
        length = data[off]
        if length == 0:
            off += 1
            break
        if length & 0xC0 == 0xC0:  # 压缩指针，本场景不会出现
            off += 2
            break
        labels.append(data[off + 1:off + 1 + length].decode("ascii", "replace"))
        off += 1 + length
    return ".".join(labels), off + 4  # qtype(2) + qclass(2)


def build_response(query, local_ip, qtype):
    """构造 A 记录应答；非 A 查询返回空（交给上游）。"""
    if qtype != 1:  # 只劫持 A 记录
        return None
    if len(query) < 12:
        return None
    tid = query[:2]
    # QR=1, Opcode=0, AA=1, RD=1, RA=1, rcode=0
    flags = struct.pack(">H", 0x8580)
    # 问题段（从 QNAME 起到 QCLASS 结束）
    _, qend = parse_qname(query, 12)
    question = query[12:qend]
    # 答案: NAME 用压缩指针 0xC00C 指向问题中的名字
    answer = (
        b"\xc0\x0c"
        + struct.pack(">HHIH", 1, 1, 60, 4)   # TYPE=A CLASS=IN TTL=60 RDLEN=4
        + socket.inet_aton(local_ip)
    )
    header = tid + flags + struct.pack(">HHHH", 1, 1, 0, 0)
    return header + question + answer


def forward(data, upstream, timeout=5):
    """把查询原样转发到上游 DNS，返回应答。"""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.settimeout(timeout)
    try:
        sock.sendto(data, (upstream, 53))
        reply, _ = sock.recvfrom(4096)
        return reply
    finally:
        sock.close()


def serve(local_ip, upstream, hijacks, log):
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        sock.bind(("0.0.0.0", 53))
    except PermissionError:
        log("[ERROR] 绑定 53 端口需要 root，请用 sudo 运行", "ERROR")
        return
    log(f"DNS 服务已启动: 0.0.0.0:53  劫持 {len(hijacks)} 个域名 -> {local_ip}")
    for h in hijacks:
        log(f"  -> {h}")
    log(f"其余域名转发到上游 {upstream}")

    while True:
        try:
            data, addr = sock.recvfrom(4096)
        except KeyboardInterrupt:
            break
        if len(data) < 12:
            continue
        try:
            name, qend = parse_qname(data, 12)
            qtype = struct.unpack(">H", data[qend - 4:qend - 2])[0]
            key = name.rstrip(".").lower()
            if key in hijacks:
                reply = build_response(data, local_ip, qtype)
                if reply:
                    log(f"[dns] 劫持 {name} -> {local_ip} (来自 {addr[0]})")
                    sock.sendto(reply, addr)
                    continue
            # 未命中 → 转发上游
            reply = forward(data, upstream)
            if reply:
                sock.sendto(reply, addr)
        except Exception as e:
            log(f"[dns] 处理失败 {addr[0]}: {type(e).__name__}: {e}", "WARN")
    sock.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--local-ip", required=True, help="Mac 的局域网 IP，如 192.168.0.102")
    ap.add_argument("--upstream", default="223.5.5.5", help="上游 DNS（默认 223.5.5.5）")
    args = ap.parse_args()

    def log(msg, level="INFO"):
        print(f"[{time.strftime('%H:%M:%S')}] [{level}] {msg}", flush=True)

    hijacks = load_hijack_domains()
    serve(args.local_ip, args.upstream, hijacks, log)


if __name__ == "__main__":
    main()
