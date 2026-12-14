Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

# `.github/workflows/` — AirymaxOS 持续集成流水线

> agent-linux（AirymaxOS）管理仓的 GitHub Actions 定义。每个文件只做三件事：
> 检出、调用 `ci/ci.sh <gate>`、上传产物；所有判据都在 `ci/` 下，可在本地
> 用同一条命令复跑。

---

## 1. 定位：YAML 是派遣层，不是判据所在

流水线曾经把 78 段 shell 直接写在 `run: |` 里。后果不是「写得不好看」，而是
判据只在云端存在：改一行要在多个 YAML 之间同步，失败只能重跑整条流水线才能
知道哪一句断了，本地无从验证。

现在的分工是硬约束：

- **YAML**：触发条件、权限、并发、超时、`ci/ci.sh <gate>`、产物上传。
- **`ci/gates/*.sh`**：全部断言与宿主准备，带 `# 用法:` 头，可直接执行。
- **`ci/lib/*.sh`**：跨门禁共用的实现（apt 获取、宿主清理、TAP 解析等）。

这条分工由 `ci/checks/check_workflows.py` 的规则表强制执行（见第 4 节），而不是
靠评审时的自觉。一个约定如果没有执行者，它就不是约定。第 4 节的表格首列
登记规则号，其覆盖范围由脚本反过来校验：文档漏登或重号同样判红。

## 2. 目录内容

```text
.github/workflows/
├── README.md              # 本文件
├── agent-verify.yml       # Agent 与记忆运维面：生命周期 / 健康 / 块存储 / 擦除
├── airy-verify.yml        # Airymax 内核扩展：四架构构建 + 静态检查
├── c-cross-verify.yml     # 用户态 C 组件交叉构建：cloudnative / tests-linux
├── c-verify.yml           # 用户态 C 组件：cloudnative / services / system / tests-linux
├── cloudnative-verify.yml # 云原生运行期契约：CRD / shim / CNI / 超节点
├── cognition-verify.yml   # 认知面：Thinkdual 模式判定 / 认知数据流
├── gate-set-verify.yml    # 十门全集单轮复跑，逐门产出 gate.log
├── image-build.yml        # 桌面 ISO 组装 + 装机冷启动验收
├── kernel-verify.yml      # 内核构建矩阵 + 静态分析 + 测试
├── mgmt-verify.yml        # 治理文件完整性 + 叶仓 CI 汇总
├── nightly.yml            # 夜间测试套件 + 自动回退/预算检查
├── obs-verify.yml         # 可观测面：eBPF / perf / token / mem 契约与出树构建
├── ops-verify.yml         # 运维面：告警聚合 / 事件台账 / 备份恢复 契约与端到端
├── os-chk-verify.yml      # OS-CHK 统一门禁编排（P0/P1 阻断）
├── payload-seed.yml       # 定时把闭包池推成按输入指纹命名的 seed 层
├── release.yml            # 构建 + SBOM + 签名 + 发布
├── sdk-verify.yml         # 用户态 SDK：go / python / rust / ts 编译
├── security-verify.yml    # 安全面：Landlock 策略 / IPC 对账 / 出树构建 / 打包接线
├── ssot-verify.yml        # SSoT 语法与交叉引用校验
├── station-verify.yml     # 开发运维工作站：八面板采集 / 权限 / 审计 / 渲染
├── tui-input-verify.yml   # TUI 输入面：四通道矩阵 + 中文语料 / 会话切换
└── tui-verify.yml         # TUI 工作区：依赖源 + 格式/静态/单测 + 跨架构构建
```

流水线条数不写死在正文里：`ci/checks/check_workflows.py` 的末行给出实际条数，
逐条作业数与上限登记在 `ci/baseline/workflow-budgets.txt`，只许下调。正文写固定
数字时，新增一条流水线就要同时改两处，改漏一处即失真（本节曾因此写出三个不同
的条数）。

## 3. 流水线清单

| 文件 | 作业 | 触发 | 守什么 |
|------|------|------|--------|
| `kernel-verify.yml` | `kernel-build`、`kernel-verify` | `kernel`、`distro` gitlink、`ci/gates/kernel-*.sh`、`ci/checks/abi_snapshot.py`、`ci/ci.sh`、`ci/lib/**` 的 PR 与 push | 构建矩阵为 24 格（4 配置 × 4 架构 × 2 编译器，去掉 loongarch×clang 四格与 airy_defconfig×gcc 四格——后者由 `airy-verify` 构建并断言归属），`max-parallel: 8`；`W=2` 零告警。第二作业跑 checkpatch `--strict`、sparse `C=2`、Coccinelle、UAPI 头文件字节面冻结（K-03，集合与 sha256 两向）、UML 上的 KUnit 与 QEMU 上的 kselftest |
| `airy-verify.yml` | `airy-build`、`airy-static` | `kernel` gitlink、`ci/gates/kernel-*.sh`、`ci/ci.sh`、`ci/lib/**` 的 PR 与 push | `airy_defconfig` 在 x86_64/aarch64/riscv64/loongarch64 上构建；断言 Airymax CONFIG、BTF 内嵌、六个 `built-in.a` 产物、`security/airy/` 与 `kernel/superv/` 的符号不冲突。`airy-static` 只审 SPDX 标识 |
| `os-chk-verify.yml` | `os-chk-verify`、`oschk-python`、`distro-rules` | `tools/**`、`sdk/**`、`ci/**` 与九个受审 gitlink 的 PR 与 push | `os-chk-verify` 解析 `gates.yaml`，分派已登记的 OS-CHK 执行器，汇总报告并阻断 P0/P1 级结论；`oschk-python` 承载整套 Python 工具链（abi-check、codegen、dsl、farm、flash、rollback 等），一次依赖安装、一次 pytest；`distro-rules` 单跑 distro 静态规则用例。三者互不读对方产物，拆开后改工具不再排队等整机规则面，失败也直接归因到一侧 |
| `c-verify.yml` | `cloudnative`、`services`、`system`、`tests-linux` | `cloudnative`、`services`、`system`、`tests-linux`、`kernel` gitlink 与 `ci/gates/c-verify.sh`、`ci/lib/**` 的 PR 与 `main` 的 push | 四个用户态 C 模块各自出树 `cmake --build`（源码区不编译，`-Werror` 零告警），`cloudnative` 另跑 `agentctl` 核对 A-IPC magic 与 `[SC] ipc.h` 一致，`services` 另跑 CTest（`dmn_test`）与 config/logger/macro 三个守护的契约、`system` 与 `tests-linux` 各跑自身 CTest（后者另含 UAPI 契约套件） |
| `c-cross-verify.yml` | `cloudnative`、`tests-linux` | 同 `c-verify.yml` 中对应用户态模块路径 | 与 `c-verify` 同构的作业，在 aarch64 与 riscv64 上各做一次真实交叉构建：换目标编译器出树编译、链接，以 ELF 头的 Machine 逐文件核对落地架构（排除内核头导出的宿主工具），再经 qemu-user 跑运行判据——`cloudnative` 的 agentctl 契约冒烟与 `tests-linux` 的 CTest 都由目标架构的模拟器执行。只收纯 C 且不依赖目标第三方库的模块；`services` 需要目标 zlib、`system` 需要目标 libbpf，宿主侧没有目标 sysroot，其按架构构建由 distro 的 RPM 构建线在目标环境完成。模拟器覆盖不了真机外设与时序，装机验收仍是最终判据 |
| `cloudnative-verify.yml` | `crd`、`shim`、`cni`、`supernode` | `kernel`、`cloudnative`、`distro` gitlink、`ci/gates/{crd-schema,shim-runtime,cni-policy,supernode-os}.sh`、`ci/lib/**`、`ci/ci.sh` 的 PR 与 `main` 的 push | 云原生四个运行期契约面各一作业：CRD 模式与状态机、shim 的 bundle 注解与真实子进程退出、CNI 链式装配与默认拒绝、超节点拓扑聚合与迁移准入。与 `c-verify` 的构建面互不替代，纯用户态 C11，托管 runner 上可完整复算 |
| `cognition-verify.yml` | `thinkdual`、`cogflow` | `kernel`、`cognition`、`distro` gitlink、`ci/gates/{cognition-thinkdual,cognition-flow}.sh`、`ci/lib/**`、`ci/ci.sh` 的 PR 与 `main` 的 push | 认知面两条判据各一作业：Thinkdual 的复杂度评分与模式判定、认知数据流的三相循环与规划守卫/补偿重试；只读 `[SC]` 契约头，纯用户态 C11，托管 runner 上可完整复算 |
| `mgmt-verify.yml` | `file-integrity`、`orchestrate-leaf-ci` | 文档、`.gitmodules`、`ssot-registry.yaml`、`MAINTAINERS`、`CODEOWNERS`、`tools/**`、`.github/**`、九个 gitlink、`ci/ci.sh`、`ci/lib/**` 的 PR 与 `main` 的 push | 校验由 `.gitmodules` 推导的子模块目录、12 份 `[SC]` 共享头、`ipc.h` 的物理唯一副本、12 份治理文件、不得出现 `airymaxos-` 前缀；第二作业汇总叶仓 CI、跑 markdownlint 与版权头检查 |
| `gate-set-verify.yml` | `gate-set` | `ci/**`、`.github/workflows/**`、八个读点子仓 gitlink（kernel 不在十门读点内）的 PR 与 `main` 的 push，另可手动派发并给出 `card_range` | 十门质量门在同一棵树、同一轮里串行复跑：QG-01 工作区构建、QG-02 零桩、QG-03 死代码扫描、QG-04 单卡行数、QG-05 语言政策与度量棘轮、QG-06 双通路隔离、QG-07 文档契约与路径契约、QG-08 帧预算、QG-09 中文输入语料、QG-10 退出码协议。编排器逐门写 `<out>/<QG>/gate.log` 与 `summary.tsv` 并上传归档，缺日志即判红；QG-04 需要调用方给出卡片范围，缺省如实记「不适用」，不拿历史提交冒充一张卡 |
| `image-build.yml` | `assemble`、`accept` | 仅 `workflow_dispatch`（发行门禁，不参与 PR） | `assemble` 先把构建工具链预热成可离线自证的 dnf 缓存树，再在特权官方容器内以钉版的 openEuler netinst 为基底组装桌面 ISO，校验装配清单与 ISO 校验和；`accept` 在 QEMU 下分别以 BIOS 与 UEFI 安装，冷启动到 `AIRYMAX-DESKTOP-READY`（`acceptance=true` 时为 `AIRYMAX-SMOKE-PASS`），发布 TAP 与串口日志；`release_tag` 非空且非验收剖面时，另为 ISO 出具 in-toto/SLSA 构建来源证明，以 `attest-<tag>` 推入同一制品仓库并回读摘要、`buildId` 与字节 |
| `nightly.yml` | `nightly-test-suite`、`nightly-revert-or-budget` | cron `0 2 * * *` 与手动 | 形式化验证、72 小时浸泡、混沌注入（CPU 热插拔、内存热移除、I/O 错误、网络分区）；第二作业在回归时经 `auto-bisect` 自动回退，或做 CI 预算检查（稳态 60 分钟，内核冷缓存 90 分钟） |
| `obs-verify.yml` | `ebpf-verify`、`perf-verify`、`token-verify`、`mem-verify` | `system` gitlink、`ci/gates/{ebpf-probe,perf-hooks,token-obs,mem-obs}.sh`、`ci/lib/**`、`ci/ci.sh` 的 PR 与 `main` 的 push | 四个可观测面各一作业。eBPF：挂载点必须是 kprobe/kretprobe 成对的 `airy_cap_check` 与确有发射点的两个 tracepoint，探针上下文成员顺序与 `include/trace/events/airy.h` 的 `TP_STRUCT__entry` 逐项相等，ringbuf ≥ 4 MB、计数走 per-CPU array、map 显式 `max_entries`，加载器显式销毁 link／ringbuf／object，验证器日志落 `/var/log/airymaxos/bpf-load.log`，最后以 clang `-target bpf` 出树编译并断言产物小于 64 KB 且带 `.BTF` 段；perf／token／mem 同构地断言入口契约后出树构建。加载与实跑需要 Airymax 内核符号，属 285H 验收面 |
| `ops-verify.yml` | `alert-verify`、`incident-verify`、`backup-verify` | `system`、`distro` gitlink、`ci/gates/{alert-d,incident,backup}.sh`、`ci/lib/**`、`ci/ci.sh` 的 PR 与 `main` 的 push | 三条运维面各一作业：告警聚合的出厂规则、五个包单测与守护/CLI 真实进程对跑，以及坏规则、坏限额、缺状态三条失败路径；事件台账的状态机合法边与拒绝边、编号与归档、告警取样幂等、检测到复盘的闭环；备份仓库的全量与增量、摘要与索引落盘、深核验、恢复确认门、单 Agent 回放、篡改停在解包之前与保留期删旧留新。三者均为纯用户态组件，托管 runner 上可完整复算 |
| `agent-verify.yml` | `agent-verify`、`memory-verify` | `system`、`distro` gitlink、`ci/gates/{agent-ops,memory-ops}.sh`、`ci/lib/**`、`ci/ci.sh` 的 PR 与 `main` 的 push | Agent 运维：8 态单一边表、六因素健康分在缺数据时重归一化、令牌与调度/内存整组校验、日志组权限与归档、配置覆盖、迁移与升级按单节点边界显式拒绝，以及打包接线；记忆运维：块格式与索引一致、碎片整理真实回收、项级迁移与敏感项拒绝、三级擦除与审计证据、crypto 显式拒绝。两条判据互不依赖，分列保证失败直接归因到面 |
| `payload-seed.yml` | `probe`、`warm` | cron `17 19 * * *`（北京时间 03:17）与手动 | `probe` 对实时上游取五段仓库元数据，算出 `seed-<arch>-<key16>`；`warm` 恢复上一轮构建留下的闭包池，仅当池的输入标签与该指纹一致时把它推成 seed 层，上游不可达或指纹已变则退 0 并说明原因。预热只搬运已有字节，不下载任何 RPM，因此也不得成为构建的先决条件；同一作业尾部回收陈旧 seed 层（每架构按创建时间留最近 4 个，`build-` 一律不动） |
| `release.yml` | `ten-gates`、`build-and-sign`、`publish-release` | 标签 `v*`、`v*-rc*` 与手动 | `ten-gates` 在 tag 那棵树上复跑九门全集（`gate-set --allow-na`）并归档逐门日志，红则不启动构建；`build-and-sign` 产出源码 tarball（超项目 + 逐子仓按 gitlink 导出）、`airy_defconfig` 四架构快照、syscall ABI 报告、逐子模块 SBOM 合并、内核 RPM、GPG 与 cosign 签名、SDK 压缩包；第三作业只在手动派发并给出 `publish_run` 时运行：校验已签名产物、推送 OCI 镜像到 ghcr、清理过期资产、创建 GitHub Release（正式版一律 `make_latest: false`，创建后由 `release-stage hold` 读回断言页面停在 held，只有发布机在 B 轮 `AIRYMAX-SMOKE-PASS` 之后执行的 `release-stage promote` 才能把它推进 `releases/latest`），并在对账后为整套发布资产出具 in-toto/SLSA 证明（`attest-<tag>`，指纹取 run id 与检出提交） |
| `station-verify.yml` | `station-verify` | `system`、`distro` gitlink、`ci/gates/station-ops.sh`、`ci/lib/**`、`ci/ci.sh` 的 PR 与 `main` 的 push | 开发运维工作站的单条判据：八面板从真实 fixture 出数、缺源时显式 `unavailable` 并带原因、`view < operate < admin` 单排序表与 admin `--yes` 二次确认、拒绝写审计、Web 与远程 RPC 选项显式拒绝退出 3、坏配置退出 3、渲染帧宽高不越界，以及 CMake/spec/README 接线。纯用户态组件，托管 runner 上可完整复算 |
| `security-verify.yml` | `landlock`、`ipc` | `security`、`distro` gitlink、`ci/gates/{landlock-sandbox,ipc-reconcile}.sh`、`ci/lib/**`、`ci/ci.sh` 的 PR 与 `main` 的 push | 安全面两条判据各一作业。`landlock`：策略解析正负例与 handled 裁剪、规则上限、出树 cmake（`-Werror` 零告警）与 ctest、`status`/`check` 读数、坏策略退出 3，以及 CMake/spec 接线；内核不支持 Landlock 时运行期用例以 `# SKIP landlock unavailable` 记录，静态判据仍全绿。`ipc`：Ring 三类差异与去重排序、Capability 两类差异、冲突时数据面优先、三类消息 TTL 边界、回调失败继续并返回首错、扫描/检测/修复/总预算超时降级与 60s 重试字段、容量 `-E2BIG`、空输入幂等，以及 spec 与预算接线；纯用户态 C11，托管 runner 上可完整复算 |
| `ssot-verify.yml` | `ssot-syntax-and-rules`、`doc-links` | 文档、`ssot-registry.yaml`、`tools/governance/validate-ssot.py`、`ci/ci.sh`、`ci/lib/**` 的 PR 与 `main` 的 push | PyYAML 语法、规则 ID 计数与唯一性、`validate-ssot.py` 交叉引用；相对路径链接完整性 |
| `sdk-verify.yml` | `go`、`python`、`rust`、`ts` | `sdk/**`、`ci/gates/sdk-verify.sh`、`ci/ci.sh`、`ci/lib/**` 的 PR 与 `main` 的 push | 四份语言绑定各自过编译器：go 走临时模块 `go vet`+`go build`，python 走 `py_compile`（字节码缓存重定向出源码区），rust 逐文件 `rustc --emit=metadata`，ts 走钉版 `tsc --strict --noEmit`。绑定由生成器产出，生成一致不代表能编译，这一层补的就是编译器视角 |
| `tui-verify.yml` | `policy`、`build`、`cross` | `system`、`distro` gitlink、`ci/ci.sh`、`ci/lib/**`、`ci/gates/{tui-check,tui-frame,rust-vendor,lang-lock,submodules}.sh`、`ci/container/build-packages.txt` 的 PR 与 `main` 的 push | `policy` 断言语言政策（四组件 present、工具链钉版）与 `Cargo.lock`、`vendor/`、台账三者同源，不需要编译器；`build` 依次跑 `fmt --check`、`clippy -D warnings`、`cargo test`、`cargo build`，全部 `--offline --locked`，最后以 `tui-frame` 收尾——85×24 整屏重绘 p99 ≤ 33 ms、常驻堆 ≤ 64 KiB（与单测共用一次检出与目标目录，红了不再花第二次基准编译）；`cross` 在 aarch64 与 riscv64gc 上做真实构建（含链接，交叉链接器按目标装机），两种目标互不掩盖。编译器版本只由 `system/tui/rust-toolchain.toml` 决定，`tui-check` 断言实际生效者与钉版一致 |
| `tui-input-verify.yml` | `channels`、`sessions` | `ci/ci.sh`、`ci/lib/**`、`ci/gates/{input-matrix,ime-corpus,tui-e2e}.sh`、`system` gitlink 的 PR 与 `main` 的 push | `channels` 用真实二进制跑四通道输入矩阵与中文语料，逐通道断言事件序与坐标；`sessions` 跑中文会话切换的端到端用例。两条判据合计约四十分钟，与 `tui-verify` 的格式/静态/单测分列：并入会让改一行注释也排队等完整集成，而 `paths` 已经保证只在输入面变更时才触发 |

`nightly.yml` 与 `release.yml`、`image-build.yml`、`payload-seed.yml`、
`gate-set-verify.yml` 暴露
`workflow_dispatch`。
`image-build.yml` 的参数含义：

- `acceptance: true` — 生成验收 ISO，并断言会话内出现 `AIRYMAX-SMOKE-PASS`。
- `release_tag` — 把产品 ISO 发布到 `ghcr.io`；发布按 `(tag, digest)` 幂等，
  已有同名标签时拒绝替换。重打同一版本是一个决定，不是一个副作用。
- `rpms_run` — 首个版本建页前，改从指定 `release` run 的制品取内核包，
  不碰还不存在的发布页（第 5.6 节第 2 步）。
- `replace: true` — 仅在重建同一版本的发行物时开启；开启即表示接受覆盖
  该 tag 已有的 OCI 产物。
- `rpms_only: true` — 只编产品配方并交付「发行包 + 系统包」两件 RPM，
  跳过内核、ISO 与装机腿，用于把用户态改动装到已装机机器上做升级验证；
  该轮只取容器镜像这一件介质，两条架构腿并行，产物名带架构；
  该轮不进入发行位，`release-005 --static` 的路径断言照样在交付前跑一遍。
- `session_probe: true` — 只跑 x86_64 一条装机腿，冷启动时注入 `t` 键，
  断言 `AIRYMAX-SESSION choice=tui` 与 `AIRYMAX-SESSION-STATE mode=tui`
  同时出现：前者证明按键生效，后者证明 TUI 真的起来了。该轮不做桌面
  验收、不收集验收四件套、不进入发行位，产物为
  `airymaxos-session-probe-<arch>`。

`release.yml` 的参数含义：

- `tag` — 要发布或重放的版本号，必填；与推送触发的 `v*` 标签同源。
- `publish_run` — 发布轮必填：只重放该 run 的 `build-and-sign` 制品，跳过
  重编（第 5.6 节第 3 步）；同一路径连 `ten-gates` 一起跳过，因为重放轮不产
  新字节，判据已在原构建轮跑过并归档。tag 推送轮不进入发布，因此没有
  「同一轮构建后直接建页」的路径：通道清单只有在 `image-build` 跑完之后
  才存在。

`nightly.yml` 与 `payload-seed.yml` 不带派发参数：手动运行与定时运行执行
同一套判据，不给「手动模式」留一条没被定时验证过的旁路。

## 4. 命名与结构约定

规则实现在 `ci/checks/check_workflows.py`，由 `ci/ci.sh workflows` 在 `os-chk-verify` 与本地
lint 中执行（门禁补 PyYAML 依赖，检查器本身不自行装包）。下表是规则本身，不是建议。

| # | 规则 | 为什么 |
|---|------|--------|
| 1 | 结构上限：每个 workflow 的 job 数与内联 shell 单元数不得超过 `ci/baseline/workflow-budgets.txt` 的登记值，预算只许下调；内联单元含 `run: \|` 块与写了组合（`&&`、`;`、管道、`$(…)`）的单行 `run:` | 「薄化」要有可测量的上限，否则一次搬迁之后又会重新长回来；单行组合与块形态一样，判据只在云端存在 |
| 2 | 棘轮：内联单元数不得高于 `git HEAD` 中的同名文件 | 调低预算才算迁移；把逻辑抄回 YAML 会立即变红 |
| 3 | 内联预算为 0 的文件不得出现已被门禁收编的模式：宿主清理、`docker load`、摘要校验、QEMU 安装、串口 TAP 解析 | 同一段断言有两份实现，改一处必漏一处 |
| 4 | 不得在 YAML 里直接装包（`apt-get`、`pip install`、`npm install`），统一走 `ci/lib/` 或门禁自备 | 获取超时、重试、定点版本与硬超时只有一处实现，否则一次镜像不响应就烧光整步预算，编译结论还会取决于上游当天的状态 |
| 5 | 命名约定：文件名为 kebab-case 的 `<scope>[-<scope>…].yml`，且顶层 `name:` 与文件名主干逐字相同 | UI 显示名与文件路径只能有一处事实源，否则 Actions 列表、`gh workflow run` 与文档互相矛盾 |
| 6 | 门禁脚本只能调用它 `source` 过的库函数 | 未 `source` 的 `need_cmd` 只会变成 "command not found"，前置校验静默失效 |
| 7 | 顶层必须显式声明 `permissions:`，禁止 `write-all` 与 `*: write` | 未声明时令牌权限随仓库设置漂移，同一份 YAML 在不同仓库权限不同 |
| 8 | 每个 job 必须有 `timeout-minutes:` | 缺省 360 分钟等于没有上限；获取卡死会一路烧到配额尽头 |
| 9 | PR 触发的流水线必须声明 `concurrency:`，并取消进行中的旧轮 | 被取代的 run 的结论不描述当前树，留着只会占并发额度、并在排障时被误读 |
| 10 | `pull_request` 的 paths 必须是 `push` 的 paths 子集 | PR 独有的路径意味着该文件合并后不再被校验 |
| 11 | paths 只写 gitlink 目录（`kernel`），不写 `kernel/**` | 父仓 diff 里子模块只有目录一项，内部 glob 永不命中，是死判据 |
| 12 | 每个 `ci/ci.sh <gate>` 必须有同名 `ci/gates/<gate>.sh`，且该脚本自带 `# 用法:` 头 | 名字写错要到 checkout 与工具链预热之后才以 exit 2 暴露 |
| 13 | 每个 `runs-on:` 必须钉成 `<发行版>-<YY.MM>`（如 `ubuntu-24.04`；架构限定的 `ubuntu-24.04-arm` 同属钉版），不得用 `-latest` | 浮动标签会悄悄换掉编译器、shellcheck 与 Python 版本，门禁结论就取决于跑的那一天 |
| 14 | 文件名分两族：`*-verify` 必须由 `pull_request` 触发（阻断型门禁）；其余只能是 `image-build` / `nightly` / `release` / `payload-seed` | 读名字就知道违规会红，也读得出它何时跑 |
| 15 | 本节表格的规则号必须与脚本的规则号一一对应：漏登、多登、重号均判红 | 文档一旦能单独演化，读者就会按错版本执行，新增规则则无人知晓 |
| 16 | 每个 `uses:` 一律钉 40 位提交 SHA，并带 `# vN` 溯源注释（`./…` 与 `docker://` 豁免） | 浮动 tag 可被上游重新指向：代码在两次运行之间被换掉而日志无迹 |
| 17 | 每个 `runs-on:` 必须落在 `tools/nightly/manifest.yaml` 的 `runner.label`/`runner.labels` 登记集合内；`runs-on: ${{ matrix.runner }}` 时矩阵 `include` 的每个 `runner` 取值同样要已登记 | 运行器版本散在两处时，改 workflow 不会带出清单，只能等云端跑红后人工对齐 |
| 18 | 门禁、库、工具与 workflow 都禁止由名称形状推语义：不得以「标签以 `-latest` 结尾」判定托管，也不得写 `*-latest` 做比较、`case` 匹配或表达式判断 | 托管运行器的两种写法都表示托管，自托管标签任意命名；形状与语义之间没有蕴含关系，`run 40864072696` 就是这样误判 |
| 19 | 调用 `ci/ci.sh remote-sync` 必须显式给出 `--kind` | 门禁缺省查 `refs/heads/<ref>`，而 `github.ref_name` 已剥掉 `refs/` 前缀：标签派发时它去查不存在的同名分支，判负成「无此分支」（`run 42335415156` 整轮组装在第一步落空） |
| 20 | 每个 `ci/gates/*.sh` 必须有执行入口：workflow、`ci/lint.sh` 或其它门禁里的 `ci/ci.sh <gate>`／`bash .../ci/gates/<gate>.sh`，或在 `ci/baseline/gate-owners.tsv` 登记；同名 `ci/tests/test_<gate>.sh` 是回归夹具、不算执行入口；登记项必须指向真实门禁，且每行恰好三列 | 没有执行者的门禁只是文档：`alk-size`、`system-inventory`、`session-switch`、`closure-pool` 四个脚本没有自动调用方，判据再对也拦不住任何合入；若夹具也算调用方，第 20 条对每个有夹具的门禁恒真 |
| 21 | 每个 `ci/gates/*.sh` 必须有同名夹具 `ci/tests/test_<gate>.sh`（一负一正），或在 `ci/baseline/gate-fixtures.tsv` 登记豁免；登记项必须指向真实门禁、类别取自 `static`/`daemon`/`host`/`build`，补上夹具后删除该行 | 只有正向一侧的门禁在真实树上常年为绿，判负路径从未被触发：判据写反、退出码漂移都看不出来，等同于没有判据 |
| 22 | 第 3 节每个流水线登记的作业名必须与对应 YAML 的 `jobs:` 键逐项一致（含顺序）；漏登记、多登记与改名都判红 | 第 3 节是排障时判断「失败该归到哪个作业」的第一读面：作业拆开或合并后表格不跟着改，读者会按一个不存在或已改名的作业去找日志，归属结论就指向了错的地方 |
| 23 | 跑「构建 cloudnative」门禁的作业，`ci/ci.sh submodules --read` 必须含 `kernel`；哪些门禁构建 cloudnative 由 `ci/gates/*.sh` 的 `airy_build_test … cloudnative` 现场取，不按名字点名单 | cloudnative 一次配置整棵树，`agentctl` 读 `kernel/include/uapi/linux/airymax/ipc.h`：读点少了 `kernel`，作业要到 CMake configure 才以「找不到 [SC] 契约头」终止，结论指向构建系统而不是 YAML |
| 24 | 每个 workflow 的矩阵展开实例数不得超过 `ci/baseline/workflow-budgets.txt` 第四列，且 `strategy.matrix` 必须是静态列表（`${{ fromJSON(...) }}` 判红）；实例按 `include`/`exclude` 的合并语义精确展开 | job 数只数「写了几条作业」，一条 24 格矩阵照样只算一个；排队长度与失败面由实例数决定，动态矩阵连评审都看不出一轮会排多少格 |
| 25 | 表达式只产出值，不产出参数 token：禁止 `format('--opt {0}', inputs.x)` 与 `A && '' \|\| B`；字符串输入须整值传入（`env:` 或加引号的表达式），布尔输入才允许决定一个文字旗标在不在 | 前者把可能含空格的字符串拼成未加引号的选项，shell 会按空格拆参数；后者在 A 为真时仍取 B（空串为假值），「某种模式下少传一项」会固定成相反的一侧，而日志看不出异常 |
| 26 | 作业级 `if:` 只能引用 `github` / `needs` / `vars` / `inputs` 四个上下文；要按矩阵格取舍须把同一条件下移到该作业的每个 step（step 级 `if` 允许 `matrix`） | 可用性表对作业级 `if` 只登记这四个上下文，写别的会让整条 workflow 在解析期判非法：每次 push 产生一条 0 作业、结论为失败的运行，运行名退化成文件路径，日志无处可取（`payload-seed` 的定时预热长期因此从未起跑） |
| 27 | 调用仓内脚本（`ci/`、`distro/`、`system/`、`kernel/` 等顶层目录下的路径）的步骤必须排在 `actions/checkout` 之后；注释行不参与判定 | checkout 之前工作区是空目录，这类调用只会 exit 127：失败信息指向「文件不存在」，根因却是步骤顺序，一轮镜像装配在第一步落空、后续各腿因拿不到产物连带失败。仓外工具（`git`/`curl`/`python3`）不受限 |
| 28 | 声明了 `paths` 的 workflow，只要步骤调用 `ci/ci.sh`，触发面就必须同时覆盖 `ci/ci.sh` 与 `ci/lib/`；宽泛写法 `ci/**`/`ci/*` 视为已覆盖，无 `paths` 的不受限 | 分发器与共享库是全体门禁的共同入口：分发器改动若只触发少数流水线，其余门禁会在「分发器已变但流水线未起」的窗口里静默失效 |
| 29 | 作业读点与触发 paths 必须覆盖所调门禁实际读取的子模块：读点来自 `ci/baseline/gate-reads.tsv`，按门禁调用闭包展开并计入 `c-verify --module`；作业须用 `submodules: recursive`、`ci/ci.sh submodules --assemble` 或 `--read <集合>`（裸调用默认 `distro system`）覆盖并集，且每个带 paths 的触发器须列出这些子模块目录 | 门禁对子模块的读取是构建成功的前提，读点少一项要等到缺头文件才失败；paths 少一项则子模块改动根本不触发判据，门禁对真实改动失明 |

新增或改名一个流水线需要三处同步：文件、`name:`、`ci/baseline/workflow-budgets.txt`。
`./ci/lint.sh` 在任一处漂移时直接判红。

规则 13–20、23、25–29 的负向回归在 `ci/tests/unit/test_check_workflows.sh`：它在一棵最小假树上
逐条破坏并断言判据字符串，因此真实树常年为绿也不会掩盖规则失效。

## 5. 流水线治理：先记账，再提速

提速只允许在「不减少覆盖面」的方向上做。判断「哪里值得动」不看感觉，看
近 100 次运行的完成轮次、成功率与分步耗时（2026-11-06 取数）：

| 流水线 | 完成轮次 | 成功 | 中位耗时 | 最长 |
|--------|---------:|-----:|---------:|-----:|
| `os-chk-verify` | 35 | 21 | 5.4 min | 7.2 min |
| `mgmt-verify` | 33 | 30 | 3.4 min | 4.6 min |
| `image-build` | 19 | 2 | 50.6 min | 119.8 min |
| `release` | 4 | 0 | 4.5 min | 56.0 min |
| `kernel-verify` | 2 | 1 | 122.9 min | 122.9 min |
| `airy-verify` | 2 | 1 | 41.4 min | 41.4 min |

三件事从这张表直接读出来：

1. **阻断型门禁已经是便宜的**。PR 上的三条（`os-chk`、`mgmt`、`ssot`）都在
   六分钟内给结论，失败只花几分钟。它们继续按覆盖面上限扩张没有代价问题。
2. **`image-build` 是唯一的贵且命中率低的流水线**：19 轮里 17 轮失败，按中位
   50.6 min 折算约 14 小时运行器时间。其中两次是 ISO 已经组装完成（77 min）
   之后才在装机段失败（105.7 min / 83.2 min 整轮），组装成本白付。
3. **`release` 的失败都很便宜**（中位 4.5 min），说明「最便宜的判定放最前」
   这条纪律在起作用：标签同源、GPG 自检、静态门禁都在内核四腿之前。

成功一轮 `image-build`（run 42162907596，108.5 min）的成本结构：

| 段 | 耗时 | 占整轮 |
|----|-----:|-------:|
| `Build desktop ISO in container` | 77.0 min | 71% |
| 其中内核构建（`kern=`） | 73.4 min | 68% |
| 其中 ISO 组装（`iso=`） | 2.6 min | 2% |
| 装机冷启动三腿（UEFI/USB、BIOS/CD、UEFI/CD） | 22.4 min | 21% |
| 检出、子模块、静态门禁、上传 | 约 9 min | 8% |

结论：**`image-build` 的时间几乎全花在「自己再编一次内核」上**。因此处置顺序
按收益排，而不是按「看起来最酷」排：

| 优先级 | 处置 | 收益 | 状态 |
|--------|------|------|------|
| L1 | 派发时带 `release_tag`，让 ISO 复用已签名的发行内核包 | 每轮省 73 min | 已实现（`Fetch release kernel RPMs`），靠派发纪律兑现 |
| L2 | 以内容键缓存已组装的 ISO，重跑只做装机验收 | 每次重试省 80 min | 待实施（键须含内核包摘要与 distro gitlink） |
| L3 | 四架构内核腿引入 ccache | 每腿省 40–60% | 待验证（键须含编译器版本、配置摘要与源码提交，键错则结论作废） |
| L4 | 装机三腿并行 | 不采用 | 否决：作业数按 `ci/baseline/workflow-budgets.txt` 记账，单 job 内并行只是把三条腿的墙钟时间藏进一个作业，失败归因反而更难 |

L2/L3 都不改判据，只改「同一份物料要付几次成本」。任何一条上线前必须能在
本地用同一门禁对缓存产物复跑，否则只是把不确定性搬进了流水线。

## 5.1 已在执行的四条纪律

1. **工具链预热自证**：`image-build` 的 `assemble` 先用一次 dnf 预热把 1200
   余个包落进缓存树，并在离线状态自证可解析，之后每次组装只做增量。缓存键
   绑定预热自证的结果，而不是绑定 YAML 的文本——绑定文本时，改了无关的一行
   就会让整棵缓存失效，重新在线取包。
2. **缓存命中判据前置**：预热门禁在进入 ISO 组装前判定缓存是否可用，未命中
   时才在线补齐，避免「先跑十分钟再失败」。
3. **并发取消与显式超时**：同一 PR 的旧轮被取消，每个作业都有上限，挂住的
   作业不会占着运行器直到队列放弃。
4. **不重建已签名的字节**：ISO 载荷的内核包只能来自发行资产。ISO 自己再编
   一次，同名包哈希就与发行 `.sha256sum` 分叉，介质无法用发行校验和核验。

## 5.2 治理中踩过的坑（按代价排序）

| 坑 | 症状 | 现在的判据 |
|----|------|------------|
| 判据写在 YAML 里 | 78 段内联 shell，改一处要在多个文件同步，本地无法复跑 | 规则 1–3 的棘轮：内联块只许减，不许加回 |
| 昂贵步骤在前 | 私钥口令错也要先跑满内核四腿（210 min）才暴露 | `release-sign probe` 在任何长步骤之前做真实签名自检 |
| 缓存保存挂作业成功态 | 超时/取消时缓存永不落盘，下一轮从零下载，越慢越容易被取消 | `image-build` 用显式 cache/save，不依赖作业结果 |
| 缓存键绑 YAML 文本 | 改一行无关注释就让整棵缓存失效，重新在线取包 | 键绑内容摘要（介质 sha256、工具链清单 hash） |
| 封顶按猜测定 | 150 min 恰好卡在末腿，连同已完成的三个架构一起丢弃 | 封顶按实测分布定：内核步 210 min，作业 300 min |
| 由名称形状推语义 | `run 40864072696` 把自托管标签误判为托管 | 规则 18：禁止用 `*-latest` 形状做判定 |
| 派发时不传 `release_tag` | ISO 每轮自编内核 73 min，产物还与发行包不同源 | 发布介质一律带 `release_tag` 派发 |

## 5.3 工具链门禁的时限

工具链门禁本身也有时限：每条外部命令进入固定的时限数组，单条命令不可无限
等待。这条约束来自一次真实的自锁——缓存键依赖门的结论、门的结论又依赖缓存
命中，两边互等，流水线只能在超时后失败。

## 5.4 逐条治理的口径

每个 workflow 的「判据在哪、固定成本多大、靠什么缓存、失败最先发生在哪」
必须能一句话说清；说不清的那一条就是下一轮治理对象。当前口径：

| 文件 | 判据所在 | 固定成本 | 缓存 |
|------|----------|----------|------|
| `image-build.yml` | `ci/gates/image-*.sh`、`ci/gates/tap-*.sh` | 组装 77 min（内核占 73 min）+ 装机 22 min | 介质、dnf 工具链、闭包池三层 |
| `release.yml` | `ci/gates/release-*.sh` | 内核四腿约 210 min | 无（ccache 待验证） |
| `kernel-verify.yml` | `ci/gates/kernel-*.sh` | 24 格矩阵（28 格时代冷缓存实测 123 min） | 无 |
| `airy-verify.yml` | `ci/gates/kernel-airy.sh`、`ci/gates/kernel-build.sh` | 四架构 `airy_defconfig` 约 41 min | 无 |
| `os-chk-verify.yml` | `ci/gates/lint.sh`（含 QG-01/QG-02 度量棘轮）与各 OS-CHK 门禁、pytest | 约 5 min | apt/pip 由 setup 动作自管 |
| `nightly.yml` | `tools/nightly/nightly.py --check`、`ci/gates/nightly-helpers.sh` | 全量套件，单 job 上限 360 min | 无 |
| `ops-verify.yml` | `ci/gates/alert-d.sh`、`ci/gates/incident.sh`、`ci/gates/backup.sh` | 三条各自数秒级（进程内对跑，无外部依赖） | 无 |
| `agent-verify.yml` | `ci/gates/agent-ops.sh`、`ci/gates/memory-ops.sh` | 两条各自数秒级（进程内对跑，临时目录即数据根） | 无 |
| `station-verify.yml` | `ci/gates/station-ops.sh` | 单条数秒级（进程内对跑，临时目录即数据根） | 无 |
| `security-verify.yml` | `ci/gates/landlock-sandbox.sh`、`ci/gates/ipc-reconcile.sh` | 两条各自数秒级（出树编译 + ctest，临时构建目录） | 无 |
| `payload-seed.yml` | `ci/gates/payload-seed.sh`（`probe` / `warm`） | 只搬缓存池字节，不下载；层已存在时为零 | actions 缓存（闭包池） |
| `mgmt-verify.yml`、`ssot-verify.yml` | `ci/gates/repo-*.sh`、`tools/governance/validate-ssot.py` | 约 3 min | 无 |
| `tui-verify.yml` | `ci/gates/tui-check.sh`、`ci/gates/rust-vendor.sh`、`ci/gates/lang-lock.sh` | 一次子模块检出 + 六个 crate 的编译，无注册表访问 | 无（vendor 离线源代替包缓存） |

## 5.5 变更纪律

- **发布窗口内不改 `release.yml`**：一轮 release 在跑时改它，等于让「这次发布
  用的判据」与「下次重试用的判据」不同；重试必须能在同一棵树上复现。
- **先量后改**：任何提速改动都要附上改前/改后的分步耗时，而不是只报整轮。
- **不以牺牲覆盖面换时间**：`--no-tests` 只在「同一提交的 push 门禁已全量跑过」
  时使用，且理由写在该步的注释里。

## 5.6 每个版本的发布推进顺序

发布链上有三条判据互相等待：

- `publish-release` 建页之前要 `channel-fetch` 取到本架构的通道清单；
- 清单只由 `image-build` 在 `release_tag` 非空时产出（x86_64 为
  `channel.json`，其余架构为 `channel-<arch>.json`）；
- 而该模式下 `release-rpms` 又要从发布页取内核包与发行校验和。

任何版本在发布页建起来之前都存在这个环：页面由发布轮创建，而发布轮需要的
通道清单只能由装配轮产出。解法不是放宽判据，而是把「内核包从哪来」与
「发布页何时建」解耦。每个版本都按下面三段推进：

1. **构建并留存制品。** `release.yml` 由 tag 推送触发。`ten-gates` 先在
   那棵树上复跑九门全集并归档逐门日志，`build-and-sign` 在这道前置之后
   成功并上传 `release-artifacts-<ver>`；`publish-release` 在该轮不运行
   （门禁条件为 `workflow_dispatch` 且给出 `publish_run`），整轮结论就是
   「制品就绪」，不留一笔预期失败。记下该 run 的 id（九门证据随该 run 的
   `release-gate-set-evidence` 制品留存）。
2. **出 ISO 与通道清单。** `workflow_dispatch image-build`：`ref` 指该 tag，
   `release_tag=v<ver>`，`rpms_run=<第 1 步 run id>`，`replace` 按 ghcr 是否
   已有同 tag 产物决定。内核包改从制品取（`release-rpms --run-id`），accept
   段产出本架构的通道清单（x86_64 为 `channel.json`，aarch64 为
   `channel-aarch64.json`）并随 `airymaxos-acceptance-<arch>[-<leg>]` 上传
   （矩阵项各自命名，同名上传会在合并阶段 409），位置在制品根：`channel-fetch`
   以 `--artifact` 为名字基，同名优先、其后逐个试带后缀的件，但只认「制品根
   /<清单名>」，放进子目录等于取不到。每条架构只有一个实例发布（矩阵项
   `publish=yes`），aarch64 由 usb 实例承担，cdrom 实例只收装机证据。
   `acceptance` 必须保持 `false`：验收剖面是自动登录的 B 轮字节，既不产
   通道清单，也不允许占用发行 tag（`iso-publish` 与清单生成都带
   `!inputs.acceptance`）。装机的 BIOS/UEFI 冷启动断言在两条剖面里都会跑，
   区别只在会话内冒烟的期望标记。此刻发布页尚未建（建页在第 3 步），
   `channel-publish` 对「页面不存在」按无操作放行——清单已随制品上传，
   由第 3 步的 `channel-fetch` 取用（它读的是成功轮的制品，不是页面资产）；
   判成失败会让引导链在第 2 步断掉。若 tag 树早于这条放行规则（旧门禁对
   缺页退 3），先用接口为该 tag 建页外壳并停在 held：装配轮只要求「页面
   存在」，正文与资产在第 3 步整体换掉。
3. **只重放、不重编。** `workflow_dispatch release.yml`：`tag=v<ver>`，
   `publish_run=<第 1 步 run id>`。`ten-gates` 与 `build-and-sign` 跳过（重放
   不产新字节，判据已在第 1 步归档），`publish-release`
   从该 run 重放制品；此时 `channel-fetch` 能取到第 2 步的通道清单，建页
   完成。aarch64 取件带 `--optional`：更早的版本没有 aarch64 发行位，重放
   时缺这份清单不判负，取到却不可信仍失败。页面仍停在 held，等实机
   `AIRYMAX-SMOKE-PASS` 后由发布机 `release-stage promote` 推进 latest。

判据一条未减：内核包只构建一次，ISO 载荷与发行资产字节相同；重放不产生
任何新字节，签名、摘要与对账照旧全量校验。

同版本重建 ISO（`replace=true`）时多一条收口：发布页上的通道清单
必须跟着换。建页时上传的那一份只描述建页那一刻的字节，而装配轮可以在此
之后重出 ISO；页面指着旧摘要、线上 ISO 已是新字节，两侧各自都能自证，却
没有一处把它们对起来（0.0.4 收尾期的实际形态：页面是 build 19 / 内核
`0.0.4-7`，线上已是重建后的字节）。`Publish release channel manifest`
（`./ci/ci.sh channel-publish --name <清单名>`）在清单生成后执行：写前用
客户端解析器复验版本同源，同名旧件先删后传（Release 不接受同名覆盖），
写后按资产 id 取回逐字节比对。写权限只给 `accept` job，`assemble` 保持只读。

## 5.7 粒度、作业数与模块归属

判据是「流水线跟随可交付制品与独立验证轴」，不是「一个子仓一条流水线」。
9 个子仓各建一条，会把检出、子模块与工具链预热的固定成本重复九遍，而并发
额度按账号共享——九条短流水线更容易互相挤占，排障还要在九份日志里拼一个
结论。

**作业数**：GitHub 的单 workflow 256 个作业、单作业 6 小时是上限，不是目标。
工程通行区间是每条 3–8 个作业：少于 3 个说明判据没有分层，一处红要等全部
步骤跑完；多于 8–10 个则固定成本超过判据本身的耗时，部分失败的组合数随之
上升。本仓流水线当前为 1–4 个作业，新增或拆分后的上限是 5，登记在
`ci/baseline/workflow-budgets.txt` 且只许下调。

同一门禁可以出现在多条流水线的不同子集里：`gate-set` 全集在
`gate-set-verify`，`image-build` 组装前取 QG-02/05/06/07/10，
`os-chk-verify` 的静态面取 QG-07/10。子集差异来自触发时机与所需前置产物，
判据实现仍只有 `ci/gates/gate-set.sh` 一处；新增调用方只改 `--only`，不改判据。

| 模块 | 归属 | 依据 |
|------|------|------|
| kernel | `kernel-verify`、`airy-verify`、`os-chk-verify` | 上游基线与自研目录分开审：前者查整棵内核树，后者只查 `security/airy` 等自研代码 |
| system | `c-verify`、`ops-verify`、`agent-verify`、`station-verify`、`tui-verify`、`tui-input-verify` | 六条验证轴互不替代：C 构建面、运维三入口的契约与端到端、Agent 与记忆数据面的契约与端到端、工作站八面板采集与权限审计、帧预算与跨架构、输入契约；合并会让改一行注释也排队等完整集成 |
| distro | `os-chk-verify`、`image-build`、`payload-seed` | 静态规则随 PR，镜像组装属发行前，载荷预热按周期，三者触发时机不同 |
| services、cloudnative | `c-verify`（各 1 个作业）、`cloudnative-verify`（4 个作业） | 构建面同属 `c-verify`，作业分开保证失败结论互不掩盖；cloudnative 另有 CRD、shim、CNI、超节点四条运行期契约轴，各自独立成作业，与构建面互不替代 |
| sdk | `sdk-verify`（一语言一作业） | 生成一致不代表能编译，四个编译器视角互不替代 |
| security | `security-verify`（`landlock`、`ipc` 2 个作业） | security 子仓已转成交付物：配方引用 `security/landlock` 与 `security/ipc` 源码束并被载荷安装，按「何时才拆新流水线」第 1 条补作业；`landlock` 判据是策略解析、出树构建与打包接线，`ipc` 判据是控制面差异检测、修复与超时降级，两者互不依赖故分列；内核 LSM 面仍由 `kernel-verify`／`airy-verify` 覆盖 |
| cognition | `cognition-verify`（`thinkdual`、`cogflow` 2 个作业） | cognition 子仓已转成交付物：配方引用 `cognition/thinkdual` 与 `cognition/cogflow` 源码束并被载荷安装，按同一条判据补作业；两条判据分别守在模式判定与数据流两轴，互不依赖 |
| memory | 无独立流水线 | memory 仍是外部模块原型树，产品配方无引用、载荷不安装（`distro/` 内零引用）；产品路线的内建实现在 `kernel/security/airy/` 与 `kernel/kernel/syscalls/airy_clt.c`，由 `kernel-verify`／`airy-verify` 覆盖。原型树转成交付物时按本节「何时才拆新流水线」补作业 |
| tests-linux | `c-verify`（1 个作业） | 出树构建与 CTest 并入同一 C 构建面，避免重复预热工具链；叶仓自身 CI 仍承担其单元测试 |
| tools、ci | 无独立流水线 | `os-chk-verify` 的一次依赖安装与一次 pytest 已覆盖，拆开只会让一次工具改动排队多轮 |
| docs | `mgmt-verify`、`ssot-verify` | 文档完整性与 SSoT 交叉引用是两件事，但都廉价，各一条流水线已足够 |

**何时才拆新流水线**——三条同时满足才拆，缺一条就用作业或条件触发解决：

1. 有独立的可交付制品或独立的验证轴，而不只是「目录不同」；
2. 触发时机不同（PR／定时／tag／派发），合在一起会让无关改动排队；
3. 拆分后每条仍不超过 5 个作业，且固定成本占比可接受。

只满足第 1 条 → 加作业，不拆文件；只满足第 2 条 → 用 paths／cron 分担，
文件仍可共用。**不采纳的拆法**：9 子仓各一条（固定成本乘九、并发互挤）；
`image-build` 装机三腿拆三个作业（§5 的 L4 否决——单 job 内并行不改变墙钟，
只是把失败归因藏进一个作业）。

memory 不设流水线的完整证据链见
`docs/docs-linux/70-build-system/03-ci-cd-pipeline.md` §2.6；security 与
cognition 已因交付物化改列各自的流水线，cloudnative 在 `c-verify` 之外
另有四条运行期契约轴。本表只登记结论，避免同一份证据在两处维护。

两条 0.0.5 的接线变化：`tui-frame`（QG-08 帧预算）并入 `tui-verify` 的
`build` 作业，不再是无执行者的孤儿门禁；`quality-metrics` 的
`--check` / `--update` 政策只由 `ci/gates/quality-metrics.sh` 一处实现，
`ci/lint.sh` 也经它转调，避免两个入口对「基线只减不增」给出不同结论。

## 6. 本地复跑

每个门禁都是普通脚本，因此同一套断言可以在本地对遗留的构建目录执行：

```bash
./ci/ci.sh --list                       # 列出全部门禁及其用法
./ci/ci.sh image-verify --out <dir>     # 复核已有 image-build 产物
ACCEPTANCE=true ./ci/ci.sh tap-extract --dir <dir>
./ci/lint.sh                            # 工作流规则 + 门禁 + distro 子仓静态门禁
./ci/lint.sh --no-distro                # 同上，跳过 distro 单测（快速迭代）
python3 tools/governance/validate-ssot.py . ssot-registry.yaml
```

`ci/lint.sh` 在找不到 shellcheck 时只告警跳过，而 runner 上有——于是
「本地全绿、CI 全红」会以纯静态问题的形式反复出现（SC2034 连续两次）。
本地补齐静态工具，让两侧判据一致：

```bash
pipx install shellcheck-py   # 或 pip install --user shellcheck-py
export PATH="$HOME/.local/bin:$PATH"
PATH="$HOME/.local/bin:$PATH" ./ci/lint.sh
```

## 7. 排查

- 查某次运行的作业与步骤：
  `gh run view <run-id> --log`，或按 `run_id` 调 GitHub API 的
  `actions/runs/<id>/jobs`。
- `image-build` 的产物在 `out/desktop/iso/*.iso` 与同名 `.sha256`，以产物形式
  上传；`accept` 的 TAP 与串口日志同样以产物形式保留，用于归因「装上了但没
  进桌面」与「没装上」这两类不同故障。
- 父仓的 `kernel`、`system`、`distro` 等以 gitlink 固定 SHA。CI 检出的是该
  SHA 的内容，因此未推到远端的本地提交会让 checkout 失败（远端报
  `upload-pack: not our ref`），这不是权限问题，是对象不在远端。
- 叶仓要推到 CI 实际读取的那个远端。`.gitmodules` 用相对地址，流水线在
  GitHub 上解析为 GitHub 镜像；只推到另一个远端时，父仓 gitlink 指向的提交
  在镜像上不存在，checkout 在拉子模块这一步就红（`tui-verify`、`kernel-verify`、
  `mgmt-verify`、`os-chk-verify` 同源失败即此故）。叶仓的 `origin` 配两个
  `pushurl`（两个远端各一），`git push origin <branch>` 一次推齐，不靠记忆。

按流水线对照「最先红在哪、本地怎么复跑」：

| 流水线 | 典型失败点 | 本地复跑 |
|--------|------------|----------|
| `os-chk-verify` | `lint` 在度量棘轮、workflow 规则或 distro 静态门禁处判红；工具链 pytest 失败 | `./ci/lint.sh`、`./ci/ci.sh python-verify --kind oschk` |
| `kernel-verify` | 某一格配置构建失败、`W=2` 出现告警、checkpatch/sparse 报出问题 | `./ci/ci.sh kernel-build --config <cfg> --arch <arch> --compiler gcc`、`./ci/ci.sh kernel-analyze --kind sparse` |
| `airy-verify` | Airymax CONFIG 缺失、BTF 未内嵌、`security/airy` 与其他子树符号冲突 | `./ci/ci.sh kernel-airy --kind assert --arch <arch>` |
| `c-verify` | 某模块出树构建告警、`agentctl` 的 A-IPC magic 与 `[SC] ipc.h` 不一致、CTest 用例失败 | `./ci/gates/c-verify.sh --module <cloudnative\|services\|system\|tests-linux>` |
| `image-build` | 组装段看 `kern=` / `iso=` 分段行；装机段看 TAP 里第一条 `not ok`；清单回写看 `channel-publish` 的复验/读回 | `./ci/ci.sh image-verify --out <dir>`、`ACCEPTANCE=true ./ci/ci.sh tap-extract --dir <dir>`、`./ci/ci.sh channel-publish --tag <tag> --repo <owner/name> --dir <dir> --dry-run` |
| `release` | `release-sign probe` 的私钥自检；`channel-fetch` 取不到 `channel.json` | `./ci/ci.sh release-sign probe`、`./ci/ci.sh channel-fetch --tag <tag> --repo <owner/name> --dir <dir>` |
| `nightly` | helper 未落地或清单契约漂移 | `python3 tools/nightly/nightly.py --check`、`./ci/ci.sh nightly-helpers <helper>` |
| `obs-verify` | 探针挂载点不成对、上下文成员与 tracepoint 结构不一致、出树编译超出体积或丢 `.BTF` | `./ci/ci.sh ebpf-probe`、`./ci/ci.sh perf-hooks`、`./ci/ci.sh token-obs`、`./ci/ci.sh mem-obs` |
| `ops-verify` | 告警规则/限额校验、事件台账状态机拒绝边、备份深核验或保留期判据 | `./ci/ci.sh alert-d`、`./ci/ci.sh incident`、`./ci/ci.sh backup` |
| `agent-verify` | 状态机非法迁移、健康分要素缺失、块索引不一致、碎片整理未回收、擦除审计缺失或 crypto 被伪报成功 | `./ci/ci.sh agent-ops`、`./ci/ci.sh memory-ops` |
| `station-verify` | 面板读数与 fixture 不符、缺源未报 unavailable、权限排序失效、admin 未要求 `--yes`、拒绝未留审计、Web/远程被静默接受、帧行数或宽度越界 | `./ci/ci.sh station-ops` |
| `security-verify` | 策略解析拒绝边失效、`handled` 裁剪后规则为空、出树构建告警、ctest 失败、`status`/`check` 输出漂移，Ring/Capability 差异或修复动作错序、消息 TTL 边界失效、超时未降级，或 spec 未接线 | `./ci/ci.sh landlock-sandbox`、`./ci/ci.sh ipc-reconcile` |
| `payload-seed` | 逐架构 `tag_<arch>=` 为空（上游不可达）或该架构不在 `missing_archs` 里（层已存在），两者都不该让流水线红 | `./ci/ci.sh payload-seed probe --arch <arch> [--arch <arch>]` |

## 8. 许可

双许可 **AGPL v3 + Apache 2.0**（SPDX：`AGPL-3.0-or-later OR Apache-2.0`）。
详见仓库根目录的 [LICENSE](../../LICENSE) 与 [NOTICE](../../NOTICE)。

Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.
