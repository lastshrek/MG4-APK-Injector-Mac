#!/usr/bin/env python3
"""管理 com.mg4inject 的 pf anchor。

为什么不直接追加到 /etc/pf.conf：
pf 要求主规则集严格按 options -> normalization -> queueing -> translation ->
filtering 的顺序排列。用 `>>` 把 rdr-anchor 追加到文件末尾会排到 filter 段之后，
报 "Rules must be in order"，且直接 -f 加载会导致规则集加载失败。

所以这里按段位插入：
  * rdr-anchor  -> 插在最后一个 *-anchor（scrub/nat/rdr/dummynet）之后
  * anchor / load anchor -> 插在最后一个 anchor / filter 规则之后

用法：
  mac_pf.py setup    --anchor-file <渲染好的规则文件>
  mac_pf.py teardown
"""
import argparse
import os
import subprocess
import sys

PF_CONF = "/etc/pf.conf"
ANCHOR_DIR = "/etc/pf.anchors"
ANCHOR = "com.mg4inject"
ANCHOR_FILE = os.path.join(ANCHOR_DIR, ANCHOR)
BACKUP = "/etc/pf.conf.mg4bak"

RDR_LINE = 'rdr-anchor "%s/*"' % ANCHOR
FILTER_LINE = 'anchor "%s/*"' % ANCHOR
LOAD_LINE = 'load anchor "%s" from "%s"' % (ANCHOR, ANCHOR_FILE)

# 这些是 translation / queueing 段指令
BEFORE_FILTER_PREFIX = ("scrub-anchor", "nat-anchor", "rdr-anchor", "dummynet-anchor",
                        "scrub", "nat ", "rdr ", "no ", "normalize", "queue", "altq")
# 这些是 filtering 段指令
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


def strip_mg4(lines):
    return [l for l in lines if ANCHOR not in l]


def insert_lines(lines):
    """按 pf 段位要求插入 rdr-anchor / anchor / load anchor"""
    idx = None
    for i, line in enumerate(lines):
        s = line.strip()
        if s.startswith(BEFORE_FILTER_PREFIX):
            idx = i
    if idx is None:
        # 没有任何 anchor 段：插在所有注释和选项之后的第一条规则之前
        idx = -1
        for i, line in enumerate(lines):
            s = line.strip()
            if s and not s.startswith("#"):
                idx = i - 1
                break
        if idx < 0:
            idx = len(lines)

    out = lines[:idx + 1] + [RDR_LINE] + lines[idx + 1:]

    j = None
    for i, line in enumerate(out):
        s = line.strip()
        if s.startswith(FILTER_PREFIX):
            j = i
    if j is None:
        j = len(out) - 1
    out = out[:j + 1] + [FILTER_LINE, LOAD_LINE] + out[j + 1:]
    return out


def setup(anchor_file):
    if os.geteuid() != 0:
        sys.stderr.write("[pf] 需要 root\n")
        return 1

    os.makedirs(ANCHOR_DIR, exist_ok=True)
    with open(anchor_file, "r", encoding="utf-8") as f:
        rules = f.read()
    with open(ANCHOR_FILE, "w", encoding="utf-8") as f:
        f.write(rules)

    lines = read_conf()
    if os.path.exists(BACKUP) is False:
        with open(BACKUP, "w", encoding="utf-8") as f:
            f.write("\n".join(lines).rstrip("\n") + "\n")

    write_conf(insert_lines(strip_mg4(lines)))

    # 先解析主规则集（-n 只解析不加载），确认顺序合法
    p = subprocess.run(["pfctl", "-n", "-f", PF_CONF], capture_output=True, text=True)
    if p.returncode != 0:
        sys.stderr.write("[pf] 主规则集语法错误，已中止：\n%s\n" % (p.stdout + p.stderr))
        # 回滚
        write_conf(lines)
        return 1

    run(["pfctl", "-a", ANCHOR, "-f", ANCHOR_FILE])
    run(["pfctl", "-f", PF_CONF])
    subprocess.run(["pfctl", "-e"], capture_output=True, text=True)

    print("[pf] anchor %s 已加载" % ANCHOR)
    show()
    return 0


def _lines(cmd):
    p = subprocess.run(cmd, capture_output=True, text=True)
    return [l.strip() for l in (p.stdout or "").strip().splitlines() if l.strip()]


def show():
    """打印 anchor 的翻译(rdr)规则和过滤规则。

    pf 的 rdr 规则不属于 filter 表，`-s rules` 看不到，必须用 `-s nat`。
    """
    nat = _lines(["pfctl", "-a", ANCHOR, "-s", "nat"])
    flt = _lines(["pfctl", "-a", ANCHOR, "-s", "rules"])

    print("[pf] 翻译规则 (rdr):")
    for line in nat or ["  (空)"]:
        print("[pf]   " + line)
    print("[pf] 过滤规则 (block/pass):")
    for line in flt or ["  (空)"]:
        print("[pf]   " + line)

    if not nat:
        print("[pf] [警告] 没有 rdr 规则，车机 443 不会被重定向。"
              "请检查 rdr-anchor 是否已插入 /etc/pf.conf 的 translation 段。")
    return 0


def status():
    if os.geteuid() != 0:
        sys.stderr.write("[pf] 需要 root（用 sudo 运行）\n")
        return 1
    show()
    info = subprocess.run(["pfctl", "-s", "info"], capture_output=True, text=True)
    for line in (info.stdout or "").splitlines():
        if "Status" in line or "Enabled" in line:
            print("[pf] " + line.strip())
    return 0


def teardown():
    if os.geteuid() != 0:
        sys.stderr.write("[pf] 需要 root\n")
        return 1

    subprocess.run(["pfctl", "-a", ANCHOR, "-F", "all"], capture_output=True, text=True)
    try:
        os.remove(ANCHOR_FILE)
    except FileNotFoundError:
        pass

    lines = read_conf()
    cleaned = strip_mg4(lines)
    if cleaned != lines:
        write_conf(cleaned)
        subprocess.run(["pfctl", "-f", PF_CONF], capture_output=True, text=True)
    print("[pf] 已卸载 %s 并还原 %s" % (ANCHOR, PF_CONF))
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("setup")
    s.add_argument("--anchor-file", required=True)
    sub.add_parser("teardown")
    sub.add_parser("status")
    args = ap.parse_args()

    if args.cmd == "setup":
        return setup(args.anchor_file)
    if args.cmd == "status":
        return status()
    return teardown()


if __name__ == "__main__":
    sys.exit(main())
