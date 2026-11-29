# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $StatePath,
    [scriptblock] $HeartbeatAction,
    [switch] $PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'PathSafety.psm1') -Force -ErrorAction Stop

function Get-UtcTimestamp {
    [DateTimeOffset]::UtcNow.ToString('o')
}

function Get-FileSha256 {
    param([string] $Path)
    if ($HeartbeatAction) { $null = & $HeartbeatAction }
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $hasher = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
    try {
        $buffer = [byte[]]::new(1MB)
        while (($readCount = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $hasher.AppendData($buffer, 0, $readCount)
            if ($HeartbeatAction) { $null = & $HeartbeatAction }
        }
        [Convert]::ToHexString($hasher.GetHashAndReset()).ToLowerInvariant()
    }
    finally { $hasher.Dispose(); $stream.Dispose() }
}

function Assert-ContainedPath {
    param([string] $Candidate, [string] $Root, [string] $Label)
    $rootFull = [IO.Path]::GetFullPath($Root).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $candidateFull = [IO.Path]::GetFullPath($Candidate)
    $comparison = Get-PortablePathComparison -Root $rootFull
    if (-not $candidateFull.StartsWith($rootFull + [IO.Path]::DirectorySeparatorChar, $comparison)) {
        throw "$Label escapes its allowed root."
    }
    $candidateFull
}

function Assert-NoReparsePath {
    param(
        [string] $Path,
        [string] $Root,
        [string] $Label,
        [switch] $AllowMissingLeaf,
        [string] $ComparisonRoot
    )
    $rawRoot = [IO.Path]::GetFullPath($Root)
    $rootFull = if ([string]::Equals($rawRoot, [IO.Path]::GetPathRoot($rawRoot))) { $rawRoot } else { $rawRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) }
    $pathFull = [IO.Path]::GetFullPath($Path)
    $rootPrefix = if ($rootFull.EndsWith([IO.Path]::DirectorySeparatorChar) -or $rootFull.EndsWith([IO.Path]::AltDirectorySeparatorChar)) { $rootFull } else { $rootFull + [IO.Path]::DirectorySeparatorChar }
    $comparisonSource = if ([string]::IsNullOrWhiteSpace($ComparisonRoot)) { $rootFull } else { [IO.Path]::GetFullPath($ComparisonRoot) }
    $comparison = Get-PortablePathComparison -Root $comparisonSource
    if (-not $pathFull.Equals($rootFull, $comparison) -and
        -not $pathFull.StartsWith($rootPrefix, $comparison)) {
        throw "$Label escapes its physical verification root."
    }
    $relative = [IO.Path]::GetRelativePath($rootFull, $pathFull)
    $components = if ([string]::Equals($relative, '.')) { @() } else { @($relative -split '[\\/]') }
    $current = $rootFull
    $paths = @($rootFull)
    foreach ($component in $components) { $current = Join-Path $current $component; $paths += $current }
    for ($index = 0; $index -lt $paths.Count; $index++) {
        $candidate = $paths[$index]
        $item = $null
        try {
            # Inspect the link itself before treating a missing target as a missing path.
            $item = Get-Item -LiteralPath $candidate -Force -ErrorAction Stop
        }
        catch [Management.Automation.ItemNotFoundException] {
            if (Test-PortableReparseItem -Path $candidate -Label $Label -TrustedRoot $rootFull) {
                throw "$Label path contains a symlink or reparse point."
            }
            if ($AllowMissingLeaf -and $index -eq ($paths.Count - 1)) { continue }
            throw "$Label path component is missing."
        }
        catch {
            throw ('Unable to inspect {0} physical containment component: {1}' -f ([string]$Label), ([string]($_.Exception.Message)))
        }
        if (Test-PortableReparseItem -Path $candidate -Item $item -Label $Label -TrustedRoot $rootFull) {
            throw "$Label path contains a symlink or reparse point."
        }
    }
}

function Write-AtomicJson {
    param([string] $Path, $Value)
    if ($HeartbeatAction) { $null = & $HeartbeatAction }
    $fullPath = [IO.Path]::GetFullPath($Path)
    $parent = Split-Path -Parent $fullPath
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { throw 'Atomic JSON parent directory is missing.' }
    $temporary = Join-Path $parent ('.tmp-' + [guid]::NewGuid().ToString('N') + '.json')
    [IO.File]::WriteAllText($temporary, ($Value | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
    $null = Get-Content -LiteralPath $temporary -Raw | ConvertFrom-Json -AsHashtable
    [IO.File]::Move($temporary, $fullPath, $true)
}

function Write-Result {
    param($Value)
    if ($PassThru) { $Value } else { $Value | ConvertTo-Json -Depth 20 -Compress }
}

$stateFull = [IO.Path]::GetFullPath($StatePath)
Assert-NoReparsePath -Path $stateFull -Root ([IO.Path]::GetPathRoot($stateFull)) -Label 'Schema 15 state' -ComparisonRoot (Split-Path -Parent $stateFull)
if (-not (Test-Path -LiteralPath $stateFull -PathType Leaf)) { throw 'Schema 15 state file does not exist.' }
$state = Get-Content -LiteralPath $stateFull -Raw | ConvertFrom-Json -AsHashtable
if ([int]$state.schemaVersion -lt 15) { throw 'Localization workset deletion evidence applies only to Schema 15.' }
if (-not $state.localizationWorkset -or -not [string]::Equals([string]$state.localizationWorkset.status, 'applied')) { throw 'Applied localization workset state is missing.' }
if (-not $state.candidateGate -or -not [string]::Equals([string]$state.candidateGate.status, 'passed')) { throw 'Localization workset deletion requires a passed Candidate Gate.' }

$stateRunRoot = Split-Path -Parent $stateFull
if (-not $state.Contains('runRoot') -or [string]::IsNullOrWhiteSpace([string]$state.runRoot) -or
    -not $state.Contains('statePath') -or [string]::IsNullOrWhiteSpace([string]$state.statePath) -or
    -not ([IO.Path]::GetFullPath([string]$state.runRoot)).Equals(
        $stateRunRoot, (Get-PortablePathComparison -Paths @($stateRunRoot, [string]$state.runRoot))) -or
    -not ([IO.Path]::GetFullPath([string]$state.statePath)).Equals(
        $stateFull, (Get-PortablePathComparison -Paths @($stateFull, [string]$state.statePath)))) {
    throw 'Schema 15 state path differs from its fixed run root tuple.'
}
$runRoot = $stateRunRoot
$securityRoot = if ($state.Contains('repositoryRoot') -and -not [string]::IsNullOrWhiteSpace([string]$state.repositoryRoot)) {
    $null = Assert-ContainedPath -Candidate $runRoot -Root ([string]$state.repositoryRoot) -Label 'Run root'
    [string]$state.repositoryRoot
}
else { $runRoot }
$artifactsRoot = Assert-ContainedPath -Candidate ([string]$state.artifactsRoot) -Root $runRoot -Label 'Artifacts root'
$worksetPath = Assert-ContainedPath -Candidate ([string]$state.localizationWorkset.path) -Root $runRoot -Label 'Localization workset'
$reportPath = Assert-ContainedPath -Candidate ([string]$state.candidateGate.validationReportPath) -Root $artifactsRoot -Label 'Candidate Gate report'
$receiptPathValue = if ($state.localizationWorkset.Contains('deletionReceiptPath') -and -not [string]::IsNullOrWhiteSpace([string]$state.localizationWorkset.deletionReceiptPath)) {
    [string]$state.localizationWorkset.deletionReceiptPath
}
else { Join-Path $artifactsRoot 'localization-workset-deletion-receipt.json' }
$receiptPath = Assert-ContainedPath -Candidate $receiptPathValue -Root $artifactsRoot -Label 'Localization workset deletion receipt'

Assert-NoReparsePath -Path $stateFull -Root $securityRoot -Label 'Schema 15 state'
Assert-NoReparsePath -Path $artifactsRoot -Root $securityRoot -Label 'Artifacts root'
Assert-NoReparsePath -Path $worksetPath -Root $securityRoot -Label 'Localization workset' -AllowMissingLeaf
Assert-NoReparsePath -Path $reportPath -Root $securityRoot -Label 'Candidate Gate report'
Assert-NoReparsePath -Path $receiptPath -Root $securityRoot -Label 'Localization workset deletion receipt' -AllowMissingLeaf

if (-not (Test-Path -LiteralPath $reportPath -PathType Leaf)) { throw 'Candidate Gate report is missing before workset deletion.' }
$report = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json -AsHashtable
if (-not [string]::Equals([string]$report.result, 'passed') -or -not [string]::Equals([string]$report.runId, [string]$state.runId)) { throw 'Candidate Gate report is not a passed report for this run.' }
$worksetExists = Test-Path -LiteralPath $worksetPath -PathType Leaf
$receipt = if (Test-Path -LiteralPath $receiptPath -PathType Leaf) { Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable } else { $null }
$receiptShaBefore = if ($receipt) { Get-FileSha256 -Path $receiptPath } else { $null }
$reportShaBefore = Get-FileSha256 -Path $reportPath
$alreadyFinalized = -not $worksetExists -and $receipt -and [string]::Equals([string]$receipt.status, 'deleted') -and
    $state.localizationWorkset.Contains('deletedBeforePublish') -and [bool]$state.localizationWorkset.deletedBeforePublish -and
    $state.localizationWorkset.Contains('deletionReceiptSha256') -and [string]::Equals([string]$state.localizationWorkset.deletionReceiptSha256, $receiptShaBefore) -and
    $report.Contains('worksetDeletion') -and [string]::Equals([string]$report.worksetDeletion.receiptSha256, $receiptShaBefore) -and
    [string]::Equals([string]$state.candidateGate.validationReportSha256, $reportShaBefore)

if (-not $receipt) {
    if (-not $worksetExists) { throw 'Localization workset is missing without recoverable deletion evidence.' }
    $actualWorksetSha = Get-FileSha256 -Path $worksetPath
    if (-not [string]::Equals($actualWorksetSha, [string]$state.localizationWorkset.sha256)) { throw 'Localization workset SHA-256 changed before deletion.' }
    if (-not [string]::Equals($reportShaBefore, [string]$state.candidateGate.validationReportSha256)) { throw 'Candidate Gate report changed before deletion evidence was created.' }
    $receipt = [ordered]@{
        schemaVersion = 1
        workflowSchemaVersion = 15
        runId = $state.runId
        status = 'pending'
        worksetPath = $worksetPath
        worksetSha256 = $actualWorksetSha
        validationReportPath = $reportPath
        validationReportBeforeDeletionSha256 = $reportShaBefore
        createdAt = Get-UtcTimestamp
    }
    Assert-NoReparsePath -Path $receiptPath -Root $securityRoot -Label 'Localization workset deletion receipt' -AllowMissingLeaf
    Write-AtomicJson -Path $receiptPath -Value $receipt
}
else {
    $receiptPathComparison = Get-PortablePathComparison -Paths @($securityRoot, $worksetPath, $reportPath)
    if ([int]$receipt.schemaVersion -ne 1 -or [int]$receipt.workflowSchemaVersion -ne 15 -or
        -not [string]::Equals([string]$receipt.runId, [string]$state.runId) -or
        -not ([IO.Path]::GetFullPath([string]$receipt.worksetPath)).Equals($worksetPath, $receiptPathComparison) -or
        -not [string]::Equals([string]$receipt.worksetSha256, [string]$state.localizationWorkset.sha256) -or
        -not ([IO.Path]::GetFullPath([string]$receipt.validationReportPath)).Equals($reportPath, $receiptPathComparison) -or
        -not @('pending', 'deleted').Contains([string]$receipt.status)) {
        throw 'Localization workset deletion receipt does not match the current run tuple.'
    }
}

if (-not $receipt.Contains('validationReportBeforeDeletionSha256') -or
    [string]$receipt.validationReportBeforeDeletionSha256 -notmatch '^[0-9a-f]{64}$') {
    throw 'Localization workset deletion receipt has an invalid pre-deletion Candidate Gate report SHA-256.'
}
$stateDeletionFinalized = $state.localizationWorkset.Contains('deletedBeforePublish') -and [bool]$state.localizationWorkset.deletedBeforePublish
if (-not $stateDeletionFinalized -and
    -not [string]::Equals([string]$receipt.validationReportBeforeDeletionSha256, [string]$state.candidateGate.validationReportSha256)) {
    throw 'Localization workset deletion receipt does not match the pre-deletion Candidate Gate report in state.'
}
if ($worksetExists -and -not [string]::Equals($reportShaBefore, [string]$receipt.validationReportBeforeDeletionSha256)) {
    throw 'Candidate Gate report changed before localization workset deletion.'
}

if ([string]::Equals([string]$receipt.status, 'deleted') -and $worksetExists) { throw 'A finalized deletion receipt exists while the localization workset still exists.' }
if ([string]::Equals([string]$receipt.status, 'pending') -and $worksetExists) {
    if (-not [string]::Equals((Get-FileSha256 -Path $worksetPath), [string]$receipt.worksetSha256)) { throw 'Localization workset changed after deletion became pending.' }
    Assert-NoReparsePath -Path $worksetPath -Root $securityRoot -Label 'Localization workset'
    if ($HeartbeatAction) { $null = & $HeartbeatAction }
    [IO.File]::Delete($worksetPath)
    $worksetExists = $false
}
if ([string]::Equals([string]$receipt.status, 'pending') -and -not $worksetExists) {
    $receipt.status = 'deleted'
    $receipt.deletedAt = Get-UtcTimestamp
    Assert-NoReparsePath -Path $receiptPath -Root $securityRoot -Label 'Localization workset deletion receipt'
    Write-AtomicJson -Path $receiptPath -Value $receipt
}
if (-not [string]::Equals([string]$receipt.status, 'deleted') -or (Test-Path -LiteralPath $worksetPath)) { throw 'Localization workset deletion did not finalize.' }
$receiptSha = Get-FileSha256 -Path $receiptPath

$report = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json -AsHashtable
if ($report.Contains('worksetDeletion')) {
    if (-not [string]::Equals([string]$report.worksetDeletion.status, 'deleted') -or
        -not [string]::Equals([string]$report.worksetDeletion.worksetSha256, [string]$receipt.worksetSha256) -or
        -not [string]::Equals([string]$report.worksetDeletion.receiptSha256, $receiptSha)) {
        throw 'Candidate Gate report contains conflicting localization workset deletion evidence.'
    }
}
else {
    if (-not [string]::Equals((Get-FileSha256 -Path $reportPath), [string]$receipt.validationReportBeforeDeletionSha256)) {
        throw 'Candidate Gate report changed before deletion evidence could be bound.'
    }
    $report['worksetDeletion'] = [ordered]@{
        status = 'deleted'
        worksetSha256 = $receipt.worksetSha256
        receiptPath = $receiptPath
        receiptSha256 = $receiptSha
        deletedAt = $receipt.deletedAt
    }
    Assert-NoReparsePath -Path $reportPath -Root $securityRoot -Label 'Candidate Gate report'
    Write-AtomicJson -Path $reportPath -Value $report
}
$reportSha = Get-FileSha256 -Path $reportPath

$state.localizationWorkset.deletedBeforePublish = $true
$state.localizationWorkset.deletedSha256 = $receipt.worksetSha256
$state.localizationWorkset.deletionReceiptPath = $receiptPath
$state.localizationWorkset.deletionReceiptSha256 = $receiptSha
$state.candidateGate.validationReportSha256 = $reportSha
$state.candidateGate.localizationWorksetDeletionReceiptSha256 = $receiptSha
if ($state.Contains('completedStages') -and @($state.completedStages).Contains('validate') -and
    $state.Contains('stageTimings') -and $state.stageTimings.Contains('validate')) {
    $state.stageTimings.validate.artifactSha256 = $reportSha
}
$state.updatedAt = Get-UtcTimestamp
Assert-NoReparsePath -Path $stateFull -Root $securityRoot -Label 'Schema 15 state'
Write-AtomicJson -Path $stateFull -Value $state

Write-Result -Value ([ordered]@{
    result = 'passed'
    status = 'deleted'
    idempotent = [bool]$alreadyFinalized
    worksetSha256 = $receipt.worksetSha256
    receiptPath = $receiptPath
    receiptSha256 = $receiptSha
    validationReportPath = $reportPath
    validationReportSha256 = $reportSha
})
