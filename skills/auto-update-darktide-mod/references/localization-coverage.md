<!-- SPDX-FileCopyrightText: 2026 SyuanTsai -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Source coverage and Traditional Chinese survival

The immutable OLD/NEW contract adds `old.coverage`, `new.coverage` and `new.zhTwSurvival`. Coverage lists unit identities, unresolved fields, runtime prefixes, and recognition methods and counts for named language tables, positional arrays, direct assignments, numeric loops, literal helpers, literal-list loops and source-backed mood loops. Unconsumed language or opaque source fields block the entire workset, even when other units parse.

## Blocked output contract: localization-blockers-v1

`New-LocalizationWorkset.ps1` emits the same top-level blocking report in stdout JSON and newly generated workset JSON. Stdout is one line of ASCII-only JSON; every non-ASCII character is escaped as `\uXXXX`, independently of the console encoding. `blockingContract` is always `localization-blockers-v1`. `outcome` is `ready`, `technical-block`, `needs-human-decision`, or `automation-excluded`. A ready result has empty `blockers` and `humanDecisions` arrays. An automation-excluded localization loader also has empty arrays. A blocked result is `needs-human-decision` when any blocker has `humanDecision.required=true`; every other blocked result is `technical-block`.

Each `blockers` entry contains the original `code`, optional nested `detailCode`, `scope` (`unit` or `document`), `side` (`old`, `new`, `old-new`, or null), optional localization `key`, optional Lua `expression`, `stage`, a Traditional Chinese `missingEvidence` sentence, and `humanDecision`. A unit blocker at the root keeps its bare `key`; a nested unit blocker uses the scanner's complete key path without the root prefix, such as `section_a.title`. For `unproven_source_fields`, `key` is likewise the scanner's complete blocker path without the root prefix. The stage enum is `luajit-integrity`, `locate`, `scan`, `unit-classification`, `coverage`, `execution-proof`, `apply-plan`, or `unknown`. Known nested lists such as `unproven_source_fields` and `unproven_localization_units` produce one blocker per field or key. Blocker identity consists of `code`, `detailCode`, `scope`, `side`, `key`, and `expression`. Duplicate identities merge without changing first-seen order or the first blocker's `stage` and `missingEvidence`; `humanDecision` uses the first duplicate whose decision has `required=true`, if any. `humanDecisions` is derived from the merged blockers and remains de-duplicated.

`localization_key_no_longer_unit` requires a human decision only when the OLD unit has a `zh-tw` value. Its decision asks whether to abandon that existing Traditional Chinese translation after the OLD key is no longer a localization unit in NEW. When OLD has no `zh-tw` value, it remains a technical blocker with `humanDecision=null`; its missing evidence must prove the key's new form in NEW and that it is no longer a localization unit. Every other code is also a technical blocker and has `humanDecision=null`. `humanDecisions` is the stable, de-duplicated list of the required decision strings.

Downstream automation must classify by `outcome`: `ready` may proceed to PR creation; `technical-block` must remain a technical validation failure and must not be labelled as needing a human decision; `needs-human-decision` must present every `humanDecisions` entry; and `automation-excluded` remains outside automated localization. The legacy `reason` string and all pre-existing result fields retain their previous meanings and values. The new fields participate in the immutable hash for newly generated worksets, while worksets created before this contract retain their original hash projection and idempotent readability.

Static coverage uses a **document-level whitelist, fail-closed** (文件級白名單 fail-closed). It accepts recognized #67 accumulator statements or a safe prelude followed by one top-level `return { ... }`. The prelude allows constant locals, `local mod = get_mod("...")`, its valueless `if not mod then return end` guard, `local Localize = Localize` and InterT44's narrow legacy scalar `en = "..."`. The returned constructor is the only scan root. Parenthesized identifiers, multiple return values, function-wrapped tables, multiple-local/global assembly, other valued returns, goto/labels, environment escapes, unrecognized accumulator statements and even unchanged local function definitions in the prelude are `BLOCKED`. Units from a rejected prelude are diagnostic only. An `io_dofile`-only loader retains its exclusion contract. Mixed loaders always report `mixed_io_dofile_loader`, including recognized legacy sidecars.

Every New / Apply / Receipt check requires **successful LuaJIT syntax compilation** of OLD, original NEW and final OUTPUT, including retries and rehashed output. The cloud MOD workflow checks out the Skill into `.skill`, builds the MOD #439 pin and passes `resolve_luajit()` as `-LuaJitPath`. The scanner, New, Apply, Receipt, runner and candidate gate take this explicit path on every call, including retries, with no tool discovery or workset JSON fallback. Coverage consumes the document proof. PathSafety checks the executable, path-based sources and all ancestors for reparse points. A fixed `-E -e` driver reads exact source bytes on stdin and only compiles via `load(..., "t")`. `-E` disables environment initialization. Compilation creates no source temp file or bytecode output. Input writing and compilation share a five-second deadline, after which an unfinished process is terminated.

Missing path (`syntax_unverified_luajit_unavailable`), version mismatch (`syntax_unverified_luajit_version_mismatch`), invalid syntax (`syntax_invalid`), timeout (`syntax_unverified_timeout`), unsafe executable path (`syntax_unverified_luajit_unsafe_path`) and other compiler failures (`syntax_unverified_compiler_failed`) all yield **BLOCKED**. LuaJIT rejects leading or repeated constructor separators, reserved-word keys/declarations, trailing call commas and semicolon-separated call arguments. A single legal trailing table separator is supported.

Local declarations (including constant and multi-name locals), parameters or loop variables shadowing `get_mod`, `Localize`, `require`, `pairs`, `ipairs`, `tostring` or `string` cause `document_prerequisite_shadowed: <name>`. The scanner rejects uncertainty across scopes. The exact unshadowed `local mod = get_mod("...")` and first `local Localize = Localize` alias are valid.

Document proof requires lexing the **entire file through clean EOF**. Unterminated long comments, long strings and quoted strings report `lexical_error_unterminated_long_comment`, `lexical_error_unterminated_long_string` and `lexical_error_unterminated_quoted_string`. Bare quoted newlines also fail. Bad escapes in any quoted literal, malformed long delimiters and invalid or unsupported numerals report named `lexical_error_*` reasons. Lexical failures discard partial tokens, units and paths and set `keyPathsProven` false. New records blocked diagnostic evidence, including sidecar lexical reasons. Every consumer independently rejects malformed OLD, NEW or OUTPUT despite rewritten status or hashes. Even after LuaJIT compiles, numeric extensions outside the scanner's decimal/hexadecimal grammar block.

`\z` skips only space, TAB, LF, VT, FF and CR, per [LuaJIT's ASCII character table](https://github.com/LuaJIT/LuaJIT/blob/v2.1/src/lj_char.c). Unicode whitespace such as U+00A0 stays in the decoded key, so `["zh-\z<NBSP>tw"]` differs from `["zh-tw"]`. In an ordinary named table, New requests `RESTORE_OLD_ZH_TW` in place of `unchanged/NONE`, and Apply can restore the missing translation. New/Apply/Receipt reject a suppressed edit or unrepaired applied bytes. Legal ASCII `\z`, balanced `--[[...]]` / `--[==[...]==]` and long strings are accepted. CR/LF terminate line comments, and CRLF and LFCR each decode as one newline, per [LuaJIT's lexer](https://github.com/LuaJIT/LuaJIT/blob/v2.1/src/lj_lex.c). The writer requires uniform LF or CRLF. InterT83–87 cover malformed OLD/NEW/output, the NBSP key, valid forms and lexical newlines with an independent LuaJIT load check.

Language fields accept string literals, parenthesized string expressions, `..`, unshadowed `Localize("loc_…")`, the numeric generator's proven `tostring(i)`, and `string.format`/opaque helper call syntax. Direct `nil`, numbers, booleans, bare unknown identifiers, closures and unresolved constructors are `BLOCKED`. InterT35's opaque helper exception allows review/preservation, including new keys, only with identical OLD/NEW prelude tokens after ignoring comments and whitespace. Output is also checked against raw NEW. The exception proves syntax and dependencies only. Translation review cannot waive prelude changes.

Ordinary constructors accept only identifier keys or a single bracketed string literal. Unresolved computed keys (including `["hid".."den"]` and numeric keys) and duplicate decoded keys within a constructor, including equivalent escapes, are `BLOCKED`. #67 has separate generated-key duplicate/overlay rules. Every accumulator declaration, assignment, alias reference, helper and control-flow statement must pass a bounded recognizer or safe prerequisite rule. Finding a recognized generator alone grants no partial coverage.

New (including `applying`/`applied` retries), Apply (including `alreadyWritten`) and Receipt rebuild v2 source proof from Git OLD and hash-bound raw NEW. Final output gets full document/field proof before survival checks, even with recomputed status, receipt hashes or immutable hashes. Independently of unit recognition, `keyPaths` includes every named constructor field (empty tables, scalars and non-language fields included), projected generated descendants and generated localization fields. `keyPathsProven` requires zero blocking reasons. `deleted_in_new_source` requires a complete proven NEW set missing the OLD unit's full path. A surviving path with no localization unit, e.g. `{fr="H"}`, `{}`, `false`, `42` or `"H"`, reports `localization_key_no_longer_unit` / `BLOCKED` and cannot use `ACCEPT_REMOVAL`. Missing path evidence or failed scans report `new_key_set_unproven`. Unchanged source keeps its translation. Changed source requires review.

v2 keeps the existing path/identity format. Literal and generated keys, including escapes, report `ambiguous_key_path` for decoded segments containing `.`, `[` / `]`, `:` or controls, or for empty/whitespace-only keys. Literal `["a.b"]` is distinct from nested `a.b`, preventing deletion of a literal sibling from shifting an occurrence and restoring onto the wrong path. Ordinary identifier nesting and `zh-tw` keys are supported.

Repeated New checks OLD zh-tw survival when bytes match recorded output, including `applying` after write. Pending raw NEW before write requires only source proof. Reviewed terminology output requires all three parameters (`-TerminologyRequestPath`, `-ExpectedNexusId`, `-ExpectedMainFileId`). Before allowing the single-unit survival exception, New reopens the fixed run-local raw NEW artifact, validates the original request and translation binding, and rebuilds the edit via `Get-ReviewedTerminologyEdit`. A receipt locator or edited output hash alone is insufficient. The runner forwards trusted request context on retries. Missing or altered approved translations fail. InterT78–82 cover degraded paths, literal/nested collisions, rehashed missing/replaced output, terminology retries and legitimate deletion across New / Apply / Receipt.

Pre-coverage worksets remain readable under their original contracts with `coverageAssurance=legacy-no-document-proof`. v1 is rejected with a regeneration message. Regenerate from original OLD/NEW for v2 or to replace earlier v2 evidence missing the complete path inventory. Relabeling, editing blocked status or rehashing supplies no proof. Blocked v2 worksets are diagnostic only.

When BLOCKED, preserve the evidence, inspect the named spans/reasons and review the original MOD manually. Regenerate from a supported equivalent with explicit translation tables, or make a separately reviewed manual update outside the automated guarantee. AI translation approval cannot waive structural failures.

Proof covers supported static keys and expression contracts only. Arbitrary Lua evaluation, helper return types and values, and translation quality are outside its scope. See [Known limitations](#known-limitations) for MOD #438 acceptance status.

## Inline positional locales and constant concatenation

The exact `generate_translation` helper takes a proven literal local list or inline plain-string constructor as its fourth argument. Both require distinct decoded locales, `en` and matching width on each literal input row. For `{"en","zh-cn"}`, the writer can append `"zh-tw"` and restore column three. The three-locale list preserves that column. Shared inputs require write proof. Non-string entries, nested tables, varargs, computed or empty lists, duplicate locales, width mismatches, shadowed helpers and runtime-dependent calls are `BLOCKED`. Inline calls also block on other output-key collisions, including non-unit fields.

New retries, Apply and Receipt compare generated positional keys and values, including new rows, against raw NEW and the write plan for approved or restored zh-tw insertions. Receipt also reconstructs and verifies all output bytes.

In named field values, constant concatenation combines string literals and unsigned decimal integers of one to fourteen digits, optionally grouped with parentheses. It drops leading zeroes and renders zero as `0`. `metadata = 1 .. "x"` yields `1x`. LuaJIT rejects `1.."x"` as a malformed numeral. Numeric concatenation blocks floats, hex, exponents, signed or longer numbers, identifiers and calls. It also blocks use in computed keys (`["a"..1]`), unkeyed values (`{1 .. "x"}`), call arguments, generated lists and prefix/suffix arguments.

## Concrete follow-up acceptance cases

| Follow-up | Sample / reproducible evidence | Expected result |
| --- | --- | --- |
| Runtime sidecar inputs | After `io_dofile`, LoadoutMonitor calls `generate_translation(my_lid.talents,"def_",nil,lid)` and equivalents for `common` and `notable`. | Prove every possible call and the final key set for full-file support. |
| Dynamic values | LoadoutMonitor uses `generate_notable_talents_description` in localization values and reads runtime-dependent fields. | Prove dependencies and returned strings before acceptance. |
| MOD #438 defense acceptance | Against the `c8f055f` main-file LuaJIT check, use InterT74's literal-key collision/nil samples and the [real VFX expression](#source-backed-mood-keys). | CI negative case for missing `zh-tw` pending. Required check settings unverified. Skipped dynamic proxy comparisons **NOT VERIFIED**. |

## Source-backed mood keys

Supply `New-LocalizationWorkset.ps1 -DynamicListMapPath <map.json>` with the reviewed list for `MoodSettings.mood_types` and its existing terminology candidates.

```json
{
  "schemaVersion": 1,
  "sourcePath": "mood_settings.lua",
  "entries": { "knocked_down": "倒地" }
}
```

Supply `mood_settings.lua` from the MOD's target game version. `sourcePath` resolves within the map directory. The scanner reads bytes without executing them and rejects symlinks/reparse points in either path or its ancestors. It accepts a direct `return { mood_types = ... }` with a literal table of unique string keys and scalar values or a literal `table.enum(...)` string list under Darktide's enum contract. Setup code, aliases, computed values and wrapped returns are unsupported.

The workset records source/map hashes and each generated key, English label and pending candidate. Coverage and New review output set `moodListProvenance` to `caller-supplied, not runtime-bound`. New retries, Apply and Receipt reopen evidence and reject missing source, changed hashes, conflicting OLD/NEW evidence or missing/extra candidate JSON names. Regenerate earlier mood worksets from original inputs to add provenance.

The VFX loop requires the exact unshadowed `MoodSettings` require, `pairs(MoodSettings.mood_types)` and `string.gsub(mood_type, "_", " ")`. It assigns `hide_mood_vfx_<mood>` with `en = "Disable " .. label` followed by `["zh-tw"] = "停用 " .. (mood_names_zh_tw[mood_type] or label)`. Each supplied mood needs a unique, non-blank UTF-8 string literal in the same-file local name table. Duplicate keys, missing/computed names, shadowing, other patterns/prefixes, reordered fields, extra body statements and output-key collisions block. Valid in-file names outside the supplied list appear in `moodExtraNames` and are ineligible for Apply edits.

New records each supplied mood's concrete English and zh-tw values. For a key with unchanged English, Apply can restore the individual in-file name literal from OLD in NEW's newline style. Comparisons use decoded Lua values, so long-string LF and CRLF are equivalent. New moods can keep in-file literals through preservation review. Candidate JSON supplies neither runtime names nor automatic edits. The English-only loop reports `dynamic_candidates_require_review`. Inline positional and fully expanded mood generators block opaque language expressions because callbacks could change prerequisite bindings. `game_class_name_*` active-locale passthrough keeps its contract.

The consumer gate provides no LuaJIT and forbids skipped required tests. Tests use only explicit in-process `-SyntaxCompilerForTest` scriptblock injection for fake compilation. Worksets, JSON, receipts, Lua and environment cannot supply it. Real compilation remains the default, including for Apply and Receipt. `InterT89`–`InterT91` test success and named unavailable/invalid/timeout/compiler-failure outcomes across New, Apply, Receipt, repeated Apply and rehashed output, alongside lexical, survival and supported-form regressions. Fake compilation provides no real LuaJIT acceptance evidence.

Outside mandatory test discovery, `tests/runtime/LocalizationCoverage.LuaJIT.ps1 -SelfTest -LuaJitPath <absolute-executable>` requires real LuaJIT and fails when unavailable. Selected cases never skip. It compares scanner inventories and values for inline locales, both mood list forms and constant numeric concatenation, and checks syntax, bindings and survival. `-RealModRoot <game-directory>` scans complete LoadoutMonitor and VFX Swapper files, reports blocking reasons and compares passing files with LuaJIT. `-RealDynamicListMapPath` supplies a reviewed VFX list. A reduced fixture list also checks the real VFX file's remaining table and generated keys. Inventory modes `-OldPath` / `-MergedPath` / `-ExpectedLua` remain available. MOD-side CI must explicitly forward its resolved LuaJIT path. Runtime proof covers submitted sources and stubbed dependencies.

## LuaJIT pin and local manual installation

`assets/luajit-pin.json` pins commit `3bfb8fa4ab970b36d42d108ead04e92341c49998` and `LuaJIT 2.1.1795687819`, matching the MOD #439 build. The scanner checks the exact version token with a five-second `-E -v` probe. The Skill manifest covers the pin, whose `expectedSha256` stays `null`.

From the Skill repository root, run `pwsh -NoProfile -File scripts/Install-LuaJit.ps1` with Git and Visual Studio Build Tools (Desktop development with C++, MSVC x64/x86) on Windows, or Git, make and a C toolchain on Unix. `-ToolRoot` overrides the install root. The installer verifies HEAD and version and publishes the build atomically. Consumers never run the installer.

Pass the absolute executable as `-LuaJitPath` and optionally the absolute `install-receipt.json` as `-LuaJitReceiptPath` to New / Apply / Receipt, the runner, gate or harness. Pass both again on retries. The receipt binds the executable under `luajit/<commit>/` by version, commit and SHA-256. A supplied files table also binds the exact companion file inventory. Older receipts omit it and leave companions unchecked. A failed check blocks, including receipts over 64 KiB. Results report `luajitIntegrity` as `none (no receipt supplied)` or, on success, `verified (receipt sha256 matches executable)` with the executable hash prefix. Cached gate results omit the marker. Keep the receipt trusted. It only verifies integrity since installation. A short gap between hashing and process launch (TOCTOU) remains. Location binding uses the platform's case rule for the whole path. Mixed case-sensitivity directory trees are unsupported. The receipt carries no MOD #439 build provenance.

## Known limitations

- LF-to-CRLF restoration can block for named concatenation. OLD `return { a = { en = "E", ["zh-tw"] = [[A<LF>B]] .. "C" } }` and CRLF NEW `return { a = { en = "E" } }` illustrate it. `<LF>` is a literal line break inside a long string.
- LF-to-CRLF inline positional restoration can also block. OLD has `local rows = { a = {"E", "S", [[A<LF>B]]} }` and `generate_translation(rows, nil, nil, {"en", "zh-cn", "zh-tw"})`. CRLF NEW has `local rows = { a = {"E", "S"} }` and `generate_translation(rows, nil, nil, {"en", "zh-cn"})`.
- An inline positional row named `en` can block, e.g. `local rows = { en = {"E", "S"} }` followed by `generate_translation(rows, nil, nil, {"en", "zh-cn"})`.
- Constant concatenation requires valid UTF-8 per string operand. `en = "\195" .. "\164" .. 1` blocks even though the combined bytes encode `ä1`.
- If either input has an opaque call, New, Apply and Receipt compare complete canonical tokens of each call-containing `en` or `zh-tw` expression in source order, bound to decoded path and field. This includes operands outside call parentheses and nested calls in arguments. Other fields keep individual call records. Changes block with `opaque_call_sequence_changed`. Call-free language values can be edited under the prelude and survival checks. Unshadowed `Localize("loc_…")`, unshadowed literal-argument `string.format` and the proven numeric generator's `tostring(i)` are exempt only when both inputs lack opaque calls. Comments and whitespace are ignored.
- Equivalent expressions can block. Swapping fields in `return {k={en=string.format("%s",("E")),["zh-tw"]=string.format("%s",("E"))}}` changes bound call order. The comparison keeps the parentheses, so the argument is outside the literal exemption.
- For static call coverage, the host's get_mod/require callbacks and any code outside the document are not proven. The exempt-call purity assumes unmodified standard bindings. For example, each input can run in a fresh Lua environment where `get_mod` installs a counting `string.format`.

  ```lua
  function get_mod()
      local calls = 0
      string.format = function()
          calls = calls + 1
          return tostring(calls)
      end
      return {}
  end
  ```

  In `local mod=get_mod("Example"); return {k={en=string.format("%s","E"),["zh-tw"]=string.format("%s","TW")}}`, `zh-tw` is `"2"` or `"1"` with the fields swapped. Both calls remain exempt.
- New, Apply and Receipt block with `get_mod_target_changed` for a changed, added or removed decoded target in `local mod = get_mod("…")`. They compare canonical prefix tokens through the last recognized early-return guard, or the binding if unguarded. Comparison uses decoded strings (including long-string LF/CRLF normalization), ignores optional semicolons at recognized statement boundaries, and preserves statement and table field order. Even reordering literal-only fields in an accumulator initialized before `get_mod` can block with `get_mod_prelude_changed` because later iteration can observe constructor order. Actual game target resolution remains unverified.
- Removing `old.coverage`, `new.coverage`, `new.coverageInputBase64` and `new.zhTwSurvival` yields `legacy-no-document-proof` and bypasses all coverage checks, including opaque-call and `get_mod` comparisons. Consumers must treat `coverageAssurance=legacy-no-document-proof` as unverified.
- Runtime sidecar calls and arbitrary settings modules are beyond static proof. A stale supplied mood list can pass all static checks despite differing from the game's `require()` result. MOD-side runtime comparison checks actual keys and values as a second layer.
- MOD PR #438 merged as `c8f055f`, adding a LuaJIT load and per-key Traditional Chinese survival check for comparable values. SYP-718 tracks its pending/unverified [acceptance cases](#concrete-follow-up-acceptance-cases).
- Follow-ups include runtime checks for `get_mod` target resolution, sidecars and dynamic values, the LuaJIT installer and #438 defense acceptance.
- 後續合併狀態、尚待驗收的防線與追蹤項目見[已知缺口登錄](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/main/docs/known-gap-register.json)及[裁決紀錄](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/main/docs/gap-decision-syp-700-pr70.md)。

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
edit when raw NEW omits or replaces it. Changed English and new keys enter review.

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
