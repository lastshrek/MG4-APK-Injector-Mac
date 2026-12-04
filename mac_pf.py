#!/usr/bin/env python3
"""把 com.mg4inject 的 pf 规则内联进 /etc/pf.conf。

为什么不用 anchor：
  `rdr-anchor "com.mg4inject/*"` 只匹配 **子 anchor**，而通过
  `pfctl -a com.mg4inject -f` 加载的规则在 anchor `com.mg4inject` 本体里，
  主规则集不会求值到它 —— 表现就是规则"加载成功"但完全不生效，车机流量照旧
  直连真实服务器（tcpdump 里能看到完整的真实握手）。实测确认过这个行为，
  所以改成内联进主规则集。

pf 对规则顺序是强制的：
  options -> normalization -> queueing -> translation -> filtering
所以 rdr 插在 translation 段之后，block 插在 filtering 段之后。

用法：
  mac_pf.py setup --rules-file <渲染好的规则文件>
  mac_pf.py status
  mac_pf.py teardown
"""
import argparse
import os
import subprocess
import sys

PF_CONF = "/etc/pf.conf"
BACKUP = "/etc/pf.conf.mg4bak"
STATE = "/etc/pf.mg4inject.rules"   # 记录上次插入了哪几行，用于精确移除
MARK = "com.mg4inject"

# translation / queueing 段指令
TRANS_PREFIX = ("scrub-anchor", "nat-anchor", "rdr-anchor", "dummynet-anchor",
                "scrub ", "nat ", "rdr ", "no ", "normalize", "queue", "altq")
# filtering 段指令
FILTER_PREFIX = ("anchor", "load anchor", "pass", "block", "match")


def run(cmd, check=True):
    p = subprocess.run(cmd, capture_output=True, text=True)
    if check and p.returncode != 0:
        sys.stderr.write("[pf] 命令失败: %s\n%s%s\n" % (" ".join(cmd), p.stdout, p.stderr))
        raise SystemExit(1)
    return p


def read_conf():
    with open(PF_CONF, "r", encoding="utf-8") as f:
        return f.read().splitlines()


def write_conf(lines):
    with open(PF_CONF, "w", encoding="utf-8") as f:
        f.write("\n".join(lines).rstrip("\n") + "\n")


def state_lines():
    try:
        with open(STATE, "r", encoding="utf-8") as f:
            return {l.strip() for l in f if l.strip()}
    except FileNotFoundError:
        return set()


def strip_ours(lines):
    """移除上一次插入的规则行，以及任何遗留的 anchor 指令。"""
    known = state_lines()
    out = []
    for line in lines:
        s = line.strip()
        if MARK in line:
            continue
        if s and s in known:
            continue
        out.append(line)
    return out


def insert_group(lines, group, prefixes):
    """把一组规则插到对应段的末尾（即所有同段指令之后）。"""
    if not group:
        return lines
    idx = None
    for i, line in enumerate(lines):
        if line.strip().startswith(prefixes):
            idx = i
    if idx is None:
        if prefixes is TRANS_PREFIX:
            first_filter = None
            for i, line in enumerate(lines):
                if line.strip().startswith(FILTER_PREFIX):
                    first_filter = i
                    break
            idx = (first_filter - 1) if first_filter is not None else len(lines) - 1
        else:
            idx = len(lines) - 1
    return lines[:idx + 1] + list(group) + lines[idx + 1:]


def split_rules(rules):
    trans, filt = [], []
    for line in rules:
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        if s.startswith(TRANS_PREFIX):
            trans.append(s)
        else:
            filt.append(s)
    return trans, filt


def setup(rules_file):
    if os.geteuid() != 0:
        sys.stderr.write("[pf] 需要 root\n")
        return 1

    with open(rules_file, "r", encoding="utf-8") as f:
        trans, filt = split_rules(f.read().splitlines())
    if not trans:
        sys.stderr.write("[pf] 规则文件里没有 rdr 规则，中止\n")
        return 1

    original = read_conf()

    # 迁移：清掉旧版本留下的 anchor
    subprocess.run(["pfctl", "-a", MARK, "-F", "all"], capture_output=True, text=True)

    if not os.path.exists(BACKUP):
        with open(BACKUP, "w", encoding="utf-8") as f:
            f.write("\n".join(original).rstrip("\n") + "\n")

    lines = strip_ours(original)
    lines = insert_group(lines, trans, TRANS_PREFIX)
    lines = insert_group(lines, filt, FILTER_PREFIX)
    write_conf(lines)

    # 先只解析不加载，确认顺序/语法合法，失败立刻回滚
    p = subprocess.run(["pfctl", "-n", "-f", PF_CONF], capture_output=True, text=True)
    if p.returncode != 0:
        sys.stderr.write("[pf] 主规则集语法错误，已回滚：\n%s\n" % (p.stdout + p.stderr))
        write_conf(original)
        return 1

    run(["pfctl", "-f", PF_CONF])
    subprocess.run(["pfctl", "-e"], capture_output=True, text=True)

    with open(STATE, "w", encoding="utf-8") as f:
        f.write("\n".join(trans + filt) + "\n")

    print("[pf] 规则已内联进 %s 并加载" % PF_CONF)
    return show()


def _lines(cmd):
    p = subprocess.run(cmd, capture_output=True, text=True)
    return [l.strip() for l in (p.stdout or "").strip().splitlines() if l.strip()]


def show():
    """从**当前生效的规则集**里找我们的规则，而不是看文件。"""
    nat = [l for l in _lines(["pfctl", "-s", "nat"]) if " 443 " in l or ":443" in l or "8443" in l]
    flt = [l for l in _lines(["pfctl", "-s", "rules"]) if " 443 " in l or ":443" in l]

    print("[pf] 生效的 rdr 规则 (NAT 表):")
    for line in nat or ["  (没有找到！重定向不会生效)"]:
        print("[pf]   " + line)
    print("[pf] 生效的过滤规则 (443 相关):")
    for line in flt or ["  (无)"]:
        print("[pf]   " + line)

    if not nat:
        print("[pf] [警告] 规则集里没有 443 的 rdr，车机流量不会被重定向。")
    return 0


def status():
    if os.geteuid() != 0:
        sys.stderr.write("[pf] 需要 root（用 sudo 运行）\n")
        return 1
    show()
    for line in _lines(["pfctl", "-s", "info"]):
        if line.startswith("Status:"):
            print("[pf] " + line)
    return 0


def teardown():
    if os.geteuid() != 0:
        sys.stderr.write("[pf] 需要 root\n")
        return 1

    subprocess.run(["pfctl", "-a", MARK, "-F", "all"], capture_output=True, text=True)

    lines = read_conf()
    cleaned = strip_ours(lines)
    if cleaned != lines:
        write_conf(cleaned)
        subprocess.run(["pfctl", "-f", PF_CONF], capture_output=True, text=True)

    try:
        os.remove(STATE)
    except FileNotFoundError:
        pass
    print("[pf] 已从 %s 移除注入规则并重新加载" % PF_CONF)
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("setup")
    s.add_argument("--rules-file", required=True)
    sub.add_parser("teardown")
    sub.add_parser("status")
    args = ap.parse_args()

    if args.cmd == "setup":
        return setup(args.rules_file)
    if args.cmd == "status":
        return status()
    return teardown()


if __name__ == "__main__":
    sys.exit(main())
