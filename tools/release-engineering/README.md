<!-- SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0 -->

# release-engineering — AirymaxOS release 工程工具集

Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

---

本目录承接 L-16 release 工程能力，当前包含三个工具与一份验收报告模板：

| 工具 | 职责 |
|------|------|
| [`merge_sbom.py`](#merge_sbompy--spdx-sbom-分片合并) | 把各子仓扫描出的 SPDX 2.3 SBOM 分片合并为单一 `agent-linux` 主体物料清单 |
| [`release_manifest.py`](#release_manifestpy--发布物料清单门禁与生成) | 以 `manifest.yaml` 为唯一事实源，校验「物料清单 ↔ release 流水线」双向一致，并生成校验和与 release notes |
| [`pick_image.py`](#pick_imagepy--安装镜像认领) | 按提交认领已被 `image-build` 验收的安装镜像，使发行物与验收过的镜像字节同一 |
| [`templates/acceptance-report-template.md`](templates/acceptance-report-template.md) | 验收报告模板（§1 准备 → §8 归档），占位符残留即视为未取证 |

三个工具都**只做真实计算**，不做任何占位跳过：冲突即失败，绝不静默丢弃或覆盖。

---

## merge_sbom.py — SPDX SBOM 分片合并

### 用途

release 流水线以 `syft` 为 kernel 与 7 个用户态子仓分别生成分片，本工具负责把
它们合并为符合
[06-sbom-generation.md](../../../docs/docs-linux/190-distribution/06-sbom-generation.md)
§2 的文档。工具**只做字段级真实合并**，不做任何占位跳过：同一去重键在两份分片中
内容不一致时判冲突并失败，绝不静默丢弃或覆盖，避免合并出「看似正常」的错误 SBOM。

权威依据：

| 内容 | 出处 |
|------|------|
| SPDX 2.3 文档必需字段（`spdxVersion` / `dataLicense` / `SPDXID` / `name` / `documentNamespace` / `creationInfo` / `packages` / `relationships`） | `docs/docs-linux/190-distribution/06-sbom-generation.md` §2.1.1 |
| 文档级固定取值（`SPDX-2.3` / `CC0-1.0` / `SPDXRef-DOCUMENT`） | 同上 §2.1.3 |
| 四类关系（`DESCRIBES` / `CONTAINS` / `DEPENDS_ON` / `GENERATED_FROM`） | 同上 §2.3.1 |
| 可重复构建（`created` 由 `SOURCE_DATE_EPOCH` 派生） | 同上 §8 |
| 12 项发布物料清单与 SBOM 交付 | `docs/docs-linux/120-development-process/09-release-process.md` §3 |

### 合并规则

| # | 规则 | 说明 |
|---|------|------|
| 1 | 文档级固定字段 | `spdxVersion` 必须为 `SPDX-2.3`、`dataLicense` 必须为 `CC0-1.0`；任一分片不符即失败 |
| 2 | `packages` / `files` | 按 `SPDXID` 去重；同 ID 内容不一致判冲突 |
| 3 | `relationships` | 按 `(spdxElementId, relationshipType, relatedSpdxElement)` 三元组去重 |
| 4 | `externalDocumentRefs` / `hasExtractedLicensingInfos` | 分别按 `externalDocumentId` / `licenseId` 去重 |
| 5 | `creationInfo.creators` | 取并集并追加本工具标识 |
| 6 | 输出确定性 | `sort_keys=True`；包/文件按 `SPDXID` 排序、关系按三元组排序；`created` 由 `SOURCE_DATE_EPOCH` 派生 |

### 使用方法

```bash
# 合并 kernel + 7 个用户态子仓的 SPDX 分片
python3 tools/release-engineering/merge_sbom.py \
  --name "agent-linux-v0.3.0" \
  --namespace "https://airymaxos.com/spdx/agent-linux-v0.3.0" \
  --output sbom-agent-linux-v0.3.0.spdx.json \
  sbom-kernel.spdx.json sbom-memory.spdx.json sbom-security.spdx.json \
  sbom-cognition.spdx.json sbom-services.spdx.json sbom-system.spdx.json \
  sbom-cloudnative.spdx.json sbom-tests-linux.spdx.json

# 可重复构建：由提交时间派生时间戳
SOURCE_DATE_EPOCH=$(git log -1 --pretty=%ct) \
  python3 tools/release-engineering/merge_sbom.py \
  --output sbom.spdx.json sbom-*.spdx.json
```

### 退出码

| 退出码 | 含义 |
|--------|------|
| `0` | 合并成功 |
| `1` | 内容冲突或 SPDX 语义非法（版本/许可不一致、同键内容冲突等） |
| `2` | 用法 / 解析错误（缺少输入、文件不可读、非 JSON、`SOURCE_DATE_EPOCH` 非法等） |

---

## release_manifest.py — 发布物料清单门禁与生成

### 用途

[`manifest.yaml`](manifest.yaml) 是 AirymaxOS 发布物料的**唯一事实源**（SSoT），
逐项登记每类物料的格式、签名方式、权威依据、交付方式、证据路径与（未启用时的）
延后目标。本工具以它为输入，提供四种能力：

1. **门禁（`--check`）**：校验 `manifest.yaml` schema，并做「物料清单 ↔
   [release.yml](../../.github/workflows/release.yml)」**双向一致性**检查——正向要求
   每条 active 物料的 `evidence` 必须被流水线真实声明；反向要求流水线声明的每个产物
   glob 都已在清单登记。任一侧缺漏即失败，杜绝「文档写了、流水线没产」或
   「流水线产了、清单没登记」的漂移。`diagnostics` 登记的归档件（门禁逐条日志与
   汇总表）另立一侧约束：必须被上传、不得进入发布附件、不得与物料重叠。
2. **校验和（`--checksums`）**：对指定文件流式计算 SHA-256，输出
   `<hash>  <filename>` 双空格格式（`sha256sum` 兼容）。
3. **release notes（`--notes`）**：渲染精简 Markdown（概述 / 说明 / 其他 三节，
   三节合计文字不超过 12 行）；「说明」「其他」两节的内容取自 `manifest.yaml`
   的 `notes` 段，每节至多 3 条。
4. **重放（`--replay ID`）**：按该物料 `produce` 登记的 argv 顺序执行生成命令，
   并在结束后逐条验证 `evidence` 确实有产物落地。清单若只记结果不记命令，
   产物就无法从清单复跑；`--check` 同时断言 `produce` 引用的门禁真实存在于
   `ci/gates/`、占位符限于 `${version}`/`${tag}`/`${repo}`，避免记录随流水线漂移。

工具**不做任何静默降级**：清单缺字段、流水线无产物、待校验文件缺失均以非零退出码
显式失败。

权威依据：

| 内容 | 出处 |
|------|------|
| 12 项发布物料清单（§3.1） | `docs/docs-linux/120-development-process/09-release-process.md` §3.1 |
| 源码 tarball 与校验和（§3.2） | 同上 §3.2 |
| RPM 包集合（§3.3） | 同上 §3.3 |
| SBOM 交付格式 | `docs/docs-linux/190-distribution/06-sbom-generation.md` §2 |
| release notes 三节（§3.7） | `docs/docs-linux/120-development-process/09-release-process.md` §3.7 |
| SDK tarball / OCI 镜像 / DNF 仓库发布流水线 | `docs/docs-linux/70-build-system/03-ci-cd-pipeline.md` |

### 清单结构

`manifest.yaml` 顶层四个键：`version`（清单 schema 版本）、`notes`（release
notes 披露段）、`materials`（物料列表）与 `diagnostics`（归档件列表）。`notes`
段两键均必填：

| 键 | 含义 |
|----|------|
| `summary` | 说明：本版更新了什么（至多 3 条，每条渲染为一行） |
| `remarks` | 其他：其他需要说明的事项（至多 3 条，每条渲染为一行） |

每条物料字段：

| 字段 | 含义 |
|------|------|
| `id` | 物料标识（唯一，`[a-z0-9-]+`） |
| `name` | 人类可读名称 |
| `format` | 交付格式（如 `RPM`、`SPDX 2.3 JSON`） |
| `signature` | 签名方案（如 `GPG`、`cosign`、`none`） |
| `authority` | 权威依据（文档路径 §小节） |
| `delivery` | `active`（已由流水线交付）/ `deferred`（尚未启用） |
| `evidence` | active 必填：流水线声明的产物 glob 列表 |
| `produce` | active 必填：生成命令 argv 列表的列表（按执行顺序；首两个 token 为 `ci/ci.sh <门禁>`；占位符限 `${version}`/`${tag}`/`${repo}`） |
| `defer_reason` / `defer_target` | deferred 必填：延后原因与计划承接的里程碑 |

`diagnostics` 段可选，逐条登记「流水线真实产出但不作为发行资产」的归档件：

| 字段 | 含义 |
|------|------|
| `glob` | 已规范化的产物 glob（不得含 `${{ … }}` 模板表达式或首尾空白） |
| `reason` | 登记理由：为何必须归档、为何不能作为发行资产 |

诊断件不参与签名清单与发布页；`--check` 断言其被 `upload-artifact` 上传、
不出现在 `action-gh-release` 的 `files`，且不与任何物料 `evidence` 重叠。

### 使用方法

```bash
# CI 精简门禁（PASS/FAIL 单行）
python3 tools/release-engineering/release_manifest.py --check

# 本地详细报表（默认模式，逐项列出物料与检查结果）
python3 tools/release-engineering/release_manifest.py

# 生成文件校验和
python3 tools/release-engineering/release_manifest.py --checksums \
  dist/rpm/x86_64/airymaxos-kernel-6.6.157-1.x86_64.rpm

# 生成 release notes（概述 / 说明 / 其他）
python3 tools/release-engineering/release_manifest.py --notes \
  --version 0.0.3

# 重放某条物料的生成命令：先 --dry-run 打印将执行的 argv，确认后再实跑
python3 tools/release-engineering/release_manifest.py --replay release-notes \
  --version 0.0.4 --dry-run
python3 tools/release-engineering/release_manifest.py --replay release-notes \
  --version 0.0.4
# 非 GitHub 环境下重放 update-channel：显式给出 tag 与 repo
python3 tools/release-engineering/release_manifest.py --replay update-channel \
  --version 0.0.4 --tag v0.0.4 --repo openairymax/agent-linux

# 指定非默认清单
python3 tools/release-engineering/release_manifest.py --check \
  --manifest tools/release-engineering/manifest.yaml
```

### 退出码

| 退出码 | 含义 |
|--------|------|
| `0` | 检查通过 / 生成成功 |
| `1` | 门禁失败（schema 违规、清单 ↔ 流水线不一致） |
| `2` | 用法 / 输入错误（清单不可读、YAML 非法、待校验文件缺失、输出不可写等） |

### 维护清单

- **新增流水线产物**时，须在 `manifest.yaml` 新增对应物料条目并把 `evidence` 指向
  该产物 glob，否则门禁反向检查判「未登记物料」失败。
- **登记生成命令（`produce`）**时，按执行顺序逐条列出 argv，首两个 token 必须是
  `ci/ci.sh <门禁>`，且该门禁须真实存在于 `ci/gates/`；argv 中只允许
  `${version}`/`${tag}`/`${repo}` 三个占位符。`--check` 会断言这三点，写成别名、
  复制流水线片段或自造占位符都会被判失败——命令的唯一事实源仍是 `ci/gates/`，
  清单只引用不复制。
- **命名规则（SSoT）**：发布资产（tarball / SBOM / 校验和 / release notes 及其签名）
  统一用 `agent-linux-<ver>` 前缀（09-release-process.md §3.2）；RPM 包名统一用
  `airymaxos-*`（§3.3）。二者为「资产名 vs 包名」并存的约定，不得混用。
- **启用 deferred 物料**时，把 `delivery` 改为 `active`、补 `evidence` 与 `produce`、
  删 `defer_*`；反过来停用某条物料时须同时删掉 `evidence`/`produce`，否则 schema
  判「deferred 不得登记 evidence/produce」。
- 提交类落款按 [git-commit-message.md](../../../.trae/rules/git-commit-message.md)。

---

## pick_image.py — 安装镜像认领

### 用途

安装镜像由 `image-build.yml` 在同一提交上组装并验收：A 轮产出产品 ISO 并断言
`AIRYMAX-DESKTOP-READY`，B 轮产出验收 ISO 并断言 `AIRYMAX-SMOKE-PASS`。发行
流程在打 tag 前认领 A 轮产物；若在 tag 上重新组装镜像，「发布的镜像」与「验收
过的镜像」就不是同一份字节，`G-ISO-1` 与 `G-UKUI-1` 随之失去意义，且多花一轮
组装时间。本工具把「认领哪一次运行」从人工辨认变为可复算的判据。

认领判据三条同时成立：

| # | 判据 | 说明 |
|---|------|------|
| 1 | 制品名等于 `--name` | 产品 ISO 的制品名为 `airymaxos-image`；B 轮验收 ISO 带 `-acceptance` 后缀，故验收镜像天然不会被认领——这是「发行物不得含自动登录与冒烟夹具」的结构性保证，而非人工约定 |
| 2 | 制品未过期 | GitHub 制品过期后不可下载，认领即失败 |
| 3 | `workflow_run.head_sha` 等于发布提交 | 不同提交的镜像即使同名也不可用 |

多条命中取 `created_at` 最新者：同一提交重跑时以最后一次组装为准。

### 使用方法

```bash
# 由 gh 导出制品清单后认领
gh api --paginate "/repos/<owner>/<repo>/actions/artifacts" > artifacts.json
python3 tools/release-engineering/pick_image.py \
  --artifacts artifacts.json --sha "$(git rev-parse HEAD)"

# 写入 GITHUB_OUTPUT（流水线内使用）
python3 tools/release-engineering/pick_image.py \
  --artifacts artifacts.json --sha "$GITHUB_SHA" --output "$GITHUB_OUTPUT"
```

### 退出码

| 退出码 | 含义 |
|--------|------|
| `0` | 命中并输出（`run_id=` 与 `artifact=`） |
| `1` | 无制品满足判据 |
| `2` | 用法 / 输入错误（文件不可读、JSON 非法、缺字段） |

---

## CI 接入

- **管理仓 `release.yml`（`build-and-sign` job）**：以
  `anchore/sbom-action/download-syft` 安装 `syft`，由 `git log -1 --pretty=%ct`
  计算 `SOURCE_DATE_EPOCH`，随后以新增 step 直接调用 `merge_sbom.py` 合并分片；
  已移除原「`if [ -f tools/merge-sbom.py ]` … `echo "SKIP"`」的存在性守卫桩路径。
- **管理仓 `release.yml`（物料 8 / 物料 9）**：在制品签名后以新增 step 调用
  `release_manifest.py --checksums` 产出 `agent-linux-<ver>.sha256sum`、以
  `--notes` 产出 `agent-linux-<ver>-release-notes.md`，并对二者
  `gpg --detach-sign --armor`；两份元数据经 `upload-artifact` 上载，并由
  `action-gh-release` 的 `body_path` 作为 Release 正文（取代 `generate_release_notes`）。
  因此 `manifest.yaml` 中 `checksums` / `release-notes` 已于 0.0.3 转为 `active`。
- **管理仓 `os-chk-verify.yml`**：调用 `release_manifest.py --check` 作为发布物料
  一致性门禁（登记于 `tools/os-chk/gates.yaml`）。
- 遵守管理仓「每 workflow ≤ 2 job」上限：仅新增 step，不新增 job。

## 单元测试

```bash
pip install -r tools/release-engineering/requirements-dev.txt
python3 -m pytest tools/release-engineering/tests/ -q
```

- `tests/test_merge_sbom.py` — 合并 / 去重 / 冲突 / 确定性 / CLI。
- `tests/test_release_manifest.py` — 清单 schema / 流水线产物提取 / 双向一致性 /
  生成命令记录可复算（`produce`）/ `--replay` 重放 / 校验和 / release notes /
  CLI / 真实仓库。
- `tests/test_pick_image.py` — 三条认领判据 / 同名取最新 / 过期与跨提交拒绝 / CLI。

## 许可证

SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
