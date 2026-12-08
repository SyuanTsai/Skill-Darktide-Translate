# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $InputRoot,
    [ValidateSet('Sources', 'Historical', 'StaticRed', 'Standard', 'RuntimeWorkset')][string] $Mode = 'Sources',
    [Parameter(Mandatory)][string] $PesterManifestPath,
    [string] $ResultPath,
    [string] $FullName,
    [string] $LuaJitPath,
    [string] $LuaJitReceiptPath
)
$ErrorActionPreference = 'Stop'
Import-Module $PesterManifestPath -Force
$config = New-PesterConfiguration
if ($Mode -ceq 'Standard') {
    $config.Run.Path = Join-Path $PSScriptRoot 'LoadoutPhaseA.Tests.ps1'
} else {
    $config.Run.Container = New-PesterContainer -Path (Join-Path $PSScriptRoot 'LoadoutPhaseA.Local.Cases.ps1') -Data @{
        InputRoot=$InputRoot; LuaJitPath=$LuaJitPath; LuaJitReceiptPath=$LuaJitReceiptPath }
}
$config.Run.PassThru = $true
# Pester 對 Tag 與 FullName 採聯集；獨立案例只設完整名稱，避免同 Tag 全數執行。
if ($FullName) {
    $describe = @{
        Sources='Loadout Phase A：真原包來源'; Historical='Loadout Phase A：固定歷史重現'
        StaticRed='Loadout Phase A：現有 seam 的靜態 Red'; Standard='Loadout Phase A：靜態單元層（無 runtime 證明）'
        RuntimeWorkset='Loadout Phase A：受管runtime工作集'
    }[$Mode]
    $config.Filter.FullName = @("$describe.$FullName")
} elseif ($Mode -cne 'Standard') { $config.Filter.Tag = @($Mode) }
$config.Output.Verbosity = 'Detailed'
if ($ResultPath) {
    $config.TestResult.Enabled = $true
    $config.TestResult.OutputPath = $ResultPath
}
$result = Invoke-Pester -Configuration $config
if (($result.PassedCount + $result.FailedCount) -eq 0 -or $result.FailedCount -or $result.FailedBlocksCount -or $result.FailedContainersCount -or $result.SkippedCount -or $result.InconclusiveCount) { exit 1 }
exit 0
