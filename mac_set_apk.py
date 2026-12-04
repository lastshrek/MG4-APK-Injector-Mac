#!/usr/bin/env python3
"""
把你要安装的 APK 配置进 store_rules.json（Mac 版辅助脚本）

自动完成：
  1. 复制 APK 到 apk/ 目录
  2. 用 aapt 读取真实包名 / 应用名
  3. 计算字节数、appActualSize(KB)、appDisplaySize(M)
  4. 更新 apk_path / apk_size / serve[].file / patch[].set

用法:
    python3 mac_set_apk.py /path/to/your.apk
"""
import json
import os
import shutil
import subprocess
import sys

BASE = os.path.dirname(os.path.abspath(__file__))
RULES_PATH = os.path.join(BASE, "store_rules.json")
APK_DIR = os.path.join(BASE, "apk")
AAPT = None


def find_aapt():
    sdk = os.environ.get("ANDROID_HOME") or os.path.expanduser("~/Library/Android/sdk")
    bt_dir = os.path.join(sdk, "build-tools")
    if not os.path.isdir(bt_dir):
        return None
    candidates = sorted(
        os.path.join(bt_dir, d, "aapt")
        for d in os.listdir(bt_dir)
        if os.path.isfile(os.path.join(bt_dir, d, "aapt"))
    )
    return candidates[-1] if candidates else None


def apk_info(path):
    """返回 (包名, 应用名)；失败时返回 (None, None)。"""
    global AAPT
    AAPT = AAPT or find_aapt()
    if not AAPT:
        return None, None
    try:
        out = subprocess.check_output([AAPT, "dump", "badging", path],
                                      stderr=subprocess.DEVNULL, text=True)
    except Exception:
        return None, None
    pkg = name = None
    for line in out.splitlines():
        if line.startswith("package:"):
            for part in line.split("'"):
                if part.startswith("name="):
                    pkg = part.split("=", 1)[1]
        if line.startswith("application-label:"):
            name = line.split(":", 1)[1].strip().strip("'")
            break
    return pkg, name


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        sys.exit(1)
    src = os.path.abspath(sys.argv[1])
    if not os.path.isfile(src):
        print(f"[ERROR] 文件不存在: {src}")
        sys.exit(1)

    os.makedirs(APK_DIR, exist_ok=True)
    dst = os.path.join(APK_DIR, "2.apk")
    shutil.copy2(src, dst)
    size = os.path.getsize(dst)
    pkg, name = apk_info(dst)
    print(f"[INFO] APK: {dst} ({size} bytes)")
    print(f"[INFO] 包名: {pkg or '(未识别，请手动填)'}")
    print(f"[INFO] 应用名: {name or '(未识别，请手动填)'}")

    with open(RULES_PATH, "r", encoding="utf-8") as f:
        rules = json.load(f)

    rules["apk_path"] = "apk/2.apk"
    rules["apk_size"] = size
    for r in rules.get("serve", []):
        r["file"] = "apk/2.apk"
    for r in rules.get("patch", []):
        s = r.setdefault("set", {})
        if pkg:
            s["data.appPackage"] = pkg
        if name:
            s["data.appName"] = name
        s["data.appActualSize"] = str(size // 1024)
        s["data.appDisplaySize"] = str(size // 1048576) + "M"

    with open(RULES_PATH, "w", encoding="utf-8") as f:
        json.dump(rules, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print("[OK] store_rules.json 已更新")
    print("[提示] 改完规则后重启代理: ./mac_stop.sh && ./mac_start.sh <本机IP>")


if __name__ == "__main__":
    main()
