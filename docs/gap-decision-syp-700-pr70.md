<!-- SPDX-FileCopyrightText: 2026 SyuanTsai -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# SYP-700／Skill #70 裁決紀錄

Decision: ACCEPT_WITH_CONDITIONS
Decider: Codex CLI（cd9df0e 最後一輪歷史裁決）
Decider-Independence: unverified
Gap-IDs: inline-locale-array, dynamic-mood-keys, numeric-string-concatenation, skill-local-luajit-installer
Applies-To: 0.7.1 + Unreleased SYP-700 changes
Conditions: 見「最後一輪裁決」及「裁決涵蓋範圍」。本檔作為四筆 P3 的追蹤紀錄。
Conditions-Status: pending
Evidence: ef55b9e 初期意見、cd9df0e LuaJIT 實載、PR #70 最終揭露及 b955d06 合併驗證。
Evidence-Location: 本檔「最後一輪裁決（cd9df0e）」、「PR #70 最終揭露」與「合併結果與驗證」。
Evidence-Verified: no
Dispositions:
  inline-locale-array: tracked-only @ 0.7.1 + Unreleased SYP-700 changes
  dynamic-mood-keys: tracked-only @ 0.7.1 + Unreleased SYP-700 changes
  numeric-string-concatenation: tracked-only @ 0.7.1 + Unreleased SYP-700 changes
  skill-local-luajit-installer: tracked-only @ 0.7.1 + Unreleased SYP-700 changes

## 初期兩份意見（ef55b9e）

| 欄位 | AGY CLI | Codex CLI |
| --- | --- | --- |
| `decider` | AGY CLI，放行（附條件）。 | Codex CLI，放行（附條件）。 |
| `independence` | 原文記錄獨立唯讀檢視。供應商、模型家族以及與實作者的異源身分為 `NOT VERIFIED`。 | 原文自述為 OpenAI 模型，記錄自行讀碼及重現。與實作者的異源身分依原文標為 `NOT VERIFIED`。 |

AGY 與 Codex 各自獨立讀碼取證。可查回的執行中繼資料不足以確認雙方與實作者的異源身分。依現行制度，這些歷史意見只供參考。

### 裁決輸入與範圍

`inputs` 為 Skill PR #70 的 `ef55b9e`、當時的 scanner／coverage／survival 與 Apply／Receipt 路徑、測試與案例，以及當時尚待確認的 MOD #438 防線。AGY 逐檔唯讀檢視分支與 main。Codex 讀取與乾淨 main `e13f343` 的相關差異，並以記憶體案例重現掃描和存續結果，用 LuaJIT 核對部分實際回傳值。

| 缺口 | 本次核對的行為 |
| --- | --- |
| A | 文件形狀辨識失敗後仍局部掃表，可能把沒掃到的 key 誤作來源已刪除。Codex 重現多變數宣告、括號回傳、複數回傳值及 helper 包裝回傳。 |
| B | `en`／`zh-tw` 運算式取得文字紀錄後，仍可能產生 `nil`、非字串或未盤點的內嵌語言欄位。 |
| C | 數字串接、LoadoutMonitor 的內聯語系列表與 vfx_swapper 動態 mood 鍵造成保守阻擋，可保留並追蹤。 |

`scope` 限於 `ef55b9e` 的合併審查及其具體條件。兩方均判定當時版本須修正、測試與重新審查後才可合併。這份回溯紀錄也供 SYP-718 的首批限制追蹤。

### 理由與共同放行條件

`rationale` 為文件範圍與最終 key 身分必須先有證據，才能確認刪除及繁中存續。兩份裁決皆支持有限語法的文件級允許清單，並允許把安全方向的 C 類誤擋列入追蹤。

`conditions` 為雙方共同要求的最低條件。

1. OLD、原始 NEW 與最終輸出都要落在可證明的文件級範圍。只支援有明確安全前置的單一頂層回傳表及經驗證的 #67 accumulator 形狀，其他格式 `BLOCKED`。只有完整盤點 NEW 才可標記 `deleted_in_new_source`。
2. 明確限制 `en`／`zh-tw` 的可接受運算式，阻擋無法證明的結構及會改變判定的前置變更。文件須交代允許清單與不透明呼叫的範圍。
3. New、Apply 與 Receipt 必須一致重建證據。補上 A、B 負向案例及既有受支援形狀的回歸測試，並以 LuaJIT 交叉比對實際 key 與翻譯值。略過必要測試不得算完整驗收。
4. 在 PR 描述與文件揭露支援範圍、`BLOCKED` 的人工處理方式和已知限制。追蹤內聯語系、動態 mood、數字串接與 #438 驗收。

### 各方追加發現

| 裁決者 | 額外發現及要求 |
| --- | --- |
| AGY CLI | #67 accumulator 中，括號內的賦值被當成表欄位而漏查；必須確認賦值確在直接的表建構器中。混合式 `mod:io_dofile` 與靜態翻譯表可能漏盤點，應 `BLOCKED`。LuaJIT 測試硬編碼個人本機路徑，須移除並提供可攜的執行方式。 |
| Codex CLI | 計算 key 在 Lua 執行後的身分可能跟掃描器不同，須證明實際 key 與碰撞結果，否則 `BLOCKED`。同表重複 key 可能覆蓋繁中，須證明最終有效值或阻擋。Codex 另明確要求重複 Apply 重建證據，舊 workset 重新產生後才取得新保證。 |

兩份意見同意縮限支援範圍，並要求修正及重審後再放行。AGY 補足 accumulator、載入器及測試環境條件，Codex 補足執行期 key 及覆寫邊界。本紀錄保留兩份意見的條件聯集。

## 最後一輪裁決（cd9df0e）

Codex 在 `cd9df0e` 作成決策 A，附具體已知限制與執行前提可合併 #70。該輪核對 HEAD、差異及當時 PR 文案，並以記憶體定向檢查及 LuaJIT 實載確認一個無聲 P2 的兩種反例。跨 key 重排與同一 key 內交換 `en`／`zh-tw` 欄位，都會因呼叫的共享狀態副作用，讓已有的 `zh-tw` 從字串變成 `nil`。兩例的欄位運算式及前置不變，coverage 與存續檢查通過，工具仍回報 `unchanged / NONE`。

裁決當時，覆蓋文件已交代語法與相依性保證的邊界，PR 文案仍缺少具體錯放行後果及 guard 執行前提。裁決者將重排在真實 MOD 的風險評為低但非零，要求在 PR 補強揭露後才放行。

`get_mod` guard 是另列的執行前提。變更 MOD 名稱後，工具仍可能判為 unchanged。以明確 stub 模擬取不到 MOD 時，`if not mod then return end` 使檔案未回傳翻譯表。實際 Darktide 載入能否取得目標 MOD，以及未回傳翻譯表會如何呈現，均為 `NOT VERIFIED`。

決策 A 的四項放行條件如下。

1. PR 明寫具體錯放行。含副作用的呼叫可能因欄位重排或其他呼叫變動使既有 `zh-tw` 變成 `nil`，掃描仍回報 `unchanged / NONE`。`en` 的呼叫也可能影響繁中。
2. 限定 v2 保證為受支援結構及運算式保存證據。依賴不透明呼叫時，另查副作用、共享狀態及外部依賴。使用提早返回 guard 時，確認 `get_mod` 能取得目標 MOD。
3. 當時 MOD #438 尚未合併或驗收，禁止當作現有補償保證。其動態 proxy 的警告或略過維持 `NOT VERIFIED`。
4. 保留真實 LuaJIT 編譯、v2 獨立重算及 legacy 標示。追蹤兩個重排反例與 `get_mod` 前提案例。

## PR #70 最終揭露

| 裁決 A 條件 | 最終 PR 說明所載內容 |
| --- | --- |
| 1. 具體錯放行 | 「已知限制」補上跨欄位共享狀態副作用的例子，說明重排後 `zh-tw` 可能變成 `nil` 且工具仍回報 `unchanged / NONE`，也交代這在真實 MOD 中仍有可能。「其他呼叫變動」與同一 key 內調換語言順序只列於「後續追蹤」。 |
| 2. 保證範圍與執行前提 | 「已知限制」將靜態覆蓋限定於受支援結構及運算式，並說明工具不驗證載入時 `get_mod` 能解析到目標 MOD。文案未明寫執行方須確認目標 MOD 可取得，也未列出執行方須檢查副作用、共享狀態及外部依賴的步驟。guard 前提驗證列於「後續追蹤」。 |
| 3. MOD #438 | 「已知限制」載明 #438 尚待合併與驗收，動態 proxy 警告或略過的比較不算存續通過。 |
| 4. 保留 gate 與追蹤 | 「變更」載明 LuaJIT 語法編譯、各階段重算與 legacy 標示。「後續追蹤」列出欄位與呼叫變動（含同一 key 內語言順序）及 `get_mod` guard 案例。 |

Receipt 保存個別 workset 的覆蓋率與存續證據，這項掃描器已知限制的揭露位置為 PR 說明及覆蓋文件。[PR #70 說明](https://github.com/SyuanTsai/Skill-Darktide-Translate/pull/70) · [合併版本覆蓋說明](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/skills/auto-update-darktide-mod/references/localization-coverage.md#known-limitations)

## 合併結果與驗證

Skill #70 合併為 `b955d06`。文件級允許清單、無法證明時的 `BLOCKED`、明確以 `-LuaJitPath` 傳入的 LuaJIT 語法編譯、v2 重算及 legacy 標示都保留在合併版本。硬編碼的本機 LuaJIT 路徑已移除。MOD #438 其後合併為 `c8f055f`，以 LuaJIT 實載逐 key 比對可比較的既有繁中。兩種重排樣本在該防線的阻擋結果、缺繁中欄位的 CI 負向驗收及必要檢查設定由 SYP-718 追蹤。[MOD #438](https://github.com/SyuanTsai/Warhammer-40-000-DARKTIDE-Mods/pull/438)

| Consumer gate | 結果 |
| --- | --- |
| [合併前 PR run 46223678074](https://github.com/SyuanTsai/Skill-Darktide-Translate/actions/runs/46223678074) | Linux、macOS、Windows 均通過。 |
| [合併後 b955d06 push run 46226326363](https://github.com/SyuanTsai/Skill-Darktide-Translate/actions/runs/46226326363) | Linux、macOS 通過，Windows 驗證逾時。 |

下表連到合併版本的測試原碼。InterT71 經由 [共用斷言](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L45) 觸及 New、Apply、重複 Apply 和 Receipt。InterT74 驗證 OLD、NEW 與最終輸出，包含 Apply／Receipt 對重新計算摘要的最終輸出仍會阻擋。兩次 CI 的個別案例執行結果為 `NOT VERIFIED`。

| 裁決者 | 放行前條件 | 最終版本證據 |
| --- | --- | --- |
| AGY CLI | 阻擋 #67 accumulator 透過 `_G` 的環境逃逸。 | [InterT71：global escape](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L897) |
| AGY CLI | 阻擋透過 `_ENV` 的環境逃逸。 | [InterT71：environment escape](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L898) |
| AGY CLI | 阻擋透過 `setfenv` 的環境逃逸。 | [InterT71：setfenv escape](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L899) |
| AGY CLI | 阻擋透過 `getfenv` 的環境逃逸。 | [InterT71：getfenv escape](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L900) |
| AGY CLI | 阻擋透過 `debug` 的環境逃逸。 | [InterT71：debug escape](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L901) |
| AGY CLI | 阻擋 `mod:add_global_localize_strings` 與其他未核准的頂層寫入或呼叫。 | [InterT71：global registration、unknown top call、unknown top write](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L894) |
| Codex CLI | Apply／Receipt 須拒絕無法證明身分的 computed key。 | [InterT74：computed key](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L923) |
| Codex CLI | Apply／Receipt 須拒絕無法證明最終值的重複 key。 | [InterT74：duplicate key](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L925) |
| Codex CLI | Apply／Receipt 須拒絕未證明的別名寫入。 | [InterT74：alias](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L939) |
| Codex CLI | Apply／Receipt 須拒絕未證明的提早回傳。 | [InterT74：early return](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L940) |
| Codex CLI | Apply／Receipt 須拒絕未證明的未知 helper。 | [InterT74：helper](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L941) |

## 裁決涵蓋範圍

| 登錄 ID | 原裁決依據 | 登錄處置 |
| --- | --- | --- |
| `inline-locale-array` | AGY 第 4 節 C.3、D.2 與 Codex 第 4 節允許保留 LoadoutMonitor 內聯語系的保守誤擋並追蹤。 | P3 僅登錄追蹤。 |
| `dynamic-mood-keys` | AGY 第 4 節 C.3、D.2 與 Codex 第 4 節列出 vfx_swapper 動態 mood 鍵的支援限制。 | P3 僅登錄追蹤。 |
| `numeric-string-concatenation` | AGY 第 4 節 C.3 與 Codex 第 4 節將數字串接列為安全方向的誤擋。 | P3 僅登錄追蹤。 |
| `luajit-pin-no-digest` | AGY 第 4 節 A.4 要求可攜的 LuaJIT 測試環境，Codex 第 4 節要求實載交叉驗證。原裁決未涵蓋建置產物摘要缺口。 | 未涵蓋 → `open`。 |
| `skill-local-luajit-installer` | AGY 第 4 節 A.4、C.4 要求移除個人路徑並揭露可攜的 LuaJIT 執行條件。Skill 本機安裝腳本是由這項要求延伸的安全方向限制。 | P3 僅登錄追蹤。 |
| `opaque-calls-and-get-mod-guard` | `cd9df0e` 決策 A 附具體限制允許 #70 合併。合併版本有 [前置變更阻擋測試](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L979) 與 [guard 靜態樣式測試](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L1003)。 | 兩個重排反例缺同一樣本的獨立阻擋證據，依現行制度為 P1、`open`。MOD #438 以 proxy 模擬 `get_mod`，遊戲載入前提另由 SYP-718 補證。 |
| `luajit-dynamic-proxy` | Codex 第 5 節觀察到 proxy 警告或略過，將該存續結果列為未驗證。原裁決未涵蓋此缺口的放行。 | 真實 MOD 的動態值寫法可觸發警告後略過，且未驗證獨立防線能阻擋同一案例，依現行制度為 P1、`open`。 |
| `mod-ci-missing-zh-tw` | AGY 第 4 節 D.1 與 Codex 第 4、5 節將 MOD #438 的 CI 防線驗收及必要檢查設定列為後續追蹤。原裁決未涵蓋此缺口的放行。 | 未涵蓋 → `open`。 |

四筆 `open` 缺口由 SYP-718 補齊證據與裁決。四筆 P3 的 `accepted` 僅表示已登錄追蹤。

## NOT VERIFIED

現有來源無法證實最後一輪裁決者的異源身分。PR 最終揭露仍缺部分操作條件，實際遊戲的 `get_mod` 前提與獨立防線的逐樣本阻擋證據也未確認。四筆 `tracked-only` 僅供 P3 追蹤。

`notVerified` 記錄各輪裁決及合併驗證中的證據缺口。

- **AGY CLI — NOT VERIFIED**：未執行 PowerShell、Pester、Repository 檢查或 GitHub Actions，InterT70 在 CI 的結果也未實測。未讀 MOD #438、其 CI、合併與必要檢查設定；未取得真實 MOD 的全量樣本分布、完整 Git diff／歷史及遠端 PR #70 文案。
- **Codex CLI — NOT VERIFIED**：未確認 MOD #438 的確切 HEAD、完整 CI、必要檢查設定與合併狀態。本機分支所見的 proxy 警告略過屬未驗證的存續結果。未執行完整 Pester 或 New → Apply → Receipt 端到端流程，也未驗證審查期間的未提交修改。原文保留異源模型／供應商獨立性的自我查證限制。
- **最後一輪 Codex — NOT VERIFIED**：實際 Darktide 能否取得目標 MOD、提早返回在遊戲中的結果，以及裁決者與實作者的異源身分。
- **最終版本證據 — NOT VERIFIED**：上表列出的個別 InterT71、InterT74 案例執行結果、LuaJIT 建置產物的預期摘要比對，以及獨立防線是否實際阻擋兩個重排樣本。
- **MOD #438 驗收 — NOT VERIFIED**：`c8f055f` 已合併。缺繁中欄位的 CI 負向驗收尚待完成，必要檢查設定尚未查證，動態 proxy 略過的比較結果仍待驗證。

## 複審輪次

| 家族（family） | 累計輪次 | PR | 審查版本 | 裁決者 | 當輪缺口與等級 |
| --- | --- | --- | --- | --- | --- |
| `localization-coverage` | 歷史輪次未確認 | Skill #70 | `ef55b9e` | AGY CLI、Codex CLI | 盤點與存續缺口 A、B；原文未依本制度逐項登錄分級。 |
| `localization-coverage` | 歷史最後一輪 | Skill #70 | `cd9df0e` | Codex CLI | `opaque-calls-and-get-mod-guard` 的重排反例，當時評為 P2。 |

歷史約八輪複審，曾發現表元素、數字常值、父表子欄位、術語替換例外、路徑安全 AST 與 inventory 雜湊等邊界。缺少一致的家族及分級紀錄，首次觸發停損的確切輪次為 `NOT VERIFIED`。

`reviewCondition` 為 SYP-718 完成對應驗收、Skill VERSION 變動、允許清單或防線更動，或同一家族觸發停損時複查。

相關文件與紀錄。[容納制度](known-gap-acceptance.md)、[缺口登錄](known-gap-register.json)、[覆蓋邊界](../skills/auto-update-darktide-mod/references/localization-coverage.md#known-limitations)。
