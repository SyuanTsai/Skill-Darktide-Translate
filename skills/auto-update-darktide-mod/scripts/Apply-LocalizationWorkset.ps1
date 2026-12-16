# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $WorksetPath,
    [scriptblock] $HeartbeatAction,
    [scriptblock] $SyntaxCompilerForTest,
    [string] $LuaJitPath,
    [switch] $PassThru,
    [string] $TerminologyRequestPath,
    [long] $ExpectedNexusId,
    [long] $ExpectedMainFileId,
    [string] $NewPath,
    [string] $RepositoryRoot,
    [string] $ExpectedBaseOid,
    [string] $ExpectedModRelativePath,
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

function Read-FileBytesWithHeartbeat {
    param([string] $Path)
    Invoke-Heartbeat
    $source = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $memory = [IO.MemoryStream]::new()
    try {
        $buffer = [byte[]]::new(1MB)
        while (($readCount = $source.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $memory.Write($buffer, 0, $readCount); Invoke-Heartbeat
        }
        $memory.ToArray()
    }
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

function Get-FileSha256 {
    param([string] $Path)
    $bytes = Read-FileBytesWithHeartbeat -Path $Path
    Get-Sha256Bytes -Bytes $bytes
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

function Write-AtomicJson {
    param([string] $Path, $Value)
    Invoke-Heartbeat
    $parent = Split-Path -Parent ([IO.Path]::GetFullPath($Path))
    $temporary = Join-Path $parent ('.tmp-' + [guid]::NewGuid().ToString('N') + '.json')
    [IO.File]::WriteAllText($temporary, ($Value | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
    $null = Get-Content -LiteralPath $temporary -Raw | ConvertFrom-Json -AsHashtable
    [IO.File]::Move($temporary, [IO.Path]::GetFullPath($Path), $true)
}

function Write-AtomicBytes {
    param([string] $Path, [byte[]] $Bytes, [string] $ExpectedPriorSha256, [string] $RunRoot)
    Invoke-Heartbeat
    $parent = Split-Path -Parent ([IO.Path]::GetFullPath($Path))
    $temporary = Join-Path $parent ('.tmp-' + [guid]::NewGuid().ToString('N') + '.lua')
    try {
        $stream = [IO.File]::Open($temporary, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            for ($offset = [int64]0; $offset -lt $Bytes.LongLength; $offset += 1MB) {
                $count = [int][Math]::Min([int64]1MB, $Bytes.LongLength - $offset)
                $stream.Write($Bytes, [int]$offset, $count)
                Invoke-Heartbeat
            }
            $stream.Flush($true)
        }
        finally { $stream.Dispose() }
        Invoke-Heartbeat
        if ($ExpectedPriorSha256) {
            Assert-NoReparsePath -Path $Path -Root $RunRoot
            if (-not [string]::Equals((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant(), $ExpectedPriorSha256)) {
                throw 'Reviewed terminology staged NEW bytes changed before the write boundary.'
            }
        }
        [IO.File]::Move($temporary, [IO.Path]::GetFullPath($Path), $true)
    }
    finally {
        if (Test-Path -LiteralPath $temporary -PathType Leaf) { [IO.File]::Delete($temporary) }
    }
}

function Write-Result {
    param($Value)
    foreach ($field in $luaJitInstallIntegrity.evidence.Keys) { $Value[$field] = $luaJitInstallIntegrity.evidence[$field] }
    if ($PassThru) { $Value } else { $Value | ConvertTo-Json -Depth 20 -Compress }
}

function Assert-ContainedPath {
    param([string] $Candidate, [string] $Root)
    $rootFull = [IO.Path]::GetFullPath($Root).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $candidateFull = [IO.Path]::GetFullPath($Candidate)
    $comparison = Get-PortablePathComparison -Root $rootFull
    if (-not $candidateFull.StartsWith($rootFull + [IO.Path]::DirectorySeparatorChar, $comparison)) {
        throw 'Workset NEW path escapes its recorded staging root.'
    }
    $candidateFull
}

function Assert-NoReparsePath {
    param([string] $Path, [string] $Root)
    $rootFull = [IO.Path]::GetFullPath($Root)
    $currentPath = [IO.Path]::GetFullPath($Path)
    $comparison = Get-PortablePathComparison -Root $rootFull
    for ($depth = 0; $depth -lt 2048; $depth++) {
        $current = $null
        try {
            $current = Get-Item -LiteralPath $currentPath -Force -ErrorAction Stop
        }
        catch [Management.Automation.ItemNotFoundException] {
            if (Test-PortableReparseItem -Path $currentPath -Label 'Workset NEW localization' -TrustedRoot $rootFull) {
                throw 'Workset NEW localization path contains a symlink or reparse point.'
            }
            throw
        }
        catch {
            throw ('Unable to inspect Workset NEW localization physical containment component: {0}' -f $_.Exception.Message)
        }
        if (Test-PortableReparseItem -Path $currentPath -Item $current -Label 'Workset NEW localization' -TrustedRoot $rootFull) {
            throw 'Workset NEW localization path contains a symlink or reparse point.'
        }
        if ($currentPath.Equals($rootFull, $comparison)) { return }
        $parent = [IO.DirectoryInfo]::new($currentPath).Parent
        if ($null -eq $parent) { throw 'Unable to prove Workset NEW localization containment.' }
        $currentPath = $parent.FullName
    }
    throw 'Unable to prove Workset NEW localization containment within 2048 path components.'
}

function Assert-ApplyCoverage {
    param($Workset, [byte[]] $OutputBytes, [Collections.IDictionary] $ReviewedTerminologyEdit, [switch] $VerifyRecordedOutput, $BeforeDocument,
        [AllowNull()][byte[]] $RegistryOutputBytes)
    if (-not $Workset.new.Contains('coverage')) { return }
    $oldBytes = Get-LocalizationGitBlobBytes -WorkingDirectory $Workset.old.repositoryRoot -Object ($Workset.baseOid + ':' + $Workset.old.path) -HeartbeatAction $HeartbeatAction
    $inputBytes = [Convert]::FromBase64String($Workset.new.coverageInputBase64)
    if (-not [string]::Equals((Get-Sha256Bytes $oldBytes), $Workset.old.sha256) -or -not [string]::Equals((Get-Sha256Bytes $inputBytes), $Workset.new.sha256)) {
        throw 'Localization coverage source snapshot hash mismatch.'
    }
    $old = Get-LuaLocalizationDocument -Bytes $oldBytes -SourceId $Workset.sourceId -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $oldRegistryBytes
    $inputDocument = if ($null -ne $BeforeDocument) { $BeforeDocument } else {
        Get-LuaLocalizationDocument -Bytes $inputBytes -SourceId $Workset.sourceId -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $registryInputBytes
    }
    if (-not [string]::Equals([string]$inputDocument.sha256, [string]$Workset.new.sha256, [StringComparison]::Ordinal)) {
        throw 'Localization coverage source snapshot hash mismatch.'
    }
    if ($Workset.new.Contains('zhTwSidecar')) {
        $old.units = @($old.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
        $inputDocument.units = @($inputDocument.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
    }
    Set-LocalizationExecutionPair $old $inputDocument $oldBytes $inputBytes $dynamicList $LuaJitPath $LuaJitReceiptPath -GameSourceRoot $GameSourceRoot
    Assert-LocalizationExecutionGeneratedWorkset $Workset $old $inputDocument
    Assert-LocalizationSourceCoverage $Workset.old.coverage $old 'OLD' -DynamicList $dynamicList
    Assert-LocalizationSourceCoverage $Workset.new.coverage $inputDocument 'NEW' $old -DynamicList $dynamicList
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($unit in (@($old.units) + @($inputDocument.units))) { $null = $ids.Add($unit.unitId) }
    foreach ($document in @($old, $inputDocument)) {
        if ($document.Contains('executionGeneratedRows')) {
            foreach ($path in $document.executionGeneratedRows.Keys) {
                $generatedId = Get-LocalizationExecutionGeneratedUnitId $Workset.sourceId $path
                $null = $ids.Add($generatedId)
            }
        }
    }
    $reviewIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($unit in $Workset.units) { $null = $reviewIds.Add($unit.unitId) }
    if ($reviewIds.Count -ne $Workset.units.Count -or -not $ids.SetEquals($reviewIds)) {
        throw 'Localization source coverage unit inventory mismatch.'
    }
    if ($null -ne $OutputBytes) {
        $output = Get-LuaLocalizationDocument -Bytes $OutputBytes -SourceId $Workset.sourceId -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $RegistryOutputBytes
        Assert-LocalizationExecutionOutput $old $inputDocument $output $OutputBytes $dynamicList $LuaJitPath $LuaJitReceiptPath -GameSourceRoot $GameSourceRoot -Workset $Workset
        $outputCoverage = Get-LocalizationSourceCoverage $output $dynamicList $inputDocument
        Assert-LocalizationSourceCoverage $outputCoverage $output 'OUTPUT' $inputDocument -DynamicList $dynamicList
        $newCoverage = Get-LocalizationSourceCoverage $inputDocument $dynamicList $old
        $reviewSimplified = [string]::Equals($Workset['positionalLabelReview'], 'zh-cn-changes')
        Assert-LocalizationZhTwSurvival $old.units $inputDocument.units $output.units -Recorded $Workset.new.zhTwSurvival -ReviewSimplifiedChanges:$reviewSimplified -ReviewedTerminologyEdit $ReviewedTerminologyEdit -NewCoverage $newCoverage
        Assert-LocalizationWorksetPositionalOutput $inputDocument $output $Workset.units -ReviewSimplifiedChanges:$reviewSimplified
        $inputUnitsById = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        foreach ($unit in $inputDocument.units) { $inputUnitsById[[string]$unit.unitId] = $unit }
        $outputUnitsById = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        foreach ($unit in $output.units) { $outputUnitsById[[string]$unit.unitId] = $unit }
        foreach ($record in $Workset.units) {
            $unitId = [string]$record.unitId
            if (-not $inputUnitsById.ContainsKey($unitId) -or -not $outputUnitsById.ContainsKey($unitId)) { continue }
            $inputUnit = $inputUnitsById[$unitId]
            $outputUnit = $outputUnitsById[$unitId]
            $inputPostprocessed = $inputUnit.Contains('executionZhTwPostprocessed') -and [bool]$inputUnit.executionZhTwPostprocessed
            $outputPostprocessed = $outputUnit.Contains('executionZhTwPostprocessed') -and [bool]$outputUnit.executionZhTwPostprocessed
            if ($inputPostprocessed -or $outputPostprocessed) {
                $record.zhTwPostprocessed = $true
                $finalUnit = if ($outputPostprocessed) { $outputUnit } else { $inputUnit }
                if (-not $finalUnit.Contains('executionFinalZhTw') -or -not (Test-LocalizationExecutionSupportedValue $finalUnit.executionFinalZhTw)) {
                    throw "execution_survival_failed:$($record.key)"
                }
                $record.executionFinalZhTw = $finalUnit.executionFinalZhTw
            }
            else {
                $record.Remove('zhTwPostprocessed')
                $record.Remove('executionFinalZhTw')
            }
        }
        $Workset.immutableContractSha256 = Get-ImmutableWorksetContractSha256 -Workset $Workset
    }
    if ($VerifyRecordedOutput) {
        $plan = Get-LocalizationWorksetApplyPlan -Workset $Workset -Before $inputDocument -OriginalBytes $inputBytes `
            -TermEdit $ReviewedTerminologyEdit -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -EnemyRegistryBytes $registryInputBytes
        $registryCheck = if ($null -ne $RegistryOutputBytes) { @{ EnemyRegistryOutputBytes = $RegistryOutputBytes } } else { @{} }
        Assert-LocalizationWorksetApplyPlan -Plan $plan -Receipt $Workset.apply -OutputBytes $OutputBytes -HeartbeatAction $HeartbeatAction @registryCheck
    }
}

function Assert-ApplySidecarAbsent {
    param($Workset, $Document, [string] $StagingRoot, [string] $MainPath)

    $relativeSidecar = Get-LocalizationWorksetSidecarRelativePath -Document $Document -ModRelativePath ([string]$Workset.modRelativePath) `
        -MainRelativePath ([IO.Path]::GetRelativePath($StagingRoot, $MainPath).Replace('\', '/'))
    $evidence = $Workset.new['zhTwSidecar']
    if ($null -eq $evidence -or $evidence['absenceVerified'] -ne $true -or
        -not (Test-LocalizationWorksetStagedSidecarAbsent $StagingRoot $relativeSidecar)) {
        throw 'Localization sidecar evidence requires separate review before apply.'
    }
}

$luaJitInstallIntegrity = Get-LuaJitInstallIntegrity -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
if ($luaJitInstallIntegrity.reason) { throw "Localization source coverage BLOCKED: $($luaJitInstallIntegrity.reason). $($luaJitInstallIntegrity.actual)" }
$worksetFull = [IO.Path]::GetFullPath($WorksetPath)
if (-not [string]::Equals((Split-Path -Leaf $worksetFull), 'localization-workset.json') -or -not [string]::Equals((Split-Path -Leaf (Split-Path -Parent $worksetFull)), 'review-artifacts')) {
    throw 'WorksetPath must be review-artifacts/localization-workset.json.'
}
if (-not (Test-Path -LiteralPath $worksetFull -PathType Leaf)) { throw 'Localization workset does not exist.' }
$worksetRunRoot = Split-Path -Parent (Split-Path -Parent $worksetFull)
Assert-NoReparsePath -Path $worksetFull -Root $worksetRunRoot
$workset = Get-Content -LiteralPath $worksetFull -Raw | ConvertFrom-Json -AsHashtable
if ([int]$workset.schemaVersion -ne 1 -or [int]$workset.workflowSchemaVersion -ne 15) { throw 'Localization workset schema is unsupported.' }
if ([string]::IsNullOrWhiteSpace([string]$workset.immutableContractSha256) -or
    -not [string]::Equals((Get-ImmutableWorksetContractSha256 -Workset $workset), [string]$workset.immutableContractSha256)) {
    throw 'Localization workset immutable contract changed.'
}
# SYP-738: a workset without document-proof v2 coverage is refused before any read, plan or write.
Assert-LocalizationWorksetCoverageV2 -Workset $workset
if ([string]::Equals([string]$workset.status, 'blocked', [StringComparison]::OrdinalIgnoreCase) -or @($workset.units | Where-Object { [string]::Equals($_.action, 'BLOCKED') }).Count -gt 0) { throw 'Blocked localization workset cannot be applied.' }
foreach ($unit in @($workset.units)) {
    if (-not [string]::Equals([string]$unit.action, 'AI_REQUIRED') -and
        (-not [string]::Equals([string]$unit.reviewStatus, 'not-required') -or $null -ne $unit.suggestedZhTwExpression)) {
        throw ('Localization review fields were edited outside AI_REQUIRED: {0}' -f ([string]$unit.unitId))
    }
}
$dynamicList = Get-LocalizationWorksetDynamicList $workset
$moodNames = @(if ($null -ne $dynamicList -and $dynamicList.Contains('rows')) { $dynamicList.rows | ForEach-Object name })
$expectedStagingParent = [IO.Path]::GetFullPath((Join-Path $worksetRunRoot 'staging/localization-workset-input'))
$expectedStagingRoot = [IO.Path]::GetFullPath((Join-Path $expectedStagingParent (Split-Path -Leaf ([string]$workset.modRelativePath))))
$recordedStagingRoot = [IO.Path]::GetFullPath([string]$workset.new.root)
if (-not $recordedStagingRoot.Equals(
        $expectedStagingRoot, (Get-PortablePathComparison -Paths @($expectedStagingRoot, $recordedStagingRoot)))) {
    throw 'Workset NEW root differs from its fixed run-local staging path.'
}
$stagedPath = Assert-ContainedPath -Candidate ([string]$workset.new.path) -Root ([string]$workset.new.root)
if (-not (Test-Path -LiteralPath $stagedPath -PathType Leaf)) { throw 'Workset NEW localization file is missing.' }
Assert-NoReparsePath -Path $stagedPath -Root ([string]$workset.new.root)
if (-not @('lf', 'crlf').Contains([string]$workset.new.newline)) { throw 'Workset NEW localization newline style must be uniformly LF or CRLF.' }
$currentBytes = Read-FileBytesWithHeartbeat -Path $stagedPath
$currentSha = Get-Sha256Bytes -Bytes $currentBytes
# The Another Scoreboard enemy registry is the only other file a workset may write:
# its raw NEW bytes are bound in the workset and OLD comes from the base tree.
$registryPath = $null; $registryCurrentBytes = $null; $registryCurrentSha = $null; $registryInputBytes = $null; $oldRegistryBytes = $null
if ($workset.new.Contains('enemyRegistry')) {
    $registryPath = Assert-ContainedPath -Candidate ([string]$workset.new.enemyRegistry.path) -Root ([string]$workset.new.root)
    # A missing registry fails closed in the reparse check or the read below.
    Assert-NoReparsePath -Path $registryPath -Root ([string]$workset.new.root)
    if (-not @('lf', 'crlf').Contains([string]$workset.new.enemyRegistry.newline)) { throw 'Workset NEW enemy registry newline style must be uniformly LF or CRLF.' }
    $registryCurrentBytes = Read-FileBytesWithHeartbeat -Path $registryPath
    $registryCurrentSha = Get-Sha256Bytes -Bytes $registryCurrentBytes
    $registryInputBytes = [Convert]::FromBase64String([string]$workset.new.enemyRegistry.coverageInputBase64)
    if (-not [string]::Equals((Get-Sha256Bytes -Bytes $registryInputBytes), [string]$workset.new.enemyRegistry.sha256) -or
        $registryInputBytes.LongLength -ne [int64]$workset.new.enemyRegistry.size) {
        throw 'Workset NEW enemy registry evidence differs from its recorded hash.'
    }
}
if ($workset.old.Contains('enemyRegistry')) {
    $oldRegistryBytes = Get-LocalizationGitBlobBytes -WorkingDirectory $workset.old.repositoryRoot -Object ($workset.baseOid + ':' + $workset.old.enemyRegistry.path) -HeartbeatAction $HeartbeatAction
    if (-not [string]::Equals((Get-Sha256Bytes -Bytes $oldRegistryBytes), [string]$workset.old.enemyRegistry.sha256)) { throw 'Localization coverage source snapshot hash mismatch.' }
}
$terminologyRequested = @('TerminologyRequestPath', 'ExpectedNexusId', 'ExpectedMainFileId', 'NewPath',
    'RepositoryRoot', 'ExpectedBaseOid', 'ExpectedModRelativePath').Where({ $PSBoundParameters.ContainsKey($_) }).Count -gt 0
$terminology = $null
$originalBytes = $currentBytes
if ($terminologyRequested) {
    if (@($TerminologyRequestPath, $NewPath, $RepositoryRoot, $ExpectedBaseOid, $ExpectedModRelativePath).Where({
            [string]::IsNullOrWhiteSpace($_)
        }).Count -gt 0) {
        throw 'Reviewed terminology Apply requires the request, raw NEW path, repository, base OID, and MOD path together.'
    }
    $repositoryFull = [IO.Path]::GetFullPath($RepositoryRoot)
    $null = Assert-ContainedPath -Candidate $worksetRunRoot -Root $repositoryFull
    Assert-NoReparsePath -Path $worksetRunRoot -Root $repositoryFull
    Assert-NoReparsePath -Path $stagedPath -Root $worksetRunRoot
    $requestFull = Assert-ContainedPath -Candidate $TerminologyRequestPath -Root $worksetRunRoot
    $rawNewFull = Assert-ContainedPath -Candidate $NewPath -Root $worksetRunRoot
    Assert-NoReparsePath -Path $requestFull -Root $worksetRunRoot
    Assert-NoReparsePath -Path $rawNewFull -Root $worksetRunRoot
    $terminology = Get-ReviewedTerminologyContext -Workset $workset -RequestPath $requestFull -RawNewPath $rawNewFull `
        -RunRoot $worksetRunRoot -BaseOid $ExpectedBaseOid -ModRelativePath $ExpectedModRelativePath `
        -NexusId $ExpectedNexusId -MainFileId $ExpectedMainFileId
    Assert-LocalizationTranslationBinding -Binding $workset.translationBinding -RepositoryRoot $repositoryFull `
        -BaseOid $ExpectedBaseOid -ModRelativePath $workset.modRelativePath -HeartbeatAction $HeartbeatAction
    $originalBytes = Read-FileBytesWithHeartbeat -Path $rawNewFull
    if (-not [string]::Equals((Get-Sha256Bytes -Bytes $originalBytes), $terminology.newSha256)) {
        throw 'Reviewed terminology raw NEW evidence SHA-256 differs from the approved input.'
    }
}
$alreadyWritten = $false
$hasApplyReceipt = $workset.Contains('apply') -and $workset.apply
if (-not $hasApplyReceipt -and @('applying', 'applied').Contains($workset.status)) {
    throw 'Localization workset is missing its apply receipt.'
}
if ($hasApplyReceipt) {
    $recordedTerminology = $workset.apply.Contains('terminologyCorrection')
    if ($recordedTerminology -ne $terminologyRequested -or
        (-not $terminologyRequested -and @($workset.apply.edits | Where-Object { [string]::Equals($_.operation, 'TERMINOLOGY_REPLACE') }).Count -gt 0)) {
        throw 'Localization apply requires the same reviewed terminology request and evidence on retry.'
    }
    $applyStatus = if ($workset.apply.Contains('status')) { [string]$workset.apply.status } else { $null }
    if (-not @('pending', 'applied').Contains($applyStatus) -or
        -not [string]::Equals([string]$workset.apply.inputSha256, [string]$workset.new.sha256) -or
        -not [string]::Equals([string]$workset.apply.reviewContractSha256, (Get-ReviewWorksetContractSha256 -Workset $workset)) -or
        [string]$workset.apply.outputSha256 -cnotmatch '\A[0-9a-f]{64}\z' -or
        ($terminologyRequested -and [string]::Equals($applyStatus, 'pending') -and -not [string]::Equals($workset.status, 'applying')) -or
        [int64]$workset.apply.outputSize -lt 0) {
        throw 'Localization workset apply receipt is malformed.'
    }
    $alreadyWritten = [string]::Equals($currentSha, [string]$workset.apply.outputSha256)
    if ($null -ne $registryPath) {
        # The registry is written before the main file, so a main file written with edits implies a
        # written registry. A main file without edits is at its output hash before either write.
        $registryReceipt = $workset.apply['enemyRegistry']
        $mainHasEdits = -not [string]::Equals([string]$workset.apply.inputSha256, [string]$workset.apply.outputSha256)
        if ($null -eq $registryReceipt -or -not @([string]$registryReceipt.inputSha256, [string]$registryReceipt.outputSha256).Contains($registryCurrentSha) -or
            ($alreadyWritten -and $mainHasEdits -and -not [string]::Equals($registryCurrentSha, [string]$registryReceipt.outputSha256))) {
            throw 'Workset NEW enemy registry SHA-256 differs from both sides of its pending apply receipt.'
        }
        # The apply is complete only when both files are at their output hashes.
        if (-not [string]::Equals($registryCurrentSha, [string]$registryReceipt.outputSha256)) { $alreadyWritten = $false }
    }
    if ($alreadyWritten) {
        if ($currentBytes.LongLength -ne [int64]$workset.apply.outputSize) {
            throw 'Workset applied output size differs from its pending receipt.'
        }
        if ($workset.new.Contains('zhTwSidecar')) {
            $appliedDocument = Get-LuaLocalizationDocument -Bytes $currentBytes -DisplayPath $stagedPath -SourceId ([string]$workset.sourceId) -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $registryCurrentBytes
            if ($LuaJitReceiptPath) { Assert-LuaJitScanIntegrity $appliedDocument }
            Assert-ApplySidecarAbsent $workset $appliedDocument $recordedStagingRoot $stagedPath
        }
        if ([string]::Equals($applyStatus, 'applied') -and -not [string]::Equals([string]$workset.status, 'applied')) {
            throw 'Localization workset status differs from its applied receipt.'
        }
        if (-not $terminologyRequested) {
            if ($workset.new.Contains('coverage')) {
                Assert-ApplyCoverage $workset $currentBytes -VerifyRecordedOutput -RegistryOutputBytes $registryCurrentBytes
            } else {
                $legacyBytes = Get-LocalizationWorksetLegacyInput -Workset $workset -CurrentBytes $currentBytes -CurrentSha256 $currentSha `
                    -RunRoot $worksetRunRoot -ReadBytes { param($path) Read-FileBytesWithHeartbeat -Path $path } -HeartbeatAction $HeartbeatAction
                $legacyInput = Get-LuaLocalizationDocument -Bytes $legacyBytes -SourceId $workset.sourceId -HeartbeatAction $HeartbeatAction `
                    -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
                if ($LuaJitReceiptPath) { Assert-LuaJitScanIntegrity $legacyInput }
                if ($workset.new.Contains('zhTwSidecar')) {
                    $legacyInput.units = @($legacyInput.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
                }
                $plan = Get-LocalizationWorksetApplyPlan -Workset $workset -Before $legacyInput -OriginalBytes $legacyBytes `
                    -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
                Assert-LocalizationWorksetApplyPlan -Plan $plan -Receipt $workset.apply -OutputBytes $currentBytes -HeartbeatAction $HeartbeatAction
            }
            if ([string]::Equals($applyStatus, 'pending')) {
                Assert-NoReparsePath -Path $worksetFull -Root $worksetRunRoot
                $workset.apply.status = 'applied'
                $workset.status = 'applied'
                Write-AtomicJson -Path $worksetFull -Value $workset
            }
            Write-Result -Value ([ordered]@{ result = 'passed'; coverageAssurance = if ($workset.new.Contains('coverage')) { 'document-proof-v2' } else { 'legacy-no-document-proof' }; status = 'applied'; idempotent = $true; path = $stagedPath; sha256 = $currentSha; editCount = @($workset.apply.edits).Count; worksetSha256 = Get-FileSha256 -Path $worksetFull })
            return
        }
    }
    elseif (-not [string]::Equals($applyStatus, 'pending') -or -not [string]::Equals($currentSha, [string]$workset.apply.inputSha256)) {
        throw 'Workset NEW localization SHA-256 differs from both sides of its pending apply receipt.'
    }
}
if (-not $alreadyWritten -and -not [string]::Equals($currentSha, [string]$workset.new.sha256)) { throw 'Workset NEW localization SHA-256 changed before apply.' }
if (-not $hasApplyReceipt -and $null -ne $registryPath -and -not [string]::Equals($registryCurrentSha, [string]$workset.new.enemyRegistry.sha256)) {
    throw 'Workset NEW enemy registry SHA-256 changed before apply.'
}
$reviewedLocator = if ($terminologyRequested) { $terminology.terminologyCorrection }
$before = Get-LuaLocalizationDocument -Bytes $originalBytes -DisplayPath $stagedPath -SourceId ([string]$workset.sourceId) -HeartbeatAction $HeartbeatAction -ReviewedLocator $reviewedLocator -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $registryInputBytes
if ($LuaJitReceiptPath) { Assert-LuaJitScanIntegrity $before }
Assert-ApplyCoverage $workset -BeforeDocument $before
if ($workset.new.Contains('zhTwSidecar') -or $before.Contains('zhTwSidecarPath')) {
    Assert-ApplySidecarAbsent $workset $before $recordedStagingRoot $stagedPath
    $before.units = @($before.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
}
Assert-LocalizationWorksetPassthroughCoverage -Prefixes $before['gameLocalizedPassthroughPrefixes'] `
    -Units (@($before.units) + @($workset.units | ForEach-Object { $_.old }))
$termEdit = $null
if ($terminologyRequested) {
    $oldObject = "${ExpectedBaseOid}^{commit}:" + $workset.old.path
    $oldBytes = Get-LocalizationGitBlobBytes -WorkingDirectory $repositoryFull -Object $oldObject -HeartbeatAction $HeartbeatAction
    $oldDocument = Get-LuaLocalizationDocument -Bytes $oldBytes -DisplayPath $workset.old.path -SourceId $workset.sourceId -HeartbeatAction $HeartbeatAction -ReviewedLocator $reviewedLocator -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $oldRegistryBytes
    if ($LuaJitReceiptPath) { Assert-LuaJitScanIntegrity $oldDocument }
    Assert-LocalizationDocumentMetadata -Document $oldDocument -Expected $workset.old -Label 'OLD metadata differs from the immutable base blob'
    Assert-LocalizationDocumentMetadata -Document $before -Expected $workset.new -Label 'NEW metadata differs from raw NEW evidence'
    $termEdit = Get-ReviewedTerminologyEdit -Request $terminology -Workset $workset -OldDocument $oldDocument -NewDocument $before -NewBytes $originalBytes
    if ($alreadyWritten) { Assert-ApplyCoverage $workset $currentBytes -ReviewedTerminologyEdit $termEdit -RegistryOutputBytes $registryCurrentBytes }
}
$plan = Get-LocalizationWorksetApplyPlan -Workset $workset -Before $before -OriginalBytes $originalBytes -TermEdit $termEdit `
    -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -EnemyRegistryBytes $registryInputBytes
if ($alreadyWritten) {
    $registryCheck = if ($null -ne $registryCurrentBytes) { @{ EnemyRegistryOutputBytes = $registryCurrentBytes } } else { @{} }
    Assert-LocalizationWorksetApplyPlan -Plan $plan -Receipt $workset.apply -OutputBytes $currentBytes -HeartbeatAction $HeartbeatAction @registryCheck
}
$updatedBytes = [byte[]]$plan.bytes
$updatedRegistryBytes = $null
if ($plan.Contains('enemyRegistry')) { $updatedRegistryBytes = [byte[]]$plan.enemyRegistry.bytes }
$after = Get-LuaLocalizationDocument -Bytes $updatedBytes -DisplayPath $stagedPath -SourceId ([string]$workset.sourceId) -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodNames $moodNames -EnemyRegistryBytes $updatedRegistryBytes
if ($LuaJitReceiptPath) { Assert-LuaJitScanIntegrity $after }
Assert-ApplyCoverage $workset $updatedBytes -ReviewedTerminologyEdit $termEdit -RegistryOutputBytes $updatedRegistryBytes
if ($null -ne $updatedRegistryBytes -and ([bool]$after.enemyRegistry.bom -ne [bool]$workset.new.enemyRegistry.bom -or
        -not [string]::Equals([string]$after.enemyRegistry.newline, [string]$workset.new.enemyRegistry.newline))) {
    throw 'Localization apply changed the immutable NEW enemy registry BOM or newline style.'
}
if ([bool]$after.bom -ne [bool]$workset.new.bom -or -not [string]::Equals([string]$after.newline, [string]$workset.new.newline)) {
    throw 'Localization apply changed the immutable NEW BOM or newline style.'
}
$afterById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
foreach ($unit in @($after.units)) { $afterById[[string]$unit.unitId] = $unit }
foreach ($beforeUnit in @($before.units)) {
    if (-not $afterById.ContainsKey([string]$beforeUnit.unitId)) { throw ('Localization apply removed a non-deleted unit: {0}' -f $beforeUnit.unitId) }
    $afterUnit = $afterById[[string]$beforeUnit.unitId]
    if (-not [string]::Equals([string]$beforeUnit.sourceExpression.canonical, [string]$afterUnit.sourceExpression.canonical)) {
        throw ('Localization apply changed a non-zh-tw source expression: {0}' -f $beforeUnit.unitId)
    }
}
foreach ($entry in $plan.expectedZhTw.GetEnumerator()) {
    $afterUnit = $afterById[[string]$entry.Key]
    $actual = if ($null -ne $afterUnit.zhTwExpression) { [string]$afterUnit.zhTwExpression.canonical } else { $null }
    if (-not [string]::Equals($actual, $entry.Value)) { throw ('Localization apply produced an unexpected zh-tw expression: {0}' -f $entry.Key) }
}

$serializedEdits = $plan.edits
$pendingApply = [ordered]@{
    status = 'pending'
    inputSha256 = Get-Sha256Bytes -Bytes $originalBytes
    reviewContractSha256 = Get-ReviewWorksetContractSha256 -Workset $workset
    outputSha256 = $plan.sha256
    outputSize = $updatedBytes.LongLength
    edits = $serializedEdits
}
if ($plan.Contains('enemyRegistry')) { $pendingApply.enemyRegistry = Get-LocalizationEnemyRegistryReceipt -Plan $plan }
if ($terminologyRequested) {
    $pendingApply.terminologyCorrection = New-ReviewedTerminologyEvidence -Request $terminology -Workset $workset -Edit $serializedEdits[-1]
}
if ($hasApplyReceipt) {
    $pendingApply.status = $applyStatus
    $pendingApplyJson = $pendingApply | ConvertTo-Json -Depth 40 -Compress
    if (-not [string]::Equals(($workset.apply | ConvertTo-Json -Depth 40 -Compress), $pendingApplyJson)) {
        throw 'Recovered localization apply plan differs from its recorded receipt.'
    }
}
else {
    $workset.status = 'applying'
    $workset.apply = $pendingApply
    Assert-NoReparsePath -Path $worksetFull -Root $worksetRunRoot
    Write-AtomicJson -Path $worksetFull -Value $workset
}
if ($null -ne $registryPath -and -not [string]::Equals($registryCurrentSha, [string]$workset.apply.enemyRegistry.outputSha256)) {
    # Write the registry before the main file; a retry resumes from either side of the receipt.
    Assert-NoReparsePath -Path $registryPath -Root ([string]$workset.new.root)
    Write-AtomicBytes -Path $registryPath -Bytes $updatedRegistryBytes -ExpectedPriorSha256 $null -RunRoot $worksetRunRoot
}
if ($null -ne $registryPath -and -not [string]::Equals((Get-FileSha256 -Path $registryPath), [string]$workset.apply.enemyRegistry.outputSha256)) {
    throw 'Localization apply enemy registry output changed at the write boundary.'
}
if (-not $alreadyWritten) {
    Assert-NoReparsePath -Path $stagedPath -Root ([string]$workset.new.root)
    $expectedPriorSha = if ($terminologyRequested) { $currentSha }
    Write-AtomicBytes -Path $stagedPath -Bytes $updatedBytes -ExpectedPriorSha256 $expectedPriorSha -RunRoot $worksetRunRoot
}
if (-not [string]::Equals((Get-FileSha256 -Path $stagedPath), [string]$workset.apply.outputSha256)) { throw 'Localization apply output changed at the write boundary.' }
if ([string]::Equals($workset.apply.status, 'pending')) {
    $workset.status = 'applied'
    $workset.apply.status = 'applied'
    Assert-NoReparsePath -Path $worksetFull -Root $worksetRunRoot
    Write-AtomicJson -Path $worksetFull -Value $workset
}
$result = [ordered]@{ result = 'passed'; coverageAssurance = if ($workset.new.Contains('coverage')) { 'document-proof-v2' } else { 'legacy-no-document-proof' }; status = 'applied'; idempotent = $alreadyWritten; path = $stagedPath; sha256 = $workset.apply.outputSha256; editCount = $serializedEdits.Count; worksetSha256 = Get-FileSha256 -Path $worksetFull }
if ($terminologyRequested) { $result.terminologyCorrection = $pendingApply.terminologyCorrection }
Write-Result -Value $result
