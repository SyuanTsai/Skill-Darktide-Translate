<!-- SPDX-FileCopyrightText: 2026 SyuanTsai -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Source coverage and Traditional Chinese survival

The immutable OLD/NEW contract adds `old.coverage`, `new.coverage` and `new.zhTwSurvival`. Coverage lists unit identities, unresolved fields, runtime prefixes, and recognition methods and counts for named language tables, positional arrays, direct assignments, numeric loops, literal helpers, literal-list loops and source-backed mood loops. Unconsumed language or opaque source fields block the entire workset, even when other units parse.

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

`assets/luajit-pin.json` inside the Skill uses the existing `schemaVersion: 1` / `luajit` configuration style. It pins commit `3bfb8fa4ab970b36d42d108ead04e92341c49998` and `expectedVersion: LuaJIT 2.1.1795687819`, matching MOD #439. The scanner checks `-E -v` before compilation, with a bounded five-second version probe and an exact version-token boundary. A matching banner is version evidence, not cryptographic proof of the build's source commit.

`expectedSha256` is explicitly `null`: #439 verifies checkout HEAD and the version banner, but supplies no portable expected binary digest. Its local installer records the actual build SHA-256 in `install-receipt.json`; that receipt hash is machine/build-specific and is not a universal pin. Cloud provenance is guaranteed by the #439 pinned build workflow (雲端由 #439 編譯保證). The Skill does not invent a binary hash or download/build LuaJIT. The pin contains no installation paths and is covered by the normal Skill source manifest.

For a local Windows installation:

1. Use the MOD #439 checkout containing `scripts/test_env/Install-LuaJIT.ps1`; verify its `config/test-environment.json` has the exact commit/version above.
2. Install Git and Visual Studio Build Tools with Desktop development with C++ and MSVC x64/x86 tools if needed.
3. From that MOD checkout, manually run `pwsh -NoProfile -File scripts/test_env/Install-LuaJIT.ps1`. Its default tool root is `F:\GitFile\AI-Test-Env`; it builds the pinned source, validates the banner, publishes atomically, and records the actual digest in the existing `install-receipt.json`.
4. Pass the resulting absolute `luajit/<commit>/luajit.exe` path with `-LuaJitPath` to New / Apply / Receipt or the harness. Check the installed banner and receipt; do not treat a tool's presence alone as coverage evidence.

No Skill-local installer is included in this change. Follow-up: provide a minimal local installation script aligned with Skill #71's validation, atomic installation, and `install-receipt.json` conventions. Skill #70 published this pin before MOD #438 merged as `c8f055f` and integrated reading the Skill pin on the MOD side.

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
