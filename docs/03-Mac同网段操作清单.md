# Mac 同网段方案操作清单

> 适用场景：Mac 和车机连**同一个 WiFi**，不想 root 手机、不想清空数据、不想开热点。
> 原理：Mac 当 DNS 服务器把商店域名指向自己 + HTTPS 代理改写响应。
> 仅限本人车辆与设备；证书已于 2026-10 被根库吊销，只对未更新信任库的旧车机有效。

---

## 一、准备（一次性）

### 1. 确认网络
- Mac 和车机连**同一个 WiFi**（用 `ipconfig getifaddr en0` 查出 Mac 的 IP，下面记作 `<MAC_IP>`）
- 记下这个 IP，下面要用

### 2. 放好你要装的 APK
```bash
cd ~/Documents/Github/MG4-APK-Injector
python3 mac_set_apk.py /path/to/your.apk
```
脚本会自动复制 APK 到 `apk/2.apk`，用 aapt 读出包名/应用名，算好体积，并更新 `store_rules.json`。

### 3. 信任证书前置检查（可选，需先起代理）
```bash
javac -encoding UTF-8 -d certs certs/JsseTlsClient.java
PROXY_GATEWAY=<MAC_IP> PROXY_PORT=443 .venv/bin/python certs/verify_jsse.py   # 期望 3/3
```
> 注意：必须先按下面「启动 Mac 服务」起代理，再跑这个验证；
> 且要用 `PROXY_GATEWAY` 指定 Mac 的 IP（默认是 Windows 热点的 `192.168.137.1`）。

---

## 二、每次使用

### 1. 启动 Mac 服务
```bash
cd ~/Documents/Github/MG4-APK-Injector
./mac_start.sh <MAC_IP>
```
会提示输入 Mac 开机密码（绑定 53/443 需要 root）。启动后保持终端不要关。

验证启动成功：
```bash
tail -5 dns.log    # 应看到 [dns] 劫持 prod-r-platform... -> <MAC_IP>
tail -5 proxy.log  # 应看到 [patch] 改写成功 / [serve] 规则命中
```

### 2. 车机改 DNS（关键）
车机 **设置 → WiFi → 当前网络 → 修改网络 / 静态 IP**：
- DNS 1 填 `<MAC_IP>`（上一步查到的 Mac IP）
- DNS 2 留空或填 `223.5.5.5` 作备用
- 保存并重新连接 WiFi

> 如果车机 WiFi 设置里不能改 DNS，用下面的 **ARP 方案**。

### 2b. ARP 方案（车机不能改 DNS 时，MG4 属此类）

有些车机（如 MG4）的 WiFi 设置没有 DNS 输入项。此时改用 ARP 冒充网关：

```bash
# 先查出车机 IP（arp -a 里找车机 MAC 对应的 IP；MG4 通常是 192.168.0.101）
arp -a | grep -v broadcast

# 启动（车机IP 网关IP 本机IP）
./mac_start_arp.sh 192.168.0.101 192.168.0.1 192.168.0.102
```

脚本会：创建 venv、装 scapy、双向 ARP 欺骗（**只针对这台车机**）、
开启 IP 转发、启动代理（监听 443）、启动 DNS 伪造。

**流量是怎么被引导的**（重要，决定了为什么不用 pf 重定向）：

```
车机 --DNS查询--> "网关"192.168.0.1
   │  （ARP 已让车机以为网关的 MAC 是 Mac）
   └--> Mac 嗅探到查询 → 命中商店域名 → 立即伪造应答：域名 = Mac 的 IP
        车机拿到 Mac 的 IP → 主动连 192.168.0.102:443 → 代理
```

这条连接是**完全正常的 TCP**（源、目的地址都合法），不依赖任何地址改写。

> **为什么不用 pf 的 `rdr` 重定向**：实测在 macOS 上，`rdr` 把车机发往公网 IP
> 的包改写到本机端口后，代理回的 SYN-ACK 源地址仍是**本机 IP**，而车机当初是
> 发往公网 IP 的，源地址对不上直接丢包，三次握手永远完不成。
> 典型现象：`pfctl -s nat -vv` 里 `Packets`/`States` 一直在涨，但 `netstat` 看不到
> 8443 的连接、`proxy.log` 一条都没有。所以最终改成 DNS 伪造 + 直连。

> **AAAA / HTTPS 记录也一并处理**：命中域名时只有 A 查询返回本机 IP，
> AAAA(28) 和 HTTPS(65) 一律回空答案（NODATA），否则车机会优先走 IPv6 或从
> `ipv4hint` 拿到真实 IP，从而绕过代理。

验证启动成功（都会立刻返回）：
```bash
tail -6 dns.log      # 应看到 "DNS 伪造已启动" 和域名列表
sudo lsof -nP -iTCP:443 -sTCP:LISTEN   # 应看到 python 监听 192.168.0.102:443
```

车机操作后，`dns.log` 应出现：
```
[forge] #1 prod-r-platform.z-onesoft.com type=1 -> A 192.168.0.102
```
`proxy.log` 随之出现 `--> GET /eco/...` 和 `[patch] 改写成功`。

停止（自动恢复车机 ARP 表、清理残留 pf 规则）：
```bash
./mac_stop_arp.sh
```

> 注意：ARP 欺骗期间车机所有流量都绕经 Mac，Mac 必须保持开机、不能休眠；
> 只影响指定车机 IP，局域网其他设备不受影响。

### 3. 车机操作
1. **设置 → 应用管理 → 应用商店 → 清除数据**（不清会用缓存旧页面）
2. 打开应用商店 → 搜「最美天气」→ 进详情页
3. 详情页应显示你 APK 的名字和体积 → 点安装

### 4. 看日志确认
```bash
tail -20 proxy.log
```
成功时应看到：
```
[dns] 劫持 prod-r-platform.z-onesoft.com -> <MAC_IP>
[patch] 改写成功 4 个字段 ...
[serve] 规则命中 ... -> 本地 APK 2.apk
[serve] 投递完成 ... == APK 大小 ... OK
```

### 5. 结束
```bash
./mac_stop.sh
```
车机 WiFi 的 DNS 记得**改回自动**（否则 Mac 关机后车机断网）。

---

## 三、排障

| 现象 | 看哪 | 修法 |
|---|---|---|
| 车机商店打不开 | `dns.log` 是否收到查询 | 确认车机 DNS 填的是 Mac IP；确认 Mac 防火墙没拦 53/443 |
| DNS 日志有劫持但商店没反应 | `proxy.log` 有无 TLS 握手失败 | 跑 `python3 certs/verify_jsse.py`（需先起代理）确认 3/3 |
| 详情页还是官方信息 | `proxy.log` 有无 `[patch] 改写成功` | 车机清商店数据；确认 `store_rules.json` 改完重启了代理 |
| 装上还是官方 app | 有无 `[serve] 规则命中` | 确认下载路径是 `/ecology/...`；确认 `apk/2.apk` 存在 |
| 装到一半失败 | `[serve] 投递完成 ... MISMATCH` | 重跑 `mac_set_apk.py` 更新 apk_size |
| 端口被占 | `Address already in use` | `lsof -nP -iTCP:443 -iUDP:53` 找占用进程 |
| `pfctl: Syntax error in config file` / `Rules must be in order` | `/etc/pf.conf` 里 `rdr-anchor` 被追加到了末尾 | 老版本脚本的 bug。跑 `sudo mv /etc/pf.conf.mg4bak /etc/pf.conf` 还原，再用新版 `mac_start_arp.sh` |
| 规则"加载成功"但车机流量直连真实服务器 | `sudo pfctl -s nat` 里没有 rdr 行 | anchor 未被主规则集求值（`anchor "x/*"` 不含 `x` 本体）。新版 `mac_pf.py` 已改为内联，重跑即可 |
| 想确认重定向到底有没有生效 | `sudo tcpdump -ni en0 host <车机IP> and tcp port 443` | 看到 `-> <MAC_IP>.8443` 说明生效；看到 `-> 真实公网IP.443` 说明没生效 |
| `pfctl: /dev/pf: Permission denied` | 未提权 | 必须 `sudo`，脚本会自动请求 |
| ARP 生效但车机没反应 | `pfctl -a com.mg4inject -s rules` 有没有 rdr 规则 | 规则为空说明加载失败；再查 `lsof -nP -iTCP:8443` 代理是否在监听 |
| **SYN 一直重传、既无 SYN-ACK 也无代理日志** | `route -n get 223.5.5.5 \| grep -E "gateway\|interface"` | **TUN/VPN 残留黑洞**：Clash/Surge 开过 TUN 模式，进程退出后 `utunN` 接口和上百条拆分路由还在，包被丢进隧道。见下方专条 |
| 车机装到一半断流 | `proxy.log` 是否 `[serve] 投递完成` | 检查 `apk_size` 与 `apk/2.apk` 实际字节数是否一致 |

---

### 专条：TUN / VPN 残留导致"流量黑洞"

**症状**：`tcpdump -eni en0` 能看到车机的 SYN 帧、dst MAC 也确实是 Mac 的，
但 **SYN 不停重传、没有 SYN-ACK**，`proxy.log` 一条连接都不记录。

**判定**（一条命令）：

```bash
route -n get 223.5.5.5 | grep -E "gateway|interface"
```

正常应输出 `gateway: <路由器网关>` / `interface: en0`。
如果输出 `interface: utun5`（或 `tun*` / `tap*`），就是这个坑：

- Clash Verge / Surge / Stash 开过 **TUN 模式**，即使进程已退出，
  `utunN` 接口和一批 `0/1`-式拆分路由（可能上百条）仍留在路由表里，覆盖几乎全部 IPv4
- 于是车机被重定向来的包、以及代理自己回源用的 `223.5.5.5` DNS 查询，
  全被塞进一个**没有进程读写的隧道**，直接消失
- 表现就是"pf 规则明明生效了，却完全不通"

**确认残留规模**：

```bash
ifconfig utun5 | head -3
netstat -rn -f inet | awk '$NF=="utun5"' | wc -l
```

**修法**：`ifconfig <iface> destroy` 对**进程用套接字创建的** utun 无效，
会报 `SIOCIFDESTROY: Invalid argument`（这类接口只有创建它的进程关闭 fd 才会消失）。
所以直接删路由，一条命令搞定：

```bash
./mac_clean_routes.sh --dry-run   # 先看会删什么
./mac_clean_routes.sh             # 实际执行（会请求 sudo）
route -n get 223.5.5.5 | grep -E "gateway|interface"   # 应回到 en0 / 网关
```

脚本会：探测被劫持的隧道类接口 → 尝试销毁（失败忽略）→ 把仍指向它的路由
逐条删除（自动把 `1`、`2/7` 这类省略写法补成标准 CIDR）→ 复查出网接口。

也可以让启动脚本连检查带清理一起做：

```bash
sudo ./mac_start_arp.sh <车机IP> <网关IP> <本机IP> --fix-tun
```

新版 `mac_start_arp.sh` 已内置这个前置检查：一旦发现出网路由被
`utun*`/`tun*` 劫持，会直接报错并给出可复制的修复命令，**不再静默启动**
（确实要跳过检查可加 `--force`，但通常等于白跑）。

> 建议同时在 Clash Verge 里关掉「开机自启 + TUN 模式」，
> 否则重启后接口又会回来。仅开「系统代理」（HTTP/SOCKS）不影响本方案。

---

## 四、与 Windows 版的区别

| 项 | Windows 版 | Mac 同网段版 |
|---|---|---|
| 流量引导 | 热点 + ICS DNS + hosts | ① 车机 DNS 指向 Mac；② 车机不能改 DNS 时用 ARP 中间人 + pf rdr |
| 服务启动 | `setup.ps1` + `proxy_server.py` | `mac_start.sh`（DNS）/ `mac_start_arp.sh`（ARP） |
| 改 APK | 手改 `store_rules.json` | `mac_set_apk.py` 自动改 |
| 还原 | `setup.ps1 -Restore` | `mac_stop.sh` / `mac_stop_arp.sh` + 车机 DNS 改回自动 |
