<!-- SPDX-FileCopyrightText: 2026 SyuanTsai -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# 已知缺口容納制度

## 1. 原則

掃描器遇到無法辨識或證明的格式，一律回報 `BLOCKED` 並停止。流程不得猜測輸出或自動放行。對被擋下的個案，由獨立決策者明確決定是否放行，並記錄決策、依據及適用範圍。有疑慮或進入第 4 節的升級情形時，交由使用者處理。

AI 只能對已被擋下的具體個案裁決。掃描器必須如實保留 `BLOCKED` 結果，個案裁決也不得悄悄改寫掃描器規則。調整語法允許清單或放行規則時，走一般實作 PR 與審查。

Skill 主流程在 GitHub Actions 執行。MOD #439 解析固定版本的 LuaJIT，由呼叫端明確以 `-LuaJitPath` 傳入；流程不用環境變數傳入路徑。Skill #70 與 MOD #438 已合併，MOD 端以 LuaJIT 實載逐 key 比對既有繁中是否存續，作為不依賴 AI 的最後防線。掃描器與實載比對都只證明各自覆蓋的範圍，無法證明翻譯品質或任意函式的執行結果。對動態 proxy 略過的比對或尚未完成的 CI 驗收，依第 4 節標示。

## 2. 缺口分級

先判定方向。錯放行（`wrong-pass`）指漏報而讓流程繼續，分為無聲的 `silent`，以及有報錯或警告但訊息不實、或僅警告便略過的 `reported`。誤擋（`false-block`）維持安全方向。只要流程確實停止，即使文字訊息不實，也歸在安全方向。再依下表分級。

| 類型 | 等級 | 處置 |
| --- | --- | --- |
| 無聲錯放行，可由一般、非對抗的真實 MOD 寫法觸發，或位於已宣稱支援的語法範圍內，或沒有其他獨立防線 | P1 | 必修，不可容納。升級使用者。 |
| 錯放行，須罕見或對抗性構造才觸發，或已有明確的 fail-closed 邊界與其他獨立防線，且未命中 P1 | P2 | 可附限制容納，須滿足第 3 節全部條件並取得明確裁決。 |
| 誤擋，或僅文字訊息不實且確實停止 | P3 | 可容納，登錄與追蹤即可。放行具體被擋個案時仍須裁決。 |
| 防線本身尚未驗證（`unverified-defense`），例如 proxy 警告後略過 | 依實際影響分級，首批為 P2 | 一律標示 `NOT VERIFIED`。只能容納明載限制的缺口，略過項目不得記為通過。 |

符合 P1 任一條件的無聲錯放行優先歸 P1。若 P2 的條件無法齊備，也不得容納。

## 3. 容納條件

P2 必須同時具備下列四項。

1. **(a) 明確的 fail-closed 邊界。** 記錄可辨識的語法、輸入與證據。超出範圍即 `BLOCKED` 並交人工處理。
2. **(b) 至少一道其他獨立防線。** 說明它處理哪些結果，例如 MOD 端 LuaJIT 實載逐 key 繁中存續比對。防線的未驗證部分不得充作通過證據。
3. **(c) 可追溯的限制聲明。** 在 PR 描述及 Receipt 或相應文件中，說清楚未支援的輸入、目前保證與需要人工處理的情形，並記錄位置。
4. **(d) 追蹤單。** 記錄 Jira key、具體樣本與預期結果，供後續修正及複查。

判斷順序如下。

1. 先根據實際輸出確認錯放行或誤擋。命中 P1 即停止，登錄缺口並升級使用者，修正後重新審查。
2. P3 可登錄追蹤。若要放行某次被擋的作業，保留原始阻擋證據，依第 4 節送獨立裁決。
3. P2 逐項核對 (a) 至 (d)。缺任何一項即不可容納；四項齊備才提交獨立裁決。
4. 只在裁決同意且適用條件已滿足時，記錄容納的範圍與版本。未滿足條件、`REJECT` 或仍有分歧時，保持阻擋。

## 4. 獨立裁決

裁決者可為異源 AI（例如 AGY CLI 或 Codex CLI）、第二個獨立評估的 AI，或使用者本人。記錄裁決者與實作者的來源及模型家族（可確認時），並說明裁決如何獨立取得證據。若同源，明記「不滿足異源獨立」。來源或模型家族無法確認時列為 `NOT VERIFIED`，不得推定已滿足異源要求。

輸入須包含被擋下的個案與 `BLOCKED` 理由、版本與 commit、掃描器與測試輸出、已知缺口清單，以及其他防線的執行狀態。使用一般程式碼正確性、輸入驗證完整性與回歸風險描述樣本，避免以攻擊或漏洞利用作為表述方式。

裁決檔固定記錄下列欄位。檔頭的決策行用 `Decision: ACCEPT_WITH_CONDITIONS` 這類單行格式，未驗證事項放在 `## NOT VERIFIED`。

| 欄位 | 內容 |
| --- | --- |
| `decision` | `ACCEPT`（放行）、`ACCEPT_WITH_CONDITIONS`（附條件放行）或 `REJECT`（不放行）。 |
| `decider` | 裁決者、使用工具與各自意見。 |
| `independence` | 與實作者的關係、來源與模型家族，以及獨立性聲明。 |
| `inputs` | 阻擋理由、版本／commit、輸出、缺口及其他防線的狀態。 |
| `rationale` | 支持裁決的已查證證據與理由。 |
| `conditions` | 放行前必須滿足的條件與查核方式。 |
| `notVerified` | 未實際執行或讀取的項目與原因，逐項標示 `NOT VERIFIED`。全部已查證時，記為無。 |
| `scope` | 適用個案、版本、commit 與支援範圍。 |
| `reviewCondition` | 觸發複查的版本、證據或範圍變更。 |

未實際執行或讀取的項目一律標示 `NOT VERIFIED`，不得以推測代替。這些項目不得成為放行的唯一依據，警告或略過也不得視作通過。

多位裁決者的條件取聯集。任一位給出 `REJECT` 就保持阻擋，除非逐項處理持反對意見者的理由，並由使用者決定。仍有分歧時升級使用者。工具不可用時改找其他決策者，全數不可用則由使用者決定，並記下原因。對結論不確定、有疑慮或分歧、涉及 P1，或需改變承諾範圍時，都應升級使用者。

## 5. 缺口登錄

固定登錄位置是 Skill 內的 [references/known-gap-register.json](known-gap-register.json)。最外層為 `schemaVersion: 1` 與 `entries` 陣列。每筆必填下列欄位。

| 欄位 | 內容 |
| --- | --- |
| `id`、`title`、`origin` | 唯一 ID、標題及發現缺口的 Jira／PR。 |
| `direction`、`class`、`severity` | 方向為 `wrong-pass` 或 `false-block`，類型為 `silent`、`reported`、`false-block` 或 `unverified-defense`，等級為 `P1`、`P2` 或 `P3`。 |
| `status` | `accepted`（現行範圍內容納）、`open`（待處理）、`fixed`（已驗證修正）或 `withdrawn`（撤回容納或範圍已移除）。 |
| `introducedIn`、`version` | 首次適用的 Skill commit 與版本，包含適用的 Unreleased 變更。 |
| `scope`、`failClosedBoundary`、`independentDefenses` | 適用情境、停止邊界、獨立防線陣列。安全方向的 P3 可記錄現有 `BLOCKED` 行為。 |
| `limitDisclosure`、`trackingIssue` | PR 描述及 Receipt 或文件中的限制聲明位置，以及 Jira key。 |
| `decisionRef` | 相對於 Skill 根目錄的裁決紀錄路徑。只追蹤 P3 時，可引用採相同格式的登錄紀錄，範圍限定為容納缺口，且無須另請獨立裁決者。 |
| `reviewCondition`、`sample`、`expected` | 複查條件、真實樣本或其縮減樣本、可觀察的預期結果。 |

第一次發現即以 `open` 登錄並開追蹤單，具備容納依據後才轉為 `accepted`。每次 Skill 版本變動必須複查，追蹤項目完成、適用語法或防線改變、觸發停損時也須複查。驗證修正後記為 `fixed`，撤銷決定或移除範圍時記為 `withdrawn`，保留歷史及證據位置。原條件失效時轉回 `open` 並重新裁決。缺口的 `accepted` 狀態只表示容納該限制，個案仍依第 4 節決定。

## 6. 停損規則

同一 PR、同一缺口家族，若連續 N=3 輪獨立複審，每輪仍發現同一家族延伸的新 P1／P2，即停止逐洞補丁。每輪記錄審查版本、新缺口的家族與等級。三擇一處理。

1. 縮小承諾範圍，將可證明的輸入列入允許清單，其他輸入失敗關閉。
2. 在第 3 節允許的範圍內附限制放行，完成獨立裁決及登錄。P1 須先修正或縮限後重審。
3. 停止該案並保留審查紀錄。

SYP-700／Skill #70 歷經約 8 輪複審，逐步碰到表內元素、數字常值、父表子欄位、術語替換例外、路徑安全 AST 與 inventory 雜湊等邊界。最後收斂 `en`／`zh-tw` 值的允許清單，讓掃描器失敗關閉，再依具體已知限制放行。

## 7. 流程檢查

在主儲存庫執行 `pwsh -NoProfile -File scripts/Test-KnownGapRegister.ps1`。檢查器會彙整錯誤，失敗時以非零結束。它檢查 schema 與必填欄位，以及以下不變量。

- `id` 唯一，`reviewCondition` 非空。
- P1 不可為 `accepted`。每個 `accepted` 項目都要有非空的 `failClosedBoundary`、`independentDefenses`、`limitDisclosure` 和 `trackingIssue`，對應 (a) 至 (d)。
- `trackingIssue` 符合 `^[A-Z]+-\d+$`。
- `decisionRef` 指向存在的裁決檔，檔案須有合法的決策行及 `## NOT VERIFIED` 章節。

Pester 由既有 consumer gate 探索 `tests/` 時執行相同檢查。檢查器驗證登錄格式及檔案存在性。裁決依據、防線結果與限制聲明仍須依個案複核。

## 8. 追溯適用

首批登錄採用 SYP-700 留下的八項限制，由 SYP-718 追蹤。版本綁定 `0.7.1` 加上 Unreleased 的 SYP-700 變更，涵蓋三種語法誤擋、本機安裝、LuaJIT pin、不透明呼叫、proxy 警告及 #438 的 CI 驗收。

### 其他既有容納項目盤點

檢視覆蓋說明以外的 Skill references、README、發行文件及變更紀錄。`automation.md` 的 Known limitations 記錄封存格式與環境支援、鎖定殘留時的 `BLOCKED`／人工復原，以及合併後清理前提。這些屬既有作業邊界，找不到依此制度放行的個案。經檢視，目前無其他已容納限制。

## 9. 首個案例

SYP-700／Skill #70 的裁決、放行條件及合併結果見[裁決紀錄](gap-decision-syp-700-pr70.md)。八項限制各自的複查條件見[缺口登錄](known-gap-register.json)。
