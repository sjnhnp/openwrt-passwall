# 本地定制修改、修复与优化记录（上游智能合并指南）

> **用途**：记录在本仓库基于 `main`（基准提交 `89b31ca3`，`PKG_VERSION:=26.12.13` / `PKG_RELEASE:=409`）所做的全部自定义修复与硬件专项优化。  
> **目标环境**：Tenda BE12 Pro（MediaTek MT7987A Filogic 860 / 512 MiB DDR4 / 128 MiB SPI-NAND）+ ImmortalWrt（`fw4 / nftables`）。  
> **合并原则**：未来同步/合并上游时，可直接将本文件作为上下文提供给 AI 或人工对照，按每条补丁的**「合并策略」**决定保留本地定制、采用上游等价修复或二次适配。

---

## 一、快速索引（按文件对照）

| 文件路径 | 涉及补丁 ID | 合并时需重点守住的不变量 |
| :--- | :--- | :--- |
| `luci-app-passwall/root/etc/uci-defaults/luci-app-passwall` | `CUSTOM-01`, `CUSTOM-17` | 非 `fw3` 环境保持 `firewall.passwall.fw4_compatible='1'`；默认简洁分流预设保持 17 个去重 `.srs` |
| `luci-app-passwall/root/usr/share/passwall/nftables.sh` | `CUSTOM-02`, `CUSTOM-03`, `CUSTOM-04`, `CUSTOM-05`, `CUSTOM-15` | `PSW_FLOW_BYPASS` 带 `ct state established,related`；`mangle_output` 与 `$TMP_IFACE_PATH` 用 `insert rule` + `oifname`；规则批处理提交 + `wait` 后再 `gen_include`；`flush_set.flag` 兼容 |
| `luci-app-passwall/root/usr/share/passwall/iptables.sh` | `CUSTOM-03`, `CUSTOM-15` | `$TMP_IFACE_PATH` 用 `-I PSW_OUTPUT` 并覆盖 IPv6；`flush_set.flag` 兼容 |
| `luci-app-passwall/luasrc/passwall/api.lua` | `CUSTOM-06`, `CUSTOM-07`, `CUSTOM-14`, `CUSTOM-15` | `sh_uci_*` 参数经 `shellquote`；`validate_tar_gz` 与 `is_valid_update_tmp_path` 校验；`get_running_cmdlines` 替代 `top -bn1`；`mark_flush_set()` 写 `/tmp` 标志 |
| `luci-app-passwall/luasrc/controller/passwall.lua` | `CUSTOM-06`, `CUSTOM-07`, `CUSTOM-08`, `CUSTOM-14`, `CUSTOM-15` | `socks_status` / `reassign_group` 无命令注入；`restore_backup` 校验 tar；无 `top -bn1`；`index()` 先 `fs.access` 再 `fs.mkdirr`；`flush_set` 走 `api.mark_flush_set()` |
| `luci-app-passwall/luasrc/passwall/server_app.lua` | `CUSTOM-14` | `stop()` 用 `api.get_running_cmdlines` + `nixio.kill` 替代 `top -bn1` |
| `luci-app-passwall/root/usr/share/passwall/utils.sh` | `CUSTOM-09` | `check_host()` 用 POSIX `gsub`（禁用 GNU `gensub`）；`get_wan_ips()` 用 `^lan` 前缀排除避免误伤 `vlan`/`wan_vlan` |
| `luci-app-passwall/root/usr/share/passwall/app.sh` | `CUSTOM-10`, `CUSTOM-11`, `CUSTOM-12` | `stop()` 返回 `return 0` 不掩盖失败；精准杀 `monitor.sh` 子进程；移除 `chinadns-ng` 重复 `,::1#port`；`GOMEMLIMIT` 护航旧版与测速 Sing-Box；`apk`/`check_ver`/端口与日志修复 |
| `luci-app-passwall/root/usr/share/passwall/helper_dnsmasq.lua` | `CUSTOM-11` | 仅多上游（`srv_count > 1`）时写入 `all-servers` |
| `luci-app-passwall/root/usr/share/passwall/helper_chinadns_add.lua` | `CUSTOM-16` | `geosite.dat` Protobuf 解析保持 64KB 分块缓冲读取 |
| `luci-app-passwall/root/etc/hotplug.d/ntp/30-passwall-resync` | `CUSTOM-13` | `flock` 串行化，仅在 `restart` 成功后再写 `_ntp.lock` |
| `luci-app-passwall/root/usr/share/passwall/0_default_config` | `CUSTOM-17` | 默认简洁分流规则集保持 17 个去重 `.srs` |
| `luci-app-passwall/luasrc/passwall/util_simple_shunt.lua` | `CUSTOM-17`, `CUSTOM-18` | `DEFAULT_PRESETS` 与 `simple_china_dns` 去重；末尾未嗅探 QUIC/UDP 443 阻断跟随全局 `udp_proxy_drop_ports` |
| 其余 CBI & 规则/订阅脚本（8 个文件） | `CUSTOM-15` | `failover.lua`、`global.lua`、`simple_shunt_options.lua`、`rule.lua`、`simple_shunt.lua`、`simple_shunt_rules.lua`、`rule_update.lua`、`subscribe.lua` 的 `flush_set` 统一调用 `api.mark_flush_set()` |

---

## 二、逐项修改明细

### A. 防火墙与 `fw4` 硬件卸载修复

#### `CUSTOM-01`：`fw4` 启用 `fw4_compatible='1'` 钩子
- **文件与定位**：`luci-app-passwall/root/etc/uci-defaults/luci-app-passwall`（`if [ -x "/sbin/fw3" ]` 分支）
- **改动原因**：原脚本在非 `fw3` 环境下显式删除 `firewall.passwall.fw4_compatible`，导致 ImmortalWrt `fw4 reload` 时直接忽略 `/var/etc/passwall.include`，`inet fw4 forward` 中注入的 `PSW_FLOW_BYPASS` 永久丢失，MT7987A 硬件流量卸载（MTK PPE/HNAT）会抢流断连。
- **改动内容**：非 `fw3` 分支改为 `uci -q set firewall.passwall.fw4_compatible='1'`。
- **合并策略**：若上游已设置 `fw4_compatible='1'` 或改用 `/etc/hotplug.d/firewall` 恢复 `PSW_FLOW_BYPASS`，优先采用上游方案；否则**必须保留**。

#### `CUSTOM-02`：`PSW_FLOW_BYPASS` 限定 `ct state established,related`
- **文件与定位**：`luci-app-passwall/root/usr/share/passwall/nftables.sh`（`add_fw4_flow_offload_bypass()`）
- **改动原因**：原规则在 `inet fw4 forward` 顶部无条件 `accept` 匹配 `FWMARK` 的数据包，会短路跳过后续区间隔离、非法包丢弃及自定义拒绝规则。Linux `nft_flow_offload` 仅卸载已建立连接。
- **改动内容**：规则前增加 `ct state established,related`。
- **合并策略**：若上游未限定状态，**保留本地补丁**。

#### `CUSTOM-03`：修复 `mangle_output` 与 `$TMP_IFACE_PATH` 死规则及 `oif` 静态绑定
- **文件与定位**：
  - `luci-app-passwall/root/usr/share/passwall/nftables.sh`（`add_firewall_rule()` 尾部）
  - `luci-app-passwall/root/usr/share/passwall/iptables.sh`（`add_firewall_rule()` 尾部）
- **改动原因**：
  1. `nftables.sh` 原先用 `add rule` 将 `oif lo` 与 `meta mark ${FWMARK}` 追加到 `mangle_output` 末尾（位于 TCP/UDP/IPv6 `jump` 之后），成为死规则。
  2. `$TMP_IFACE_PATH` 出站接口直连规则原先也用 `add rule`（`iptables.sh` 用 `-A`）追加到所有代理规则之后；且 `nftables.sh` 使用静态 ifindex 绑定的 `oif`，PPPoE/WireGuard 重连后失效；`redirect` 模式下还漏掉了 UDP 链 `PSW_OUTPUT_MANGLE`。
- **改动内容**：
  - `mangle_output` 的 `oif lo` / `meta mark ${FWMARK}` 改为 `insert rule`。
  - `$TMP_IFACE_PATH` 改为 `insert rule ... oifname "$iface"`，并在 `redirect` 模式补写 `PSW_OUTPUT_MANGLE`；`iptables.sh` 同步改为 `-I PSW_OUTPUT` 并补 IPv6。
- **合并策略**：若上游已修复规则顺序并改为 `oifname`，可采用上游；否则**必须保留**。

#### `CUSTOM-04`：`nftables.sh` 兼容性、域名解析、备注转义与 `mwan3` 纯 nft 化
- **文件与定位**：`luci-app-passwall/root/usr/share/passwall/nftables.sh`（`nft_escape_comment()`、`load_acl()`、`filter_server_port()`、`mwan3_start()`/`mwan3_stop()`、`_proxy_tcp_access()`、`_proxy_udp_access()`）
- **改动内容**：
  1. 新增 `nft_escape_comment()`，在 `load_acl()` 中转义 ACL `remarks` 中的 `\`、`"` 与换行，防止双引号破坏 nft 语法。
  2. `filter_server_port()` 按正则区分 IPv4/IPv6，并对域名调用 `get_host_ip` 分别解析后再插入对应协议族链。
  3. `mwan3_start()` 优先用 `nft insert rule ip mangle mwan3_hook ct mark ${FWMARK} return comment "PSW_MWAN3"`，仅在失败且存在 `iptables` 时回退；`mwan3_stop()` 兼容清理。
  4. 将 4 处 Bashism `&>/dev/null` 替换为 POSIX `>/dev/null 2>&1`。
- **合并策略**：均属通用健壮性修复，若上游未覆盖则**全部保留**。

#### `CUSTOM-05`：`nftables.sh` 规则批处理原子加载 + 消除 `PSW_RULE.nft` 快照竞态
- **文件与定位**：`luci-app-passwall/root/usr/share/passwall/nftables.sh`（`nft_batch_begin()`、`nft_exec()`、`nft_batch_commit()`、`nft_rule_dual()`、`load_acl()`、`add_firewall_rule()`、`gen_include()`）
- **改动原因**：原版加载阶段逐条 `fork+exec` 上百次 `nft`，且 `filter_vpsip &` / `filter_vps_addr &` / `filter_direct_node_list &` 在后台写入，紧接着 `gen_include()` 立刻 `nft list table` 导出快照，易导致快照缺失节点直连 IP。
- **改动内容**：
  - 将 `add_firewall_rule()` 与 `load_acl()` 中所有建链/插规则写入临时批处理文件，通过单次 `nft -f` 原子提交（若意外失败自动回退逐行加载）。
  - 记录 `filter_vpsip &`、`filter_vps_addr &` PID；批处理提交后同步执行 `filter_direct_node_list` 并 `wait` 后台写入完成，确保 `gen_include()` 导出的 `PSW_RULE.nft`（首行修正为 `#!/usr/sbin/nft -f`）完整无竞态。
- **合并策略**：若上游大幅重写 `nftables.sh` 引入自带批处理框架，合并时需核对两点不变量：① 单次 `nft -f` 批量提交；② `gen_include()` 前确保节点 IP 集已落盘。

---

### B. LuCI 后台安全加固与边缘缺陷修复

#### `CUSTOM-06`：修复 `socks_status`、`reassign_group` 命令注入与 `api.sh_uci_*` 未转义
- **文件与定位**：
  - `luci-app-passwall/luasrc/passwall/api.lua`（`sh_uci_get/set/del/add_list/commit`）
  - `luci-app-passwall/luasrc/controller/passwall.lua`（`socks_status()`、`reassign_group()`）
- **改动内容**：
  - `api.sh_uci_*` 统一用 `util.shellquote()` 包裹参数。
  - `socks_status()` 校验 `id:match("^[%w_%-]+$")` 并改为纯 Lua `/proc` 匹配（彻底消除 shell 调用）。
  - `reassign_group()` 校验 `id:match("^[%w_%-]+$")` 与 section 存在性，改用 Lua `uci_set`/`uci_del` + `uci_save(true)` 替代 `sh_uci_*`。
- **合并策略**：安全修复，**必须保留**（若上游已同等修复可直接对齐）。

#### `CUSTOM-07`：修复备份还原与组件更新的 tar 路径穿越及任意文件路径风险
- **文件与定位**：
  - `luci-app-passwall/luasrc/passwall/api.lua`（新增 `validate_tar_gz()`、`is_valid_update_tmp_path()`，加固 `to_extract()`、`to_move()`）
  - `luci-app-passwall/luasrc/controller/passwall.lua`（`restore_backup()`）
- **改动内容**：
  - `validate_tar_gz()` 解压前检查 `tar -tzf`（禁止绝对路径与 `..`）及 `tar -tvzf`（仅允许普通文件 `-` 与目录 `d`，禁止符号链接/硬链接/设备文件）。
  - `to_extract()` / `to_move()` 校验传入 `file` 必须位于 `/tmp/<app_name>_download.*` 或 `/tmp/<app_name>_extract.*`，禁止 `..` 与控制字符。
  - `restore_backup()` 解压前调用 `api.validate_tar_gz()` 并对 `cp` 参数 `shellquote`。
- **合并策略**：安全修复，**必须保留**。

#### `CUSTOM-08`：修复 `create_backup()` 空版本拼接异常与 `fetch_certsha256()` 跳端口空值
- **文件与定位**：`luci-app-passwall/luasrc/controller/passwall.lua`（`create_backup()`、`fetch_certsha256()`）
- **改动内容**：
  - `create_backup()` 为 `version` 增加 `or "unknown"` 兜底，防止 `apk` 等环境获取不到版本号时拼接 `nil` 崩溃。
  - `fetch_certsha256()` 统一将 `port` 转为数字并校验 `not port or port <= 0`，防止 Hysteria2 跳端口未匹配时 `nil` 静默回落 443。
- **合并策略**：通用 Bug 修复，若上游未修则**保留**。

---

### C. 核心脚本稳定性、DNS 去放大与内存护航

#### `CUSTOM-09`：`utils.sh` BusyBox awk 兼容与 WAN 接口过滤精确化
- **文件与定位**：`luci-app-passwall/root/usr/share/passwall/utils.sh`（`check_host()`、`get_wan_ips()`）
- **改动内容**：
  - `check_host()` 将 GNU awk 专有 `gensub(/[!-~]/,"","g",$0)` 改为 BusyBox awk 兼容的 `gsub(/[!-~]/,""); print`。
  - `get_wan_ips()` 将 `!(@.interface ~ /lan/)` 改为 `!(@.interface ~ /^lan/) && @.interface != "loopback"`，防止名字含 `lan` 子串的 WAN 接口（如 `wan_vlan`、`vlan100`）被误过滤。
- **合并策略**：**必须保留**（除非上游合并同类修复）。

#### `CUSTOM-10`：`app.sh` 启停可靠性、端口分配、日志与 `apk`/版本检测修复
- **文件与定位**：`luci-app-passwall/root/usr/share/passwall/app.sh`
- **改动内容**：
  1. `check_run_environment()`：检测 `apk` 命令时用 `apk info -e "$pkg"` 替代 `[ ! -s /lib/apk/packages/*.list ]`；Dnsmasq 版本比较改用 `check_ver "$dnsmasq_ver" "2.92"` 替代 `tr -cd '0-9'`。
  2. `run_xray()`：配置校验 `xray run -test` 补 `2>&1`，避免丢弃 stderr 报错。
  3. `run_socks()`：删除 HTTP-to-SOCKS 桥接块中历史遗留的未定义变量 `$_username` / `$_password`（**注意**：NaiveProxy / SSR 本地 SOCKS 端不支持认证，切勿改为 `$_in_user`/`$_in_pass`）。
  4. `start_failover()`：`get_new_port 1078` 返回空时清理 `FAILOVER_MAIN_NODE` 并 `return 1`，不再以空端口写入 `FAILOVER_ACTIVE=1`。
  5. `acl_app()`：`eval` 加双引号防通配符展开；修复 `ipset:` 重复拼接为 `ipset:ipset:`。
  6. `stop()`：通过单次 `awk` 扫描 `/proc/[0-9]*/status` 精准查找并终止 `monitor.sh` 及其子进程（替代原先的 `pgrep -af` 漏过滤 PID 与全局误杀 `sleep.*(6s|9s|58s)`）；函数结尾由 `exit 0` 改为 `return 0`，确保 `start()` 失败调用 `stop; return 1` 时能正确把失败状态传递回 `/etc/init.d/passwall`。
- **合并策略**：全部为高价值 Bug 修复，合并时逐点核对，若上游未修则**全部保留**。

#### `CUSTOM-11`：消除 ChinaDNS-NG 经 dnsmasq 产生的 2 倍 DNS 查询放大
- **文件与定位**：
  - `luci-app-passwall/root/usr/share/passwall/app.sh`（`start_dns()` 与 `acl_app()` 中 `run_dns()`）
  - `luci-app-passwall/root/usr/share/passwall/helper_dnsmasq.lua`（`add_rule()`）
- **改动原因**：原版将 `chinadns-ng` 上游拼为 `127.0.0.1#<port>,::1#<port>`，同时 `helper_dnsmasq.lua` 无条件写入 `all-servers`，导致每条 DNS 查询并发发给同一个 `chinadns-ng` 进程两次。
- **改动内容**：
  - `app.sh` 中两处 `chinadns-ng` 监听端口改走 `get_new_port`，并仅向 dnsmasq 配置单个上游 `127.0.0.1#<port>`（移除 `,::1#<port>`）。
  - `helper_dnsmasq.lua` 仅在 `srv_count > 1` 时输出 `all-servers`。
- **合并策略**：高收益性能优化，**强烈建议永久保留**。

#### `CUSTOM-12`：为旧版 Sing-Box（`<1.14`）及测速临时实例补充 `GOMEMLIMIT` 护航
- **文件与定位**：`luci-app-passwall/root/usr/share/passwall/app.sh`（`run_singbox()`）
- **改动原因**：项目在 `util_sing-box.lua` 中已为 `sing-box >= 1.14.0` 的主代理/DNS 实例配置了 `experimental.debug.memory_limit`（512 MiB 为 `112 MB`，256 MiB 为 `64 MB`），但 `< 1.14.0` 版本及 `socks_auto_switch.sh`/`test.sh` 拉起的临时测速实例（`NO_REC_PROCESS=1`）不受其覆盖，在 512 MiB 路由器并发测速时存在 OOM 风险。
- **改动内容**：在 `run_singbox()` 启动前读取 `/proc/meminfo`：
  - `<= 256 MiB`：常驻 `GOMEMLIMIT=64MiB`，临时测速 `48MiB`。
  - `<= 512 MiB`：常驻 `GOMEMLIMIT=112MiB`，临时测速 `64MiB`。
  - `> 512 MiB`：不限制（与 `util_sing-box.lua` 保持一致）。
- **合并策略**：若上游已在 `run_singbox()` 或全场景下统一设置内存软上限可采用上游；否则**保留**。

#### `CUSTOM-13`：NTP 时间跳变热插拔重启失败允许重试
- **文件与定位**：`luci-app-passwall/root/etc/hotplug.d/ntp/30-passwall-resync`
- **改动内容**：通过 `flock` 防止并发重入，并仅在 `/etc/init.d/passwall restart` 返回成功后再写入 `_ntp.lock`，避免首次重启因锁冲突失败后整个开机周期永不重试。
- **合并策略**：若上游未修，**保留**。

---

### D. 性能、闪存寿命与简洁分流策略定制

#### `CUSTOM-14`：全面移除 `busybox top -bn1`，改用纯 Lua `/proc` 轻量扫描
- **文件与定位**：
  - `luci-app-passwall/luasrc/passwall/api.lua`（新增 `get_running_cmdlines()`）
  - `luci-app-passwall/luasrc/controller/passwall.lua`（`index_status()`、`socks_status()`、`server_status()`）
  - `luci-app-passwall/luasrc/passwall/server_app.lua`（`stop()`）
- **改动原因**：原版状态页每轮刷新执行 3~5+ 次 `busybox top -bn1`，反复全量采样 `/proc` 造成 CPU 尖峰。
- **改动内容**：改为单次读取 `/proc/<pid>/cmdline` 并在 Lua 内存中完成匹配；`server_app.lua` 停止时直接 `nixio.kill(pid, 9)`。
- **合并策略**：**强烈建议永久保留**（注意如上游新增进程匹配关键字，同步更新 `index_status()`/`socks_status()` 匹配条件即可）。

#### `CUSTOM-15`：SPI-NAND 闪存保护（`flush_set` 迁移至 `/tmp` 标志 + `index()` 避免反复 shell `mkdir`）
- **文件与定位**：
  - `luci-app-passwall/luasrc/passwall/api.lua`（新增 `mark_flush_set()` 写 `/tmp/etc/passwall_tmp/flush_set.flag`）
  - `luci-app-passwall/luasrc/controller/passwall.lua`（`index()` 改为 `if not fs.access(...) then fs.mkdirr(...) end`；全部 `flush_set` 改为 `api.mark_flush_set()`）
  - 其余 8 个触发点（`failover.lua`、`global.lua`、`simple_shunt_options.lua`、`rule.lua`、`simple_shunt.lua`、`simple_shunt_rules.lua`、`rule_update.lua`、`subscribe.lua`）均改调 `api.mark_flush_set()`
  - `luci-app-passwall/root/usr/share/passwall/nftables.sh` & `iptables.sh`（`stop()` 同时识别 `/tmp/etc/passwall_tmp/flush_set.flag` 与旧 UCI `flush_set`，仅当旧 UCI 键存在时才执行 `uci delete` + `uci commit`）
- **改动原因**：避免一次性运行态“清空集合”标志反复触发 `/etc/config/passwall` 的 UCI commit 与删除回写，保护 128 MiB SPI-NAND 闪存寿命。
- **合并策略**：**本地硬件定制，建议永久保留**。合并上游后若出现新增的 `flush_set` UCI 写入，顺手替换为 `api.mark_flush_set()` 即可（即使漏改一处，防火墙侧仍向下兼容旧 UCI 键，不会失效）。

#### `CUSTOM-16`：`helper_chinadns_add.lua` `geosite.dat` 64KB 分块缓冲解析
- **文件与定位**：`luci-app-passwall/root/usr/share/passwall/helper_chinadns_add.lua`（`geosite.dat` Protobuf 解析循环）
- **改动原因**：原版逐字节 `file:read(1)` 百万级次调用，在路由器单核上拖慢重启。
- **改动内容**：引入 `CHUNK_SIZE = 65536` 滑动缓冲窗口（`seek_pos` / `refill` / `read_byte` / `read_str`），解析逻辑与输出结果完全等价。
- **合并策略**：若上游未优化或仍保留 `geosite.dat` Lua 解析，**保留本地缓冲实现**。

#### `CUSTOM-17`：精简简洁分流默认 `.srs` 规则集（21 个 → 17 个，去除重叠大集合）
- **文件与定位**：
  - `luci-app-passwall/root/usr/share/passwall/0_default_config`
  - `luci-app-passwall/root/etc/uci-defaults/luci-app-passwall`
  - `luci-app-passwall/luasrc/passwall/util_simple_shunt.lua`（`DEFAULT_PRESETS` 及 `simple_china_dns` 兜底逻辑）
- **改动内容**：
  - `spl_direct`：移除已被 `geosite/cn` 覆盖的 `geosite/geolocation-cn`（保留 `geosite/private`、`geosite/cn`、`geoip/private`、`geoip/cn`）。
  - `spl_ai`：移除已被 `geosite/category-ai-!cn` 覆盖的 `geosite/openai`、`geosite/anthropic`（保留 `geosite/category-ai-!cn`、`geosite/apple-intelligence`）。
  - `spl_proxy`：移除与 `geosite/geolocation-!cn` 高度重叠的 `geosite/gfw`（保留 `geosite/geolocation-!cn`、`geoip/google`、`geoip/twitter`）。
  - `simple_china_dns` 兜底：若已覆盖 `cn` 或 `geolocation-cn` 任一集合，不再重复拉取另一份。
- **合并策略**：**个人 512 MiB 设备定制偏好，合并上游时保留本地三处同步精简**（已运行的旧设备不会自动改写已有 `/etc/config/passwall`，仅对新配置或“恢复预设”生效）。

#### `CUSTOM-18`：简洁分流末尾未嗅探 QUIC/UDP 443 阻断改为跟随全局 `udp_proxy_drop_ports` 开关
- **文件与定位**：`luci-app-passwall/luasrc/passwall/util_simple_shunt.lua`（`build_singbox_simple()` 规则尾部）
- **改动原因**：原版无论用户是否将全局 `udp_proxy_drop_ports` 设为 `disable`，都会强制插入未嗅探 `udp/443 or quic` 的 `reject` 规则。
- **改动内容**：改为仅当 `udp_drop_ivs and intersect_port_intervals({ { 443, 443 } }, udp_drop_ivs)` 成立（即全局 UDP 屏蔽端口包含 `443`，默认开启）时才插入该规则；当用户设为 `disable` 时完全放行。
- **合并策略**：**个人定制策略，合并上游时建议保留**。

---

## 三、刻意未采纳的审计建议（避坑备忘）

1. **勿将 `app.sh` `run_socks()` HTTP-to-SOCKS 桥接的 `server_username`/`server_password` 改为 `$_in_user`/`$_in_pass`**：Hysteria2 不经过该桥接分支，NaiveProxy/SSR 本地 SOCKS 监听端本身不支持认证，传入凭据反而会破坏开启认证时的 HTTP 代理（已直接删除残留死变量）。
2. **勿恢复已废弃的 `gh_proxy_url`**：本分支已在 `uci-defaults` 主动退役该配置项，直连 `.srs` 已优先走 `cdn.jsdelivr.net`，无需回加。

---

## 四、直接上游智能合并记录

### 合并 `kiddin9/openwrt-passwall:main`（`89b31ca3` → `0faeccfb`，`PKG_RELEASE:=414`）
- **合并策略**：以直接上游 `kiddin9/openwrt-passwall:main` 最新提交 `0faeccfb` 为三路合并目标（纳入 `pw-native.css` / `pw-native.js` 前端重构、`get_lan_devices()` `zone_devs` 增强、`update_lan_sets` 热刷新、`parseURL()`、`delete_select_nodes()` 优化与 `uci-defaults` 精简等全部上游更新），同时完整保留本地所有定制与修复：
  - **保留 `CUSTOM-01`~`CUSTOM-18` 全部不变量**：
    - [luci-app-passwall](file:///d:/gemini/openwrt-passwall/luci-app-passwall/root/etc/uci-defaults/luci-app-passwall) 在采纳上游精简版的同时保留非 `fw3` 下的 `firewall.passwall.fw4_compatible='1'` 与 `@global_tailscale[0]` 自动初始化；
    - [app.sh](file:///d:/gemini/openwrt-passwall/luci-app-passwall/root/usr/share/passwall/app.sh) 在采纳上游移除 `tasks.sh` 过滤的同时保留 `monitor.sh` 精确杀子进程逻辑，避免全局误杀 `sleep`；
    - [simple_shunt_rules.lua](file:///d:/gemini/openwrt-passwall/luci-app-passwall/luasrc/model/cbi/passwall/client/simple_shunt_rules.lua) 等保留 `api.mark_flush_set()`（`CUSTOM-15`）；
    - [nftables.sh](file:///d:/gemini/openwrt-passwall/luci-app-passwall/root/usr/share/passwall/nftables.sh) 保留 `PSW_FLOW_BYPASS` `ct state established,related`、批处理 `nft -f -` 与 `collect_explicit_private_proxy_cidrs`；
    - [util_simple_shunt.lua](file:///d:/gemini/openwrt-passwall/luci-app-passwall/luasrc/passwall/util_simple_shunt.lua) 保留 17 条精简预设（`CUSTOM-17`）与跟随全局 `udp_proxy_drop_ports` 的 QUIC 策略（`CUSTOM-18`）；
    - [controller/passwall.lua](file:///d:/gemini/openwrt-passwall/luci-app-passwall/luasrc/controller/passwall.lua) 保留纯 Lua `/proc` 扫描、`socks_status`/`reassign_group` 校验与 `validate_tar_gz` 防穿越。
  - **保留内置 Tailscale 端点与 `DIRECT_GID`（`96c8787a`）**：
    - 保留 [footer.htm](file:///d:/gemini/openwrt-passwall/luci-app-passwall/luasrc/view/passwall/global/footer.htm) 的 `@global_tailscale[0]` 页签挂载、[other.lua](file:///d:/gemini/openwrt-passwall/luci-app-passwall/luasrc/model/cbi/passwall/client/other.lua) 配置面板、[util_sing-box.lua](file:///d:/gemini/openwrt-passwall/luci-app-passwall/luasrc/passwall/util_sing-box.lua) / [app.sh](file:///d:/gemini/openwrt-passwall/luci-app-passwall/root/usr/share/passwall/app.sh) 与 [po/zh_Hans/passwall.po](file:///d:/gemini/openwrt-passwall/luci-app-passwall/po/zh_Hans/passwall.po) 的 Tailscale 译文（并与上游新增的 `Filter...` 译文并存）。
