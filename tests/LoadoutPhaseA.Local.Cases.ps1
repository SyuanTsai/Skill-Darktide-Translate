# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
param([Parameter(Mandatory)][string] $InputRoot, [string] $LuaJitPath, [string] $LuaJitReceiptPath)
# 本機入口 Invoke-LoadoutPhaseA.ps1；刻意不使用 *.Tests.ps1，避免依賴私有原包的 consumer gate。
BeforeAll {
    $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
    Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
    Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
    . (Join-Path $PSScriptRoot 'LoadoutPhaseA.Support.ps1')
    function Read-ArchiveMember([string] $Archive, [string] $Member) {
        $start = [Diagnostics.ProcessStartInfo]::new('tar')
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        foreach ($arg in @('-xOf', $Archive, $Member)) { $start.ArgumentList.Add($arg) }
        $p = [Diagnostics.Process]::new()
        $memory = [IO.MemoryStream]::new()
        try {
            $p.StartInfo = $start
            $null = $p.Start()
            $err = $p.StandardError.ReadToEndAsync()
            $p.StandardOutput.BaseStream.CopyTo($memory)
            $p.WaitForExit()
            if ($p.ExitCode) { throw "tar 成員讀取失敗：$($err.GetAwaiter().GetResult())" }
            ,$memory.ToArray()
        } finally { $memory.Dispose(); $p.Dispose() }
    }
    function Get-OriginalArchive([string] $Side) {
        $name = if ($Side -ceq 'old') { '8444-1.9.6.rar' } else { '10189-1.9.7.rar' }
        $path = Join-Path $InputRoot "$Side/$name"
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "缺少必需原包：$path；不得 skip 或視為通過。" }
        $sha = if ($Side -ceq 'old') { '4d1cc042c3baf8295a85162a7b692386e3ebc45313ec8297e85f178e28133cc7' } else { '0a61c7900e2716df1dc84c51eb47b2d2d7d1705af430786d7b3f0ff506ee07a8' }
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha) { throw "原包 SHA256 不符：$Side" }
        $path
    }
}

Describe 'Loadout Phase A：受管runtime工作集' -Tag 'RuntimeWorkset' {
    BeforeAll {
        # 明確可選、沒有 double；沒有已驗 runtime 就不啟動此模式。
        if (-not $LuaJitPath -or -not $LuaJitReceiptPath) { throw 'RuntimeWorkset 必須提供既有 receipt-bound LuaJIT；不得用 fake runtime 或 skip。' }
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        Import-Module (Join-Path $scripts 'LuaLocalizationExecution.psm1') -Force
    }
    # Scenario：Given 未加 guard 的自身 get_mod 與 MOD 欄位寫入，When 受管 LuaJIT 執行，Then 只有精確合法形狀成功。
    # Purpose：記錄型 MOD 物件只接受 guest 自寫、識別字形狀、非 driver 方法的欄位；未寫入的讀取與其他 MOD 仍失敗。
    It 'RuntimeT10_記錄型mod欄位與自身get_mod <Name>' -ForEach @(
        @{Name='寫入後讀回'; Body="mod.lid = `"en`"`nmod.f = function(x) return x end`nlocal v = mod.f(mod.lid)"; Failure=$null}
        @{Name='寫入driver方法'; Body="mod.io_dofile = 1"; Failure='execution_global_write:mod:io_dofile'}
        @{Name='讀取未寫入欄位（DMF載入順序：nil）'; Body="local v = mod.version`nif v ~= nil then error(`"x`") end"; Failure=$null}
        @{Name='讀取未提供的DMF方法'; Body="local v = mod.get"; Failure='execution_unsupported_call:mod:get'}
        @{Name='非字串鍵'; Body="mod[1] = 2"; Failure='execution_global_write:mod:1'}
        @{Name='非識別字鍵'; Body="mod[`"a-b`"] = 2"; Failure='execution_global_write:mod:a-b'}
        @{Name='寫入nil'; Body="mod.x = nil"; Failure='execution_global_write:mod:x'}
        @{Name='其他MOD'; Body="local other = get_mod(`"Other`")"; Failure='execution_unsupported_call:get_mod:Other'}
    ) {
        $source = "local mod = get_mod(`"LoadoutMonitor`")`n$Body`nreturn {`n`ttitle = {`n`t`ten = `"Title`",`n`t},`n}`n"
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        if ($null -eq $Failure) {
            (@($run.blockers | ForEach-Object { "$($_.code):$($_.key)" }) -join "`n") | Should -BeExactly ''
            $run.succeeded | Should -BeTrue
            $run.outputSha256 | Should -Match '^[a-f0-9]{64}$'
            ($run.output | ConvertTo-Json -Depth 20 -Compress) | Should -Match '"title'
        } else {
            $run.succeeded | Should -BeFalse
            (@($run.blockers | ForEach-Object { "$($_.code):$($_.key)" }) -join "`n") | Should -BeExactly $Failure
        }
    }
    # Scenario：Given host 綁定的 locale 與已驗證缺檔的 sidecar 路徑，When 受管 LuaJIT 執行，Then 只有精確的 locale 讀取與唯讀缺檔探測成功。
    # Purpose：Managers 只提供 localization:language()；Mods 只提供 lua.io.open(已驗證缺檔路徑, "r") 並回傳 nil；其他成員、模式與路徑都失敗。
    It 'RuntimeT11_host語系與缺檔sidecar探測 <Name>' -ForEach @(
        @{Name='精確探測'; Body=$null; Locale='zh-tw'; Absent=$true; Failure=$null}
        @{Name='未綁定locale'; Body=$null; Locale=$null; Absent=$true; Failure='execution_unbound_global:Managers'}
        @{Name='未綁定缺檔'; Body=$null; Locale='zh-tw'; Absent=$false; Failure='execution_unbound_global:Mods'}
        @{Name='寫入模式'; Body='local f = _io.open(_mod_directory .. my_lid .. ".lua","w")'; Locale='zh-tw'; Absent=$true; Failure='execution_unsupported_call:Mods.lua.io.open'}
        @{Name='額外參數'; Body='local f = _io.open(_mod_directory .. my_lid .. ".lua","r",1)'; Locale='zh-tw'; Absent=$true; Failure='execution_unsupported_call:Mods.lua.io.open'}
        @{Name='未驗證路徑'; Body='local f = _io.open(_mod_directory .. my_lid .. "_x.lua","r")'; Locale='zh-tw'; Absent=$true; Failure='execution_unsupported_call:Mods.lua.io.open:./../mods/LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization_zh-tw_x.lua'}
        @{Name='Mods其他成員'; Body='local f = Mods.lua.os'; Locale='zh-tw'; Absent=$true; Failure='execution_unbound_global:Mods.lua.os'}
        @{Name='Managers其他成員'; Body='local u = Managers.ui'; Locale='zh-tw'; Absent=$true; Failure='execution_unbound_global:Managers.ui'}
        @{Name='language帶參數'; Body='local l = Managers.localization:language(1)'; Locale='zh-tw'; Absent=$true; Failure='execution_unsupported_call:Managers.localization:language'}
        @{Name='language錯接收者'; Body='local l = Managers.localization.language({})'; Locale='zh-tw'; Absent=$true; Failure='execution_unsupported_call:Managers.localization:language'}
        @{Name='寫入Managers'; Body='Managers.ui = 1'; Locale='zh-tw'; Absent=$true; Failure='execution_global_write:Managers.ui'}
        @{Name='讀取Application'; Body='local a = Application.user_setting("language_id")'; Locale='zh-tw'; Absent=$true; Failure='execution_unbound_global:Application.user_setting'}
    ) {
        $sidecar = './../mods/LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization_zh-tw.lua'
        $probe = if ($null -ne $Body) { $Body } else { 'local f = _io.open(_mod_directory .. my_lid .. ".lua","r")' }
        $source = @"
local mod = get_mod("LoadoutMonitor")
mod.lid = Managers and Managers.localization and Managers.localization:language() or Application.user_setting("language_id") or "en"
local lid = mod.lid
local _io = Mods.lua.io
local _mod_directory = "./../mods/"
local my_lid = "LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization_" .. lid
$probe
if f ~= nil then error("sidecar") end
return {
	title = {
		en = "Title " .. lid,
	},
}
"@
        $environment = @{}
        if ($Locale) { $environment.Locale = $Locale }
        if ($Absent) { $environment.AbsentFiles = @($sidecar) }
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath @environment
        if ($null -eq $Failure) {
            @($run.blockers).Count | Should -Be 0
            $run.succeeded | Should -BeTrue
            $json = $run.output | ConvertTo-Json -Depth 20 -Compress
            $json | Should -Match 'Title zh-tw'
            $json | Should -Match ([regex]::Escape('Mods.lua.io.open(' + $sidecar + ')'))
            $json | Should -Match ([regex]::Escape('Managers.localization:language()'))
        } else {
            $run.succeeded | Should -BeFalse
            (@($run.blockers | ForEach-Object { "$($_.code):$($_.key)" }) -join "`n") | Should -BeExactly $Failure
        }
    }
    # Scenario：Given Loadout 的 domodfile 形狀與同目錄 lookup 側載，When 受管 LuaJIT 執行，Then 只有綁定的側載可讀並記錄載入順序。
    # Purpose：io_dofile 只讀 host 以 SHA-256 綁定的位元組；未綁定路徑與 SHA 不符都在執行前或執行中失敗。
    It 'RuntimeT12_io_dofile側載lookup <Name>' -ForEach @(
        @{Name='綁定lookup'; Bind=$true; BadSha=$false; Failure=$null}
        @{Name='未綁定'; Bind=$false; BadSha=$false; Failure='execution_unbound_sideload:LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_lookup'}
        @{Name='SHA不符'; Bind=$true; BadSha=$true; Failure='execution_invalid_binding:'}
        @{Name='未載入的不可稽核兄弟檔'; Bind=$true; BadSha=$false; Sibling=$true; Failure=$null}
        @{Name='lookup不可稽核'; Bind=$true; BadSha=$false; LookupUnaudited=$true; Failure='execution_unbound_sideload:LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_lookup'}
    ) {
        $source = @"
local mod = get_mod("LoadoutMonitor")
mod.domodfile = function(name,folder)
	local file = folder and folder..name or name
	return mod:io_dofile("LoadoutMonitor/scripts/mods/LoadoutMonitor/"..file)
end
mod.datalookup = mod.domodfile("LoadoutMonitor_lookup")
local datalookup = mod.datalookup
return {
	title = {
		en = "Class " .. datalookup.class_index[1],
	},
}
"@
        $lookup = [Text.Encoding]::UTF8.GetBytes("local mod = get_mod(`"LoadoutMonitor`")`nlocal class_index = {`"veteran`",`"zealot`"}`nreturn {`n`tclass_index = class_index,`n}`n")
        $sha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($lookup)).ToLowerInvariant()
        if ($BadSha) { $sha = '0' * 64 }
        # 稽核改寫無法表達的多重指派：未被載入時不得阻擋證明，被載入時必須以未綁定失敗。
        $unaudited = [Text.Encoding]::UTF8.GetBytes("local t = {}`nlocal a`na, t.x = 1, 2`nreturn { class_index = {`"veteran`",`"zealot`"} }`n")
        if ($LookupUnaudited) { $lookup = $unaudited; $sha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($lookup)).ToLowerInvariant() }
        $sideloads = @(if ($Bind) { [ordered]@{ path='LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_lookup'; bytes=$lookup; sha256=$sha } })
        if ($Sibling) { $sideloads += [ordered]@{ path='LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor'; bytes=$unaudited; sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($unaudited)).ToLowerInvariant() } }
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -Sideloads $sideloads -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        if ($null -eq $Failure) {
            @($run.blockers).Count | Should -Be 0
            $run.succeeded | Should -BeTrue
            ($run.output | ConvertTo-Json -Depth 20 -Compress) | Should -Match 'Class veteran'
            @($run.output.loadedSideloads) | Should -Be @('LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_lookup')
        } else {
            $run.succeeded | Should -BeFalse
            (@($run.blockers | ForEach-Object { "$($_.code):$($_.key)" }) -join "`n") | Should -BeExactly $Failure
        }
    }
    # Scenario：Given string.format 的參數含 Localize 符號值，When 受管 LuaJIT 執行，Then 只有 %s／%% 格式且每個 %s 對應字串、符號或整數時，結果為同序串接。
    # Purpose：%s 對字串即原值、對整數即 tostring，所以符號串接與真字串格式化等價；其他指示詞、寬度、非整數、符號格式字串與參數個數不符都 fail-closed。
    It 'RuntimeT13_符號值string.format <Name>' -ForEach @(
        @{Name='天賦說明形狀'; Expr='string.format("%s: %s: %s",nt,Localize("loc_class_veteran_name"),Localize("loc_talent_x"))'; Failure=$null; Same='"Notable: "..Localize("loc_class_veteran_name")..": "..Localize("loc_talent_x")'}
        @{Name='顏色整數與百分號'; Expr='("{#color(%s,%s,%s)}%s%%"):format(0,206,209,Localize("loc_x"))'; Failure=$null; Same='"{#color(0,206,209)}"..Localize("loc_x").."%"'}
        @{Name='d指示詞'; Expr='string.format("%d %s",1,Localize("loc_x"))'; Failure='execution_unsupported_value:'}
        @{Name='寬度'; Expr='string.format("%5s",Localize("loc_x"))'; Failure='execution_unsupported_value:'}
        @{Name='未消耗參數的指示詞'; Expr='string.format("%s%c",Localize("loc_x"))'; Failure='execution_unsupported_value:'}
        @{Name='非整數'; Expr='string.format("%s%s",1.5,Localize("loc_x"))'; Failure='execution_unsupported_value:'}
        @{Name='參數過多'; Expr='string.format("%s",Localize("loc_x"),"y")'; Failure='execution_unsupported_value:'}
        @{Name='參數不足'; Expr='string.format("%s %s",Localize("loc_x"))'; Failure='execution_unsupported_value:'}
        @{Name='布林參數'; Expr='string.format("%s %s",true,Localize("loc_x"))'; Failure='execution_unsupported_value:'}
    ) {
        $source = "local mod = get_mod(`"LoadoutMonitor`")`nlocal nt = `"Notable`"`nreturn {`n`ttitle = {`n`t`ten = $Expr,`n`t},`n}`n"
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        if ($null -eq $Failure) {
            @($run.blockers).Count | Should -Be 0
            $run.succeeded | Should -BeTrue
            # 等價：與同序 .. 串接的符號輸出逐位元組相同。
            $sameSource = $source.Replace($Expr, $Same)
            $same = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($sameSource)) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            $same.succeeded | Should -BeTrue
            $actual = [string]$run.output.units['return/title'].en['$sym']
            $actual | Should -Not -BeNullOrEmpty
            $actual | Should -BeExactly ([string]$same.output.units['return/title'].en['$sym'])
        } else {
            $run.succeeded | Should -BeFalse
            (@($run.blockers | ForEach-Object { "$($_.code):$($_.key)" }) -join "`n") | Should -BeExactly $Failure
        }
    }
    # Scenario：Given 符號執行中的等值比較與計算鍵，When 受管 LuaJIT 以 audit 守衛執行，Then 只在符號值未進入比較或鍵時成功。
    # Purpose：Loadout 形狀（字串計算鍵、type／長度／nil 比較）可通過；符號值作為比較運算元、讀取鍵、建構鍵、指派鍵，或出現未守衛的鏈式比較，都以原始字元位置 fail-closed。
    It 'RuntimeT14_符號觀察執行期守衛 <Name>' -ForEach @(
        @{Name='原生觀察'; Body=''; Token=$null; Failure=$null}
        @{Name='符號在等值左側'; Body='local s = Localize("loc_x") == "x"'; Token='=='; Failure=$null}
        @{Name='符號在不等右側'; Body='local s = "x" ~= Localize("loc_x")'; Token='~='; Failure=$null}
        @{Name='符號對符號'; Body='local s = Localize("loc_x") == Localize("loc_x")'; Token='=='; Failure=$null}
        @{Name='符號為讀取鍵'; Body='local s = ({})[Localize("loc_x")]'; Token='['; Failure=$null}
        @{Name='符號為建構鍵'; Body='local s = { [Localize("loc_x")] = 1 }'; Token='['; Failure=$null}
        @{Name='符號為指派鍵'; Body='local s = {}; s[Localize("loc_x")] = 1'; Token='['; Failure=$null}
        @{Name='未守衛鏈式比較'; Body='local s = Localize("loc_x") and 1 == 1 == true'; Token='=='; Failure=$null}
        @{Name='保留識別字'; Body='local __localization_key = 1'; Token=$null; Failure='execution_unsupported_value:reserved_identifier'}
    ) {
        $base = "local lid = `"en`"`nlocal keys = {`"a`"}`nlocal t = {a = `"A`"}`nlocal v = t[keys[1]]`nif type(v) == `"string`" and #keys == 1 and lid ~= `"zh-cn`" and v ~= nil then v = v .. `"!`" end`n"
        $source = "local mod = get_mod(`"LoadoutMonitor`")`n$Body`n${base}return {`n`ttitle = {`n`t`ten = Localize(`"loc_title`"),`n`t},`n`tother = { [lid] = v },`n}`n"
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        if ($Failure) {
            $run.succeeded | Should -BeFalse
            (@($run.blockers | ForEach-Object { "$($_.code):$($_.key)" }) -join "`n") | Should -BeExactly $Failure
        } elseif ($Token) {
            $position = $source.IndexOf($Body, [StringComparison]::Ordinal) + $Body.IndexOf($Token, [StringComparison]::Ordinal)
            $run.symbolObservation | Should -BeExactly "$Token at main character $position"
        } else {
            @($run.blockers).Count | Should -Be 0
            $run.succeeded | Should -BeTrue
            $run.symbolObservation | Should -BeNullOrEmpty
            $run.output.symbolCount | Should -Be 1
            $run.output.units['return/other'].en | Should -BeExactly 'A!'
            [string]$run.output.units['return/title'].en['$sym'] | Should -Not -BeNullOrEmpty
        }
    }
    # Scenario：Given Loadout 職業名稱迴圈在 zh-tw locale 下執行，When 對照有靜態透傳前綴證明的文件，Then 真實 driver 輸出的列成為免翻譯透傳列。
    # Purpose：確認 driver 的符號編碼與透傳規則一致；值多一層串接或另寫 en 欄位時仍是 execution_unit_without_static_location。
    It 'RuntimeT15_職業名稱透傳列 <Name>' -ForEach @(
        @{Name='Loadout形狀'; Write='locr["game_class_name_"..class][lid] = Localize("loc_class_"..class.."_name")'; Pass=$true}
        @{Name='值再串接'; Write='locr["game_class_name_"..class][lid] = Localize("loc_class_"..class.."_name").."!"'; Pass=$false}
        @{Name='另寫en'; Write='locr["game_class_name_"..class][lid] = Localize("loc_class_"..class.."_name"); locr["game_class_name_"..class].en = "Class"'; Pass=$false}
    ) {
        $source = "local mod = get_mod(`"LoadoutMonitor`")`nlocal lid = Managers.localization:language()`nlocal locr = {`n`ttitle = {`n`t`ten = `"Title`",`n`t},`n}`nfor _,class in pairs({`"veteran`",`"zealot`"}) do`n`tlocr[`"game_class_name_`"..class] = locr[`"game_class_name_`"..class] or {}`n`t$Write`nend`nreturn locr`n"
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -Locale 'zh-tw'
        @($run.blockers).Count | Should -Be 0
        $run.succeeded | Should -BeTrue
        if ($Pass) {
            # 真實 driver 編碼：生成寫入路徑、僅 locale 欄位的符號值、空建構值。
            (@($run.output.generatedKeyWrites) -join ',') | Should -BeExactly 'return/game_class_name_veteran,return/game_class_name_zealot'
            (@($run.output.units['return/game_class_name_veteran'].Keys) -join ',') | Should -BeExactly 'zh-tw'
            $run.output.units['return/game_class_name_veteran']['zh-tw']['$sym'] |
                Should -BeExactly '{"kind":"call","name":"Localize","args":["loc_class_veteran_name"]}'
            ($run.output.constructionUnits['return/game_class_name_veteran'] | ConvertTo-Json -Depth 10 -Compress) | Should -BeExactly '{}'
        }
        InModuleScope LocalizationCoverage -Parameters @{ Run = $run; Pass = $Pass } {
            $document = [ordered]@{
                units = @([ordered]@{ unitId = 'u1'; containerPath = '$'; key = 'title'; blockedReason = $null
                    sourceExpression = [ordered]@{ raw = '"Title"' }; zhTwExpression = $null })
                gameLocalizedPassthroughPrefixes = @('game_class_name_')
            }
            if ($Pass) {
                $rows = Get-ExecutionRows $document $Run 'zh-tw'
                (@($rows.passthrough.Keys) -join ',') | Should -BeExactly 'return/game_class_name_veteran,return/game_class_name_zealot'
            } else {
                { Get-ExecutionRows $document $Run 'zh-tw' } | Should -Throw 'execution_unit_without_static_location:return/game_class_name_*'
            }
        }
    }
    # Scenario：Given Loadout mod_description 的 helper／Localize 形狀，When 以 pinned LuaJIT 執行並比對未證明來源缺口，Then 執行列完整覆蓋缺口。
    # Purpose：以真實 driver 編碼驗證 unproven_source_fields 解除條件；不符時輸出各條件結果供診斷。
    It 'RuntimeT21_helper單元表未證明欄位' {
        $source = "local mod = get_mod(`"LoadoutMonitor`")`nmod.color_text = function(R,G,B,text) return string.format(`"{#color(%s,%s,%s)}%s{#reset()}`",R,G,B,text) end`nlocal dnt = function(text,R,G,B) local L_text = Localize(text) if not R then return L_text else return mod.color_text(R,G,B,L_text) end end`nlocal generate = function(nt) return string.format(`"%s:\n%s: %s`",nt,dnt(`"loc_class_veteran_name`"),dnt(`"loc_talent_x`",0,206,209)) end`nlocal locr = {`n`tmod_description = {`n`t`ten = generate(`"Notable talents`"),`n`t`t[`"zh-cn`"] = generate(`"特别天赋`"),`n`t`t[`"zh-tw`"] = generate(`"特殊天賦`"),`n`t},`n}`nreturn locr`n"
        $bytes = [Text.Encoding]::UTF8.GetBytes($source)
        $run = Invoke-LuaLocalizationExecution -Bytes $bytes -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath # When
        @($run.blockers).Count | Should -Be 0 # Then
        $doc = Get-LuaLocalizationDocument -Bytes $bytes -SourceId 'helper-gap' -SyntaxCompilerForTest { 'valid' }
        InModuleScope LocalizationCoverage -Parameters @{ Run = $run; Document = $doc } {
            $key = 'return/mod_description'
            $final = $Run.output.units[$key]; $construction = $Run.output.constructionUnits[$key]
            $diag = @(
                'gaps=' + (@($Document.sourceInventory.unprovenFields | ForEach-Object { [string]$_.keyPath + '/' + [string]$_.reason }) -join ',')
                'units=' + (@($Document.units | ForEach-Object { [string]$_.containerPath + '|' + [string]$_.key }) -join ',')
                'final=' + (@($final.Keys) -join ',') + ' construction=' + (@($construction.Keys) -join ',')
                'supported=' + (@($construction.Keys | ForEach-Object { [string]$_ + ':' + (Test-LocalizationExecutionSupportedValue $construction[$_]) }) -join ',')
                'equal=' + (@($construction.Keys | ForEach-Object { [string]$_ + ':' + (Test-LocalizationExecutionValueEqual $construction[$_] $final[$_]) }) -join ',')
                'observed=' + (Test-ExecutionUnprovenFieldsObserved $Document $Run)
            ) -join ' | '
            $diag | Should -BeLike '*observed=True'
        }
    }
    # Scenario：Given NEW myl_nt 及四種兩側 sidecar 狀態，When 真工作集執行，Then 僅雙缺可排除條件鍵。
    # Purpose：保留 runtime 版本的同一入口驗收預期；本機缺 runtime 時明列未執行。
    It 'InterT80_NEW受管runtime雙側缺檔決策 <Name>' -ForEach @(
        @{Name='雙缺'; OldPresent=$false; NewPresent=$false; Absent=$true}
        @{Name='只有OLD有'; OldPresent=$true; NewPresent=$false; Absent=$false}
        @{Name='只有NEW有'; OldPresent=$false; NewPresent=$true; Absent=$false}
        @{Name='雙有'; OldPresent=$true; NewPresent=$true; Absent=$false}
    ) {
        $f = New-LoadoutWorksetFixture -Root (Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))) -OldPresent $OldPresent -NewPresent $NewPresent -NewShape
        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -PassThru
        $workset = Get-Content -LiteralPath $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        Assert-LoadoutWorksetAbsenceDecision -Workset $workset -Absent $Absent
        foreach ($side in @('old','new')) {
            if ($Absent) {
                $workset[$side].coverage['executionFailure'] | Should -BeNullOrEmpty
                $workset[$side].coverage.executionProof.driverSha256 | Should -Match '^[a-f0-9]{64}$'
            } else {
                # 任一側有 sidecar 時沒有雙缺證明，不綁定原生探測；兩側維持 fail-closed。
                $workset[$side].coverage['executionFailure'] | Should -BeExactly 'execution_unbound_global:Mods'
            }
        }
    }
}
Describe 'Loadout Phase A：真原包來源' -Tag 'Sources' {
    # Scenario：Given 固定 OLD 或 NEW 原包，When 獨立校驗，Then 大小、兩雜湊及全部成員精確相符。
    # Purpose：不依賴其他測試先執行，防止替代包、旁系 localization 或 lookup 替換。
    foreach ($archiveCase in @(
        @{Side='old'; Size=26130; Md5='cf64316164ce9489d59ac70bdd8958fd'}
        @{Side='new'; Size=27897; Md5='b5921f7cf5d355c1194226b8c011a5fd'}
    )) {
    # Scenario：Given 指定單一版本，When 獨立啟動此案例，Then 自行驗明雜湊及完整成員。
    # Purpose：在 discovery 使用具體版本名，支援 Pester FullName 單案篩選。
    It "InterT10_原包雜湊與精確成員 $($archiveCase.Side)" -ForEach @($archiveCase) {
        $path = Get-OriginalArchive $Side # Given（每案都校驗 SHA256）
        $members = @(& tar -tf $path) # When
        $LASTEXITCODE | Should -Be 0 # Then
        (Get-Item -LiteralPath $path).Length | Should -Be $Size
        (Get-FileHash -LiteralPath $path -Algorithm MD5).Hash.ToLowerInvariant() | Should -BeExactly $Md5
        $base = 'LoadoutMonitor/scripts/mods/LoadoutMonitor'
        $expected = @('LoadoutMonitor/LoadoutMonitor.mod', 'LoadoutMonitor', 'LoadoutMonitor/scripts', 'LoadoutMonitor/scripts/mods', $base)
        foreach ($suffix in @('', '_data', '_localization', '_lookup', '_groupfinder', '_lobby', '_scoreboard', '_team_talent', '_hub')) {
            $expected += "$base/LoadoutMonitor$suffix.lua"
        }
        if ($Side -ceq 'new') { $expected += "$base/LoadoutMonitor_Replays.lua" }
        ($members | Sort-Object -CaseSensitive) -join "`n" | Should -BeExactly (($expected | Sort-Object -CaseSensitive) -join "`n")
        # 精確 lookup 成員可讀；封存包 SHA 綁定其 bytes，無 datalookup runtime 相等的主張。
        $lookup = Read-ArchiveMember $path "$base/LoadoutMonitor_lookup.lua"
        $lookup.Length | Should -BeGreaterThan 0
    }
    }
}
Describe 'Loadout Phase A：固定歷史重現' -Tag 'Historical' {
    BeforeAll {
        $baseline = Assert-LoadoutHistoricalBaseline -RepositoryRoot (Split-Path -Parent $PSScriptRoot)
        Write-Information ($baseline | ConvertTo-Json -Compress) -InformationAction Continue
    }
    # Scenario：Given 各自驗雜湊的真原包，When 無 compiler double 掃描真 bytes，Then 三個同名阻擋皆存在。
    # Purpose：重現正式 scanner 根因；LuaJIT 缺失只記錄，從不拿它充當目標 Red。
    foreach ($case in @(@{Side='old'; Count=254}, @{Side='new'; Count=266})) {
    # Scenario：Given 完整固定基線及具名原包，When 單獨掃描，Then 重現歷史單元與 blocker。
    # Purpose：只在完整基線內容符合時鎖定舊行為，且可按版本單選。
    It "InterT20_歷史真原包三個同名scan阻擋 $($case.Side)" -ForEach @($case) {
        $path = Get-OriginalArchive $Side # Given
        $bytes = Read-ArchiveMember $path 'LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization.lua'
        $doc = Get-LuaLocalizationDocument -Bytes $bytes -SourceId "loadout-original-$Side" # When
        $coverage = Get-LocalizationSourceCoverage -Document $doc
        # Then
        $doc.units.Count | Should -Be $Count
        $blocks = @($coverage.blockedUnits | Where-Object reason -CEQ 'unsupported_generated_localization_call')
        $blocks.Count | Should -Be 3
        ($blocks.key | Sort-Object -CaseSensitive) -join "`n" | Should -BeExactly (@(
            'generate_translation(my_lid.common,nil,nil,lid)',
            'generate_translation(my_lid.notable,"highlight_",nil,lid)',
            'generate_translation(my_lid.talents,"def_",nil,lid)'
        ) -join "`n")
        $coverage.keyPathsProven | Should -BeFalse
        Write-Information ("{0}: documentBlockedReasons={1}" -f $Side, ($doc.documentBlockedReasons -join ',')) -InformationAction Continue
    }
}
}
Describe 'Loadout Phase A：現有 seam 的靜態 Red' -Tag 'StaticRed' {
    # Scenario：Given 真原包及雜湊，When 既有 scanner 掃描，Then 應識別正確 loader 路徑及三條件單元。
    # Purpose：直接將縮小 Red 綁回兩個真原包；不要求未提供的 runtime 或新 API。
    foreach ($case in @(@{Side='old'}, @{Side='new'})) {
    # Scenario：Given 具名版本原包，When scanner 掃描，Then 必須暴露精確條件證據。
    # Purpose：OLD/NEW 在 discovery 展開，支援真正單案執行。
    It "InterT20_真原包應暴露精確sidecar路徑 $($case.Side)" -ForEach @($case) {
        $path = Get-OriginalArchive $Side # Given
        $bytes = Read-ArchiveMember $path 'LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization.lua'
        $doc = Get-LuaLocalizationDocument -Bytes $bytes -SourceId "loadout-original-red-$Side" # When
        # Then：單獨驗既有 scanner metadata，不讓缺 LuaJIT 的 document reason 造成 Red。
        Assert-LoadoutLoaderEvidence $doc
    }
}

}
