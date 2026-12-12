Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

# sdk/rust — unsafe 豁免登记

本册子只管 `sdk/rust/` 这一段子树（零桩扫描按文件就近取册，见
`ci/checks/no_stub.py`）。登记条目相对本文件所在目录；只登记不写理由等于
没登记，判定器会把缺理由的条目当作未登记。

| 文件 | 理由 |
|---|---|
| `airyx/syscalls.rs` | 由 `tools/codegen/syscall_gen.py` 从 `kernel/include/uapi/linux/airymax/syscall.xml` 生成：`unsafe extern "C"` 原型与 `pub unsafe fn` 封装是对内核 UAPI 的逐条转述，函数体只做一次外部调用，参数有效性由调用方按各函数 `# Safety` 段承担。生成产物不手改，改动走模板 `tools/codegen/templates/syscall.rs.j2` 后重新生成。 |

## 为什么这份豁免不能省

`syscall.rs.j2` 生成的封装不自行校验指针：内核侧的 `copy_from_user` 之类
检查发生在系统调用入口，客户端无从预判。若把 `unsafe` 收掉，只能改成
「先读一遍再调用」的伪校验，既拦不住真实越界，又掩盖了契约归属。豁免加
逐处 `// SAFETY:` 说明，才是把「为什么允许」留在可复核位置的做法。
