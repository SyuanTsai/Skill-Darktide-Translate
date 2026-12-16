<!-- SPDX-FileCopyrightText: 2026 SyuanTsai -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# 已知缺口容納制度

## 1. 原則

掃描器遇到無法辨識或證明的格式，一律回報 `BLOCKED` 並停止。流程不得猜測輸出或自動放行。對被擋下的個案，由獨立決策者明確決定是否放行，並記錄決策、依據及適用範圍。有疑慮或進入第 4 節的升級情形時，交由使用者處理。

AI 只能對已被擋下的具體個案裁決。掃描器必須如實保留 `BLOCKED` 結果，個案裁決也不得悄悄改寫掃描器規則。調整語法允許清單或放行規則時，走一般實作 PR 與審查。

Skill 主流程在 GitHub Actions 執行。MOD #439 解析固定版本的 LuaJIT，由呼叫端明確以 `-LuaJitPath` 傳入，流程不用環境變數傳入路徑。Skill #70 與 MOD #438（`c8f055f`）已合併，MOD 端以 LuaJIT 實載逐 key 比對可比較的既有繁中是否存續。缺繁中欄位的 CI 負向驗收尚待完成，必要檢查設定尚未查證，動態 proxy 略過的比對為 `NOT VERIFIED`，由 SYP-718 追蹤。掃描器與實載比對都只證明各自覆蓋的範圍，無法證明翻譯品質或任意函式的執行結果。

發現錯放行時，實作者或複審者須先將該個案人工標為 `BLOCKED`，記錄原始輸出與人工阻擋理由，再送獨立裁決。新發現的缺口首次登錄為 `open`。

## 2. 缺口分級

先判定方向。錯放行（`wrong-pass`）指漏報而讓流程繼續，分為無聲的 `silent`，以及有報錯或警告但訊息不實、或僅警告便略過的 `reported`。誤擋（`false-block`）維持安全方向。只要流程確實停止，即使文字訊息不實，也歸在安全方向。再依下表分級。

| 類型 | 等級 | 處置 |
| --- | --- | --- |
| 無聲錯放行，可由一般、非對抗的真實 MOD 寫法觸發，或位於承諾範圍內，或欠缺有效獨立防線 | P1 | 必修，不可容納。升級使用者。 |
| `reported` 錯放行，可由一般、非對抗的真實 MOD 寫法觸發，且欠缺有效獨立防線 | P1 | 必修，不可容納。升級使用者。 |
| 錯放行，須罕見或對抗性構造才觸發，或已有明確的 fail-closed 邊界與其他獨立防線，且未命中 P1 | P2 | 可附限制容納，須滿足第 3 節全部條件並取得明確裁決。 |
| 誤擋，或僅文字訊息不實且確實停止 | P3 | 僅登錄追蹤。放行具體被擋個案時須取得裁決。 |
| 防線本身尚未驗證（`unverified-defense`），例如 proxy 警告後略過 | 依實際影響分為 P1 或 P2 | 一律標示 `NOT VERIFIED`。只能容納明載限制的缺口，略過項目不得記為通過。 |

無聲錯放行命中上表任一 P1 條件即為 P1。即使需要罕見或對抗性構造，只要缺少獨立防線實際阻擋同一失敗樣本的證據，就依欠缺有效防線處理。仍符合 P2 的無聲錯放行須依第 3 節核對防線證據。

分級與容納資格分別核對。未命中 P1 的錯放行可維持 P2。若欠缺有效獨立防線，即使觸發條件罕見或待確認，也須保持 `P2/open`，等取得證據後再審查容納資格。

同一缺口若同時屬 `reported` 與 `unverified-defense`，分別評估後取較嚴等級，並保留防線的 `NOT VERIFIED` 標示。以 `unverified-defense` 登錄時，用 `continuesAfterWarning` 標明是否有錯誤或警告後仍繼續的情形，適用相同的 P1 規則。若有另一道已驗證且能阻擋該失敗情形的獨立防線，一併記錄其證據與適用範圍。

## 3. 容納條件

正式容納 P2 缺口須同時滿足下列四項並取得明確裁決。P3 僅登錄追蹤，放行具體個案時依第 4 節取得裁決。

1. **(a) 明確的 fail-closed 邊界。** 記錄可辨識的語法、輸入與證據。超出範圍即 `BLOCKED` 並交人工處理。
2. **(b) 至少一道其他獨立防線。** 所有 `accepted` P2 須填 `defenseStatus: verified-blocking`，以 `defenseEvidenceAppliesTo` 對應登錄的 `version` 或 `sample`。對無聲 P2，另須以獨立防線對同一失敗樣本實際執行並阻擋。用 `failureSamples` 列出所有失敗樣本，逐一在 `defenseEvidence` 記錄樣本、執行方式、阻擋結果及適用範圍。警告、略過、其他版本或輸入的結果及未驗證的防線均不得充作阻擋證據。
3. **(c) 可追溯的限制聲明。** 在 PR 描述及 Receipt 說清楚未支援的輸入、目前保證與需要人工處理的情形，並記錄位置。無聲 P2 須填 `prDisclosure` 及 `receiptDisclosure`。Receipt 不適用時以 `receiptNotApplicableReason` 記錄不適用理由。
4. **(d) 追蹤單。** 記錄 Jira key、具體樣本與預期結果，供後續修正及複查。

判斷順序如下。

1. 先根據實際輸出確認錯放行或誤擋。命中 P1 即停止，登錄缺口並升級使用者，修正後重新審查。
2. P3 可登錄追蹤。若要放行某次被擋的作業，保留原始阻擋證據，依第 4 節送獨立裁決。
3. P2 逐項核對 (a) 至 (d)。缺任何一項即不可容納；四項齊備才提交獨立裁決。
4. 放行前核對防線實證覆蓋容納的版本、樣本與範圍，並核對 PR 描述及 Receipt 的限制揭露位置或 Receipt 不適用理由。裁決同意且條件全數滿足後，記錄容納的範圍與版本。未滿足條件、`REJECT` 或仍有分歧時，保持阻擋。

## 4. 獨立裁決

裁決者可為使用者本人，或有可查回證據證明與實作者異源的 AI。記錄雙方供應商及模型家族、可查回的證據位置，以及裁決者如何獨立取證。只有 CLI 名稱、自述或獨立讀碼紀錄時，異源身分仍須查證。同源的意見標記「不滿足異源獨立」，來源或模型家族無法確認的意見標記 `NOT VERIFIED`。兩者僅供參考，保持阻擋，直到其他符合資格的裁決者或使用者作具名決定。

輸入須包含被擋下的個案與 `BLOCKED` 理由、版本與 commit、掃描器與測試輸出、已知缺口清單，以及其他防線的執行狀態。使用一般程式碼正確性、輸入驗證完整性與回歸風險描述樣本，避免以攻擊或漏洞利用作為表述方式。

裁決檔以一級標題起始。標題後第一個檔頭區塊以單行 `鍵: 值` 記錄 `Decision`、`Decider`、`Decider-Independence`、`Gap-IDs`、`Applies-To`、`Conditions`、`Conditions-Status`、`Evidence`、`Evidence-Location`、`Evidence-Verified`，每欄出現一次且非空。用逗號分隔此裁決實際涵蓋的 `Gap-IDs`，`Applies-To` 須與登錄的 `version` 完全一致。適用範圍以 commit 為版本時，兩欄填寫相同的 commit。同一區塊內加一行 `Dispositions:`，緊接著為每個 `Gap-IDs` 中的 ID 各寫一行，以兩個空格縮排，格式為 `<id>: accepted|open|tracked-only @ <Applies-To>`。正文須有 `## NOT VERIFIED` 章節，逐項寫出未驗證事項，或明載「無」。空白及只有 HTML 註解的清單項目視為無內容。

| 欄位 | 內容 |
| --- | --- |
| `Decision` | `ACCEPT`（放行）、`ACCEPT_WITH_CONDITIONS`（附條件放行）或 `REJECT`（不放行）。 |
| `Decider` | 具名裁決者，正文補充使用工具與各自意見。 |
| `Decider-Independence` | `heterogeneous`（已證明異源）、`same-source`（同源）、`unverified`（尚未確認）或 `user`（使用者具名決定）。 |
| `Gap-IDs`、`Applies-To`、`Dispositions` | 裁決實際涵蓋的登錄 ID、適用版本與逐筆處置。`accepted` 登錄需要 `accepted` 處置，既有 P3 僅追蹤時可用 `tracked-only`。`open` 登錄若有適用裁決，逐筆處置須為 `open`。 |
| `Conditions`、`Conditions-Status` | 放行條件或正文位置，以及 `completed`（全部已完成）或 `pending`（有條件尚未完成或未確認）。 |
| `Evidence`、`Evidence-Location`、`Evidence-Verified` | 裁決所據的證據摘要、可查回的非空位置，以及 `yes`（支持放行的證據已核對）或 `no`（證據欠缺或待核對）。 |
| `independence` | 與實作者的關係、來源與模型家族，以及獨立性聲明。 |
| `inputs` | 阻擋理由、版本／commit、輸出、缺口及其他防線的狀態。 |
| `rationale` | 支持裁決的已查證證據與理由。 |
| `notVerified` | 未實際執行或讀取的項目與原因，逐項標示 `NOT VERIFIED`。全部已查證時，記為無。 |
| `scope` | 適用個案、版本、commit 與支援範圍。 |
| `reviewCondition` | 觸發複查的版本、證據或範圍變更。 |

未實際執行或讀取的項目一律標示 `NOT VERIFIED`，不得以推測代替。這些項目不得成為放行的唯一依據，警告或略過也不得視作通過。

逐筆處置為 `accepted` 時，登錄檢查器要求 `Decider-Independence` 為 `heterogeneous` 或 `user`、`Conditions-Status` 為 `completed`，且 `Evidence-Verified` 為 `yes`。裁決者資格、條件或證據待確認時，缺口保持 `open` 且個案保持阻擋。審查者須到 `Evidence-Location` 核對實際證據。P3 的 `tracked-only` 僅表示已追蹤，仍須填齊同一檔頭，可如實記載 `same-source`、`unverified`、`pending` 或 `no`。個案放行須另取得符合上述條件的裁決。

多位合格裁決者的條件取聯集。任一位給出 `REJECT` 就保持阻擋，除非逐項處理持反對意見者的理由，並由使用者決定。仍有分歧時升級使用者。工具不可用時改找其他合格裁決者，無人可裁決時由使用者具名決定，並記下原因。對結論不確定、有疑慮或分歧、涉及 P1，或需改變承諾範圍時，都應升級使用者。

## 5. 缺口登錄

固定登錄位置為 [docs/known-gap-register.json](known-gap-register.json)。最外層為 `schemaVersion: 1` 與 `entries` 陣列。每筆必填 `id`、`title`、`direction`、`class`、`severity`、`status`、`trackingIssue` 和 `reviewCondition`，另依下表補上該類型的分級欄位。納入複審輪次時補上 `family`。`accepted` 另須填寫 `version`、`introducedIn`、`scope`、容納證據與 `decisionRef`。

| 欄位 | 內容 |
| --- | --- |
| `id`、`title`、`origin` | 唯一 ID、標題及發現缺口的 Jira／PR。 |
| `family` | 依共同根因或同一保證邊界指派的小寫連字號 slug，供停損時跨 PR 識別同一家族。 |
| `direction`、`class`、`severity` | `wrong-pass` 的類型限 `silent`、`reported`、`unverified-defense`，等級限 `P1`、`P2`。`false-block` 的類型只能是 `false-block`，等級只能是 `P3`。 |
| `continuesAfterWarning` | `unverified-defense` 必填布林值。報錯或警告後仍繼續時為 `true`，同時適用 `reported` 的分級條件。 |
| `trigger`、`defenseStatus` | `reported` 或 `continuesAfterWarning` 為 `true` 的 `unverified-defense` 兩欄必填，`silent + P2 + accepted` 也須填 `trigger`。`trigger` 為 `ordinary`（一般寫法）、`rare-or-adversarial`（罕見或對抗性構造）或 `unverified`（觸發條件待查）。`defenseStatus` 為 `verified-blocking`（已驗證有其他獨立防線能阻擋該情形）或 `missing-or-unverified`（缺有效防線或尚未驗證），所有 `accepted` P2 須為 `verified-blocking`。 |
| `withinPromisedScope` | 是否位於承諾範圍內。`silent + P2 + accepted` 必填布林值 `false`，並且 `trigger` 不得為 `ordinary`。其他項目可用 `null` 表示尚未確認或不適用。 |
| `defenseEvidenceAppliesTo` | 所有 `accepted` P2 必填，須完全符合該筆 `version` 或 `sample`。若用 `sample` 指定無聲 P2 的證據範圍，仍須逐一核對 `failureSamples`。其他項目可用 `null` 表示證據不適用或適用範圍尚未確認。 |
| `status` | `accepted`（現行範圍內容納）、`open`（待處理）、`fixed`（已驗證修正）或 `withdrawn`（撤回容納或範圍已移除）。 |
| `fixedIn`、`verification` | `fixed` 必填，分別記錄修正 commit 或版本，以及可查回的驗證結果位置。 |
| `introducedIn`、`version` | 首次適用的 PR 或版本描述，包含已知 commit。另填可與裁決核對的版本，包含適用的 Unreleased 變更。 |
| `scope`、`failClosedBoundary`、`independentDefenses` | 適用情境、停止邊界、獨立防線陣列。安全方向的 P3 可記錄現有 `BLOCKED` 行為。 |
| `failureSamples`、`defenseEvidence` | `silent + P2 + accepted` 必填。`failureSamples` 是失敗樣本識別或可查回位置的唯一字串陣列。`defenseEvidence` 是物件陣列，每筆都要有 `sample`（完全符合一個 `failureSamples` 值）、`execution`（實際執行方式）、`result`（須為 `blocked`）及 `scope`（證據適用的範圍）。每個失敗樣本至少有一筆對應證據。 |
| `limitDisclosure`、`trackingIssue` | PR 描述及 Receipt 的限制聲明位置，以及 Jira key。Receipt 不適用時，記錄 PR 描述位置與不適用理由。 |
| `prDisclosure`、`receiptDisclosure`、`receiptNotApplicableReason` | `silent + P2 + accepted` 必填 `prDisclosure`（PR 描述位置），並在 `receiptDisclosure`（Receipt 位置）和 `receiptNotApplicableReason`（不適用理由）中擇一填寫。 |
| `decisionRef` | 相對於 docs 目錄的裁決紀錄路徑。已記為 `accepted` 的既有 P3 可引用採相同格式的追蹤紀錄，範圍限於登錄追蹤。放行個案須另有裁決。 |
| `reviewCondition`、`sample`、`expected` | 複查條件、真實樣本或其縮減樣本、可觀察的預期結果。 |

第一次發現即以 `open` 登錄並開追蹤單，P2 具備正式容納依據後才轉為 `accepted`。既有 P3 的 `accepted` 表示已列入追蹤。每次 Skill 版本變動必須複查，追蹤項目完成、適用語法或防線改變、觸發停損時也須複查。驗證修正後記為 `fixed`，撤銷決定或移除範圍時記為 `withdrawn`，保留歷史及證據位置。原條件失效時轉回 `open` 並重新裁決。個案放行依第 4 節決定。

## 6. 停損規則

以登錄的 `family` 識別缺口家族。每輪在裁決檔的「複審輪次」表記錄該家族的累計輪次、PR、審查版本、裁決者、新缺口 ID 與等級，無新增也要記錄。接續 PR 引用前一份輪次表，沿用同一 `family` 及輪次，接著累計。若同一家族連續 N=3 輪獨立複審，每輪仍發現新 P1／P2，即停止逐洞補丁。三擇一處理。

1. 縮小承諾範圍，將可證明的輸入列入允許清單，其他輸入失敗關閉。
2. 在第 3 節允許的範圍內附限制放行，完成獨立裁決及登錄。P1 須先修正或縮限後重審。
3. 停止該案並保留審查紀錄。

SYP-700／Skill #70 歷經約 8 輪複審，逐步碰到表內元素、數字常值、父表子欄位、術語替換例外、路徑安全 AST 與 inventory 雜湊等邊界。最後收斂 `en`／`zh-tw` 值的允許清單，讓掃描器失敗關閉，再依具體已知限制放行。

## 7. 流程檢查

在主儲存庫執行 `pwsh -NoProfile -File scripts/Test-KnownGapRegister.ps1`。檢查器會彙整錯誤，失敗時以非零結束。它檢查 schema 與必填欄位，以及以下不變量。

- JSON 物件內欄位不可重複，`id` 唯一，`reviewCondition` 非空。項目只能使用已知欄位，未知欄位會被拒絕。`currentState` 只允許出現在 `open` 項目，記錄進行中的狀態，必須是非空字串；項目改為 `open` 以外的狀態時須一併移除。
- P1 不可為 `accepted`，方向、類型與等級須符合第 5 節。每個 `accepted` 項目都要有非空的 `version`、`introducedIn`、`scope`、`failClosedBoundary`、`independentDefenses`、`limitDisclosure`、`trackingIssue`、`sample`、`expected` 及 `decisionRef`。
- 一般寫法觸發且缺有效獨立防線的 `reported` 錯放行必須為 P1，包含與 `unverified-defense` 重疊的個案。所有 `accepted` P2 須有 `verified-blocking` 的防線及相符的 `defenseEvidenceAppliesTo`。`silent + P2 + accepted` 另須核對 `trigger`、`withinPromisedScope`、逐樣本阻擋證據、PR 揭露位置，以及 Receipt 位置或不適用理由。`fixed` 須填 `fixedIn` 與 `verification`。
- `trackingIssue` 符合 `^[A-Z]+-\d+$`。
- `decisionRef` 正規化後須指向 docs 目錄下的現有裁決檔。禁止絕對路徑、父目錄跳轉及 reparse point。裁決檔須有一級標題及第 4 節的檔頭欄位，`Gap-IDs` 須包含項目 ID，`Applies-To` 須符合項目的 `version`，`Dispositions` 須逐筆符合適用版本及登錄狀態。正文的 `## NOT VERIFIED` 須有非空文字或明載「無」。`accepted` 不得引用 `REJECT` 裁決。`accepted` 處置須經合格裁決者確認條件完成與證據，P3 `tracked-only` 依第 4 節只核對欄位格式與追蹤關聯。

Pester 由既有 consumer gate 探索 `tests/` 時執行相同檢查。檢查器驗證欄位、組合規則及檔案存在性。裁決者仍須核對失敗樣本是否列全、實際阻擋與修正驗證結果，以及揭露位置及不適用理由。

## 8. 追溯適用

首批登錄採用 SYP-700 留下的八項限制，由 SYP-718 追蹤。版本綁定 `0.7.1` 加上 Unreleased 的 SYP-700 變更，涵蓋三種語法誤擋、本機安裝、LuaJIT pin、不透明呼叫、proxy 警告及 #438 的 CI 驗收。

### 其他既有容納項目盤點

檢視覆蓋說明以外的 Skill references、README、發行文件及變更紀錄。`automation.md` 的 Known limitations 記錄封存格式與環境支援、鎖定殘留時的 `BLOCKED`／人工復原，以及合併後清理前提。這些屬既有作業邊界，找不到依此制度放行的個案。經檢視，目前無其他已容納限制。

## 9. 首個案例

SYP-700／Skill #70 的裁決、放行條件及合併結果見[裁決紀錄](gap-decision-syp-700-pr70.md)。八項限制各自的複查條件見[缺口登錄](known-gap-register.json)。
