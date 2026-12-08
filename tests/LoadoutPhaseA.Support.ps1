# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
# 僅供靜態單元層；成功的 compile double 不提供 runtime、語系或收據證明。
function Read-LoadoutStaticDocument([string] $Text) {
    Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($Text)) -SourceId 'loadout-phase-a-static' -SyntaxCompilerForTest { 'valid' }
}

function New-LoadoutReducedSource([switch] $Loader, [switch] $LegacyRecognizedCondition) {
    $lua = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures/localization-coverage/LoadoutMonitor.old.lua'))
    if (-not $Loader) { return $lua }
    # 縮小 fixture 沿用已存在的產生器；此處僅新增自行編寫的 loader 測試形狀。
    $head = @'
local mod = get_mod("LoadoutMonitor")
local _io = Mods.lua.io
mod.lid = Managers and Managers.localization and Managers.localization:language() or Application.user_setting("language_id") or "en"
local lid = mod.lid
'@
    $tail = @'
if lid and type(lid) == "string" then
    local _mod_directory = "./../mods/"
    local my_lid = "LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization_" .. lid
    local file = _io.open(_mod_directory .. my_lid .. ".lua","r")
    if file ~= nil then
        file:close()
        my_lid = mod:io_dofile(my_lid)
        if my_lid.common then
            local myl_nt = my_lid.common.player_notable_talents or my_lid.common.setting_player_notable_talents
            if myl_nt then
                my_lid.common.mod_description = generate_notable_talents_description(myl_nt)
            end
            generate_translation(my_lid.common,nil,nil,lid)
        end
        if my_lid.talents then generate_translation(my_lid.talents,"def_",nil,lid) end
        if my_lid.notable then generate_translation(my_lid.notable,"highlight_",nil,lid) end
    end
end
return locr
'@
    if ($LegacyRecognizedCondition) { $tail = $tail.Replace('if myl_nt then', 'if my_nt then') }
    $head + "`n" + $lua.Replace('return locr', $tail)
}

function Get-LoadoutConditionalKeys {
    @('generate_translation(my_lid.common,nil,nil,lid)',
      'generate_translation(my_lid.notable,"highlight_",nil,lid)',
      'generate_translation(my_lid.talents,"def_",nil,lid)')
}

function Set-LoadoutSingleMutation([string] $Source, [string] $From, [string] $To) {
    ([regex]::Matches($Source, [regex]::Escape($From))).Count | Should -Be 1
    $changed = $Source.Replace($From, $To)
    ([regex]::Matches($changed, [regex]::Escape($From))).Count | Should -Be 0
    ([regex]::Matches($changed, [regex]::Escape($To))).Count | Should -Be 1
    $changed
}

function Assert-LoadoutControlUnits($Reference, $Actual, [string[]] $ExceptKeys = @()) {
    foreach ($key in @('title','def_executioner','highlight_shout','new_option',
        'player_Feats_order_1','player_Feats_order_2','player_Feats_order_3','player_Feats_order_4')) {
        if ($key -cin $ExceptKeys) { continue }
        $expected = @($Reference.units | Where-Object key -CEQ $key)
        $found = @($Actual.units | Where-Object key -CEQ $key)
        $expected.Count | Should -Be 1
        $found.Count | Should -Be 1
        $found[0].sourceExpression.raw | Should -BeExactly $expected[0].sourceExpression.raw
        $found[0].zhTwExpression.raw | Should -BeExactly $expected[0].zhTwExpression.raw
        $found[0].positionalZhTwValue | Should -BeExactly $expected[0].positionalZhTwValue
    }
    ($Actual.units | Where-Object key -CEQ 'title').zhTwExpression.raw | Should -BeExactly '"配裝監控"'
}

function Assert-LoadoutLoaderEvidence($Document) {
    $Document.zhTwSidecarPath | Should -BeExactly 'LoadoutMonitor/scripts/mods/LoadoutMonitor/LoadoutMonitor_localization_zh-tw.lua'
    $Document.zhTwSidecarLocaleBindingProven | Should -BeTrue
    (@($Document.units | Where-Object conditionalZhTwSidecar).key | Sort-Object -CaseSensitive) -join "`n" |
        Should -BeExactly ((Get-LoadoutConditionalKeys) -join "`n")
}

function Assert-LoadoutHistoricalBaseline {
    param([Parameter(Mandatory)][string] $RepositoryRoot,
        [string] $ExpectedCommit = 'c7546c0df0b6aef15d5bbadc47aa8efb05695ea2',
        [string[]] $AllowedUntracked = @('tests/LoadoutPhaseA.Tests.ps1','tests/LoadoutPhaseA.Support.ps1',
            'tests/LoadoutPhaseA.Local.Cases.ps1','tests/Invoke-LoadoutPhaseA.ps1'))
    $head = (& git -C $RepositoryRoot rev-parse HEAD).Trim()
    if ($LASTEXITCODE -or $head -cne $ExpectedCommit) { throw 'historical_baseline_head_mismatch' }
    & git -C $RepositoryRoot diff --no-ext-diff --quiet HEAD --
    if ($LASTEXITCODE) { throw 'historical_baseline_tracked_drift' }
    & git -C $RepositoryRoot diff --no-ext-diff --cached --quiet HEAD --
    if ($LASTEXITCODE) { throw 'historical_baseline_index_drift' }
    $others = @(& git -C $RepositoryRoot -c core.quotePath=false ls-files --others --exclude-standard)
    if ($LASTEXITCODE) { throw 'historical_baseline_inventory_failed' }
    foreach ($path in $others) {
        if ($path -cnotin $AllowedUntracked) { throw "historical_baseline_untracked_drift:$path" }
    }
    # 直接雜湊每個 tracked 工作檔：即使 assume-unchanged 遮蔽 diff，也不能只憑 HEAD 通過。
    $entries = @(& git -C $RepositoryRoot -c core.quotePath=false ls-tree -r '--format=%(objectmode) %(objectname) %(path)' $ExpectedCommit)
    if ($LASTEXITCODE -or -not $entries.Count) { throw 'historical_baseline_tree_failed' }
    $paths = @(); $expected = @()
    foreach ($entry in $entries) {
        if ($entry -cnotmatch '^100(644|755) ([a-f0-9]{40}) (.+)$') { throw 'historical_baseline_unsupported_entry' }
        $expected += $Matches[2]; $paths += $Matches[3]
    }
    $start = [Diagnostics.ProcessStartInfo]::new('git')
    $start.WorkingDirectory = $RepositoryRoot
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.ArgumentList.Add('hash-object'); $start.ArgumentList.Add('--stdin-paths')
    $p = [Diagnostics.Process]::new()
    try {
        $p.StartInfo = $start; $null = $p.Start()
        $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
        foreach ($path in $paths) { $p.StandardInput.WriteLine($path) }
        $p.StandardInput.Close(); $p.WaitForExit()
        $hashes = @($out.GetAwaiter().GetResult().Trim() -split '\r?\n')
        if ($p.ExitCode -or $hashes.Count -ne $expected.Count) { throw "historical_baseline_hash_failed:$($err.GetAwaiter().GetResult())" }
        for ($i = 0; $i -lt $paths.Count; $i++) {
            if ($hashes[$i] -cne $expected[$i]) {
                # 固定 tree 的 LICENSE 本身是 mixed EOL；原始 blob 可相等，不能強制再正規化。
                $raw = (& git -C $RepositoryRoot hash-object --no-filters -- $paths[$i]).Trim()
                if ($LASTEXITCODE -or $raw -cne $expected[$i]) { throw "historical_baseline_content_drift:$($paths[$i])" }
            }
        }
    } finally { $p.Dispose() }
    [ordered]@{ commit=$head; trackedFiles=$paths.Count; workingContentVerified=$true }
}

function New-LoadoutWorksetFixture {
    param([string] $Root, [bool] $OldPresent, [bool] $NewPresent,
        [switch] $NewShape, [string[]] $OldExtraNames = @(), [string[]] $NewExtraNames = @())
    # 沿用既有靜態 fixture 與真 Git OLD；不建立假的 runtime 或執行結果。
    New-TestTranslationRepositoryTemplate -RepositoryRoot $Root
    $relative = 'scripts/mods/LoadoutMonitor/LoadoutMonitor_localization.lua'
    $mod = Join-Path $Root 'mods/LoadoutMonitor'
    $oldPath = Join-Path $mod $relative
    $stage = Join-Path $Root 'runs/review/staging/localization-workset-input/LoadoutMonitor'
    $newPath = Join-Path $stage $relative
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $oldPath))
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $newPath))
    $lua = New-LoadoutReducedSource -Loader -LegacyRecognizedCondition:(-not $NewShape)
    [IO.File]::WriteAllText($oldPath, $lua)
    [IO.File]::WriteAllText($newPath, $lua)
    $sidecar = 'return {common={title="配裝監控"},talents={executioner="處"},notable={shout="吼"}}'
    if ($OldPresent) { [IO.File]::WriteAllText(($oldPath -creplace '_localization\.lua$', '_localization_zh-tw.lua'), $sidecar) }
    if ($NewPresent) { [IO.File]::WriteAllText(($newPath -creplace '_localization\.lua$', '_localization_zh-tw.lua'), $sidecar) }
    # 非標準檔名（其他語系、大小寫變體、非 sidecar 鄰檔）只放在指定一側的 sidecar 目錄。
    foreach ($name in $OldExtraNames) { [IO.File]::WriteAllText((Join-Path (Split-Path -Parent $oldPath) $name), $sidecar) }
    foreach ($name in $NewExtraNames) { [IO.File]::WriteAllText((Join-Path (Split-Path -Parent $newPath) $name), $sidecar) }
    & git -C $Root add -- mods
    if ($LASTEXITCODE) { throw 'fixture Git add 失敗' }
    & git -C $Root commit --quiet -m fixture
    if ($LASTEXITCODE) { throw 'fixture Git commit 失敗' }
    $oid = (& git -C $Root rev-parse HEAD).Trim()
    if ($LASTEXITCODE) { throw 'fixture Git HEAD 失敗' }
    # 移除 working OLD 的 sidecar（只動自己建立的 fixture），強制 OLD 判定依 immutable tree。
    $oldSidecar = $oldPath -creplace '_localization\.lua$', '_localization_zh-tw.lua'
    # 只依 OldPresent 移除；Test-Path 在 Windows 不分大小寫，會誤刪大小寫變體。
    if ($OldPresent) { Remove-Item -LiteralPath $oldSidecar }
    foreach ($name in $OldExtraNames) { Remove-Item -LiteralPath (Join-Path (Split-Path -Parent $oldPath) $name) }
    $review = Join-Path $Root 'runs/review/review-artifacts'
    $null = [IO.Directory]::CreateDirectory($review)
    @{ RepositoryRoot=$Root; BaseOid=$oid; ModRelativePath='mods/LoadoutMonitor'; StagingModPath=$stage
       SourceId='loadout-workset-static'; OutputPath=(Join-Path $review 'localization-workset.json') }
}

function Assert-LoadoutWorksetAbsenceDecision($Workset, [bool] $Absent, [switch] $StaticOnly) {
    [bool]$Workset.new.zhTwSidecar['absenceVerified'] | Should -Be $Absent
    $keys = @(Get-LoadoutConditionalKeys)
    foreach ($side in @('old','new')) {
        $present = @($Workset.units | Where-Object { $_[$side] -and $_[$side].key -cin $keys } | ForEach-Object { $_[$side].key } | Sort-Object -CaseSensitive)
        if ($Absent) { $present.Count | Should -Be 0 }
        else { $present -join "`n" | Should -BeExactly ($keys -join "`n") }
    }
    ($Workset.units | Where-Object { $_.new -and $_.new.key -cnotin $keys }).new.key | Sort-Object |
        Join-String -Separator ',' | Should -BeExactly 'def_executioner,highlight_shout,new_option,player_Feats_order_1,player_Feats_order_2,player_Feats_order_3,player_Feats_order_4,title'
    ($Workset.units | Where-Object key -CEQ 'title').new.zhTwExpression.raw | Should -BeExactly '"配裝監控"'
    ($Workset.units | Where-Object key -CEQ 'def_executioner').new.positionalZhTwValue | Should -BeExactly '處'
    ($Workset.units | Where-Object key -CEQ 'highlight_shout').new.positionalZhTwValue | Should -BeExactly '吼'
    Write-Information ([ordered]@{ staticOnly=[bool]$StaticOnly; status=$Workset.status; absenceVerified=[bool]$Workset.new.zhTwSidecar['absenceVerified']
        oldExecutionFailure=$Workset.old.coverage['executionFailure']; newExecutionFailure=$Workset.new.coverage['executionFailure'] } |
        ConvertTo-Json -Compress) -InformationAction Continue
}
