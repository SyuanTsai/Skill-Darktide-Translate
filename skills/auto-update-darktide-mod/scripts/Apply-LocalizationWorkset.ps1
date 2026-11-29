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
    [string] $ExpectedModRelativePath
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
            if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $ExpectedPriorSha256) {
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

function ConvertTo-NewlineStyle {
    param([string] $Text, [string] $NewlineStyle)
    if ($NewlineStyle -notin @('lf', 'crlf')) { throw 'Workset NEW localization newline style must be uniformly LF or CRLF.' }
    $normalized = $Text -replace ([string][char]13 + [string][char]10 + '|' + [string][char]13 + '|' + [string][char]10), [string][char]10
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
        $start = [int64]$edit.startByte; $length = [int64]$edit.lengthByte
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

function Assert-ApplyCoverage {
    param($Workset, [byte[]] $OutputBytes, [Collections.IDictionary] $ReviewedTerminologyEdit)
    if (-not $Workset.new.Contains('coverage')) { return }
    $oldBytes = Get-LocalizationGitBlobBytes -WorkingDirectory $Workset.old.repositoryRoot -Object ($Workset.baseOid + ':' + $Workset.old.path) -HeartbeatAction $HeartbeatAction
    $inputBytes = [Convert]::FromBase64String($Workset.new.coverageInputBase64)
    if ((Get-Sha256Bytes $oldBytes) -cne $Workset.old.sha256 -or (Get-Sha256Bytes $inputBytes) -cne $Workset.new.sha256) {
        throw 'Localization coverage source snapshot hash mismatch.'
    }
    $old = Get-LuaLocalizationDocument -Bytes $oldBytes -SourceId $Workset.sourceId -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -MoodNames $moodNames
    $inputDocument = Get-LuaLocalizationDocument -Bytes $inputBytes -SourceId $Workset.sourceId -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -MoodNames $moodNames
    if ($Workset.new.Contains('zhTwSidecar')) {
        $old.units = @($old.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
        $inputDocument.units = @($inputDocument.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
    }
    Assert-LocalizationSourceCoverage $Workset.old.coverage $old 'OLD' -DynamicList $dynamicList
    Assert-LocalizationSourceCoverage $Workset.new.coverage $inputDocument 'NEW' $old -DynamicList $dynamicList
    $ids = @(@($old.units) + @($inputDocument.units) | ForEach-Object unitId | Sort-Object -CaseSensitive -Unique)
    $reviewIds = @($Workset.units | ForEach-Object unitId | Sort-Object -CaseSensitive -Unique)
    if ($reviewIds.Count -ne $Workset.units.Count -or
        ($ids | ConvertTo-Json -Compress) -cne ($reviewIds | ConvertTo-Json -Compress)) { throw 'Localization source coverage unit inventory mismatch.' }
    if ($null -ne $OutputBytes) {
        $output = Get-LuaLocalizationDocument -Bytes $OutputBytes -SourceId $Workset.sourceId -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -MoodNames $moodNames
        $outputCoverage = Get-LocalizationSourceCoverage $output $dynamicList $inputDocument
        Assert-LocalizationSourceCoverage $outputCoverage $output 'OUTPUT' $inputDocument -DynamicList $dynamicList
        $newCoverage = Get-LocalizationSourceCoverage $inputDocument $dynamicList $old
        $reviewSimplified = $Workset['positionalLabelReview'] -ceq 'zh-cn-changes'
        Assert-LocalizationZhTwSurvival $old.units $inputDocument.units $output.units -Recorded $Workset.new.zhTwSurvival -ReviewSimplifiedChanges:$reviewSimplified -ReviewedTerminologyEdit $ReviewedTerminologyEdit -NewCoverage $newCoverage
        Assert-LocalizationWorksetPositionalOutput $inputDocument $output $Workset.units -ReviewSimplifiedChanges:$reviewSimplified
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

$worksetFull = [IO.Path]::GetFullPath($WorksetPath)
if ((Split-Path -Leaf $worksetFull) -cne 'localization-workset.json' -or (Split-Path -Leaf (Split-Path -Parent $worksetFull)) -cne 'review-artifacts') {
    throw 'WorksetPath must be review-artifacts/localization-workset.json.'
}
if (-not (Test-Path -LiteralPath $worksetFull -PathType Leaf)) { throw 'Localization workset does not exist.' }
$worksetRunRoot = Split-Path -Parent (Split-Path -Parent $worksetFull)
Assert-NoReparsePath -Path $worksetFull -Root $worksetRunRoot
$workset = Get-Content -LiteralPath $worksetFull -Raw | ConvertFrom-Json -AsHashtable
if ([int]$workset.schemaVersion -ne 1 -or [int]$workset.workflowSchemaVersion -ne 15) { throw 'Localization workset schema is unsupported.' }
if ([string]::IsNullOrWhiteSpace([string]$workset.immutableContractSha256) -or
    (Get-ImmutableWorksetContractSha256 -Workset $workset) -cne [string]$workset.immutableContractSha256) {
    throw 'Localization workset immutable contract changed.'
}
if ([string]$workset.status -eq 'blocked' -or @($workset.units | Where-Object { $_.action -ceq 'BLOCKED' }).Count -gt 0) { throw 'Blocked localization workset cannot be applied.' }
foreach ($unit in @($workset.units)) {
    if ([string]$unit.action -cne 'AI_REQUIRED' -and
        ([string]$unit.reviewStatus -cne 'not-required' -or $null -ne $unit.suggestedZhTwExpression)) {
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
if ([string]$workset.new.newline -notin @('lf', 'crlf')) { throw 'Workset NEW localization newline style must be uniformly LF or CRLF.' }
$currentBytes = Read-FileBytesWithHeartbeat -Path $stagedPath
$currentSha = Get-Sha256Bytes -Bytes $currentBytes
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
    if ((Get-Sha256Bytes -Bytes $originalBytes) -cne $terminology.newSha256) {
        throw 'Reviewed terminology raw NEW evidence SHA-256 differs from the approved input.'
    }
}
$alreadyWritten = $false
$hasApplyReceipt = $workset.Contains('apply') -and $workset.apply
if (-not $hasApplyReceipt -and $workset.status -cin @('applying', 'applied')) {
    throw 'Localization workset is missing its apply receipt.'
}
if ($hasApplyReceipt) {
    $recordedTerminology = $workset.apply.Contains('terminologyCorrection')
    if ($recordedTerminology -ne $terminologyRequested -or
        (-not $terminologyRequested -and @($workset.apply.edits | Where-Object { $_.operation -ceq 'TERMINOLOGY_REPLACE' }).Count -gt 0)) {
        throw 'Localization apply requires the same reviewed terminology request and evidence on retry.'
    }
    $applyStatus = if ($workset.apply.Contains('status')) { [string]$workset.apply.status } else { $null }
    if ($applyStatus -cnotin @('pending', 'applied') -or
        [string]$workset.apply.inputSha256 -cne [string]$workset.new.sha256 -or
        [string]$workset.apply.reviewContractSha256 -cne (Get-ReviewWorksetContractSha256 -Workset $workset) -or
        [string]$workset.apply.outputSha256 -cnotmatch '\A[0-9a-f]{64}\z' -or
        ($terminologyRequested -and $applyStatus -ceq 'pending' -and $workset.status -cne 'applying') -or
        [int64]$workset.apply.outputSize -lt 0) {
        throw 'Localization workset apply receipt is malformed.'
    }
    $alreadyWritten = $currentSha -ceq [string]$workset.apply.outputSha256
    if ($alreadyWritten) {
        if ($currentBytes.LongLength -ne [int64]$workset.apply.outputSize) {
            throw 'Workset applied output size differs from its pending receipt.'
        }
        if ($workset.new.Contains('zhTwSidecar')) {
            $appliedDocument = Get-LuaLocalizationDocument -Bytes $currentBytes -DisplayPath $stagedPath -SourceId ([string]$workset.sourceId) -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -MoodNames $moodNames
            Assert-ApplySidecarAbsent $workset $appliedDocument $recordedStagingRoot $stagedPath
        }
        if ($applyStatus -ceq 'applied' -and [string]$workset.status -cne 'applied') {
            throw 'Localization workset status differs from its applied receipt.'
        }
        if (-not $terminologyRequested) {
            Assert-ApplyCoverage $workset $currentBytes
            if ($applyStatus -ceq 'pending') {
                Assert-NoReparsePath -Path $worksetFull -Root $worksetRunRoot
                $workset.apply.status = 'applied'
                $workset.status = 'applied'
                Write-AtomicJson -Path $worksetFull -Value $workset
            }
            Write-Result -Value ([ordered]@{ result = 'passed'; coverageAssurance = if ($workset.new.Contains('coverage')) { 'document-proof-v2' } else { 'legacy-no-document-proof' }; status = 'applied'; idempotent = $true; path = $stagedPath; sha256 = $currentSha; editCount = @($workset.apply.edits).Count; worksetSha256 = Get-FileSha256 -Path $worksetFull })
            return
        }
    }
    elseif ($applyStatus -cne 'pending' -or $currentSha -cne [string]$workset.apply.inputSha256) {
        throw 'Workset NEW localization SHA-256 differs from both sides of its pending apply receipt.'
    }
}
if (-not $alreadyWritten -and $currentSha -cne [string]$workset.new.sha256) { throw 'Workset NEW localization SHA-256 changed before apply.' }
$reviewedLocator = if ($terminologyRequested) { $terminology.terminologyCorrection }
$before = Get-LuaLocalizationDocument -Bytes $originalBytes -DisplayPath $stagedPath -SourceId ([string]$workset.sourceId) -HeartbeatAction $HeartbeatAction -ReviewedLocator $reviewedLocator -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -MoodNames $moodNames
Assert-ApplyCoverage $workset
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
    $oldDocument = Get-LuaLocalizationDocument -Bytes $oldBytes -DisplayPath $workset.old.path -SourceId $workset.sourceId -HeartbeatAction $HeartbeatAction -ReviewedLocator $reviewedLocator -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -MoodNames $moodNames
    Assert-LocalizationDocumentMetadata -Document $oldDocument -Expected $workset.old -Label 'OLD metadata differs from the immutable base blob'
    Assert-LocalizationDocumentMetadata -Document $before -Expected $workset.new -Label 'NEW metadata differs from raw NEW evidence'
    $termEdit = Get-ReviewedTerminologyEdit -Request $terminology -Workset $workset -OldDocument $oldDocument -NewDocument $before -NewBytes $originalBytes
    if ($alreadyWritten) { Assert-ApplyCoverage $workset $currentBytes -ReviewedTerminologyEdit $termEdit }
}
$beforeById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
foreach ($unit in @($before.units)) {
    if ($unit.blockedReason) { throw "Localization apply found a blocked NEW unit: $($unit.unitId) ($($unit.blockedReason))" }
    $beforeById[[string]$unit.unitId] = $unit
}
$sharedOffsets = Get-LocalizationWorksetSharedTableOffsets -Units @($before.units)
$edits = [Collections.Generic.List[object]]::new()
$expectedZhTw = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
Assert-LocalizationWorksetSharedRestorationCoverage -ParsedUnits $before.units -ReviewedUnits $workset.units
$restoredSharedOffsets = [Collections.Generic.HashSet[long]]::new()
$positionalIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($insert in @(Get-LocalizationWorksetPositionalInsertions -ParsedUnits $before.units -ReviewedUnits $workset.units `
        -ReviewSimplifiedChanges:($workset['positionalLabelReview'] -ceq 'zh-cn-changes'))) {
    Invoke-Heartbeat
    $edits.Add((New-Edit -Start $insert.startByte -Length 0 -Replacement ([Text.Encoding]::UTF8.GetBytes($insert.text)) -UnitId $insert.unitId -Operation 'INSERT'))
    if ($null -ne $insert.literal) {
        $null = $positionalIds.Add($insert.unitId)
        $expectedZhTw[$insert.unitId] = $insert.literal
    }
}
foreach ($unit in @($workset.units)) {
    if ($positionalIds.Contains([string]$unit.unitId)) { continue }
    $action = [string]$unit.action
    if ($action -cne 'AI_REQUIRED' -and
        ([string]$unit.reviewStatus -cne 'not-required' -or $null -ne $unit.suggestedZhTwExpression)) {
        throw ('Localization review fields were edited outside AI_REQUIRED: {0}' -f ([string]$unit.unitId))
    }
    if ($action -in @('NONE', 'ACCEPT_REMOVAL')) { continue }
    if ($action -eq 'BLOCKED') { throw ('Blocked localization unit cannot be applied: {0}' -f ([string]$unit.unitId)) }
    if ($null -eq $unit.new) { throw ('Localization action requires a NEW unit: {0}' -f ([string]$unit.unitId)) }
    $currentUnit = $beforeById[[string]$unit.unitId]
    if ($null -eq $currentUnit) { throw ('Localization unit is missing from NEW bytes: {0}' -f ([string]$unit.unitId)) }
    $shared = $null -ne $currentUnit.tableOpenByte -and $sharedOffsets.Contains([long]$currentUnit.tableOpenByte)
    $writeBlockReason = Get-LocalizationWorksetWriteBlockReason -Action $action -OldUnit $unit.old -NewUnit $currentUnit -SharedNewTable:$shared -Review $unit
    if ($currentUnit.blockedReason -or $writeBlockReason) {
        $reason = if ($currentUnit.blockedReason) { $currentUnit.blockedReason } else { $writeBlockReason }
        throw ('Localization unit requires separate review before editing generated bytes: {0} ({1})' -f ([string]$unit.unitId), $reason)
    }
    $target = $null
    if ($action -eq 'RESTORE_OLD_ZH_TW') {
        $target = if ($null -ne $unit.old.zhTwExpression) {
            [ordered]@{ raw = ConvertTo-NewlineStyle -Text ([string]$unit.old.zhTwExpression.raw) -NewlineStyle ([string]$workset.new.newline); canonical = [string]$unit.old.zhTwExpression.canonical }
        }
        else { $null }
    }
    elseif ($action -eq 'AI_REQUIRED') {
        if ([string]$unit.reviewStatus -ceq 'preserved' -and $null -eq $unit.suggestedZhTwExpression) { continue }
        if ([string]$unit.reviewStatus -cne 'approved') { throw ('AI_REQUIRED localization unit is not approved: {0}' -f ([string]$unit.unitId)) }
        $normalizedExpression = ConvertTo-NewlineStyle -Text ([string]$unit.suggestedZhTwExpression) -NewlineStyle ([string]$workset.new.newline)
        $target = Test-SafeLuaExpression -Expression $normalizedExpression
        if (-not (Test-LuaNonStringTokenSequence -Source ([string]$currentUnit.sourceExpression.raw) -Translation $target.raw)) {
            throw ('AI_REQUIRED localization expression token structure differs from NEW English: {0}' -f ([string]$unit.unitId))
        }
    }
    else { throw "Unsupported localization workset action: $action" }

    if ($null -eq $target -and $null -ne $currentUnit.zhTwExpression) {
        foreach ($edit in Get-RemovalEdits -Expression $currentUnit.zhTwExpression -Bytes $originalBytes -UnitId ([string]$unit.unitId)) { $edits.Add($edit) }
        $expectedZhTw[[string]$unit.unitId] = $null
    }
    elseif ($null -ne $target -and $null -ne $currentUnit.zhTwExpression) {
        $replacement = [Text.UTF8Encoding]::new($false, $true).GetBytes([string]$target.raw)
        $edits.Add((New-Edit -Start ([int64]$currentUnit.zhTwExpression.startByte) -Length ([int64]$currentUnit.zhTwExpression.lengthByte) -Replacement $replacement -UnitId ([string]$unit.unitId) -Operation 'REPLACE'))
        $expectedZhTw[[string]$unit.unitId] = [string]$target.canonical
    }
    elseif ($null -ne $target) {
        $insertionNewline = if ($workset.new.newline -ceq 'crlf') { [string][char]13 + [string][char]10 } else { [string][char]10 }
        if (-not $shared -or $restoredSharedOffsets.Add([long]$currentUnit.tableOpenByte)) {
            $edits.Add((Get-InsertionEdit -Unit $currentUnit -Expression ([string]$target.raw) -Bytes $originalBytes -Newline $insertionNewline))
        }
        $expectedZhTw[[string]$unit.unitId] = [string]$target.canonical
    }
}

if ($terminologyRequested) {
    $edits.Add((New-Edit -Start $termEdit.startByte -Length $termEdit.lengthByte -Replacement $termEdit.replacement -UnitId $termEdit.unitId -Operation $termEdit.operation))
    $expectedZhTw[$termEdit.unitId] = (Test-SafeLuaExpression -Expression ([Text.Encoding]::UTF8.GetString($termEdit.replacement))).canonical
}

$updatedBytes = Invoke-ByteEdits -Bytes $originalBytes -Edits @($edits)
$after = Get-LuaLocalizationDocument -Bytes $updatedBytes -DisplayPath $stagedPath -SourceId ([string]$workset.sourceId) -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -MoodNames $moodNames
Assert-ApplyCoverage $workset $updatedBytes -ReviewedTerminologyEdit $termEdit
if ([bool]$after.bom -ne [bool]$workset.new.bom -or [string]$after.newline -cne [string]$workset.new.newline) {
    throw 'Localization apply changed the immutable NEW BOM or newline style.'
}
$afterById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
foreach ($unit in @($after.units)) { $afterById[[string]$unit.unitId] = $unit }
foreach ($beforeUnit in @($before.units)) {
    if (-not $afterById.ContainsKey([string]$beforeUnit.unitId)) { throw ('Localization apply removed a non-deleted unit: {0}' -f $beforeUnit.unitId) }
    $afterUnit = $afterById[[string]$beforeUnit.unitId]
    if ([string]$beforeUnit.sourceExpression.canonical -cne [string]$afterUnit.sourceExpression.canonical) {
        throw ('Localization apply changed a non-zh-tw source expression: {0}' -f $beforeUnit.unitId)
    }
}
foreach ($entry in $expectedZhTw.GetEnumerator()) {
    $afterUnit = $afterById[[string]$entry.Key]
    $actual = if ($null -ne $afterUnit.zhTwExpression) { [string]$afterUnit.zhTwExpression.canonical } else { $null }
    if ($actual -cne $entry.Value) { throw ('Localization apply produced an unexpected zh-tw expression: {0}' -f $entry.Key) }
}

$serializedEdits = @($edits | ForEach-Object {
    Invoke-Heartbeat
    $oldBytes = [byte[]]::new([int64]$_.lengthByte)
    if ($oldBytes.Length -gt 0) {
        Copy-ByteRangeWithHeartbeat -Source $originalBytes -SourceOffset ([int64]$_.startByte) `
            -Destination $oldBytes -DestinationOffset 0 -Count $oldBytes.Length
    }
    [ordered]@{
        unitId = $_.unitId
        operation = $_.operation
        startByte = $_.startByte
        lengthByte = $_.lengthByte
        oldSha256 = Get-Sha256Bytes -Bytes $oldBytes
        replacementBase64 = [Convert]::ToBase64String([byte[]]$_.replacement)
        replacementSha256 = $_.replacementSha256
    }
})
$pendingApply = [ordered]@{
    status = 'pending'
    inputSha256 = Get-Sha256Bytes -Bytes $originalBytes
    reviewContractSha256 = Get-ReviewWorksetContractSha256 -Workset $workset
    outputSha256 = Get-Sha256Bytes -Bytes $updatedBytes
    outputSize = $updatedBytes.LongLength
    edits = $serializedEdits
}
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
if (-not $alreadyWritten) {
    Assert-NoReparsePath -Path $stagedPath -Root ([string]$workset.new.root)
    $expectedPriorSha = if ($terminologyRequested) { $currentSha }
    Write-AtomicBytes -Path $stagedPath -Bytes $updatedBytes -ExpectedPriorSha256 $expectedPriorSha -RunRoot $worksetRunRoot
}
if ((Get-FileSha256 -Path $stagedPath) -cne [string]$workset.apply.outputSha256) { throw 'Localization apply output changed at the write boundary.' }
if ($workset.apply.status -ceq 'pending') {
    $workset.status = 'applied'
    $workset.apply.status = 'applied'
    Assert-NoReparsePath -Path $worksetFull -Root $worksetRunRoot
    Write-AtomicJson -Path $worksetFull -Value $workset
}
$result = [ordered]@{ result = 'passed'; coverageAssurance = if ($workset.new.Contains('coverage')) { 'document-proof-v2' } else { 'legacy-no-document-proof' }; status = 'applied'; idempotent = $alreadyWritten; path = $stagedPath; sha256 = $workset.apply.outputSha256; editCount = $serializedEdits.Count; worksetSha256 = Get-FileSha256 -Path $worksetFull }
if ($terminologyRequested) { $result.terminologyCorrection = $pendingApply.terminologyCorrection }
Write-Result -Value $result
