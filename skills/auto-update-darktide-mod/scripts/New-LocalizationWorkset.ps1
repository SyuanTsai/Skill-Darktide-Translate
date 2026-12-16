# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $RepositoryRoot,
    [Parameter(Mandatory)][string] $BaseOid,
    [Parameter(Mandatory)][string] $ModRelativePath,
    [Parameter(Mandatory)][string] $StagingModPath,
    [Parameter(Mandatory)][string] $OutputPath,
    [string] $SourceId,
    [ValidateSet('update', 'improve')]
    [string] $TranslationMode = 'update',
    [ValidateNotNullOrEmpty()][string] $ModelId,
    [switch] $ReviewPositionalLabelChanges,
    [string] $DynamicListMapPath,
    [string] $TerminologyRequestPath,
    [long] $ExpectedNexusId,
    [long] $ExpectedMainFileId,
    [scriptblock] $HeartbeatAction,
    [scriptblock] $SyntaxCompilerForTest,
    [string] $LuaJitPath,
    [switch] $PassThru,
    [string] $LuaJitReceiptPath,
    [string] $GameSourceRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'LuaLocalizationScanner.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'PathSafety.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'LocalizationWorksetContract.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'LocalizationCoverage.psm1') -Force -ErrorAction Stop

function Invoke-Heartbeat { if ($HeartbeatAction) { $null = & $HeartbeatAction } }

function Get-Sha256Bytes {
    param([byte[]] $Bytes)
    Invoke-Heartbeat
    $hasher = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
    try {
        for ($offset = 0; $offset -lt $Bytes.Length; $offset += 1MB) {
            $count = [Math]::Min(1MB, $Bytes.Length - $offset)
            $hasher.AppendData($Bytes, $offset, $count)
            Invoke-Heartbeat
        }
        [Convert]::ToHexString($hasher.GetHashAndReset()).ToLowerInvariant()
    }
    finally { $hasher.Dispose() }
}

function Copy-StreamWithHeartbeat {
    param([IO.Stream] $Source, [IO.Stream] $Destination)
    Invoke-Heartbeat
    $buffer = [byte[]]::new(1MB)
    while (($readCount = $Source.Read($buffer, 0, $buffer.Length)) -gt 0) {
        $Destination.Write($buffer, 0, $readCount)
        Invoke-Heartbeat
    }
}

function Read-FileBytesWithHeartbeat {
    param([string] $Path)
    $source = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $memory = [IO.MemoryStream]::new()
    try { Copy-StreamWithHeartbeat -Source $source -Destination $memory; $memory.ToArray() }
    finally { $memory.Dispose(); $source.Dispose() }
}

function Write-Result {
    param($Value, [Collections.IDictionary] $Workset, [AllowNull()] $Side)
    if (-not $Value.Contains('blockingContract')) {
        $report = if ($null -ne $Workset -and $Workset.Contains('blockingContract')) {
            [ordered]@{
                blockingContract = $Workset.blockingContract; outcome = $Workset.outcome
                blockers = @($Workset.blockers); humanDecisions = @($Workset.humanDecisions)
            }
        } elseif ($null -ne $Workset) {
            $oldCoverage = if ($Workset.old.Contains('coverage')) { $Workset.old.coverage } else { $null }
            $newCoverage = if ($Workset.new.Contains('coverage')) { $Workset.new.coverage } else { $null }
            Get-LocalizationBlockingReport -Status ([string]$Workset.status) -Records @($Workset.units) -OldCoverage $oldCoverage -NewCoverage $newCoverage
        } else {
            Get-LocalizationBlockingReport -Status ([string]$Value.status) -Reason ([string]$Value['reason']) -Side $Side
        }
        foreach ($field in @('blockingContract', 'outcome', 'blockers', 'humanDecisions')) { $Value[$field] = $report[$field] }
    }
    $reason = $Value['reason']
    if ($reason -and $reason.StartsWith('integrity_receipt_', [StringComparison]::Ordinal)) {
        $Value.luajitIntegrity = 'blocked (receipt verification failed)'
        $Value.luajitProvenance = 'NOT VERIFIED (no independent build witness)'
    }
    else {
        foreach ($field in $luaJitInstallIntegrity.evidence.Keys) { $Value[$field] = $luaJitInstallIntegrity.evidence[$field] }
    }
    if ($null -ne $Workset) {
        foreach ($side in @('new', 'old')) {
            $coverage = $Workset[$side]['coverage']
            if ($null -ne $coverage -and $coverage.Contains('moodListProvenance')) {
                $Value.moodListProvenance = $coverage.moodListProvenance
                break
            }
        }
    }
    if ($PassThru) { $Value } else { $Value | ConvertTo-Json -Depth 30 -Compress -EscapeHandling EscapeNonAscii }
}

function Get-ScanIntegrityFailure {
    param([Collections.IDictionary[]] $Documents)
    if ($LuaJitReceiptPath) {
        $reason = Get-LuaJitScanIntegrityReason $Documents
        if ($reason) { [ordered]@{ result = 'blocked'; status = 'blocked'; reason = $reason } }
    }
}

function Write-AtomicJson {
    param([string] $Path, $Value)
    Invoke-Heartbeat
    $parent = Split-Path -Parent ([IO.Path]::GetFullPath($Path))
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $temporary = Join-Path $parent ('.tmp-' + [guid]::NewGuid().ToString('N') + '.json')
    [IO.File]::WriteAllText($temporary, ($Value | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
    $null = Get-Content -LiteralPath $temporary -Raw | ConvertFrom-Json -AsHashtable
    [IO.File]::Move($temporary, [IO.Path]::GetFullPath($Path), $true)
}

function Get-FileSha256 {
    param([string] $Path)
    Invoke-Heartbeat
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $hasher = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
    try {
        $buffer = [byte[]]::new(1MB)
        while (($readCount = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $hasher.AppendData($buffer, 0, $readCount); Invoke-Heartbeat
        }
        [Convert]::ToHexString($hasher.GetHashAndReset()).ToLowerInvariant()
    }
    finally { $hasher.Dispose(); $stream.Dispose() }
}

function Get-ReviewWorksetContractSha256 {
    param($Workset)
    $reviewContract = @($Workset.units | ForEach-Object {
        [ordered]@{
            unitId = $_.unitId
            reviewStatus = $_.reviewStatus
            suggestedZhTwExpression = $_.suggestedZhTwExpression
        }
    })
    $bytes = [Text.UTF8Encoding]::new($false, $true).GetBytes(($reviewContract | ConvertTo-Json -Depth 10 -Compress))
    Get-Sha256Bytes -Bytes $bytes
}

function Invoke-GitText {
    param([string] $WorkingDirectory, [string[]] $Arguments, [switch] $AllowFailure)
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = 'git'
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($argument in @('-C', $WorkingDirectory) + $Arguments) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new(); $process.StartInfo = $start
    if (-not $process.Start()) { throw 'Unable to start Git for localization workset generation.' }
    $process.StandardInput.Close()
    $stdoutTask = $process.StandardOutput.ReadToEndAsync(); $stderrTask = $process.StandardError.ReadToEndAsync()
    while (-not $process.WaitForExit(1000)) { Invoke-Heartbeat }
    $result = [ordered]@{ exitCode = $process.ExitCode; output = $stdoutTask.Result.TrimEnd(); warning = $stderrTask.Result.TrimEnd() }
    if ($result.exitCode -ne 0 -and -not $AllowFailure) { throw ('Git localization query failed: {0} {1}' -f ([string]$result.warning), ([string]$result.output)) }
    $result
}

function Assert-ContainedPath {
    param([string] $Candidate, [string] $Root)
    $rootFull = [IO.Path]::GetFullPath($Root).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $candidateFull = [IO.Path]::GetFullPath($Candidate)
    $comparison = Get-PortablePathComparison -Root $rootFull
    if (-not $candidateFull.StartsWith($rootFull + [IO.Path]::DirectorySeparatorChar, $comparison)) {
        throw 'NEW localization path escapes the staging MOD root.'
    }
    $candidateFull
}

function Assert-NoReparsePath {
    param([string] $Path, [string] $Root, [switch] $AllowMissing)
    $rawRoot = [IO.Path]::GetFullPath($Root)
    $rootFull = if ([string]::Equals($rawRoot, [IO.Path]::GetPathRoot($rawRoot))) { $rawRoot } else { $rawRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) }
    $current = [IO.Path]::GetFullPath($Path)
    $comparison = Get-PortablePathComparison -Root $rootFull
    if (-not $current.Equals($rootFull, $comparison) -and
        -not $current.StartsWith($rootFull + [IO.Path]::DirectorySeparatorChar, $comparison)) {
        throw 'Localization workset path escapes its verification root.'
    }
    for ($depth = 0; $depth -lt 2048; $depth++) {
        $item = $null
        try {
            # Inspect the link itself before treating a missing target as a missing path.
            $item = Get-Item -LiteralPath $current -Force -ErrorAction Stop
        }
        catch [Management.Automation.ItemNotFoundException] {
            if (Test-PortableReparseItem -Path $current -Label 'Localization workset' -TrustedRoot $rootFull) {
                throw 'Localization workset path contains a symlink or reparse point.'
            }
            if (-not $AllowMissing) { throw 'Localization workset path component is missing.' }
        }
        catch { throw ('Unable to inspect Localization workset physical containment component: {0}' -f ([string]$_.Exception.Message)) }
        if (Test-PortableReparseItem -Path $current -Item $item -Label 'Localization workset' -TrustedRoot $rootFull) { throw 'Localization workset path contains a symlink or reparse point.' }
        if ($current.Equals($rootFull, $comparison)) {
            if ($null -eq $item) { throw 'Unable to prove NEW localization containment.' }
            return
        }
        $parentInfo = [IO.DirectoryInfo]::new($current).Parent
        if ($null -eq $parentInfo) { throw 'Unable to prove NEW localization containment.' }
        $current = $parentInfo.FullName
    }
    throw 'Unable to prove localization workset containment within 2048 path components.'
}

function Get-OldEnemyRegistryBytes {
    param([Collections.IDictionary] $Document)
    # OLD registry bytes come from the immutable base tree, only for the proven Another Scoreboard loop.
    $relative = Get-LocalizationWorksetEnemyRegistryPath -Document $Document -ModRelativePath $normalizedModPath
    if (-not $relative) { return $null }
    try { ,(Get-LocalizationGitBlobBytes -WorkingDirectory $repository -Object ('{0}:{1}/{2}' -f $resolvedBaseOid, $normalizedModPath, $relative) -HeartbeatAction $HeartbeatAction) }
    catch { $null }
}

function Get-StagedEnemyRegistryBytes {
    param([Collections.IDictionary] $Document)
    # NEW registry bytes come from the physical staging snapshot of the same MOD.
    $relative = Get-LocalizationWorksetEnemyRegistryPath -Document $Document -ModRelativePath $normalizedModPath
    if (-not $relative) { return $null }
    $full = Assert-ContainedPath -Candidate (Join-Path $stagingRoot $relative) -Root $stagingRoot
    Assert-NoReparsePath -Path $full -Root $stagingRoot -AllowMissing
    # A missing registry has no bytes, which blocks the document as source unavailable.
    try { $bytes = [byte[]](Read-FileBytesWithHeartbeat -Path $full) }
    catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { return $null }
    [ordered]@{ path = $full; bytes = $bytes }
}

function Get-CanonicalExpression {
    param($Expression)
    if ($null -eq $Expression) { return $null }
    [string]$Expression.canonical
}

function New-UnitRecord {
    param($OldUnit, $NewUnit, [switch] $SharedNewTable, $Sidecar, [switch] $ReviewSimplifiedChanges)
    $identity = if ($null -ne $NewUnit) { $NewUnit } else { $OldUnit }
    $blockedReason = if ($null -ne $NewUnit -and -not [string]::IsNullOrWhiteSpace([string]$NewUnit.blockedReason)) { [string]$NewUnit.blockedReason }
        elseif ($null -ne $OldUnit -and -not [string]::IsNullOrWhiteSpace([string]$OldUnit.blockedReason)) { [string]$OldUnit.blockedReason }
        else { $null }
    $oldSource = if ($null -ne $OldUnit) { Get-CanonicalExpression $OldUnit.sourceExpression } else { $null }
    $newSource = if ($null -ne $NewUnit) { Get-CanonicalExpression $NewUnit.sourceExpression } else { $null }
    $oldZhTw = if ($null -ne $OldUnit) { Get-CanonicalExpression $OldUnit.zhTwExpression } else { $null }
    $newZhTw = if ($null -ne $NewUnit) { Get-CanonicalExpression $NewUnit.zhTwExpression } else { $null }

    $changeType = $null; $action = $null
    if (-not [string]::IsNullOrWhiteSpace($blockedReason)) { $changeType = 'blocked'; $action = 'BLOCKED' }
    elseif ($null -eq $NewUnit) { $changeType = 'deleted_key'; $action = 'ACCEPT_REMOVAL' }
    elseif (Test-LocalizationWorksetPositionalAppend $NewUnit) {
        $decision = Get-LocalizationWorksetPositionalDecision -OldUnit $OldUnit -NewUnit $NewUnit -ReviewSimplifiedChanges:$ReviewSimplifiedChanges
        $changeType = $decision.changeType; $action = $decision.action; $blockedReason = $decision.blockedReason
    }
    elseif ($decision = Get-LocalizationExecutionDecision $OldUnit $NewUnit) {
        $changeType = $decision.changeType
        $action = $decision.action
        if ($decision.blockedReason) { $blockedReason = [string]$decision.blockedReason }
    }
    elseif ($null -eq $OldUnit) { $changeType = 'new_key'; $action = 'AI_REQUIRED' }
    elseif ($null -eq $oldZhTw -and $null -eq $newZhTw) { $changeType = 'missing_zh_tw'; $action = 'AI_REQUIRED' }
    elseif ([string]::Equals($oldSource, $newSource) -and [string]::Equals($oldZhTw, $newZhTw)) { $changeType = 'unchanged'; $action = 'NONE' }
    elseif ([string]::Equals($oldSource, $newSource)) { $changeType = 'zh_tw_only_changed'; $action = 'RESTORE_OLD_ZH_TW' }
    elseif ([string]::Equals($oldZhTw, $newZhTw)) { $changeType = 'source_changed_translation_unchanged'; $action = 'AI_REQUIRED' }
    else { $changeType = 'source_and_translation_changed'; $action = 'AI_REQUIRED' }

    $writeBlockReason = Get-LocalizationWorksetWriteBlockReason -Action $action -OldUnit $OldUnit -NewUnit $NewUnit -SharedNewTable:$SharedNewTable
    if ($writeBlockReason) {
        $blockedReason = $writeBlockReason
        if ($null -ne $NewUnit -and $NewUnit['positionalLocale'] -and $null -eq $newZhTw) {
            $sidecarValue = $null
            if ($null -ne $Sidecar -and $null -ne $Sidecar.values -and $Sidecar.values.TryGetValue([string]$NewUnit.key, [ref]$sidecarValue)) {
                if ($null -ne $OldUnit -and $OldUnit.Contains('positionalZhTwValue')) {
                    if (-not [string]::Equals($OldUnit.positionalZhTwValue, $sidecarValue)) { $blockedReason = 'generated_sidecar_zh_tw_differs_from_old' }
                    elseif (-not [string]::Equals($oldSource, $newSource)) { $blockedReason = 'generated_sidecar_preserves_old_zh_tw_with_changed_source' }
                    else { $blockedReason = 'generated_zh_tw_preserved_in_sidecar' }
                }
                else { $blockedReason = 'generated_sidecar_zh_tw_without_old_positional_value' }
            }
            elseif ($null -ne $oldZhTw) { $blockedReason = 'generated_positional_zh_tw_missing' }
        }
        $changeType = 'blocked'
        $action = 'BLOCKED'
    }

    [ordered]@{
        unitId = $identity.unitId
        sourceId = $identity.sourceId
        containerPath = $identity.containerPath
        key = $identity.key
        occurrence = $identity.occurrence
        old = $OldUnit
        new = $NewUnit
        changeType = $changeType
        action = $action
        blockedReason = $blockedReason
        reviewStatus = if ([string]::Equals($action, 'AI_REQUIRED')) { 'pending' } else { 'not-required' }
        suggestedZhTwExpression = $null
    }
}

$luaJitInstallIntegrity = Get-LuaJitInstallIntegrity -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
if ($luaJitInstallIntegrity.reason) {
    Write-Result -Value ([ordered]@{ result = 'blocked'; status = 'blocked'; reason = $luaJitInstallIntegrity.reason; detail = $luaJitInstallIntegrity.actual })
    return
}
$repository = [IO.Path]::GetFullPath($RepositoryRoot)
$stagingRoot = [IO.Path]::GetFullPath($StagingModPath)
$outputFull = [IO.Path]::GetFullPath($OutputPath)
if (-not (Test-Path -LiteralPath $repository -PathType Container)) { throw 'RepositoryRoot does not exist.' }
if (-not (Test-Path -LiteralPath $stagingRoot -PathType Container)) { throw 'StagingModPath does not exist.' }
if (-not [string]::Equals((Split-Path -Leaf $outputFull), 'localization-workset.json') -or -not [string]::Equals((Split-Path -Leaf (Split-Path -Parent $outputFull)), 'review-artifacts')) {
    throw 'Localization workset must be review-artifacts/localization-workset.json.'
}
$outputParent = Split-Path -Parent $outputFull
Assert-NoReparsePath -Path $outputParent -Root $repository -AllowMissing
if (-not (Test-Path -LiteralPath $outputParent -PathType Container)) { New-Item -ItemType Directory -Path $outputParent -Force | Out-Null }
Assert-NoReparsePath -Path $outputParent -Root $repository
$rawModPath = $ModRelativePath.Replace('\', '/')
$normalizedModPath = $rawModPath.Trim('/')
$modPathSegments = @($normalizedModPath -split '/')
if ([string]::IsNullOrWhiteSpace($normalizedModPath) -or [IO.Path]::IsPathRooted($rawModPath) -or
    @($modPathSegments | Where-Object { [string]::IsNullOrWhiteSpace($_) -or @('.', '..').Contains($_) }).Count -ne 0) {
    throw 'ModRelativePath is invalid.'
}
$resolvedBaseOid = (Invoke-GitText -WorkingDirectory $repository -Arguments @('rev-parse', "$BaseOid^{commit}")).output.Trim()
if ($resolvedBaseOid -notmatch '^[0-9a-f]{40}$') { throw 'BaseOid did not resolve to a 40-character commit OID.' }
$sourceIdentity = if ([string]::IsNullOrWhiteSpace($SourceId)) { $normalizedModPath } else { $SourceId }
$existingWorkset = if (Test-Path -LiteralPath $outputFull -PathType Leaf) {
    Assert-NoReparsePath -Path $outputFull -Root $repository
    Get-Content -LiteralPath $outputFull -Raw | ConvertFrom-Json -AsHashtable
} else { $null }
if ($existingWorkset) {
    if ($existingWorkset.generatorVersion -eq 2) {
        if ([string]::IsNullOrWhiteSpace([string]$existingWorkset.immutableContractSha256) -or
            -not [string]::Equals((Get-ImmutableWorksetContractSha256 -Workset $existingWorkset), [string]$existingWorkset.immutableContractSha256)) {
            throw 'Existing localization workset immutable contract changed.'
        }
        $binding = $existingWorkset.translationBinding
        if (($PSBoundParameters.ContainsKey('TranslationMode') -and -not [string]::Equals($TranslationMode, $binding.mode, [StringComparison]::OrdinalIgnoreCase)) -or
            ($PSBoundParameters.ContainsKey('ModelId') -and -not [string]::Equals($ModelId, $binding.modelId))) {
            throw 'Existing localization workset translation binding differs from the requested mode or model.'
        }
        $TranslationMode = $binding.mode
        $ModelId = $binding.modelId
    }
    foreach ($unit in @($existingWorkset.units)) {
        if (-not [string]::Equals([string]$unit.action, 'AI_REQUIRED') -and
            (-not [string]::Equals([string]$unit.reviewStatus, 'not-required') -or $null -ne $unit.suggestedZhTwExpression)) {
            throw ('Localization review fields were edited outside AI_REQUIRED: {0}' -f ([string]$unit.unitId))
        }
    }
}
if ($existingWorkset -and $existingWorkset.new.Contains('coverage') -and $existingWorkset.new.coverage.version -ne 2) {
    throw 'Legacy localization coverage: regenerate the workset for document proof v2.'
}
$dynamicList = if ($null -eq $existingWorkset -or $existingWorkset.new.Contains('coverage')) {
    Get-LocalizationWorksetDynamicList $existingWorkset $DynamicListMapPath
}
$moodNames = @(if ($null -ne $dynamicList -and $dynamicList.Contains('rows')) { $dynamicList.rows | ForEach-Object name })
if ($existingWorkset -and @('applying', 'applied').Contains([string]$existingWorkset.status)) {
    if (-not [string]::Equals([string]$existingWorkset.baseOid, $resolvedBaseOid) -or -not [string]::Equals([string]$existingWorkset.sourceId, $sourceIdentity) -or
        -not [string]::Equals([string]$existingWorkset.modRelativePath, $normalizedModPath)) {
        throw 'Existing applying or applied localization workset belongs to a different immutable input tuple.'
    }
    if ([string]::IsNullOrWhiteSpace([string]$existingWorkset.immutableContractSha256) -or
        -not [string]::Equals((Get-ImmutableWorksetContractSha256 -Workset $existingWorkset), [string]$existingWorkset.immutableContractSha256)) {
        throw 'Existing localization workset immutable contract changed.'
    }
    $expectedApplyStatus = if ([string]::Equals([string]$existingWorkset.status, 'applied')) { 'applied' } else { 'pending' }
    if (-not $existingWorkset.Contains('apply') -or -not $existingWorkset.apply -or
        -not [string]::Equals([string]$existingWorkset.apply.status, $expectedApplyStatus) -or
        -not [string]::Equals([string]$existingWorkset.apply.inputSha256, [string]$existingWorkset.new.sha256) -or
        -not [string]::Equals([string]$existingWorkset.apply.reviewContractSha256, (Get-ReviewWorksetContractSha256 -Workset $existingWorkset)) -or
        [string]$existingWorkset.apply.outputSha256 -notmatch '^[0-9a-f]{64}$' -or [int64]$existingWorkset.apply.outputSize -lt 0) {
        throw 'Existing applying or applied localization workset review contract or apply receipt changed.'
    }
    if (-not ([IO.Path]::GetFullPath([string]$existingWorkset.new.root)).Equals(
            $stagingRoot, (Get-PortablePathComparison -Paths @($stagingRoot, [string]$existingWorkset.new.root)))) {
        throw 'Existing applied workset staging root changed.'
    }
    $existingNewPath = Assert-ContainedPath -Candidate ([string]$existingWorkset.new.path) -Root $stagingRoot
    Assert-NoReparsePath -Path $existingNewPath -Root $stagingRoot
    if (-not (Test-Path -LiteralPath $existingNewPath -PathType Leaf)) { throw 'Existing applying or applied localization workset output is missing.' }
    $existingNewBytes = Read-FileBytesWithHeartbeat -Path $existingNewPath
    $existingNewSha = Get-Sha256Bytes -Bytes $existingNewBytes
    $allowedHashes = if ([string]::Equals([string]$existingWorkset.status, 'applying')) {
        @([string]$existingWorkset.apply.inputSha256, [string]$existingWorkset.apply.outputSha256)
    }
    else { @([string]$existingWorkset.apply.outputSha256) }
    if (-not @($allowedHashes).Contains($existingNewSha) -or
        ([string]::Equals($existingNewSha, [string]$existingWorkset.apply.inputSha256) -and $existingNewBytes.LongLength -ne [int64]$existingWorkset.new.size) -or
        ([string]::Equals($existingNewSha, [string]$existingWorkset.apply.outputSha256) -and $existingNewBytes.LongLength -ne [int64]$existingWorkset.apply.outputSize)) {
        throw 'Existing applying or applied localization workset output changed.'
    }
    $termEdit = $null
    # The enemy registry file is recorded beside the main file: OLD from the base tree,
    # raw NEW from the workset, and the staged output at its own receipt hashes.
    $proofOldRegistryBytes = $null; $proofNewRegistryBytes = $null; $existingRegistryBytes = $null
    if ($existingWorkset.old.Contains('enemyRegistry')) {
        $proofOldRegistryBytes = Get-LocalizationGitBlobBytes -WorkingDirectory $repository -Object ($resolvedBaseOid + ':' + $existingWorkset.old.enemyRegistry.path) -HeartbeatAction $HeartbeatAction
        if (-not [string]::Equals((Get-Sha256Bytes $proofOldRegistryBytes), [string]$existingWorkset.old.enemyRegistry.sha256)) { throw 'Localization coverage source snapshot hash mismatch.' }
    }
    if ($existingWorkset.new.Contains('enemyRegistry')) {
        $proofNewRegistryBytes = [Convert]::FromBase64String([string]$existingWorkset.new.enemyRegistry.coverageInputBase64)
        $registryPath = Assert-ContainedPath -Candidate ([string]$existingWorkset.new.enemyRegistry.path) -Root $stagingRoot
        Assert-NoReparsePath -Path $registryPath -Root $stagingRoot
        $existingRegistryBytes = [byte[]](Read-FileBytesWithHeartbeat -Path $registryPath)
        $registryReceipt = $existingWorkset.apply['enemyRegistry']
        $registrySha = Get-Sha256Bytes $existingRegistryBytes
        if (-not [string]::Equals((Get-Sha256Bytes $proofNewRegistryBytes), [string]$existingWorkset.new.enemyRegistry.sha256) -or
            $null -eq $registryReceipt -or -not @([string]$registryReceipt.inputSha256, [string]$registryReceipt.outputSha256).Contains($registrySha) -or
            (([string]::Equals([string]$existingWorkset.status, 'applied') -or
                ([string]::Equals($existingNewSha, [string]$existingWorkset.apply.outputSha256) -and
                    -not [string]::Equals([string]$existingWorkset.apply.inputSha256, [string]$existingWorkset.apply.outputSha256))) -and
                -not [string]::Equals($registrySha, [string]$registryReceipt.outputSha256))) {
            throw 'Existing applying or applied enemy registry output changed.'
        }
    }
    # A main file without edits is at its output hash before the registry is written:
    # the existing output exists only once every bound file is at its output hash.
    $existingHasOutput = [string]::Equals($existingNewSha, [string]$existingWorkset.apply.outputSha256) -and
        ($null -eq $existingRegistryBytes -or [string]::Equals((Get-Sha256Bytes $existingRegistryBytes), [string]$existingWorkset.apply.enemyRegistry.outputSha256))
    if ($existingWorkset.new.Contains('coverage')) {
        $proofOldBytes = Get-LocalizationGitBlobBytes -WorkingDirectory $repository -Object ($resolvedBaseOid + ':' + $existingWorkset.old.path) -HeartbeatAction $HeartbeatAction
        $proofNewBytes = [Convert]::FromBase64String($existingWorkset.new.coverageInputBase64)
        if (-not [string]::Equals((Get-Sha256Bytes $proofOldBytes), $existingWorkset.old.sha256) -or
            -not [string]::Equals((Get-Sha256Bytes $proofNewBytes), $existingWorkset.new.sha256)) { throw 'Localization coverage source snapshot hash mismatch.' }
        $proofOld = Get-LuaLocalizationDocument -Bytes $proofOldBytes -SourceId $sourceIdentity -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $proofOldRegistryBytes
        $proofNew = Get-LuaLocalizationDocument -Bytes $proofNewBytes -SourceId $sourceIdentity -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $proofNewRegistryBytes
        $proofOutput = Get-LuaLocalizationDocument -Bytes $existingNewBytes -SourceId $sourceIdentity -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $existingRegistryBytes
        if ($failure = Get-ScanIntegrityFailure @($proofOld, $proofNew, $proofOutput)) { Write-Result $failure; return }
        Set-LocalizationExecutionPair $proofOld $proofNew $proofOldBytes $proofNewBytes $dynamicList $LuaJitPath $LuaJitReceiptPath -GameSourceRoot $GameSourceRoot
        Assert-LocalizationExecutionGeneratedWorkset $existingWorkset $proofOld $proofNew
        Assert-LocalizationSourceCoverage $existingWorkset.old.coverage $proofOld 'OLD' -DynamicList $dynamicList
        Assert-LocalizationSourceCoverage $existingWorkset.new.coverage $proofNew 'NEW' $proofOld -DynamicList $dynamicList
        $hasOutput = $existingHasOutput
        if ($hasOutput) {
            Assert-LocalizationExecutionOutput $proofOld $proofNew $proofOutput $existingNewBytes $dynamicList $LuaJitPath $LuaJitReceiptPath -GameSourceRoot $GameSourceRoot -Workset $existingWorkset
        }
        if ($hasOutput -or -not $proofNew.Contains('executionProof')) {
            $proofCoverage = Get-LocalizationSourceCoverage $proofOutput $dynamicList $proofNew
            Assert-LocalizationSourceCoverage $proofCoverage $proofOutput 'OUTPUT' $proofNew -DynamicList $dynamicList
        }
        $terminologyRequested = @('TerminologyRequestPath', 'ExpectedNexusId', 'ExpectedMainFileId').Where({ $PSBoundParameters.ContainsKey($_) }).Count -gt 0
        $recordedTerminology = $existingWorkset.apply.Contains('terminologyCorrection')
        if ($recordedTerminology -ne $terminologyRequested -or
            (-not $terminologyRequested -and @($existingWorkset.apply.edits | Where-Object { [string]::Equals($_.operation, 'TERMINOLOGY_REPLACE') }).Count)) {
            throw 'Repeated New requires the same reviewed terminology request and trusted Nexus and MAIN file IDs.'
        }
        if ($terminologyRequested) {
            $runRoot = Split-Path -Parent $outputParent
            $requestFull = Assert-ContainedPath -Candidate $TerminologyRequestPath -Root $runRoot
            Assert-NoReparsePath -Path $requestFull -Root $runRoot
            $rawPath = Get-LocalizationWorksetRawNewArchivePath -Workset $existingWorkset -RunRoot $runRoot -HeartbeatAction $HeartbeatAction
            Assert-NoReparsePath -Path $rawPath -Root $runRoot
            $request = Get-ReviewedTerminologyContext -Workset $existingWorkset -RequestPath $requestFull -RawNewPath $rawPath `
                -RunRoot $runRoot -BaseOid $resolvedBaseOid -ModRelativePath $normalizedModPath -NexusId $ExpectedNexusId -MainFileId $ExpectedMainFileId
            Assert-LocalizationTranslationBinding -Binding $existingWorkset.translationBinding -RepositoryRoot $repository `
                -BaseOid $resolvedBaseOid -ModRelativePath $normalizedModPath -HeartbeatAction $HeartbeatAction
            if (-not [string]::Equals((Get-Sha256Bytes (Read-FileBytesWithHeartbeat $rawPath)), $existingWorkset.new.sha256) -or
                -not [string]::Equals($request.requestSha256, $existingWorkset.apply.terminologyCorrection.requestSha256)) {
                throw 'Repeated New reviewed terminology request or raw NEW evidence changed.'
            }
            $locator = $request.terminologyCorrection
            $proofOld = Get-LuaLocalizationDocument -Bytes $proofOldBytes -SourceId $sourceIdentity -ReviewedLocator $locator -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $proofOldRegistryBytes
            $proofNew = Get-LuaLocalizationDocument -Bytes $proofNewBytes -SourceId $sourceIdentity -ReviewedLocator $locator -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $proofNewRegistryBytes
            if ($failure = Get-ScanIntegrityFailure @($proofOld, $proofNew)) { Write-Result $failure; return }
            $termEdit = Get-ReviewedTerminologyEdit -Request $request -Workset $existingWorkset -OldDocument $proofOld -NewDocument $proofNew -NewBytes $proofNewBytes
        }
        # Pending application can still contain raw NEW. Validate survival only
        # when these bytes are the recorded output, as Apply does on retry.
        if ($hasOutput) {
            $newCoverage = Get-LocalizationSourceCoverage $proofNew $dynamicList $proofOld
            $reviewSimplified = [string]::Equals($existingWorkset['positionalLabelReview'], 'zh-cn-changes')
            Assert-LocalizationZhTwSurvival $proofOld.units $proofNew.units $proofOutput.units -Recorded $existingWorkset.new.zhTwSurvival `
                -ReviewSimplifiedChanges:$reviewSimplified -ReviewedTerminologyEdit $termEdit -NewCoverage $newCoverage
            Assert-LocalizationWorksetPositionalOutput $proofNew $proofOutput $existingWorkset.units -ReviewSimplifiedChanges:$reviewSimplified
        }
    } else {
        $proofNewBytes = Get-LocalizationWorksetLegacyInput -Workset $existingWorkset -CurrentBytes $existingNewBytes -CurrentSha256 $existingNewSha `
            -RunRoot (Split-Path -Parent $outputParent) -ReadBytes { param($path) Read-FileBytesWithHeartbeat -Path $path } -HeartbeatAction $HeartbeatAction
        $proofNew = Get-LuaLocalizationDocument -Bytes $proofNewBytes -SourceId $sourceIdentity -HeartbeatAction $HeartbeatAction `
            -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        if ($failure = Get-ScanIntegrityFailure $proofNew) { Write-Result $failure; return }
    }
    if ($existingWorkset.new.Contains('zhTwSidecar')) {
        $proofNew.units = @($proofNew.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
    }
    $outputCheck = if ($existingHasOutput) { @{ OutputBytes = $existingNewBytes } } else { @{} }
    if ($existingHasOutput -and $null -ne $existingRegistryBytes) {
        $outputCheck.EnemyRegistryOutputBytes = $existingRegistryBytes
    }
    try {
        $plan = Get-LocalizationWorksetApplyPlan -Workset $existingWorkset -Before $proofNew -OriginalBytes $proofNewBytes -TermEdit $termEdit `
            -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -EnemyRegistryBytes $proofNewRegistryBytes
    }
    catch {
        $reason = [string]$_.Exception.Data['luajitIntegrityReason']
        if (-not $reason) { throw }
        Write-Result ([ordered]@{ result = 'blocked'; status = 'blocked'; reason = $reason })
        return
    }
    Assert-LocalizationWorksetApplyPlan -Plan $plan -Receipt $existingWorkset.apply @outputCheck -HeartbeatAction $HeartbeatAction
    Write-Result -Workset $existingWorkset -Value ([ordered]@{ result = 'passed'; coverageAssurance = if ($existingWorkset.new.Contains('coverage')) { 'document-proof-v2' } else { 'legacy-no-document-proof' }; status = [string]$existingWorkset.status; idempotent = $true; path = $outputFull; sha256 = Get-FileSha256 -Path $outputFull; unitCount = @($existingWorkset.units).Count })
    return
}

$oldListing = (Invoke-GitText -WorkingDirectory $repository -Arguments @('-c', 'core.quotePath=false', 'ls-tree', '-r', '--name-only', $resolvedBaseOid, '--', $normalizedModPath)).output
$oldPaths = @(
    $oldListing -split "`r?`n" |
        Where-Object { $_ -and [IO.Path]::GetFileName($_).EndsWith('_localization.lua', [StringComparison]::OrdinalIgnoreCase) }
)
if ($oldPaths.Count -ne 1) {
    Write-Result -Value ([ordered]@{ result = 'blocked'; status = 'blocked'; reason = 'localization_entry_not_unique'; oldCount = $oldPaths.Count }) -Side old
    return
}
$newFiles = @(Get-ChildItem -LiteralPath $stagingRoot -File -Recurse | ForEach-Object {
    Invoke-Heartbeat
    if ($_.Name.EndsWith('_localization.lua', [StringComparison]::OrdinalIgnoreCase)) { $_ }
})
if ($newFiles.Count -ne 1) {
    Write-Result -Value ([ordered]@{ result = 'blocked'; status = 'blocked'; reason = 'localization_entry_not_unique'; newCount = $newFiles.Count }) -Side new
    return
}
$newPath = Assert-ContainedPath -Candidate $newFiles[0].FullName -Root $stagingRoot
Assert-NoReparsePath -Path $newPath -Root $stagingRoot
$oldPath = [string]$oldPaths[0]
$oldBytes = Get-LocalizationGitBlobBytes -WorkingDirectory $repository -Object ('{0}:{1}' -f ([string]$resolvedBaseOid), ([string]$oldPath)) -HeartbeatAction $HeartbeatAction
$newBytes = Read-FileBytesWithHeartbeat -Path $newPath
$oldDocument = Get-LuaLocalizationDocument -Bytes $oldBytes -DisplayPath $oldPath -SourceId $sourceIdentity -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames
$newDocument = Get-LuaLocalizationDocument -Bytes $newBytes -DisplayPath $newPath -SourceId $sourceIdentity -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames
# A proven Another Scoreboard enemy loop reads its units from the sideloaded registry file.
$oldRegistryBytes = Get-OldEnemyRegistryBytes $oldDocument
if ($null -ne $oldRegistryBytes) {
    $oldDocument = Get-LuaLocalizationDocument -Bytes $oldBytes -DisplayPath $oldPath -SourceId $sourceIdentity -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $oldRegistryBytes
}
$newRegistry = Get-StagedEnemyRegistryBytes $newDocument
if ($null -ne $newRegistry) {
    $newDocument = Get-LuaLocalizationDocument -Bytes $newBytes -DisplayPath $newPath -SourceId $sourceIdentity -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $newRegistry.bytes
}
if ($failure = Get-ScanIntegrityFailure @($oldDocument, $newDocument)) { Write-Result $failure; return }

if (@($oldDocument.units).Count -eq 0 -and @($newDocument.units).Count -eq 0 -and
    [bool]$oldDocument.isIoDofileOnlyLoader -and [bool]$newDocument.isIoDofileOnlyLoader) {
    Write-Result -Value ([ordered]@{ result = 'excluded'; status = 'automation-excluded'; reason = 'localization_entry_is_loader'; sourceId = $sourceIdentity })
    return
}
# Even a wholly unrecognized document needs hash-bound BLOCKED coverage evidence
# so Apply and Receipt can independently reject it, rather than losing the reason
# in an early result with no reviewable workset.
if ($oldDocument.units.Count -eq 0 -and $newDocument.units.Count -eq 0 -and
    $oldDocument.sourceInventory.languageFieldsOutsideUnits.Count -eq 0 -and
    $newDocument.sourceInventory.languageFieldsOutsideUnits.Count -eq 0) {
    # Preserve the existing no-localization-entry result (InterT42).
    Write-Result -Value ([ordered]@{ result = 'blocked'; status = 'blocked'; reason = 'localization_structure_not_static'; sourceId = $sourceIdentity })
    return
}

# Keep sidecar evidence bound to the staging snapshot. The existing applier and
# independent receipt verifier only support edits within the main file.
$sidecar = $null
$sidecarEvidence = $null
if ($newDocument.Contains('zhTwSidecarPath')) {
    $loaderPath = [string]$newDocument.zhTwSidecarPath
    $mainPathWithinMod = [IO.Path]::GetRelativePath($stagingRoot, $newPath).Replace('\', '/')
    $sidecarPathWithinMod = $mainPathWithinMod -creplace '_localization\.lua$', '_localization_zh-tw.lua'
    $expectedLoaderPath = $modPathSegments[-1] + '/' + $sidecarPathWithinMod
    $sidecarReason = if (-not $newDocument.zhTwSidecarLocaleBindingProven) { 'generated_sidecar_locale_binding_unproven' }
        else { 'generated_sidecar_path_unproven' }
    $sidecarEvidence = [ordered]@{ loaderPath = $loaderPath; blockedReason = $sidecarReason }
    if ($newDocument.zhTwSidecarLocaleBindingProven -and [string]::Equals($loaderPath, $expectedLoaderPath)) {
        $sidecarPath = Assert-ContainedPath -Candidate (Join-Path $stagingRoot $sidecarPathWithinMod) -Root $stagingRoot
        $sidecarEvidence = [ordered]@{ loaderPath = $loaderPath; path = $sidecarPath; blockedReason = 'generated_sidecar_missing' }
        Assert-NoReparsePath -Path $sidecarPath -Root $stagingRoot -AllowMissing
        if (Test-Path -LiteralPath $sidecarPath -PathType Leaf) {
            $sidecarBytes = Read-FileBytesWithHeartbeat -Path $sidecarPath
            $sidecar = Get-LuaLocalizationDocument -Bytes $sidecarBytes -DisplayPath $sidecarPath -SourceId $sourceIdentity -ZhTwSidecar -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            if ($failure = Get-ScanIntegrityFailure $sidecar) { Write-Result $failure; return }
            $sidecarEvidence = [ordered]@{
                loaderPath = $loaderPath; path = $sidecarPath; sha256 = $sidecar.sha256
                size = $sidecar.size; blockedReason = $sidecar.blockedReason
                keyCount = if ($null -ne $sidecar.values) { $sidecar.values.Count } else { 0 }
                unpairedKeys = @()
            }
        }
    }
}

Assert-LocalizationWorksetPassthroughCoverage -Prefixes (@($oldDocument['gameLocalizedPassthroughPrefixes']) + @($newDocument['gameLocalizedPassthroughPrefixes'])) `
    -Units (@($oldDocument.units) + @($newDocument.units))
$oldSidecar = Get-LocalizationWorksetSidecarRelativePath -Document $oldDocument -ModRelativePath $normalizedModPath `
    -MainRelativePath ($oldPath.Substring($normalizedModPath.Length + 1))
$newSidecar = Get-LocalizationWorksetSidecarRelativePath -Document $newDocument -ModRelativePath $normalizedModPath `
    -MainRelativePath ([IO.Path]::GetRelativePath($stagingRoot, $newPath).Replace('\', '/'))
if ($oldSidecar -and $newSidecar -and (Test-LocalizationWorksetStagedSidecarAbsent $stagingRoot $newSidecar) -and
    (Test-LocalizationWorksetTreeSidecarAbsent $repository $resolvedBaseOid $normalizedModPath $oldSidecar)) {
    $sidecarEvidence.absenceVerified = $true
    $sidecarEvidence.blockedReason = $null
    $oldDocument.units = @($oldDocument.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
    $newDocument.units = @($newDocument.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
}
$oldById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
foreach ($unit in @($oldDocument.units)) { $oldById[[string]$unit.unitId] = $unit }
$newById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
$newKeyPaths = [Collections.Generic.HashSet[string]]::new([string[]]$newDocument.sourceInventory.keyPaths, [StringComparer]::Ordinal)
$newOutputKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$sharedOffsets = Get-LocalizationWorksetSharedTableOffsets -Units $newDocument.units
foreach ($unit in @($newDocument.units)) {
    $newById[[string]$unit.unitId] = $unit
    if ([string]::Equals($unit.containerPath, '$')) { $null = $newOutputKeys.Add([string]$unit.key) }
}
if ($null -ne $sidecar -and $null -ne $sidecar.values) {
    [string[]]$unpairedKeys = @($sidecar.values.Keys | Where-Object { -not $newOutputKeys.Contains($_) })
    [Array]::Sort($unpairedKeys, [StringComparer]::Ordinal)
    $sidecarEvidence.unpairedKeys = $unpairedKeys
}
$reviewSimplified = if ($PSBoundParameters.ContainsKey('ReviewPositionalLabelChanges')) { [bool]$ReviewPositionalLabelChanges }
    else { $null -ne $existingWorkset -and [string]::Equals($existingWorkset['positionalLabelReview'], 'zh-cn-changes') }
if ($null -eq $existingWorkset -or $existingWorkset.new.Contains('coverage')) {
    Set-LocalizationExecutionPair $oldDocument $newDocument $oldBytes $newBytes $dynamicList $LuaJitPath $LuaJitReceiptPath -GameSourceRoot $GameSourceRoot
}
$records = [Collections.Generic.List[object]]::new()
foreach ($newUnit in @($newDocument.units)) {
    $oldUnit = if ($oldById.ContainsKey([string]$newUnit.unitId)) { $oldById[[string]$newUnit.unitId] } else { $null }
    $shared = $null -ne $newUnit.tableOpenByte -and $sharedOffsets.Contains([long]$newUnit.tableOpenByte)
    $record = New-UnitRecord -OldUnit $oldUnit -NewUnit $newUnit -SharedNewTable:$shared -Sidecar $sidecar -ReviewSimplifiedChanges:$reviewSimplified
    if ($newUnit.Contains('executionZhTwPostprocessed') -and [bool]$newUnit.executionZhTwPostprocessed) {
        $record.zhTwPostprocessed = $true
        if ($newUnit.Contains('executionFinalZhTw')) { $record.executionFinalZhTw = $newUnit.executionFinalZhTw }
    }
    $records.Add($record)
}
foreach ($oldUnit in @($oldDocument.units)) {
    if (-not $newById.ContainsKey([string]$oldUnit.unitId)) {
        $record = New-UnitRecord -OldUnit $oldUnit -NewUnit $null
        if ($oldUnit.Contains('sideloadPath')) {
            # A removed enemy registry entry is never an accepted deletion.
            $record.changeType = 'blocked'; $record.action = 'BLOCKED'; $record.blockedReason = 'enemy_registry_unit_removed'
        }
        elseif ($newKeyPaths.Contains($oldUnit.containerPath + '.' + $oldUnit.key)) {
            $record.changeType = 'blocked'; $record.action = 'BLOCKED'; $record.blockedReason = 'localization_key_no_longer_unit'
        }
        $records.Add($record)
    }
}
if ($oldDocument.Contains('executionGeneratedRows') -and $newDocument.Contains('executionGeneratedRows')) {
    foreach ($path in ($newDocument.executionGeneratedRows.Keys | Sort-Object -CaseSensitive)) {
        if (-not $oldDocument.executionGeneratedRows.ContainsKey($path)) { throw "execution_unit_without_static_location:$path" }
        $oldGenerated = New-LocalizationExecutionGeneratedUnit $sourceIdentity $path $oldDocument.executionGeneratedRows[$path]
        $newGenerated = New-LocalizationExecutionGeneratedUnit $sourceIdentity $path $newDocument.executionGeneratedRows[$path]
        if ($oldGenerated.executionEn -isnot [string] -or $newGenerated.executionEn -isnot [string] -or
            -not [string]::Equals([string]$oldGenerated.executionEn, [string]$newGenerated.executionEn, [StringComparison]::Ordinal) -or
            $oldGenerated.executionValues.final.ContainsKey('zh-tw') -or $newGenerated.executionValues.final.ContainsKey('zh-tw') -or
            $oldGenerated.executionValues.construction.ContainsKey('zh-tw') -or $newGenerated.executionValues.construction.ContainsKey('zh-tw')) {
            throw "execution_unit_without_static_location:$path"
        }
        $records.Add([ordered]@{
            unitId = $newGenerated.unitId; sourceId = $newGenerated.sourceId; containerPath = $newGenerated.containerPath
            key = $newGenerated.key; occurrence = $newGenerated.occurrence
            old = $oldGenerated; new = $newGenerated
            changeType = 'generated_unchanged_untranslated'; action = 'NONE'; blockedReason = $null
            isFullyLocaleResolvedExpression = $false; tableOpenByte = $null; tableCloseByte = $null
            startByte = $null; lengthByte = $null
            fieldStartByte = $null; fieldLengthByte = $null; separatorStartByte = $null; separatorLengthByte = $null
            reviewStatus = 'not-required'; suggestedZhTwExpression = $null
        })
    }
}
$oldCoverage = $null
$newCoverage = $null
if ($null -eq $existingWorkset -or $existingWorkset.new.Contains('coverage')) {
    $oldCoverage = Get-LocalizationSourceCoverage $oldDocument $dynamicList
    $newCoverage = Get-LocalizationSourceCoverage $newDocument $dynamicList $oldDocument
    $changedContract = @($newCoverage.blockedReasons | Where-Object {
        $_ -cin @('opaque_call_sequence_changed', 'get_mod_target_changed', 'get_mod_prelude_changed')
    })
    if ($changedContract.Count) {
        foreach ($record in $records) {
            if ($record.changeType -cne 'unchanged') { continue }
            $record.changeType = 'blocked'
            $record.action = 'BLOCKED'
            $record.blockedReason = $changedContract -join ', '
        }
    }
}
$counts = [ordered]@{}
foreach ($name in @('unchanged', 'localized_source', 'missing_zh_tw', 'zh_tw_only_changed', 'source_changed_translation_unchanged', 'source_and_translation_changed', 'new_key', 'deleted_key', 'generated_unchanged_untranslated', 'blocked')) {
    $count = @($records | Where-Object { [string]::Equals($_.changeType, $name) }).Count
    if ($name -cne 'generated_unchanged_untranslated' -or $count -gt 0) { $counts[$name] = $count }
}
$workset = [ordered]@{
    schemaVersion = 1
    workflowSchemaVersion = 15
    generatorVersion = if ($existingWorkset -and $existingWorkset.generatorVersion -eq 1) { 1 } else { 2 }
    status = if ($counts.blocked -gt 0 -or @($records | Where-Object blockedReason).Count -gt 0) { 'blocked' } else { 'ready' }
    baseOid = $resolvedBaseOid
    sourceId = $sourceIdentity
    modRelativePath = $normalizedModPath
    old = [ordered]@{ path = $oldPath; sha256 = $oldDocument.sha256; size = $oldDocument.size; bom = $oldDocument.bom; newline = $oldDocument.newline }
    new = [ordered]@{ root = $stagingRoot; path = $newPath; sha256 = $newDocument.sha256; size = $newDocument.size; bom = $newDocument.bom; newline = $newDocument.newline }
    counts = $counts
    units = @($records)
}
if ($null -ne $sidecarEvidence) { $workset.new.zhTwSidecar = $sidecarEvidence }
if ($null -ne $oldRegistryBytes -and $oldDocument.Contains('enemyRegistry') -and $null -ne $oldDocument.enemyRegistry.sha256) {
    $workset.old.enemyRegistry = [ordered]@{
        path = $normalizedModPath + '/' + $oldDocument.enemyRegistry.relativePath
        sha256 = $oldDocument.enemyRegistry.sha256; size = $oldDocument.enemyRegistry.size
    }
}
if ($null -ne $newRegistry -and $newDocument.Contains('enemyRegistry') -and $null -ne $newDocument.enemyRegistry.sha256) {
    $workset.new.enemyRegistry = [ordered]@{
        path = $newRegistry.path; sha256 = $newDocument.enemyRegistry.sha256; size = $newDocument.enemyRegistry.size
        bom = $newDocument.enemyRegistry.bom; newline = $newDocument.enemyRegistry.newline
        coverageInputBase64 = [Convert]::ToBase64String($newRegistry.bytes)
    }
}
# Add evidence within the existing immutable OLD/NEW contract; retain legacy contracts.
if ($null -ne $newCoverage) {
    $workset.old.coverage = $oldCoverage
    $workset.new.coverage = $newCoverage
    $workset.old.repositoryRoot = $repository
    $workset.new.coverageInputBase64 = [Convert]::ToBase64String($newBytes)
    $workset.new.zhTwSurvival = @(Get-LocalizationZhTwSurvival $oldDocument.units $newDocument.units -ReviewSimplifiedChanges:$reviewSimplified -NewCoverage $workset.new.coverage)
    if ($workset.old.coverage.blockedReasons.Count -or $workset.new.coverage.blockedReasons.Count) { $workset.status = 'blocked' }
}
if ($workset.generatorVersion -eq 2) {
    $workset.translationBinding = Get-LocalizationTranslationBinding `
        -SkillRoot (Split-Path -Parent $PSScriptRoot) -RepositoryRoot $repository -BaseOid $resolvedBaseOid `
        -Mode $TranslationMode -ModRelativePath $normalizedModPath -ModelId $ModelId -HeartbeatAction $HeartbeatAction
}
if ($reviewSimplified) { $workset.positionalLabelReview = 'zh-cn-changes' }
$blockingReport = Get-LocalizationBlockingReport -Status ([string]$workset.status) -Records @($records) `
    -OldCoverage $oldCoverage -NewCoverage $newCoverage
# Preserve the original immutable projection for worksets created before this
# contract. Their stdout still receives a report through Write-Result.
if ($null -eq $existingWorkset -or $existingWorkset.Contains('blockingContract')) {
    foreach ($field in @('blockingContract', 'outcome', 'blockers', 'humanDecisions')) { $workset[$field] = $blockingReport[$field] }
}
elseif ($null -ne $newCoverage) {
    # Project only fields absent from the corresponding pre-contract evidence.
    foreach ($side in @('old', 'new')) {
        if (-not $existingWorkset[$side].Contains('coverage') -or
            -not $existingWorkset[$side].coverage.Contains('unprovenFields')) { continue }
        $previousFields = @($existingWorkset[$side].coverage.unprovenFields)
        $candidateFields = @($workset[$side].coverage.unprovenFields)
        for ($i = 0; $i -lt $candidateFields.Count -and $i -lt $previousFields.Count; $i++) {
            if ($previousFields[$i] -is [Collections.IDictionary] -and
                $candidateFields[$i] -is [Collections.IDictionary] -and
                -not $previousFields[$i].Contains('keyPath')) {
                $candidateFields[$i].Remove('keyPath')
            }
        }
    }
}
$workset.immutableContractSha256 = Get-ImmutableWorksetContractSha256 -Workset $workset
$blockedExplanation = if ([string]::Equals($workset.status, 'blocked')) {
    $reasons = @($records | Where-Object blockedReason | ForEach-Object { $_.key + ': ' + $_.blockedReason })
    foreach ($side in @('old', 'new')) {
        if ($workset[$side].Contains('coverage')) {
            $reasons += @($workset[$side].coverage.blockedReasons | ForEach-Object { $side + ': ' + $_ })
        }
    }
    $reasons -join '; '
}

if ($existingWorkset) {
    $existing = $existingWorkset
    if ([string]::Equals($workset.status, 'blocked') -and -not [string]::Equals($existing.status, 'blocked')) {
        throw "Localization source coverage BLOCKED: $blockedExplanation"
    }
    if (-not [string]::Equals($existing.baseOid, $workset.baseOid) -or -not [string]::Equals($existing.sourceId, $workset.sourceId) -or
        -not [string]::Equals($existing.old.sha256, $workset.old.sha256) -or -not [string]::Equals($existing.new.sha256, $workset.new.sha256)) {
        throw 'Existing localization workset belongs to a different immutable input tuple.'
    }
    if ([string]::IsNullOrWhiteSpace([string]$existing.immutableContractSha256) -or
        -not [string]::Equals((Get-ImmutableWorksetContractSha256 -Workset $existing), [string]$existing.immutableContractSha256) -or
        -not [string]::Equals([string]$existing.immutableContractSha256, [string]$workset.immutableContractSha256)) {
        throw 'Existing localization workset immutable contract changed.'
    }
    $result = [ordered]@{ result = 'passed'; coverageAssurance = if ($existing.new.Contains('coverage') -and $existing.new.coverage.version -eq 2) { 'document-proof-v2' } else { 'legacy-no-document-proof' }; status = $existing.status; reason = $blockedExplanation; idempotent = $true; path = $outputFull; sha256 = Get-FileSha256 -Path $outputFull; unitCount = @($existing.units).Count }
    if (-not $existing.Contains('blockingContract')) {
        foreach ($field in @('blockingContract', 'outcome', 'blockers', 'humanDecisions')) { $result[$field] = $blockingReport[$field] }
    }
    Write-Result -Workset $existing -Value $result
    return
}
Assert-NoReparsePath -Path $outputParent -Root $repository
Assert-NoReparsePath -Path $outputFull -Root $repository -AllowMissing
Write-AtomicJson -Path $outputFull -Value $workset
Write-Result -Workset $workset -Value ([ordered]@{ result = 'passed'; coverageAssurance = if ($workset.new.Contains('coverage') -and $workset.new.coverage.version -eq 2) { 'document-proof-v2' } else { 'legacy-no-document-proof' }; status = $workset.status; reason = $blockedExplanation; idempotent = $false; path = $outputFull; sha256 = Get-FileSha256 -Path $outputFull; unitCount = $records.Count; counts = $counts })
