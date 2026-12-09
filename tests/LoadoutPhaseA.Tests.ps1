# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Loadout Phase A：靜態單元層（無 runtime 證明）' {
    BeforeAll {
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationWorksetContract.psm1') -Force
        Import-Module (Join-Path $scripts 'LuaLocalizationExecution.psm1') -Force
        . (Join-Path $PSScriptRoot 'LoadoutPhaseA.Support.ps1')
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
    }
    # Scenario：Given 縮小的封閉語系三生成點，When 靜態掃描，Then 取得精確鍵及既有繁中。
    # Purpose：保護 common、def_、highlight_ 及數值產生器，不把原包等同於縮小 fixture。
    It 'UnitT10_封閉語系三生成點保留精確鍵與繁中' {
        $source = New-LoadoutReducedSource # Given
        $doc = Read-LoadoutStaticDocument $source # When
        # Then
        ($doc.units.key | Sort-Object) -join ',' | Should -BeExactly 'def_executioner,highlight_shout,new_option,player_Feats_order_1,player_Feats_order_2,player_Feats_order_3,player_Feats_order_4,title'
        (Get-LocalizationSourceCoverage -Document $doc).blockedReasons.Count | Should -Be 0
        ($doc.units | Where-Object key -CEQ 'def_executioner').positionalZhTwValue | Should -BeExactly '處'
        ($doc.units | Where-Object key -CEQ 'highlight_shout').positionalZhTwValue | Should -BeExactly '吼'
        ($doc.units | Where-Object key -CEQ 'title').zhTwExpression.raw | Should -BeExactly '"配裝監控"'
    }
    # Scenario：Given 每次單一無法證明的 locale 或參數，When 掃描，Then 拒絕完整覆蓋。
    # Purpose：避免三生成點任一參數錯誤或非封閉 locale 被默許。
    It 'UnitT20_拒絕非封閉語系及三生成點錯參 <Name>' -ForEach @(
        @{Name='動態語系'; From='local common_order = {"en","zh-cn"}'; To='local common_order = get_locales()'; Key='common'; Reason='generated_local_table_unproven'; Except='new_option'}
        @{Name='重複語系'; From='local common_order = {"en","zh-cn"}'; To='local common_order = {"en","en"}'; Key='new_option'; Reason='duplicate_generated_locale'; Except='new_option'}
        @{Name='缺英文'; From='local common_order = {"en","zh-cn"}'; To='local common_order = {"fr","zh-cn"}'; Key='new_option'; Reason='missing_en_source_expression'; Except='new_option'}
        @{Name='common錯參'; From='generate_translation(common,nil,nil,common_order)'; To='generate_translation(common,nil,nil,unknown_locale)'; Key='common'; Reason='generated_local_table_unproven'; Except='new_option'}
        @{Name='talents錯前綴'; From='generate_translation(def_abb,"def_","",locale_order)'; To='generate_translation(def_abb,unknown_prefix,"",locale_order)'; Key='def_abb'; Reason='generated_key_affix_not_literal'; Except='def_executioner'}
        @{Name='notable錯後綴'; From='generate_translation(highlights,"highlight_","",locale_order)'; To='generate_translation(highlights,"highlight_",unknown_suffix,locale_order)'; Key='highlights'; Reason='generated_key_affix_not_literal'; Except='highlight_shout'}
    ) {
        $reference = Read-LoadoutStaticDocument (New-LoadoutReducedSource)
        $source = Set-LoadoutSingleMutation -Source (New-LoadoutReducedSource) -From $From -To $To # Given
        $doc = Read-LoadoutStaticDocument $source # When
        $blocked = @($doc.units | Where-Object blockedReason) # Then
        $blocked.Count | Should -Be 1
        $blocked[0].key | Should -BeExactly $Key
        $blocked[0].blockedReason | Should -BeExactly $Reason
        Assert-LoadoutControlUnits -Reference $reference -Actual $doc -ExceptKeys @($Except)
    }
    # Scenario：Given 既有 parser 認可的歷史 loader，When 掃描，Then 暴露三條件單元及精確路徑。
    # Purpose：鎖定現有可觀測 seam；my_nt 僅作歷史形狀控制組，不當成正確原包。
    It 'UnitT30_歷史形狀控制組暴露精確路徑與三條件單元' {
        $source = New-LoadoutReducedSource -Loader -LegacyRecognizedCondition # Given
        $doc = Read-LoadoutStaticDocument $source # When
        Assert-LoadoutLoaderEvidence $doc # Then
        Assert-LoadoutControlUnits -Reference (Read-LoadoutStaticDocument (New-LoadoutReducedSource)) -Actual $doc
    }
    # Scenario：Given 歷史控制組單一邊界變動，When 掃描，Then 不能把三呼叫標為可略過。
    # Purpose：保護未知 locale、讀寫模式、MOD 身分、路徑及三前綴的閉鎖行為。
    foreach ($shape in @(@{Shape='OLD'; Legacy=$true}, @{Shape='NEW'; Legacy=$false})) {
    # Scenario：Given 同形狀 loader 正例與一處擾動，When 掃描，Then 僅合法正例可取得條件標記。
    # Purpose：NEW 正例仍缺失時本案例先維持 Red，不把未執行的 NEW 變異斷言算為綠燈。
    $loaderCases = @(
        @{Name='未知locale'; From='local lid = mod.lid'; To='local lid = unknown_locale'}
        @{Name='寫入'; From='".lua","r"'; To='".lua","w"'}
        @{Name='其他MOD'; From='get_mod("LoadoutMonitor")'; To='get_mod("Other")'}
        @{Name='替換精確路徑'; From='LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization_'; To='LoadoutMonitor/scripts/mods/Other/LoadoutMonitor_localization_'}
        @{Name='common錯參'; From='generate_translation(my_lid.common,nil,nil,lid)'; To='generate_translation(my_lid.common,nil,nil,other)'}
        @{Name='talents錯前綴'; From='my_lid.talents,"def_"'; To='my_lid.talents,"other_"'}
        @{Name='notable錯前綴'; From='my_lid.notable,"highlight_"'; To='my_lid.notable,"other_"'}
    )
    foreach ($loaderCase in $loaderCases) { $loaderCase.Legacy = $shape.Legacy }
    # Scenario：Given 同形狀正例可辨識且單處擾動，When scanner 掃描，Then 精確阻擋三呼叫。
    # Purpose：先驗正例，避免未支援 NEW 時負例誤綠。
    It "UnitT40_$($shape.Shape)拒絕loader邊界變動 <Name>" -ForEach $loaderCases {
        $positive = Read-LoadoutStaticDocument (New-LoadoutReducedSource -Loader -LegacyRecognizedCondition:$Legacy)
        Assert-LoadoutLoaderEvidence $positive # Given：先確認同形狀正例；NEW 目前預期在此 Red。
        $source = Set-LoadoutSingleMutation -Source (New-LoadoutReducedSource -Loader -LegacyRecognizedCondition:$Legacy) -From $From -To $To
        $doc = Read-LoadoutStaticDocument $source # When
        @($doc.units | Where-Object conditionalZhTwSidecar).Count | Should -Be 0 # Then
        $expected = @(Get-LoadoutConditionalKeys | ForEach-Object { $_.Replace($From,$To) } | Sort-Object -CaseSensitive)
        $blocked = @($doc.units | Where-Object blockedReason -CEQ 'unsupported_generated_localization_call')
        ($blocked.key | Sort-Object -CaseSensitive) -join "`n" | Should -BeExactly ($expected -join "`n")
        Assert-LoadoutControlUnits -Reference $positive -Actual $doc
    }
    }
    # Scenario：Given 正確 NEW myl_nt 形狀，When 標準發現執行 scanner，Then 應暴露精確證據。
    # Purpose：把目標行為 Red 納入標準發現，後續實作完成後持續保護 NEW 正例。
    It 'UnitT45_NEW正確myl_nt應提供精確條件鍵與繁中' {
        $source = New-LoadoutReducedSource -Loader # Given
        $doc = Read-LoadoutStaticDocument $source # When：只用明示的靜態 compile double
        $doc.documentBlockedReasons | Should -Not -Contain 'syntax_unverified_luajit_unavailable'
        Assert-LoadoutLoaderEvidence $doc # Then：目前因 path=null 而 Red
        Assert-LoadoutControlUnits -Reference (Read-LoadoutStaticDocument (New-LoadoutReducedSource)) -Actual $doc
    }
    # Scenario：Given NEW loader 的條件識別字改成 my_nt／myl_nt 以外的名稱，When 掃描，Then 不得暴露 sidecar 路徑或條件單元。
    # Purpose：確保 scanner 只接受兩個精確守衛名稱，不放寬為任意識別字。
    It 'UnitT46_loader條件識別字僅接受my_nt或myl_nt <Name>' -ForEach @(
        @{Name='my_ntx'; To='if my_ntx then'}
        @{Name='myl_nt2'; To='if myl_nt2 then'}
        @{Name='mylnt'; To='if mylnt then'}
        @{Name='大小寫Myl_nt'; To='if Myl_nt then'}
    ) {
        $source = Set-LoadoutSingleMutation -Source (New-LoadoutReducedSource -Loader) -From 'if myl_nt then' -To $To # Given
        $doc = Read-LoadoutStaticDocument $source # When
        $doc.zhTwSidecarPath | Should -BeNullOrEmpty # Then
        @($doc.units | Where-Object conditionalZhTwSidecar).Count | Should -Be 0
        $blocked = @($doc.units | Where-Object blockedReason -CEQ 'unsupported_generated_localization_call')
        ($blocked.key | Sort-Object -CaseSensitive) -join "`n" | Should -BeExactly ((Get-LoadoutConditionalKeys) -join "`n")
    }
    # Scenario：Given 主檔第一個敘述是未加 guard 的自身 get_mod，When 取得執行身分，Then 只在精確形狀下回傳字面名稱。
    # Purpose：DMF 會先建立 MOD 再載入其 localization；其他位置、被宣告或改寫的 get_mod、非字面名稱都不得取得身分。
    It 'UnitT47_未加guard自身get_mod執行身分 <Name>' -ForEach @(
        @{Name='第一個敘述'; Source="local mod = get_mod(`"LoadoutMonitor`")`nmod.lid = `"en`"`nreturn {}"; Expected='LoadoutMonitor'}
        @{Name='既有guard形狀'; Source="local mod = get_mod(`"Guarded`")`nif not mod then return end`nreturn {}"; Expected='Guarded'}
        @{Name='非第一個敘述'; Source="local x = 1`nlocal mod = get_mod(`"LoadoutMonitor`")`nreturn {}"; Expected=$null}
        @{Name='get_mod被宣告'; Source="local mod = get_mod(`"LoadoutMonitor`")`nlocal get_mod = nil`nreturn {}"; Expected=$null}
        @{Name='get_mod被改寫'; Source="local mod = get_mod(`"LoadoutMonitor`")`nget_mod = nil`nreturn {}"; Expected=$null}
        @{Name='get_mod函式宣告'; Source="local mod = get_mod(`"LoadoutMonitor`")`nfunction get_mod() end`nreturn {}"; Expected=$null}
        @{Name='非字面名稱'; Source="local mod = get_mod(name)`nreturn {}"; Expected=$null}
        @{Name='綁定名不是mod'; Source="local m = get_mod(`"LoadoutMonitor`")`nreturn {}"; Expected=$null}
    ) {
        $actual = Get-LuaExecutionSelfModIdentity $Source # When
        # Then：身分以 UTF-8 位元組十六進位編碼，與既有 guard 形狀一致。
        $expectedIdentity = if ($null -ne $Expected) { [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($Expected)) }
        $actual | Should -BeExactly $expectedIdentity
    }
    # Scenario：Given Loadout 原生 sidecar loader 形狀與單處擾動，When 掃描，Then 只有精確形狀記錄原生 loader 證明。
    # Purpose：受控執行只能在 Mods.lua.io 與 _io 皆被限定在精確初始化與單一 open 呼叫時，綁定缺檔探測。
    It 'UnitT48_原生sidecar loader證明 <Name>' -ForEach @(
        @{Name='精確形狀'; From=$null; To=$null; Expected=$true}
        @{Name='Mods再次引用'; From='local _io = Mods.lua.io'; To="local _io = Mods.lua.io`nlocal other_io = Mods"; Expected=$false}
        @{Name='_io額外使用'; From='local lid = mod.lid'; To="local lid = mod.lid`nlocal probe = _io"; Expected=$false}
        @{Name='loader外io_dofile參照'; From='local _io = Mods.lua.io'; To="local _io = Mods.lua.io`nlocal loader = mod.io_dofile"; Expected=$false}
    ) {
        $source = New-LoadoutReducedSource -Loader # Given
        if ($null -ne $From) { # 只在單一位置之後追加一段，原敘述保留。
            ([regex]::Matches($source, [regex]::Escape($From))).Count | Should -Be 1
            $source = $source.Replace($From, $To)
        }
        $doc = Read-LoadoutStaticDocument $source # When
        # Then：正例同時保留既有路徑與 locale 綁定證據；負例不得出現原生 loader 證明。
        $doc.zhTwSidecarPath | Should -BeExactly 'LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization_zh-tw.lua'
        $doc.zhTwSidecarLocaleBindingProven | Should -BeTrue
        [bool]$doc['zhTwSidecarNativeLoaderProven'] | Should -Be $Expected
    }
    # Scenario：Given 原生 loader 文件與單一不成立條件，When 推導受控執行環境，Then 只有全部成立才綁定 locale 與缺檔路徑。
    # Purpose：缺檔證明、locale 綁定、原生 loader 與路徑形狀任何一項不成立，都不得綁定 Managers 或 Mods。
    It 'UnitT49_受控執行環境只在精確證明下綁定 <Name>' -ForEach @(
        @{Name='全部成立'; Absent=$true; Field=$null; Value=$null; Expected=$true}
        @{Name='未驗證缺檔'; Absent=$false; Field=$null; Value=$null; Expected=$false}
        @{Name='locale綁定未證明'; Absent=$true; Field='zhTwSidecarLocaleBindingProven'; Value=$false; Expected=$false}
        @{Name='原生loader未證明'; Absent=$true; Field='zhTwSidecarNativeLoaderProven'; Value=$null; Expected=$false}
        @{Name='路徑跳脫'; Absent=$true; Field='zhTwSidecarPath'; Value='../LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization_zh-tw.lua'; Expected=$false}
        @{Name='非繁中sidecar'; Absent=$true; Field='zhTwSidecarPath'; Value='LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization_en.lua'; Expected=$false}
    ) {
        $doc = Read-LoadoutStaticDocument (New-LoadoutReducedSource -Loader) # Given
        if ($null -ne $Field) { if ($null -eq $Value) { $doc.Remove($Field) } else { $doc[$Field] = $Value } }
        $environment = Get-LocalizationExecutionHostEnvironment -Document $doc -SidecarAbsenceVerified $Absent # When
        if ($Expected) { # Then
            ($environment | ConvertTo-Json -Compress) | Should -BeExactly '{"locale":"zh-tw","absentFiles":["./../mods/LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization_zh-tw.lua"]}'
        } else { $environment | Should -BeNullOrEmpty }
    }
    # Scenario：Given 受控執行的 locale 與缺檔路徑，When 建立執行封包，Then 合法值寫入封包尾端，非法值在啟動執行前失敗。
    # Purpose：driver 只能收到形狀合法的 locale 與 ./../mods/ 下不含 . 或 .. 片段、副檔名 .lua 且不重複的路徑。
    It 'UnitT49b_執行封包的locale與缺檔路徑 <Name>' -ForEach @(
        @{Name='合法'; Locale='zh-tw'; Absent=@('./../mods/A/scripts/mods/A/A_localization_zh-tw.lua'); Failure=$null}
        @{Name='locale大寫'; Locale='ZH-TW'; Absent=@('./../mods/A/scripts/mods/A/A_localization_zh-tw.lua'); Failure='execution_invalid_binding'}
        @{Name='路徑上層跳脫'; Locale='zh-tw'; Absent=@('./../mods/../A/A_localization_zh-tw.lua'); Failure='execution_invalid_binding'}
        @{Name='路徑非mods根'; Locale='zh-tw'; Absent=@('./../other/A/A_localization_zh-tw.lua'); Failure='execution_invalid_binding'}
        @{Name='非lua'; Locale='zh-tw'; Absent=@('./../mods/A/A_localization_zh-tw.txt'); Failure='execution_invalid_binding'}
        @{Name='重複路徑'; Locale='zh-tw'; Absent=@('./../mods/A/a.lua','./../mods/A/a.lua'); Failure='execution_invalid_binding'}
    ) {
        . (Join-Path $PSScriptRoot 'LocalizationExecutionFixtureSupport.ps1')
        $captured = [Collections.Generic.List[object]]::new()
        $engine = { param($Driver, $InputSha256, [byte[]] $Packet, $RunProcess) $captured.Add($Packet); @{ failure = 'execution_test_stop' } }.GetNewClosure()
        Set-LocalizationExecutionTestContext -Engine $engine # Given：只擷取封包，不宣稱 runtime 結果。
        try {
            $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes("local mod = get_mod(`"A`")`nreturn {}")) -Locale $Locale -AbsentFiles $Absent # When
        } finally { Set-LocalizationExecutionTestContext -Engine $null }
        $codes = @($run.blockers | ForEach-Object { $_.code })
        if ($null -eq $Failure) { # Then
            $codes | Should -Be @('execution_test_stop')
            $lines = [Text.Encoding]::ASCII.GetString($captured[0]).TrimEnd("`n").Split("`n")
            $hex = { param($v) [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($v)) }
            # The trailing zeros are the empty game-text ID and font-definition lists (Markers rules).
            ($lines[-6..-1] -join '|') | Should -BeExactly ('1|' + (& $hex 'zh-tw') + '|1|' + (& $hex $Absent[0]) + '|0|0')
        } else {
            $captured.Count | Should -Be 0
            $codes | Should -Be @($Failure)
        }
    }
    # Scenario：Given 主檔同目錄的成員、sidecar 與非 Lua 檔，When 由暫存或不可變 Git tree 取得 io_dofile 側載，Then 只綁同目錄 Lua 成員且 OLD 只讀 tree。
    # Purpose：側載以 DMF 路徑與 SHA-256 綁定；主檔、各語系 sidecar、非 .lua、子目錄與無 io_dofile 的文件都不得綁定。
    It 'UnitT51_io_dofile側載來源 <Name>' -ForEach @(
        @{Name='暫存'; Kind='staged'; IoDofile=1; Main='scripts/mods/LoadoutMonitor/LoadoutMonitor_localization.lua'; Expected='LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_lookup,LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_lobby'}
        @{Name='不可變tree'; Kind='tree'; IoDofile=1; Main='scripts/mods/LoadoutMonitor/LoadoutMonitor_localization.lua'; Expected='LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_lookup,LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_lobby'}
        @{Name='無io_dofile'; Kind='staged'; IoDofile=0; Main='scripts/mods/LoadoutMonitor/LoadoutMonitor_localization.lua'; Expected=''}
        @{Name='主檔不在scripts/mods'; Kind='staged'; IoDofile=1; Main='LoadoutMonitor_localization.lua'; Expected=''}
        @{Name='tree主檔不在MOD內'; Kind='tree'; IoDofile=1; Main='../Other/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization.lua'; Expected=''}
    ) {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $mod = Join-Path $root 'mods/LoadoutMonitor'
        $dir = Join-Path $mod 'scripts/mods/LoadoutMonitor'
        $null = [IO.Directory]::CreateDirectory((Join-Path $dir 'nested'))
        $files = [ordered]@{
            'LoadoutMonitor_localization.lua'='return {}'; 'LoadoutMonitor_lookup.lua'='return {class_index={"veteran"}}'
            'LoadoutMonitor_lobby.lua'='return 1'; 'LoadoutMonitor_localization_zh-tw.lua'='return {}'
            'loadoutmonitor_LOCALIZATION_en.lua'='return {}'; 'notes.txt'='x'; 'nested/deep.lua'='return 2'
        }
        foreach ($name in $files.Keys) { [IO.File]::WriteAllText((Join-Path $dir $name), $files[$name]) }
        & git -C $root init --quiet; & git -C $root add -A; & git -C $root -c user.name=t -c user.email=t@t commit --quiet -m fixture
        $commit = (& git -C $root rev-parse HEAD).Trim()
        # OLD 必須讀 tree：提交後改動工作檔，tree 版本仍是原內容。
        [IO.File]::WriteAllText((Join-Path $dir 'LoadoutMonitor_lookup.lua'), 'return "working copy"')
        $source = if ($Kind -ceq 'tree') {
            [ordered]@{ kind='tree'; repository=$root; commit=$commit; modRelativePath='mods/LoadoutMonitor'; mainPath=('mods/LoadoutMonitor/' + $Main) }
        } else { [ordered]@{ kind='staged'; root=$mod; mainPath=(Join-Path $mod $Main); modRelativePath='mods/LoadoutMonitor' } }
        $document = [ordered]@{ ioDofileLoaderCallCount = $IoDofile } # Given
        $sideloads = @(Get-LocalizationExecutionSideloads -Source $source -Document $document) # When
        (@($sideloads | ForEach-Object { $_.path } | Sort-Object -Descending -CaseSensitive) -join ',') | Should -BeExactly $Expected # Then
        foreach ($file in $sideloads) {
            $file.sha256 | Should -BeExactly ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($file.bytes)).ToLowerInvariant())
        }
        $lookup = @($sideloads | Where-Object { $_.path -clike '*_lookup' })
        if ($lookup.Count) {
            $expectedText = if ($Kind -ceq 'tree') { 'return {class_index={"veteran"}}' } else { 'return "working copy"' }
            [Text.Encoding]::UTF8.GetString($lookup[0].bytes) | Should -BeExactly $expectedText
        }
    }
    # Scenario：Given 一個可稽核與兩個稽核改寫無法表達的側載，When 建立 raw 與 audit 封包，Then 兩種模式都只綁定可稽核者。
    # Purpose：不可稽核的兄弟檔保持未綁定（載入即 execution_unbound_sideload），其他例外仍向上拋出。
    It 'UnitT52_不可稽核側載保持未綁定 <Mode>' -ForEach @(@{Mode='raw'}, @{Mode='audit'}) {
        $pin = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'fixtures/game-source-pin.json') -Raw | ConvertFrom-Json -AsHashtable
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin; Mode = $Mode } {
            $bindings = [ordered]@{ enabled = $false; pin = $Pin; sources = @(); verifyPureCalls = $false; pureFunctions = @() }
            $sources = [Collections.Generic.Dictionary[string,byte[]]]::new([StringComparer]::Ordinal)
            $sources.Add('', [Text.Encoding]::UTF8.GetBytes('return {}'))
            $sources.Add('M/scripts/mods/M/ok', [Text.Encoding]::UTF8.GetBytes('return 1'))
            $sources.Add('M/scripts/mods/M/multi', [Text.Encoding]::UTF8.GetBytes("local t, a = {}`na, t.x = 1, 2"))
            $sources.Add('M/scripts/mods/M/target', [Text.Encoding]::UTF8.GetBytes("local t = {}`nt.x.y, t.z = 1, 2"))
            $text = [Text.Encoding]::ASCII.GetString((New-LuaExecutionPacket $Mode '-' $sources $bindings)) # When
            $hex = { param($value) [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($value)) }
            $text.Contains((& $hex 'M/scripts/mods/M/ok')) | Should -BeTrue # Then
            $text.Contains((& $hex 'M/scripts/mods/M/multi')) | Should -BeFalse
            $text.Contains((& $hex 'M/scripts/mods/M/target')) | Should -BeFalse
            # 非 unsupported 的改寫失敗（預算）不得被吞掉。
            $sources['M/scripts/mods/M/deep'] = [Text.Encoding]::UTF8.GetBytes('return ' + ('{' * 70) + ('}' * 70))
            { New-LuaExecutionPacket $Mode '-' $sources $bindings } | Should -Throw '*execution_budget_exceeded*'
        }
    }
    # Scenario：Given 主檔的等值比較與計算鍵，When 建立 audit 觀察守衛，Then 只有運算元邊界依 Lua 5.1 文法確定者被改寫，其餘留給 host 拒絕。
    # Purpose：守衛保留原始字元位置；鏈式比較、函式運算元、不平衡括號不得被視為已守衛。
    It 'UnitT53_符號觀察守衛改寫 <Name>' -ForEach @(
        @{Name='Loadout計算鍵讀寫'; Source='locr[full_id] = locr[full_id] or {}'; Expected='locr[__localization_key(full_id, "[ at main character 4")] = locr[__localization_key(full_id, "[ at main character 20")] or {}'; Unguarded=$null}
        @{Name='Loadout生成鍵'; Source='locr["g_"..class][lid] = Localize("x")'; Expected='locr[__localization_key("g_"..class, "[ at main character 4")][__localization_key(lid, "[ at main character 17")] = Localize("x")'; Unguarded=$null}
        @{Name='type與長度比較'; Source='if type(t) == "table" and #a ~= #b then end'; Expected='if __localization_eq((type(t) ),( "table"), "== at main character 11") and __localization_ne((#a ),( #b), "~= at main character 29") then end'; Unguarded=$null}
        @{Name='not為左運算元'; Source='return not a == b.c:d(e)[f] .. "s"'; Expected='return __localization_eq((not a ),( b.c:d(e)[__localization_key(f, "[ at main character 24")] .. "s"), "== at main character 13")'; Unguarded=$null}
        @{Name='計算鍵內恰為比較'; Source='local t = {[a == b] = 1}'; Expected='local t = {[__localization_key(__localization_eq((a ),( b), "== at main character 14"), "[ at main character 11")] = 1}'; Unguarded=$null}
        @{Name='括號內巢狀比較'; Source='local w = (a == b) ~= c'; Expected='local w = __localization_ne(((__localization_eq((a ),( b), "== at main character 13")) ),( c), "~= at main character 19")'; Unguarded=$null}
        @{Name='跨行結束運算元'; Source="local x = a == b`nfoo()"; Expected="local x = __localization_eq((a ),( b), `"== at main character 12`")`nfoo()"; Unguarded=$null}
        @{Name='單一字面鍵不改寫'; Source='local v = t[1] .. t["a"]'; Expected='local v = t[1] .. t["a"]'; Unguarded=$null}
        @{Name='鏈式比較'; Source='local x = a == b == c'; Expected='local x = a == b == c'; Unguarded='==@12'}
        @{Name='小於後接等值'; Source='local x = a < b == c'; Expected='local x = a < b == c'; Unguarded='==@16'}
        @{Name='函式串接左運算元'; Source='local z = function() return 1 end .. "x" == y'; Expected='local z = function() return 1 end .. "x" == y'; Unguarded='==@41'}
        @{Name='函式運算元';Source='local q = function() end == f'; Expected='local q = function() end == f'; Unguarded='==@25'}
        @{Name='不平衡括號'; Source='local q = t[a == b'; Expected='local q = t[a == b'; Unguarded='[@11'}
    ) {
        $text = ConvertTo-LuaExecutionObservationSource $Source 'main' # When
        $text | Should -BeExactly $Expected # Then
        $token = Find-LuaSymbolObservationToken $Source
        $actual = if ($null -ne $token) { "$($token.text)@$($token.start)" }
        $actual | Should -Be $Unguarded
        if ($null -eq $Unguarded) { { ConvertTo-LuaExecutionAuditSource (ConvertTo-LuaExecutionLengthSource $text) } | Should -Not -Throw }
    }
    # Scenario：Given 保留識別字或不安全的位置標籤，When 建立觀察守衛，Then fail-closed。
    It 'UnitT53b_觀察守衛fail-closed <Name>' -ForEach @(
        @{Name='保留識別字eq'; Source='local __localization_eq = 1'; Label='main'; Failure='execution_unsupported_value:reserved_identifier'}
        @{Name='保留識別字key'; Source='return __localization_key'; Label='main'; Failure='execution_unsupported_value:reserved_identifier'}
        @{Name='標籤含引號'; Source='return a == b'; Label='a"b'; Failure='execution_invalid_binding'}
    ) {
        { ConvertTo-LuaExecutionObservationSource $Source $Label } | Should -Throw $Failure
    }
    # Scenario：Given 含計算鍵的側載，When 建立 raw 與 audit 封包，Then 只有 audit 側載帶守衛且以 DMF 路徑標示位置。
    It 'UnitT53c_側載觀察守衛以路徑標示' {
        $pin = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'fixtures/game-source-pin.json') -Raw | ConvertFrom-Json -AsHashtable
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin } {
            $bindings = [ordered]@{ enabled = $false; pin = $Pin; sources = @(); verifyPureCalls = $false; pureFunctions = @() }
            $sources = [Collections.Generic.Dictionary[string,byte[]]]::new([StringComparer]::Ordinal)
            $sources.Add('', [Text.Encoding]::UTF8.GetBytes('return {}'))
            $sources.Add('M/scripts/mods/M/data', [Text.Encoding]::UTF8.GetBytes('return t[k]'))
            $audit = [Text.Encoding]::ASCII.GetString((New-LuaExecutionPacket 'audit' '-' $sources $bindings))
            $raw = [Text.Encoding]::ASCII.GetString((New-LuaExecutionPacket 'raw' '-' $sources $bindings))
            $hex = { param($value) [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($value)) }
            $audit.Contains((& $hex '"[ at M/scripts/mods/M/data character 8"')) | Should -BeTrue
            $raw.Contains((& $hex '__localization_key')) | Should -BeFalse
        }
    }
    # Scenario：Given 執行輸出含靜態證明的 game_class_name_ 生成列，When 對照靜態單元，Then 只有「綁定 locale 下唯一值為對應 Localize」的列成為免翻譯透傳列。
    # Purpose：透傳列不進工作集；前綴未經靜態證明、非生成寫入、多欄、非 locale 鍵、建構值、非 Localize、參數不符、字串值、巢狀鍵、未綁定或 en locale 都維持 execution_unit_without_static_location。
    It 'UnitT54_遊戲在地化透傳生成列 <Name>' -ForEach @(
        @{Name='透傳'; Change=$null; Locale='zh-tw'; Pass=$true}
        @{Name='未綁定locale'; Change=$null; Locale=''; Pass=$false}
        @{Name='en locale'; Change='en-locale'; Locale='en'; Pass=$false}
        @{Name='前綴未經靜態證明'; Change='no-prefix'; Locale='zh-tw'; Pass=$false}
        @{Name='非生成寫入'; Change='not-generated'; Locale='zh-tw'; Pass=$false}
        @{Name='另有en'; Change='extra-en'; Locale='zh-tw'; Pass=$false}
        @{Name='非locale鍵'; Change='zh-cn'; Locale='zh-tw'; Pass=$false}
        @{Name='建構值'; Change='construction'; Locale='zh-tw'; Pass=$false}
        @{Name='mod:localize'; Change='mod-localize'; Locale='zh-tw'; Pass=$false}
        @{Name='參數不符'; Change='argument'; Locale='zh-tw'; Pass=$false}
        @{Name='字串值'; Change='string'; Locale='zh-tw'; Pass=$false}
        @{Name='巢狀鍵'; Change='nested'; Locale='zh-tw'; Pass=$false}
    ) {
        InModuleScope LocalizationCoverage -Parameters @{ Change = $Change; Locale = $Locale; Pass = $Pass } {
            $path = if ($Change -ceq 'nested') { 'return/group.game_class_name_veteran' } else { 'return/game_class_name_veteran' }
            $language = if ($Change -ceq 'zh-cn') { 'zh-cn' } elseif ($Change -ceq 'en-locale') { 'en' } else { 'zh-tw' }
            $symbol = @{ kind = 'call'; name = 'Localize'; args = @('loc_class_veteran_name') }
            if ($Change -ceq 'mod-localize') { $symbol.name = 'mod:localize' }
            if ($Change -ceq 'argument') { $symbol.args = @('loc_class_zealot_name') }
            $value = if ($Change -ceq 'string') { 'Veteran' } else { @{ '$sym' = ($symbol | ConvertTo-Json -Compress) } }
            $row = @{ $language = $value }
            if ($Change -ceq 'extra-en') { $row.en = 'Veteran' }
            $construction = if ($Change -ceq 'construction') { @{ en = 'x' } } else { @{} }
            $document = [ordered]@{
                units = @([ordered]@{ unitId = 'u1'; containerPath = '$'; key = 'title'; blockedReason = $null
                    sourceExpression = [ordered]@{ raw = '"Title"' }; zhTwExpression = $null })
            }
            if ($Change -cne 'no-prefix') { $document.gameLocalizedPassthroughPrefixes = @('game_class_name_') }
            $run = [ordered]@{ output = [ordered]@{
                units = @{ 'return/title' = @{ en = 'Title' }; $path = $row }
                globalStrings = @{}
                constructionUnits = @{ 'return/title' = @{ en = 'Title' }; $path = $construction }
                constructionGlobalStrings = @{}
                generatedKeyWrites = @(if ($Change -cne 'not-generated') { $path })
                gameSource = [ordered]@{ files = @() } } }
            # 與 host 相同：符號值是 driver 的 JSON 文字。
            if ($Pass) {
                $rows = Get-ExecutionRows $document $run $Locale # When
                @($rows.passthrough.Keys) | Should -Be @($path) # Then
                $rows.byId.Keys | Should -Be @('u1')
                $rows.generated.Count | Should -Be 0
            } else {
                { Get-ExecutionRows $document $run $Locale } | Should -Throw "execution_unit_without_static_location:$path"
            }
        }
    }
    # Scenario：Given 檔內單參數 helper 各種宣告與使用，When 靜態掃描，Then 只有唯一頂層宣告且只被直接呼叫者列入。
    # Purpose：helper 值綁定的前提；重新賦值、遮蔽、非頂層、多參數或當值傳遞都不可列入。
    It 'UnitT221_檔內helper證明 <Name>' -ForEach @(
        @{Name='local函式值'; Prelude='local h = function(n) return n .. "!" end'; Expected='h'}
        @{Name='local function'; Prelude='local function h(n) return n .. "!" end'; Expected='h'}
        @{Name='重新賦值'; Prelude='local h = function(n) return n end h = function(n) return "x" end'; Expected=''}
        @{Name='兩個參數'; Prelude='local h = function(n, m) return n end'; Expected=''}
        @{Name='非頂層'; Prelude='do local h = function(n) return n end end'; Expected=''}
        @{Name='重複宣告'; Prelude='local h = function(n) return n end local h = function(n) return "x" end'; Expected=''}
        @{Name='當值傳遞'; Prelude='local h = function(n) return n end local g = h'; Expected=''}
        @{Name='欄位同名'; Prelude='local h = function(n) return n end local t = {} t.h = 1'; Expected=''}
        @{Name='欄位呼叫'; Prelude='local h = function(n) return n end local t = {} t.h("x")'; Expected=''}
        @{Name='參數遮蔽'; Prelude='local h = function(n) return n end local f = function(h) return h end'; Expected='f'}
    ) {
        $source = $Prelude + "`nreturn { title = { en = h(`"Title`"), [`"zh-tw`"] = h(`"標題`") } }`n" # Given
        $doc = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -SourceId 'helper' -SyntaxCompilerForTest { 'valid' } # When
        (@($doc['localTemplateHelpers'] | Where-Object { $_ }) -join ',') | Should -BeExactly $Expected # Then
    }
    # Scenario：Given helper 字面引數呼叫的符號建構值，When 比對靜態單元，Then 只在值綁定引數時接受。
    # Purpose：靜態證不出 helper 值時，以建構記錄值綁定；每個負例只違反一個條件，仍為 mismatch。
    It 'UnitT222_helper呼叫綁定建構值 <Name>' -ForEach @(
        @{Name='綁定'; Change=$null; Pass=$true}
        @{Name='helper未證明'; Change='no-helper'; Pass=$false}
        @{Name='helper名不符'; Change='other-helper'; Pass=$false}
        @{Name='非字面引數'; Change='identifier-arg'; Pass=$false}
        @{Name='兩個引數'; Change='two-args'; Pass=$false}
        @{Name='呼叫後再串接'; Change='concat-after'; Pass=$false}
        @{Name='空引數'; Change='empty-arg'; Pass=$false}
        @{Name='引數不在值中'; Change='other-arg'; Pass=$false}
        @{Name='引數被呼叫切開'; Change='split-arg'; Pass=$false}
        @{Name='不支援的呼叫'; Change='other-call'; Pass=$false}
        @{Name='gameSource模式'; Change='game-source'; Pass=$false}
    ) {
        InModuleScope LocalizationCoverage -Parameters @{ Change = $Change; Pass = $Pass } {
            $argument = if ($Change -ceq 'empty-arg') { '' } else { '特殊天賦' }
            $raw = switch ($Change) {
                'other-helper' { 'g("特殊天賦")' }
                'identifier-arg' { 'h(name)' }
                'two-args' { 'h("特殊天賦", 1)' }
                'concat-after' { 'h("特殊天賦") .. "x"' }
                default { 'h("' + $argument + '")' }
            }
            $call = @{ kind = 'call'; name = $(if ($Change -ceq 'other-call') { 'Other' } else { 'Localize' }); args = @('loc_class_veteran_name') }
            $text = if ($Change -ceq 'other-arg') { '其他天賦:' } else { $argument + ':' }
            $symbol = if ($Change -ceq 'split-arg') {
                @{ kind = 'concat'; parts = @('特殊', @{ kind = 'concat'; parts = @($call, '天賦') }) }
            } else { @{ kind = 'concat'; parts = @($text, $call) } }
            $zhTw = @{ '$sym' = ($symbol | ConvertTo-Json -Compress -Depth 10) }
            $en = @{ '$sym' = (@{ kind = 'concat'; parts = @('Notable:', $call) } | ConvertTo-Json -Compress -Depth 10) }
            # gameSource 模式以字面 en 隔離 zh-tw 的 helper 規則，確認只因 zh-tw 被拒。
            $enRaw = if ($Change -ceq 'game-source') { $en = 'Notable'; '"Notable"' } else { 'h("Notable")' }
            $document = [ordered]@{
                units = @([ordered]@{ unitId = 'u1'; containerPath = '$'; key = 'mod_description'; blockedReason = $null
                    sourceExpression = [ordered]@{ raw = $enRaw }; zhTwExpression = [ordered]@{ raw = $raw } })
            }
            if ($Change -cne 'no-helper') { $document.localTemplateHelpers = @('h') }
            $row = @{ en = $en; 'zh-tw' = $zhTw }
            $run = [ordered]@{ output = [ordered]@{
                units = @{ 'return/mod_description' = $row }; globalStrings = @{}
                constructionUnits = @{ 'return/mod_description' = @{ en = $en; 'zh-tw' = $zhTw } }; constructionGlobalStrings = @{}
                generatedKeyWrites = @(); gameSource = [ordered]@{ files = @(if ($Change -ceq 'game-source') { [ordered]@{ path = 'x/y.lua' } }) } } }
            if ($Pass) {
                $rows = Get-ExecutionRows $document $run 'zh-tw' # When
                $rows.byId.Keys | Should -Be @('u1') # Then
                $rows.constructionById['u1']['zh-tw']['$sym'] | Should -BeExactly $zhTw['$sym']
            } else {
                { Get-ExecutionRows $document $run 'zh-tw' } | Should -Throw 'execution_static_mismatch:return/mod_description'
            }
        }
    }
    # Scenario：Given sidecar 條件分支的生成鍵與受控執行，When 計算執行可解除原因，Then 只在缺檔已綁定且 sidecar 未載入時解除。
    # Purpose：ambiguous_key_path 只對 scanner 證明的條件分支鍵解除；字面鍵與其他前提缺一不可。
    It 'UnitT223_sidecar條件分支鍵 <Name>' -ForEach @(
        @{Name='解除'; Change=$null; Pass=$true}
        @{Name='未綁定環境'; Change='no-environment'; Pass=$false}
        @{Name='缺檔路徑不符'; Change='other-absent'; Pass=$false}
        @{Name='非條件分支鍵'; Change='literal-key'; Pass=$false}
        @{Name='sidecar已載入'; Change='sidecar-loaded'; Pass=$false}
        @{Name='同鍵非條件分支單元'; Change='same-key-unit'; Pass=$false}
    ) {
        InModuleScope LocalizationCoverage -Parameters @{ Change = $Change; Pass = $Pass } {
            $key = 'generate_translation(my_lid.common,nil,nil,lid)'
            $reason = 'ambiguous_key_path: ' + $(if ($Change -ceq 'literal-key') { 'a.b' } else { $key })
            $sidecar = 'Mod/scripts/mods/Mod/Mod_localization_zh-tw.lua'
            $units = @(if ($Change -ceq 'same-key-unit') { [ordered]@{ unitId = 'u1'; containerPath = '$generated'; key = $key; conditionalZhTwSidecar = $false } })
            $document = [ordered]@{ units = $units; zhTwSidecarPath = $sidecar; zhTwSidecarConditionalKeys = @($key) }
            $coverage = [ordered]@{ blockedReasons = @($reason); blockedUnits = @() }
            $absent = if ($Change -ceq 'other-absent') { './../mods/Mod/scripts/mods/Mod/Other_localization_zh-tw.lua' } else { './../mods/' + $sidecar }
            $environment = if ($Change -ceq 'no-environment') { $null } else { [ordered]@{ locale = 'zh-tw'; absentFiles = @($absent) } }
            $loaded = @('Mod/scripts/mods/Mod/Mod_lookup') + @(if ($Change -ceq 'sidecar-loaded') { 'Mod/scripts/mods/Mod/Mod_localization_zh-tw' })
            $run = [ordered]@{ output = [ordered]@{ gameSource = [ordered]@{ files = @() }; loadedSideloads = $loaded } }
            $resolved = @(Get-ExecutionResolvedReasons $document $coverage ([byte[]]@()) $run $false $environment) # When
            if ($Pass) { $resolved | Should -Be @($reason) } else { $resolved.Count | Should -Be 0 } # Then
        }
    }
    # Scenario：Given 實際 Loadout 形狀的 sidecar 分支，When 靜態掃描，Then 文件列出三個條件分支生成鍵。
    # Purpose：解除規則依賴的鍵清單必須來自 scanner 的條件分支證明。
    It 'UnitT224_條件分支生成鍵清單' {
        $doc = Read-LoadoutStaticDocument (New-LoadoutReducedSource -Loader) # Given/When
        @($doc['zhTwSidecarConditionalKeys'] | Sort-Object -CaseSensitive) | Should -Be @(Get-LoadoutConditionalKeys) # Then
        $plain = Read-LoadoutStaticDocument (New-LoadoutReducedSource)
        $plain.Contains('zhTwSidecarConditionalKeys') | Should -BeFalse
    }
    # Scenario：Given 混合 io_dofile 載入器的受控執行，When 計算可解除原因，Then 只在載入的都是非語系 sideload、sidecar 缺檔已綁定時解除。
    # Purpose：mixed_io_dofile_loader 由決定性執行覆蓋；sidecar 被載入或未綁定缺檔都維持阻擋。
    It 'UnitT225_混合io_dofile載入器 <Name>' -ForEach @(
        @{Name='解除'; Change=$null; Pass=$true}
        @{Name='sidecar已載入'; Change='sidecar-loaded'; Pass=$false}
        @{Name='sidecar未綁定缺檔'; Change='no-environment'; Pass=$false}
        @{Name='無sidecar形狀也無環境'; Change='no-sidecar'; Pass=$true}
    ) {
        InModuleScope LocalizationCoverage -Parameters @{ Change = $Change; Pass = $Pass } {
            $sidecar = 'Mod/scripts/mods/Mod/Mod_localization_zh-tw.lua'
            $document = [ordered]@{ units = @(); ioDofileLoaderCallCount = 2; isIoDofileOnlyLoader = $false }
            if ($Change -cne 'no-sidecar') { $document.zhTwSidecarPath = $sidecar }
            $coverage = [ordered]@{ blockedReasons = @('mixed_io_dofile_loader'); blockedUnits = @() }
            $environment = if ($Change -cin @('no-environment', 'no-sidecar')) { $null } else { [ordered]@{ locale = 'zh-tw'; absentFiles = @('./../mods/' + $sidecar) } }
            $loaded = @('Mod/scripts/mods/Mod/Mod_lookup') + @(if ($Change -ceq 'sidecar-loaded') { 'Mod/scripts/mods/Mod/Mod_localization_zh-tw' })
            $run = [ordered]@{ output = [ordered]@{ gameSource = [ordered]@{ files = @() }; loadedSideloads = $loaded } }
            $resolved = @(Get-ExecutionResolvedReasons $document $coverage ([byte[]]@()) $run $false $environment) # When
            if ($Pass) { $resolved | Should -Be @('mixed_io_dofile_loader') } else { $resolved.Count | Should -Be 0 } # Then
        }
    }
    # Scenario：Given 首個未證明累加器敘述與受控執行，When 計算可解除原因，Then 只在範圍完整且位元組相符時解除；gameSource 另需已驗證生成配對，含 require 的敘述只走 pinned require 規則。
    # Purpose：accumulator_statement_unproven 的執行規則；gameSource 中的 require 敘述仍只走既有 pinned require 規則。
    It 'UnitT226_累加器敘述 <Name>' -ForEach @(
        @{Name='解除'; Change=$null; Pass=$true}
        @{Name='敘述不完整'; Change='incomplete'; Pass=$false}
        @{Name='無敘述紀錄'; Change='missing'; Pass=$false}
        @{Name='位元組範圍不符'; Change='shifted'; Pass=$false}
        @{Name='範圍超出檔案'; Change='overflow'; Pass=$false}
        @{Name='gameSource非require敘述'; Change='game-source'; Pass=$true}
        @{Name='gameSource非pinned require'; Change='game-source-require'; Pass=$false}
        @{Name='gameSource未驗證生成配對'; Change='game-source-unverified'; Pass=$false}
        @{Name='gameSource敘述不完整'; Change='gs-incomplete'; Pass=$false}
        @{Name='gameSource位元組範圍不符'; Change='gs-shifted'; Pass=$false}
        @{Name='gameSource pinned require'; Change='pinned-require'; Pass=$true}
        @{Name='非gameSource require敘述（b888c26 行為不變）'; Change='require'; Pass=$true}
    ) {
        InModuleScope LocalizationCoverage -Parameters @{ Change = $Change; Pass = $Pass } {
            $statement = if ($Change -ceq 'pinned-require') { 'local m = require("x/y")' } elseif ($Change -cin @('game-source-require', 'require')) { 'm = require("x/y")' } else { 'mod.lid = "en"' }
            $tokens = if ($Change -ceq 'pinned-require') { @('local', 'm', '=', 'require', '(', '"x/y"', ')') } elseif ($Change -cin @('game-source-require', 'require')) { @('m', '=', 'require', '(', '"x/y"', ')') } else { @('mod', '.', 'lid', '=', '"en"') }
            $types = if ($Change -ceq 'pinned-require') { @('identifier', 'identifier', 'symbol', 'identifier', 'symbol', 'string', 'symbol') } elseif ($Change -cin @('game-source-require', 'require')) { @('identifier', 'symbol', 'identifier', 'symbol', 'string', 'symbol') } else { @('identifier', 'symbol', 'identifier', 'symbol', 'string') }
            $text = "local x = 1`n" + $statement + "`nreturn {}`n"
            $bytes = [Text.Encoding]::UTF8.GetBytes($text)
            $start = [Text.Encoding]::UTF8.GetByteCount("local x = 1`n")
            $length = [Text.Encoding]::UTF8.GetByteCount($statement)
            if ($Change -cin @('shifted', 'gs-shifted')) { $start++ }
            if ($Change -ceq 'overflow') { $length = $bytes.Length }
            $inventory = [ordered]@{}
            if ($Change -cne 'missing') {
                $inventory.firstUnprovenStatement = [ordered]@{ startByte = $start; lengthByte = $length; text = $statement
                    tokens = $tokens; tokenTypes = $types; complete = ($Change -cnotin @('incomplete', 'gs-incomplete')) }
            }
            $document = [ordered]@{ units = @(); sourceInventory = $inventory }
            $reason = 'accumulator_statement_unproven: ' + $tokens[0]
            $coverage = [ordered]@{ blockedReasons = @($reason); blockedUnits = @() }
            $files = @(if ($Change -cin @('game-source', 'game-source-require', 'game-source-unverified', 'gs-incomplete', 'gs-shifted', 'pinned-require')) { [ordered]@{ path = 'x/y.lua' } })
            $run = [ordered]@{ output = [ordered]@{ gameSource = [ordered]@{ files = $files }; loadedSideloads = @() } }
            $resolved = @(Get-ExecutionResolvedReasons $document $coverage $bytes $run ($files.Count -gt 0 -and $Change -cne 'game-source-unverified') $null) # When
            if ($Pass) { $resolved | Should -Be @($reason) } else { $resolved.Count | Should -Be 0 } # Then
        }
    }
    # Scenario：Given 非 gameSource 的首個未證明累加器敘述，When 生成配對已驗證或未驗證，Then 解除結果與 b888c26 的非 gameSource 規則完全相同。
    # Purpose：6ccf9c9 的 gameSource 敘述規則不得改變非 gameSource 行為（含 require 敘述）。
    It 'UnitT7495_非gameSource累加器敘述維持b888c26 <Name>' -ForEach @(
        @{Name='一般敘述 配對已驗證'; Require=$false; Complete=$true; Shift=0; Verified=$true; Pass=$true}
        @{Name='一般敘述 配對未驗證'; Require=$false; Complete=$true; Shift=0; Verified=$false; Pass=$true}
        @{Name='require敘述 配對已驗證'; Require=$true; Complete=$true; Shift=0; Verified=$true; Pass=$true}
        @{Name='require敘述 配對未驗證'; Require=$true; Complete=$true; Shift=0; Verified=$false; Pass=$true}
        @{Name='不完整 配對已驗證'; Require=$false; Complete=$false; Shift=0; Verified=$true; Pass=$false}
        @{Name='位元組範圍不符 配對已驗證'; Require=$true; Complete=$true; Shift=1; Verified=$true; Pass=$false}
    ) {
        InModuleScope LocalizationCoverage -Parameters @{ Require = $Require; Complete = $Complete; Shift = $Shift; Verified = $Verified; Pass = $Pass } {
            $statement = if ($Require) { 'm = require("x/y")' } else { 'mod.lid = "en"' }
            $tokens = if ($Require) { @('m', '=', 'require', '(', '"x/y"', ')') } else { @('mod', '.', 'lid', '=', '"en"') }
            $types = if ($Require) { @('identifier', 'symbol', 'identifier', 'symbol', 'string', 'symbol') } else { @('identifier', 'symbol', 'identifier', 'symbol', 'string') }
            $bytes = [Text.Encoding]::UTF8.GetBytes("local x = 1`n" + $statement + "`nreturn {}`n")
            $start = [Text.Encoding]::UTF8.GetByteCount("local x = 1`n") + $Shift
            $document = [ordered]@{ units = @(); sourceInventory = [ordered]@{ firstUnprovenStatement = [ordered]@{
                startByte = $start; lengthByte = [Text.Encoding]::UTF8.GetByteCount($statement); text = $statement
                tokens = $tokens; tokenTypes = $types; complete = $Complete } } }
            $reason = 'accumulator_statement_unproven: ' + $tokens[0]
            $coverage = [ordered]@{ blockedReasons = @($reason); blockedUnits = @() }
            $run = [ordered]@{ output = [ordered]@{ gameSource = [ordered]@{ files = @() }; loadedSideloads = @() } }
            Test-ExecutionAccumulatorStatementObserved $document $bytes $run | Should -Be $Pass # Given：b888c26 規則本身
            $resolved = @(Get-ExecutionResolvedReasons $document $coverage $bytes $run $Verified $null) # When
            if ($Pass) { $resolved | Should -Be @($reason) } else { $resolved.Count | Should -Be 0 } # Then
        }
    }
    # Scenario：Given 單元表與其語系欄位的未證明來源缺口，When 以受控執行計算可解除原因，Then 只在執行列完整覆蓋時解除。
    # Purpose：unproven_source_fields 只對已定位單元表與其語系欄位解除；任一缺口或執行列不符都維持阻擋。
    It 'UnitT227_未證明來源欄位 <Name>' -ForEach @(
        @{Name='解除'; Change=$null; Pass=$true}
        @{Name='缺口類型不符'; Change='computed-key'; Pass=$false}
        @{Name='缺口不在單元'; Change='other-path'; Pass=$false}
        @{Name='巢狀容器單元'; Change='nested'; Pass=$false}
        @{Name='語系欄位缺口非語系鍵'; Change='non-locale-gap'; Pass=$false}
        @{Name='執行列含非語系鍵'; Change='extra-field'; Pass=$false}
        @{Name='最終列多出鍵'; Change='final-extra'; Pass=$false}
        @{Name='語系欄位缺口為zh-tw'; Change='zh-tw-gap'; Pass=$false}
        @{Name='最終值不同於建構值'; Change='postprocessed'; Pass=$false}
        @{Name='不支援的值'; Change='unsupported'; Pass=$false}
        @{Name='最終列缺語系欄位'; Change='missing-final-field'; Pass=$false}
        @{Name='建構列含zh-cn'; Change='construction-zh-cn'; Pass=$false}
        @{Name='最終列新增zh-tw'; Change='zh-tw-added'; Pass=$false}
        @{Name='最終列移除zh-tw'; Change='zh-tw-removed'; Pass=$false}
        @{Name='無執行列'; Change='no-row'; Pass=$false}
    ) {
        InModuleScope LocalizationCoverage -Parameters @{ Change = $Change; Pass = $Pass } {
            $call = @{ kind = 'call'; name = $(if ($Change -ceq 'unsupported') { 'Other' } else { 'Localize' }); args = @('loc_a') }
            $symbol = @{ '$sym' = (@{ kind = 'concat'; parts = @('特别:', $call) } | ConvertTo-Json -Compress -Depth 10) }
            $gapKey = if ($Change -ceq 'non-locale-gap') { 'note' } elseif ($Change -ceq 'zh-tw-gap') { 'zh-tw' } else { 'zh-cn' }
            $tablePath = if ($Change -ceq 'other-path') { '$.other' } else { '$.mod_description' }
            $gaps = @(
                [ordered]@{ key = 'mod_description'; containerPath = '$'; reason = $(if ($Change -ceq 'computed-key') { 'unproven_computed_key' } else { 'unproven_source_field' }); keyPath = $tablePath }
                [ordered]@{ key = $gapKey; containerPath = '$'; reason = 'unproven_source_field'; keyPath = '$.mod_description.' + $gapKey })
            $container = if ($Change -ceq 'nested') { '$.group' } else { '$' }
            if ($Change -ceq 'nested') { foreach ($gap in $gaps) { $gap.keyPath = $gap.keyPath.Replace('$.mod_description', '$.group.mod_description') } }
            $document = [ordered]@{ units = @([ordered]@{ unitId = 'u1'; containerPath = $container; key = 'mod_description' })
                sourceInventory = [ordered]@{ unprovenFields = $gaps } }
            $rowKey = if ($Change -ceq 'nested') { 'return/group.mod_description' } else { 'return/mod_description' }
            $reason = 'unproven_source_fields: mod_description (unproven_source_field), mod_description.zh-cn (unproven_source_field)'
            $coverage = [ordered]@{ blockedReasons = @($reason); blockedUnits = @() }
            $final = @{ en = 'Notable'; 'zh-cn' = $symbol; 'zh-tw' = '特殊' }
            # 真實 driver 建構列只記錄 en 與 zh-tw（RuntimeT21）。
            $construction = @{ en = 'Notable'; 'zh-tw' = '特殊' }
            if ($Change -ceq 'extra-field') { $construction.note = 'x' }
            if ($Change -ceq 'postprocessed') { $final['zh-tw'] = '改' }
            if ($Change -ceq 'final-extra') { $final.note = 'x' }
            if ($Change -ceq 'missing-final-field') { $final.Remove('zh-cn') }
            if ($Change -ceq 'construction-zh-cn') { $construction['zh-cn'] = $symbol }
            if ($Change -ceq 'zh-tw-added') { $construction.Remove('zh-tw') }
            if ($Change -ceq 'zh-tw-removed') { $final.Remove('zh-tw') }
            $units = if ($Change -ceq 'no-row') { @{} } else { @{ $rowKey = $final } }
            $constructionUnits = @{ $rowKey = $construction }
            # 巢狀案例另放同名頂層列，確認不會改用頂層列。
            if ($Change -ceq 'nested') { $units['return/mod_description'] = $final; $constructionUnits['return/mod_description'] = $construction }
            $run = [ordered]@{ output = [ordered]@{ units = $units; constructionUnits = $constructionUnits
                gameSource = [ordered]@{ files = @() }; loadedSideloads = @() } }
            $resolved = @(Get-ExecutionResolvedReasons $document $coverage ([byte[]]@()) $run $false $null) # When
            if ($Pass) { $resolved | Should -Be @($reason) } else { $resolved.Count | Should -Be 0 } # Then
        }
    }
    # Scenario：Given 執行證明已解除或未解除未證明來源欄位，When 產生 coverage，Then 結構化缺口清單隨之清空或保留。
    # Purpose：workset 由 coverage.unprovenFields 產生結構化阻擋；解除後須清空並另存稽核紀錄。
    It 'UnitT228_解除後的結構化缺口 <Name>' -ForEach @(
        @{Name='已解除'; Resolved=$true}
        @{Name='未解除'; Resolved=$false}
        @{Name='只解除其他原因'; Resolved=$false; Other=$true}
    ) {
        $source = 'local h = function(n) return n end' + "`nreturn { title = { en = h(`"Title`"), [`"zh-cn`"] = h(`"標`"), [`"zh-tw`"] = h(`"標題`") } }`n"
        $doc = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -SourceId 'gap' -SyntaxCompilerForTest { 'valid' } # Given
        $reason = @((Get-LocalizationSourceCoverage -Document $doc).blockedReasons | Where-Object { $_.StartsWith('unproven_source_fields:') })
        $reason.Count | Should -Be 1
        $gaps = @($doc.sourceInventory.unprovenFields)
        $doc.executionProof = [ordered]@{ resolvedReasons = @(if ($Resolved) { $reason[0] }; if ($Other) { 'document_prelude_unproven' }) }
        $coverage = Get-LocalizationSourceCoverage -Document $doc # When
        if ($Resolved) { # Then
            @($coverage.unprovenFields).Count | Should -Be 0
            ($coverage.executionResolvedUnprovenFields | ConvertTo-Json -Compress -Depth 5) | Should -BeExactly ($gaps | ConvertTo-Json -Compress -Depth 5)
            @($coverage.blockedReasons | Where-Object { $_.StartsWith('unproven_source_fields:') }).Count | Should -Be 0
        } else {
            @($coverage.unprovenFields).Count | Should -Be $gaps.Count
            $coverage.Contains('executionResolvedUnprovenFields') | Should -BeFalse
        }
    }
    # Scenario：Given 已套用 workset 的重跑與四種 sidecar 狀態，When 準備重跑的執行證明，Then 與首跑／Apply 一致地排除條件單元並重驗缺檔。
    # Purpose：重跑不得沿用紀錄中的缺檔結論；staged 或 OLD tree 出現 sidecar 時必須停止。
    It 'UnitT229_重跑sidecar範圍 <Name>' -ForEach @(
        @{Name='雙缺'; OldPresent=$false; NewPresent=$false; Evidence='verified'; Expected='absent'}
        @{Name='staged出現sidecar'; OldPresent=$false; NewPresent=$true; Evidence='verified'; Expected='throw'}
        @{Name='OLD tree有sidecar'; OldPresent=$true; NewPresent=$false; Evidence='verified'; Expected='throw'}
        @{Name='紀錄未驗證缺檔'; OldPresent=$false; NewPresent=$false; Evidence='unverified'; Expected='present'}
        @{Name='無sidecar紀錄'; OldPresent=$false; NewPresent=$false; Evidence='none'; Expected='untouched'}
    ) {
        $f = New-LoadoutWorksetFixture -Root (Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))) -OldPresent $OldPresent -NewPresent $NewPresent -NewShape # Given
        $relative = 'scripts/mods/LoadoutMonitor/LoadoutMonitor_localization.lua'
        $stagingRoot = $f.StagingModPath
        $newMain = Join-Path $f.StagingModPath $relative
        $old = Read-LoadoutStaticDocument ([IO.File]::ReadAllText((Join-Path $f.RepositoryRoot ('mods/LoadoutMonitor/' + $relative))))
        $new = Read-LoadoutStaticDocument ([IO.File]::ReadAllText($newMain))
        $conditional = @($new.units | Where-Object { $_['conditionalZhTwSidecar'] }).Count
        $conditional | Should -BeGreaterThan 0
        $newRecord = [ordered]@{}
        if ($Evidence -cne 'none') { $newRecord.zhTwSidecar = [ordered]@{ absenceVerified = ($Evidence -ceq 'verified') } }
        $workset = [ordered]@{ old = [ordered]@{ path = 'mods/LoadoutMonitor/' + $relative }; new = $newRecord }
        $invoke = { Get-LocalizationWorksetRerunSidecarAbsence -Workset $workset -OldDocument $old -NewDocument $new -Repository $f.RepositoryRoot `
            -Commit $f.BaseOid -ModRelativePath $f.ModRelativePath -StagingRoot $stagingRoot -NewMainPath $newMain }
        if ($Expected -ceq 'throw') { # When/Then
            $invoke | Should -Throw 'Localization sidecar evidence requires separate review before re-running New.'
            return
        }
        $absent = & $invoke
        $absent | Should -Be ($Expected -ceq 'absent')
        $remaining = @($new.units | Where-Object { $_['conditionalZhTwSidecar'] }).Count + @($old.units | Where-Object { $_['conditionalZhTwSidecar'] }).Count
        if ($Expected -ceq 'untouched') { $remaining | Should -Be (2 * $conditional) } else { $remaining | Should -Be 0 }
    }
    # Scenario：Given 三類純字串 sidecar，When 經既有 sidecar parser，Then 僅有精確三鍵。
    # Purpose：以現有入口驗證封閉 lookup 映射，不宣稱已解析原包 datalookup 相依檔。
    It 'UnitT50_純資料sidecar僅映射精確三生成點' {
        $source = 'return {common={title="標題"},talents={executioner="處"},notable={shout="吼"}}' # Given
        $doc = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -SourceId 'static-sidecar' -ZhTwSidecar -SyntaxCompilerForTest { 'valid' } # When
        $doc.blockedReason | Should -BeNullOrEmpty # Then
        ($doc.values.Keys | Sort-Object) -join ',' | Should -BeExactly 'def_executioner,highlight_shout,title'
        $doc.values['title'] | Should -BeExactly '標題'
        $doc.values['def_executioner'] | Should -BeExactly '處'
        $doc.values['highlight_shout'] | Should -BeExactly '吼'
    }
    # Scenario：Given 非純資料或未知群組，When 解析 sidecar，Then 不產生可用映射。
    # Purpose：拒絕替換 lookup、額外生成群組及函式值。
    It 'UnitT60_拒絕非純資料sidecar <Name>' -ForEach @(
        @{Name='額外群組'; From='common={'; To='other={'}
        @{Name='執行lookup'; From='title="標題"'; To='title=lookup("title")'}
        @{Name='重複鍵'; From='title="標題"'; To='title="一",title="二"'}
    ) {
        $positiveSource = 'return {common={title="標題"},talents={executioner="處"},notable={shout="吼"}}'
        $positive = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($positiveSource)) -SourceId 'static-sidecar' -ZhTwSidecar -SyntaxCompilerForTest { 'valid' }
        $positive.values['title'] | Should -BeExactly '標題'
        $positive.values['def_executioner'] | Should -BeExactly '處'
        $positive.values['highlight_shout'] | Should -BeExactly '吼'
        $Source = Set-LoadoutSingleMutation -Source $positiveSource -From $From -To $To
        foreach ($control in @('talents={executioner="處"}', 'notable={shout="吼"}')) {
            ([regex]::Matches($Source, [regex]::Escape($control))).Count | Should -Be 1
        }
        $bytes = [Text.Encoding]::UTF8.GetBytes($Source) # Given
        $doc = Get-LuaLocalizationDocument -Bytes $bytes -SourceId 'static-sidecar' -ZhTwSidecar -SyntaxCompilerForTest { 'valid' } # When
        $doc.blockedReason | Should -BeExactly 'generated_sidecar_structure_unproven' # Then
        $doc.values | Should -BeNullOrEmpty
    }
    # Scenario：Given 歷史形狀及精確主檔位置，When 對應路徑，Then 僅認可同一 MOD 的 sidecar。
    # Purpose：保護既有精確路徑 lookup seam，拒絕改名、改 MOD 及大小寫替換。
    It 'UnitT70_精確路徑lookup拒絕替換 <Name>' -ForEach @(
        @{Name='正確'; Mod='mods/LoadoutMonitor'; Main='scripts/mods/LoadoutMonitor/LoadoutMonitor_localization.lua'; Expected='scripts/mods/LoadoutMonitor/LoadoutMonitor_localization_zh-tw.lua'}
        @{Name='其他MOD'; Mod='mods/Other'; Main='scripts/mods/LoadoutMonitor/LoadoutMonitor_localization.lua'; Expected=$null}
        @{Name='替換主檔'; Mod='mods/LoadoutMonitor'; Main='scripts/mods/LoadoutMonitor/Other_localization.lua'; Expected=$null}
        @{Name='改大小寫'; Mod='mods/LoadoutMonitor'; Main='scripts/mods/LoadoutMonitor/loadoutmonitor_localization.lua'; Expected=$null}
    ) {
        $doc = Read-LoadoutStaticDocument (New-LoadoutReducedSource -Loader -LegacyRecognizedCondition) # Given
        $actual = Get-LocalizationWorksetSidecarRelativePath -Document $doc -ModRelativePath $Mod -MainRelativePath $Main # When
        $actual | Should -BeExactly $Expected # Then
    }
    # Scenario：Given 獨立 immutable OLD 與 staged NEW，When 現有工作集入口執行，Then 只有雙缺能排除三條件單元。
    # Purpose：直接保護 New-LocalizationWorkset 的 AND 決策，compiler double 不替代 runtime 證明。
    It 'InterT80_工作集靜態入口雙側缺檔決策 <Name>' -ForEach @(
        @{Name='雙缺'; OldPresent=$false; NewPresent=$false; Absent=$true}
        @{Name='只有OLD有'; OldPresent=$true; NewPresent=$false; Absent=$false}
        @{Name='只有NEW有'; OldPresent=$false; NewPresent=$true; Absent=$false}
        @{Name='雙有'; OldPresent=$true; NewPresent=$true; Absent=$false}
    ) {
        # Given：保留現行 parser 已能辨識的 OLD 形狀，另由 UnitT45 約束 NEW 正例。
        $f = New-LoadoutWorksetFixture -Root (Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))) -OldPresent $OldPresent -NewPresent $NewPresent
        # When：呼叫 production 既有入口，只注入既有靜態編譯接縫，無 fake Lua 執行。
        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -SyntaxCompilerForTest { 'valid' } -PassThru
        Test-Path -LiteralPath $f.OutputPath | Should -BeTrue
        $workset = Get-Content -LiteralPath $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        # Then：只驗 runtime 之前的缺檔決策及可定位鍵；不宣稱 workset 可交付。
        Assert-LoadoutWorksetAbsenceDecision -Workset $workset -Absent $Absent -StaticOnly
        if ($NewPresent) { $workset.new.zhTwSidecar.keyCount | Should -Be 3 }
        if (-not $NewPresent -and $OldPresent) { $workset.new.zhTwSidecar.blockedReason | Should -BeExactly 'generated_sidecar_missing' }
        else { $workset.new.zhTwSidecar.blockedReason | Should -BeNullOrEmpty }
    }
    # Scenario：Given 只有一側（staged NEW 或 immutable OLD）有非標準檔名，When 工作集入口執行，Then 其他語系／大小寫變體不得判 absence。
    # Purpose：防止缺檔 helper 退化成只比對精確 zh-tw 檔名；非 sidecar 鄰檔（不同前綴或非 .lua）則仍可判 absence。
    It 'InterT81_工作集入口單側非標準sidecar檔名 <Name>' -ForEach @(
        @{Name='staged其他語系'; Side='new'; Files=@('LoadoutMonitor_localization_fr.lua'); Absent=$false}
        @{Name='staged大小寫變體'; Side='new'; Files=@('loadoutmonitor_LOCALIZATION_ZH-TW.LUA'); Absent=$false}
        @{Name='staged非sidecar鄰檔'; Side='new'; Files=@('LoadoutMonitor_data.lua','LoadoutMonitor_localization_zh-tw.txt'); Absent=$true}
        @{Name='immutableOLD其他語系'; Side='old'; Files=@('LoadoutMonitor_localization_fr.lua'); Absent=$false}
        @{Name='immutableOLD大小寫變體'; Side='old'; Files=@('loadoutmonitor_LOCALIZATION_ZH-TW.LUA'); Absent=$false}
        @{Name='immutableOLD非sidecar鄰檔'; Side='old'; Files=@('LoadoutMonitor_data.lua','LoadoutMonitor_localization_zh-tw.txt'); Absent=$true}
    ) {
        # Given：標準 zh-tw sidecar 兩側皆不存在，只在指定一側放非標準檔名。
        $extra = @{ OldExtraNames=@(); NewExtraNames=@() }
        if ($Side -ceq 'old') { $extra.OldExtraNames = $Files } else { $extra.NewExtraNames = $Files }
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $f = New-LoadoutWorksetFixture -Root $root -OldPresent $false -NewPresent $false @extra
        $dir = 'mods/LoadoutMonitor/scripts/mods/LoadoutMonitor'
        $tree = @(& git -C $root -c core.quotePath=false ls-tree -r --name-only $f.BaseOid -- $dir)
        $LASTEXITCODE | Should -Be 0
        foreach ($name in $Files) {
            # OLD 檔只存在於 immutable tree（working copy 已移除）；NEW 檔只存在於 staged 目錄。
            ($tree -ccontains "$dir/$name") | Should -Be ($Side -ceq 'old')
            @(Get-ChildItem -LiteralPath (Join-Path $root $dir) -Force | Where-Object Name -CEQ $name).Count | Should -Be 0
            @(Get-ChildItem -LiteralPath (Join-Path $f.StagingModPath 'scripts/mods/LoadoutMonitor') -Force |
                Where-Object Name -CEQ $name).Count | Should -Be ([int]($Side -ceq 'new'))
        }
        # When
        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -SyntaxCompilerForTest { 'valid' } -PassThru
        Test-Path -LiteralPath $f.OutputPath | Should -BeTrue
        $workset = Get-Content -LiteralPath $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        # Then：負例保留兩側三個具名條件單元；正例僅在非 sidecar 鄰檔時排除。
        Assert-LoadoutWorksetAbsenceDecision -Workset $workset -Absent $Absent -StaticOnly
    }
    # Scenario：Given 同 HEAD 的測試專用 repository，When 未提交 tracked 漂移，Then 歷史模式必須拒絕。
    # Purpose：避免 HEAD 未變就繼續強制舊 blocker；不修改真 Skill production。
    It 'UnitT90_歷史模式拒絕同HEAD工作內容漂移 <Hidden>' -ForEach @(@{Hidden=$false},@{Hidden=$true}) {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-TestTranslationRepositoryTemplate -RepositoryRoot $root
        $file = Join-Path $root 'production.lua'
        [IO.File]::WriteAllText($file, 'return "before"')
        & git -C $root add -- production.lua
        if ($LASTEXITCODE) { throw 'fixture add 失敗' }
        & git -C $root commit --quiet -m fixture
        if ($LASTEXITCODE) { throw 'fixture commit 失敗' }
        $oid = (& git -C $root rev-parse HEAD).Trim()
        $clean = Assert-LoadoutHistoricalBaseline -RepositoryRoot $root -ExpectedCommit $oid -AllowedUntracked @()
        $clean.workingContentVerified | Should -BeTrue
        if ($Hidden) {
            & git -C $root update-index --assume-unchanged -- production.lua
            if ($LASTEXITCODE) { throw 'fixture assume-unchanged 失敗' }
        }
        [IO.File]::WriteAllText($file, 'return "after"') # When：只有 fixture 的 production 漂移
        (& git -C $root rev-parse HEAD).Trim() | Should -BeExactly $oid
        { Assert-LoadoutHistoricalBaseline -RepositoryRoot $root -ExpectedCommit $oid -AllowedUntracked @() } | Should -Throw '*historical_baseline_*drift*'
    }
}
