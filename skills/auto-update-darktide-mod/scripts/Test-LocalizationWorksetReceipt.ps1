# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $WorksetPath,
    [Parameter(Mandatory)][string] $NewPath,
    [Parameter(Mandatory)][string] $MergedPath,
    [string] $RunRoot,
    [string] $RepositoryRoot,
    [string] $ExpectedBaseOid,
    [string] $ExpectedModRelativePath,
    [string] $ExpectedUpstreamOid,
    [scriptblock] $HeartbeatAction,
    [scriptblock] $SyntaxCompilerForTest,
    [string] $LuaJitPath,
    [switch] $PassThru,
    [string] $TerminologyRequestPath,
    [long] $ExpectedNexusId,
    [long] $ExpectedMainFileId,
    [string] $LuaJitReceiptPath,
    [string] $GameSourceRoot,
    [string] $EnemyRegistryNewPath,
    [string] $EnemyRegistryMergedPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'LuaLocalizationScanner.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'PathSafety.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'LocalizationWorksetContract.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'LocalizationCoverage.psm1') -Force -ErrorAction Stop

function Invoke-Heartbeat { if ($HeartbeatAction) { $null = & $HeartbeatAction } }

function Copy-StreamWithHeartbeat {
    param([IO.Stream] $Source, [IO.Stream] $Destination)
    Invoke-Heartbeat
    $buffer = [byte[]]::new(1MB)
    while (($readCount = $Source.Read($buffer, 0, $buffer.Length)) -gt 0) {
        $Destination.Write($buffer, 0, $readCount); Invoke-Heartbeat
    }
}

function Read-FileBytesWithHeartbeat {
    param([string] $Path)
    $source = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $memory = [IO.MemoryStream]::new()
    try { Copy-StreamWithHeartbeat -Source $source -Destination $memory; $memory.ToArray() }
    finally { $memory.Dispose(); $source.Dispose() }
}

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

function Assert-RegularFile {
    param([string] $Path, [string] $Label)
    $full = [IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "$Label does not exist." }
    $item = Get-Item -LiteralPath $full
    if (Test-PortableReparseItem -Path $full -Item $item -Label $Label) { throw "$Label must not be a symlink or reparse point." }
    $parent = Get-Item -LiteralPath (Split-Path -Parent $full)
    if (Test-PortableReparseItem -Path (Split-Path -Parent $full) -Item $parent -Label "$Label parent") { throw "$Label parent must not be a symlink or reparse point." }
    $full
}

function Assert-NoReparsePath {
    param([string] $Path, [string] $Root, [string] $Label)
    $rawRoot = [IO.Path]::GetFullPath($Root)
    $rootFull = if ([string]::Equals($rawRoot, [IO.Path]::GetPathRoot($rawRoot))) { $rawRoot } else { $rawRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) }
    $pathFull = [IO.Path]::GetFullPath($Path)
    $comparison = Get-PortablePathComparison -Root $rootFull
    if (-not $pathFull.Equals($rootFull, $comparison) -and
        -not $pathFull.StartsWith($rootFull + [IO.Path]::DirectorySeparatorChar, $comparison)) {
        throw "$Label escapes the source run root."
    }
    $current = $pathFull
    for ($depth = 0; $depth -lt 2048; $depth++) {
        try {
            # Inspect the link itself before treating a missing target as a missing path.
            $item = Get-Item -LiteralPath $current -Force -ErrorAction Stop
        }
        catch [Management.Automation.ItemNotFoundException] {
            if (Test-PortableReparseItem -Path $current -Label $Label -TrustedRoot $rootFull) {
                throw "$Label path contains a symlink or reparse point."
            }
            throw "$Label path component is missing."
        }
        catch { throw ('Unable to inspect {0} physical containment component: {1}' -f ([string]$Label), ([string]($_.Exception.Message))) }
        if (Test-PortableReparseItem -Path $current -Item $item -Label $Label -TrustedRoot $rootFull) {
            throw "$Label path contains a symlink or reparse point."
        }
        if ($current.Equals($rootFull, $comparison)) { return $pathFull }
        $parentInfo = [IO.DirectoryInfo]::new($current).Parent
        if ($null -eq $parentInfo) { throw "Unable to prove $Label physical containment." }
        $current = $parentInfo.FullName
    }
    throw "Unable to prove $Label physical containment within 2048 path components."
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
    Get-Sha256Bytes -Bytes ([Text.UTF8Encoding]::new($false, $true).GetBytes(($reviewContract | ConvertTo-Json -Depth 10 -Compress)))
}

function Get-CanonicalExpression {
    param($Expression)
    if ($null -eq $Expression) { return $null }
    [string]$Expression.canonical
}

function Get-ExpectedClassification {
    param($OldUnit, $NewUnit, [switch] $ReviewSimplifiedChanges)
    if ($null -ne $NewUnit -and $NewUnit.Contains('generatedExecution') -and [bool]$NewUnit.generatedExecution) {
        return [ordered]@{ changeType='generated_unchanged_untranslated'; action='NONE'; blockedReason=$null }
    }
    $blockedReason = if ($null -ne $NewUnit -and -not [string]::IsNullOrWhiteSpace([string]$NewUnit.blockedReason)) { [string]$NewUnit.blockedReason }
        elseif ($null -ne $OldUnit -and -not [string]::IsNullOrWhiteSpace([string]$OldUnit.blockedReason)) { [string]$OldUnit.blockedReason }
        else { $null }
    $oldSource = if ($null -ne $OldUnit) { Get-CanonicalExpression -Expression $OldUnit.sourceExpression } else { $null }
    $newSource = if ($null -ne $NewUnit) { Get-CanonicalExpression -Expression $NewUnit.sourceExpression } else { $null }
    $oldZhTw = if ($null -ne $OldUnit) { Get-CanonicalExpression -Expression $OldUnit.zhTwExpression } else { $null }
    $newZhTw = if ($null -ne $NewUnit) { Get-CanonicalExpression -Expression $NewUnit.zhTwExpression } else { $null }
    if (-not [string]::IsNullOrWhiteSpace($blockedReason)) { return [ordered]@{ changeType = 'blocked'; action = 'BLOCKED'; blockedReason = $blockedReason } }
    if ($null -eq $NewUnit -and $OldUnit.Contains('sideloadPath')) { return [ordered]@{ changeType = 'blocked'; action = 'BLOCKED'; blockedReason = 'enemy_registry_unit_removed' } }
    if ($null -eq $NewUnit) { return [ordered]@{ changeType = 'deleted_key'; action = 'ACCEPT_REMOVAL'; blockedReason = $null } }
    if (Test-LocalizationWorksetPositionalAppend $NewUnit) {
        return Get-LocalizationWorksetPositionalDecision -OldUnit $OldUnit -NewUnit $NewUnit -ReviewSimplifiedChanges:$ReviewSimplifiedChanges
    }
    if ($decision = Get-LocalizationExecutionDecision $OldUnit $NewUnit) { return $decision }
    if ($null -eq $OldUnit) { return [ordered]@{ changeType = 'new_key'; action = 'AI_REQUIRED'; blockedReason = $null } }
    if ($null -eq $oldZhTw -and $null -eq $newZhTw) { return [ordered]@{ changeType = 'missing_zh_tw'; action = 'AI_REQUIRED'; blockedReason = $null } }
    if ([string]::Equals($oldSource, $newSource) -and [string]::Equals($oldZhTw, $newZhTw)) { return [ordered]@{ changeType = 'unchanged'; action = 'NONE'; blockedReason = $null } }
    if ([string]::Equals($oldSource, $newSource)) { return [ordered]@{ changeType = 'zh_tw_only_changed'; action = 'RESTORE_OLD_ZH_TW'; blockedReason = $null } }
    if ([string]::Equals($oldZhTw, $newZhTw)) { return [ordered]@{ changeType = 'source_changed_translation_unchanged'; action = 'AI_REQUIRED'; blockedReason = $null } }
    [ordered]@{ changeType = 'source_and_translation_changed'; action = 'AI_REQUIRED'; blockedReason = $null }
}

$luaJitInstallIntegrity = Get-LuaJitInstallIntegrity -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
Assert-LuaJitIntegrity -Reason $luaJitInstallIntegrity.reason -Detail $luaJitInstallIntegrity.actual
$worksetFull = if ([string]::IsNullOrWhiteSpace($RunRoot)) { Assert-RegularFile -Path $WorksetPath -Label 'Localization workset' }
    else { Assert-NoReparsePath -Path $WorksetPath -Root $RunRoot -Label 'Localization workset' }
$newFull = if ([string]::IsNullOrWhiteSpace($RunRoot)) { Assert-RegularFile -Path $NewPath -Label 'Raw NEW localization evidence' }
    else { Assert-NoReparsePath -Path $NewPath -Root $RunRoot -Label 'Raw NEW localization evidence' }
$mergedFull = if ([string]::IsNullOrWhiteSpace($RunRoot)) { Assert-RegularFile -Path $MergedPath -Label 'Merged localization evidence' }
    else { Assert-NoReparsePath -Path $MergedPath -Root $RunRoot -Label 'Merged localization evidence' }
if (-not [string]::IsNullOrWhiteSpace($RunRoot)) {
    $runRootFull = [IO.Path]::GetFullPath($RunRoot)
    $expectedWorksetPath = [IO.Path]::GetFullPath((Join-Path $runRootFull 'review-artifacts/localization-workset.json'))
    if (-not $worksetFull.Equals(
            $expectedWorksetPath, (Get-PortablePathComparison -Paths @($expectedWorksetPath, $worksetFull))) -or
        -not [string]::Equals((Split-Path -Leaf $newFull), 'new.lua') -or -not [string]::Equals((Split-Path -Leaf $mergedFull), 'merged.lua')) {
        throw 'Localization receipt verification requires the fixed run-local artifact paths.'
    }
}
$bindingValues = @($RepositoryRoot, $ExpectedBaseOid, $ExpectedModRelativePath)
$bindingValueCount = @($bindingValues | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }).Count
if ($bindingValueCount -notin @(0, 3)) {
    throw 'Independent OLD verification requires RepositoryRoot, ExpectedBaseOid, and ExpectedModRelativePath together.'
}
$repositoryFull = if ($bindingValueCount -eq 3) { [IO.Path]::GetFullPath($RepositoryRoot) } else { $null }
if ($bindingValueCount -eq 3 -and (-not (Test-Path -LiteralPath $repositoryFull -PathType Container) -or $ExpectedBaseOid -notmatch '^[0-9a-f]{40}$')) {
    throw 'Independent OLD verification repository or base OID is invalid.'
}
$workset = Get-Content -LiteralPath $worksetFull -Raw | ConvertFrom-Json -AsHashtable
$terminologyRequested = @('TerminologyRequestPath', 'ExpectedNexusId', 'ExpectedMainFileId').Where({ $PSBoundParameters.ContainsKey($_) }).Count -gt 0
$terminology = $null
if ([int]$workset.schemaVersion -ne 1 -or [int]$workset.workflowSchemaVersion -ne 15 -or -not [string]::Equals([string]$workset.status, 'applied')) {
    throw 'Localization workset is not an applied Schema 15 artifact.'
}
if ([string]::IsNullOrWhiteSpace([string]$workset.immutableContractSha256) -or
    -not [string]::Equals((Get-ImmutableWorksetContractSha256 -Workset $workset), [string]$workset.immutableContractSha256)) {
    throw 'Localization workset immutable contract changed.'
}
# SYP-738: a workset without document-proof v2 coverage is refused before any read, plan or write.
Assert-LocalizationWorksetCoverageV2 -Workset $workset
if ($workset.generatorVersion -eq 2 -and $bindingValueCount -ne 3) {
    throw 'Version 2 translation binding verification requires the immutable OLD verification inputs.'
}
if ($bindingValueCount -eq 3) {
    $normalizedExpectedModPath = $ExpectedModRelativePath.Replace('\', '/').Trim('/')
    if (-not [string]::Equals([string]$workset.baseOid, $ExpectedBaseOid) -or -not [string]::Equals([string]$workset.modRelativePath, $normalizedExpectedModPath)) {
        throw 'Localization workset base OID or MOD path differs from Candidate state.'
    }
    if ($workset.generatorVersion -eq 2) {
        Assert-LocalizationTranslationBinding -Binding $workset.translationBinding -RepositoryRoot $repositoryFull `
            -BaseOid $ExpectedBaseOid -ModRelativePath $normalizedExpectedModPath -HeartbeatAction $HeartbeatAction
    }
    if (-not ([string]$workset.old.path).StartsWith($normalizedExpectedModPath + '/', [StringComparison]::Ordinal)) {
        throw 'Localization workset OLD path escapes the expected MOD path.'
    }
    if (-not [string]::IsNullOrWhiteSpace($RunRoot)) {
        $expectedStagingRoot = [IO.Path]::GetFullPath((Join-Path (Join-Path $RunRoot 'staging/localization-workset-input') (Split-Path -Leaf $normalizedExpectedModPath)))
        if (-not ([IO.Path]::GetFullPath([string]$workset.new.root)).Equals(
                $expectedStagingRoot,
                (Get-PortablePathComparison -Paths @($expectedStagingRoot, [string]$workset.new.root)))) {
            throw 'Localization workset NEW root differs from the fixed run-local staging path.'
        }
        $stagedOutput = [IO.Path]::GetFullPath([string]$workset.new.path)
        if (-not $stagedOutput.StartsWith($expectedStagingRoot + [IO.Path]::DirectorySeparatorChar, (Get-PortablePathComparison -Paths @($expectedStagingRoot, $stagedOutput)))) {
            throw 'Localization workset NEW path escapes the fixed run-local staging path.'
        }
        $null = Assert-NoReparsePath -Path $stagedOutput -Root $RunRoot -Label 'Applied staging localization output'
    }
}
if (-not $workset.Contains('apply') -or -not $workset.apply -or -not [string]::Equals([string]$workset.apply.status, 'applied')) {
    throw 'Localization workset apply receipt is not finalized.'
}
$expectedApplyKeys = 'edits,inputSha256,outputSha256,outputSize,reviewContractSha256,status'
if ($terminologyRequested) {
    if ($bindingValueCount -ne 3 -or [string]::IsNullOrWhiteSpace($RunRoot) -or [string]::IsNullOrWhiteSpace($TerminologyRequestPath)) {
        throw 'Reviewed terminology Receipt requires the request, run root, repository, base OID, and MOD path together.'
    }
    $null = Assert-NoReparsePath -Path $runRootFull -Root $repositoryFull -Label 'Reviewed terminology run root'
    $requestFull = Assert-NoReparsePath -Path $TerminologyRequestPath -Root $runRootFull -Label 'Reviewed terminology request'
    $terminology = Get-ReviewedTerminologyContext -Workset $workset -RequestPath $requestFull -RawNewPath $newFull `
        -RunRoot $runRootFull -BaseOid $ExpectedBaseOid -ModRelativePath $ExpectedModRelativePath `
        -NexusId $ExpectedNexusId -MainFileId $ExpectedMainFileId
    $expectedMergedPath = Join-Path (Split-Path -Parent $newFull) 'merged.lua'
    if (-not $mergedFull.Equals($expectedMergedPath, (Get-PortablePathComparison -Paths @($mergedFull, $expectedMergedPath)))) {
        throw 'Reviewed terminology requires the fixed merged localization evidence path.'
    }
    $expectedApplyKeys += ',terminologyCorrection'
}
if ($workset.new.Contains('enemyRegistry')) { $expectedApplyKeys = (@($expectedApplyKeys.Split(',')) + 'enemyRegistry' | Sort-Object) -join ',' }
$applyKeys = @($workset.apply.Keys | Sort-Object)
if (-not [string]::Equals(($applyKeys -join ','), $expectedApplyKeys) -or
    -not [string]::Equals([string]$workset.apply.reviewContractSha256, (Get-ReviewWorksetContractSha256 -Workset $workset))) {
    throw 'Localization workset apply receipt fields are malformed.'
}

$newBytes = Read-FileBytesWithHeartbeat -Path $newFull
$mergedBytes = Read-FileBytesWithHeartbeat -Path $mergedFull
if (-not [string]::Equals((Get-Sha256Bytes -Bytes $newBytes), [string]$workset.new.sha256) -or
    -not [string]::Equals((Get-Sha256Bytes -Bytes $newBytes), [string]$workset.apply.inputSha256)) {
    throw 'Raw NEW localization evidence differs from the workset input.'
}
# The Another Scoreboard enemy registry is verified as a second raw/merged pair.
# Without explicit evidence paths, raw NEW is the hash-bound workset snapshot and
# merged is the recorded staging file.
$registryNewBytes = $null; $registryMergedBytes = $null; $oldRegistryBytes = $null
if ($workset.new.Contains('enemyRegistry')) {
    $registryNewBytes = if ([string]::IsNullOrWhiteSpace($EnemyRegistryNewPath)) { [Convert]::FromBase64String([string]$workset.new.enemyRegistry.coverageInputBase64) }
        else { Read-FileBytesWithHeartbeat -Path (Assert-RegularFile -Path $EnemyRegistryNewPath -Label 'Raw NEW enemy registry evidence') }
    $registryMergedFull = if ([string]::IsNullOrWhiteSpace($EnemyRegistryMergedPath)) {
        if ([string]::IsNullOrWhiteSpace($RunRoot)) { Assert-RegularFile -Path ([string]$workset.new.enemyRegistry.path) -Label 'Merged enemy registry evidence' }
        else { Assert-NoReparsePath -Path ([string]$workset.new.enemyRegistry.path) -Root $RunRoot -Label 'Merged enemy registry evidence' }
    } else { Assert-RegularFile -Path $EnemyRegistryMergedPath -Label 'Merged enemy registry evidence' }
    $registryMergedBytes = Read-FileBytesWithHeartbeat -Path $registryMergedFull
    if (-not [string]::Equals((Get-Sha256Bytes -Bytes $registryNewBytes), [string]$workset.new.enemyRegistry.sha256) -or
        -not [string]::Equals((Get-Sha256Bytes -Bytes $registryNewBytes), [string]$workset.apply.enemyRegistry.inputSha256)) {
        throw 'Raw NEW enemy registry evidence differs from the workset input.'
    }
}
elseif (-not [string]::IsNullOrWhiteSpace($EnemyRegistryNewPath) -or -not [string]::IsNullOrWhiteSpace($EnemyRegistryMergedPath)) {
    throw 'Enemy registry evidence was supplied for a workset without an enemy registry.'
}
if ($workset.old.Contains('enemyRegistry')) {
    $registryRepository = if ($bindingValueCount -eq 3) { $repositoryFull } else { [string]$workset.old.repositoryRoot }
    $registryBase = if ($bindingValueCount -eq 3) { $ExpectedBaseOid } else { [string]$workset.baseOid }
    $oldRegistryBytes = Get-LocalizationGitBlobBytes -WorkingDirectory $registryRepository -Object ([string]::Concat($registryBase, [char]58, [string]$workset.old.enemyRegistry.path)) -HeartbeatAction $HeartbeatAction
    if (-not [string]::Equals((Get-Sha256Bytes -Bytes $oldRegistryBytes), [string]$workset.old.enemyRegistry.sha256)) {
        throw 'OLD enemy registry differs from the immutable base blob.'
    }
}
$dynamicList = Get-LocalizationWorksetDynamicList $workset
$moodNames = @(if ($null -ne $dynamicList -and $dynamicList.Contains('rows')) { $dynamicList.rows | ForEach-Object name })
$reviewedLocator = if ($terminologyRequested) { $terminology.terminologyCorrection }
$before = Get-LuaLocalizationDocument -Bytes $newBytes -DisplayPath $newFull -SourceId ([string]$workset.sourceId) -HeartbeatAction $HeartbeatAction -ReviewedLocator $reviewedLocator -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $registryNewBytes
if ($LuaJitReceiptPath) { Assert-LuaJitScanIntegrity $before }
$sidecarProof = $workset.new.Contains('zhTwSidecar') -or $before.Contains('zhTwSidecarPath')
$oldDocument = $null
$oldById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
if ($bindingValueCount -eq 3) {
    $oldObject = if ($terminologyRequested) { "${ExpectedBaseOid}^{commit}:" + $workset.old.path }
        else { [string]::Concat($ExpectedBaseOid, [char]58, [string]$workset.old.path) }
    $oldBytes = Get-LocalizationGitBlobBytes -WorkingDirectory $repositoryFull -Object $oldObject -HeartbeatAction $HeartbeatAction
    $oldDocument = Get-LuaLocalizationDocument -Bytes $oldBytes -DisplayPath ([string]$workset.old.path) -SourceId ([string]$workset.sourceId) -HeartbeatAction $HeartbeatAction -ReviewedLocator $reviewedLocator -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $oldRegistryBytes
    if ($LuaJitReceiptPath) { Assert-LuaJitScanIntegrity $oldDocument }
    Assert-LocalizationDocumentMetadata -Document $oldDocument -Expected $workset.old -Label 'OLD metadata differs from the immutable base blob'
}
if ($sidecarProof) {
    $modPath = [string]$workset.modRelativePath
    $staging = [string]$workset.new.root
    $relativeSidecar = Get-LocalizationWorksetSidecarRelativePath -Document $before -ModRelativePath $modPath `
        -MainRelativePath ([IO.Path]::GetRelativePath($staging, [string]$workset.new.path).Replace('\', '/'))
    $evidence = $workset.new['zhTwSidecar']
    if ($null -eq $evidence -or $evidence['absenceVerified'] -ne $true -or $null -eq $oldDocument -or
        -not (Test-LocalizationWorksetStagedSidecarAbsent $staging $relativeSidecar)) {
        throw 'Localization sidecar evidence requires separate review before receipt verification.'
    }
    $oldSidecar = Get-LocalizationWorksetSidecarRelativePath -Document $oldDocument -ModRelativePath $modPath `
        -MainRelativePath (([string]$workset.old.path).Substring($modPath.Length + 1))
    if (-not (Test-LocalizationWorksetTreeSidecarAbsent $repositoryFull $ExpectedBaseOid $modPath $oldSidecar) -or
        -not (Test-LocalizationWorksetTreeSidecarAbsent $repositoryFull $ExpectedUpstreamOid $modPath $relativeSidecar)) {
        throw 'Localization sidecar is present in an immutable source tree or its path cannot be proven.'
    }
    $oldDocument.units = @($oldDocument.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
    $before.units = @($before.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
}
$oldPrefixes = if ($null -ne $oldDocument) { $oldDocument['gameLocalizedPassthroughPrefixes'] }
$termEdit = $null
if ($terminologyRequested) {
    $termEdit = Get-ReviewedTerminologyEdit -Request $terminology -Workset $workset -OldDocument $oldDocument -NewDocument $before -NewBytes $newBytes
}
if ($workset.new.Contains('coverage')) {
    # Coverage receipts always reconstruct OLD, even for the legacy unbound
    # invocation. Raw NEW and merged bytes still come from the caller's artifacts.
    if ($null -eq $oldDocument) {
        $coverageOld = Get-LocalizationGitBlobBytes -WorkingDirectory $workset.old.repositoryRoot -Object ($workset.baseOid + ':' + $workset.old.path) -HeartbeatAction $HeartbeatAction
        if (-not [string]::Equals((Get-Sha256Bytes $coverageOld), $workset.old.sha256)) { throw 'Localization coverage OLD snapshot hash mismatch.' }
        $oldDocument = Get-LuaLocalizationDocument -Bytes $coverageOld -SourceId $workset.sourceId -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $oldRegistryBytes
    }
    $executionOldBytes = if ($bindingValueCount -eq 3) { ,$oldBytes } else { ,$coverageOld }
    Set-LocalizationExecutionPair $oldDocument $before $executionOldBytes $newBytes $dynamicList $LuaJitPath $LuaJitReceiptPath -GameSourceRoot $GameSourceRoot
    Assert-LocalizationExecutionGeneratedWorkset $workset $oldDocument $before
    if ($oldDocument.Contains('executionGeneratedRows') -and $before.Contains('executionGeneratedRows')) {
        foreach ($path in $before.executionGeneratedRows.Keys) {
            if (-not $oldDocument.executionGeneratedRows.ContainsKey($path)) { throw "execution_unit_without_static_location:$path" }
            $oldGenerated = New-LocalizationExecutionGeneratedUnit ([string]$workset.sourceId) $path $oldDocument.executionGeneratedRows[$path]
            $newGenerated = New-LocalizationExecutionGeneratedUnit ([string]$workset.sourceId) $path $before.executionGeneratedRows[$path]
            if (-not [string]::Equals([string]$oldGenerated.executionEn, [string]$newGenerated.executionEn, [StringComparison]::Ordinal) -or
                $oldGenerated.executionValues.final.ContainsKey('zh-tw') -or $newGenerated.executionValues.final.ContainsKey('zh-tw') -or
                $oldGenerated.executionValues.construction.ContainsKey('zh-tw') -or $newGenerated.executionValues.construction.ContainsKey('zh-tw')) {
                throw "execution_unit_without_static_location:$path"
            }
            $oldById.Add([string]$oldGenerated.unitId, $oldGenerated)
        }
    }
    Assert-LocalizationSourceCoverage $workset.old.coverage $oldDocument 'OLD' -DynamicList $dynamicList
    Assert-LocalizationSourceCoverage $workset.new.coverage $before 'NEW' $oldDocument -DynamicList $dynamicList
    $survivalOutput = Get-LuaLocalizationDocument -Bytes $mergedBytes -SourceId $workset.sourceId -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $registryMergedBytes
    Assert-LocalizationExecutionOutput $oldDocument $before $survivalOutput $mergedBytes $dynamicList $LuaJitPath $LuaJitReceiptPath -GameSourceRoot $GameSourceRoot -Workset $workset
    $survivalOutputById = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($unit in $survivalOutput.units) { $survivalOutputById[[string]$unit.unitId] = $unit }
    $outputCoverage = Get-LocalizationSourceCoverage $survivalOutput $dynamicList $before
    Assert-LocalizationSourceCoverage $outputCoverage $survivalOutput 'OUTPUT' $before -DynamicList $dynamicList
    $newCoverage = Get-LocalizationSourceCoverage $before $dynamicList $oldDocument
    $reviewSimplified = [string]::Equals($workset['positionalLabelReview'], 'zh-cn-changes')
    Assert-LocalizationZhTwSurvival $oldDocument.units $before.units $survivalOutput.units -Recorded $workset.new.zhTwSurvival -ReviewSimplifiedChanges:$reviewSimplified -ReviewedTerminologyEdit $termEdit -NewCoverage $newCoverage
}
$oldUnits = if ($null -ne $oldDocument) { $oldDocument.units }
Assert-LocalizationWorksetPassthroughCoverage -Prefixes (@($oldPrefixes) + @($before['gameLocalizedPassthroughPrefixes'])) `
    -Units (@($oldUnits) + @($before.units))
$beforeById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
foreach ($unit in @($before.units)) { $beforeById[[string]$unit.unitId] = $unit }
if ($before.Contains('executionGeneratedRows')) {
    foreach ($path in $before.executionGeneratedRows.Keys) {
        $generated = New-LocalizationExecutionGeneratedUnit ([string]$workset.sourceId) $path $before.executionGeneratedRows[$path]
        $beforeById.Add([string]$generated.unitId, $generated)
    }
}
if ($null -ne $oldDocument) { foreach ($unit in @($oldDocument.units)) { $oldById[[string]$unit.unitId] = $unit } }
$sharedOffsets = Get-LocalizationWorksetSharedTableOffsets -Units @($before.units)
Assert-LocalizationDocumentMetadata -Document $before -Expected $workset.new -Label 'NEW metadata differs from raw NEW evidence'
$expectedIdentityIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($unit in @($before.units)) { $null = $expectedIdentityIds.Add([string]$unit.unitId) }
if ($bindingValueCount -eq 3) { foreach ($unit in @($oldDocument.units)) { $null = $expectedIdentityIds.Add([string]$unit.unitId) } }
if ($before.Contains('executionGeneratedRows')) {
    foreach ($path in $before.executionGeneratedRows.Keys) {
        $generated = New-LocalizationExecutionGeneratedUnit ([string]$workset.sourceId) $path $before.executionGeneratedRows[$path]
        $null = $expectedIdentityIds.Add([string]$generated.unitId)
    }
}
$worksetIdentityIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($unit in @($workset.units)) {
    $unitId = [string]$unit.unitId
    if ([string]::IsNullOrWhiteSpace($unitId) -or -not $worksetIdentityIds.Add($unitId)) {
        throw 'Localization workset unit inventory contains a missing or duplicate unit ID.'
    }
}
if ($bindingValueCount -eq 3 -and
    ($expectedIdentityIds.Count -ne $worksetIdentityIds.Count -or -not $expectedIdentityIds.SetEquals($worksetIdentityIds))) {
    throw 'Localization workset unit inventory differs from independently parsed OLD and NEW bytes.'
}
if ($workset.new.Contains('coverage')) {
    Assert-LocalizationWorksetPositionalOutput $before $survivalOutput $workset.units -ReviewSimplifiedChanges:$reviewSimplified
}
$classificationCounts = [ordered]@{}
foreach ($name in @('unchanged', 'localized_source', 'missing_zh_tw', 'zh_tw_only_changed', 'source_changed_translation_unchanged', 'source_and_translation_changed', 'new_key', 'deleted_key', 'generated_unchanged_untranslated', 'blocked')) {
    $classificationCounts[$name] = 0
}
foreach ($unit in @($workset.units)) {
    $unitId = [string]$unit.unitId
    $parsedNew = if ($beforeById.ContainsKey($unitId)) { $beforeById[$unitId] } else { $null }
    $parsedOld = if (($bindingValueCount -eq 3 -or $before.Contains('executionProof')) -and $oldById.ContainsKey($unitId)) { $oldById[$unitId] } elseif ($bindingValueCount -eq 0 -and -not $before.Contains('executionProof')) { $unit.old } else { $null }
    if ($before.Contains('executionProof')) {
        foreach ($pair in @(@{ recorded=$unit.old; parsed=$parsedOld }, @{ recorded=$unit.new; parsed=$parsedNew })) {
            if ($null -ne $pair.recorded -and ($null -eq $pair.parsed -or
                -not (Test-LocalizationExecutionValueEqual $pair.recorded['executionEn'] $pair.parsed['executionEn']))) {
                throw "Localization execution evidence differs from independently parsed bytes: $unitId"
            }
            if ($null -ne $pair.recorded -and $pair.recorded.Contains('generatedExecution') -and
                ($null -eq $pair.parsed -or -not $pair.parsed.Contains('generatedExecution') -or
                    -not [string]::Equals([string]$pair.recorded.executionPath, [string]$pair.parsed.executionPath, [StringComparison]::Ordinal) -or
                    -not [string]::Equals(($pair.recorded.executionValues | ConvertTo-Json -Depth 20 -Compress),
                        ($pair.parsed.executionValues | ConvertTo-Json -Depth 20 -Compress), [StringComparison]::Ordinal))) {
                throw "Localization generated execution evidence differs from independently parsed bytes: $unitId"
            }
        }
    }
    if ($before.Contains('executionProof') -and $null -ne $parsedNew -and $survivalOutputById.ContainsKey($unitId)) {
        $parsedOutput = $survivalOutputById[$unitId]
        $newPostprocessed = $parsedNew.Contains('executionZhTwPostprocessed') -and [bool]$parsedNew.executionZhTwPostprocessed
        $outputPostprocessed = $parsedOutput.Contains('executionZhTwPostprocessed') -and [bool]$parsedOutput.executionZhTwPostprocessed
        $expectedPostprocessed = $newPostprocessed -or $outputPostprocessed
        $recordedPostprocessed = $unit.Contains('zhTwPostprocessed') -and [bool]$unit.zhTwPostprocessed
        if ($expectedPostprocessed -ne $recordedPostprocessed) {
            throw "Localization zh-tw postprocessing receipt differs from execution: $unitId"
        }
        if ($expectedPostprocessed) {
            $finalUnit = if ($outputPostprocessed) { $parsedOutput } else { $parsedNew }
            if (-not $unit.Contains('executionFinalZhTw') -or -not (Test-LocalizationExecutionSupportedValue $unit.executionFinalZhTw) -or
                -not $finalUnit.Contains('executionFinalZhTw') -or -not (Test-LocalizationExecutionSupportedValue $finalUnit.executionFinalZhTw) -or
                -not (Test-LocalizationExecutionValueEqual $unit.executionFinalZhTw $finalUnit.executionFinalZhTw)) {
                throw "Localization final zh-tw postprocessing receipt differs from execution: $unitId"
            }
        }
        elseif ($unit.Contains('executionFinalZhTw')) {
            throw "Localization final zh-tw postprocessing receipt is unexpected: $unitId"
        }
    }
    $includeNewZhCn = $null -ne $unit.new -and $unit.new.Contains('positionalZhCnValue')
    $includeOldZhCn = $null -ne $unit.old -and $unit.old.Contains('positionalZhCnValue')
    if (-not [string]::Equals((Get-UnitSnapshotJson -Unit $unit.new -IncludePositionalZhCnValue:$includeNewZhCn), (Get-UnitSnapshotJson -Unit $parsedNew -IncludePositionalZhCnValue:$includeNewZhCn)) -or
        ($bindingValueCount -eq 3 -and -not [string]::Equals((Get-UnitSnapshotJson -Unit $unit.old -IncludePositionalZhCnValue:$includeOldZhCn), (Get-UnitSnapshotJson -Unit $parsedOld -IncludePositionalZhCnValue:$includeOldZhCn)))) {
        throw "Localization workset unit snapshot differs from independently parsed OLD or NEW bytes: $unitId"
    }
    $identity = if ($null -ne $parsedNew) { $parsedNew } else { $parsedOld }
    if ($null -eq $identity -or -not [string]::Equals([string]$unit.sourceId, [string]$identity.sourceId) -or
        -not [string]::Equals([string]$unit.containerPath, [string]$identity.containerPath) -or -not [string]::Equals([string]$unit.key, [string]$identity.key) -or
        [int]$unit.occurrence -ne [int]$identity.occurrence) {
        throw "Localization workset unit identity differs from independently parsed bytes: $unitId"
    }
    $classification = Get-ExpectedClassification -OldUnit $parsedOld -NewUnit $parsedNew `
        -ReviewSimplifiedChanges:([string]::Equals($workset['positionalLabelReview'], 'zh-cn-changes'))
    $shared = $null -ne $parsedNew -and $null -ne $parsedNew.tableOpenByte -and $sharedOffsets.Contains([long]$parsedNew.tableOpenByte)
    $writeBlockReason = Get-LocalizationWorksetWriteBlockReason -Action $classification.action -OldUnit $parsedOld -NewUnit $parsedNew -SharedNewTable:$shared -Review $unit
    if ($writeBlockReason) {
        throw "Localization receipt includes a generated unit requiring separate review: $unitId ($writeBlockReason)"
    }
    if (-not [string]::Equals([string]$unit.changeType, [string]$classification.changeType) -or -not [string]::Equals([string]$unit.action, [string]$classification.action) -or
        -not [string]::Equals([string]$unit.blockedReason, [string]$classification.blockedReason)) {
        throw "Localization workset classification or action differs from OLD and NEW bytes: $unitId"
    }
    $classificationCounts[[string]$classification.changeType]++
}
$requiredCountNames = @('unchanged', 'localized_source', 'missing_zh_tw', 'zh_tw_only_changed',
    'source_changed_translation_unchanged', 'source_and_translation_changed', 'new_key', 'deleted_key', 'blocked')
$allowedCountNames = @($requiredCountNames + 'generated_unchanged_untranslated')
$countKeys = @($workset.counts.Keys | ForEach-Object { [string]$_ })
if (@($countKeys | Where-Object { $_ -cnotin $allowedCountNames }).Count -gt 0 -or
    @($requiredCountNames | Where-Object { -not $workset.counts.Contains($_) }).Count -gt 0) {
    throw 'Localization workset classification counts are malformed.'
}
foreach ($name in $classificationCounts.Keys) {
    $recordedCount = if ($workset.counts.Contains($name)) { [int]$workset.counts[$name] } else { 0 }
    if ($recordedCount -ne [int]$classificationCounts[$name]) {
        throw "Localization workset classification count differs from independent classification: $name"
    }
}
$plan = Get-LocalizationWorksetApplyPlan -Workset $workset -Before $before -OriginalBytes $newBytes -TermEdit $termEdit `
    -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -EnemyRegistryBytes $registryNewBytes
$registryCheck = if ($null -ne $registryMergedBytes) { @{ EnemyRegistryOutputBytes = $registryMergedBytes } } else { @{} }
Assert-LocalizationWorksetApplyPlan -Plan $plan -Receipt $workset.apply -OutputBytes $mergedBytes -HeartbeatAction $HeartbeatAction @registryCheck
$termEvidence = $null
if ($terminologyRequested) {
    $termEvidence = New-ReviewedTerminologyEvidence -Request $terminology -Workset $workset -Edit $plan.edits[-1]
    if (-not [string]::Equals((ConvertTo-Json -InputObject $workset.apply.terminologyCorrection -Depth 20 -Compress),
            (ConvertTo-Json -InputObject $termEvidence -Depth 20 -Compress))) {
        throw 'Reviewed terminology receipt evidence differs from the independently reconstructed request and edit.'
    }
}
$expectedMergedSha = $plan.sha256
if ($terminologyRequested -and
    -not [string]::Equals((Get-Sha256Bytes -Bytes (Read-FileBytesWithHeartbeat -Path $stagedOutput)), $expectedMergedSha)) {
    throw 'Reviewed terminology staged output differs from the deterministic edit plan.'
}

if ($plan.generatedZhTw.Count -gt 0) {
    $merged = Get-LuaLocalizationDocument -Bytes $mergedBytes -DisplayPath $mergedFull -SourceId ([string]$workset.sourceId) -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $registryMergedBytes
    if ($LuaJitReceiptPath) { Assert-LuaJitScanIntegrity $merged }
    foreach ($unit in $merged.units) {
        if (-not $plan.generatedZhTw.ContainsKey([string]$unit.unitId)) { continue }
        if ($unit.blockedReason -or $null -eq $unit.zhTwExpression -or
            -not [string]::Equals([string]$unit.zhTwExpression.raw, $plan.generatedZhTw[$unit.unitId])) {
            throw 'Merged localization does not prove the expected generated zh-tw output.'
        }
        $null = $plan.generatedZhTw.Remove($unit.unitId)
    }
    if ($plan.generatedZhTw.Count) { throw 'Merged localization omits an expected generated zh-tw output.' }
}

$result = [ordered]@{
    result = 'passed'
    coverageAssurance = if ($workset.new.Contains('coverage')) { 'document-proof-v2' } else { 'legacy-no-document-proof' }
    worksetPath = $worksetFull
    inputSha256 = Get-Sha256Bytes -Bytes $newBytes
    outputSha256 = $expectedMergedSha
    editCount = $plan.edits.Count
}
if ($plan.Contains('enemyRegistry')) {
    $result.enemyRegistry = [ordered]@{ inputSha256 = $plan.enemyRegistry.inputSha256; outputSha256 = $plan.enemyRegistry.sha256; editCount = @($plan.enemyRegistry.edits).Count }
}
if ($terminologyRequested) { $result.terminologyCorrection = $termEvidence }
foreach ($field in $luaJitInstallIntegrity.evidence.Keys) { $result[$field] = $luaJitInstallIntegrity.evidence[$field] }
if ($PassThru) { $result } else { $result | ConvertTo-Json -Depth 10 -Compress }
