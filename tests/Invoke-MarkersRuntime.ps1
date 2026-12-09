# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $PesterManifestPath,
    [Parameter(Mandatory)][string] $LuaJitPath,
    [Parameter(Mandatory)][string] $LuaJitReceiptPath,
    [string] $ResultPath,
    [Parameter(Mandatory)][string] $GameSourceRoot
)
$ErrorActionPreference = 'Stop'
Import-Module $PesterManifestPath -Force
$config = New-PesterConfiguration
$config.Run.Container = New-PesterContainer -Path (Join-Path $PSScriptRoot 'MarkersRuntime.Local.Cases.ps1') -Data @{
    LuaJitPath = $LuaJitPath; LuaJitReceiptPath = $LuaJitReceiptPath; GameSourceRoot = $GameSourceRoot }
$config.Run.PassThru = $true
$config.Output.Verbosity = 'Detailed'
if ($ResultPath) { $config.TestResult.Enabled = $true; $config.TestResult.OutputPath = $ResultPath }
$result = Invoke-Pester -Configuration $config
if (($result.PassedCount + $result.FailedCount) -eq 0 -or $result.FailedCount -or $result.FailedBlocksCount -or $result.FailedContainersCount -or $result.SkippedCount) { exit 1 }
exit 0
