# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $LuaJitPath,
    [Parameter(Mandatory)][string] $LuaJitReceiptPath,
    [Parameter(Mandatory)][string] $GameSourceRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '../../skills/auto-update-darktide-mod/scripts'
Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
Import-Module (Join-Path $scripts 'LuaLocalizationExecution.psm1') -Force
. (Join-Path $PSScriptRoot '../LocalizationExecutionFixtureSupport.ps1')
. (Join-Path $PSScriptRoot '../LocalizationFix15Cases.ps1')
$scanner = Get-Module LuaLocalizationScanner
$check = & $scanner { param($Path, $Receipt) Test-LuaJitTool -LuaJitPath $Path -LuaJitReceiptPath $Receipt } $LuaJitPath $LuaJitReceiptPath
if ($check.status -cne 'pass') { throw "$($check.id): $($check.actual)" }
$runtime = @{ LuaJitPath=$check.executablePath; LuaJitReceiptPath=$LuaJitReceiptPath; GameSourceRoot=$GameSourceRoot }

# Sort in guest-owned data so independently executed runs agree even when the
# game's original table iteration order varies. Names stay in memory only.
$inventorySource = 'local t={}; for _,n in ipairs(Color.list) do t[#t+1]=n end; table.sort(t); return {entry={en=table.concat(t,",")}}'
$inventory = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($inventorySource)) @runtime
if (-not $inventory.succeeded) { throw "Color inventory failed: $($inventory.blockers | ConvertTo-Json -Compress)" }
$names = @($inventory.output.units['return/entry'].en -split ',')
if ($names.Count -eq 0 -or @($names | Where-Object { $_ -cnotmatch '^[A-Za-z_][A-Za-z0-9_]*$' }).Count -ne 0 -or
    @($names | Sort-Object -Unique -CaseSensitive).Count -ne $names.Count) { throw 'Invalid Color list inventory.' }

$traceFunction = ${function:Get-LocalizationFix15FailureTrace}
$observed = [Collections.Generic.List[object]]::new()
$lua = $check.executablePath
$engine = {
    param($Driver, $InputSha, [byte[]] $Packet, $RunProcess)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    try {
        try { $result = & $RunProcess $lua $Driver $Packet }
        catch {
            if ($_.Exception.Message -cnotmatch '^execution_[a-z_]+:') { throw }
            $result = [ordered]@{ failure=$_.Exception.Message }
        }
    } finally { $timer.Stop() }
    if ($timer.Elapsed.TotalSeconds -ge 30 -or -not $result.Contains('failure') -or $result.failure -cnotmatch '^execution_game_error:') {
        throw "Unexpected pinned Color result at member $($observed.Count + 1)."
    }
    $traceTimer = [Diagnostics.Stopwatch]::StartNew()
    try { $trace = & $traceFunction $lua $Driver $Packet } finally { $traceTimer.Stop() }
    if ($traceTimer.Elapsed.TotalSeconds -ge 30 -or
        $trace -cnotmatch 'FIX15_FAIL execution_game_data_mutated:scripts/ui/hud/elements/combat_feed/hud_element_combat_feed_settings\.lua\.events' -or
        $trace -cmatch 'FIX15_FAIL execution_unsupported_call:get_mod:unexpected') {
        throw "The main reader or write boundary failed at member $($observed.Count + 1)."
    }
    $observed.Add([ordered]@{ normalSeconds=$timer.Elapsed.TotalSeconds; diagnosticSeconds=$traceTimer.Elapsed.TotalSeconds })
    return $result
}.GetNewClosure()

$execution = Get-Module LuaLocalizationExecution | Select-Object -First 1
$previousTimeout = & $execution { ${function:Get-LuaExecutionProcessTimeoutMilliseconds} }
try {
    & $execution { Set-Item -LiteralPath function:script:Get-LuaExecutionProcessTimeoutMilliseconds -Value { 30000 } }
    Set-LocalizationExecutionTestContext -Engine $engine
    foreach ($name in $names) {
        $source = 'local mod=get_mod("fixture"); if not mod then return end; local ok=pcall(Color["' + $name + '"],255,false); if ok then get_mod("unexpected_color") end; local S=require("scripts/ui/hud/elements/combat_feed/hud_element_combat_feed_settings"); local inserted=pcall(table.insert,S.events,1,{"x","x"}); if inserted then get_mod("unexpected") end; return {entry={en="stopped"}}'
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) @runtime
        if ($run.succeeded -or $run.blockers[0].code -cne 'execution_game_error') { throw "Pinned Color case failed at member $($observed.Count)." }
    }
} finally {
    & $execution { param($Previous) Set-Item -LiteralPath function:script:Get-LuaExecutionProcessTimeoutMilliseconds -Value $Previous } $previousTimeout
    Set-LocalizationExecutionTestContext
}
if ($observed.Count -ne $names.Count) { throw 'Not all pinned Color members were checked.' }
[ordered]@{
    members=$names.Count
    passed=$observed.Count
    driverSha256=$inventory.driverSha256
    namesSha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($names -join "`n")))).ToLowerInvariant()
    maxNormalSeconds=($observed.normalSeconds | Measure-Object -Maximum).Maximum
    maxDiagnosticSeconds=($observed.diagnosticSeconds | Measure-Object -Maximum).Maximum
} | ConvertTo-Json -Compress
