# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'LuaLocalizationScanner.psm1') -Scope Local
Import-Module (Join-Path $PSScriptRoot 'PathSafety.psm1') -Scope Local -ErrorAction Stop

function Get-LocalizationDynamicListEvidence {
    param([string] $Path)
    if (-not $Path) { return }
    $full = [IO.Path]::GetFullPath($Path)
    # The caller selects the map, but neither it nor its ancestors may redirect reads.
    # Repeat these checks when evidence is reopened from a serialized workset.
    if (Test-PortableReparseItem -Path $full -Label 'Dynamic list map') {
        throw 'Dynamic list map path contains a symlink or reparse point.'
    }
    try { $bytes = [IO.File]::ReadAllBytes($full) }
    catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { throw 'dynamic_list_map_missing' }
    $map = [Text.UTF8Encoding]::new($false, $true).GetString($bytes) | ConvertFrom-Json -AsHashtable
    if ($map['schemaVersion'] -ne 1 -or $map['entries'] -isnot [Collections.IDictionary] -or
        [string]::IsNullOrWhiteSpace([string]$map['sourcePath'])) { throw 'dynamic_list_mapping_invalid' }
    # sourcePath is untrusted JSON: it cannot grant access outside the map directory.
    $source = Resolve-PortableContainedPath -Root (Split-Path -Parent $full) -Path ([string]$map.sourcePath)
    if (Test-PortableReparseItem -Path $source -Label 'Dynamic list source') {
        throw 'Dynamic list source path contains a symlink or reparse point.'
    }
    try { $sourceBytes = [IO.File]::ReadAllBytes($source) }
    catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { throw 'dynamic_list_source_missing' }
    $keys = @(Get-LuaMoodListKeys $sourceBytes)
    $rows = @(foreach ($key in $keys) {
        $candidate = $map.entries[$key]
        [ordered]@{
            name = $key; key = 'hide_mood_vfx_' + $key; source = 'Disable ' + $key.Replace('_', ' ')
            candidateZhTw = if ($candidate -is [string] -and -not [string]::IsNullOrWhiteSpace($candidate)) { $candidate } else { $null }
            reviewStatus = 'pending'
        }
    })
    [ordered]@{
        path = $full; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        sourcePath = $source; sourceSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($sourceBytes)).ToLowerInvariant()
        rows = $rows
        missingNames = @($rows | Where-Object { $null -eq $_.candidateZhTw } | ForEach-Object name)
        extraNames = @($map.entries.Keys | Where-Object { -not @($keys).Contains($_) } | Sort-Object -CaseSensitive)
    }
}

function Get-LocalizationWorksetDynamicList {
    param([Collections.IDictionary] $Workset, [string] $Path)
    $old = $null
    $new = $null
    if ($null -ne $Workset) {
        if ($Workset.old['coverage']) { $old = $Workset.old.coverage['dynamicList'] }
        if ($Workset.new['coverage']) { $new = $Workset.new.coverage['dynamicList'] }
    }
    $recorded = if ($null -ne $new) { $new } else { $old }
    if ($null -ne $old -and $null -ne $new -and
        -not [string]::Equals(($old | ConvertTo-Json -Depth 40 -Compress), ($new | ConvertTo-Json -Depth 40 -Compress))) {
        throw 'Localization source coverage BLOCKED: dynamic_list_evidence_conflict'
    }
    if ($null -ne $recorded) {
        if ($Path -and -not [string]::Equals([IO.Path]::GetFullPath($Path), $recorded.path)) {
            throw 'Localization source coverage BLOCKED: dynamic_list_evidence_path_changed'
        }
        $Path = $recorded.path
    }
    try { $actual = Get-LocalizationDynamicListEvidence $Path }
    catch {
        if ($_.Exception.Message -cnotmatch '^dynamic_list_(source_(missing|unproven)|map_missing|mapping_invalid)') { throw }
        $actual = [ordered]@{ path = [IO.Path]::GetFullPath($Path); blockedReason = $_.Exception.Message }
    }
    if ($null -ne $recorded -and -not [string]::Equals(($recorded | ConvertTo-Json -Depth 40 -Compress), ($actual | ConvertTo-Json -Depth 40 -Compress))) {
        $reason = if ($null -ne $actual -and $actual['blockedReason']) { $actual.blockedReason } else { 'dynamic_list_evidence_hash_mismatch' }
        throw "Localization source coverage BLOCKED: $reason"
    }
    $actual
}

function Test-LocalizationSequenceEqual {
    param([string[]] $Previous, [string[]] $Current)
    if ($Previous.Count -ne $Current.Count) { return $false }
    for ($i = 0; $i -lt $Previous.Count; $i++) {
        if (-not [string]::Equals($Previous[$i], $Current[$i], [StringComparison]::Ordinal)) { return $false }
    }
    $true
}

function Test-LocalizationCallSequenceEqual {
    param([object[]] $Previous, [object[]] $Current)
    if ($Previous.Count -ne $Current.Count) { return $false }
    for ($i = 0; $i -lt $Previous.Count; $i++) {
        $old = $Previous[$i]
        $new = $Current[$i]
        if ($old.isOpaque -ne $new.isOpaque -or -not [string]::Equals($old.text, $new.text, [StringComparison]::Ordinal) -or
            -not (Test-LocalizationSequenceEqual $old.destinations $new.destinations)) { return $false }
    }
    $true
}

function Get-LocalizationSourceCoverage {
    param([Collections.IDictionary] $Document, [Collections.IDictionary] $DynamicList,
        [Collections.IDictionary] $PreviousDocument)
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($unit in $Document.units) { $null = $ids.Add($unit.unitId) }
    $methods = @($Document.sourceInventory.methods | Where-Object { $ids.Contains($_.unitId) })
    $blocked = @($Document.units | Where-Object blockedReason | ForEach-Object {
        [ordered]@{ key = $_.key; reason = $_.blockedReason }
    })
    $uncovered = @($Document.sourceInventory.languageFieldsOutsideUnits)
    $prefixes = @($Document['gameLocalizedPassthroughPrefixes'] | Where-Object { $_ })
    $dynamic = @($Document.sourceInventory.dynamicSources).Contains('MoodSettings.mood_types')
    $reasons = [Collections.Generic.List[string]]::new()
    foreach ($reason in $Document.documentBlockedReasons) { $reasons.Add($reason) }
    if ($Document.ioDofileLoaderCallCount -gt 0 -and -not $Document.isIoDofileOnlyLoader) { $reasons.Add('mixed_io_dofile_loader') }
    if ($null -ne $PreviousDocument -and -not [string]::Equals($PreviousDocument.preludeCanonical, $Document.preludeCanonical)) {
        $oldById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
        foreach ($unit in $PreviousDocument.units) { $oldById[$unit.unitId] = $unit }
        foreach ($unit in $Document.units) {
            $expressions = @($unit.sourceExpression, $unit.zhTwExpression)
            if ($oldById.ContainsKey($unit.unitId)) {
                $expressions += @($oldById[$unit.unitId].sourceExpression, $oldById[$unit.unitId].zhTwExpression)
            }
            if (@($expressions | Where-Object { $null -ne $_ -and $_['requiresPreludeReview'] }).Count) {
                $reasons.Add('opaque_expression_prelude_changed: ' + $unit.key)
            }
        }
    }
    if ($blocked.Count) { $reasons.Add('unproven_localization_units: ' + (($blocked | ForEach-Object { $_.key + ' (' + $_.reason + ')' }) -join '; ')) }
    if ($uncovered.Count) { $reasons.Add('uncovered_language_fields') }
    if ($Document.sourceInventory.unprovenFields.Count) { $reasons.Add('unproven_source_fields: ' + (($Document.sourceInventory.unprovenFields | ForEach-Object { $_.key + ' (' + $_.reason + ')' }) -join ', ')) }
    if ($Document.units.Count -eq 0 -and -not $Document.isIoDofileOnlyLoader) { $reasons.Add('no_proven_localization_units') }
    if ($null -ne $PreviousDocument) {
        if (($PreviousDocument.hasOpaqueCalls -or $Document.hasOpaqueCalls) -and
            -not (Test-LocalizationCallSequenceEqual $PreviousDocument.callSequence $Document.callSequence)) {
            $reasons.Add('opaque_call_sequence_changed')
        }
        if (-not (Test-LocalizationSequenceEqual $PreviousDocument.getModTargetSequence $Document.getModTargetSequence)) {
            $reasons.Add('get_mod_target_changed')
        }
        elseif (-not (Test-LocalizationSequenceEqual $PreviousDocument.getModPreludeSequence $Document.getModPreludeSequence)) {
            $reasons.Add('get_mod_prelude_changed')
        }
        $paths = [Collections.Generic.HashSet[string]]::new([string[]]$Document.sourceInventory.keyPaths, [StringComparer]::Ordinal)
        foreach ($unit in $PreviousDocument.units) {
            $path = $unit.containerPath + '.' + $unit.key
            if (-not $ids.Contains($unit.unitId) -and $paths.Contains($path)) {
                $reasons.Add('localization_key_no_longer_unit: ' + $path)
            }
        }
    }
    if ($dynamic) {
        if ($null -eq $DynamicList) { $reasons.Add('dynamic_entries_uncovered: MoodSettings.mood_types requires a source and name mapping') }
        elseif ($DynamicList['blockedReason']) { $reasons.Add($DynamicList.blockedReason) }
        elseif ($DynamicList.missingNames.Count -or $DynamicList.extraNames.Count) {
            $reasons.Add('dynamic_list_mapping_incomplete: ' + ((@($DynamicList.missingNames) + @($DynamicList.extraNames)) -join ', '))
        }
        elseif (@($prefixes).Contains('hide_mood_vfx_')) {
            # A terminology candidate is not a translation in the output file.
            # Keep the existing writer boundary: do not silently authorize a new
            # runtime lookup or accept the English fallback as translated output.
            $reasons.Add('dynamic_candidates_require_review: hide_mood_vfx_* has English-only runtime output')
        }
        elseif (-not $Document.sourceInventory.Contains('moodExtraNames')) {
            $reasons.Add('dynamic_mood_loop_unproven')
        }
    }
    $coverage = [ordered]@{
        version = 2; unitCount = $Document.units.Count
        keyPaths = $Document.sourceInventory.keyPaths
        keyPathsProven = $reasons.Count -eq 0
        categories = @(
            $categories = @('named-language-table', 'positional-array', 'dynamic-assignment', 'numeric-loop', 'literal-helper', 'literal-list-loop')
            if ($Document.sourceInventory.Contains('moodExtraNames')) { $categories += 'mood-list-loop' }
            foreach ($category in $categories) {
                [ordered]@{ method = $category; unitCount = @($methods | Where-Object method -CEQ $category).Count }
            }
        )
        units = $methods; blockedUnits = $blocked; uncoveredLanguageFields = $uncovered; unprovenFields = $Document.sourceInventory.unprovenFields
        runtimePrefixes = $prefixes; dynamicSources = $Document.sourceInventory.dynamicSources
        dynamicEntryCount = if ($dynamic -and $null -ne $DynamicList -and $DynamicList.Contains('rows')) { $DynamicList.rows.Count } elseif ($dynamic) { $null } else { 0 }
        dynamicList = if ($dynamic) { $DynamicList } else { $null }
        blockedReasons = @($reasons)
    }
    if ($dynamic -and $null -ne $DynamicList) { $coverage.moodListProvenance = 'caller-supplied, not runtime-bound' }
    if ($Document.sourceInventory.Contains('moodExtraNames')) { $coverage.moodExtraNames = $Document.sourceInventory.moodExtraNames }
    $coverage
}

function Assert-LocalizationSourceCoverage {
    param([Collections.IDictionary] $Recorded, [Collections.IDictionary] $Document, [string] $Side,
        [Collections.IDictionary] $PreviousDocument, [Collections.IDictionary] $DynamicList)
    Assert-LuaJitScanIntegrity $Document
    if ($null -eq $Recorded) { return } # Existing pre-coverage worksets remain readable.
    if ($Recorded['version'] -ne 2) { throw 'Legacy localization coverage: regenerate the workset for document proof v2.' }
    if (-not $PSBoundParameters.ContainsKey('DynamicList') -and $null -ne $Recorded['dynamicList']) {
        $DynamicList = Get-LocalizationDynamicListEvidence $Recorded.dynamicList.path
    }
    $actual = Get-LocalizationSourceCoverage $Document $DynamicList $PreviousDocument
    if ($actual.blockedReasons.Count) { throw "Localization source coverage BLOCKED ($Side): $($actual.blockedReasons -join '; ')" }
    if (-not [string]::Equals(($Recorded | ConvertTo-Json -Depth 40 -Compress), ($actual | ConvertTo-Json -Depth 40 -Compress))) {
        throw "Localization source coverage differs from independently scanned $Side bytes."
    }
}

function Get-LocalizationZhTwSurvival {
    param([object[]] $OldUnits, [object[]] $NewUnits, [switch] $ReviewSimplifiedChanges,
        [Collections.IDictionary] $NewCoverage)
    $newById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($unit in $NewUnits) { $newById.Add($unit.unitId, $unit) }
    $paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($null -ne $NewCoverage) { foreach ($path in $NewCoverage['keyPaths']) { $null = $paths.Add($path) } }
    @(foreach ($old in $OldUnits) {
        if ($null -eq $old.zhTwExpression) { continue }
        $new = if ($newById.ContainsKey($old.unitId)) { $newById[$old.unitId] }
        $reason = if ($null -eq $new) {
                if ($paths.Contains($old.containerPath + '.' + $old.key)) { 'localization_key_no_longer_unit' }
                elseif ($null -ne $NewCoverage -and $NewCoverage.version -eq 2 -and $NewCoverage['keyPathsProven'] -eq $true -and
                    $NewCoverage.Contains('keyPaths') -and $NewCoverage.blockedReasons.Count -eq 0) { 'deleted_in_new_source' }
                else { 'new_key_set_unproven' }
            }
            elseif ($null -eq $old.sourceExpression -or $null -eq $new.sourceExpression -or
                -not [string]::Equals($old.sourceExpression.canonical, $new.sourceExpression.canonical)) { 'source_changed_requires_review' }
            elseif ($ReviewSimplifiedChanges -and $old['positionalLocale'] -and $new['positionalLocale'] -and
                -not [string]::Equals($old['positionalZhCnValue'], $new['positionalZhCnValue'])) { 'positional_label_changed_requires_review' }
            elseif (-not [string]::Equals(($old['generatedBinding'] | ConvertTo-Json -Compress), ($new['generatedBinding'] | ConvertTo-Json -Compress))) { 'structure_changed_requires_review' }
            else { 'preserve_old_zh_tw' }
        [ordered]@{ unitId = $old.unitId; key = $old.key; reason = $reason; oldExpression = $old.zhTwExpression.raw }
    })
}

function Assert-LocalizationZhTwSurvival {
    param([object[]] $OldUnits, [object[]] $NewUnits, [object[]] $OutputUnits, [object[]] $Recorded, [switch] $ReviewSimplifiedChanges,
        [Collections.IDictionary] $ReviewedTerminologyEdit, [Collections.IDictionary] $NewCoverage)
    $actual = @(Get-LocalizationZhTwSurvival $OldUnits $NewUnits -ReviewSimplifiedChanges:$ReviewSimplifiedChanges -NewCoverage $NewCoverage)
    if ($PSBoundParameters.ContainsKey('Recorded') -and
        -not [string]::Equals((ConvertTo-Json -InputObject @($Recorded) -Depth 20 -Compress), (ConvertTo-Json -InputObject $actual -Depth 20 -Compress))) {
        throw 'OLD zh-tw survival inventory differs from independently scanned sources.'
    }
    $outputs = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($unit in $OutputUnits) { $outputs[$unit.unitId] = $unit }
    $originals = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($unit in $OldUnits) { $originals[$unit.unitId] = $unit }
    foreach ($unit in $NewUnits) {
        if (-not $unit['generatedBinding'] -or -not [string]::Equals($unit.generatedBinding.kind, 'mood-list-loop')) { continue }
        $output = if ($outputs.ContainsKey($unit.unitId)) { $outputs[$unit.unitId] }
        if ($null -eq $output -or -not $output['generatedBinding'] -or -not [string]::Equals($output.generatedBinding.kind, 'mood-list-loop') -or
            -not [string]::Equals($output.sourceExpression.canonical, $unit.sourceExpression.canonical)) {
            throw "Dynamic mood output differs from raw NEW: $($unit.key)"
        }
        if (-not $originals.ContainsKey($unit.unitId) -and -not [string]::Equals($output.zhTwExpression.canonical, $unit.zhTwExpression.canonical)) {
            throw "Dynamic mood output differs from its in-file NEW translation: $($unit.key)"
        }
    }
    foreach ($entry in $actual) {
        if ([string]::Equals($entry.reason, 'new_key_set_unproven')) { throw 'OLD zh-tw survival BLOCKED: NEW key set unproven.' }
        if ([string]::Equals($entry.reason, 'localization_key_no_longer_unit')) { throw "OLD zh-tw survival BLOCKED: localization_key_no_longer_unit: $($entry.key)" }
        if ([string]::Equals($entry.reason, 'deleted_in_new_source')) { continue }
        $output = if ($outputs.ContainsKey($entry.unitId)) { $outputs[$entry.unitId] }
        if ($null -eq $output -or $output.blockedReason -or $null -eq $output.zhTwExpression) {
            throw "OLD zh-tw survival failed: $($entry.key) (missing translation or unproven output)"
        }
        # Callers must reconstruct this edit with Get-ReviewedTerminologyEdit;
        # a request locator or a serialized receipt alone is not authorization.
        if ($null -ne $ReviewedTerminologyEdit -and [string]::Equals($entry.unitId, $ReviewedTerminologyEdit.unitId)) {
            if (-not [string]::Equals($ReviewedTerminologyEdit.operation, 'TERMINOLOGY_REPLACE') -or
                -not [string]::Equals($output.zhTwExpression.raw, [Text.UTF8Encoding]::new($false, $true).GetString($ReviewedTerminologyEdit.replacement))) {
                throw "OLD zh-tw survival failed: $($entry.key) (output differs from reviewed terminology replacement)"
            }
            continue
        }
        if ([string]::Equals($entry.reason, 'preserve_old_zh_tw') -and
            -not [string]::Equals($originals[$entry.unitId].zhTwExpression.canonical, $output.zhTwExpression.canonical)) {
            throw "OLD zh-tw survival failed: $($entry.key) (unchanged source lost its original translation)"
        }
    }
}

Export-ModuleMember -Function Get-LocalizationDynamicListEvidence, Get-LocalizationWorksetDynamicList, Get-LocalizationSourceCoverage, Assert-LocalizationSourceCoverage, Get-LocalizationZhTwSurvival, Assert-LocalizationZhTwSurvival
