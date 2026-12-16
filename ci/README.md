Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

# `ci/` — 仓库级门禁层

> 本目录是 AirymaxOS 全部可执行判据的所在。流水线只负责检出、调用
> `ci/ci.sh <gate>` 与上传产物；判据本体、共享实现、回归夹具都在这里，
> 因此同一条命令在开发机与 runner 上行为一致。

---

## 1. 分层与归属

一条判据落进哪个目录，不由文件大小决定，由「谁消费它」决定：

| 位置 | 放什么 | 不放什么 |
|------|--------|----------|
| `ci.sh` / `lint.sh` | 唯一的两个入口：门禁分发与 CI 层自检 | 任何第三条根级脚本 |
| `gates/` | 一个文件一条判据，自带用法与退出码声明 | 被多个门禁共享的实现 |
| `suites/` | 各子模块（`kernel` 除外）的 CI 套件集中区，每模块一目录（见 §2.2） | 跨模块门禁与共享库 |
| `lib/` | 跨门禁共享实现：宿主准备、apt、日志、计时、Python 解析器 | 只被一个门禁使用的逻辑 |
| `checks/` | Python 检查器本体（度量、桩扫描、死代码、文档链接、工作流规则等） | 会被流水线直接调用的脚本 |
| `baseline/` | 棘轮基线：度量、workflow 预算、构建分段 | 任何可执行脚本 |
| `tests/` | 门禁自身的回归夹具（正向 + 负向） | 产品测试 |
| `tools/` | 门禁私有的取证工具（回归器、字段采集器） | 对外命令面 |
| `container/` | 基础镜像的 Containerfile 与包清单 | 镜像构建脚本 |
| `policy/` | 门禁判定所读的策略数据（白名单、范围表），数据与判据分离 | 可执行逻辑 |

两处最容易放错：

- `ci/tools/` 不是仓根 `tools/`。前者是被某条门禁调用的取证工具，后者是
  跨子模块的命令面（唯一入口 `tools/airy`）。前者不引用命令面；反向只有
  一处：`tools/os-chk/gates.yaml` 调用路径冻结的 `wx-table-gen.py`（§4）。

`gates/` 必须平铺：`ci.sh` 以 `gates/*.sh` 取门禁名，`checks/check_workflows.py`
以 `tests/test_<门禁>.sh` 找回归夹具，`baseline/gate-owners.tsv` 以同一字符串
登记归属。三处以文件名为唯一键，任何子目录都会让三者同时失配。共享实现一律
落 `lib/`；Q-04 施工图纸预留的 `gates/lib/` 在引入分级发现规则之前不建立。
- 三态（0／1／3）与 `CI_EINVAL`（5）的取值是 §4 的全局约定；单个门禁用到的
  常量与辅助函数留在该门禁文件里，不另建子目录存放只被一处使用的声明。

`ci/` 根只有 `ci.sh`、`lint.sh` 与本文件三项。散落的临时脚本一律判红：
判据没有归属，下一轮就会有人照着旧副本改。

## 2. 目录内容

```text
ci/
├── README.md            # 本文件：归属与规则
├── ci.sh                # 门禁分发器（--list 读取各门的「用法:」头）
├── lint.sh              # CI 层自检（22 项，见文件头）
├── gates/               # 一个文件一条判据，平铺，门禁 ID ≡ 文件名去 .sh
├── suites/              # 子模块 CI 套件集中区（见 §2.2）
├── checks/              # Python 检查器
├── lib/                 # 共享实现（shell + python）
├── baseline/            # 棘轮基线与门禁归属登记
├── tests/               # 回归夹具：门禁同名夹具在根级，非门禁判据在 unit/，共享桩在 lib/
├── tools/               # 门禁私有取证工具（见 §2.1，四件，各有唯一消费方）
├── policy/              # 判定数据：策略表与范围表，由门禁只读消费
└── container/           # 基础镜像定义与包清单
```

### 2.1 `ci/tools/` 取证工具清单

`ci/tools/` 只放「被某条门禁调用、且产物是证据而不是判据本身」的取证工具，
外加随装机介质交付、在目标机上采集验收证据的运行时工具。四件各有明确消费方，
新增一件必须同时登记消费方，否则读者无从判断它为什么在这里：

| 工具 | 消费方 | 作用 |
|------|--------|------|
| `execstack_regress.py` | `gates/wx-policy.sh`、`tests/test_wx_policy.sh` | 复现 W^X 例外清单的栈执行取证 |
| `tui_field_collect.sh` | `tests/test_tui_field.sh`、`suites/distro/run-field.sh`、`suites/distro/run-image-ci.sh` | 目标机取证记录采集 |
| `tui_sys_audit.sh` | `tests/unit/test_tui_sys_audit.sh`、`suites/distro/run-field.sh`、`suites/distro/run-image-ci.sh` | TUI 直读面运行时取证（AC-A7） |
| `wx-table-gen.py` | `tools/os-chk/gates.yaml` | 例外清单到内核只读表的生成器（路径已冻结，见 §4） |

夜间线的六个 helper（`formal_verify.py`、`soak_runner.py`、`chaos_runner.py`、
`auto_bisect.py`、`create_revert_pr.py`、`ci_budget_check.py`）尚未落地，
`tools/nightly/manifest.yaml` 把它们登记为 `deferred` 并指向本目录；
`ci/gates/nightly-helpers.sh` 目前走存在性守卫跳过，落地时按登记路径放入即可。
路径候选写在这里的原因：它们是门禁驱动的取证工具，不属于 `tools/` 的命令面。

共享桩（假 oras 等）落 `tests/lib/`，它服务的是夹具而不是门禁，因此不进
`ci/tools/`。

### 2.2 `ci/suites/` 子模块 CI 套件

除 `kernel` 外的子模块 CI 资产全部集中在 `suites/<模块>/`，模块目录名与
子仓目录同名。跨模块判据、检查器、共享库与取证工具留在 `ci/` 上层，
模块专属的编排脚本、夹具与基线数据落本目录；子模块仓内不再保留
`.github/` 自动化目录，统一由主仓 `.github/workflows/` 调用。

| 套件 | 内容 |
|------|------|
| `suites/distro/` | 完整套件：`run-image-ci.sh`（镜像主门禁）、`run-lint.sh`（静态门禁）、`run-smoke.sh`、`run-field.sh`、`rt-accept.sh`、`fw-preflight.sh`、`par_tests.py`、`baseline/`、`fixtures/`、`kickstart/` |
| `suites/memory/`、`suites/security/`、`suites/cognition/`、`suites/services/`、`suites/cloudnative/`、`suites/tests-linux/` | `README.md`：模块 CI 归属、关联流水线与开发约定 |
| `suites/system/` | 当前无模块专属 CI 资产，由主仓门禁直接覆盖（暂未建目录） |

套件脚本按自身位置解析仓库根：`SUITE_DIR` 为套件目录，`CI_ROOT` 为
`ci/`，`REPO_ROOT` 为仓库根，`DISTRO_ROOT="${REPO_ROOT}/distro"`。
套件引用共享实现一律经 `CI_ROOT`（如 `tools/tui_field_collect.sh`、
`lib/log.sh`），子模块产品路径经 `DISTRO_ROOT`，不得反向写死仓库根。

门禁与流水线的对应关系以
[`.github/workflows/README.md`](../.github/workflows/README.md) 第 3 节为准；
本文件只定归属与命名，不复制那份清单——两份清单必然在某个提交后分叉。

## 3. 门禁分类

按「谁在什么时机消费」分三类，分类决定脚本写在哪里、失败是否阻断：

| 类别 | 例子 | 消费方 | 失败语义 |
|------|------|--------|----------|
| 阻断型 | `kernel-*`、`tui-*`、`mgmt-*`、`lint`、`no-stub`、`wp-scope` | `*-verify` 流水线的 PR 触发 | 立刻判红，不进后续步骤 |
| 交付型 | `release-*`、`assemble`、`accept`、`iso-*`、`channel-*`、`attest` | `release`、`image-build` | 判红并保留分段日志，产物不上传 |
| 运维型 | `qemu-setup`、`rtc-probe`、`backlight`、`desktop-status`、`model-manifest` | 定时与派发流水线、操作员手工 | 判红或按显式「不适用」说明退出 |

族的语义由前缀承担：`kernel-` 是内核树判据，`release-` 是发布物料判据，
`tui-` 是 TUI 工作区与运行面判据，`build-`／`image-`／`iso-`／`payload-`
是镜像链路判据，`mgmt-` 是治理文件判据。前缀相同的脚本必须能一起读，
否则前缀就只是命名噪声。

## 4. 命名与编写约定

| 对象 | 约定 | 例 |
|------|------|----|
| 门禁 | kebab-case，读作「对象-动作」；一词一义 | `kernel-kunit.sh`、`wp-scope.sh` |
| 检查器 | snake_case `.py`，模块名即判据名 | `quality_metrics.py` |
| 共享实现 | snake_case，按域命名，不做动作前缀 | `host.sh`、`model_assets.sh`、`rs_src.py` |
| 取证工具 | snake_case，名字说明被取证的产物 | `tui_field_collect.sh`、`execstack_regress.py` |
| 回归夹具 | `test_<门禁>.sh`，与门禁同名同序（`_`↔`-`） | `test_wp_scope.sh` |
| 非门禁夹具 | `tests/unit/test_<对象>.sh`，对象是检查器或库而非门禁 | `test_header_lint.sh` |
| 基线 | 固定三名，由 `--update` 写入 | `quality-baseline.json` |
| 子模块套件 | `suites/<模块>/`，模块名全小写、与子仓目录同名 | `suites/distro/run-image-ci.sh` |

分隔符只有两套：`gates/` 用 kebab——门禁 ID 就是 `ci.sh <gate>` 的命令名，
文件名与命令行必须逐字一致；其余目录一律 snake_case，因为它们是模块，不是
命令面。`checks/` 里混一个 kebab 文件名，读者就要先猜它是不是门禁；`lib/`
里混一个，`source` 的路径与函数名前缀就对不上号。

夹具的位置承担接线语义：根级 `test_<门禁>.sh` 是门禁的调用方之一，
`checks/check_workflows.py` 以非递归 glob 取它们，因此 `unit/` 下的夹具不会
被误认成某条门禁的执行者；`lint.sh` 用递归 `find` 发现并执行两者。判据针对
检查器或共享库而不是门禁时，落 `unit/`。

`gates/lint.sh` 与 `ci/lint.sh` 同名但不是重复：前者是门禁分发下的薄包装，
转调后者，使 `ci/ci.sh lint` 与 `./ci/lint.sh` 行为同一。

`ci/tools/wx-table-gen.py` 是唯一冻结的原名：它的路径写进了内核与 distro
两个子仓的生成物和清单注释，改名要三个仓库同时换指针，为一行注释牵动内核
树不划算。新增工具不得照此办理。

每条门禁的头部必须依次给出：用途、`# 用法:`（`ci/ci.sh --list` 直接读这一行）、
`# 退出码:`、依赖的前置产物。其中「退出码」段的存在、命令位字面 `exit N` 的取值、
`readonly EINVAL=` 的取值与 `bash -n` 语法由 `ci/gates/tri-state.sh` 审计；
缺少「用法:」不会判负，但 `--list` 会显示「（未登记用法）」——读者拿不到入口，
等价于这条判据不存在。

退出码只允许四种：`0` 通过、`1` 判负、`3` 不适用、`5` 参数或前置不满足。
「不适用」必须打印原因；「判不了」是 5，不是 3——把两者混同，跳过就不再可信。
参数错误一律用 `EINVAL`／`CI_EINVAL`（值恒为 5），不得自造取值。

门禁只允许调用它 `source` 过的库函数；这与 `ci/checks/check_workflows.py`
第 6 条同源。共享实现被两个以上门禁使用时才下沉到 `lib/`，只有一个消费者
时留在原地——提前抽层会让两处逻辑互相牵制。

## 5. 新增一条门禁的落位顺序

1. 先定消费方：属于哪一类、由哪条流水线在什么时机调用。没有消费方的判据
   不新增，先回到需求确认。
2. 写 `gates/<name>.sh`：四段头 + 单一判据 + 明确的退出码。逻辑超过一个
   判据就拆文件，不用开关参数合并。
3. 共享部分进 `lib/`；只有一个消费者的实现不抽层，留在该门禁文件里。三态与
   `CI_EINVAL` 的取值是 §4 的全局约定，新门禁照着写，不另立一套常量。
4. 在 `ci/tests/` 补同名回归夹具：至少一条负向（判据真的能判负）与一条正向。
   `./ci/lint.sh` 的第 7 项会跑它们，真实树常年为绿不会掩盖判据失效。判据
   读的是宿主现场、构建产物或运行中的服务时，夹具造不出坏输入，须在
   `baseline/gate-fixtures.tsv` 写明类别与原因；补上夹具后不删登记行，或
   新门禁既无夹具又无登记，第 21 条规则即判红。
5. 在流水线里只加一步 `ci/ci.sh <name>`；新增作业时同步
   `baseline/workflow-budgets.txt` 与 `.github/workflows/README.md`，
   任一处漂移 `check_workflows.py` 立即判红。新门禁或读取范围变化时同步
   `baseline/gate-reads.tsv`：第 29 条规则据此核对作业 checkout 读点与
   触发 paths，漏登读点、漏列子仓目录都判红。只能在特定现场手工执行的判据
   （需要真机、两轮构建产物、宿主镜像出口）没有调用方，必须在
   `baseline/gate-owners.tsv` 登记 `manual` 与现场依赖；不登记即按无调用方
   判红，登记项指向不存在的门禁同样判红。
6. 产出棘轮基线时，只允许 `--update` 显式改写，且基线数量只减不增；手改
   数字与删除判据等价。

## 6. 本地复跑

```bash
./ci/lint.sh                                   # CI 层全量自检
./ci/ci.sh --list                              # 可用门禁及其用法
python3 ci/checks/quality_metrics.py --check   # 度量棘轮
./ci/ci.sh workflows                           # 流水线薄化与命名规则
```

各门禁的具体参数由脚本头部的「用法:」行给出；`ci/ci.sh <gate> -h` 与直调
等价。宿主缺少依赖时门禁退 5 并说明缺什么，不用「跳过」冒充通过。

`ci/gates/gate-set.sh` 的归档目录默认落在源码树之外（`${TMPDIR}/airymax-gates`，
可用 `AIRYMAX_CI_OUT` 覆盖，`--out` 优先），门禁日志不进源码区。

## 7. 许可

双许可 **AGPL v3 + Apache 2.0**（SPDX：`AGPL-3.0-or-later OR Apache-2.0`）。
详见仓库根目录的 [LICENSE](../LICENSE) 与 [NOTICE](../NOTICE)。

Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.
