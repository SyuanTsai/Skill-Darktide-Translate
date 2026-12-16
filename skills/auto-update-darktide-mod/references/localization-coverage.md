<!-- SPDX-FileCopyrightText: 2026 SyuanTsai -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Source coverage and Traditional Chinese survival

The immutable OLD/NEW contract adds `old.coverage`, `new.coverage` and `new.zhTwSurvival`. Coverage lists unit identities, unresolved fields, runtime prefixes, and recognition methods and counts for named language tables, positional arrays, direct assignments, numeric loops, literal helpers, literal-list loops and source-backed mood loops. Unconsumed language or opaque source fields block the workset even if other units parse.

## Blocked output contract: localization-blockers-v1

`New-LocalizationWorkset.ps1` emits the same top-level blocking report in stdout JSON and newly generated workset JSON. Stdout is one line of ASCII-only JSON; every non-ASCII character is escaped as `\uXXXX`, independently of the console encoding. `blockingContract` is always `localization-blockers-v1`. `outcome` is `ready`, `technical-block`, `needs-human-decision`, or `automation-excluded`. A ready result has empty `blockers` and `humanDecisions` arrays. An automation-excluded localization loader also has empty arrays. A blocked result is `needs-human-decision` when any blocker has `humanDecision.required=true`; every other blocked result is `technical-block`.

Each `blockers` entry contains the original `code`, optional nested `detailCode`, `scope` (`unit` or `document`), `side` (`old`, `new`, `old-new`, or null), optional localization `key`, optional Lua `expression`, `stage`, a Traditional Chinese `missingEvidence` sentence, and `humanDecision`. A unit blocker at the root keeps its bare `key`; a nested unit blocker uses the scanner's complete key path without the root prefix, such as `section_a.title`. For `unproven_source_fields`, `key` is likewise the scanner's complete blocker path without the root prefix. The stage enum is `luajit-integrity`, `locate`, `scan`, `unit-classification`, `coverage`, `execution-proof`, `apply-plan`, or `unknown`. Known nested lists such as `unproven_source_fields` and `unproven_localization_units` produce one blocker per field or key. Blocker identity consists of `code`, `detailCode`, `scope`, `side`, `key`, and `expression`. Duplicate identities merge without changing first-seen order or the first blocker's `stage` and `missingEvidence`; `humanDecision` uses the first duplicate whose decision has `required=true`, if any. `humanDecisions` is derived from the merged blockers and remains de-duplicated.

`localization_key_no_longer_unit` requires a human decision only when the OLD unit has a `zh-tw` value. Its decision asks whether to abandon that existing Traditional Chinese translation after the OLD key is no longer a localization unit in NEW. When OLD has no `zh-tw` value, it remains a technical blocker with `humanDecision=null`; its missing evidence must prove the key's new form in NEW and that it is no longer a localization unit. Every other code is also a technical blocker and has `humanDecision=null`. `humanDecisions` is the stable, de-duplicated list of the required decision strings.

Downstream automation must classify by `outcome`: `ready` may proceed to PR creation; `technical-block` must remain a technical validation failure and must not be labelled as needing a human decision; `needs-human-decision` must present every `humanDecisions` entry; and `automation-excluded` remains outside automated localization. The legacy `reason` string and all pre-existing result fields retain their previous meanings and values. The new fields participate in the immutable hash for newly generated worksets, while worksets created before this contract retain their original hash projection and idempotent readability.

Static coverage uses a **document-level whitelist, fail-closed** (文件級白名單 fail-closed). It accepts recognized #67 accumulator statements or a safe prelude & one top-level `return { ... }`. Prelude allows constant locals, `local mod = get_mod("...")`, its valueless `if not mod then return end` guard, `local Localize = Localize` & InterT44's narrow legacy scalar `en = "..."`. Only the returned constructor is scanned. Prelude parenthesized identifiers, multiple return values, function-wrapped tables, multiple-local/global assembly, other valued returns, goto/labels, environment escapes, unrecognized accumulator statements & unchanged local function definitions are `BLOCKED`. Rejected-prelude units are diagnostic only. `io_dofile`-only loaders retain their exclusion contract; mixed loaders report `mixed_io_dofile_loader`, incl. recognized legacy sidecars.

New/Apply/Receipt need **successful LuaJIT syntax compilation** of OLD, original NEW & final OUTPUT, incl. retries & rehashed output. Cloud MOD workflow checks out the Skill to `.skill`, builds the MOD #439 pin & passes `resolve_luajit()` as `-LuaJitPath`. Scanner, New, Apply, Receipt, runner & candidate gate need this path on every call & retry, without tool discovery or workset JSON fallback. Coverage consumes the document proof. PathSafety checks the executable, path-based sources & ancestors for reparse points. A fixed `-E -e` driver reads exact source bytes on stdin & only compiles via `load(..., "t")`; `-E` disables environment initialization. No source temp file or bytecode is created. Input writing & compilation share a five-second deadline; unfinished processes terminate.

Missing path (`syntax_unverified_luajit_unavailable`), version mismatch (`syntax_unverified_luajit_version_mismatch`), invalid syntax (`syntax_invalid`), timeout (`syntax_unverified_timeout`), unsafe executable (`syntax_unverified_luajit_unsafe_path`) & other compiler failures (`syntax_unverified_compiler_failed`) yield **BLOCKED**. LuaJIT rejects leading/repeated constructor separators, reserved-word keys/declarations, trailing call commas & semicolon-separated call arguments. One legal trailing table separator works.

Local declarations (including constant & multi-name locals), parameters or loop variables shadowing `get_mod`, `Localize`, `require`, `pairs`, `ipairs`, `tostring` or `string` cause `document_prerequisite_shadowed: <name>`. Scope uncertainty blocks. Unshadowed `local mod = get_mod("...")` & first `local Localize = Localize` alias are valid.

Document proof needs lexing the **entire file through clean EOF**. Unterminated long comments, long strings & quoted strings report `lexical_error_unterminated_long_comment`, `lexical_error_unterminated_long_string` & `lexical_error_unterminated_quoted_string`. Bare quoted newlines fail. Bad quoted escapes, malformed long delimiters & invalid or unsupported numerals report `lexical_error_*` reasons. Lexical failures discard partial tokens, units & paths & set `keyPathsProven` false. New records blocked diagnostics incl. sidecar lexical reasons. Consumers reject malformed OLD, NEW or OUTPUT despite rewritten status or hashes. Numeric extensions outside the scanner's decimal/hexadecimal grammar block even after LuaJIT compilation.

`\z` skips only space, TAB, LF, VT, FF & CR, per [LuaJIT's ASCII character table](https://github.com/LuaJIT/LuaJIT/blob/v2.1/src/lj_char.c). Unicode whitespace such as U+00A0 stays in decoded key: `["zh-\z<NBSP>tw"]` differs from `["zh-tw"]`. For ordinary named tables, New requests `RESTORE_OLD_ZH_TW` instead of `unchanged/NONE`; Apply can restore the translation. New/Apply/Receipt reject suppressed edits or unrepaired applied bytes. ASCII `\z`, balanced `--[[...]]` / `--[==[...]==]` & long strings are accepted. CR/LF terminate line comments; CRLF & LFCR each decode as one newline, per [LuaJIT's lexer](https://github.com/LuaJIT/LuaJIT/blob/v2.1/src/lj_lex.c). Writer needs uniform LF or CRLF. InterT83–87 cover malformed OLD/NEW/output, the NBSP key, valid forms & lexical newlines with an independent LuaJIT load check.

Language fields accept string literals, parenthesized strings, `..`, unshadowed `Localize("loc_…")`, the numeric generator's proven `tostring(i)`, & `string.format`/opaque helper call syntax. Proven top-level literal string locals and read-only literal-table members may be concatenated; `zh-cn` also accepts a single proven `Localize` call concatenated with literals or those constants. Whole-file binding and usage restrictions are in `docs/localization-execution-evidence.md`. Direct `nil`, numbers, booleans, bare unknown identifiers, closures & unresolved constructors are `BLOCKED`. InterT35 permits opaque helper review/preservation, incl. new keys, only if OLD/NEW prelude tokens match ignoring comments & whitespace. Output is also checked against raw NEW. This proves only syntax & dependencies; translation review cannot waive prelude changes.

Ordinary constructors accept only identifier keys or single bracketed string literals. Unresolved computed keys (including `["hid".."den"]` & numeric keys) & duplicate decoded constructor keys, incl. matching escapes, are `BLOCKED`, except repeated non-`zh-tw` fields within one localization unit: each value must be proven, none may start with a table constructor, and the last value wins. This exception covers arbitrary keys without extending the `Localize` expression grammar. #67 has separate generated-key duplicate/overlay rules. Accumulator declarations, assignments, alias references, helpers & control-flow statements must pass a bounded recognizer or safe prerequisite rule; a recognized generator grants no partial coverage alone.

New (including `applying`/`applied` retries), Apply (including `alreadyWritten`) & Receipt rebuild v2 proof from Git OLD & hash-bound raw NEW. Final output needs full document/field proof before survival checks, even with recomputed status, receipt hashes or immutable hashes. Regardless of unit recognition, `keyPaths` includes all named constructor fields (incl. empty tables, scalars & non-language fields), projected generated descendants & generated localization fields. `keyPathsProven` needs zero blocking reasons. `deleted_in_new_source` needs a full proven NEW set missing the OLD unit's full path. A surviving path without a localization unit, e.g. `{fr="H"}`, `{}`, `false`, `42` or `"H"`, reports `localization_key_no_longer_unit` / `BLOCKED` & cannot use `ACCEPT_REMOVAL`. Missing path evidence or failed scans report `new_key_set_unproven`. Unchanged source keeps its translation; changed source needs review.

v2 keeps existing path/identity format. Literal & generated keys, incl. escapes, report `ambiguous_key_path` for decoded segments with `.`, `[` / `]`, `:` or controls, or for empty/whitespace-only keys. Literal `["a.b"]` differs from nested `a.b`, preventing literal sibling deletion from shifting an occurrence & restoring to the wrong path. Ordinary identifier nesting & `zh-tw` keys work.

Repeated New checks OLD zh-tw survival when bytes match recorded output, incl. `applying` after write; pending raw NEW before write needs only source proof. Reviewed terminology output needs three parameters (`-TerminologyRequestPath`, `-ExpectedNexusId`, `-ExpectedMainFileId`). For the single-unit survival exception, New reopens fixed run-local raw NEW, validates original request & translation binding, & rebuilds the edit via `Get-ReviewedTerminologyEdit`. A receipt locator or edited output hash alone is insufficient. Runner forwards trusted request context on retries; missing or altered approved translations fail. InterT78–82 cover degraded paths, literal/nested collisions, rehashed missing/replaced output, terminology retries & legitimate deletion across New/Apply/Receipt.

Pre-coverage worksets are refused (SYP-738); no migration, regenerate. New still reports `coverageAssurance=legacy-no-document-proof`; Apply & Receipt refuse worksets lacking v2 `old.coverage`/`new.coverage`, `new.coverageInputBase64` or `new.zhTwSurvival`; runner & Candidate Gate stop on any non-`document-proof-v2` result (`Assert-CoverageV2`). v1 gets the same message. Regenerate from original OLD/NEW for v2 or to replace earlier v2 evidence lacking full path inventory. Relabeling, editing blocked status or rehashing supplies no proof; blocked v2 worksets are diagnostic only.

When BLOCKED, preserve evidence, inspect spans/reasons & review original MOD manually. Regenerate from a valid matching with explicit translation tables, or make a separately reviewed manual update outside the automated guarantee. AI translation approval cannot waive structural failures.

Proof covers only valid static keys & expression contracts; arbitrary Lua evaluation, helper return types & values, & translation quality are excluded. See [Known limitations](#known-limitations) for MOD #438 acceptance status.

## Inline positional locales & constant concatenation

Exact `generate_translation` takes a proven literal local list or inline plain-string constructor as its fourth argument. Both need distinct decoded locales, `en` & matching literal row widths. For `{"en","zh-cn"}`, the writer can append `"zh-tw"` & restore column three. A three-locale list preserves it; shared inputs need write proof. Non-string entries, nested tables, varargs, computed or empty lists, duplicate locales, width mismatches, shadowed helpers & runtime-dependent calls are `BLOCKED`. Inline calls also block on other output-key collisions, incl. non-unit fields.

New retries, Apply/Receipt compare generated positional keys & values, incl. new rows, with raw NEW & the write plan for approved or restored zh-tw insertions. Receipt also reconstructs & verifies output bytes.

Named-value constant concatenation combines string literals & unsigned decimal integers of one to fourteen digits, optionally parenthesized. It drops leading zeroes & renders zero as `0`. `metadata = 1 .. "x"` yields `1x`. LuaJIT rejects `1.."x"` as a malformed numeral. Numeric concatenation blocks floats, hex, exponents, signed or longer numbers, identifiers & calls. It blocks use in computed keys (`["a"..1]`), unkeyed values (`{1 .. "x"}`), call arguments, generated lists & prefix/suffix arguments.

## Concrete follow-up acceptance cases

| Follow-up | Sample / reproducible evidence | Expected result |
| --- | --- | --- |
| Runtime sidecar inputs | After `io_dofile`, LoadoutMonitor calls `generate_translation(my_lid.talents,"def_",nil,lid)` & equivalents for `common` & `notable`. | Prove every possible call & final key set for full-file support. |
| Dynamic values | LoadoutMonitor uses `generate_notable_talents_description` in localization values & reads runtime-dependent fields. | Prove dependencies & returned strings before acceptance. |
| MOD #438 defense acceptance | Against the `c8f055f` main-file LuaJIT check, use InterT74's literal-key collision/nil samples & the [real VFX expression](#source-backed-mood-keys). | CI negative case for missing `zh-tw` pending. Required check settings unverified. Skipped dynamic proxy comparisons **NOT VERIFIED**. |

## Source-backed mood keys

Supply `New-LocalizationWorkset.ps1 -DynamicListMapPath <map.json>` with reviewed `MoodSettings.mood_types` list & existing terminology candidates.

```json
{
  "schemaVersion": 1,
  "sourcePath": "mood_settings.lua",
  "entries": { "knocked_down": "倒地" }
}
```

Supply `mood_settings.lua` from the MOD target game version. `sourcePath` resolves within the map directory. Scanner reads without execution, rejecting symlinks/reparse points in either path or its ancestors. It accepts direct `return { mood_types = ... }` with a literal table of unique string keys & scalar values or a literal `table.enum(...)` string list under Darktide's enum contract. Setup code, aliases, computed values & wrapped returns are unsupported.

Workset records source/map hashes & each generated key, English label & pending candidate. Coverage & New review output set `moodListProvenance` to `caller-supplied, not runtime-bound`. New retries, Apply/Receipt reopen evidence; they reject missing source, changed hashes, conflicting OLD/NEW evidence or missing/extra candidate JSON names. Regenerate earlier mood worksets from original inputs for provenance.

VFX loop needs the exact unshadowed `MoodSettings` require, `pairs(MoodSettings.mood_types)` & `string.gsub(mood_type, "_", " ")`. It assigns `hide_mood_vfx_<mood>` with `en = "Disable " .. label` followed by `["zh-tw"] = "停用 " .. (mood_names_zh_tw[mood_type] or label)`; exactly `["zh-cn"] = "禁用" .. label,` may sit between them (VFX Swapper 678 upstream), is proven by the shape and is never written. Each mood needs a unique non-blank UTF-8 string literal in the same-file local name table. Duplicate keys, missing/computed names, shadowing, other patterns/prefixes, reordered fields, extra body statements & output-key collisions block. Valid in-file names outside supplied list appear in `moodExtraNames` & cannot be edited by Apply.

New records each mood's concrete English & zh-tw values. For unchanged English, Apply can restore its OLD in-file name literal in NEW's newline style. Comparisons use decoded Lua values; long-string LF & CRLF are equivalent. New moods can retain in-file literals via preservation review. Candidate JSON supplies no runtime names or automatic edits. English-only loop reports `dynamic_candidates_require_review`. Inline positional & fully expanded mood generators block opaque language expressions because callbacks could change prerequisite bindings. `game_class_name_*` active-locale passthrough keeps its contract.

Consumer gate lacks LuaJIT & forbids skipping required tests. Fake compilation uses explicit in-process `-SyntaxCompilerForTest` scriptblock injection; worksets, JSON, receipts, Lua & environment cannot supply it. Real compilation stays the default, incl. Apply & Receipt. `InterT89`–`InterT91` test success & named unavailable/invalid/timeout/compiler-failure outcomes across New, Apply, Receipt, repeated Apply & rehashed output, alongside lexical, survival & supported-form regressions. Fake compilation gives no real LuaJIT acceptance evidence.

Outside mandatory test discovery, `tests/runtime/LocalizationCoverage.LuaJIT.ps1 -SelfTest -LuaJitPath <absolute-executable>` needs real LuaJIT, fails when unavailable & never skips selected cases. It compares scanner inventories & values for inline locales, both mood list forms & constant numeric concatenation, checking syntax, bindings & survival. `-RealModRoot <game-directory>` scans full LoadoutMonitor & VFX Swapper files, reports blocking reasons & compares passing files with LuaJIT. `-RealDynamicListMapPath` supplies a reviewed VFX list. A reduced fixture list checks remaining table & generated keys in the real VFX file. Inventory modes `-OldPath` / `-MergedPath` / `-ExpectedLua` remain available. MOD-side CI must explicitly forward its resolved LuaJIT path. Runtime proof covers submitted sources & stubbed dependencies.

## LuaJIT pin and local manual installation

`assets/luajit-pin.json` pins commit `3bfb8fa4ab970b36d42d108ead04e92341c49998` & `LuaJIT 2.1.1795687819`, matching the MOD #439 build. Scanner checks exact version token with a five-second `-E -v` probe. Skill manifest covers the pin; `expectedSha256` stays `null`.

From the Skill repository root, run `pwsh -NoProfile -File scripts/Install-LuaJit.ps1` with Git & Visual Studio Build Tools (Desktop development with C++, MSVC x64/x86) on Windows, or Git, make & a C toolchain on Unix. `-ToolRoot` overrides the install root. Installer verifies HEAD & version, then publishes atomically. Consumers never run it.

Pass the absolute executable as `-LuaJitPath` & optionally absolute `install-receipt.json` as `-LuaJitReceiptPath` to New/Apply/Receipt, runner, gate or harness, incl. retries. Receipt binds the executable under `luajit/<commit>/` by version, commit & SHA-256. A files table binds exact companion inventory; older receipts omit it, leaving companions unchecked. Failed checks block, incl. receipts over 64 KiB. Results report `luajitIntegrity` as `none (no receipt supplied)` or, on success, `verified (receipt sha256 matches executable)` with executable hash prefix. Cached gate results omit the marker. Keep the receipt trusted; it verifies integrity only since installation. A hashing-to-launch gap (TOCTOU) remains. Location binding uses platform's case rule for the whole path; mixed case-sensitivity directory trees are unsupported. Receipt has no MOD #439 build provenance.

## Known limitations

- LF-to-CRLF restoration can block for named concatenation. OLD `return { a = { en = "E", ["zh-tw"] = [[A<LF>B]] .. "C" } }` & CRLF NEW `return { a = { en = "E" } }` illustrate it. `<LF>` is a literal line break inside a long string.
- LF-to-CRLF inline positional restoration can also block. OLD has `local rows = { a = {"E", "S", [[A<LF>B]]} }` & `generate_translation(rows, nil, nil, {"en", "zh-cn", "zh-tw"})`. CRLF NEW has `local rows = { a = {"E", "S"} }` & `generate_translation(rows, nil, nil, {"en", "zh-cn"})`.
- An inline positional row named `en` can block, e.g. `local rows = { en = {"E", "S"} }` followed by `generate_translation(rows, nil, nil, {"en", "zh-cn"})`.
- Constant concatenation needs valid UTF-8 per string operand. `en = "\195" .. "\164" .. 1` blocks even though the combined bytes encode `ä1`.
- If either input has an opaque call, New/Apply/Receipt compare full canonical tokens of each call-containing `en` or `zh-tw` expression in source order, bound to decoded path & field. This includes operands outside call parentheses & nested argument calls; other fields retain individual call records. Changes block with `opaque_call_sequence_changed`; call-free language values can be edited under prelude & survival checks. Unshadowed `Localize("loc_…")`, unshadowed literal-argument `string.format` & the proven numeric generator's `tostring(i)` are exempt only if both inputs lack opaque calls. Comments & whitespace are ignored.
- Equivalent expressions can block. Swapping fields in `return {k={en=string.format("%s",("E")),["zh-tw"]=string.format("%s",("E"))}}` changes bound call order. Comparison keeps parentheses, placing the argument outside the literal exemption.
- Static call coverage does not prove the host's get_mod/require callbacks or code outside the document. Exempt-call purity assumes unmodified standard bindings. Each input can run in a fresh Lua environment where, for example, `get_mod` installs a counting `string.format`.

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
- New/Apply/Receipt block with `get_mod_target_changed` for a changed, added or removed decoded target in `local mod = get_mod("…")`. They compare canonical prefix tokens through the last recognized early-return guard, or the unguarded binding. Comparison uses decoded strings (including long-string LF/CRLF normalization), ignores optional semicolons at recognized statement boundaries, & preserves statement & table field order. Reordering literal-only fields in an accumulator initialized before `get_mod` can block with `get_mod_prelude_changed` because later iteration can observe constructor order. Actual game target resolution stays unverified.
- Stripping the coverage fields & rehashing no longer bypasses checks (SYP-738). Other consumers must treat any result other than `document-proof-v2` as unverified.
- Runtime sidecar calls & arbitrary settings modules exceed static proof. A stale mood list can pass static checks despite differing from the game's `require()` result. MOD-side runtime comparison checks actual keys & values as a second layer.
- MOD PR #438 merged as `c8f055f`, adding LuaJIT load & per-key Traditional Chinese survival checks for comparable values. SYP-718 tracks its pending/unverified [acceptance cases](#concrete-follow-up-acceptance-cases).
- Follow-ups: runtime checks for `get_mod` target resolution, sidecars & dynamic values, the LuaJIT installer & #438 defense acceptance.
- 後續合併狀態、尚待驗收的防線與追蹤項目見[已知缺口登錄](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/main/docs/known-gap-register.json)及[裁決紀錄](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/main/docs/gap-decision-syp-700-pr70.md)。

## Controlled LuaJIT execution evidence

Controlled LuaJIT execution evidence can clear only `opaque_call_sequence_changed`, `opaque_expression_prelude_changed`, `document_prelude_unproven`, `uncovered_language_fields`, & `generated_prerequisite_opaque_expression`; all other reasons, incl. `unproven_source_fields`, remain. New blockers use `stage=execution-proof` & `humanDecision=null`. Full rules: docs/localization-execution-evidence.md
