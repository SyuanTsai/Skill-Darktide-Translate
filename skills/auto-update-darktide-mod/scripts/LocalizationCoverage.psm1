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
    'localization_accumulator_reference_unproven','accumulator_statement_unproven','unproven_localization_units')

function Get-ExecutionUnitSection($Unit) {
    $container = [string]$Unit.containerPath
    if ($container -ceq 'global' -or $container.StartsWith('global.', [StringComparison]::Ordinal)) { return 'global' }
    if ($container -ceq 'backend') { return 'backend' }
    'return'
}

function Add-ExecutionAliasRow($Document, $Alias, $Rows, $Construction, $Located, $GeneratedWrites, [bool] $GameSourceMode) {
    # The proven accumulator alias shares the target's table, so execution
    # emits a second row for it. That row is located only through the single
    # target unit, and must equal the target row both finally and at construction.
    $aliasKey = 'return/' + [string]$Alias['key']
    $targetKey = 'return/' + [string]$Alias['targetKey']
    $targets = @($Document.units | Where-Object {
        [string]::Equals([string]$_.containerPath, '$') -and [string]::Equals([string]$_.key, [string]$Alias['targetKey'], [StringComparison]::Ordinal)
    })
    $constructionEqual = $Construction.ContainsKey($aliasKey) -eq $Construction.ContainsKey($targetKey)
    if ($constructionEqual -and $Construction.ContainsKey($aliasKey)) {
        $constructionEqual = Test-LocalizationExecutionGeneratedValueMapEqual $Construction[$targetKey] $Construction[$aliasKey]
    }
    $failure = "execution_static_mismatch:$aliasKey"
    if ($targets.Count -ne 1 -or -not [string]::Equals([string]$targets[0].unitId, [string]$Alias['targetUnitId'], [StringComparison]::Ordinal) -or -not $Located.Contains($targetKey)) { throw $failure }
    if (-not $Rows.ContainsKey($aliasKey) -or $Located.Contains($aliasKey)) { throw $failure }
    if ($GameSourceMode -and $GeneratedWrites.Contains($aliasKey)) { throw $failure }
    if (-not (Test-LocalizationExecutionGeneratedValueMapEqual $Rows[$targetKey] $Rows[$aliasKey])) { throw $failure }
    if (-not $constructionEqual) { throw $failure }
    $null = $Located.Add($aliasKey)
}

function Get-ExecutionRows($Document, $Run) {
    $rows = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($section in @($Run.output.units, $Run.output.globalStrings)) {
        foreach ($key in $section.Keys) { $rows.Add($key, $section[$key]) }
    }
    $construction = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($section in @($Run.output.constructionUnits, $Run.output.constructionGlobalStrings)) {
        foreach ($key in $section.Keys) { $construction.Add($key, $section[$key]) }
    }
    # Native backend rows hold the modeled en and zh-tw lookups. Nothing can
    # change them after registration, so their construction row is the final row.
    $backendRows = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if (([Collections.IDictionary]$Run.output).Contains('backendStrings')) {
        foreach ($key in $Run.output.backendStrings.Keys) {
            if (-not ([string]$key).StartsWith('backend/', [StringComparison]::Ordinal)) { throw "execution_unit_without_static_location:$key" }
            $rows.Add($key, $Run.output.backendStrings[$key])
            $null = $backendRows.Add($key)
        }
    }
    $gameSourceMode = @($Run.output.gameSource.files).Count -gt 0
    $generatedWrites = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($path in @($Run.output.generatedKeyWrites)) { $null = $generatedWrites.Add([string]$path) }
    $byId = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $constructionById = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $located = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($unit in $Document.units) {
        $section = Get-ExecutionUnitSection $unit
        $root = if ($section -ceq 'return') { '$' } else { $section }
        $path = ($unit.containerPath.Substring($root.Length) + '.' + $unit.key).TrimStart('.')
        $key = $section + '/' + $path
        if ($section -ceq 'backend' -and $backendRows.Contains($key)) {
            # The zh-tw run falls back to en when the table has no zh-tw entry.
            # That fallback must equal en, and is then not a zh-tw value.
            $backendRow = $rows[$key]
            $normalized = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            $normalized.Add('en', $backendRow['en'])
            if ($null -ne $unit.zhTwExpression) { $normalized.Add('zh-tw', $backendRow['zh-tw']) }
            elseif (-not [string]::Equals([string]$backendRow['zh-tw'], [string]$backendRow['en'], [StringComparison]::Ordinal)) {
                throw "execution_static_mismatch:$key"
            }
            $rows[$key] = $normalized
            $construction[$key] = $normalized
            $null = $backendRows.Remove($key)
        }
        if (-not $rows.ContainsKey($key)) {
            # A syntactically unresolved dynamic assignment has no static source
            # location. In pinned game-source mode, its actual emitted rows are
            # checked below against generated write evidence on both sides.
            if ($gameSourceMode -and $unit.blockedReason -cin @(
                    'unsupported_generated_localization_key','localization_accumulator_reference_unproven')) { continue }
            throw "execution_missing_static_unit:$key"
        }
        if (-not $located.Add($key)) { throw "execution_key_collision:$key" }
        $row = $rows[$key]
        if (-not $row.ContainsKey('en')) { throw "execution_missing_static_unit:$key" }
        $constructionRow = if ($construction.ContainsKey($key)) { $construction[$key] } else { $null }
        $symbolicZhTw = ($row.ContainsKey('zh-tw') -and $row['zh-tw'] -is [Collections.IDictionary]) -or
            ($null -ne $constructionRow -and $constructionRow.ContainsKey('zh-tw') -and $constructionRow['zh-tw'] -is [Collections.IDictionary])
        $comparisonRow = if ($gameSourceMode -or $symbolicZhTw) { $constructionRow } else { $row }
        if ($gameSourceMode -and $generatedWrites.Contains($key)) { throw "execution_unit_without_static_location:$key" }
        if ($unit.Contains('sideloadPath')) {
            # Enemy registry rows come from all-literal name tables: the final and
            # construction rows both carry exactly the static en and zh-tw literals.
            foreach ($registryRow in @($row, $constructionRow)) {
                if ($null -eq $registryRow) { throw "execution_static_mismatch:$key" }
                foreach ($language in @('en', 'zh-tw')) {
                    $expression = if ($language -ceq 'en') { $unit.sourceExpression } else { $unit.zhTwExpression }
                    $literal = if ($null -ne $expression) { Get-LuaExecutionLiteral ([string]$expression.raw) } else { $null }
                    if ($registryRow.ContainsKey($language) -ne ($null -ne $literal) -or
                        ($null -ne $literal -and -not (Test-LocalizationExecutionValueEqual $literal $registryRow[$language]))) {
                        throw "execution_static_mismatch:$key"
                    }
                }
            }
        }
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
            if (($gameSourceMode -or $symbolicConstruction) -and $null -eq $literal) { throw "execution_static_mismatch:$key" }
            if ($null -ne $literal -and ($null -eq $staticRow -or -not $staticRow.ContainsKey($language) -or
                -not (Test-LocalizationExecutionValueEqual $literal $staticRow[$language]))) {
                throw "execution_static_mismatch:$key"
            }
        }
        $byId.Add($unit.unitId, $row)
        $constructionById.Add($unit.unitId, $comparisonRow)
    }
    if ($Document -is [Collections.IDictionary] -and $Document.Contains('accumulatorAlias') -and $null -ne $Document['accumulatorAlias']) {
        Add-ExecutionAliasRow $Document $Document.accumulatorAlias $rows $construction $located $generatedWrites $gameSourceMode
    }
    $generated = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($key in $rows.Keys) {
        if ($located.Contains($key)) { continue }
        if (-not $gameSourceMode -or -not $generatedWrites.Contains($key)) { throw "execution_unit_without_static_location:$key" }
        $initial = if ($construction.ContainsKey($key)) { $construction[$key] } else { [ordered]@{} }
        $generated.Add($key, [ordered]@{ final=$rows[$key]; construction=$initial })
    }
    [ordered]@{ rows=$rows; byId=$byId; constructionById=$constructionById; generated=$generated; generatedWrites=$generatedWrites; gameSource=$Run.output.gameSource }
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
    foreach ($path in $OldInfo.generatedWrites) {
        if ($OldInfo.rows.ContainsKey($path) -and -not $OldInfo.generated.ContainsKey($path)) {
            throw "execution_unit_without_static_location:$path"
        }
    }
    foreach ($path in $NewInfo.generatedWrites) {
        if ($NewInfo.rows.ContainsKey($path) -and -not $NewInfo.generated.ContainsKey($path)) {
            throw "execution_unit_without_static_location:$path"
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
    $start = [int64]$statement.startByte
    $length = [int64]$statement.lengthByte
    if ($start -lt 0 -or $length -le 0 -or $start + $length -gt $Bytes.LongLength) { return $false }
    try {
        $range = [byte[]]::new([int]$length)
        [Array]::Copy($Bytes, [int]$start, $range, 0, [int]$length)
        $rangeText = [Text.UTF8Encoding]::new($false, $true).GetString($range)
        if (-not [string]::Equals($rangeText, [string]$statement.text, [StringComparison]::Ordinal)) { return $false }
        $path = ConvertFrom-LuaQuotedLiteral -Expression ([string]$statement.tokens[5])
    }
    catch { return $false }
    $expected = if ($path.EndsWith('.lua', [StringComparison]::Ordinal)) { $path } else { $path + '.lua' }
    @($Run.output.gameSource.files | Where-Object { [string]::Equals([string]$_.path, $expected, [StringComparison]::Ordinal) }).Count -eq 1
}

function Get-ExecutionResolvedReasons($Document, $Coverage, [byte[]] $Bytes, $Run, [bool] $GeneratedPairVerified) {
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
        if (-not $gameSourceMode -or -not $GeneratedPairVerified) { continue }
        if ($code -cin @('unsupported_generated_localization_key','localization_accumulator_reference_unproven','uncovered_language_fields')) {
            $resolved.Add([string]$reason)
            continue
        }
        if ($code -ceq 'accumulator_statement_unproven' -and (Test-ExecutionFirstPinnedRequire $Document $Bytes $Run)) {
            $resolved.Add([string]$reason)
            continue
        }
        if ($code -ceq 'unproven_localization_units' -and @($Coverage.blockedUnits).Count -gt 0) {
            $safe = $true
            foreach ($unit in @($Coverage.blockedUnits)) {
                $detail = ([string]$unit.reason).Split(':', 2)[0]
                if ($detail -cnotin $generatedDetails -or ($detail -ceq 'accumulator_statement_unproven' -and -not (Test-ExecutionFirstPinnedRequire $Document $Bytes $Run))) {
                    $safe = $false; break
                }
            }
            if ($safe) { $resolved.Add([string]$reason) }
        }
    }
    @($resolved)
}

function Set-LocalizationExecutionPair {
    [CmdletBinding()]
    param($Old, $New, [byte[]]$OldBytes, [byte[]]$NewBytes, $DynamicList, [string]$LuaJitPath, [string]$LuaJitReceiptPath,
        [string] $GameSourceRoot)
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
        $run = Invoke-LuaLocalizationExecution -Bytes $bytes -Sideloads (Get-LuaEnemyRegistrySideloads $doc) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -GameSourceRoot $GameSourceRoot
        if (-not $run.succeeded) {
            $errorRecord = $run.blockers[0]
            $doc.executionFailure = $errorRecord.code
            if ($errorRecord.key) { $doc.executionFailure += ':' + $errorRecord.key }
            $failed = $true
            continue
        }
        if ($run.symbolObservation) {
            $doc.executionFailure = 'execution_symbol_observation_unsupported:' + $run.symbolObservation
            $failed = $true
            continue
        }
        try { $rows = Get-ExecutionRows $doc $run }
        catch { $doc.executionFailure = $_.Exception.Message; $failed = $true; continue }
        $evidence += @{ document=$doc; bytes=$bytes; coverage=$coverage; run=$run; rows=$rows }
    }
    if ($failed) { return }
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
    foreach ($item in $evidence) {
        $resolved = Get-ExecutionResolvedReasons $item.document $item.coverage $item.bytes $item.run $generatedPairVerified
        $item.document.executionProof = [ordered]@{
            driverSha256=$item.run.driverSha256; outputSha256=$item.run.outputSha256; luajitIntegrity=$item.run.luajitIntegrity
            gameSource=$item.rows.gameSource; resolvedReasons=$resolved
        }
        $item.document.executionRows = $item.rows.byId
        $item.document.executionConstructionRows = $item.rows.constructionById
        $item.document.executionGeneratedRows = $item.rows.generated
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
        [string] $GameSourceRoot, [Collections.IDictionary] $Workset)
    if (-not $New.Contains('executionProof')) { return }
    $run = Invoke-LuaLocalizationExecution -Bytes $Bytes -Sideloads (Get-LuaEnemyRegistrySideloads $Output) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -GameSourceRoot $GameSourceRoot
    if (-not $run.succeeded) { throw ('execution_survival_failed:' + $run.blockers[0].code + ':' + $run.blockers[0].key) }
    if ($run.symbolObservation) { throw ('execution_survival_failed:execution_symbol_observation_unsupported:' + $run.symbolObservation) }
    try { $rows = Get-ExecutionRows $Output $run }
    catch {
        $failure = $_.Exception.Message
        if ($failure -cmatch '^execution_static_mismatch:((?:return|global|backend)/.+)$') {
            $failedPath = $Matches[1]
            foreach ($failedUnit in $Output.units) {
                $section = Get-ExecutionUnitSection $failedUnit
                $root = if ($section -ceq 'return') { '$' } else { $section }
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
    try { Assert-LocalizationExecutionGeneratedPair $New.executionGeneratedRows $rows.generated 'OUTPUT' }
    catch { throw ('execution_survival_failed:' + $_.Exception.Message) }
    $actual = Get-LocalizationSourceCoverage $Output $DynamicList $New
    if ($Output['unlocatedGlobalRegistration']) { throw 'execution_survival_failed:unlocated_field' }
    $resolved = Get-ExecutionResolvedReasons $Output $actual $Bytes $run $true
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
            # A removed enemy registry entry is never an accepted deletion.
            if ($unit.Contains('sideloadPath') -and -not $ids.Contains($unit.unitId)) {
                $reasons.Add('enemy_registry_unit_removed: ' + $unit.key)
                continue
            }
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
    if ($Document.Contains('executionProof')) {
        foreach ($reason in $Document.executionProof.resolvedReasons) {
            if ($reason.Split(':')[0] -cin $script:executionReasons) { $null = $reasons.Remove($reason) }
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
                if ($old.Contains('sideloadPath')) { 'enemy_registry_unit_removed' }
                elseif ($paths.Contains($old.containerPath + '.' + $old.key)) { 'localization_key_no_longer_unit' }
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
        if ([string]::Equals($entry.reason, 'enemy_registry_unit_removed')) { throw "OLD zh-tw survival BLOCKED: enemy_registry_unit_removed: $($entry.key)" }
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

Export-ModuleMember -Function Set-LocalizationExecutionPair, Assert-LocalizationExecutionOutput, Assert-LocalizationExecutionGeneratedWorkset, Get-LocalizationDynamicListEvidence, Get-LocalizationWorksetDynamicList, Get-LocalizationSourceCoverage, Assert-LocalizationSourceCoverage, Get-LocalizationZhTwSurvival, Assert-LocalizationZhTwSurvival, Get-LocalizationExecutionGeneratedUnitId, New-LocalizationExecutionGeneratedUnit
