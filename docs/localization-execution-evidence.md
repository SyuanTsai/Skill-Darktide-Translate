<!-- SPDX-FileCopyrightText: 2026 SyuanTsai -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Localization execution evidence

This document specifies controlled LuaJIT execution evidence for localization coverage.

## Controlled LuaJIT execution evidence

The workset attempts execution when OLD or raw NEW coverage reports one of
the five reasons a successful execution proof can clear:
`opaque_call_sequence_changed`, `opaque_expression_prelude_changed`,
`document_prelude_unproven`, `uncovered_language_fields`, or
`generated_prerequisite_opaque_expression`. Both files must pass the same
receipt-bound LuaJIT integrity check. Each runs twice as text in fresh processes
with JIT disabled. A third run records constructor fields and subsequent writes
through proxies to detect collisions, including duplicate constructor fields.
All three sorted JSON outputs must agree byte for byte. The process deadline
is 20 seconds per run, the instruction budget is 50 million and the input
and output limits are each 4 MiB. Paths supplied to `mod:io_dofile` select
only in-memory bytes bound to a relative path and a verified SHA-256.
Pass bindings to `Invoke-LuaLocalizationExecution -Sideloads` as records with
a slash-separated relative `path`, a `byte[]` named `bytes`, and lowercase
hexadecimal `sha256`. The engine returns the decoded JSON in `output` on success.
The JSON includes `symbolCount`, the number of private symbolic nodes created
during the run, and `loadedSideloads`, the bound paths actually loaded in order
of first use. The driver retains each symbolic node for the full run and
charges each creation to the output budget.

The chunk environment exposes `string` excluding `dump`, `table`, `math`
excluding `random` and `randomseed`, and the primitives `pairs`, `ipairs`,
`next`, `select`, `type`, `tostring`, `tonumber`, `unpack`, `rawget`,
`rawequal`, `error`, `assert`, `pcall`, `setmetatable` and `getmetatable`.
Global writes and unknown global reads fail even inside a guest `pcall`.
`setmetatable` rejects a metatable with a raw `__mode` field, including
`false`, with `execution_unsupported_call:setmetatable:__mode`.
The PowerShell scanner recognizes the main chunk's literal
`local mod = get_mod("name")` binding followed by `if not mod then return end`
and sends the decoded name to the driver. Only this name can return a MOD stub.
Side loads inherit the main chunk's name. Any other name, including any lookup
when the main chunk has no proven guard, records
`execution_unsupported_call:get_mod:<name>`.
`Localize`, `get_mod(name):localize` and `TextUtils.localize_to_upper` create
private rope nodes that hold the call name and argument. These functions,
`get_mod`, `require`, and `mod:io_dofile` each require exactly one string
argument. `mod:add_global_localize_strings` requires exactly one table.
Each MOD method also requires the exact MOD stub as its receiver, checked with
`rawequal`. Missing arguments, extra arguments (including `nil`), wrong types,
and wrong receivers produce `execution_unsupported_call` with the binding name.
The sole supported `require` path is `scripts/utilities/ui/text`, providing
`TextUtils.localize_to_upper`. Rope values are truthy, report `string` from
`type`, and preserve the order and structure of their operands under `..`.
String functions, `#`, `tostring`, `table.concat`, `<`, `<=` and arithmetic
fail closed when they observe a rope. If a protected call returns an error
after any symbolic node has been created, the driver records the sticky
`execution_unsupported_value:pcall_error` violation. This includes nodes created
inside the protected call. With zero symbolic nodes at that point, `pcall`
preserves Lua's native return values and error handling. The recorder snapshots
`mod:add_global_localize_strings` calls separately from returned units.

For each run with `symbolCount > 0`, the scanner tokenizes the unmodified main
source and each bound side load actually executed by `io_dofile`. Any `==` or
`~=` operator, or a bracketed index or constructor key other than a single
string or number literal, blocks the proof. Quoted strings, long strings and
comments can contain operator-like text. The blocker records the first
offending token and its zero-based character offset after any UTF-8 BOM.
Runs with zero symbolic nodes use native equality and table key semantics.
Numeric values use `%.17g`. An operation whose table semantics cannot be
reproduced by the write recorder blocks the proof.

The static scanner locates global translation spans in literal named-language
registrations on a proven local mod. Variable registration arguments retain
their document blocker. OLD and NEW each require an exact match between runtime
unit paths and static locations, plus an ordinal match for literal English and
Traditional Chinese. The workset records each side's driver SHA-256, output
SHA-256, integrity evidence and resolved reasons under `old.coverage.executionProof`
and `new.coverage.executionProof`. Other coverage blockers, including
`unproven_source_fields`, prevent resolution.
Equivalent English preserves OLD Traditional Chinese, including a restoration
edit when raw NEW omits or replaces it. Changed English and new keys enter review,
except fully locale-resolved units with no Traditional Chinese on either side,
which are classified as `localized_source` and need no translation.
The fully locale-resolved expression rule also accepts the UI text module's
uppercase-localization operation when it comes from a top-level local binding to
scripts/utilities/ui/text and that alias stays unshadowed and unmodified
throughout the main file. The binding must end at a statement boundary, and
the decoded module path must occur exactly once among the file's string literals.
Each call must receive one string-literal key; neutral
string concatenation follows the same rule as global game-localization calls.
The binding declaration must precede every use, every `require` call must take
exactly one string literal, and the file must not use package-table or
environment-escape identifiers.
The game implementation resolves the key in the active language before
uppercasing it ([source at commit
e46b8926](https://github.com/Aussiemon/Darktide-Source-Code/blob/e46b8926cfa3fa35503e4b80b15aab7a804314e4/scripts/utilities/ui/text.lua#L12-L16)).

Apply, idempotent workset generation and the receipt verifier reconstruct this
proof from OLD and raw NEW. The same symbolic observation check applies to
OUTPUT replay. The Candidate Gate invokes the receipt verifier.
OUTPUT must have exactly NEW's unit keys and English. Each surviving unit
with equivalent English must retain its OLD Traditional Chinese value.

Execution blockers use stage `execution-proof` and a null human decision.

| Failure codes | Evidence needed |
| --- | --- |
| `execution_unavailable`, `execution_invalid_binding` | Verified executable and matching bound input bytes |
| `execution_bytecode`, `execution_invalid_source` | Valid text chunk |
| `execution_unbound_global`, `execution_global_write`, `execution_unsupported_call`, `execution_unsupported_require`, `execution_unbound_sideload` | Supported dependencies and operations |
| `execution_budget_exceeded`, `execution_nondeterministic` | Bounded repeatable output |
| `execution_key_collision`, `execution_unsupported_value` | Unique, representable localization values |
| `execution_symbol_observation_unsupported` | Symbolic runs without equality operators or computed bracket keys in executed sources |
| `execution_static_mismatch`, `execution_unit_without_static_location`, `execution_missing_static_unit` | Agreement between scanner locations and runtime values |
| `execution_survival_failed` | Matching OUTPUT keys, English and preserved Traditional Chinese |
