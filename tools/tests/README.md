<!-- SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0 -->

# tools/tests — Repository-level tool guards

Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

This directory is **not** a CLI tool; `tools/airy` dispatches nothing here.
It holds the tests that guard the tool surface itself, separately from each
tool's own `tests/` directory.

| File | Purpose |
|---|---|
| `test_tools_index.py` | Bidirectional check between the tool tree on disk and `tools/README.md` / `tools/commands.tsv`, plus the directory-form rules recorded in the README. |

## Why it exists

The aggregate README is the single entry point for "which tools exist and
who calls them". Without a guard it only drifts one way: a new tool
directory appears and the table keeps the old list, so a reader who asks
"what can this tree do" silently misses a whole subsystem; the reverse is
worse — a removed tool stays registered and sends the next person down a
path that no longer exists.

The same reasoning covers the command surface: `tools/airy` dispatches only
by `commands.tsv`, so a registered script without a command name is a tool
that cannot be called by name, and a command pointing at a missing file is
a dispatcher aimed at nothing. Both directions are asserted.

## Running

From the repository root:

```bash
python3 -m pytest tools/tests -q
```

`tools/os-chk/tests/` and this directory are run as one pytest session by
the `os-chk` kind of `ci/gates/python-verify.sh` (job `OS-CHK Python Suite`
in the `os-chk-verify` workflow), so the gate and a local run exercise the
same set.
