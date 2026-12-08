# Darktide Schema 15 API 翻譯

Skill 提供 Schema 15 API 翻譯資產，以及產生、套用工作集和驗證收據的 PowerShell 腳本。PowerShell 從 Skill 資產與工作集基準版本的 Mods 規則和詞彙表計算並驗證 `translationBinding`。

## Skill 檔案

下列路徑皆相對於 Skill 根目錄。

- `assets/api-translator-prompt.md`
- `assets/api-reviewer-prompt.md`
- `assets/api-translator-output.schema.json`
- `assets/api-reviewer-output.schema.json`
- `assets/api-translation.json`
- `assets/api-rules-manifest.json`

## 執行

在 repo 根目錄以已備妥的 Python 3.11+ 執行 `packages/darktide-translate/darktide_translate.py`，載入同 repo 的 `packages/claude-runner`。轉接器不隨 Skill 安裝，僅能在 repo 原始碼工作樹或 GitHub Actions 執行。

Codex 與 Claude 皆可從同一原始碼工作樹呼叫此 CLI。用同版本 PowerShell 套件產生工作集，執行後接續 `localization` 套用工作集並驗證收據。

轉接器先驗證 ready 的 Schema 15 工作集綁定，再讀狀態及快取。僅處理同為 `AI_REQUIRED` 與 `pending` 的項目，通過結構檢查與獨立語意審查才回填。

```text
python packages/darktide-translate/darktide_translate.py run
  --workset <localization-workset.json> --mods-root <Mods repo>
  --state <api-state.json> --cache-dir <run cache>
  --summary-out <run>/api-summary.json [--mode update|improve]
  [--gameplay-context <context.json>] [--max-items N] [--dry-run]
```

上例為單一指令，預設 `update`，修訂須明訂 `--mode improve`。正式呼叫由環境變數 `ANTHROPIC_API_KEY` 取用憑證。預演讀取工作集、狀態及快取，建立分批與詞彙切片，將估算寫入 JSON 與同目錄同名 Markdown 摘要。費用按版本化價格表換算，以 Console 帳單為準。

| 結束碼 | 意義 |
| --- | --- |
| 0 | 處理完成或預演完成。個別 BLOCKED 項仍待人工處理。 |
| 2 | 待送數超過單次上限。經人工確認可指定 `--max-items`。 |
| 3 | API 呼叫停止。檢視摘要後以同一路徑接續。 |
| 4 | 工作集、綁定、狀態、設定或路徑不符。 |
| 5 | 正式呼叫缺少環境憑證。 |

每個工作集由同一翻譯程序處理，狀態檔、快取及兩種摘要皆放 run 目錄。狀態的 `worksetSha256` 採工作集 `immutableContractSha256`，回填後可接續。API 中斷仍回填已通過項，當批 `api_failed` 可重試。其他 BLOCKED 項保留原工作集狀態，摘要列原因。

含待確認術語的譯文仍須通過結構檢查與獨立審查才可採用。JSON 頂層 `unknownTerms` 彙整已採用譯文，無項目為 `[]`。每筆含字串 `unitId`、`key`、`source`（工作集的 NEW 英文 Lua 表達式）、`translation`（回填的臺灣繁中 Lua 表達式）及字串陣列 `terms`。Markdown 的「待確認術語」列 key 與詞清單。

`needsLookupDefinition` 譯文通過結構檢查及審查即採用。查詞無可用譯文則標 BLOCKED（`lookup_text_missing`），不回填工作集或寫入快取。已驗證語法但無法安全模板化的運算式記 `reviewStatus: preserved`、`suggestedZhTwExpression: null`，由 Apply 和 Receipt 保留該筆 NEW 欄位的原始位元組。

JSON `termReviews` 沿用術語欄位，加 `reason` 與 `adoption`。原因可為 `needs_lookup_definition`、`max_corrections_reached` 或 `complex_expression`，`translation` 記實際採用或保留的 Lua 值。Markdown 的「待確認術語」列原因、待確認詞及採用值。

修正次數用盡標 BLOCKED（`max_corrections_reached`），不寫 Lua 或快取。查詞缺字或文字品質修正耗盡時，可依 NEW 繁中 → OLD 繁中 → 原英文列相容的 `fallbackCandidate`，附「未通過，僅供參考」與最後失敗原因。只供 JSON／Markdown 摘要及正常 BLOCKED 執行記錄查閱，禁止採用為核准譯文。同一綁定續跑不重送終止 BLOCKED 項。v0.7.0 已核准的回退紀錄通過相容性驗證可續用，且不回溯改寫。仍檢查 Lua、格式參數、遊戲字串引用、佔位符、色碼與換行等結構。

英文原文無外層雙引號時，審查前移除整段譯文多餘的外層雙引號。採用時在 JSON 摘要的 `warnings` 陣列加入一筆，含 `unitId` 和 `code: "unexpected_outer_double_quotes"`。

快取鍵含 NEW 英文、OLD 英文、OLD 繁中、NEW 繁中候選的 raw 值（缺項為 JSON null）、規則 SHA、詞彙表 SHA、模式及請求模型 ID。舊格式快取自然失效。只快取審查通過且翻譯、審查回應模型均相符的結果。以 PATH 中的 `luac -p` 或 LuaJIT 編譯檢查運算式。兩者皆缺時記 `luacAvailable: false` 於摘要，改由內建解析器驗證。

## 提供遊戲脈絡

待審單元須靠程式碼確認語意時，Mods 另建 JSON 傳給 `run --gameplay-context`，照錄工作集完整 `unitId`、`key`。候選須由已核實的 Mods commit 或 tree 代表，物件須在 `--mods-root` 本機可讀。標準壓縮檔更新可能無上游 Git 物件，可用候選原始位元組建本機 tree，內含完整 Mods repo 相對路徑。用既有 commit 時先核對 localization 及相關 runtime 與候選一致。工作集產生、回填及套用沿用原格式。

```json
{
  "version": 1,
  "candidateOid": "<40-character Mods commit or tree OID>",
  "localizationPath": "Warhammer 40,000 DARKTIDE/mods/ChatBlock/scripts/mods/ChatBlock/ChatBlock_localization.lua",
  "units": {
    "<exact workset unitId>": {
      "key": "auto_melee_swap_wait_for_reload_tooltip",
      "references": [
        {"path": "Warhammer 40,000 DARKTIDE/mods/ChatBlock/scripts/mods/ChatBlock/ChatBlock.lua", "startLine": 20, "endLine": 127}
      ]
    }
  }
}
```

路徑依核實的 Git 物件，行號從 1 起、含起迄。轉接器以 localization blob 的 SHA-256 核對工作集 `new.sha256`，再按單元 byte span 核對 NEW 英文原始運算式。每筆最多 4 段，合計最多 120 行、8 KiB。只接受工作集所選 MOD 子樹內的普通 Lua 檔。MOD 根目錄為 `Warhammer 40,000 DARKTIDE/mods/<name>` 或舊版 `mods/<name>`。摘錄限 runtime 檔、互不重疊，保留檔案未擷取的行。本機 Git blob 各限 1 MiB。JSON 限 256 KiB，只需版本、候選 OID、localization 路徑、單元識別及行號範圍。

ChatBlock #379 的來源是 Mods main `d4377f7af97c3aacd7eac66c5d2feddda765943f`，配合該版本的 tooltip 和 `ChatBlock.lua` 第 20–127 行。審查時應核對 `focus_lost()`、`ranged_reload_active()`、`auto_melee_swap_on_blocked(blocked)` 和 `HumanGameplay._input_active` hook。若裝填完成前關閉聊天、選單或 Steam 內嵌介面，或切回遊戲視窗，恢復角色操控會清除擱置的切換並保留遠程武器。若裝填完成時操控仍受阻，才會切換至近戰武器。接入 Mods 流程時，請從當次候選版本重新核對路徑與行號。

ChatBlock 該筆 tooltip 與脈絡檔所列單元須有有效證據。缺證據時維持 pending，摘要記 `gameplay_context_missing`。候選來源或範圍驗證失敗、reviewer 判定證據不足也維持 pending，分別記 `gameplay_context_invalid`、`gameplay_context_insufficient`。其他確實依賴遊戲行為的單元，reviewer 也可回報證據不足。脈絡檔整體格式錯誤或含未知單元，結束碼為 4。

須提供遊戲脈絡的單元通過審查才回填。查詞無可用譯文或修正耗盡時禁止文字回退，即使沿用同一狀態檔重跑。

摘錄只送對應單元的 reviewer 請求，狀態及快取以通過驗證的脈絡雜湊綁定審查結果。更正證據後用新 `--state` 路徑重跑。重審已回填項目則用含該筆 pending 單元的原始工作集。既有規則綁定照用。未完成的工作集若綁定舊 reviewer 資產，用現行規則另建工作集並保留歷史檔。

## 安全檢查

PowerShell 套用工作集與驗證收據時，比對完整 Lua token 序列、格式規格內容與順序、遊戲字串引用。欄位越界、結構或引用變動、收據不一致即停止套用或驗證。Mods 編排器發布前另對候選檔做 LuaJIT 語法檢查。

## 工作集綁定契約

```text
python packages/darktide-translate/darktide_translate.py binding
  --mods-root <Mods repo> --mode <update|improve> --mod-relative-path <POSIX path>
  --base-oid <workset baseOid>
```

新版工作集的 PowerShell 產生器、收據驗證器及 Python `run` 都從 `baseOid` 的 Git blob 讀取 Mods 規則和詞彙表。比對新版工作集時，`binding` 使用同一個 `--base-oid`。省略這個參數時，`binding` 會讀取 Mods 工作樹。

PowerShell 工作集產生器和收據驗證器從 Skill 資產讀取規則清單及模型設定。Python 使用相同資產，上述指令可輸出 `translationBinding` 供交叉驗證。兩端採用相同的位元組格式。

1. 使用 `modes` 與 `modFilter` 篩選 `files`。空值適用所有 MOD，有值時以 `modRelativePath` 的最後一個 POSIX 路徑元件做不區分大小寫的完整比對。
2. `repo` 選定 Skill 或 Mods repo 根目錄。由根目錄以 POSIX 相對 `path` 取檔並讀取原始位元組，保留 BOM、CRLF 與 LF。對每檔取小寫十六進位 SHA-256。
3. 依 `(repo, path)` 逐欄以 ordinal 遞增排序，形成 `rulesManifest` 列表。
4. 將每列組成 `repo<TAB>path<TAB>sha256<LF>`，最後一列也有 LF。整段以無 BOM 的 UTF-8 編碼，再算小寫十六進位 SHA-256，即 `rulesSha256`。
5. `glossarySha256` 是 Mods repo `Referneces/Translation.md` 原始位元組的 SHA-256。使用同一份已雜湊的位元組解析本次詞彙表。
6. 輸出 `bindingVersion: 1`、`mode`、設定檔的 `modelId`、`rulesSha256`、`glossarySha256` 及 `rulesManifest`。工作集產生器將整個物件納入不可變契約。若綁定缺少或與重算結果不符，執行以 4 結束。

回填只替換處置完成項目的 `reviewStatus` 與 `suggestedZhTwExpression` 值，保留原 JSON 的其餘位元組及 `immutableContractSha256`。PowerShell 契約對固定的工作集與單元欄位投影雜湊，兩個回填欄位在投影之外。JSON 及 Markdown 摘要應在工作集刪除前保留於 run 目錄，供 PR 內文取得。

## 離線測試

```text
python -m pytest packages/claude-runner/tests tests/python/darktide_api -q
```

設定 `DARKTIDE_MODS_ROOT` 可額外驗證真實詞彙表。整合測試使用合成工作集與假 transport。
