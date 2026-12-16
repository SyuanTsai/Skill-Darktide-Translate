<!-- SPDX-FileCopyrightText: 2026 SyuanTsai -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# 變更紀錄

## Unreleased

- SYP-743: the runtime game-source pin moves from game 1.13.4 (Aussiemon/Darktide-Source-Code `e46b892`) to 1.14.0 (`293af81`) with new file hashes for `color.lua`, `error.lua` and `input_utils.lua`, and the new `error.lua` globals `crash_with_callstack_hash` and `expand_error_source`. A live LuaJIT inventory run accepts only an executable whose SHA-256 matches its verified managed-install receipt, and the five recorded runtime fixtures (string-library and builtin inventories, recordings and host probes) must all name the same receipt-verified hash. The localization execution fixtures were regenerated with `tests/runtime/LuaLocalizationExecution.LuaJIT.ps1 -RegenerateFixtures` on the receipt-verified LuaJIT 2.1.1795687819 (commit `3bfb8fa`).

- SYP-992: UnitT206 asserts linear archive prefix indexing deterministically. `Assert-DesktopArchiveManifest` reports one `archive-prefix-index` observation (`entries`, prefix-index `probes`, distinct `prefixes`) through the observation-only `Write-PortableObservation` seam, which stays a no-op unless a test installs `$global:DarktideObservationSink`; validation results are unchanged. The test requires exactly 3N probes and 2N+1 prefixes for depth-3 entries at N = 2500 and 5000, and requires both counts to double exactly. Because a probe counter cannot see how much work one lookup does, UnitT206b parses `Assert-DesktopArchiveManifest` and requires that the per-component membership test is `$names.ContainsKey($key)` (or `TryGetValue`) and that every use of the prefix index inside that loop is a keyed call or indexer, rejecting `.Keys`/`.Values`/`.GetEnumerator()`, `foreach` over the index, pipelines, `Where-Object`/`ForEach-Object` and `-in`/`-contains`; a linear-search lookup fails it without touching any counter or timing. The 3 s wall-clock bound stays in CI (`GITHUB_ACTIONS` or `CI` = `true`) and becomes a 60 s hang detector locally.

- SYP-739: `luajit-pin-no-digest` (P2/open) is now tracked by backlog ticket SYP-993; SYP-739 is closed.

- SYP-943: mark `luajit-installer-junction-temp-cleanup` fixed by Skill PR #103 (merge d5f326d).

- SYP-739: every result that reports `luajitIntegrity` (New, Apply, Receipt, the runner localization/validate stages, and the candidate gate, including its not-evaluated and blocked outputs) now also reports `"luajitProvenance":"NOT VERIFIED (no independent build witness)"`. Existing fields and values are unchanged. The `luajit-pin-no-digest` register entry stays P2/open: `currentState` and `failClosedBoundary` now describe the CI-written receipt (post-install integrity only), `failureSamples` split build-input substitution (blocked by the checkout HEAD check; evidence is Mods PR #598 (merge be55f61), whose `scripts/test_env/tests/test_setup_luajit_head.py` runs the extracted `verify-head.sh` and the action's build step; `defenseEvidenceAppliesTo` names that merge and the LuaJIT pin commit) from post-build substitution before the receipt (platform trust root, no defense), `withinPromisedScope` is `false` (rationale cites `localization-coverage.md` lines 20 and 92), and the LuaJIT `actions/cache` key and PR cache scoping are recorded.

- SYP-943: `scripts/Install-LuaJit.ps1` cleans its temporary clone directory (`luajit-install-<id>`), staging directory and temporary files without ever deleting through a junction or symbolic link. A link nested inside one of them is unlinked as an entry and never followed, so its target keeps its contents; a temporary path that is itself a link or sits below one, or that cannot be removed, is kept and reported with `LuaJIT installer temporary path was kept: <path> (<reason>)` naming the exact path to delete manually, instead of being skipped silently. The warning never changes the install result. Install-path reparse-point guards are unchanged. New Pester cases build their junction fixtures under the git-ignored repo-local `.test-tmp/<random>` root (`.gitignore` matches Skill PR #101) and fail explicitly when a junction does not carry a directory and a file to its target. Register entry `luajit-installer-junction-temp-cleanup` stays open until this merges.

- SYP-944: local-only test fixes. InterT57 builds its junction fixture under a git-ignored repo-local `.test-tmp/<random>` root instead of TestDrive (Windows hosts can silently drop directory creation through junctions under `%TEMP%`), fails with `junction could not be created under <path>` when the junction is missing, points elsewhere, or does not carry writes, and removes the junction non-recursively before proving a target sentinel survived. InterT200 asserts deterministically, through an observation-only sink (`Write-PortableObservation`, a no-op unless a test installs `$global:DarktideObservationSink`), that the claim takes no lock wait and that every wait falls inside its measured stage window; the 5000 ms wall-clock fidelity bound stays in CI (`GITHUB_ACTIONS` or `CI` = `true`) and becomes a 60000 ms hang detector locally.

- SYP-737/SYP-738: mark `caller-ignores-coverage-assurance` fixed (Skill PR #100 merge 6914497, Mods PR #585 merge 65ccf4c, Mods pin bump PR #594 merge 91cda44). After the pin bump, all 39 SYP-737 probes were rerun on Skill pin 6914497: 39/39 BLOCKED with output identical to 36b83f3. `defenseEvidenceAppliesTo` for the four open P2 lint entries moves to that pin, and their tracking moves to SYP-991 (residual manual-PR gaps).

- SYP-738: legacy localization worksets are no longer accepted and must be regenerated; there is no migration path. `Apply-LocalizationWorkset.ps1` and `Test-LocalizationWorksetReceipt.ps1` refuse a workset without version 2 `old.coverage`/`new.coverage`, `new.coverageInputBase64` and `new.zhTwSurvival` (`Assert-LocalizationWorksetCoverageV2`), and one helper, `Assert-CoverageV2` in `LocalizationWorksetContract.psm1`, makes `mod-update.ps1` (New and Apply results) and `Test-ModUpdateCandidate.ps1` (Receipt result, including the registry and terminology variants) stop on any result that is not `coverageAssurance = document-proof-v2`, before AI review or Apply. New keeps producing v2. Release ordering: this Skill PR merges first; then the Mods pin bump PR moves the Skill pin to the merge commit, and the probe list is rerun on the new pin before that pin bump merges. `caller-ignores-coverage-assurance` stays `open` (progress recorded in `currentState`) until the Mods pin bump merges. The Python API adapter (`packages/darktide-translate`) applies the same rule through `require_coverage_v2` right after reading the workset, before any client or transport exists; one shared fixture set in `tests/fixtures/coverage-v2` keeps both runtimes' decisions identical. `scripts/Test-KnownGapRegister.ps1` now rejects unknown entry fields and allows `currentState` only as a non-empty string on `open` entries.

- SYP-737: mark `lint-proxy-length-and-io-dofile-generators` fixed by Mods PR #582 (merge c76587d), scoped to the forms enumerated in `scripts/localization_lint/tests/test_proxy.py` and the forms used by the 108 real localization files (lint suite OK: 147 tests at PR head 05862cc, 158 at merge c76587d; 0 hits). Register the P2/open `lint-length-scan-out-of-scope-flows` with its out-of-scope flows and a format-and-syntax-variant subcategory (V07-V19 and the round-30 and/or alias link, Codex 4938759773); every sample is probed BLOCKED by New-LocalizationWorkset at Skill pin 36b83f3. `lint-iterator-identity-and-native-iterator-bypass`, `lint-string-method-provenance-loss` and `lint-nested-positional-en-row` stay P2/open with `defenseStatus: verified-blocking`: the Skill scanner blocks their minimal repros on the automatic update path and Mods PR #583 blocks only newly introduced forms in manual PRs, so existing forms in manual PRs have no defense. Each affected entry records that the probes must be rerun and stay BLOCKED when SYP-738 bumps the Mods Skill pin.

- SYP-869: register `ovenproof-dynamic-localization-layout-blocked` (P3/open false-block, tracked by SYP-743). The Ovenproof's Scoreboard Plugin - Community Patch (Nexus 514) 1.15.1 localization file builds entries at runtime (a `languages` loop, `mod:original_require` of `ui_renderer`, helper functions), so the scanner correctly blocks it with `unsupported-localization-layout`; the pipeline stops, OLD zh-TW is untouched and no paid API is called. Until SYP-743 dynamic verification can build a workset for this file, its zh-tw updates go through a human PR that attaches lint results and the incremental strict summary's untouched unverifiable entries section, and any new Chinese term is confirmed with the user.

- SYP-870: register `game-new-mood-falls-back-to-english` (P1/open: no independent defense blocks the sample, so it is escalated to the user; related to SYP-743). VFX Swapper reads its mood list from the game at runtime, so a mood added by a game patch shows the English label in game; the pipeline cannot see game-side changes. Mods UnitT870 locks `DEFAULT_MOODS` to the real name table, and a listed mood without a name still blocks with `dynamic_list_mapping_incomplete`. Neither defense blocks a mood added by the game.

- SYP-868: `mod-update.ps1` publishes the allow-listed Another Scoreboard enemy registry (`scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies.lua`) as a second C2/C3 localization record (`role = enemy-registry`) beside the main file (`role = main`), bound to its raw NEW hash before C2 and to `apply.enemyRegistry` after Apply; any other NEW file key, registry path, OLD/NEW mismatch or missing registry receipt still fails closed before AI review or Apply. The Candidate Gate accepts that second record only when the workset carries the registry, binds records by role, and re-runs the receipt verifier on the published registry bytes so OLD zh-TW survival is re-proved.

- SYP-735: `scripts/Install-LuaJit.ps1` records each publication in `.luajit-install-transaction.json` (transaction id, backup name, previous and new file hashes, pending receipt) and recovers only that transaction, completing a published install or restoring its hash-verified backup; unowned backups, staging directories and temporary receipts are reported and kept. The receipt files table now covers every published file except the executable, the receipt merge keeps other fields' JSON tokens, and the Windows build rejects UNC or `^` source and temporary paths before building.

- SYP-735: `scripts/Install-TestEnvironment.ps1` now updates `install-receipt.json` under the same `.luajit-install.lock` as `scripts/Install-LuaJit.ps1`, re-reading the receipt, replacing only its `pester` or `powerShell` entry and writing it atomically, so a concurrent LuaJIT install is no longer overwritten; the register marks the four SYP-735 installer P2 gaps fixed and adds the open P3 `luajit-installer-junction-temp-cleanup`.

- SYP-739: mark `lint-comment-dynamic-prefix-false-block` and `lint-invalid-baseline-blocks-repair` fixed by Mods PR #580 (merge 00d998d). `luajit-pin-no-digest` stays open.

- SYP-832: `mod-update.ps1` blocked a workset that carries an enemy registry file (`enemy_registry_publication_unsupported`) before AI review or Apply; superseded by SYP-868.

- SYP-739: mark `lint-comment-dynamic-prefix-false-block` and `lint-invalid-baseline-blocks-repair` fixed by Mods PR #580 (merge 00d998d). `luajit-pin-no-digest` stays open.

- SYP-832 accepts the VFX Swapper (Nexus 678) upstream mood loop that places exactly `["zh-cn"] = "禁用" .. label,` between `en` and the private `zh-tw` field: the zh-cn field is proven by the loop shape and never written, and every other zh-cn spelling or position still blocks.

- SYP-832 accepts the Another Scoreboard (Nexus 1203) enemy registry loop, and only that MOD: each `specials`/`elites` entry of the sideloaded `AnotherScoreboard_enemies.lua` becomes a unit located in its literal `name` table, New/Apply/Receipt bind that second file, writeback touches only the `name` tables' `zh-tw` fields, and controlled execution binds the sideload and requires each label row to equal its name table.

- SYP-832 accepts one top-level accumulator alias `acc.NEW = acc.OLD` (Quick Look Card): the alias adds no unit, writeback edits only the target's literal table, and controlled execution maps the alias row to the target unit only when it equals the target row.

- SYP-832 accepts the exact native backend localization registration used by Solo Play: its literal native table becomes `backend` units that are written back in place, and controlled execution models `Managers.localization` only for that proven shape and checks the recorded backend strings against those units.

- SYP-795 proves narrow local string and table-member concatenations, `zh-cn` `Localize` concatenations, and last-write non-`zh-tw` duplicates within a localization unit while retaining value, prelude and collision guards.

- SYP-743 adds receipt-bound LuaJIT execution evidence, literal global localization writeback, and OLD/NEW/OUTPUT replay for worksets with opaque localization calls.

- SYP-743: add the `localization-blockers-v1` structured blocker and human-decision contract to localization workset output, and serialize stdout as single-line ASCII-only JSON with non-ASCII characters escaped.

- SYP-718：缺口登錄的追蹤單改指後續單 SYP-736／SYP-737／SYP-738／SYP-739，並登錄 `caller-ignores-coverage-assurance`（P2／open）。

- SYP-718：新增選用的 `-LuaJitReceiptPath`，以 install-receipt.json 驗證 LuaJIT 安裝後的完整性（commit、version、執行檔 SHA-256、位置綁定、files 表）；不提供時行為不變並標示「無完整性證據」。不 pin 全域二進位雜湊。
- SYP-718：缺口登錄更新 `luajit-dynamic-proxy`（MOD #444 之後仍 P1／open），並如實登錄三項新增殘留缺口。

- SYP-718：已知缺口登錄將內聯語系陣列、動態 mood 鍵與數字串接三項標為 fixed（Skill PR #73），附驗證證據；其餘項目維持原狀。
- SYP-718：缺口登錄更新 `mod-ci-missing-zh-tw`（附 MOD #443 證據，仍 open），並如實登錄三項殘留缺口。

- SYP-717：建立已知缺口分級、獨立裁決與停損制度，登錄 SYP-700 的八項限制，並加入登錄檢查與測試。

- SYP-700: require explicit `-LuaJitPath` and the MOD #439 LuaJIT pin; block missing or mismatched tools, document manual installation, and retain strict-mode-safe InterT52 fixtures.

- SYP-700：新增來源覆蓋率與 OLD 繁中逐 key 存續證據，Apply／Receipt 獨立重算；部分漏掃與未覆蓋的氛圍生成項目會阻擋。
- 氛圍清單對照可提供來源雜湊與候選譯名，缺項或英文 fallback 不再視為已完成翻譯；新增縮減 fixture、負面驗收及 LuaJIT 主檔載入斷言。

## 0.7.1

- 翻譯修正用盡且只剩文字問題時，依序採用相容的既有繁中或原始英文，並在術語審查記錄最後一次失敗原因與實際採用值。
- Lua、佔位符、格式參數、遊戲字串引用等結構問題仍會阻擋。

## 0.7.0

- 查詞疑義會列入術語審查。通過結構檢查與語意審查的譯文照常回填。若沒有可用譯文，依序採用相容的既有繁中或原始英文。
- 辨識未重綁的全域 Localize 別名，以及遊戲字串引用搭配中性標點或格式規格的運算式。仍有待譯內容且無法安全建立模板時，原樣保留上游內容並留下術語審查紀錄。
- 套用與收據驗證會拒絕改動 Lua 結構、格式參數或遊戲字串引用的譯文。
