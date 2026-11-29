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
    [long] $ExpectedMainFileId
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

function Write-ByteRangeWithHeartbeat {
    param([IO.Stream] $Destination, [byte[]] $Bytes, [int64] $Offset, [int64] $Count)
    for ($written = [int64]0; $written -lt $Count; $written += 1MB) {
        $chunk = [int][Math]::Min([int64]1MB, $Count - $written)
        $Destination.Write($Bytes, [int]($Offset + $written), $chunk)
        Invoke-Heartbeat
    }
}

function Copy-ByteRangeWithHeartbeat {
    param(
        [byte[]] $Source,
        [int64] $SourceOffset,
        [byte[]] $Destination,
        [int64] $DestinationOffset,
        [int64] $Count
    )
    for ($copied = [int64]0; $copied -lt $Count; $copied += 1MB) {
        $chunk = [int64][Math]::Min([int64]1MB, $Count - $copied)
        [Array]::Copy($Source, $SourceOffset + $copied, $Destination, $DestinationOffset + $copied, $chunk)
        Invoke-Heartbeat
    }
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
    $rootFull = if ($rawRoot -ceq [IO.Path]::GetPathRoot($rawRoot)) { $rawRoot } else { $rawRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) }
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
    $blockedReason = if ($null -ne $NewUnit -and -not [string]::IsNullOrWhiteSpace([string]$NewUnit.blockedReason)) { [string]$NewUnit.blockedReason }
        elseif ($null -ne $OldUnit -and -not [string]::IsNullOrWhiteSpace([string]$OldUnit.blockedReason)) { [string]$OldUnit.blockedReason }
        else { $null }
    $oldSource = if ($null -ne $OldUnit) { Get-CanonicalExpression -Expression $OldUnit.sourceExpression } else { $null }
    $newSource = if ($null -ne $NewUnit) { Get-CanonicalExpression -Expression $NewUnit.sourceExpression } else { $null }
    $oldZhTw = if ($null -ne $OldUnit) { Get-CanonicalExpression -Expression $OldUnit.zhTwExpression } else { $null }
    $newZhTw = if ($null -ne $NewUnit) { Get-CanonicalExpression -Expression $NewUnit.zhTwExpression } else { $null }
    if (-not [string]::IsNullOrWhiteSpace($blockedReason)) { return [ordered]@{ changeType = 'blocked'; action = 'BLOCKED'; blockedReason = $blockedReason } }
    if ($null -eq $NewUnit) { return [ordered]@{ changeType = 'deleted_key'; action = 'ACCEPT_REMOVAL'; blockedReason = $null } }
    if (Test-LocalizationWorksetPositionalAppend $NewUnit) {
        return Get-LocalizationWorksetPositionalDecision -OldUnit $OldUnit -NewUnit $NewUnit -ReviewSimplifiedChanges:$ReviewSimplifiedChanges
    }
    if ([bool]$NewUnit.sourceExpression.isFullyLocaleResolvedExpression -and $null -eq $oldZhTw -and $null -eq $newZhTw) { return [ordered]@{ changeType = 'localized_source'; action = 'NONE'; blockedReason = $null } }
    if ($null -eq $OldUnit) { return [ordered]@{ changeType = 'new_key'; action = 'AI_REQUIRED'; blockedReason = $null } }
    if ($null -eq $oldZhTw -and $null -eq $newZhTw) { return [ordered]@{ changeType = 'missing_zh_tw'; action = 'AI_REQUIRED'; blockedReason = $null } }
    if ($oldSource -ceq $newSource -and $oldZhTw -ceq $newZhTw) { return [ordered]@{ changeType = 'unchanged'; action = 'NONE'; blockedReason = $null } }
    if ($oldSource -ceq $newSource) { return [ordered]@{ changeType = 'zh_tw_only_changed'; action = 'RESTORE_OLD_ZH_TW'; blockedReason = $null } }
    if ($oldZhTw -ceq $newZhTw) { return [ordered]@{ changeType = 'source_changed_translation_unchanged'; action = 'AI_REQUIRED'; blockedReason = $null } }
    [ordered]@{ changeType = 'source_and_translation_changed'; action = 'AI_REQUIRED'; blockedReason = $null }
}

function ConvertTo-NewlineStyle {
    param([string] $Text, [string] $NewlineStyle)
    if ($NewlineStyle -notin @('lf', 'crlf')) { throw 'Workset NEW localization newline style must be uniformly LF or CRLF.' }
    $normalized = $Text -replace (([string][char]13 + [string][char]10 + '|' + [string][char]13 + '|' + [string][char]10)), ([string][char]10)
    if ($NewlineStyle -ceq 'crlf') { return $normalized.Replace([string][char]10, ([string][char]13 + [string][char]10)) }
    $normalized
}

function Test-SafeLuaExpression {
    param([string] $Expression)
    if ([string]::IsNullOrWhiteSpace($Expression)) { throw 'Approved zh-tw expression cannot be empty.' }
    $trimmed = $Expression.Trim()
    $wrapper = "return { unit = { en = $trimmed } }"
    $document = Get-LuaLocalizationDocument -Bytes ([Text.UTF8Encoding]::new($false, $true).GetBytes($wrapper)) -DisplayPath '<approved-expression>' -SourceId 'expression-check' -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath
    if (@($document.units).Count -ne 1 -or $document.units[0].sourceExpression.raw -cne $trimmed) {
        throw 'Approved zh-tw expression escapes a single Lua field value.'
    }
    [ordered]@{ raw = $trimmed; canonical = $document.units[0].sourceExpression.canonical }
}

function New-Edit {
    param([int64] $Start, [int64] $Length, [byte[]] $Replacement, [string] $UnitId, [string] $Operation)
    [ordered]@{
        startByte = $Start
        lengthByte = $Length
        replacement = $Replacement
        replacementSha256 = Get-Sha256Bytes -Bytes $Replacement
        unitId = $UnitId
        operation = $Operation
    }
}

function Get-RemovalEdits {
    param([Collections.IDictionary] $Expression, [byte[]] $Bytes, [string] $UnitId)
    $edits = [Collections.Generic.List[object]]::new()
    $fieldStart = [int64]$Expression.fieldStartByte
    $fieldLength = [int64]$Expression.fieldLengthByte
    if ([int64]$Expression.separatorLengthByte -gt 0) {
        $edits.Add((New-Edit -Start $fieldStart -Length $fieldLength -Replacement ([byte[]]::new(0)) -UnitId $UnitId -Operation (([char[]](82, 69, 77, 79, 86, 69)) -join '')))
        return @($edits)
    }
    $cursor = $fieldStart - 1
    while ($cursor -ge 0 -and $Bytes[$cursor] -in @(9, 10, 13, 32)) {
        if (($cursor -band 0xFFFFF) -eq 0) { Invoke-Heartbeat }
        $cursor--
    }
    if ($cursor -ge 0 -and $Bytes[$cursor] -in @(44, 59)) {
        $edits.Add((New-Edit -Start $cursor -Length 1 -Replacement ([byte[]]::new(0)) -UnitId $UnitId -Operation 'REMOVE_SEPARATOR'))
    }
    $edits.Add((New-Edit -Start $fieldStart -Length $fieldLength -Replacement ([byte[]]::new(0)) -UnitId $UnitId -Operation (([char[]](82, 69, 77, 79, 86, 69)) -join '')))
    @($edits)
}

function Get-InsertionEdit {
    param([Collections.IDictionary] $Unit, [string] $Expression, [byte[]] $Bytes, [string] $Newline)
    if ($null -eq $Unit.sourceExpression) { throw 'Cannot insert zh-tw without a stable en source field.' }
    $tableClose = [int64]$Unit.tableCloseByte
    $tableOpen = [int64]$Unit.tableOpenByte
    $multiline = $false
    for ($index = $tableOpen; $index -lt $tableClose; $index++) {
        if (($index -band 0xFFFFF) -eq 0) { Invoke-Heartbeat }
        if ($Bytes[$index] -eq 10) { $multiline = $true; break }
    }
    if ($multiline) {
        $sourceStart = [int64]$Unit.sourceExpression.fieldStartByte
        $lineStart = $sourceStart - 1
        while ($lineStart -ge 0 -and $Bytes[$lineStart] -ne 10) {
            if (($lineStart -band 0xFFFFF) -eq 0) { Invoke-Heartbeat }
            $lineStart--
        }
        $indentLength = $sourceStart - ($lineStart + 1)
        $indent = if ($indentLength -gt 0) { [Text.Encoding]::UTF8.GetString($Bytes, $lineStart + 1, $indentLength) } else { '' }
        if ($indent -notmatch '^[\t ]*$') { throw 'Unable to derive safe localization field indentation.' }
        $replacementText = $Newline + $indent + '["zh-tw"] = ' + $Expression + ','
    }
    else {
        $replacementText = ' ["zh-tw"] = ' + $Expression + ','
    }
    New-Edit -Start ($tableOpen + 1) -Length 0 -Replacement ([Text.UTF8Encoding]::new($false, $true).GetBytes($replacementText)) -UnitId ([string]$Unit.unitId) -Operation 'INSERT'
}

function Invoke-ByteEdits {
    param([byte[]] $Bytes, [object[]] $Edits)
    $ordered = @($Edits | Sort-Object { [int64]$_.startByte } -Descending)
    $previousStart = [int64]$Bytes.LongLength
    $result = $Bytes
    foreach ($edit in $ordered) {
        $start = [int64]$edit.startByte
        $length = [int64]$edit.lengthByte
        if ($start -lt 0 -or $length -lt 0 -or ($start + $length) -gt $previousStart -or ($start + $length) -gt $result.LongLength) {
            throw 'Localization workset edits overlap or escape NEW bytes.'
        }
        $memory = [IO.MemoryStream]::new()
        try {
            if ($start -gt 0) { Write-ByteRangeWithHeartbeat -Destination $memory -Bytes $result -Offset 0 -Count $start }
            $replacement = [byte[]]$edit.replacement
            if ($replacement.Length -gt 0) { Write-ByteRangeWithHeartbeat -Destination $memory -Bytes $replacement -Offset 0 -Count $replacement.Length }
            $tailStart = $start + $length
            if ($tailStart -lt $result.LongLength) {
                Write-ByteRangeWithHeartbeat -Destination $memory -Bytes $result -Offset $tailStart -Count ($result.LongLength - $tailStart)
            }
            $updated = $memory.ToArray()
        }
        finally { $memory.Dispose() }
        $result = $updated
        $previousStart = $start
    }
    $result
}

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
        (Split-Path -Leaf $newFull) -cne 'new.lua' -or (Split-Path -Leaf $mergedFull) -cne 'merged.lua') {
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
if ([int]$workset.schemaVersion -ne 1 -or [int]$workset.workflowSchemaVersion -ne 15 -or [string]$workset.status -cne 'applied') {
    throw 'Localization workset is not an applied Schema 15 artifact.'
}
if ([string]::IsNullOrWhiteSpace([string]$workset.immutableContractSha256) -or
    (Get-ImmutableWorksetContractSha256 -Workset $workset) -cne [string]$workset.immutableContractSha256) {
    throw 'Localization workset immutable contract changed.'
}
if ($workset.generatorVersion -eq 2 -and $bindingValueCount -ne 3) {
    throw 'Version 2 translation binding verification requires the immutable OLD verification inputs.'
}
if ($bindingValueCount -eq 3) {
    $normalizedExpectedModPath = $ExpectedModRelativePath.Replace('\', '/').Trim('/')
    if ([string]$workset.baseOid -cne $ExpectedBaseOid -or [string]$workset.modRelativePath -cne $normalizedExpectedModPath) {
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
if (-not $workset.Contains('apply') -or -not $workset.apply -or [string]$workset.apply.status -cne 'applied') {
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
$applyKeys = @($workset.apply.Keys | Sort-Object)
if (($applyKeys -join ',') -cne $expectedApplyKeys -or
    [string]$workset.apply.reviewContractSha256 -cne (Get-ReviewWorksetContractSha256 -Workset $workset)) {
    throw 'Localization workset apply receipt fields are malformed.'
}

$newBytes = Read-FileBytesWithHeartbeat -Path $newFull
$mergedBytes = Read-FileBytesWithHeartbeat -Path $mergedFull
if ((Get-Sha256Bytes -Bytes $newBytes) -cne [string]$workset.new.sha256 -or
    (Get-Sha256Bytes -Bytes $newBytes) -cne [string]$workset.apply.inputSha256) {
    throw 'Raw NEW localization evidence differs from the workset input.'
}
$dynamicList = Get-LocalizationWorksetDynamicList $workset
$moodNames = @(if ($null -ne $dynamicList -and $dynamicList.Contains('rows')) { $dynamicList.rows | ForEach-Object name })
$reviewedLocator = if ($terminologyRequested) { $terminology.terminologyCorrection }
$before = Get-LuaLocalizationDocument -Bytes $newBytes -DisplayPath $newFull -SourceId ([string]$workset.sourceId) -HeartbeatAction $HeartbeatAction -ReviewedLocator $reviewedLocator -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -MoodNames $moodNames
$sidecarProof = $workset.new.Contains('zhTwSidecar') -or $before.Contains('zhTwSidecarPath')
$oldDocument = $null
$oldById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
if ($bindingValueCount -eq 3) {
    $oldObject = if ($terminologyRequested) { "${ExpectedBaseOid}^{commit}:" + $workset.old.path }
        else { [string]::Concat($ExpectedBaseOid, [char]58, [string]$workset.old.path) }
    $oldBytes = Get-LocalizationGitBlobBytes -WorkingDirectory $repositoryFull -Object $oldObject -HeartbeatAction $HeartbeatAction
    $oldDocument = Get-LuaLocalizationDocument -Bytes $oldBytes -DisplayPath ([string]$workset.old.path) -SourceId ([string]$workset.sourceId) -HeartbeatAction $HeartbeatAction -ReviewedLocator $reviewedLocator -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -MoodNames $moodNames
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
        if ((Get-Sha256Bytes $coverageOld) -cne $workset.old.sha256) { throw 'Localization coverage OLD snapshot hash mismatch.' }
        $oldDocument = Get-LuaLocalizationDocument -Bytes $coverageOld -SourceId $workset.sourceId -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -MoodNames $moodNames
    }
    Assert-LocalizationSourceCoverage $workset.old.coverage $oldDocument 'OLD' -DynamicList $dynamicList
    Assert-LocalizationSourceCoverage $workset.new.coverage $before 'NEW' $oldDocument -DynamicList $dynamicList
    $survivalOutput = Get-LuaLocalizationDocument -Bytes $mergedBytes -SourceId $workset.sourceId -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -MoodNames $moodNames
    $outputCoverage = Get-LocalizationSourceCoverage $survivalOutput $dynamicList $before
    Assert-LocalizationSourceCoverage $outputCoverage $survivalOutput 'OUTPUT' $before -DynamicList $dynamicList
    $newCoverage = Get-LocalizationSourceCoverage $before $dynamicList $oldDocument
    $reviewSimplified = $workset['positionalLabelReview'] -ceq 'zh-cn-changes'
    Assert-LocalizationZhTwSurvival $oldDocument.units $before.units $survivalOutput.units -Recorded $workset.new.zhTwSurvival -ReviewSimplifiedChanges:$reviewSimplified -ReviewedTerminologyEdit $termEdit -NewCoverage $newCoverage
}
$oldUnits = if ($null -ne $oldDocument) { $oldDocument.units }
Assert-LocalizationWorksetPassthroughCoverage -Prefixes (@($oldPrefixes) + @($before['gameLocalizedPassthroughPrefixes'])) `
    -Units (@($oldUnits) + @($before.units))
$beforeById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
foreach ($unit in @($before.units)) { $beforeById[[string]$unit.unitId] = $unit }
if ($null -ne $oldDocument) { foreach ($unit in @($oldDocument.units)) { $oldById[[string]$unit.unitId] = $unit } }
$sharedOffsets = Get-LocalizationWorksetSharedTableOffsets -Units @($before.units)
Assert-LocalizationDocumentMetadata -Document $before -Expected $workset.new -Label 'NEW metadata differs from raw NEW evidence'
$expectedIdentityIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($unit in @($before.units)) { $null = $expectedIdentityIds.Add([string]$unit.unitId) }
if ($bindingValueCount -eq 3) { foreach ($unit in @($oldDocument.units)) { $null = $expectedIdentityIds.Add([string]$unit.unitId) } }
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
foreach ($name in @('unchanged', 'localized_source', 'missing_zh_tw', 'zh_tw_only_changed', 'source_changed_translation_unchanged', 'source_and_translation_changed', 'new_key', 'deleted_key', 'blocked')) {
    $classificationCounts[$name] = 0
}
foreach ($unit in @($workset.units)) {
    $unitId = [string]$unit.unitId
    $parsedNew = if ($beforeById.ContainsKey($unitId)) { $beforeById[$unitId] } else { $null }
    $parsedOld = if ($bindingValueCount -eq 3 -and $oldById.ContainsKey($unitId)) { $oldById[$unitId] } elseif ($bindingValueCount -eq 0) { $unit.old } else { $null }
    $includeNewZhCn = $null -ne $unit.new -and $unit.new.Contains('positionalZhCnValue')
    $includeOldZhCn = $null -ne $unit.old -and $unit.old.Contains('positionalZhCnValue')
    if ((Get-UnitSnapshotJson -Unit $unit.new -IncludePositionalZhCnValue:$includeNewZhCn) -cne
        (Get-UnitSnapshotJson -Unit $parsedNew -IncludePositionalZhCnValue:$includeNewZhCn) -or
        ($bindingValueCount -eq 3 -and (Get-UnitSnapshotJson -Unit $unit.old -IncludePositionalZhCnValue:$includeOldZhCn) -cne
        (Get-UnitSnapshotJson -Unit $parsedOld -IncludePositionalZhCnValue:$includeOldZhCn))) {
        throw "Localization workset unit snapshot differs from independently parsed OLD or NEW bytes: $unitId"
    }
    $identity = if ($null -ne $parsedNew) { $parsedNew } else { $parsedOld }
    if ($null -eq $identity -or [string]$unit.sourceId -cne [string]$identity.sourceId -or
        [string]$unit.containerPath -cne [string]$identity.containerPath -or [string]$unit.key -cne [string]$identity.key -or
        [int]$unit.occurrence -ne [int]$identity.occurrence) {
        throw "Localization workset unit identity differs from independently parsed bytes: $unitId"
    }
    $classification = Get-ExpectedClassification -OldUnit $parsedOld -NewUnit $parsedNew `
        -ReviewSimplifiedChanges:($workset['positionalLabelReview'] -ceq 'zh-cn-changes')
    $shared = $null -ne $parsedNew -and $null -ne $parsedNew.tableOpenByte -and $sharedOffsets.Contains([long]$parsedNew.tableOpenByte)
    $writeBlockReason = Get-LocalizationWorksetWriteBlockReason -Action $classification.action -OldUnit $parsedOld -NewUnit $parsedNew -SharedNewTable:$shared -Review $unit
    if ($writeBlockReason) {
        throw "Localization receipt includes a generated unit requiring separate review: $unitId ($writeBlockReason)"
    }
    if ([string]$unit.changeType -cne [string]$classification.changeType -or [string]$unit.action -cne [string]$classification.action -or
        [string]$unit.blockedReason -cne [string]$classification.blockedReason) {
        throw "Localization workset classification or action differs from OLD and NEW bytes: $unitId"
    }
    $classificationCounts[[string]$classification.changeType]++
}
$countKeys = @($workset.counts.Keys | Sort-Object)
if (($countKeys -join ',') -cne 'blocked,deleted_key,localized_source,missing_zh_tw,new_key,source_and_translation_changed,source_changed_translation_unchanged,unchanged,zh_tw_only_changed') {
    throw 'Localization workset classification counts are malformed.'
}
foreach ($name in $classificationCounts.Keys) {
    if ([int]$workset.counts[$name] -ne [int]$classificationCounts[$name]) {
        throw "Localization workset classification count differs from independent classification: $name"
    }
}
$expectedEdits = [Collections.Generic.List[object]]::new()
Assert-LocalizationWorksetSharedRestorationCoverage -ParsedUnits $before.units -ReviewedUnits $workset.units
$restoredSharedOffsets = [Collections.Generic.HashSet[long]]::new()
$positionalIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$generatedZhTw = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
foreach ($insert in @(Get-LocalizationWorksetPositionalInsertions -ParsedUnits $before.units -ReviewedUnits $workset.units `
        -ReviewSimplifiedChanges:($workset['positionalLabelReview'] -ceq 'zh-cn-changes'))) {
    Invoke-Heartbeat
    $expectedEdits.Add((New-Edit -Start $insert.startByte -Length 0 -Replacement ([Text.Encoding]::UTF8.GetBytes($insert.text)) -UnitId $insert.unitId -Operation 'INSERT'))
    if ($null -ne $insert.literal) {
        $null = $positionalIds.Add($insert.unitId)
        $generatedZhTw[$insert.unitId] = $insert.literal
    }
}
foreach ($unit in @($workset.units)) {
    if ($positionalIds.Contains([string]$unit.unitId)) { continue }
    $action = [string]$unit.action
    if ($action -cne 'AI_REQUIRED' -and
        ([string]$unit.reviewStatus -cne 'not-required' -or $null -ne $unit.suggestedZhTwExpression)) {
        throw ('Localization review fields were edited outside AI_REQUIRED: {0}' -f ([string]($unit.unitId)))
    }
    if ($action -in @('NONE', 'ACCEPT_REMOVAL')) { continue }
    if ($action -eq 'BLOCKED') { throw ('Blocked localization unit cannot have an apply receipt: {0}' -f ([string]($unit.unitId))) }
    if ($null -eq $unit.new) { throw ('Localization action requires a NEW unit: {0}' -f ([string]($unit.unitId))) }
    $currentUnit = $beforeById[[string]$unit.unitId]
    if ($null -eq $currentUnit) { throw ('Localization unit is missing from raw NEW bytes: {0}' -f ([string]($unit.unitId))) }
    if ($action -ceq 'RESTORE_OLD_ZH_TW') {
        $target = if ($null -ne $unit.old.zhTwExpression) {
            [ordered]@{
                raw = ConvertTo-NewlineStyle -Text ([string]$unit.old.zhTwExpression.raw) -NewlineStyle ([string]$workset.new.newline)
                canonical = [string]$unit.old.zhTwExpression.canonical
            }
        }
        else { $null }
    }
    elseif ($action -ceq 'AI_REQUIRED') {
        if ([string]$unit.reviewStatus -ceq 'preserved' -and $null -eq $unit.suggestedZhTwExpression) { continue }
        if ([string]$unit.reviewStatus -cne 'approved') { throw ('AI_REQUIRED localization unit is not approved: {0}' -f ([string]($unit.unitId))) }
        $normalized = ConvertTo-NewlineStyle -Text ([string]$unit.suggestedZhTwExpression) -NewlineStyle ([string]$workset.new.newline)
        $target = Test-SafeLuaExpression -Expression $normalized
        if (-not (Test-LuaNonStringTokenSequence -Source ([string]$currentUnit.sourceExpression.raw) -Translation $target.raw)) {
            throw ('AI_REQUIRED localization expression token structure differs from NEW English: {0}' -f ([string]$unit.unitId))
        }
    }
    else { throw "Unsupported localization workset action: $action" }

    if ($null -eq $target -and $null -ne $currentUnit.zhTwExpression) {
        foreach ($edit in Get-RemovalEdits -Expression $currentUnit.zhTwExpression -Bytes $newBytes -UnitId ([string]$unit.unitId)) { $expectedEdits.Add($edit) }
    }
    elseif ($null -ne $target -and $null -ne $currentUnit.zhTwExpression) {
        $replacement = [Text.UTF8Encoding]::new($false, $true).GetBytes([string]$target.raw)
        $expectedEdits.Add((New-Edit -Start ([int64]$currentUnit.zhTwExpression.startByte) -Length ([int64]$currentUnit.zhTwExpression.lengthByte) -Replacement $replacement -UnitId ([string]$unit.unitId) -Operation 'REPLACE'))
    }
    elseif ($null -ne $target) {
        if ($sharedOffsets.Contains([long]$currentUnit.tableOpenByte)) {
            $generatedZhTw[[string]$unit.unitId] = [string]$target.raw
        }
        if (-not $sharedOffsets.Contains([long]$currentUnit.tableOpenByte) -or $restoredSharedOffsets.Add([long]$currentUnit.tableOpenByte)) {
            $expectedEdits.Add((Get-InsertionEdit -Unit $currentUnit -Expression ([string]$target.raw) -Bytes $newBytes -Newline $(if ($workset.new.newline -ceq 'crlf') { ([string][char]13 + [string][char]10) } else { [string][char]10 })))
        }
    }
}

if ($terminologyRequested) {
    $expectedEdits.Add((New-Edit -Start $termEdit.startByte -Length $termEdit.lengthByte -Replacement $termEdit.replacement -UnitId $termEdit.unitId -Operation $termEdit.operation))
}
$expectedReceiptEdits = @($expectedEdits | ForEach-Object {
    Invoke-Heartbeat
    $oldBytes = [byte[]]::new([int64]$_.lengthByte)
    if ($oldBytes.Length -gt 0) {
        Copy-ByteRangeWithHeartbeat -Source $newBytes -SourceOffset ([int64]$_.startByte) `
            -Destination $oldBytes -DestinationOffset 0 -Count $oldBytes.Length
    }
    [ordered]@{
        unitId = [string]$_.unitId
        operation = [string]$_.operation
        startByte = [int64]$_.startByte
        lengthByte = [int64]$_.lengthByte
        oldSha256 = Get-Sha256Bytes -Bytes $oldBytes
        replacementBase64 = [Convert]::ToBase64String([byte[]]$_.replacement)
        replacementSha256 = [string]$_.replacementSha256
    }
})
$actualReceiptEdits = @($workset.apply.edits)
if ($actualReceiptEdits.Count -ne $expectedReceiptEdits.Count) { throw 'Localization apply receipt differs from the deterministic edit plan.' }
for ($index = 0; $index -lt $expectedReceiptEdits.Count; $index++) {
    if (($index -band 0x3FF) -eq 0) { Invoke-Heartbeat }
    $actual = $actualReceiptEdits[$index]
    $expected = $expectedReceiptEdits[$index]
    $actualKeys = @($actual.Keys | Sort-Object)
    if (($actualKeys -join ',') -cne 'lengthByte,oldSha256,operation,replacementBase64,replacementSha256,startByte,unitId' -or
        [string]$actual.unitId -cne [string]$expected.unitId -or
        [string]$actual.operation -cne [string]$expected.operation -or
        [int64]$actual.startByte -ne [int64]$expected.startByte -or
        [int64]$actual.lengthByte -ne [int64]$expected.lengthByte -or
        [string]$actual.oldSha256 -cne [string]$expected.oldSha256 -or
        [string]$actual.replacementBase64 -cne [string]$expected.replacementBase64 -or
        [string]$actual.replacementSha256 -cne [string]$expected.replacementSha256) {
        throw 'Localization apply receipt differs from the deterministic edit plan.'
    }
}

$termEvidence = $null
if ($terminologyRequested) {
    $termEvidence = New-ReviewedTerminologyEvidence -Request $terminology -Workset $workset -Edit $expectedReceiptEdits[-1]
    if (-not [string]::Equals((ConvertTo-Json -InputObject $workset.apply.terminologyCorrection -Depth 20 -Compress),
            (ConvertTo-Json -InputObject $termEvidence -Depth 20 -Compress))) {
        throw 'Reviewed terminology receipt evidence differs from the independently reconstructed request and edit.'
    }
}
$expectedMergedBytes = Invoke-ByteEdits -Bytes $newBytes -Edits @($expectedEdits)
$expectedMergedSha = Get-Sha256Bytes -Bytes $expectedMergedBytes
if ($mergedBytes.LongLength -ne $expectedMergedBytes.LongLength -or
    (Get-Sha256Bytes -Bytes $mergedBytes) -cne $expectedMergedSha -or
    [string]$workset.apply.outputSha256 -cne $expectedMergedSha -or
    [int64]$workset.apply.outputSize -ne $expectedMergedBytes.LongLength) {
    throw 'Merged localization evidence differs from the deterministic edit plan.'
}
if ($terminologyRequested -and
    (Get-Sha256Bytes -Bytes (Read-FileBytesWithHeartbeat -Path $stagedOutput)) -cne $expectedMergedSha) {
    throw 'Reviewed terminology staged output differs from the deterministic edit plan.'
}

if ($generatedZhTw.Count -gt 0) {
    $merged = Get-LuaLocalizationDocument -Bytes $mergedBytes -DisplayPath $mergedFull -SourceId ([string]$workset.sourceId) -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -MoodNames $moodNames
    foreach ($unit in $merged.units) {
        if (-not $generatedZhTw.ContainsKey([string]$unit.unitId)) { continue }
        if ($unit.blockedReason -or $null -eq $unit.zhTwExpression -or
            [string]$unit.zhTwExpression.raw -cne $generatedZhTw[$unit.unitId]) {
            throw 'Merged localization does not prove the expected generated zh-tw output.'
        }
        $null = $generatedZhTw.Remove($unit.unitId)
    }
    if ($generatedZhTw.Count) { throw 'Merged localization omits an expected generated zh-tw output.' }
}

$result = [ordered]@{
    result = 'passed'
    coverageAssurance = if ($workset.new.Contains('coverage')) { 'document-proof-v2' } else { 'legacy-no-document-proof' }
    worksetPath = $worksetFull
    inputSha256 = Get-Sha256Bytes -Bytes $newBytes
    outputSha256 = $expectedMergedSha
    editCount = $expectedReceiptEdits.Count
}
if ($terminologyRequested) { $result.terminologyCorrection = $termEvidence }
if ($PassThru) { $result } else { $result | ConvertTo-Json -Depth 10 -Compress }
