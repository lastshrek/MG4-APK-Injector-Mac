<p align="center">
  <img src="./assets/readme/hero.png" width="100%" alt="MG4 APK Injector · macOS 同网段扩展版：免 Root、免导入证书，在局域网内拦截车机应用商店流量并直投本地 APK">
</p>

<p align="center">
  <a href="#快速开始">快速开始</a> ·
  <a href="#工作原理">工作原理</a> ·
  <a href="#换装新-apk">换装新 APK</a> ·
  <a href="#文档导航">文档导航</a> ·
  <a href="#排障速查">排障速查</a> ·
  <a href="#致谢">致谢</a>
</p>

> [!IMPORTANT]
> **本仓库是二次开发**：原始项目为 [**MG4-Playground/MG4-APK-Injector**](https://github.com/MG4-Playground/MG4-APK-Injector)。
> 中间证书链、商店详情接口改写、APK 下载拦截的整体设计与 Windows 版脚本**全部出自原作者**，本仓库在此基础上补充了 **macOS 同网段免热点方案**。请优先给原项目点 Star，详见文末 [致谢](#致谢)。

> [!WARNING]
> **使用边界**：仅限本人拥有的设备与车辆，在自建或自有局域网内完成。
> 所用中间证书已被 Chrome / Firefox / Apple / Microsoft 于 2026-10 移除并吊销，现代系统无法被此链欺骗；有效性只针对未更新信任库的旧车机。
> 请勿用于他人设备，仅供学习研究，24 小时内删除。

---

## 工作原理

<p align="center">
  <img src="./assets/readme/injection-flow.gif" width="100%" alt="三层透明注入链路：车机应用商店流量经流量劫持、TLS 443 证书伪装到详情 JSON 改写与 /ecology/ 本地 APK 直投">
</p>

<sub>动态演示为 GitHub 兼容 GIF；需要矢量静态版本可查看 <a href="./assets/readme/injection-flow.svg">injection-flow.svg</a>，深入原理见 <a href="./docs/01-实现原理.md">docs/01-实现原理.md</a>。</sub>

1. **流量劫持**：将车机对商店与下载域名的访问导入本机（macOS 同 Wi-Fi 使用 **ARP + 伪造 DNS** 或 **纯 DNS**；Windows 使用 **移动热点 + hosts / ICS DNS**）。
2. **TLS `:443` 伪装**：`proxy_server.py` 挂载由弱私钥 eMudhra 中间证书签发的多 SAN 叶子证书（覆盖 `*.z-onesoft.com` 与旧 OSS 域名），未更新信任库的旧车机 JSSE 会直接信任。
3. **内容替换**：命中 `POST /eco/ippf/appMarket/vehicle/app/detail` 时改写应用名、包名与体积（`patch`）；命中 `/ecology/` 下载路径时拦截回源并直接下发本地 APK（`serve`）。

---

## 快速开始

<p align="center">
  <img src="./assets/readme/platform-matrix.svg" width="100%" alt="三种运行模式选型对比：macOS ARP + 伪造 DNS（推荐 MG4）、macOS 纯 DNS 指向、Windows 移动热点（原版方案）">
</p>

### 方案 A：macOS 同网段（免开热点、不改 hosts）

适合 Mac 与车机连接**同一个 Wi-Fi** 的场景：

#### 1. 准备本地 APK（自动读取包信息并更新规则）

```bash
python3 mac_set_apk.py /path/to/your.apk
```

#### 2. 启动注入服务（二选一）

- **车机不能手动改 DNS（如 MG4，推荐）** —— 双向 ARP 欺骗 + 伪造 DNS + 本地 443 直连：

  ```bash
  ./mac_start_arp.sh <车机IP> <网关IP> <MAC_IP>   # 启动（自动检查 TUN/VPN 残留路由）
  ./mac_stop_arp.sh                                # 安装完成后停止并自动恢复网络
  ```

- **车机 Wi-Fi 支持手动填 DNS** —— 本地 DNS `:53` + HTTPS `:443`：

  ```bash
  ./mac_start.sh                                   # 自动读取 en0 IP，需 sudo 绑 53/443
  # 车机 Wi-Fi → 修改网络 → DNS 手动填 Mac 的 IP → 重连
  ./mac_stop.sh                                    # 安装完成后停止
  ```

完整排坑（含 Clash / Surge TUN 路由清理与校验）见 **[docs/03-Mac同网段操作清单.md](docs/03-Mac同网段操作清单.md)**。

---

### 方案 B：Windows 移动热点（原作者原版方案）

```powershell
# 1. 安装依赖
python -m pip install cryptography brotli

# 2. 改 hosts + 开防火墙（管理员 PowerShell）
.\setup.ps1 -All

# 3. 把你的 APK 放到 apk\ 目录，按 docs\02 第 4 节更新 store_rules.json

# 4. 开启 Windows 移动热点，车机连上该热点

# 5. 启动代理（保持窗口运行），另开窗口执行端到端自检
python proxy_server.py
python selftest.py          # 期望 53/53 全部通过（需代理运行 + 上游可达 + APK 就位）
```

安装完成后停止代理（`Ctrl+C`）并还原 hosts：

```powershell
.\setup.ps1 -Restore
```

完整图文步骤与排查表见 **[docs/02-Windows10全新安装操作指南.md](docs/02-Windows10全新安装操作指南.md)**。

---

### 车机端安装步骤（双平台通用）

1. 在车机进入：**设置 → 应用管理 → 应用商店 → 清除数据**。
2. 重新打开应用商店，进入「**最美天气**」详情页。
3. 确认页面已显示你配置的**应用名与体积**，点击**安装**即可装入你的本地 APK。

---

## 换装新 APK

- **macOS 一键更新**（自动复制 APK、解析应用名/包名/体积并写入规则）：
  ```bash
  python3 mac_set_apk.py /path/to/new.apk
  ```
- **手动 / Windows 三步更新**：
  1. 将新 APK 放入 `apk/` 目录。
  2. 修改 `store_rules.json`：
     - `apk_path` 与**全部** `serve[].file` → 新 APK 路径（新旧两条下载规则都要改）
     - `apk_size` → 新 APK 字节数
     - `patch[0].set` → 新应用名 / 包名 / `appActualSize`（字节 `// 1024`） / `appDisplaySize`（字节 `// 1048576 + "M"`）
  3. 重启代理。

  体积快速换算：
  ```powershell
  python -c "import os;s=os.path.getsize(r'apk\myapp.apk');print(s//1024, s//1048576)"
  ```

---

## 文档导航

| 文档 | 内容 |
|---|---|
| [docs/01-实现原理.md](docs/01-实现原理.md) | DNS 劫持 / TLS 冒充 / 内容替换三层原理，证书链选择依据与完整踩坑记录 |
| [docs/02-Windows10全新安装操作指南.md](docs/02-Windows10全新安装操作指南.md) | 全新 Windows 10 从零到装完操作手册，含排查对照表 |
| [docs/03-Mac同网段操作清单.md](docs/03-Mac同网段操作清单.md) | macOS 同 Wi-Fi 方案（DNS 版 & ARP + 伪造 DNS 版），无需热点、root 或改 hosts |

<details>
<summary><strong>展开查看仓库目录结构</strong></summary>

```text
MG4-APK-Injector-Mac/
├── proxy_server.py        HTTPS 代理服务端（:443，单 SSLContext 多 SAN）
├── store_rules.json       规则配置：serve 2 条 + patch 1 条 ← 换 APK 改这里
├── selftest.py            端到端自检脚本（53 项，需代理 / 网络 / APK 就位）
├── setup.ps1              Windows 环境准备（hosts / 防火墙 / 还原 / 体检）
├── mac_set_apk.py         macOS 一键放入 APK 并自动解析更新规则
├── mac_start_arp.sh       macOS 同网段一键启动（ARP 欺骗 + 伪造 DNS + 443 直连）
├── mac_stop_arp.sh        macOS ARP 版停止并恢复 ARP / 转发状态
├── mac_start.sh           macOS 纯 DNS 版一键启动（:53 DNS + :443 代理）
├── mac_stop.sh            macOS 纯 DNS 版停止脚本
├── mac_arp.py             双向 ARP 欺骗与退出恢复实现
├── mac_dns_forge.py       ARP 模式下伪造 DNS 响应模块
├── mac_dns.py             纯 DNS 模式下轻量 DNS 劫持服务（:53）
├── mac_clean_routes.sh    清理 Clash / Surge 等 TUN 残留路由工具
├── mac_pf.py / .template  历史 pf 规则诊断与辅助模板
├── pki/
│   ├── chain.pem          叶子证书 + 3 张中间证书（覆盖 3 个信任库，到期 2027-11-10）
│   └── leaf.key.pem       叶子私钥（PKCS8）
├── certs/
│   ├── recover_keys.py    弱私钥还原（d = 1..2^20，雅可比 P-384）
│   ├── sign_leaf.py       叶子证书签发（SAN 含 *.z-onesoft.com 通配符）
│   ├── verify_jsse.py     JSSE 兼容性验证（支持 PROXY_GATEWAY 参数化，期望 3/3）
│   ├── e2e_patch_test.py  patch 端到端验证
│   ├── JsseTlsClient.java JSSE 握手探针
│   ├── jsse_matrix_test.py 证书链组合矩阵
│   ├── keys/              还原出的 8 个中间证书私钥
│   ├── inter/             16 张中间证书副本
│   ├── fixtures/          车机真实响应固件（chunked）
│   └── root_*.pem         4 张根证书
├── apk/                   放置待安装的本地 APK
├── assets/readme/         README 视觉资产（Hero PNG、注入链路 GIF/SVG、方案矩阵 SVG）
└── docs/                  三份完整说明文档
```

</details>

---

## 2026-11 更新：新下载域名适配

商店自 2026-11 起将 APK 下载切换至新 CDN `prod-dp-public-es33-tos.z-onesoft.com`（与旧 OSS 域名并存）。旧版本仅签发并劫持旧域名，会导致**点安装直接显示「更新」、无法安装**（日志出现 `SSLPeerUnverifiedException: Hostname ... not verified`）。本版已完整适配：

| 文件 | 改动 |
|---|---|
| `store_rules.json` | `serve` 增加新下载域名规则（`/ecology/` 前缀），与旧 OSS 并存 |
| `certs/sign_leaf.py` | `DOMAINS` 增加 `*.z-onesoft.com` 通配符，覆盖该域下任意子域 |
| `pki/chain.pem` / `leaf.key.pem` | 已重新签发，SAN 含通配符，有效期至 `2027-11-10` |
| `setup.ps1` | `$Domains` 增加新下载域名（**Windows 特有**） |

> [!TIP]
> **Windows 部署务必重跑 `.\setup.ps1 -All`（或 `-Hosts`）**，确保 hosts 写入第三行新域名；否则车机将直连真实 CDN 绕过代理，`serve` 规则不会命中。

<details>
<summary><strong>证书到期或商店再换新域名时的重签方法</strong></summary>

```powershell
python certs\sign_leaf.py     # 重签后自动写回 pki\，重启代理即可
```

若新域名不在 `z-onesoft.com` 下，需同步更新三处：`certs/sign_leaf.py` 的 `DOMAINS`、`setup.ps1` 的 `$Domains`、`store_rules.json` 的 `serve[].host`。

**已知限制**：全量 443 MITM 下，非商店域名会因证书 SAN 不匹配而握手失败。

</details>

---

## 排障速查

| 现象 | 排查位置 |
|---|---|
| 车机报「网络异常」 | `selftest.py` 的 **响应完整性** 必须 PASS |
| 商店一直转圈 | 查看代理日志是否有 `[ERROR] 转发失败: The read operation timed out`；macOS 检查是否存在 TUN/VPN 残留路由 |
| 详情页还是官方信息 | 查看代理日志 `[WARN] 响应不是 JSON` + `body前32字节=` |
| 详情页正确但装成官方 App | 确认日志中是否出现 `[serve] 规则命中` 行 |
| 规则改了但商店页面没变 | 在车机执行 **清除应用商店数据** 后重新进入 |
| TLS 握手失败 | 运行 `python certs/verify_jsse.py`（macOS 加 `PROXY_GATEWAY=<MAC_IP>`）检查信任根状态 |

更详尽的排障对照见 [docs/02-Windows10全新安装操作指南.md](docs/02-Windows10全新安装操作指南.md) 第 10 节与 [docs/03-Mac同网段操作清单.md](docs/03-Mac同网段操作清单.md)。

<details>
<summary><strong>关于 selftest.py（53 项自检运行前提）</strong></summary>

`selftest.py` 为端到端自检，需同时满足「代理已在运行 + 本机能连通上游 + `apk/2.apk` 已就位」三个条件才会 53/53 全通过。若本机离线或未放 APK，网络类用例会抛 `TimeoutError`、APK 锚点用例会抛 `FileNotFoundError`，导致输出总项数少于 53，属预期行为；此时 chunked 解码、patch 字段改写、响应完整性等纯本地逻辑用例仍应全部 PASS。

</details>

---

## 致谢

本仓库的绝大部分核心工作来自原作者的 [**MG4-Playground/MG4-APK-Injector**](https://github.com/MG4-Playground/MG4-APK-Injector)，包括但不限于：

- **中间证书链**（`pki/`）与针对车机 JSSE 的信任库适配思路 —— 整个方案得以成立的前提
- **商店详情接口改写**：`/eco/ippf/appMarket/vehicle/app/detail` 的字段点路径替换（`store_rules.json` 的 `patch`）
- **APK 下载拦截**：`/ecology/` 前缀 + 新老两套 CDN 域名（旧 OSS 与 `z-onesoft`）
- **Windows 版**的一键脚本、`setup.ps1`、`selftest.py` 与 `docs/01`、`docs/02` 全部文档
- `proxy_server.py` 的整体代理与回源设计

本仓库新增的部分为 **macOS 同网段方案**（`mac_*.py` / `mac_*.sh` / `certs/verify_jsse.py` 的网关参数化 / `docs/03-Mac同网段操作清单.md`）：由于 macOS 上 pf `rdr` 到本地回环存在回程地址不匹配问题，无法直接照搬 Windows 的 hosts + 端口转发，因此改为 **ARP 双向欺骗 + 伪造 DNS + 本地 443 直连代理**，同样无需 root、无需给车机装证书。踩到的坑（Clash TUN 残留路由、pf 规则段位顺序、`ifconfig destroy` 失效）均已记录在 [docs/03-Mac同网段操作清单.md](docs/03-Mac同网段操作清单.md) 的排障表中。

如果这个项目帮到了你，请把 Star 给**原始项目 [MG4-Playground/MG4-APK-Injector](https://github.com/MG4-Playground/MG4-APK-Injector)**。
