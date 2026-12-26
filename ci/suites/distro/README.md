Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

# ci/suites/distro — 组合冒烟矩阵

> 目标：每一次"桌面包组 × 内核 RPM"的冻结点滚动/内核指针推进，
> 都经过同一套可重复的最低验收。

## 冒烟矩阵

| # | 项 | 验收标准 | 对应决策 |
|---|---|---|---|
| T1 | UKUI X11 会话 | `loginctl` 会话 Type=x11、Service=lightdm、Active=yes；`ukui-session` 存活；`xdpyinfo` 可连 X server | R1-01/R1-03 会话链（E2-01 冒烟切片） |
| T2 | ibus 中文输入 | ibus-daemon 存活；`ibus engine` 可达且给出非空全局引擎；GTK/QT/XMODIFIERS 均指向 ibus | 冻结点输入法基线（SP3 只剩 ibus） |
| T3 | PulseAudio 音频栈 | `pactl info` 握手成功（套接字激活的端到端路径） | 冻结点音频基线（无 PipeWire） |
| T4 | 桌面隔离 slice | `user@UID.service` 落入 `airymax-desktop.slice`；slice active；CPUWeight=50、IOWeight=50、TasksMax 有限 | R1-04 桌面低干扰 |
| T5 | 内置壁纸 | `org.mate.background picture-filename` 的**系统默认值**（memory 后端，绕开用户 dconf）指向内置路径；图像 sha256 与发行资产一致（图像缺失或 schema 缺失均判失败） | 0.0.3 品牌桌面基线 |
| T6 | 内核归属 | `uname -r` 带 `-alk` 后缀；`/boot` 的 vmlinuz/config/System.map 齐全；`CONFIG_LOCALVERSION` 与 `CONFIG_SECURITY_AIRY` 一致；`/usr/lib/modules/<rel>` 下每个 `.ko` 尾部带模块签名魔数；`tainted` 的 8192 位（未签模块）为 0 | 产品内核不可被上游内核顶替 |
| T7 | LSM 注册表 | `airy` 在 `/sys/kernel/security/lsm` 中只登记一次；`airy_lockdown` 在位 | 补充钩子不得重复注册 |
| T8 | 主机名 | `/etc/hostname`、`hostname` 与 `hostnamectl --static` 三处均为 `airymax-pc`（合法 RFC 1123 标签，安装器直接落盘，无内核层回写） | 品牌身份随装机落地 |
| T9 | 发行版品牌 | `/etc/os-release` 的 `NAME=AirymaxOS`、`ID=airymaxos`、`PRETTY_NAME` 前缀与语义化 `VERSION_ID` 同时成立 | 发行版标识 SSoT 生效 |
| T10 | 分辨率策略 | 每个 connected 输出的实际模式等于 `display_mode.sh` 在该拓扑上选定的模式（有 EDID 取首选，无 EDID 取阶梯首项） | 0.0.3 分辨率自适应 |
| T11 | EFI 启动品牌 | ESP 内 `EFI/airymaxos` 的 shim/grub/BOOTX64.CSV 齐全，品牌状态与安装期日志在位，`BootOrder` 首位为本产品（纯 BIOS 目标显式标注 non-EFI） | 品牌归属随装机落地 |
| T12 | 免密提权 | 交付账户能以 `NOPASSWD` 完成一次非交互提权（离线复核时校验策略行本身） | 空口令账户的提权路径 |
| T13 | 免密桌面 | 空闲锁屏与锁屏实际关闭，交付账户在 `nopasswdlogin` 组内 | 开机即桌面 |
| T14 | 运行期软件源 | 每个启用段都指向基底镜像的绝对地址（无 `$releasever`、无明文 http、宿主一致） | 装完之后仍可更新 |
| T15 | 启动参数 | `/etc/default/grub` 持有双控制台、`loglevel=5`、`plymouth.enable=0` 且 `GRUB_DISABLE_OS_PROBER=true`；两个剖面都不得残留 `rhgb`/`quiet` | 启动信息在屏幕上逐行可见且可持久；菜单只列自有内核 |
| T16 | 观测工具 | `airy-bench --check` 完成一轮 IPC 往返自检、`airy-demo --check` 清点对端与终端、`airy-observe --static` 的资产与品牌字段齐全（三者 status 均为 ok） | 装机后即可现场观测与演示 |
| T17 | 系统盘布局 | `findmnt` 取证 `/` 与 `/data` 各挂在一个 `part` 上且互不相同；`lsblk` 统计的分区数 ≥2 | DISK-01 双分区落地（不读安装期计划，只看实际块层） |
| X1 | 内核仓反向门禁 | kernel CI 持续拒绝 Qt/X11/Wayland 头依赖与 KABI 白名单外变更（由 agent-linux CI 承担，此处仅交叉核对报告） | 双向不污染 |

下表为 0.0.3 基线 T1–T17。0.0.4 起新增 T18–T31（构建指纹、固件三件、
控制台状态、系统清点、会话稳态、字体图标、无线固件布局、现场诊断工具、
网络前端闭包、触控板、托盘、联机网络），逐项定义以 `run-smoke.sh` 头部
为准；报告侧按 TAP 计划推导项数，不复制常量。

## 矩阵维度

```
lockfile 冻结点（滚动触发） × 内核 RPM（6.6-airymax.n）
```

任一维度变化 → 全矩阵重跑；任一项失败 → 滚动 PR 不予合入。

## 执行方式

- `run-image-ci.sh` 是镜像主门禁：RPM 构建 → 内核构建 → ISO 组装 →
  ISO 完整性 → 装机验收五段串联，输出 `TAP version 14` 与五段计划，一条命令
  给出可重复结论。
  用法 `ci/suites/distro/run-image-ci.sh --out DIR (--iso PATH | --iso-base PATH)`；
  `--arch` 切换架构，`--profile minimal|desktop` 选择镜像剖面（两剖面都经
  `build-desktop.sh` 组装离线仓库；minimal 产物在 `DIR/iso/` 与
  `DIR/payload/`，desktop 在 `DIR/desktop/`），`--rpms` 为离线仓库补充
  RPM 目录（跳过构建段时必须显式给出，两剖面通用），
  `--firmware bios|uefi|both` 选择固件腿，`--max-boot` 设定启动墙钟上限
  （缺省不传：login 腿按 30s 判定，桌面/验收标记腿不设上限，由
  `--boot-timeout` 兜底）。
  desktop 剖面把启动段标记切换为 `AIRYMAX-DESKTOP-READY`：该标记由
  `airymax-desktop-ready.service` 在 UKUI 会话定义可执行、lightdm 单元
  active 且存在 Service=lightdm、Class=greeter、Type=x11 的活动会话后
  输出；失败则打印 `AIRYMAX-DESKTOP-FAIL`，该串同时是 `install-test.sh`
  的内建启动失败模式，无需等满超时即可判定。该标记只证明会话定义与
  登录管理器/greeter 就绪，不替代桌面会话内的 `run-smoke.sh`。
  desktop 剖面加 `--acceptance` 时改为组装验收 ISO 并由会话内冒烟判定
  （B 轮，见下节）。
  任一段失败整体返回 1；参数不满足返回 5；
  缺 QEMU 工具链时装机段跳过并返回 77。各段清单留在其产物子目录，
  编排层只写 `image-ci-manifest.txt`，不复制子驱动清单（SSoT）。
- `run-lint.sh` 是提交前静态门禁：shell 语法、源文件横幅版本一致性、配方/
  comps/kickstart 三类语义校验、systemd 启用边界与工具回归测试（Python
  标准库，无 `rpmbuild`/`mock` 依赖）；
- `rt-accept.sh` 是实时性验收门禁，必须在目标内核上执行：先跑
  `airy-rt-cap matrix --json` 取等级，`none` 直接拒收且不做测量，
  `ready`/`soft` 分别以 100µs/1000µs 为上限（`--hard-us`/`--soft-us`
  可覆盖，`--duration` 改测量时长）。测量优先用产品自带的 `airy-rt-lat`
  （FIFO 90、200µs 周期），没有时才退回 `cyclictest -q -m -Sp90 -i200
  -h400` 并取 `Max:` 比较：镜像不带 rt-tests，验收不能建立在外部软件包上。
  两者都缺失即失败、不降级；退出码 0 通过、1 超阈值、2 用法错误、
  4 环境不满足而未测量（等级 `none`、缺工具、工具执行出错），`--json` 给出
  `verdict`/`grade`/`tool`/`max_us`/`limit_us`，`blocked` 时只给 `reason`。
  超阈值与测不了必须分开：前者是实时性结论为否，后者是本次没有结论，
  合成一个码会让不具备实时能力的机型被当成回归，也会诱使流水线放宽阈值；
- `run-smoke.sh` 必须在已登录的 UKUI 桌面会话内以该桌面用户运行
  （TV-02 桌面验收），不由宿主机驱动；探测只读系统状态，不改配置。
  `loginctl`/`pgrep`/`xdpyinfo`/`ibus`/`pactl`/`gsettings`/
  `sha256sum`/`findmnt`/`lsblk` 随镜像交付，缺失即判失败：被测系统就是
  产品镜像本身，工具缺失说明包组合不完整，没有“外部测试机不支持”这
  一豁免，因此 runner 不产生 TAP SKIP。
  镜像 CI 只覆盖安装与启动链，不替代桌面冒烟。
  测试机接入：0.0.3 由 GitHub Actions runner 承载安装与冷启动验收
  （`image-ci.yml` 的 `accept` job），不依赖独立测试机；`/dev/kvm` 可用时
  放开权限使用 KVM，缺失时回退 TCG。物理机双固件复验列为 P2，首台
  DevStation 就位后在 tests-linux 立项并回填接入方式；
- `../../../distro/scripts/install-test.sh --iso ISO --out DIR` 承担装机验收：QEMU
  跨架构、双固件、可配置轮次，每轮安装后冷启动并校验串口日志与启动墙钟；
  `--boot-marker` 可替换冷启动的判定标记（desktop 剖面用它断言桌面登录链
  就绪），输出 `TAP version 14`（计划随轮次与固件腿变化），缺 QEMU 时退出 77；
- `../../../distro/scripts/build-iso.sh --iso SRC --ks FILE --out DIR` 在发布工作区
  组装被测镜像（`mkksiso` 注入 kickstart，需 root）；产物落在源码区之外，
  构建后自校验 `/ks.cfg` 与引导配置，校验失败即拒绝交付；
- `par_tests.py` 按模块并行执行 `distro/tests/tools` 的规则回归，由 `run-lint.sh`
  调用；覆盖集合与退出码语义与串行一致，只把墙钟压到最慢模块的量级；
- `fw-preflight.sh` 在装机之前按架构预演固件扁平入口：输入是各架构内核
  模块树请求的固件名与固件树提供的名字，回答「该架构要的固件到底在不在」，
  由管理仓 `ci/gates/fw-preflight.sh` 在四架构内核产齐之后调用；
- 本目录只保存矩阵定义与脚本；测试用例实现归属 tests-linux 叶子仓（TODO：
  tests-linux 侧立项后建立引用关系，避免两仓重复维护）。

## 验收 ISO（B 轮）

产品 ISO 只证明 greeter 就绪，不能证明 UKUI 已登录。B 轮以同一 netinst
基线重新组装验收 ISO，并在真实会话内跑完整 TAP：

```bash
ci/suites/distro/run-image-ci.sh --out /out --iso-base /path/netinst.iso \
    --profile desktop --firmware bios --runs 1 --acceptance
```

`--acceptance` 仅支持 desktop，与 `--ks` 互斥，且必须提供 `--iso-base`：

1. `distro/tools/gen_accept_ks.py` 把 `ci/suites/distro/kickstart/acceptance.part` 插入产品配方最后
   一个顶层 stop 命令之前，结果写 `OUT/acceptance/airymaxos-acceptance.ks`；
   源码区配方不被修改，重复叠加会被拒绝；overlay 写入的
   `/etc/sysctl.d/60-acceptance-stall.conf` 只放验收独占的观测键，产品
   `distro/sysctl/*.conf` 已声明的键不得重复（OS-OPS-125），由
   `distro/tests/tools/test_gen_accept_ks.py` 守卫；
2. `--add` 注入 `run-smoke.sh`、`baseline/` 两份基线数据与 `fixtures/`，
   `%post --nochroot` 从安装介质复制到 `/usr/lib/airymaxos/ci/` 下对应位置；
   安装后 `err-budget` 与 `session-baseline.txt` 落在 `ci/baseline/`，与本套件
   `SELF_DIR/baseline/` 的读取点保持同一布局；
3. autologin 进入 UKUI 后由 XDG autostart 运行
   `airymax-smoke-run.sh`，TAP 原子写入 `/var/log/airymax/smoke.tap`；
4. `airymax-smoke-report.service` 轮询 TAP，先以 `AIRYMAX-TAP|` 前缀把 TAP
   原文逐行转发到串口，再以 `AIRYMAX-BOOT-CHAIN|` 前缀转发
   `systemd-analyze critical-chain` 前 24 行（NFR-P-005 服务级门限的实测
   来源），最后输出 `AIRYMAX-SMOKE-PASS` 或 `AIRYMAX-SMOKE-FAIL`。

关键链只在此处采集：验收安装 `%post` 已 mask `airymax-desktop-ready.service`，
同一观测点不设第二个判定者，`osaccrt_bootchain` 据此对账 `boot.service`。

`airymax-field-report.service` 在冒烟报告单元之前运行：等待会话内
`run-field.sh` 以同一 `boot_id` 写出 `done`，把 `stream` 原文转发到串口后才
退出。两者共用会话锚点与两个等待段，顺序保证字段取证先于
`AIRYMAX-SMOKE-PASS` 落盘——宿主机命中通过标记即停止虚拟机，晚于结论的
取证不再有机会出现。驱动缺失或超时不判本单元失败，只记一行
`AIRYMAX-FIELD-REPORT reason=...`，由宿主侧 `field-extract --require` 判负，
避免两个判定者给出互相矛盾的结论。

驱动完成一段按 aarch64 1200s、其余 1100s 取上限，单元
`TimeoutStartSec=2500` 覆盖两段之和；四格之前先等 `dracut`／`kdumpctl`／
`kexec` 退出（首启重建 kdump 映像会持续数分钟，期间采样量到的是抖动），
等待有界 420s，超界照采并写 `quiescent=0`。串口据此可读出三段：
`AIRYMAX-FIELD-WAIT busy=... waited=...`、`AIRYMAX-FIELD-READY
waited=... quiescent=0|1`、每格一行 `AIRYMAX-FIELD-CASE case=... result=...
elapsed=...`；探针格判负时 `observed` 带探针行原文，用来看是状态面没落屏
还是结论不同。

判定要求 TAP 计划末项与 `ok` 条数一致（当前 `1..31`）、无
`not ok`/`Bail out!`/`# SKIP`、`# summary` 的 `fail=0`。报告单元与图形目标
并行启动，而 runner 由会话自启拉起，轮询分两段：先等 `amuser` 会话建立
（aarch64 1200s、其余 300s），再按 runner 上限等 TAP（900s + 120s 余量）。
单元 `TimeoutStartSec=2280` 覆盖两段之和，三者保持
`LIMIT < WAIT < unit` 的次序，任一环放宽都要同步其外环；会话始终不出现时
结论直接记 `reason=no-session`，不再把会话问题误报成 TAP 超时。探针不设
单项上限，runner 为每项输出 `# probe <n> start/done` 并记录耗时，卡住时 TAP
末行即卡点；
由于转发先于结论标记，宿主机命中
`AIRYMAX-SMOKE-PASS` 时 TAP 全文已在串口，`image-ci.yml` 的
"Extract smoke TAP" 步骤据此还原 `smoke-<fw>-<n>.tap`
（验收发行方案 §9.3 的 L3 归档证据）。`AIRYMAX-SMOKE-FAIL` 已进入
`install-test.sh` 的
`BOOT_FAIL`，失败时无需等满超时。夹具只存在于验收 ISO，产品配方与产品
ISO 不受影响；验收配方另在 `OUT/acceptance/` 留存，manifest 记
`acceptance=1`。
