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
$runtime = @{ LuaJitPath=$LuaJitPath; LuaJitReceiptPath=$LuaJitReceiptPath; GameSourceRoot=$GameSourceRoot }
$execution = Get-Module LuaLocalizationExecution | Select-Object -First 1
$previousTimeout = & $execution { ${function:Get-LuaExecutionProcessTimeoutMilliseconds} }
$phases = [Collections.Generic.List[object]]::new()
$engine = {
    param($Driver, $InputSha, [byte[]] $Packet, $RunProcess)
    $mode = [Text.Encoding]::ASCII.GetString($Packet, 0, [Array]::IndexOf($Packet, [byte]10))
    $timer = [Diagnostics.Stopwatch]::StartNew()
    try {
        try { return & $RunProcess $LuaJitPath $Driver $Packet }
        catch {
            if ($_.Exception.Message -cnotmatch '^execution_[a-z_]+:') { throw }
            return [ordered]@{failure=$_.Exception.Message}
        }
    } finally {
        $timer.Stop()
        $phases.Add([ordered]@{mode=$mode; seconds=$timer.Elapsed.TotalSeconds})
    }
}.GetNewClosure()
$guard = 'local mod=get_mod("fixture"); if not mod then return end; '
$cases = @(
    @{name='top-level'; source=$guard+'local IU=require("scripts/managers/input/input_utils"); return {entry={en=IU.apply_color_to_input_text("F",{255,255,255,255})}}'}
    @{name='lazy-return'; source=$guard+'local function key_text(t) local IU=require("scripts/managers/input/input_utils"); return IU.apply_color_to_input_text(t,{255,255,255,255}) end; return {entry={en=key_text("F")}}'}
    @{name='lazy-upvalue'; source=$guard+'local IU; local function load() IU=require("scripts/managers/input/input_utils") end; load(); return {entry={en=IU.apply_color_to_input_text("F",{255,255,255,255})}}'}
    # A guest-owned mod-shaped table tests field invocation; the actual MOD
    # stub is intentionally immutable and is tested separately in Fix16Cases.
    @{name='markers-shaped-field'; source=$guard+'local mod={}; mod._get_x=function(t) local IU=require("scripts/managers/input/input_utils"); return IU.apply_color_to_input_text(t,{255,255,255,255}) end; return {entry={en=mod._get_x("F")}}'}
)
$results = [Collections.Generic.List[object]]::new()
try {
    & $execution { Set-Item -LiteralPath function:script:Get-LuaExecutionProcessTimeoutMilliseconds -Value { 30000 } }
    Set-LocalizationExecutionTestContext -Engine $engine
    foreach ($case in $cases) {
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($case.source)) @runtime
        if (-not $run.succeeded) { throw "$($case.name): $($run.blockers | ConvertTo-Json -Compress)" }
        $value = $run.output.units['return/entry'].en
        if ($value -cne '{#color(255,255,255)}F{#reset()}') { throw "$($case.name): unexpected output $value" }
        $results.Add([ordered]@{name=$case.name; value=$value; driverSha256=$run.driverSha256})
    }
} finally {
    & $execution { param($Previous) Set-Item -LiteralPath function:script:Get-LuaExecutionProcessTimeoutMilliseconds -Value $Previous } $previousTimeout
    Set-LocalizationExecutionTestContext
}
if ($phases.Count -eq 0 -or @($phases | Where-Object seconds -ge 30).Count -ne 0) { throw 'Missing timings or a process reached the deadline.' }
[ordered]@{cases=@($results.ToArray()); phases=@($phases.ToArray()); maxSeconds=($phases.seconds | Measure-Object -Maximum).Maximum} | ConvertTo-Json -Depth 10 -Compress
