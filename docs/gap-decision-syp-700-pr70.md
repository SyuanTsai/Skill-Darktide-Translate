<!-- SPDX-FileCopyrightText: 2026 SyuanTsai -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# SYP-700／Skill #70 裁決紀錄

Decision: ACCEPT_WITH_CONDITIONS

## 裁決者與獨立性

| 欄位 | AGY CLI | Codex CLI |
| --- | --- | --- |
| `decider` | AGY CLI，放行（附條件）。 | Codex CLI，放行（附條件）。 |
| `independence` | 原文記錄獨立唯讀檢視。供應商、模型家族以及與實作者的異源身分為 `NOT VERIFIED`。 | 原文自述為 OpenAI 模型，記錄自行讀碼及重現。與實作者的異源身分依原文標為 `NOT VERIFIED`。 |

AGY 與 Codex 各自獨立讀碼取證。異源身分須有來源與模型家族的證據。

## 裁決輸入與範圍

`inputs` 為 Skill PR #70 的 `ef55b9e`、當時的 scanner／coverage／survival 與 Apply／Receipt 路徑、測試與案例，以及當時尚待確認的 MOD #438 防線。AGY 逐檔唯讀檢視分支與 main。Codex 讀取與乾淨 main `e13f343` 的相關差異，並以記憶體案例重現掃描和存續結果，用 LuaJIT 核對部分實際回傳值。

| 缺口 | 本次核對的行為 |
| --- | --- |
| A | 文件形狀辨識失敗後仍局部掃表，可能把沒掃到的 key 誤作來源已刪除。Codex 重現多變數宣告、括號回傳、複數回傳值及 helper 包裝回傳。 |
| B | `en`／`zh-tw` 運算式取得文字紀錄後，仍可能產生 `nil`、非字串或未盤點的內嵌語言欄位。 |
| C | 數字串接、LoadoutMonitor 的內聯語系列表與 vfx_swapper 動態 mood 鍵造成保守阻擋，可保留並追蹤。 |

`scope` 限於 `ef55b9e` 的合併審查及其具體條件。兩方均判定當時版本須修正、測試與重新審查後才可合併。這份回溯紀錄也供 SYP-718 的首批限制追蹤。

## 理由與共同放行條件

`rationale` 為文件範圍與最終 key 身分必須先有證據，才能確認刪除及繁中存續。兩份裁決皆支持有限語法的文件級允許清單，並允許把安全方向的 C 類誤擋列入追蹤。

`conditions` 為雙方共同要求的最低條件。

1. OLD、原始 NEW 與最終輸出都要落在可證明的文件級範圍。只支援有明確安全前置的單一頂層回傳表及經驗證的 #67 accumulator 形狀，其他格式 `BLOCKED`。只有完整盤點 NEW 才可標記 `deleted_in_new_source`。
2. 明確限制 `en`／`zh-tw` 的可接受運算式，阻擋無法證明的結構及會改變判定的前置變更。文件須交代允許清單與不透明呼叫的範圍。
3. New、Apply 與 Receipt 必須一致重建證據。補上 A、B 負向案例及既有受支援形狀的回歸測試，並以 LuaJIT 交叉比對實際 key 與翻譯值。略過必要測試不得算完整驗收。
4. 在 PR 描述與文件揭露支援範圍、`BLOCKED` 的人工處理方式和已知限制。追蹤內聯語系、動態 mood、數字串接與 #438 驗收。

## 各方追加發現

| 裁決者 | 額外發現及要求 |
| --- | --- |
| AGY CLI | #67 accumulator 中，括號內的賦值被當成表欄位而漏查；必須確認賦值確在直接的表建構器中。混合式 `mod:io_dofile` 與靜態翻譯表可能漏盤點，應 `BLOCKED`。LuaJIT 測試硬編碼個人本機路徑，須移除並提供可攜的執行方式。 |
| Codex CLI | 計算 key 在 Lua 執行後的身分可能跟掃描器不同，須證明實際 key 與碰撞結果，否則 `BLOCKED`。同表重複 key 可能覆蓋繁中，須證明最終有效值或阻擋。Codex 另明確要求重複 Apply 重建證據，舊 workset 重新產生後才取得新保證。 |

兩份意見同意縮限支援範圍與附條件放行。AGY 補足 accumulator、載入器及測試環境條件，Codex 補足執行期 key 及覆寫邊界。本紀錄採條件聯集。對不透明呼叫，AGY 提出受限可保留或全面阻擋的方案，Codex 要求在允許清單中明確證明可接受形狀。

## 放行條件與最終版本證據

下表連到最終合併版本 `b955d06` 的測試原碼。InterT71 驗證阻擋及理由，並經由 [共用斷言](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L45) 觸及 New、Apply、重複 Apply 和 Receipt。InterT74 對 OLD、NEW、最終輸出分別驗證，包含 Apply／Receipt 對重新計算摘要的最終輸出仍會阻擋。這些條件在合併版本的實際測試執行結果為 `NOT VERIFIED`。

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
| `opaque-calls-and-get-mod-guard` | AGY 第 4 節 A.3 的 B-a、C.2 與 Codex 第 4 節容許在明定允許清單及揭露限制下保留受限呼叫。最終版本有 [前置變更阻擋測試](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L979) 與 [guard 靜態樣式測試](https://github.com/SyuanTsai/Skill-Darktide-Translate/blob/b955d06cabfa51e26f0951d2302ba7d343fb7023/tests/LocalizationCoverage.Tests.ps1#L1003)。 | P2 維持 `accepted`，限文件級允許清單及 OLD／NEW 前置 token 相同的範圍。欄位重排的副作用及 guard 的實載前提依 SYP-718 複查。 |
| `luajit-dynamic-proxy` | Codex 第 5 節觀察到 proxy 警告或略過，將該存續結果列為未驗證。原裁決未涵蓋此缺口的放行。 | 未涵蓋 → `open`。 |
| `mod-ci-missing-zh-tw` | AGY 第 4 節 D.1 與 Codex 第 4、5 節將 MOD #438 的 CI 防線驗收及必要檢查設定列為後續追蹤。原裁決未涵蓋此缺口的放行。 | 未涵蓋 → `open`。 |

三筆 `open` 缺口由 SYP-718 補齊證據與裁決。

## NOT VERIFIED

`notVerified` 保留兩份原始裁決當時的未驗證事項。

- **AGY CLI — NOT VERIFIED**：未執行 PowerShell、Pester、Repository 檢查或 GitHub Actions，InterT70 在 CI 的結果也未實測。未讀 MOD #438、其 CI、合併與必要檢查設定；未取得真實 MOD 的全量樣本分布、完整 Git diff／歷史及遠端 PR #70 文案。
- **Codex CLI — NOT VERIFIED**：未確認 MOD #438 的確切 HEAD、完整 CI、必要檢查設定與合併狀態。本機分支所見的 proxy 警告略過屬未驗證的存續結果。未執行完整 Pester 或 New → Apply → Receipt 端到端流程，也未驗證審查期間的未提交修改。原文保留異源模型／供應商獨立性的自我查證限制。
- **最終版本證據 — NOT VERIFIED**：上表引用的 InterT71、InterT74 有測試原碼，未取得 `b955d06` 的測試執行紀錄。LuaJIT 建置產物的預期摘要比對、欄位重排副作用的實載驗收與 `get_mod` guard 的實載前提仍待 SYP-718 補證。
- **MOD #438 驗收 — NOT VERIFIED**：`c8f055f` 已合併。缺繁中欄位的 CI 負向驗收尚待完成，必要檢查設定尚未查證，動態 proxy 略過的比較結果仍待驗證。

## 最終執行結果

依 SYP-700 後續交接，裁決條件已轉回 SYP-700 對話執行。`en`／`zh-tw` 改用允許清單，掃描器對無法證明的形式失敗關閉，移除 LuaJIT 測試硬編碼路徑。LuaJIT 由呼叫端以 `-LuaJitPath` 傳入，採 MOD #439 的 pinned 建置來源並驗證版本標頭。Skill #70 合併為 `b955d06`，MOD #438 合併為 `c8f055f`。未驗證的防線與 CI 設定由 SYP-718 補證。

`reviewCondition` 為 SYP-718 完成對應驗收、Skill VERSION 變動、允許清單或防線更動，或同一家族觸發停損時複查。

## 依制度回溯整理

| 制度 | SYP-700 對照 |
| --- | --- |
| 連續 N=3 輪獨立複審須停損 | 歷史上有約 8 輪複審，反覆出現表內元素、數字常值、父表子欄位、術語替換例外、路徑安全 AST 與 inventory 雜湊等邊界。歷史輪次未逐輪採用本制度的家族與等級欄位，無法精確回填首次觸發的輪次。 |
| 縮小範圍後才可附條件放行 | 最終以文件級失敗關閉與語言值允許清單定義可核對的支援範圍，記錄最終合併版本。 |
| 登錄與追蹤限制 | 將安全方向的誤擋與剩餘防線驗收納入 SYP-718；按樣本和預期結果複查。 |

相關文件與紀錄。[容納制度](known-gap-acceptance.md)、[缺口登錄](known-gap-register.json)、[覆蓋邊界](../skills/auto-update-darktide-mod/references/localization-coverage.md#known-limitations)。
