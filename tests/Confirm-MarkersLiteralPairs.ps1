# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
# Offline, read-only replay of the SYP-743 Markers M1/M2 scan on the original Nexus 447 packages.
# No LuaJIT, compiler double, Lua execution, network or write outside -OutputPath is used.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $OldArchivePath,
    [Parameter(Mandatory)][string] $ControlArchivePath,
    [Parameter(Mandatory)][string] $NewArchivePath,
    [Parameter(Mandatory)][string] $ModsOldPath,
    [string] $ScriptsRoot = (Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'),
    [string] $OutputPath
)

$ErrorActionPreference = 'Stop'
$ScriptsRoot = (Resolve-Path -LiteralPath $ScriptsRoot).Path
Import-Module (Join-Path $ScriptsRoot 'LuaLocalizationScanner.psm1') -Force
Import-Module (Join-Path $ScriptsRoot 'LocalizationCoverage.psm1') -Force
$member = 'markers_aio/scripts/mods/markers_aio/markers_aio_localization.lua'
$inputs = [ordered]@{
    '10089-2.17.2' = @{ path = $OldArchivePath; sha256 = 'a3f3f4ad126bfb20238a4d2242c46dde019b5851994b37c3bbd62754e36d7a98' }
    '10229-2.17.7' = @{ path = $ControlArchivePath; sha256 = '83169ce29c4f95dca8cded6f5975408bf262b26cc96d4af127c7e21bfc7f86f9' }
    '10384-2.18.0' = @{ path = $NewArchivePath; sha256 = '70aecf1216a2e2924efcf285ee68e5bd908689c3b5c8c2ede0d022e28aa81c85' }
}

function Read-MarkersArchive {
    param([string] $Path, [string] $Sha256)
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $Sha256) { throw "Unexpected archive: $Path" }
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $members = [ordered]@{}
        $localization = $null
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName -notmatch '^markers_aio/' -or $entry.FullName -match '(^|/)\.\.(/|$)|[:\\\x00-\x1f]') { throw "Unexpected member: $($entry.FullName)" }
            if ($entry.FullName.EndsWith('/')) { continue }
            $stream = $entry.Open(); $buffer = [IO.MemoryStream]::new()
            try { $stream.CopyTo($buffer) } finally { $stream.Dispose() }
            $bytes = $buffer.ToArray()
            $members[$entry.FullName] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
            if ($entry.FullName -ceq $member) { $localization = $bytes }
        }
        [pscustomobject]@{ members = $members; localization = $localization }
    } finally { $zip.Dispose() }
}

function Get-MarkersSummary {
    param($Document)
    $blocked = @($Document.units | Where-Object blockedReason)
    $byReason = [ordered]@{}
    foreach ($group in ($blocked | Group-Object { [string]$_.blockedReason } | Sort-Object Name)) { $byReason[$group.Name] = $group.Count }
    [ordered]@{
        localizationSha256 = $Document.sha256
        unitCount = $Document.units.Count
        blockedUnitCount = $blocked.Count
        blockedByReason = $byReason
        literalPairsUnitCount = @($Document.units | Where-Object { $_.generatedBinding -and $_.generatedBinding.kind -ceq 'literal-pairs-loop' -and -not $_.blockedReason }).Count
        uncoveredLanguageFieldCount = @($Document.sourceInventory.languageFieldsOutsideUnits).Count
        documentReasonCount = @($Document.documentBlockedReasons).Count
        technicalBlock = ($blocked.Count + @($Document.documentBlockedReasons).Count) -gt 0
    }
}

$archives = [ordered]@{}
$documents = [ordered]@{}
foreach ($version in $inputs.Keys) {
    $archives[$version] = Read-MarkersArchive $inputs[$version].path $inputs[$version].sha256
    $documents[$version] = Get-LuaLocalizationDocument -Bytes $archives[$version].localization -SourceId 'markers_aio'
}
$modsBytes = [IO.File]::ReadAllBytes($ModsOldPath)
$modsBlob = (& git hash-object -- $ModsOldPath).Trim()
if ($modsBlob -cne 'ba2938bba888e1618faff9acb3833a9c95d933d3') { throw 'Unexpected Mods OLD localization blob.' }
$modsOld = Get-LuaLocalizationDocument -Bytes $modsBytes -SourceId 'markers_aio'

$new = $documents['10384-2.18.0']
$pairs = @($new.units | Where-Object { $_.generatedBinding -and $_.generatedBinding.kind -ceq 'literal-pairs-loop' })
$survival = @(Get-LocalizationZhTwSurvival @($modsOld.units | Where-Object { -not $_.blockedReason }) @($new.units | Where-Object { -not $_.blockedReason }))
$pairsIds = [Collections.Generic.HashSet[string]]::new([string[]]@($pairs.unitId), [StringComparer]::Ordinal)
$control = $archives['10229-2.17.7'].members
$after = $archives['10384-2.18.0'].members
[ordered]@{
    method = 'Original ZIP bytes; scanner without LuaJIT (syntax_unverified, execution_unavailable); no compiler double.'
    versions = [ordered]@{
        '10089-2.17.2' = Get-MarkersSummary $documents['10089-2.17.2']
        'mods-887f6f6' = Get-MarkersSummary $modsOld
        '10229-2.17.7' = Get-MarkersSummary $documents['10229-2.17.7']
        '10384-2.18.0' = Get-MarkersSummary $new
    }
    controlLocalizationEqual = $documents['10229-2.17.7'].sha256 -ceq $new.sha256
    controlChangedMembers = @($after.Keys | Where-Object { $control.Contains($_) -and $control[$_] -cne $after[$_] } | Sort-Object)
    newPairsOutputs = @($pairs | ForEach-Object {
        [ordered]@{ key = $_.key; blockedReason = $_.blockedReason; prefix = $_.generatedBinding.prefix; sourceKey = $_.generatedBinding.sourceKey
            source = $_.sourceExpression.raw; zhTw = if ($_.zhTwExpression) { $_.zhTwExpression.raw } }
    })
    pairsGuardBlocks = @($new.units | Where-Object blockedReason -CEQ 'generated_pairs_key_collision_unproven' | ForEach-Object key)
    modsToNewSurvival = @($survival | Where-Object { $pairsIds.Contains($_.unitId) } | Group-Object { [string]$_.reason } | Sort-Object Name |
        ForEach-Object { [ordered]@{ reason = $_.Name; count = $_.Count; keys = @($_.Group.key) } })
    newDocumentReasons = @($new.documentBlockedReasons)
} | ConvertTo-Json -Depth 8 | ForEach-Object {
    if ($OutputPath) { Set-Content -LiteralPath $OutputPath -Value $_ -Encoding utf8 }
    $_
}
