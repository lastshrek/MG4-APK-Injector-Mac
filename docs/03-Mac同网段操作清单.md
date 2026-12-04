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

> 如果车机 WiFi 设置里不能改 DNS，此方案不可用，需改用热点方案。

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

---

## 四、与 Windows 版的区别

| 项 | Windows 版 | Mac 同网段版 |
|---|---|---|
| 流量引导 | 热点 + ICS DNS + hosts | 车机 WiFi 手动填 Mac 为 DNS |
| 服务启动 | `setup.ps1` + `proxy_server.py` | `mac_start.sh`（DNS + 代理一起起） |
| 改 APK | 手改 `store_rules.json` | `mac_set_apk.py` 自动改 |
| 还原 | `setup.ps1 -Restore` | `mac_stop.sh` + 车机 DNS 改回自动 |
