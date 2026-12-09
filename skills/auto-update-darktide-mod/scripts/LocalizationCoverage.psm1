# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'LuaLocalizationScanner.psm1') -Scope Local
Import-Module (Join-Path $PSScriptRoot 'PathSafety.psm1') -Scope Local -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'LocalizationWorksetContract.psm1') -Scope Local

Import-Module (Join-Path $PSScriptRoot 'LuaLocalizationExecution.psm1') -Scope Local
$script:executionReasons = @('opaque_call_sequence_changed','opaque_expression_prelude_changed','document_prelude_unproven',
    'uncovered_language_fields','generated_prerequisite_opaque_expression','unsupported_generated_localization_key',
    'localization_accumulator_reference_unproven','accumulator_statement_unproven','unproven_localization_units',
    'ambiguous_key_path','mixed_io_dofile_loader','unproven_source_fields')

# A generated row under a game-localized passthrough prefix that the scanner
# proved statically (the exact Loadout class-name loop), written only under the
# bound host locale, whose sole value is the game's own Localize call for that
# key. The game supplies the active language text, so the row needs no source
# location and no translation; it is kept out of the workset and must be
# reproduced exactly by OUTPUT replay.
$script:ExecutionPassthroughLocalizeKeys = @{ 'game_class_name_' = { param($Rest) 'loc_class_' + $Rest + '_name' } }

function Test-ExecutionLocalePassthroughRow([string] $Key, $Row, $ConstructionRow, [Collections.Generic.HashSet[string]] $GeneratedWrites, [string] $Locale, $Document) {
    if ([string]::IsNullOrEmpty($Locale) -or $Locale -ceq 'en' -or $Key -cnotmatch '\Areturn/([^.]+)\z') { return $false }
    $name = $Matches[1]
    $expectedArgument = $null
    foreach ($prefix in @($Document['gameLocalizedPassthroughPrefixes'] | Where-Object { $_ })) {
        if (-not $script:ExecutionPassthroughLocalizeKeys.ContainsKey([string]$prefix) -or
            -not $name.StartsWith([string]$prefix, [StringComparison]::Ordinal) -or $name.Length -le $prefix.Length) { continue }
        $expectedArgument = & $script:ExecutionPassthroughLocalizeKeys[[string]$prefix] $name.Substring($prefix.Length)
    }
    if ($null -eq $expectedArgument -or
        -not $GeneratedWrites.Contains($Key) -or $Row -isnot [Collections.IDictionary] -or $Row.Count -ne 1 -or
        -not (Test-LocalizationExecutionMapContains $Row $Locale)) { return $false }
    if ($null -ne $ConstructionRow -and ($ConstructionRow -isnot [Collections.IDictionary] -or $ConstructionRow.Count -ne 0)) { return $false }
    $value = $Row[$Locale]
    if ($value -isnot [Collections.IDictionary] -or $value.Count -ne 1 -or -not (Test-LocalizationExecutionMapContains $value '$sym')) { return $false }
    # The host decodes a symbolic value as its canonical driver JSON text.
    if ($value['$sym'] -isnot [string]) { return $false }
    try { $symbol = ConvertFrom-Json -AsHashtable -InputObject $value['$sym'] } catch { return $false }
    if ($symbol -isnot [Collections.IDictionary] -or $symbol.Count -ne 3 -or
        -not [string]::Equals([string]$symbol['kind'], 'call', [StringComparison]::Ordinal) -or
        -not [string]::Equals([string]$symbol['name'], 'Localize', [StringComparison]::Ordinal)) { return $false }
    $arguments = @($symbol['args'])
    $arguments.Count -eq 1 -and $arguments[0] -is [string] -and
        [string]::Equals($arguments[0], $expectedArgument, [StringComparison]::Ordinal)
}

# A generated row of the scanner-proven Markers game-pickup loop (document
# gamePickupPassthrough maps the row's key to its game localization ID). The row
# is a top-level generated write whose only field is `en` (the MOD stores the
# game's active-language text there), with no other construction values, and its
# value is exactly the symbol Managers.localization:localize("<its own ID>").
# The game supplies the text, so the row enters no workset unit; OUTPUT replay
# must reproduce it exactly.
function Test-ExecutionGamePickupPassthroughRow([string] $Key, $Row, $ConstructionRow, [Collections.Generic.HashSet[string]] $GeneratedWrites, $Document) {
    $map = $Document['gamePickupPassthrough']
    if ($map -isnot [Collections.IDictionary] -or $Key -cnotmatch '\Areturn/([^.]+)\z') { return $false }
    $name = $Matches[1]
    if (-not (Test-LocalizationExecutionMapContains $map $name) -or -not $GeneratedWrites.Contains($Key) -or
        $Row -isnot [Collections.IDictionary] -or $Row.Count -ne 1 -or -not (Test-LocalizationExecutionMapContains $Row 'en')) { return $false }
    $value = $Row['en']
    if ($value -isnot [Collections.IDictionary] -or $value.Count -ne 1 -or -not (Test-LocalizationExecutionMapContains $value '$sym') -or
        $value['$sym'] -isnot [string]) { return $false }
    if ($null -ne $ConstructionRow) {
        if ($ConstructionRow -isnot [Collections.IDictionary]) { return $false }
        if ($ConstructionRow.Count -ne 0 -and
            ((ConvertTo-Json -InputObject $ConstructionRow -Depth 10 -Compress) -cne (ConvertTo-Json -InputObject $Row -Depth 10 -Compress))) { return $false }
    }
    try { $symbol = ConvertFrom-Json -AsHashtable -InputObject $value['$sym'] } catch { return $false }
    if ($symbol -isnot [Collections.IDictionary] -or $symbol.Count -ne 3 -or
        -not [string]::Equals([string]$symbol['kind'], 'call', [StringComparison]::Ordinal) -or
        -not [string]::Equals([string]$symbol['name'], 'Managers.localization:localize', [StringComparison]::Ordinal)) { return $false }
    $arguments = @($symbol['args'])
    $arguments.Count -eq 1 -and $arguments[0] -is [string] -and
        [string]::Equals($arguments[0], [string]$map[$name], [StringComparison]::Ordinal)
}

# Rule 4: the border branch of the proven apply_colours template writes
# loc[temp][L] = temp for every language L of loc[<name>] (name Gold, Silver,
# Steel or Tarnished), where temp = apply_color_to_text(<name>, r, g, b). Such
# a row is decoration, not a translation: its key and every value are the same
# colour-wrapped English name. It is a passthrough row only when the template is
# proven, the row is a generated write without construction values, its key is
# exactly that shape, the source row exists, every language is a language of
# the source row and every value equals the decorated name.
# A border passthrough row on either side must not be a static unit in OLD or
# NEW: the passthrough would otherwise drop that unit's OLD zh-tw as a removal.
function Assert-ExecutionBorderPassthroughPair($OldDocument, $OldRows, $NewDocument, $NewRows) {
    $staticKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($document in @($OldDocument, $NewDocument)) {
        foreach ($unit in @($document.units)) { $null = $staticKeys.Add((Get-ExecutionRowKey ([string]$unit.containerPath) ([string]$unit.key))) }
    }
    foreach ($rows in @($OldRows, $NewRows)) {
        if ($rows.passthrough -isnot [Collections.IDictionary]) { continue }
        foreach ($key in @($rows.passthrough.Keys | Sort-Object -CaseSensitive)) {
            if ([string]$key -cmatch '\Areturn/\{#color\(' -and $staticKeys.Contains([string]$key)) {
                throw "execution_unit_without_static_location:$key"
            }
        }
    }
}

function Test-ExecutionBorderDecorationRow([string] $Key, $Row, $ConstructionRow, [Collections.Generic.HashSet[string]] $GeneratedWrites, $Document, $Rows) {
    if (@($Document['settingTemplates'] | Where-Object { $_ }) -cnotcontains 'apply_colours') { return $false }
    if ($Key -cnotmatch '\Areturn/(\{#color\([0-9]{1,3},[0-9]{1,3},[0-9]{1,3}\)\}(Gold|Silver|Steel|Tarnished)\{#reset\(\)\})\z') { return $false }
    $decorated = $Matches[1]; $sourceKey = 'return/' + $Matches[2]
    if (-not $GeneratedWrites.Contains($Key) -or $Row -isnot [Collections.IDictionary] -or $Row.Count -eq 0) { return $false }
    if ($null -ne $ConstructionRow -and ($ConstructionRow -isnot [Collections.IDictionary] -or $ConstructionRow.Count -ne 0)) { return $false }
    if (-not (Test-LocalizationExecutionMapContains $Rows $sourceKey)) { return $false }
    $source = $Rows[$sourceKey]
    if ($source -isnot [Collections.IDictionary]) { return $false }
    foreach ($language in @($Row.Keys)) {
        if (-not (Test-LocalizationExecutionMapContains $source ([string]$language)) -or -not [string]::Equals([string]$Row[$language], $decorated, [StringComparison]::Ordinal)) { return $false }
    }
    $true
}

# A static unit the scanner located through a proven literal pairs loop
# (`for K, V in pairs(<literal table>) do ACC["<prefix>" .. K] = V end`, or the
# game-pickup fallback of that loop) is written by that loop at run time. In
# game-source mode its generated write is accepted only for such a root unit
# whose key is exactly prefix .. sourceKey and that is not a duplicate group;
# the observed row is still compared with the static row.
function Test-ExecutionLiteralPairsLoopUnit($Unit, $Group) {
    if ($null -ne $Group -or $Unit -isnot [Collections.IDictionary] -or -not $Unit.Contains('generatedBinding') -or
        [string]$Unit.containerPath -cne '$' -or $Unit['blockedReason']) { return $false }
    $binding = $Unit.generatedBinding
    if ($binding -isnot [Collections.IDictionary] -or [string]$binding['kind'] -cnotin @('literal-pairs-loop', 'game-pickup-fallback') -or
        $binding['prefix'] -isnot [string] -or $binding['sourceKey'] -isnot [string] -or [string]::IsNullOrEmpty($binding['sourceKey'])) { return $false }
    [string]::Equals([string]$Unit.key, $binding['prefix'] + $binding['sourceKey'], [StringComparison]::Ordinal)
}

# Literal text runs of a supported value, in order; a call node ends a run.
function Get-ExecutionLiteralRuns($Node) {
    $runs = [Collections.Generic.List[string]]::new()
    $current = [Text.StringBuilder]::new()
    $stack = [Collections.Generic.Stack[object]]::new()
    $stack.Push($Node)
    while ($stack.Count -gt 0) {
        $part = $stack.Pop()
        if ($part -is [string]) { $null = $current.Append($part); continue }
        if ($part.kind -ceq 'concat') { $stack.Push($part.parts[1]); $stack.Push($part.parts[0]); continue }
        $runs.Add($current.ToString()); $null = $current.Clear()
    }
    $runs.Add($current.ToString())
    @($runs)
}

# A language expression `<helper>("<literal>")` of a scanner-proven file-local
# helper cannot be reconstructed statically. Its constructor-recorded value is
# accepted only when it is a supported value and one literal run contains the
# decoded, non-empty argument, which binds the value to that argument.
function Test-ExecutionLocalHelperValue($Document, [string] $Expression, $Value) {
    $helpers = @($Document['localTemplateHelpers'] | Where-Object { $_ })
    if ($helpers.Count -eq 0 -or -not (Test-LocalizationExecutionSupportedValue $Value)) { return $false }
    $argument = Get-LuaLocalHelperCallArgument $Expression $helpers
    if ([string]::IsNullOrEmpty($argument)) { return $false }
    $node = if ($Value -is [string]) { $Value } else { ConvertFrom-Json -InputObject $Value['$sym'] -AsHashtable -Depth 64 }
    @(Get-ExecutionLiteralRuns $node | Where-Object { $_.Contains($argument, [StringComparison]::Ordinal) }).Count -gt 0
}

# Rule 4: the toggle_pizazz templates copy mod_name_boring or mod_name_pizazz
# languages into mod_name depending on a user setting. Execution runs the
# all-unset world (v1: boring, v2: pizazz). The other world must give the same
# key set and drop no language: v1 overwrites only existing languages, so every
# initial mod_name language must exist in both sources and the final key set is
# unchanged; v2 adds the source's languages, so initial plus either source must
# be the same set. The executed copy must equal its source row.
function Assert-ExecutionSettingRows($Document, $Rows, $Construction) {
    $names = @($Document['settingTemplates'] | Where-Object { $_ })
    if ($names -ccontains 'apply_colours') {
        # The setting branch rewrites loc[key][L] = decoration(strip(text)) for
        # every language L of a top-level key containing "colour" but not
        # colour_R/_G/_B. Every such language must hold a plain string in the
        # construction row and in the final row, and the final languages must
        # be construction languages, so the other world rewrites the same
        # languages with a decoration of the same kind of text.
        foreach ($key in @($Rows.Keys)) {
            if ($key -cnotmatch '\Areturn/([^.]+)\z') { continue }
            $name = $Matches[1]
            if (-not $name.Contains('colour') -or $name.Contains('colour_R') -or $name.Contains('colour_G') -or $name.Contains('colour_B')) { continue }
            $final = $Rows[$key]
            $initial = if ($Construction.ContainsKey($key)) { $Construction[$key] }
            if ($final -isnot [Collections.IDictionary] -or $initial -isnot [Collections.IDictionary]) { throw "execution_setting_row_unproven:$name" }
            # The driver records construction values only for en and zh-tw, so
            # only those languages are checked against the construction row;
            # every other final language must still be a plain string.
            foreach ($language in $final.Keys) {
                if ($final[$language] -isnot [string] -or
                    ([string]$language -cin @('en', 'zh-tw') -and -not (Test-LocalizationExecutionMapContains $initial ([string]$language)))) {
                    throw "execution_setting_row_unproven:$name"
                }
            }
            foreach ($language in $initial.Keys) {
                if ($initial[$language] -isnot [string]) { throw "execution_setting_row_unproven:$name" }
            }
        }
    }
    $variant = @($names | Where-Object { $_ -cin @('toggle_pizazz_v1', 'toggle_pizazz_v2') })
    if ($variant.Count -eq 0) { return }
    $fail = 'execution_setting_row_unproven:mod_name'
    $target = if ($Rows.ContainsKey('return/mod_name')) { $Rows['return/mod_name'] }
    $pizazz = if ($Rows.ContainsKey('return/mod_name_pizazz')) { $Rows['return/mod_name_pizazz'] }
    $boring = if ($Rows.ContainsKey('return/mod_name_boring')) { $Rows['return/mod_name_boring'] }
    $initial = if ($Construction.ContainsKey('return/mod_name')) { $Construction['return/mod_name'] }
    foreach ($row in @($target, $pizazz, $boring, $initial)) { if ($row -isnot [Collections.IDictionary]) { throw $fail } }
    $set = { param($row) ,@(@($row.Keys | ForEach-Object { [string]$_ }) | Sort-Object -Unique -CaseSensitive) }
    $same = { param($a, $b) (@($a) -join "`n") -ceq (@($b) -join "`n") }
    if ($variant[0] -ceq 'toggle_pizazz_v1') {
        # The construction row holds only en and zh-tw, so the key sets are
        # compared on those languages; every final language must exist in both
        # sources and equal the executed (boring) copy.
        $tracked = @(@($target.Keys | ForEach-Object { [string]$_ }) | Where-Object { $_ -cin @('en', 'zh-tw') } | Sort-Object -Unique -CaseSensitive)
        if (-not (& $same $tracked (& $set $initial))) { throw $fail }
        foreach ($language in @(@($initial.Keys) + @($target.Keys))) {
            if (-not (Test-LocalizationExecutionMapContains $pizazz ([string]$language)) -or -not (Test-LocalizationExecutionMapContains $boring ([string]$language)) -or
                -not (Test-LocalizationExecutionValueEqual $target[$language] $boring[$language])) { throw $fail }
        }
    } else {
        $withPizazz = @(@($initial.Keys) + @($pizazz.Keys) | ForEach-Object { [string]$_ } | Sort-Object -Unique -CaseSensitive)
        $withBoring = @(@($initial.Keys) + @($boring.Keys) | ForEach-Object { [string]$_ } | Sort-Object -Unique -CaseSensitive)
        if (-not (& $same (& $set $target) $withPizazz) -or -not (& $same $withPizazz $withBoring)) { throw $fail }
        foreach ($language in $pizazz.Keys) {
            if (-not (Test-LocalizationExecutionValueEqual $target[$language] $pizazz[$language])) { throw $fail }
        }
    }
}

function Get-ExecutionRowKey([string] $ContainerPath, [string] $Key) {
    $section = if ($ContainerPath -ceq 'global' -or $ContainerPath.StartsWith('global.')) { 'global' } else { 'return' }
    $root = if ($section -ceq 'global') { 'global' } else { '$' }
    $section + '/' + ($ContainerPath.Substring($root.Length) + '.' + $Key).TrimStart('.')
}

# Duplicate constructor keys. The pinned LuaJIT resolves a constant-key
# duplicate in one table constructor deterministically (the later table
# replaces the earlier one, as in the audit run's sequential writes, and the
# raw and audit rows are compared). Such a key is one unit only when the
# scanner proves every occurrence (constant string key, one table-constructor
# value, a unit with a zh-tw slot, all in that constructor) and the audit run
# reports the duplicate; every other reported duplicate fails closed.
function Get-ExecutionDuplicateGroups($Document, $Run) {
    $reported = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($Run.output.Contains('constructorDuplicates')) {
        foreach ($path in @($Run.output.constructorDuplicates | Where-Object { $null -ne $_ })) { $null = $reported.Add([string]$path) }
    }
    $groups = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $evidence = if ($Document.Contains('duplicateKeyEvidence')) { @($Document.duplicateKeyEvidence) } else { @() }
    foreach ($item in $evidence) {
        $rowKey = Get-ExecutionRowKey ([string]$item.containerPath) ([string]$item.key)
        if (-not $reported.Contains($rowKey) -or $groups.ContainsKey($rowKey)) { continue }
        $occurrences = @($item.occurrences)
        $units = @($Document.units | Where-Object {
            [string]$_.containerPath -ceq [string]$item.containerPath -and [string]$_.key -ceq [string]$item.key
        } | Sort-Object { [int]$_.occurrence })
        $offsets = [Collections.Generic.HashSet[long]]::new()
        $proven = $occurrences.Count -ge 2 -and $units.Count -eq $occurrences.Count
        foreach ($occurrence in $occurrences) {
            if (-not $occurrence.constantKey -or $null -eq $occurrence.tableOpenByte -or
                -not $offsets.Add([long]$occurrence.tableOpenByte)) { $proven = $false }
        }
        foreach ($unit in $units) {
            if ($unit.blockedReason -or $null -eq $unit.sourceExpression -or $null -eq $unit.zhTwExpression -or
                $null -eq $unit.tableOpenByte -or -not $offsets.Contains([long]$unit.tableOpenByte)) { $proven = $false }
        }
        if (-not $proven) { continue }
        $groups.Add($rowKey, [ordered]@{
            rowKey = $rowKey; containerPath = [string]$item.containerPath; key = [string]$item.key
            unitIds = @($units | ForEach-Object { [string]$_.unitId }); effectiveUnitId = $null
        })
    }
    foreach ($path in @($reported | Sort-Object -CaseSensitive)) {
        if (-not $groups.ContainsKey($path)) { throw "execution_key_collision:$path" }
    }
    $groups
}

function Get-ExecutionRows($Document, $Run, [string] $Locale) {
    $rows = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($section in @($Run.output.units, $Run.output.globalStrings)) {
        foreach ($key in $section.Keys) { $rows.Add($key, $section[$key]) }
    }
    $construction = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($section in @($Run.output.constructionUnits, $Run.output.constructionGlobalStrings)) {
        foreach ($key in $section.Keys) { $construction.Add($key, $section[$key]) }
    }
    $gameSourceMode = @($Run.output.gameSource.files).Count -gt 0
    # Rule 4: under a proven toggle template the final mod_name row is runtime
    # setting-derived; its static unit keeps (and is compared with) the
    # construction row. Assert-ExecutionSettingRows proves the final rows.
    $settingDerived = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if (@($Document['settingTemplates'] | Where-Object { $_ -cin @('toggle_pizazz_v1', 'toggle_pizazz_v2') }).Count -gt 0) {
        $null = $settingDerived.Add('return/mod_name')
    }
    $generatedWrites = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($path in @($Run.output.generatedKeyWrites)) { $null = $generatedWrites.Add([string]$path) }
    $byId = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $constructionById = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $located = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $loopLocated = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $duplicateGroups = Get-ExecutionDuplicateGroups $Document $Run
    $duplicateMatches = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($unit in $Document.units) {
        $key = Get-ExecutionRowKey ([string]$unit.containerPath) ([string]$unit.key)
        $group = if ($duplicateGroups.ContainsKey($key)) { $duplicateGroups[$key] } else { $null }
        if (-not $rows.ContainsKey($key)) {
            # A syntactically unresolved dynamic assignment has no static source
            # location. In pinned game-source mode, its actual emitted rows are
            # checked below against generated write evidence on both sides.
            if ($gameSourceMode -and $unit.blockedReason -cin @(
                    'unsupported_generated_localization_key','localization_accumulator_reference_unproven')) { continue }
            throw "execution_missing_static_unit:$key"
        }
        if (-not $located.Add($key) -and $null -eq $group) { throw "execution_key_collision:$key" }
        $row = $rows[$key]
        $constructionRow = if ($construction.ContainsKey($key)) { $construction[$key] } else { $null }
        if ($settingDerived.Contains($key)) {
            if ($constructionRow -isnot [Collections.IDictionary]) { throw "execution_static_mismatch:$key" }
            $row = $constructionRow
        }
        if (-not $row.ContainsKey('en')) { throw "execution_missing_static_unit:$key" }
        $symbolicZhTw = ($row.ContainsKey('zh-tw') -and $row['zh-tw'] -is [Collections.IDictionary]) -or
            ($null -ne $constructionRow -and $constructionRow.ContainsKey('zh-tw') -and $constructionRow['zh-tw'] -is [Collections.IDictionary])
        $comparisonRow = if ($gameSourceMode -or $symbolicZhTw) { $constructionRow } else { $row }
        if ($gameSourceMode -and $generatedWrites.Contains($key)) {
            if (-not (Test-ExecutionLiteralPairsLoopUnit $unit $group)) { throw "execution_unit_without_static_location:$key" }
            # The loop write is this unit's own write; the generated-pair check skips it.
            $null = $loopLocated.Add($key)
        }
        # A duplicate occurrence that does not match the observed row is a
        # replaced (dead) constructor entry, not a mismatch by itself.
        try {
        foreach ($language in @('en','zh-tw')) {
            $staticRow = if ($language -ceq 'en' -and -not $gameSourceMode) { $row } else { $comparisonRow }
            $expression = if ($language -ceq 'en') { $unit.sourceExpression } else { $unit.zhTwExpression }
            if ($null -eq $expression) {
                if ($gameSourceMode -and $null -ne $staticRow -and $staticRow.ContainsKey($language)) { throw "execution_static_mismatch:$key" }
                continue
            }
            if (Test-LuaModLocalizeCall ([string]$expression.raw)) {
                $provenValue = Get-LuaExecutionProvenValue ([string]$expression.raw)
                if ($provenValue -isnot [Collections.IDictionary] -or
                    $null -eq $staticRow -or -not $staticRow.ContainsKey($language) -or
                    $staticRow[$language] -isnot [Collections.IDictionary] -or
                    -not (Test-LocalizationExecutionValueEqual $provenValue $staticRow[$language])) {
                    throw "execution_static_mismatch:$key"
                }
                continue
            }
            $literal = Get-LuaExecutionLiteral $expression.raw
            $symbolicConstruction = $language -ceq 'zh-tw' -and $null -ne $constructionRow -and
                $constructionRow.ContainsKey('zh-tw') -and $constructionRow['zh-tw'] -is [Collections.IDictionary]
            if (($gameSourceMode -or $symbolicConstruction -or $language -ceq 'zh-tw') -and $null -eq $literal) {
                $provenValue = Get-LuaExecutionProvenValue $expression.raw
                if ($gameSourceMode -or $symbolicConstruction -or $provenValue -is [Collections.IDictionary]) {
                    $literal = $provenValue
                }
            }
            if (-not $gameSourceMode -and $symbolicConstruction -and $null -eq $literal -and
                (Test-ExecutionLocalHelperValue $Document ([string]$expression.raw) $constructionRow['zh-tw'])) {
                $literal = $constructionRow['zh-tw']
            }
            # Rule (a): a value that is exactly one proven constant table member.
            if ($null -eq $literal -and $Document.Contains('staticConstantTables')) {
                $literal = Resolve-LuaConstantTableValue ([string]$expression.raw) $Document.staticConstantTables ([long]$expression.startByte)
            }
            # Rule (c), narrowed: the toggle-bound mod_name_pizazz call is accepted
            # with its observed construction value (never a translation unit).
            if ($null -eq $literal -and $unit.Contains('settingDerivedCall') -and $unit.settingDerivedCall -and $settingDerived.Count -gt 0 -and
                $null -ne $staticRow -and $staticRow.ContainsKey($language) -and $staticRow[$language] -is [string]) {
                $literal = $staticRow[$language]
            }
            if (($gameSourceMode -or $symbolicConstruction) -and $null -eq $literal) { throw "execution_static_mismatch:$key" }
            if ($null -ne $literal -and ($null -eq $staticRow -or -not $staticRow.ContainsKey($language) -or
                -not (Test-LocalizationExecutionValueEqual $literal $staticRow[$language]))) {
                throw "execution_static_mismatch:$key"
            }
        }
        } catch {
            if ($null -ne $group -and ([string]$_.Exception.Message).StartsWith('execution_static_mismatch:', [StringComparison]::Ordinal)) { continue }
            throw
        }
        if ($null -ne $group) {
            # Occurrences are visited in source order; the last matching one is
            # the effective unit, as the later table replaces the earlier one.
            if (-not $duplicateMatches.ContainsKey($key) -or [int]$unit.occurrence -gt [int]$duplicateMatches[$key].occurrence) {
                $duplicateMatches[$key] = [ordered]@{ unitId = [string]$unit.unitId; occurrence = [int]$unit.occurrence; row = $row; construction = $comparisonRow }
            }
            continue
        }
        $byId.Add($unit.unitId, $row)
        $constructionById.Add($unit.unitId, $comparisonRow)
    }
    foreach ($key in @($duplicateGroups.Keys | Sort-Object -CaseSensitive)) {
        # The observed value must equal one of the static occurrences exactly.
        if (-not $duplicateMatches.ContainsKey($key)) { throw "execution_static_mismatch:$key" }
        $match = $duplicateMatches[$key]
        $duplicateGroups[$key].effectiveUnitId = $match.unitId
        $byId.Add($match.unitId, $match.row)
        $constructionById.Add($match.unitId, $match.construction)
    }
    $generated = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $passthrough = [ordered]@{}
    foreach ($key in @($rows.Keys | Sort-Object -CaseSensitive)) {
        if ($located.Contains($key)) { continue }
        $initialRow = if ($construction.ContainsKey($key)) { $construction[$key] } else { $null }
        if ((Test-ExecutionLocalePassthroughRow $key $rows[$key] $initialRow $generatedWrites $Locale $Document) -or
            (Test-ExecutionGamePickupPassthroughRow $key $rows[$key] $initialRow $generatedWrites $Document) -or
            (Test-ExecutionBorderDecorationRow $key $rows[$key] $initialRow $generatedWrites $Document $rows)) {
            $passthrough[$key] = $rows[$key]
            continue
        }
        if (-not $gameSourceMode -or -not $generatedWrites.Contains($key)) { throw "execution_unit_without_static_location:$key" }
        $initial = if ($construction.ContainsKey($key)) { $construction[$key] } else { [ordered]@{} }
        $generated.Add($key, [ordered]@{ final=$rows[$key]; construction=$initial })
    }
    Assert-ExecutionSettingRows $Document $rows $construction
    [ordered]@{ rows=$rows; byId=$byId; constructionById=$constructionById; generated=$generated; generatedWrites=$generatedWrites
        loopLocated=$loopLocated; passthrough=$passthrough; gameSource=$Run.output.gameSource; duplicateGroups=@($duplicateGroups.Values) }
}

# Keep one unit per proven duplicate key: the effective (observed) occurrence,
# carrying every occurrence's zh-tw slot for write-back. OUTPUT must carry the
# identical zh-tw in every occurrence.
function Merge-ExecutionDuplicateUnits($Document, [object[]] $Groups, [switch] $RequireUniformZhTw) {
    if (@($Groups).Count -eq 0) { return }
    $byId = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($unit in $Document.units) { $byId[[string]$unit.unitId] = $unit }
    $drop = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $records = [Collections.Generic.List[object]]::new()
    foreach ($group in @($Groups | Sort-Object { [string]$_.rowKey } -CaseSensitive)) {
        $occurrences = @($group.unitIds | ForEach-Object { $byId[[string]$_] })
        if ($RequireUniformZhTw) {
            foreach ($occurrence in $occurrences) {
                if (-not [string]::Equals([string]$occurrence.zhTwExpression.raw, [string]$occurrences[0].zhTwExpression.raw, [StringComparison]::Ordinal)) {
                    throw "execution_survival_failed:duplicate_zh_tw_differs:$($group.key)"
                }
            }
        }
        $effective = $byId[[string]$group.effectiveUnitId]
        $effective.duplicateOccurrences = @(foreach ($occurrence in $occurrences) {
            [ordered]@{ unitId = [string]$occurrence.unitId; occurrence = [int]$occurrence.occurrence
                tableOpenByte = $occurrence.tableOpenByte; zhTwExpression = $occurrence.zhTwExpression }
        })
        foreach ($occurrence in $occurrences) {
            if ([string]$occurrence.unitId -cne [string]$effective.unitId) { $null = $drop.Add([string]$occurrence.unitId) }
        }
        $records.Add([ordered]@{ rowKey = $group.rowKey; containerPath = $group.containerPath; key = $group.key
            unitIds = @($group.unitIds); effectiveUnitId = $group.effectiveUnitId })
    }
    $Document.units = @($Document.units | Where-Object { -not $drop.Contains([string]$_.unitId) })
    $Document.executionDuplicateGroups = @($records)
}

# Scanner gaps that remain after execution proved duplicate constructor keys.
function Get-ExecutionUnresolvedGaps($Document) {
    $gaps = @($Document.sourceInventory.unprovenFields)
    if (-not $Document.Contains('executionDuplicateGroups')) { return $gaps }
    $proven = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($group in @($Document.executionDuplicateGroups)) { $null = $proven.Add([string]$group.containerPath + [char]0 + [string]$group.key) }
    @($gaps | Where-Object { -not ([string]$_.reason -ceq 'duplicate_static_key' -and $proven.Contains([string]$_.containerPath + [char]0 + [string]$_.key)) })
}

function Get-ExecutionVisibleKey([string] $Path) {
    $value = $Path -replace '\A(?:return|global)/', ''
    $last = $value.LastIndexOf('.')
    if ($last -ge 0) { $value = $value.Substring($last + 1) }
    $value
}

function Get-LocalizationExecutionGeneratedUnitId([string] $SourceId, [string] $Path) {
    if ([string]::IsNullOrWhiteSpace($SourceId) -or $Path -cnotmatch '\A(?:return|global)/.+\z') { throw 'execution_invalid_binding' }
    $bytes = [Text.UTF8Encoding]::new($false, $true).GetBytes("generated_unchanged_untranslated`n$SourceId`n$Path")
    'execution-generated-' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function New-LocalizationExecutionGeneratedUnit([string] $SourceId, [string] $Path, $Execution) {
    $namespace = if ($Path.StartsWith('global/', [StringComparison]::Ordinal)) { 'global' } else { '$' }
    $relative = $Path.Substring($Path.IndexOf('/') + 1)
    $segments = @($relative.Split('.'))
    $key = $segments[-1]
    $container = if ($segments.Count -eq 1) { $namespace } elseif ($namespace -ceq 'global') {
        'global.' + (($segments | Select-Object -SkipLast 1) -join '.')
    } else { '$.' + (($segments | Select-Object -SkipLast 1) -join '.') }
    [ordered]@{
        sourceId = $SourceId; containerPath = $container; key = $key; occurrence = 1
        unitId = Get-LocalizationExecutionGeneratedUnitId $SourceId $Path
        blockedReason = $null; sourceExpression = $null; zhTwExpression = $null
        tableOpenByte = $null; tableCloseByte = $null
        startByte = $null; lengthByte = $null; fieldStartByte = $null; fieldLengthByte = $null
        separatorStartByte = $null; separatorLengthByte = $null
        executionEn = $Execution.final.en; executionPath = $Path; generatedExecution = $true
        executionValues = [ordered]@{ final=$Execution.final; construction=$Execution.construction }
    }
}

function Test-LocalizationExecutionMapContains($Map, [string] $Key) {
    if ($null -eq $Map) { return $false }
    if ($null -ne $Map.PSObject.Methods['ContainsKey']) { return $Map.ContainsKey($Key) }
    $Map.Contains($Key)
}

function Test-LocalizationExecutionGeneratedValueMapEqual($Expected, $Actual) {
    if ($Expected -isnot [Collections.IDictionary] -or $Actual -isnot [Collections.IDictionary] -or
        $Expected.Count -ne $Actual.Count) { return $false }
    foreach ($key in $Expected.Keys) {
        if (-not (Test-LocalizationExecutionMapContains $Actual ([string]$key)) -or
            -not (Test-LocalizationExecutionValueEqual $Expected[$key] $Actual[$key])) { return $false }
    }
    $true
}

function Test-LocalizationExecutionGeneratedValuesEqual($Expected, $Actual) {
    if ($Expected -isnot [Collections.IDictionary] -or $Actual -isnot [Collections.IDictionary] -or
        $Expected.Count -ne 2 -or $Actual.Count -ne 2 -or
        -not (Test-LocalizationExecutionMapContains $Expected 'final') -or
        -not (Test-LocalizationExecutionMapContains $Expected 'construction') -or
        -not (Test-LocalizationExecutionMapContains $Actual 'final') -or
        -not (Test-LocalizationExecutionMapContains $Actual 'construction')) { return $false }
    (Test-LocalizationExecutionGeneratedValueMapEqual $Expected.final $Actual.final) -and
        (Test-LocalizationExecutionGeneratedValueMapEqual $Expected.construction $Actual.construction)
}

function Assert-LocalizationExecutionGeneratedWorkset($Workset, $OldDocument, $NewDocument) {
    $oldGenerated = if ($OldDocument.Contains('executionGeneratedRows')) { $OldDocument.executionGeneratedRows } else { [ordered]@{} }
    $newGenerated = if ($NewDocument.Contains('executionGeneratedRows')) { $NewDocument.executionGeneratedRows } else { [ordered]@{} }
    Assert-LocalizationExecutionGeneratedPair $oldGenerated $newGenerated 'OLD/NEW'
    $positions = @('tableOpenByte','tableCloseByte','startByte','lengthByte','fieldStartByte','fieldLengthByte',
        'separatorStartByte','separatorLengthByte')
    $expectedIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($path in $newGenerated.Keys) {
        if (-not (Test-LocalizationExecutionMapContains $oldGenerated ([string]$path))) { throw "execution_unit_without_static_location:$(Get-ExecutionVisibleKey $path)" }
        $oldExpected = New-LocalizationExecutionGeneratedUnit ([string]$Workset.sourceId) $path $oldGenerated[$path]
        $newExpected = New-LocalizationExecutionGeneratedUnit ([string]$Workset.sourceId) $path $newGenerated[$path]
        $null = $expectedIds.Add([string]$newExpected.unitId)
        $matchingUnits = @($Workset.units | Where-Object { [string]::Equals([string]$_.unitId, [string]$newExpected.unitId, [StringComparison]::Ordinal) })
        if ($matchingUnits.Count -ne 1) { throw "execution_unit_without_static_location:$(Get-ExecutionVisibleKey $path)" }
        $record = $matchingUnits[0]
        if ([string]$record.sourceId -cne [string]$newExpected.sourceId -or
            [string]$record.containerPath -cne [string]$newExpected.containerPath -or
            [string]$record.key -cne [string]$newExpected.key -or
            [int]$record.occurrence -ne [int]$newExpected.occurrence) {
            throw "execution_unit_without_static_location:$(Get-ExecutionVisibleKey $path)"
        }
        foreach ($side in @(@{ name='old'; expected=$oldExpected }, @{ name='new'; expected=$newExpected })) {
            $actual = $record[$side.name]
            $expected = $side.expected
            if ($actual -isnot [Collections.IDictionary] -or
                -not (Test-LocalizationExecutionMapContains $actual 'generatedExecution') -or
                $actual.generatedExecution -isnot [bool] -or $actual.generatedExecution -ne $true -or
                -not (Test-LocalizationExecutionMapContains $actual 'executionPath') -or
                -not [string]::Equals([string]$actual.executionPath, [string]$expected.executionPath, [StringComparison]::Ordinal) -or
                -not (Test-LocalizationExecutionMapContains $actual 'executionValues') -or
                -not (Test-LocalizationExecutionGeneratedValuesEqual $expected.executionValues $actual.executionValues) -or
                -not (Test-LocalizationExecutionMapContains $actual 'executionEn') -or $actual.executionEn -isnot [string] -or
                -not [string]::Equals($actual.executionEn, $expected.executionEn, [StringComparison]::Ordinal)) {
                throw "execution_unit_without_static_location:$(Get-ExecutionVisibleKey $path)"
            }
        }
        foreach ($field in $positions) {
            if (-not (Test-LocalizationExecutionMapContains $record $field) -or $null -ne $record[$field]) {
                throw "execution_unit_without_static_location:$(Get-ExecutionVisibleKey $path)"
            }
        }
        if ([string]$record.changeType -cne 'generated_unchanged_untranslated' -or
            [string]$record.action -cne 'NONE') {
            throw "execution_unit_without_static_location:$(Get-ExecutionVisibleKey $path)"
        }
    }
    foreach ($record in $Workset.units) {
        foreach ($sideName in @('old','new')) {
            $side = $record[$sideName]
            if ((([string]$record.changeType -ceq 'generated_unchanged_untranslated') -or
                    ($side -is [Collections.IDictionary] -and
                        ((Test-LocalizationExecutionMapContains $side 'generatedExecution') -or
                            (Test-LocalizationExecutionMapContains $side 'executionPath')))) -and
                -not $expectedIds.Contains([string]$record.unitId)) {
                throw "execution_unit_without_static_location:$($record.key)"
            }
        }
    }
}

function Assert-LocalizationExecutionGeneratedRows($Generated, [string] $Side) {
    foreach ($path in $Generated.Keys) {
        $row = $Generated[$path]
        $visible = Get-ExecutionVisibleKey $path
        if ($null -eq $row -or $row.final -isnot [Collections.IDictionary] -or
            $row.construction -isnot [Collections.IDictionary] -or
            -not (Test-LocalizationExecutionMapContains $row.final 'en') -or $row.final.en -isnot [string] -or
            -not (Test-LocalizationExecutionMapContains $row.construction 'en') -or $row.construction.en -isnot [string] -or
            (Test-LocalizationExecutionMapContains $row.final 'zh-tw') -or
            (Test-LocalizationExecutionMapContains $row.construction 'zh-tw')) {
            throw "execution_unit_without_static_location:$visible"
        }
    }
}

function Assert-LocalizationExecutionGeneratedPair($Expected, $Actual, [string] $Side) {
    Assert-LocalizationExecutionGeneratedRows $Expected $Side
    Assert-LocalizationExecutionGeneratedRows $Actual $Side
    if ($Expected.Count -ne $Actual.Count) {
        foreach ($path in @($Expected.Keys | Sort-Object -CaseSensitive)) {
            if (-not (Test-LocalizationExecutionMapContains $Actual ([string]$path))) {
                throw "execution_unit_without_static_location:$(Get-ExecutionVisibleKey $path)"
            }
        }
        foreach ($path in @($Actual.Keys | Sort-Object -CaseSensitive)) {
            if (-not (Test-LocalizationExecutionMapContains $Expected ([string]$path))) {
                throw "execution_unit_without_static_location:$(Get-ExecutionVisibleKey $path)"
            }
        }
        throw 'execution_unit_without_static_location:generated'
    }
    foreach ($path in $Expected.Keys) {
        if (-not (Test-LocalizationExecutionMapContains $Actual ([string]$path)) -or
            -not [string]::Equals($Expected[$path].final.en, $Actual[$path].final.en, [StringComparison]::Ordinal) -or
            -not [string]::Equals($Expected[$path].construction.en, $Actual[$path].construction.en, [StringComparison]::Ordinal)) {
            throw "execution_unit_without_static_location:$(Get-ExecutionVisibleKey $path)"
        }
    }
}

function Assert-GeneratedExecutionPair($OldInfo, $NewInfo) {
    # A generated write that is not a generated row fails, unless Get-ExecutionRows
    # matched it to a proven literal pairs loop unit or accepted it as a proven
    # passthrough row (locale or game pickup) on that side.
    foreach ($info in @($OldInfo, $NewInfo)) {
        $loop = if ($info -is [Collections.IDictionary] -and $info.Contains('loopLocated')) { $info.loopLocated } else { $null }
        $passthrough = if ($info -is [Collections.IDictionary] -and $info.Contains('passthrough')) { $info.passthrough } else { $null }
        foreach ($path in $info.generatedWrites) {
            if ($info.rows.ContainsKey($path) -and -not $info.generated.ContainsKey($path) -and
                -not ($null -ne $loop -and $loop.Contains([string]$path)) -and
                -not ($passthrough -is [Collections.IDictionary] -and $passthrough.Contains([string]$path))) {
                throw "execution_unit_without_static_location:$path"
            }
        }
    }
    Assert-LocalizationExecutionGeneratedPair $OldInfo.generated $NewInfo.generated 'OLD/NEW'
}

function Test-ExecutionFirstPinnedRequire($Document, [byte[]] $Bytes, $Run) {
    if (-not $Document.Contains('sourceInventory') -or
        -not $Document.sourceInventory.Contains('firstUnprovenStatement')) { return $false }
    $statement = $Document.sourceInventory.firstUnprovenStatement
    if ($statement.complete -ne $true -or $statement.tokens.Count -ne 7 -or
        -not [string]::Equals([string]$statement.tokens[0], 'local', [StringComparison]::Ordinal) -or
        [string]::IsNullOrWhiteSpace([string]$statement.tokens[1]) -or
        [string]::Equals([string]$statement.tokenTypes[1], 'identifier', [StringComparison]::Ordinal) -eq $false -or
        -not [string]::Equals([string]$statement.tokens[2], '=', [StringComparison]::Ordinal) -or
        -not [string]::Equals([string]$statement.tokens[3], 'require', [StringComparison]::Ordinal) -or
        -not [string]::Equals([string]$statement.tokens[4], '(', [StringComparison]::Ordinal) -or
        -not [string]::Equals([string]$statement.tokenTypes[5], 'string', [StringComparison]::Ordinal) -or
        -not [string]::Equals([string]$statement.tokens[6], ')', [StringComparison]::Ordinal)) { return $false }
    if (-not (Test-ExecutionStatementRange $statement $Bytes)) { return $false }
    try { $path = ConvertFrom-LuaQuotedLiteral -Expression ([string]$statement.tokens[5]) }
    catch { return $false }
    $expected = if ($path.EndsWith('.lua', [StringComparison]::Ordinal)) { $path } else { $path + '.lua' }
    @($Run.output.gameSource.files | Where-Object { [string]::Equals([string]$_.path, $expected, [StringComparison]::Ordinal) }).Count -eq 1
}

# A generated call that the scanner proved to sit inside the zh-tw sidecar
# branch never runs when the host bound that sidecar as absent: the driver's
# probe returns nil, and a sidecar side load is never bound (loading it fails).
function Test-ExecutionSidecarConditionalKey($Document, $Environment, $Run, [string] $Key) {
    if ($null -eq $Environment -or $null -eq $Document -or [string]::IsNullOrEmpty([string]$Document['zhTwSidecarPath'])) { return $false }
    if (('./../mods/' + [string]$Document.zhTwSidecarPath) -cnotin @($Environment.absentFiles)) { return $false }
    if ($Key -cnotin @($Document['zhTwSidecarConditionalKeys'] | Where-Object { $_ })) { return $false }
    # Every remaining unit with this key must itself be a conditional sidecar unit.
    if (@($Document.units | Where-Object { [string]$_.key -ceq $Key -and $_['conditionalZhTwSidecar'] -ne $true }).Count -gt 0) { return $false }
    @($Run.output.loadedSideloads | Where-Object { [string]$_ -cmatch '_localization_[^/]*\z' }).Count -eq 0
}

# Controlled execution is deterministic: engine globals, io and unbound side
# loads fail the run, so every io_dofile that runs in game under the bound
# environment ran here and its output was classified. Loaded side loads must be
# host-bound non-localization members; a sidecar shape needs its absence bound.
function Test-ExecutionMixedLoaderCovered($Document, $Environment, $Run) {
    if (@($Run.output.loadedSideloads | Where-Object { [string]$_ -cmatch '_localization_[^/]*\z' }).Count -gt 0) { return $false }
    if ([string]::IsNullOrEmpty([string]$Document['zhTwSidecarPath'])) { return $true }
    $null -ne $Environment -and ('./../mods/' + [string]$Document.zhTwSidecarPath) -cin @($Environment.absentFiles)
}

# The recorded statement range must lie inside the executed bytes and decode
# (strict UTF-8) to exactly the recorded statement text.
function Test-ExecutionStatementRange($Statement, [byte[]] $Bytes) {
    try {
        $start = [int64]$Statement.startByte
        $length = [int64]$Statement.lengthByte
        if ($start -lt 0 -or $length -le 0 -or $start + $length -gt $Bytes.LongLength) { return $false }
        $range = [byte[]]::new([int]$length)
        [Array]::Copy($Bytes, [int]$start, $range, 0, [int]$length)
        [string]::Equals([Text.UTF8Encoding]::new($false, $true).GetString($range), [string]$Statement.text, [StringComparison]::Ordinal)
    } catch { $false }
}

# Outside game-source mode, the first unproven accumulator statement ran inside
# the controlled execution, whose every output row was classified. Its recorded
# range must be complete and match the executed bytes.
function Test-ExecutionAccumulatorStatementObserved($Document, [byte[]] $Bytes, $Run) {
    if (@($Run.output.gameSource.files).Count -gt 0) { return $false }
    if (-not $Document.Contains('sourceInventory') -or -not $Document.sourceInventory.Contains('firstUnprovenStatement')) { return $false }
    $statement = $Document.sourceInventory.firstUnprovenStatement
    $statement['complete'] -eq $true -and (Test-ExecutionStatementRange $statement $Bytes)
}

# Game-source mode, after the generated pair is verified: the first unproven
# accumulator statement ran inside the controlled execution, whose every output
# row was classified. A statement that names `require` keeps the pinned-require
# rule as its only path, because its effect depends on a game module.
function Test-ExecutionGameSourceStatementObserved($Document, [byte[]] $Bytes) {
    if (-not $Document.Contains('sourceInventory') -or -not $Document.sourceInventory.Contains('firstUnprovenStatement')) { return $false }
    $statement = $Document.sourceInventory.firstUnprovenStatement
    if ($statement['complete'] -ne $true -or @($statement.tokens).Count -eq 0 -or @($statement.tokenTypes).Count -ne @($statement.tokens).Count) { return $false }
    for ($i = 0; $i -lt @($statement.tokens).Count; $i++) {
        if ([string]$statement.tokenTypes[$i] -cne 'string' -and [string]$statement.tokens[$i] -ceq 'require') { return $false }
    }
    Test-ExecutionStatementRange $statement $Bytes
}

# Each unproven source field must be a located unit table directly under the
# returned table (identifier key), or a non-translated zh-cn field inside it, whose execution row was observed. The final row holds
# only en, zh-cn and zh-tw with supported values and includes the field. The
# constructor recorder captures only en and zh-tw; each of those must be present
# in both rows or neither, with equal values (postprocessing changed nothing).
function Test-ExecutionUnprovenFieldsObserved($Document, $Run) {
    $gaps = @(Get-ExecutionUnresolvedGaps $Document)
    if ($gaps.Count -eq 0) { return $false }
    $locales = @('en', 'zh-cn', 'zh-tw')
    foreach ($gap in $gaps) {
        if ([string]$gap.reason -cne 'unproven_source_field') { return $false }
        $unit = $null; $field = $null
        foreach ($candidate in @($Document.units)) {
            if ([string]$candidate.key -cnotmatch '\A[A-Za-z_][A-Za-z0-9_]*\z' -or [string]$candidate.containerPath -cne '$') { continue }
            $path = [string]$candidate.containerPath + '.' + [string]$candidate.key
            if ([string]$gap.keyPath -ceq $path) { $unit = $candidate; break }
            if ([string]$gap.key -cin @('zh-cn') -and [string]$gap.keyPath -ceq ($path + '.' + [string]$gap.key)) { $unit = $candidate; $field = [string]$gap.key; break }
        }
        if ($null -eq $unit) { return $false }
        $rowKey = 'return/' + [string]$unit.key
        if (-not (Test-LocalizationExecutionMapContains $Run.output.units $rowKey) -or
            -not (Test-LocalizationExecutionMapContains $Run.output.constructionUnits $rowKey)) { return $false }
        $final = $Run.output.units[$rowKey]; $construction = $Run.output.constructionUnits[$rowKey]
        if ($null -eq $final -or $null -eq $construction) { return $false }
        if ($null -ne $field -and -not (Test-LocalizationExecutionMapContains $final $field)) { return $false }
        foreach ($language in @($final.Keys)) {
            if ([string]$language -cnotin $locales -or -not (Test-LocalizationExecutionSupportedValue $final[$language])) { return $false }
        }
        foreach ($language in @($construction.Keys)) { if ([string]$language -cnotin @('en', 'zh-tw')) { return $false } }
        foreach ($language in @('en', 'zh-tw')) {
            $inFinal = Test-LocalizationExecutionMapContains $final $language
            if ($inFinal -ne (Test-LocalizationExecutionMapContains $construction $language)) { return $false }
            if ($inFinal -and -not (Test-LocalizationExecutionValueEqual $construction[$language] $final[$language])) { return $false }
        }
    }
    $true
}

# The scanner names an unproven accumulator reference by its source context
# (for example `b)loc[key]`), which can look like a key path. Such a name is
# only an ambiguous key path when every unit carrying it is a `$generated`
# placeholder for a generated or accumulator-reference gap; a real key with
# path punctuation keeps the blocker.
function Test-ExecutionGeneratedReferenceKey($Document, [string] $Key) {
    $units = @($Document.units | Where-Object { [string]::Equals([string]$_.key, $Key, [StringComparison]::Ordinal) })
    if ($units.Count -eq 0) { return $false }
    foreach ($unit in $units) {
        if ([string]$unit.containerPath -cne '$generated' -or
            [string]$unit.blockedReason -cnotin @('localization_accumulator_reference_unproven', 'unsupported_generated_localization_key')) { return $false }
    }
    $true
}

# Game-source mode: unproven source fields of root rows the execution
# comparison matched. Get-ExecutionRows requires a proven value for every `en`
# and `zh-tw` expression of a matched unit (a literal, a proven call, a constant
# table or mod field reference, or the setting-derived pizazz call) equal to the
# observed construction row. Other language fields are never workset inputs or
# outputs; they must be observed as supported values in the final row.
function Test-ExecutionProvenRootFields($Document, $Run, $Rows) {
    if ($null -eq $Rows -or $null -eq $Rows.byId) { return $false }
    $gaps = @(Get-ExecutionUnresolvedGaps $Document)
    if ($gaps.Count -eq 0) { return $false }
    foreach ($gap in $gaps) {
        if ([string]$gap.reason -cnotin @('unproven_source_field', 'unproven_language_expression') -or
            [string]$gap.keyPath -cnotmatch '\A\$\.([A-Za-z_][A-Za-z0-9_]*)(?:\.([A-Za-z][A-Za-z0-9_-]*))?\z') { return $false }
        $key = $Matches[1]
        $language = $Matches[2]
        $units = @($Document.units | Where-Object { [string]$_.containerPath -ceq '$' -and [string]::Equals([string]$_.key, $key, [StringComparison]::Ordinal) })
        if ($units.Count -ne 1 -or $units[0].blockedReason -or -not $Rows.byId.ContainsKey([string]$units[0].unitId)) { return $false }
        if (-not $language -or $language -cin @('en', 'zh-tw')) { continue }
        $rowKey = 'return/' + $key
        if (-not (Test-LocalizationExecutionMapContains $Run.output.units $rowKey)) { return $false }
        $final = $Run.output.units[$rowKey]
        if (-not (Test-LocalizationExecutionMapContains $final $language) -or
            -not (Test-LocalizationExecutionSupportedValue $final[$language])) { return $false }
    }
    $true
}

function Get-ExecutionResolvedReasons($Document, $Coverage, [byte[]] $Bytes, $Run, [bool] $GeneratedPairVerified, $Environment, $Rows = $null) {
    $resolved = [Collections.Generic.List[string]]::new()
    $gameSourceMode = @($Run.output.gameSource.files).Count -gt 0
    $generatedDetails = @('unsupported_generated_localization_key','localization_accumulator_reference_unproven','accumulator_statement_unproven')
    foreach ($reason in @($Coverage.blockedReasons)) {
        $code = ([string]$reason).Split(':', 2)[0]
        if ($code -cin @('opaque_call_sequence_changed','opaque_expression_prelude_changed','document_prelude_unproven',
                'uncovered_language_fields','generated_prerequisite_opaque_expression')) {
            $resolved.Add([string]$reason)
            continue
        }
        if ($code -ceq 'ambiguous_key_path') {
            $prefix = 'ambiguous_key_path: '
            if (([string]$reason).StartsWith($prefix, [StringComparison]::Ordinal) -and
                ((Test-ExecutionSidecarConditionalKey $Document $Environment $Run ([string]$reason).Substring($prefix.Length)) -or
                    ($gameSourceMode -and $GeneratedPairVerified -and
                        (Test-ExecutionGeneratedReferenceKey $Document ([string]$reason).Substring($prefix.Length))))) {
                $resolved.Add([string]$reason)
            }
            continue
        }
        if ($code -ceq 'unproven_source_fields') {
            if ((Test-ExecutionUnprovenFieldsObserved $Document $Run) -or
                ($gameSourceMode -and (Test-ExecutionProvenRootFields $Document $Run $Rows))) { $resolved.Add([string]$reason) }
            continue
        }
        if ($code -ceq 'mixed_io_dofile_loader') {
            if (Test-ExecutionMixedLoaderCovered $Document $Environment $Run) { $resolved.Add([string]$reason) }
            continue
        }
        if ($code -ceq 'accumulator_statement_unproven' -and (Test-ExecutionAccumulatorStatementObserved $Document $Bytes $Run)) {
            $resolved.Add([string]$reason)
            continue
        }
        if (-not $gameSourceMode -or -not $GeneratedPairVerified) { continue }
        if ($code -cin @('unsupported_generated_localization_key','localization_accumulator_reference_unproven','uncovered_language_fields')) {
            $resolved.Add([string]$reason)
            continue
        }
        if ($code -ceq 'accumulator_statement_unproven' -and
            ((Test-ExecutionFirstPinnedRequire $Document $Bytes $Run) -or (Test-ExecutionGameSourceStatementObserved $Document $Bytes))) {
            $resolved.Add([string]$reason)
            continue
        }
        if ($code -ceq 'unproven_localization_units' -and @($Coverage.blockedUnits).Count -gt 0) {
            $safe = $true
            foreach ($unit in @($Coverage.blockedUnits)) {
                $detail = ([string]$unit.reason).Split(':', 2)[0]
                if ($detail -cnotin $generatedDetails -or ($detail -ceq 'accumulator_statement_unproven' -and
                        -not ((Test-ExecutionFirstPinnedRequire $Document $Bytes $Run) -or (Test-ExecutionGameSourceStatementObserved $Document $Bytes)))) {
                    $safe = $false; break
                }
            }
            if ($safe) { $resolved.Add([string]$reason) }
        }
    }
    @($resolved)
}

function Test-LocalizationExecutionSideloadName {
    # Same-directory Lua members only. The main file and every locale sidecar
    # (<stem>_localization_*.lua) are excluded; sidecars keep their absence proof.
    param([string] $MainName, [string] $Name)
    if ($MainName -cnotmatch '\A(?<stem>[A-Za-z0-9_-]+)_localization\.lua\z') { return $false }
    $stem = $Matches.stem
    $Name -cmatch '\A[A-Za-z0-9_-]+\.lua\z' -and -not [string]::Equals($Name, $MainName, [StringComparison]::OrdinalIgnoreCase) -and
        -not $Name.StartsWith($stem + '_localization_', [StringComparison]::OrdinalIgnoreCase)
}

function New-LocalizationExecutionSideload([string] $ModName, [string] $Directory, [string] $Name, [byte[]] $Bytes) {
    # DMF mod:io_dofile("<mod>/<path>") executes ./../mods/<mod>/<path>.lua.
    [ordered]@{ path = $ModName + '/' + $Directory + '/' + $Name.Substring(0, $Name.Length - 4); bytes = $Bytes
        sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant() }
}

function Get-LocalizationExecutionSideloads {
    # Binds the immutable OLD tree or the staged NEW snapshot of the main file's
    # directory. Only documents with mod:io_dofile calls receive side loads; the
    # driver still loads only paths the chunk requests, and the proof records them.
    param([Collections.IDictionary] $Source, [Collections.IDictionary] $Document, [scriptblock] $HeartbeatAction)
    if ($null -eq $Source -or $null -eq $Document -or -not ($Document['ioDofileLoaderCallCount'] -gt 0)) { return @() }
    $modName = ([string]$Source.modRelativePath -split '/')[-1]
    if ($modName -cnotmatch '\A[A-Za-z0-9_-]+\z') { return @() }
    $result = @()
    if ($Source.kind -ceq 'tree') {
        $prefix = [string]$Source.modRelativePath + '/'
        $main = [string]$Source.mainPath
        if ([string]$Source.commit -cnotmatch '\A[0-9a-f]{40}\z' -or -not $main.StartsWith($prefix, [StringComparison]::Ordinal) -or
            $main.Substring($prefix.Length) -cnotmatch '\A(?<dir>scripts/mods/[A-Za-z0-9_-]+)/(?<name>[A-Za-z0-9_-]+\.lua)\z') { return @() }
        $directory = $Matches.dir; $mainName = $Matches.name
        $entries = @(& git -C ([string]$Source.repository) -c core.quotePath=false ls-tree --full-tree ([string]$Source.commit) -- ($prefix + $directory + '/'))
        if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect localization side loads in the immutable Git tree.' }
        foreach ($entry in $entries) {
            if ($entry -cnotmatch '\A(?<mode>\d{6}) (?<type>[a-z]+) (?<oid>[0-9a-f]{40,64})\t(?<path>.+)\z') { throw 'Unexpected Git tree entry for localization side loads.' }
            $name = ($Matches.path -split '/')[-1]
            if (-not (Test-LocalizationExecutionSideloadName $mainName $name)) { continue }
            if ($Matches.mode -cne '100644' -or $Matches.type -cne 'blob') { throw 'Localization side load is not a regular immutable file.' }
            $bytes = Get-LocalizationGitBlobBytes -WorkingDirectory ([string]$Source.repository) -Object $Matches.oid -HeartbeatAction $HeartbeatAction
            $result += ,(New-LocalizationExecutionSideload $modName $directory $name $bytes)
        }
        foreach ($nested in @(Get-LocalizationExecutionNestedTargets $Document $modName $directory $mainName)) {
            # Exactly one regular blob at the literal path; anything else stays unbound.
            $path = $prefix + $nested.directory + '/' + $nested.name
            $entries = @(& git -C ([string]$Source.repository) -c core.quotePath=false ls-tree --full-tree ([string]$Source.commit) -- $path)
            if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect localization side loads in the immutable Git tree.' }
            if ($entries.Count -ne 1) { continue }
            if ($entries[0] -cnotmatch '\A(?<mode>\d{6}) (?<type>[a-z]+) (?<oid>[0-9a-f]{40,64})\t(?<path>.+)\z') { throw 'Unexpected Git tree entry for localization side loads.' }
            if (-not [string]::Equals($Matches.path, $path, [StringComparison]::Ordinal)) { continue }
            if ($Matches.mode -cne '100644' -or $Matches.type -cne 'blob') { throw 'Localization side load is not a regular immutable file.' }
            $bytes = Get-LocalizationGitBlobBytes -WorkingDirectory ([string]$Source.repository) -Object $Matches.oid -HeartbeatAction $HeartbeatAction
            $result += ,(New-LocalizationExecutionSideload $modName $nested.directory $nested.name $bytes)
        }
        return $result
    }
    if ($Source.kind -cne 'staged') { throw 'Unknown localization side-load source.' }
    $root = [IO.Path]::GetFullPath([string]$Source.root)
    $relative = [IO.Path]::GetRelativePath($root, [IO.Path]::GetFullPath([string]$Source.mainPath)).Replace('\', '/')
    if ($relative -cnotmatch '\A(?<dir>scripts/mods/[A-Za-z0-9_-]+)/(?<name>[A-Za-z0-9_-]+\.lua)\z') { return @() }
    $directory = $Matches.dir; $mainName = $Matches.name
    $full = Join-Path $root $directory
    if (Test-PortableReparseItem -Path $full -TrustedRoot $root -Label 'Localization side-load directory') { throw 'Localization side-load directory is a reparse point.' }
    foreach ($item in @(Get-ChildItem -LiteralPath $full -Force -ErrorAction Stop | Sort-Object Name -CaseSensitive)) {
        if (-not (Test-LocalizationExecutionSideloadName $mainName $item.Name)) { continue }
        if ($item.PSIsContainer -or (Test-PortableReparseItem -Path $item.FullName -TrustedRoot $root -Label 'Localization side load')) {
            throw 'Localization side load is not a regular file.'
        }
        $result += ,(New-LocalizationExecutionSideload $modName $directory $item.Name ([IO.File]::ReadAllBytes($item.FullName)))
    }
    foreach ($nested in @(Get-LocalizationExecutionNestedTargets $Document $modName $directory $mainName)) {
        # Walk each component with an exact, case-sensitive name match; reparse points fail.
        $current = $full; $found = $true
        foreach ($segment in @($nested.directory.Substring($directory.Length + 1) -split '/') + @($nested.name)) {
            $match = @(Get-ChildItem -LiteralPath $current -Force -ErrorAction Stop | Where-Object { [string]::Equals($_.Name, $segment, [StringComparison]::Ordinal) })
            if ($match.Count -ne 1) { $found = $false; break }
            if (Test-PortableReparseItem -Path $match[0].FullName -TrustedRoot $root -Label 'Localization side load') {
                throw 'Localization side load path contains a reparse point.'
            }
            $current = $match[0].FullName
        }
        if (-not $found) { continue }
        if ((Get-Item -LiteralPath $current -Force).PSIsContainer) { continue }
        $result += ,(New-LocalizationExecutionSideload $modName $nested.directory $nested.name ([IO.File]::ReadAllBytes($current)))
    }
    $result
}

function Get-LocalizationExecutionNestedTargets {
    # Literal io_dofile targets strictly below the localization file's directory
    # of the same MOD ("<mod>/<dir>/<sub>/.../<name>", no suffix). DMF appends ".lua".
    param([Collections.IDictionary] $Document, [string] $ModName, [string] $Directory, [string] $MainName)
    $prefix = $ModName + '/' + $Directory + '/'
    foreach ($target in @($Document['ioDofileLiteralTargets'])) {
        $text = [string]$target
        if (-not $text.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
        $relative = $text.Substring($prefix.Length)
        if ($relative -cnotmatch '\A(?<sub>[A-Za-z0-9_-]+(?:/[A-Za-z0-9_-]+)*)/(?<name>[A-Za-z0-9_-]+)\z') { continue }
        $name = $Matches.name + '.lua'
        [pscustomobject]@{ directory = $Directory + '/' + $Matches.sub; name = $name }
    }
}

function Get-LocalizationExecutionLoadedSideloads($Run, [object[]] $Sideloads) {
    # Loaded side loads with the SHA-256 of the bytes actually bound.
    $byPath = @{}
    foreach ($file in $Sideloads) { $byPath[[string]$file.path] = [string]$file.sha256 }
    @(foreach ($path in @($Run.output.loadedSideloads)) {
        if (-not $byPath.ContainsKey([string]$path)) { throw 'execution_invalid_binding' }
        [ordered]@{ path = [string]$path; sha256 = $byPath[[string]$path] }
    })
}

function Get-LocalizationExecutionHostEnvironment {
    # The active locale and the native sidecar probe are bound only for the exact
    # scanner-proven Loadout loader shape, and only after the caller verified that
    # no locale sidecar exists on that side. The probe is then known to return nil.
    # The game localization IDs are bound only for the exact scanner-proven Markers
    # game-pickup helper and loop (document gamePickupPassthrough).
    param([Collections.IDictionary] $Document, [bool] $SidecarAbsenceVerified)
    if ($null -eq $Document) { return $null }
    $environment = $null
    if ($SidecarAbsenceVerified -and
        $Document['zhTwSidecarLocaleBindingProven'] -eq $true -and $Document['zhTwSidecarNativeLoaderProven'] -eq $true -and
        [string]$Document['zhTwSidecarPath'] -cmatch '\A[A-Za-z0-9_-]+/scripts/mods/[A-Za-z0-9_-]+/[A-Za-z0-9_-]+_localization_zh-tw\.lua\z') {
        $environment = [ordered]@{ locale = 'zh-tw'; absentFiles = @('./../mods/' + [string]$Document.zhTwSidecarPath) }
    }
    if ($Document['gamePickupPassthrough'] -is [Collections.IDictionary] -and $Document['gamePickupPassthrough'].Count -gt 0) {
        if ($null -eq $environment) { $environment = [ordered]@{} }
        $environment.gameTextIds = @(@($Document['gamePickupPassthrough'].Values) | Sort-Object -Unique -CaseSensitive)
    }
    # Scanner-proven Markers settings templates are rewritten for execution.
    if (@($Document['settingTemplates']).Count -gt 0 -and $null -ne $Document['settingTemplates']) {
        if ($null -eq $environment) { $environment = [ordered]@{} }
        $environment.settingTemplates = @($Document['settingTemplates'])
    }
    $environment
}

function Invoke-LocalizationExecutionWithEnvironment([byte[]] $Bytes, $Environment, [string] $LuaJitPath, [string] $LuaJitReceiptPath,
    [string] $GameSourceRoot, [object[]] $Sideloads = @()) {
    $arguments = @{ Bytes = $Bytes; Sideloads = $Sideloads; LuaJitPath = $LuaJitPath; LuaJitReceiptPath = $LuaJitReceiptPath; GameSourceRoot = $GameSourceRoot }
    if ($null -ne $Environment) {
        if ($Environment.Contains('locale')) { $arguments.Locale = $Environment.locale; $arguments.AbsentFiles = $Environment.absentFiles }
        if ($Environment.Contains('gameTextIds')) { $arguments.GameTextIds = @($Environment.gameTextIds) }
        if ($Environment.Contains('settingTemplates')) { $arguments.SettingTemplates = @($Environment.settingTemplates) }
    }
    Invoke-LuaLocalizationExecution @arguments
}

function Set-LocalizationExecutionPair {
    [CmdletBinding()]
    param($Old, $New, [byte[]]$OldBytes, [byte[]]$NewBytes, $DynamicList, [string]$LuaJitPath, [string]$LuaJitReceiptPath,
        [string] $GameSourceRoot, [switch] $SidecarAbsenceVerified, [Collections.IDictionary] $OldSideloadSource,
        [Collections.IDictionary] $NewSideloadSource)
    $oldCoverage = Get-LocalizationSourceCoverage $Old $DynamicList
    $newCoverage = Get-LocalizationSourceCoverage $New $DynamicList $Old
    $all = @($oldCoverage.blockedReasons) + @($newCoverage.blockedReasons)
    if (-not @($all | Where-Object { $_.Split(':')[0] -cin $script:executionReasons }).Count) { return }
    $failed = $false
    $evidence = @()
    foreach ($side in @('old','new')) {
        $doc = if ($side -ceq 'old') { $Old } else { $New }
        $bytes = if ($side -ceq 'old') { ,$OldBytes } else { ,$NewBytes }
        $coverage = if ($side -ceq 'old') { $oldCoverage } else { $newCoverage }
        $environment = Get-LocalizationExecutionHostEnvironment $doc ([bool]$SidecarAbsenceVerified)
        $sideloadSource = if ($side -ceq 'old') { $OldSideloadSource } else { $NewSideloadSource }
        $sideloads = @(Get-LocalizationExecutionSideloads $sideloadSource $doc)
        $run = Invoke-LocalizationExecutionWithEnvironment $bytes $environment $LuaJitPath $LuaJitReceiptPath $GameSourceRoot $sideloads
        if ($run.symbolObservation) {
            $doc.executionFailure = 'execution_symbol_observation_unsupported:' + $run.symbolObservation
            $failed = $true
            continue
        }
        if (-not $run.succeeded) {
            $errorRecord = $run.blockers[0]
            $doc.executionFailure = $errorRecord.code
            if ($errorRecord.key) { $doc.executionFailure += ':' + $errorRecord.key }
            $failed = $true
            continue
        }
        try { $rows = Get-ExecutionRows $doc $run $(if ($null -ne $environment -and $environment.Contains('locale')) { $environment.locale }) }
        catch { $doc.executionFailure = $_.Exception.Message; $failed = $true; continue }
        $evidence += @{ document=$doc; bytes=$bytes; coverage=$coverage; run=$run; rows=$rows; environment=$environment
            loadedSideloads=(Get-LocalizationExecutionLoadedSideloads $run $sideloads) }
    }
    if ($failed) { return }
    try { Assert-ExecutionBorderPassthroughPair $Old $evidence[0].rows $New $evidence[1].rows }
    catch {
        foreach ($item in $evidence) { $item.document.executionFailure = $_.Exception.Message }
        return
    }
    $gameSourceMode = @($evidence[0].rows.gameSource.files).Count -gt 0 -and @($evidence[1].rows.gameSource.files).Count -gt 0
    $generatedPairVerified = $false
    if ($gameSourceMode) {
        try { Assert-GeneratedExecutionPair $evidence[0].rows $evidence[1].rows; $generatedPairVerified = $true }
        catch {
            foreach ($item in $evidence) { $item.document.executionFailure = $_.Exception.Message }
            return
        }
    }
    # Dynamic registration has no authorized writeback span, even for an empty table.
    if ($Old['unlocatedGlobalRegistration'] -or $New['unlocatedGlobalRegistration']) { return }
    if (@($evidence | Where-Object { @($_.rows.duplicateGroups).Count -gt 0 }).Count -gt 0) {
        foreach ($item in $evidence) { Merge-ExecutionDuplicateUnits $item.document @($item.rows.duplicateGroups) }
        $evidence[0].coverage = Get-LocalizationSourceCoverage $Old $DynamicList
        $evidence[1].coverage = Get-LocalizationSourceCoverage $New $DynamicList $Old
    }
    foreach ($item in $evidence) {
        $resolved = Get-ExecutionResolvedReasons $item.document $item.coverage $item.bytes $item.run $generatedPairVerified $item.environment $item.rows
        $item.document.executionProof = [ordered]@{
            driverSha256=$item.run.driverSha256; outputSha256=$item.run.outputSha256; luajitIntegrity=$item.run.luajitIntegrity
            gameSource=$item.rows.gameSource; resolvedReasons=$resolved
        }
        if ($null -ne $item.environment) { $item.document.executionProof.hostEnvironment = $item.environment }
        if (@($item.loadedSideloads).Count -gt 0) { $item.document.executionProof.sideloads = @($item.loadedSideloads) }
        if ($item.document.Contains('executionDuplicateGroups')) { $item.document.executionProof.duplicateGroups = @($item.document.executionDuplicateGroups) }
        $item.document.executionRows = $item.rows.byId
        $item.document.executionConstructionRows = $item.rows.constructionById
        $item.document.executionGeneratedRows = $item.rows.generated
        $item.document.executionPassthroughRows = $item.rows.passthrough
        foreach ($unit in $item.document.units) {
            if ($item.rows.byId.ContainsKey([string]$unit.unitId)) {
                $unit.executionEn = $item.rows.byId[$unit.unitId]['en']
                $unit.executionValues = [ordered]@{
                    final = $item.rows.byId[$unit.unitId]
                    construction = $item.rows.constructionById[$unit.unitId]
                }
                $finalZhTw = $item.rows.byId[$unit.unitId]
                $constructionZhTw = $item.rows.constructionById[$unit.unitId]
                $finalHasZhTw = $finalZhTw.ContainsKey('zh-tw')
                $constructionHasZhTw = $null -ne $constructionZhTw -and $constructionZhTw.ContainsKey('zh-tw')
                $zhTwChanged = $finalHasZhTw -ne $constructionHasZhTw
                if (-not $zhTwChanged -and $finalHasZhTw) {
                    $zhTwChanged = -not (Test-LocalizationExecutionValueEqual $finalZhTw['zh-tw'] $constructionZhTw['zh-tw'])
                }
                if ($zhTwChanged) {
                    $unit.executionZhTwPostprocessed = $true
                    if ($finalHasZhTw -and (Test-LocalizationExecutionSupportedValue $finalZhTw['zh-tw'])) {
                        $unit.executionFinalZhTw = $finalZhTw['zh-tw']
                    }
                }
            } elseif (-not ($gameSourceMode -and $unit.blockedReason -cin @(
                    'unsupported_generated_localization_key','localization_accumulator_reference_unproven'))) {
                throw "execution_missing_static_unit:$($unit.unitId)"
            }
        }
        if ($gameSourceMode -and $generatedPairVerified -and
            @($resolved | Where-Object { $_.StartsWith('unproven_localization_units:', [StringComparison]::Ordinal) }).Count -gt 0) {
            $item.document.units = @($item.document.units | Where-Object {
                -not ($_.containerPath -ceq '$generated' -and $_.blockedReason -cin @(
                    'unsupported_generated_localization_key','localization_accumulator_reference_unproven'))
            })
        }
    }
}

function Assert-LocalizationExecutionOutput {
    [CmdletBinding()]
    param($Old, $New, $Output, [byte[]] $Bytes, $DynamicList, [string] $LuaJitPath, [string] $LuaJitReceiptPath,
        [string] $GameSourceRoot, [Collections.IDictionary] $Workset, [switch] $SidecarAbsenceVerified,
        [Collections.IDictionary] $SideloadSource)
    if (-not $New.Contains('executionProof')) { return }
    $environment = Get-LocalizationExecutionHostEnvironment $Output ([bool]$SidecarAbsenceVerified)
    $newEnvironment = if ($New.executionProof.Contains('hostEnvironment')) { $New.executionProof.hostEnvironment }
    if ((ConvertTo-Json -InputObject $environment -Depth 5 -Compress) -cne (ConvertTo-Json -InputObject $newEnvironment -Depth 5 -Compress)) {
        throw 'execution_survival_failed:host_environment_changed'
    }
    $sideloads = @(Get-LocalizationExecutionSideloads $SideloadSource $Output)
    $run = Invoke-LocalizationExecutionWithEnvironment $Bytes $environment $LuaJitPath $LuaJitReceiptPath $GameSourceRoot $sideloads
    if ($run.symbolObservation) { throw ('execution_survival_failed:execution_symbol_observation_unsupported:' + $run.symbolObservation) }
    if (-not $run.succeeded) { throw ('execution_survival_failed:' + $run.blockers[0].code + ':' + $run.blockers[0].key) }
    try { $rows = Get-ExecutionRows $Output $run $(if ($null -ne $environment -and $environment.Contains('locale')) { $environment.locale }) }
    catch {
        $failure = $_.Exception.Message
        if ($failure -cmatch '^execution_static_mismatch:((?:return|global)/.+)$') {
            $failedPath = $Matches[1]
            foreach ($failedUnit in $Output.units) {
                $root = if ($failedUnit.containerPath -ceq 'global' -or $failedUnit.containerPath.StartsWith('global.')) { 'global' } else { '$' }
                $section = if ($root -ceq 'global') { 'global' } else { 'return' }
                $path = $section + '/' + ($failedUnit.containerPath.Substring($root.Length) + '.' + $failedUnit.key).TrimStart('.')
                if ($path -cne $failedPath) { continue }
                foreach ($expression in @($failedUnit.sourceExpression, $failedUnit.zhTwExpression)) {
                    if ($null -ne $expression -and (Test-LuaModLocalizeCall ([string]$expression.raw))) {
                        throw "execution_survival_failed:$($failedUnit.key)"
                    }
                }
            }
        }
        throw ('execution_survival_failed:' + $failure)
    }
    # The merged OUTPUT units are then matched to NEW's units by ID below.
    Merge-ExecutionDuplicateUnits $Output @($rows.duplicateGroups) -RequireUniformZhTw
    $oldUnits = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($unit in $Old.units) { $oldUnits.Add([string]$unit.unitId, $unit) }
    $outputUnits = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($unit in $Output.units) { $outputUnits.Add([string]$unit.unitId, $unit) }
    foreach ($unit in $New.units) {
        $id = $unit.unitId
        if (-not $rows.byId.ContainsKey($id)) { throw "execution_survival_failed:$($unit.key)" }
        if (-not $outputUnits.ContainsKey($id)) { throw "execution_survival_failed:$($unit.key)" }
        $outputUnit = $outputUnits[$id]
        $outputValues = [ordered]@{ final=$rows.byId[$id]; construction=$rows.constructionById[$id] }
        if (-not (Test-LocalizationExecutionRowsEqual $unit.executionValues $outputValues 'en')) { throw "execution_survival_failed:$($unit.key)" }
        $oldUnit = if ($oldUnits.ContainsKey($id)) { $oldUnits[$id] }
        $decision = Get-LocalizationExecutionDecision $oldUnit $unit
        if ($decision.action -ceq 'NONE' -and
            -not (Test-LocalizationExecutionFinalRowsEqual $unit.executionValues $outputValues 'zh-tw')) {
            throw "execution_survival_failed:$($unit.key)"
        }
        if ($decision.action -ceq 'RESTORE_OLD_ZH_TW' -and $null -ne $oldUnit -and
            -not (Test-LocalizationExecutionFinalRowsEqual $oldUnit.executionValues $outputValues 'zh-tw')) {
            throw "execution_survival_failed:$($unit.key)"
        }
        $outputRow = $rows.byId[$id]
        $constructionRow = $rows.constructionById[$id]
        $constructedHasZhTw = $null -ne $constructionRow -and $constructionRow.ContainsKey('zh-tw')
        $finalHasZhTw = $outputRow.ContainsKey('zh-tw')
        $localizedSource = $decision.changeType -ceq 'localized_source' -and $decision.action -ceq 'NONE'
        $generatedUntranslated = $unit.containerPath -ceq '$generated'
        $preserveNew = $false
        $approvedUnits = @()
        if ($decision.action -ceq 'AI_REQUIRED' -and $null -ne $Workset) {
            $approvedUnits = @($Workset.units | Where-Object { [string]::Equals([string]$_.unitId, [string]$id, [StringComparison]::Ordinal) })
            if ($approvedUnits.Count -ne 1 -or [string]$approvedUnits[0].action -cne 'AI_REQUIRED') {
                throw "execution_survival_failed:$($unit.key)"
            }
            $preserveNew = [string]::Equals([string]$approvedUnits[0].reviewStatus, 'preserved') -and
                $null -eq $approvedUnits[0].suggestedZhTwExpression
        }
        if (($finalHasZhTw -and -not (Test-LocalizationExecutionSupportedValue $outputRow['zh-tw'])) -or
            (-not $finalHasZhTw -and -not $localizedSource -and -not $generatedUntranslated -and -not $preserveNew)) {
            throw "execution_survival_failed:$($unit.key)"
        }
        if ($preserveNew) {
            if (($null -eq $unit.zhTwExpression) -ne ($null -eq $outputUnit.zhTwExpression) -or
                ($null -ne $unit.zhTwExpression -and
                    -not [string]::Equals([string]$unit.zhTwExpression.raw, [string]$outputUnit.zhTwExpression.raw, [StringComparison]::Ordinal)) -or
                -not (Test-LocalizationExecutionRowsEqual $unit.executionValues $outputValues 'zh-tw') -or
                -not (Test-LocalizationExecutionFinalRowsEqual $unit.executionValues $outputValues 'zh-tw')) {
                throw "execution_survival_failed:$($unit.key)"
            }
        }
        elseif ($decision.action -ceq 'AI_REQUIRED') {
            $approvedExpression = $null
            if ($null -ne $Workset) {
                if ([string]$approvedUnits[0].reviewStatus -cne 'approved' -or
                    [string]::IsNullOrWhiteSpace([string]$approvedUnits[0].suggestedZhTwExpression)) {
                    throw "execution_survival_failed:$($unit.key)"
                }
                $approvedExpression = Get-LocalizationApprovedExpressionText -Text ([string]$approvedUnits[0].suggestedZhTwExpression) -NewlineStyle ([string]$Workset.new.newline)
            }
            else {
                if ($null -ne $outputUnit.zhTwExpression) { $approvedExpression = [string]$outputUnit.zhTwExpression.raw }
            }
            $approvedZhTw = if ($null -ne $approvedExpression) { Get-LuaExecutionProvenValue $approvedExpression } else { $null }
            if ([string]::IsNullOrWhiteSpace($approvedExpression) -or
                ((Test-LuaModLocalizeCall $approvedExpression) -and $approvedZhTw -isnot [Collections.IDictionary]) -or
                $null -eq $outputUnit.zhTwExpression -or
                -not [string]::Equals([string]$outputUnit.zhTwExpression.raw, $approvedExpression, [StringComparison]::Ordinal) -or
                $null -eq $constructionRow -or -not $constructionRow.ContainsKey('zh-tw') -or
                -not (Test-LocalizationExecutionSupportedValue $constructionRow['zh-tw']) -or
                ($constructionRow['zh-tw'] -is [Collections.IDictionary] -and $null -eq $approvedZhTw) -or
                ($null -ne $approvedZhTw -and
                    -not (Test-LocalizationExecutionValueEqual $constructionRow['zh-tw'] $approvedZhTw))) {
                throw "execution_survival_failed:$($unit.key)"
            }
        }
        $postprocessed = $constructedHasZhTw -ne $finalHasZhTw
        if (-not $postprocessed -and $constructedHasZhTw) {
            $postprocessed = -not (Test-LocalizationExecutionValueEqual $constructionRow['zh-tw'] $outputRow['zh-tw'])
        }
        if ($postprocessed) {
            $outputUnit.executionZhTwPostprocessed = $true
            if ($finalHasZhTw -and (Test-LocalizationExecutionSupportedValue $outputRow['zh-tw'])) {
                $outputUnit.executionFinalZhTw = $outputRow['zh-tw']
            }
        }
    }
    $newPassthrough = if ($New.Contains('executionPassthroughRows')) { $New.executionPassthroughRows } else { [ordered]@{} }
    if ((ConvertTo-Json -InputObject $newPassthrough -Depth 20 -Compress) -cne (ConvertTo-Json -InputObject $rows.passthrough -Depth 20 -Compress)) {
        throw 'execution_survival_failed:locale_passthrough_changed'
    }
    try { Assert-LocalizationExecutionGeneratedPair $New.executionGeneratedRows $rows.generated 'OUTPUT' }
    catch { throw ('execution_survival_failed:' + $_.Exception.Message) }
    $actual = Get-LocalizationSourceCoverage $Output $DynamicList $New
    if ($Output['unlocatedGlobalRegistration']) { throw 'execution_survival_failed:unlocated_field' }
    $resolved = Get-ExecutionResolvedReasons $Output $actual $Bytes $run $true $environment $rows
    if (@($run.gameSource.files).Count -gt 0 -and
        @($resolved | Where-Object { $_.StartsWith('unproven_localization_units:', [StringComparison]::Ordinal) }).Count -gt 0) {
        $Output.units = @($Output.units | Where-Object {
            -not ($_.containerPath -ceq '$generated' -and $_.blockedReason -cin @(
                'unsupported_generated_localization_key','localization_accumulator_reference_unproven'))
        })
    }
    foreach ($unit in $Output.units) {
        if (-not $New.executionRows.ContainsKey($unit.unitId)) { throw "execution_survival_failed:$($unit.key)" }
    }
    $Output.executionProof = [ordered]@{ outputSha256=$run.outputSha256; driverSha256=$run.driverSha256
        gameSource=$run.gameSource; resolvedReasons=$resolved }
    if ($Output.Contains('executionDuplicateGroups')) { $Output.executionProof.duplicateGroups = @($Output.executionDuplicateGroups) }
    if ($null -ne $environment) { $Output.executionProof.hostEnvironment = $environment }
    $loaded = @(if ($run.succeeded) { Get-LocalizationExecutionLoadedSideloads $run $sideloads })
    $newLoaded = if ($New.executionProof.Contains('sideloads')) { @($New.executionProof.sideloads) } else { @() }
    if ((ConvertTo-Json -InputObject @($loaded) -Depth 5 -Compress) -cne (ConvertTo-Json -InputObject @($newLoaded) -Depth 5 -Compress)) {
        throw 'execution_survival_failed:sideloads_changed'
    }
    if ($loaded.Count -gt 0) { $Output.executionProof.sideloads = $loaded }
}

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
    # The scanner recognizes this method's syntax as opaque, but a mod binding
    # is not a locale proof until the controlled driver has executed it.
    foreach ($unit in $Document.units) {
        foreach ($expression in @($unit.sourceExpression, $unit.zhTwExpression)) {
            if ($null -eq $expression -or -not ([string]$expression.raw).Contains('localize', [StringComparison]::Ordinal)) { continue }
            if (Test-LuaModLocalizeCall ([string]$expression.raw)) {
                if (-not $reasons.Contains('document_prelude_unproven')) { $reasons.Add('document_prelude_unproven') }
            }
        }
    }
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
    $unresolvedGaps = @(Get-ExecutionUnresolvedGaps $Document)
    if ($unresolvedGaps.Count) { $reasons.Add('unproven_source_fields: ' + (($unresolvedGaps | ForEach-Object { $_.key + ' (' + $_.reason + ')' }) -join ', ')) }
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
    $unprovenFields = $Document.sourceInventory.unprovenFields
    $resolvedDuplicateFields = $null
    if ($Document.Contains('executionDuplicateGroups')) {
        # Proven duplicate constructor keys are resolved by execution evidence;
        # keep their gaps for audit only.
        $resolvedDuplicateFields = @($unprovenFields | Where-Object { $unresolvedGaps -notcontains $_ })
        $unprovenFields = $unresolvedGaps
    }
    $resolvedUnprovenFields = $null
    if ($Document.Contains('executionProof')) {
        foreach ($reason in $Document.executionProof.resolvedReasons) {
            if ($reason.Split(':')[0] -cin $script:executionReasons -and $reasons.Remove($reason) -and
                $reason.Split(':')[0] -ceq 'unproven_source_fields') {
                # Structured blockers come from unprovenFields; keep the gaps for audit only.
                $resolvedUnprovenFields = $unprovenFields
                $unprovenFields = @()
            }
        }
    }
    $coverage = [ordered]@{
        version = 2; unitCount = $Document.units.Count
        keyPaths = $Document.sourceInventory.keyPaths
        keyPathsProven = $reasons.Count -eq 0
        categories = @(
            $categories = @('named-language-table', 'positional-array', 'dynamic-assignment', 'numeric-loop', 'literal-helper', 'literal-list-loop')
            if ($Document.sourceInventory.Contains('moodExtraNames')) { $categories += 'mood-list-loop' }
            # Keep coverage of documents without this shape byte-identical.
            if (@($methods | Where-Object method -CEQ 'literal-pairs-loop').Count) { $categories += 'literal-pairs-loop' }
            foreach ($category in $categories) {
                [ordered]@{ method = $category; unitCount = @($methods | Where-Object method -CEQ $category).Count }
            }
        )
        units = $methods; blockedUnits = $blocked; uncoveredLanguageFields = $uncovered; unprovenFields = $unprovenFields
        runtimePrefixes = $prefixes; dynamicSources = $Document.sourceInventory.dynamicSources
        dynamicEntryCount = if ($dynamic -and $null -ne $DynamicList -and $DynamicList.Contains('rows')) { $DynamicList.rows.Count } elseif ($dynamic) { $null } else { 0 }
        dynamicList = if ($dynamic) { $DynamicList } else { $null }
        blockedReasons = @($reasons)
    }
    if ($null -ne $resolvedUnprovenFields) { $coverage.executionResolvedUnprovenFields = $resolvedUnprovenFields }
    if ($null -ne $resolvedDuplicateFields) { $coverage.executionResolvedDuplicateFields = $resolvedDuplicateFields }
    if ($Document.Contains('executionFailure')) { $coverage.executionFailure = $Document.executionFailure }
    if ($Document.Contains('executionProof')) { $coverage.executionProof = $Document.executionProof }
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
    $blockedReasons = @($actual.blockedReasons)
    if ($actual['executionFailure'] -clike 'execution_symbol_observation_unsupported:*') {
        $blockedReasons += $actual.executionFailure
    }
    if ($blockedReasons.Count) { throw "Localization source coverage BLOCKED ($Side): $($blockedReasons -join '; ')" }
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
            elseif ($old.Contains('executionEn') -and $new.Contains('executionEn') -and
                -not (Test-LocalizationExecutionValueEqual $old.executionEn $new.executionEn)) { 'source_changed_requires_review' }
            elseif (-not $old.Contains('executionEn') -and ($null -eq $old.sourceExpression -or $null -eq $new.sourceExpression -or
                -not [string]::Equals($old.sourceExpression.canonical, $new.sourceExpression.canonical))) { 'source_changed_requires_review' }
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

Export-ModuleMember -Function Get-LocalizationExecutionHostEnvironment, Get-LocalizationExecutionSideloads, Set-LocalizationExecutionPair, Assert-LocalizationExecutionOutput, Assert-LocalizationExecutionGeneratedWorkset, Get-LocalizationDynamicListEvidence, Get-LocalizationWorksetDynamicList, Get-LocalizationSourceCoverage, Assert-LocalizationSourceCoverage, Get-LocalizationZhTwSurvival, Assert-LocalizationZhTwSurvival, Get-LocalizationExecutionGeneratedUnitId, New-LocalizationExecutionGeneratedUnit
