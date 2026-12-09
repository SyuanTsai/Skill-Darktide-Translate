# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

Set-StrictMode -Version Latest

$script:LocalizationBlockerDescriptors = @{
    ambiguous_key_path = @{ stage = 'scan'; missingEvidence = '需提供可唯一定位該 Lua 鍵路徑的靜態證據。' }
    accumulator_statement_unproven = @{ stage = 'scan'; missingEvidence = '需證明該累加器敘述不會改變本地化輸出。' }
    unproven_source_fields = @{ stage = 'coverage'; missingEvidence = '需證明每個來源語言欄位都屬於可支援的本地化單元。' }
    unproven_localization_units = @{ stage = 'coverage'; missingEvidence = '需補足每個本地化單元缺少的靜態證據。' }
    opaque_call_sequence_changed = @{ stage = 'coverage'; missingEvidence = '需證明 OLD/NEW 的不透明呼叫序列不會改變本地化輸出。' }
    opaque_expression_prelude_changed = @{ stage = 'coverage'; missingEvidence = '需證明前置程式變更不會改變該不透明運算式的輸出。' }
    get_mod_target_changed = @{ stage = 'coverage'; missingEvidence = '需證明 OLD/NEW 的 get_mod 目標變更不會改變本地化輸出。' }
    get_mod_prelude_changed = @{ stage = 'coverage'; missingEvidence = '需證明 OLD/NEW 的 get_mod 前置程式變更不會改變本地化輸出。' }
    localization_key_no_longer_unit = @{
        stage = 'unit-classification'
        missingEvidence = '需確認該鍵在 NEW 中不再是本地化單元，並決定是否放棄既有繁中。'
        untranslatedMissingEvidence = '需證明該鍵在 NEW 中的新形態，以及其不再是本地化單元。'
        humanDecisionTemplate = '確認 OLD 已有繁中的鍵 `<key>` 在 NEW 不再是本地化單元後，是否放棄該既有繁中。'
    }
    localization_entry_not_unique = @{ stage = 'locate'; missingEvidence = '需提供唯一可識別的本地化入口檔案。' }
    localization_structure_not_static = @{ stage = 'scan'; missingEvidence = '需提供可由靜態掃描識別的本地化結構。' }
    no_proven_localization_units = @{ stage = 'scan'; missingEvidence = '需證明至少一個可支援的本地化單元。' }
    uncovered_language_fields = @{ stage = 'coverage'; missingEvidence = '需將所有語言欄位納入已證明的本地化單元。' }
    mixed_io_dofile_loader = @{ stage = 'coverage'; missingEvidence = '需證明載入器與同檔執行內容的完整本地化輸出。' }
    syntax_unverified_luajit_unavailable = @{ stage = 'execution-proof'; missingEvidence = '需提供已驗證且符合 pin 的 LuaJIT 語法檢查證據。' }
}
foreach ($code in @('document_control_flow_unproven', 'document_environment_escape', 'document_prelude_unproven',
        'document_prerequisite_shadowed', 'document_return_shape_unproven', 'duplicate_generated_locale',
        'duplicate_generated_localization_key', 'duplicate_language_field', 'duplicate_static_key',
        'generated_control_flow_unproven', 'generated_helper_binding_unproven', 'generated_input_row_key_unproven',
        'generated_input_rows_unproven', 'generated_key_affix_not_literal', 'generated_literal_overlay_target_unproven',
        'generated_local_table_unproven', 'generated_locale_length_mismatch', 'generated_locale_order_unproven',
        'generated_output_language_fields_unproven', 'generated_positional_literal_value_unproven',
        'generated_prerequisite_opaque_expression', 'generated_root_assignment_overwrites_descendant',
        'generated_row_not_literal', 'generated_sidecar_literal_value_unproven', 'generated_sidecar_structure_unproven',
        'inline_positional_key_collision', 'lexical_error_invalid_escape', 'lexical_error_invalid_long_delimiter',
        'lexical_error_invalid_or_unsupported_number', 'lexical_error_unterminated_long_comment',
        'lexical_error_unterminated_long_string', 'lexical_error_unterminated_quoted_string', 'localization_accumulator_reassigned',
        'localization_accumulator_reference_unproven', 'localization_accumulator_unproven', 'unmapped_language_table',
        'unproven_computed_key', 'unsupported_generated_localization_assignment',
        'unsupported_generated_localization_call', 'unsupported_generated_localization_key')) {
    $script:LocalizationBlockerDescriptors[$code] = @{ stage = 'scan'; missingEvidence = '需提供可由靜態掃描完整證明的 Lua 本地化結構。' }
}
foreach ($code in @('dynamic_candidates_require_review', 'dynamic_entries_uncovered', 'dynamic_list_evidence_conflict',
        'dynamic_list_evidence_hash_mismatch', 'dynamic_list_evidence_path_changed',
        'dynamic_list_map_missing', 'dynamic_list_mapping_incomplete', 'dynamic_list_mapping_invalid',
        'dynamic_list_source_missing', 'dynamic_list_source_unproven', 'dynamic_mood_key_collision',
        'dynamic_mood_loop_unproven', 'dynamic_mood_name_duplicate', 'dynamic_mood_name_missing',
        'dynamic_mood_name_table_unproven', 'dynamic_mood_name_value_unproven',
        'game_localize_passthrough_prefix_collision')) {
    $script:LocalizationBlockerDescriptors[$code] = @{ stage = 'coverage'; missingEvidence = '需補足並驗證完整的動態本地化覆蓋證據。' }
}
foreach ($code in @('missing_en_source_expression', 'uncovered_language_field', 'unproven_language_expression',
        'unproven_source_field')) {
    $script:LocalizationBlockerDescriptors[$code] = @{ stage = 'unit-classification'; missingEvidence = '需證明該鍵的語言欄位可被安全分類為本地化單元。' }
}
foreach ($code in @('syntax_invalid', 'syntax_unverified_compiler_failed', 'syntax_unverified_luajit_unsafe_path',
        'syntax_unverified_luajit_version_mismatch', 'syntax_unverified_timeout')) {
    $script:LocalizationBlockerDescriptors[$code] = @{ stage = 'execution-proof'; missingEvidence = '需提供通過受信任 LuaJIT 執行檢查的語法證據。' }
}
foreach ($code in @('dynamic_mood_write_unproven', 'generated_binding_changed_requires_review',
        'generated_literal_overlay_write_unproven', 'generated_positional_locale_requires_review',
        'generated_positional_zh_cn_value_unproven', 'generated_positional_zh_tw_missing',
        'generated_positional_zh_tw_output_removed', 'generated_shared_literal_translation_requires_preservation_review',
        'generated_shared_translation_span_requires_review', 'generated_sidecar_locale_binding_unproven',
        'generated_sidecar_missing', 'generated_sidecar_path_unproven',
        'generated_sidecar_preserves_old_zh_tw_with_changed_source', 'generated_sidecar_zh_tw_differs_from_old',
        'generated_sidecar_zh_tw_without_old_positional_value', 'generated_zh_tw_preserved_in_sidecar')) {
    $script:LocalizationBlockerDescriptors[$code] = @{ stage = 'apply-plan'; missingEvidence = '需證明此產生式本地化寫入計畫不會改變未授權的 Lua 位元組或翻譯。' }
}

function Get-LocalizationBlockerDescriptor {
    param([Parameter(Mandatory)][string] $Code, [string] $Key, [string] $Scope, [Nullable[bool]] $OldHasZhTw)

    $entry = $script:LocalizationBlockerDescriptors[$Code]
    if ($Code -ceq 'execution_symbol_observation_unsupported') {
        $entry = @{ stage = 'execution-proof'; missingEvidence = '需要證明含符號值的 Lua 執行未使用等值比較或動態方括號鍵。' }
    }
    elseif ($Code.StartsWith('execution_', [StringComparison]::Ordinal)) {
        $entry = @{ stage = 'execution-proof'; missingEvidence = 'Controlled execution must reproduce the source and localization output.' }
    }
    if ($null -eq $entry -and $Code.StartsWith('integrity_receipt_', [StringComparison]::Ordinal)) {
        $entry = @{ stage = 'luajit-integrity'; missingEvidence = '需提供通過完整性驗證的 LuaJIT 安裝收據與檔案證據。' }
    }
    if ($null -eq $entry) {
        return [ordered]@{
            stage = 'unknown'
            missingEvidence = '需提供足以解除此阻擋原因的可驗證技術證據。'
            humanDecision = $null
        }
    }
    $decision = $null
    if ($entry.ContainsKey('humanDecisionTemplate') -and ($null -eq $OldHasZhTw -or [bool]$OldHasZhTw)) {
        $decisionKey = if ([string]::IsNullOrWhiteSpace($Key)) { '<unknown>' } else { $Key }
        $decision = [ordered]@{
            required = $true
            decision = ([string]$entry.humanDecisionTemplate).Replace('<key>', $decisionKey)
        }
    }
    [ordered]@{
        stage = [string]$entry.stage
        missingEvidence = if ($Code -ceq 'localization_key_no_longer_unit' -and $null -ne $OldHasZhTw -and -not [bool]$OldHasZhTw) {
            [string]$entry.untranslatedMissingEvidence
        } elseif ($Scope -ceq 'unit' -and $Code -ceq 'opaque_call_sequence_changed') {
            '需證明該鍵的英文輸出在 OLD/NEW 間等價或已改變。'
        } else { [string]$entry.missingEvidence }
        humanDecision = $decision
    }
}

function New-LocalizationBlocker {
    param(
        [Parameter(Mandatory)][string] $Code,
        [AllowNull()] $DetailCode,
        [Parameter(Mandatory)][ValidateSet('unit', 'document')][string] $Scope,
        [AllowNull()] $Side,
        [AllowNull()] $Key,
        [AllowNull()] $Expression,
        [Nullable[bool]] $OldHasZhTw
    )
    $comparisonCodes = @('opaque_call_sequence_changed', 'opaque_expression_prelude_changed', 'get_mod_target_changed',
        'get_mod_prelude_changed', 'localization_key_no_longer_unit')
    if ($Code -cin $comparisonCodes) { $Side = 'old-new' }
    $descriptor = Get-LocalizationBlockerDescriptor -Code $Code -Key $Key -Scope $Scope -OldHasZhTw $OldHasZhTw
    [ordered]@{
        code = $Code; detailCode = $DetailCode; scope = $Scope; side = $Side; key = $Key; expression = $Expression
        stage = $descriptor.stage; missingEvidence = $descriptor.missingEvidence; humanDecision = $descriptor.humanDecision
    }
}

function ConvertTo-LocalizationBlockers {
    param(
        [Parameter(Mandatory)][string] $Reason,
        [Parameter(Mandatory)][ValidateSet('unit', 'document')][string] $Scope,
        [AllowNull()] $Side,
        [AllowNull()] $Key,
        [Nullable[bool]] $OldHasZhTw
    )

    $separator = $Reason.IndexOf(':', [StringComparison]::Ordinal)
    $code = if ($separator -ge 0) { $Reason.Substring(0, $separator).Trim() } else { $Reason.Trim() }
    $detail = if ($separator -ge 0) { $Reason.Substring($separator + 1).Trim() } else { $null }
    if ($separator -lt 0 -and $Reason -match '^(lexical_error_[a-z0-9_]+)\s+(.+)$') {
        $code = $Matches[1]
        $detail = $Matches[2]
    }
    if ($separator -lt 0 -and $null -eq $detail -and $Reason.Contains(', ')) {
        return @([regex]::Split($Reason, [regex]::Escape(', ')) | Where-Object { $_ } | ForEach-Object {
            ConvertTo-LocalizationBlockers -Reason $_ -Scope $Scope -Side $Side -Key $Key -OldHasZhTw $OldHasZhTw
        })
    }
    if ($code -cin @('unproven_source_fields', 'unproven_localization_units')) {
        if ([string]::IsNullOrEmpty($detail)) {
            return @(New-LocalizationBlocker -Code $code -DetailCode $null -Scope $Scope -Side $Side -Key $null -Expression $detail -OldHasZhTw $OldHasZhTw)
        }
        $listSeparator = if ($code -ceq 'unproven_localization_units') { '; ' } else { ', ' }
        $items = @([regex]::Split($detail, [regex]::Escape($listSeparator)) | Where-Object { $_ })
        $parsed = [Collections.Generic.List[object]]::new()
        foreach ($rawItem in $items) {
            $item = $rawItem.Trim()
            if ($item -notmatch '^(?<key>.+?) \((?<detail>[^()]+)\)$') {
                return @(New-LocalizationBlocker -Code $code -DetailCode $null -Scope $Scope -Side $Side -Key $null -Expression $detail -OldHasZhTw $OldHasZhTw)
            }
            $parsed.Add((New-LocalizationBlocker -Code $code -DetailCode $Matches.detail -Scope $Scope -Side $Side -Key $Matches.key -Expression $null -OldHasZhTw $OldHasZhTw))
        }
        return @($parsed)
    }
    if ($code -ceq 'execution_symbol_observation_unsupported') {
        return @(New-LocalizationBlocker -Code $code -Scope $Scope -Side $Side -Expression $detail)
    }
    if ($code.StartsWith('execution_', [StringComparison]::Ordinal)) {
        return @(New-LocalizationBlocker -Code $code -Scope $Scope -Side $Side -Key $detail)
    }
    if ($code -cin @('ambiguous_key_path', 'accumulator_statement_unproven')) {
        return @(New-LocalizationBlocker -Code $code -DetailCode $null -Scope $Scope -Side $Side -Key $Key -Expression $detail -OldHasZhTw $OldHasZhTw)
    }
    if ($code -cin @('opaque_expression_prelude_changed', 'localization_key_no_longer_unit')) {
        $parsedKey = if ([string]::IsNullOrWhiteSpace($Key)) { $detail } else { $Key }
        if ($code -ceq 'localization_key_no_longer_unit' -and $null -ne $parsedKey) {
            if ($parsedKey.StartsWith('$.', [StringComparison]::Ordinal)) { $parsedKey = $parsedKey.Substring(2) }
            elseif ($parsedKey.StartsWith('$[', [StringComparison]::Ordinal)) { $parsedKey = $parsedKey.Substring(1) }
        }
        return @(New-LocalizationBlocker -Code $code -DetailCode $null -Scope $Scope -Side $Side -Key $parsedKey -Expression $null -OldHasZhTw $OldHasZhTw)
    }
    @(New-LocalizationBlocker -Code $code -DetailCode $null -Scope $Scope -Side $Side -Key $Key -Expression $detail -OldHasZhTw $OldHasZhTw)
}

function ConvertTo-OptionalLocalizationBlockerValue {
    param([AllowNull()] $Value, [switch] $PreserveEmptyString)

    if ($null -eq $Value) { return $null }
    $text = [string]$Value
    if (-not $PreserveEmptyString -and [string]::IsNullOrEmpty($text)) { return $null }
    $text
}

function Get-LocalizationUnitBlockerKey {
    param([AllowNull()] $ContainerPath, [AllowNull()] $Key, [switch] $PreserveEmptyString)

    $keyText = ConvertTo-OptionalLocalizationBlockerValue -Value $Key -PreserveEmptyString:$PreserveEmptyString
    if ($null -eq $keyText) { return $null }
    $containerText = ConvertTo-OptionalLocalizationBlockerValue -Value $ContainerPath
    if ($null -eq $containerText -or $containerText -ceq '$') { return $keyText }

    # Match the scanner's key-path convention: bracketed segments attach
    # directly, while ordinary segments use a dot separator.
    $path = if ($keyText.StartsWith('[', [StringComparison]::Ordinal)) {
        $containerText + $keyText
    } else {
        $containerText + '.' + $keyText
    }
    if ($path.StartsWith('$.', [StringComparison]::Ordinal)) { return $path.Substring(2) }
    if ($path.StartsWith('$[', [StringComparison]::Ordinal)) { return $path.Substring(1) }
    $path
}

function Get-LocalizationBlockerMemberValue {
    param([AllowNull()] $InputObject, [Parameter(Mandatory)][string] $Name)

    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { return $InputObject[$Name] }
        return $null
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -ne $property) { return $property.Value }
    $null
}

function Get-LocalizationStructuredUnitBlockerKey {
    param(
        [Parameter(Mandatory)] $Unit,
        [Parameter(Mandatory)][ValidateSet('old', 'new')][string] $Side,
        [object[]] $Records,
        [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.HashSet[int]] $UsedRecordIndexes
    )

    $key = Get-LocalizationBlockerMemberValue -InputObject $Unit -Name key
    $containerPath = Get-LocalizationBlockerMemberValue -InputObject $Unit -Name containerPath
    $unitId = ConvertTo-OptionalLocalizationBlockerValue -Value (Get-LocalizationBlockerMemberValue -InputObject $Unit -Name unitId)
    $reason = ConvertTo-OptionalLocalizationBlockerValue -Value (Get-LocalizationBlockerMemberValue -InputObject $Unit -Name reason)
    $keyText = ConvertTo-OptionalLocalizationBlockerValue -Value $key
    $containerText = ConvertTo-OptionalLocalizationBlockerValue -Value $containerPath
    $matchIndex = $null

    foreach ($matchKind in @('unitId', 'path', 'keyReason', 'key')) {
        if ($null -ne $matchIndex) { break }
        if ($matchKind -ceq 'unitId' -and $null -eq $unitId) { continue }
        if ($matchKind -ceq 'path' -and ($null -eq $containerText -or $null -eq $keyText)) { continue }
        if ($matchKind -cin @('keyReason', 'key') -and $null -eq $keyText) { continue }
        for ($index = 0; $index -lt @($Records).Count; $index++) {
            if ($UsedRecordIndexes.Contains($index)) { continue }
            $sideUnit = Get-LocalizationBlockerMemberValue -InputObject $Records[$index] -Name $Side
            if ($null -eq $sideUnit) { continue }
            $candidateKey = ConvertTo-OptionalLocalizationBlockerValue -Value (Get-LocalizationBlockerMemberValue -InputObject $sideUnit -Name key)
            $isMatch = switch ($matchKind) {
                'unitId' {
                    $candidateUnitId = ConvertTo-OptionalLocalizationBlockerValue -Value (Get-LocalizationBlockerMemberValue -InputObject $sideUnit -Name unitId)
                    $null -ne $candidateUnitId -and $candidateUnitId -ceq $unitId
                }
                'path' {
                    $candidateContainer = ConvertTo-OptionalLocalizationBlockerValue -Value (Get-LocalizationBlockerMemberValue -InputObject $sideUnit -Name containerPath)
                    $candidateKey -ceq $keyText -and $candidateContainer -ceq $containerText
                }
                'keyReason' {
                    $candidateReason = ConvertTo-OptionalLocalizationBlockerValue -Value (Get-LocalizationBlockerMemberValue -InputObject $sideUnit -Name blockedReason)
                    $candidateKey -ceq $keyText -and $null -ne $reason -and $candidateReason -ceq $reason
                }
                default { $candidateKey -ceq $keyText }
            }
            if ($isMatch) { $matchIndex = $index; break }
        }
    }

    if ($null -ne $matchIndex) {
        $null = $UsedRecordIndexes.Add([int]$matchIndex)
        if ($null -eq $containerText) {
            $sideUnit = Get-LocalizationBlockerMemberValue -InputObject $Records[$matchIndex] -Name $Side
            $containerPath = Get-LocalizationBlockerMemberValue -InputObject $sideUnit -Name containerPath
        }
    }
    Get-LocalizationUnitBlockerKey -ContainerPath $containerPath -Key $key
}

function Get-LocalizationBlockingReport {
    param(
        [Parameter(Mandatory)][string] $Status,
        [object[]] $Records = @(),
        [Collections.IDictionary] $OldCoverage,
        [Collections.IDictionary] $NewCoverage,
        [string] $Reason,
        [AllowNull()] $Side
    )

    $blockers = [Collections.Generic.List[object]]::new()
    foreach ($record in @($Records)) {
        if ([string]::IsNullOrWhiteSpace([string]$record.blockedReason)) { continue }
        $recordCode = ([string]$record.blockedReason).Split(':', 2)[0].Split(' ', 2)[0]
        $recordKey = Get-LocalizationUnitBlockerKey -ContainerPath $record.containerPath -Key $record.key `
            -PreserveEmptyString:($recordCode -ceq 'ambiguous_key_path')
        $oldHasZhTw = if ($recordCode -ceq 'localization_key_no_longer_unit') {
            $null -ne $record.old -and
                $null -ne (Get-LocalizationBlockerMemberValue -InputObject $record.old -Name zhTwExpression)
        } else { $null }
        foreach ($blocker in @(ConvertTo-LocalizationBlockers -Reason ([string]$record.blockedReason) -Scope unit -Side $null -Key $recordKey -OldHasZhTw $oldHasZhTw)) { $blockers.Add($blocker) }
    }
    $unitCodes = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($blocker in $blockers) { $null = $unitCodes.Add([string]$blocker.code) }
    foreach ($coverageEntry in @(@{ side = 'old'; value = $OldCoverage }, @{ side = 'new'; value = $NewCoverage })) {
        if ($null -eq $coverageEntry.value) { continue }
        if ($coverageEntry.value['executionFailure']) {
            foreach ($blocker in @(ConvertTo-LocalizationBlockers -Reason $coverageEntry.value.executionFailure -Scope document -Side $coverageEntry.side)) {
                $blockers.Add($blocker)
            }
        }
        $structuredCodes = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $usedUnitRecordIndexes = [Collections.Generic.HashSet[int]]::new()
        if ($coverageEntry.value.Contains('unprovenFields')) {
            $null = $structuredCodes.Add('unproven_source_fields')
            foreach ($field in @($coverageEntry.value.unprovenFields)) {
                if ($null -eq $field) { continue }
                $detailCode = ConvertTo-OptionalLocalizationBlockerValue -Value $field.reason
                $hasKeyPath = if ($field -is [Collections.IDictionary]) { $field.Contains('keyPath') }
                    else { $null -ne $field.PSObject.Properties['keyPath'] }
                $keyPath = ConvertTo-OptionalLocalizationBlockerValue -Value `
                    (Get-LocalizationBlockerMemberValue -InputObject $field -Name keyPath)
                if ($hasKeyPath) {
                    $key = if ($null -eq $keyPath) { $null }
                        elseif ($keyPath.StartsWith('$.', [StringComparison]::Ordinal)) { $keyPath.Substring(2) }
                        elseif ($keyPath.StartsWith('$[', [StringComparison]::Ordinal)) { $keyPath.Substring(1) }
                        else { $keyPath }
                }
                else {
                    $key = Get-LocalizationUnitBlockerKey `
                        -ContainerPath (Get-LocalizationBlockerMemberValue -InputObject $field -Name containerPath) -Key $field.key
                }
                $blockers.Add((New-LocalizationBlocker -Code unproven_source_fields -DetailCode $detailCode `
                    -Scope document -Side $coverageEntry.side -Key $key -Expression $null))
            }
        }
        if ($coverageEntry.value.Contains('blockedUnits')) {
            $null = $structuredCodes.Add('unproven_localization_units')
            foreach ($unit in @($coverageEntry.value.blockedUnits)) {
                if ($null -eq $unit) { continue }
                $detailCode = ConvertTo-OptionalLocalizationBlockerValue -Value $unit.reason
                $key = Get-LocalizationStructuredUnitBlockerKey -Unit $unit -Side $coverageEntry.side `
                    -Records $Records -UsedRecordIndexes $usedUnitRecordIndexes
                $blockers.Add((New-LocalizationBlocker -Code unproven_localization_units -DetailCode $detailCode `
                    -Scope document -Side $coverageEntry.side -Key $key -Expression $null))
            }
        }
        foreach ($coverageReason in @($coverageEntry.value.blockedReasons)) {
            $reasonCode = ([string]$coverageReason).Split(':', 2)[0].Trim()
            if ($structuredCodes.Contains($reasonCode)) { continue }
            if ($unitCodes.Contains($reasonCode) -and $reasonCode -cin @('opaque_call_sequence_changed', 'get_mod_target_changed', 'get_mod_prelude_changed')) { continue }
            $scope = if ($reasonCode -ceq 'localization_key_no_longer_unit') { 'unit' } else { 'document' }
            $oldHasZhTw = if ($reasonCode -ceq 'localization_key_no_longer_unit' -and $unitCodes.Contains($reasonCode)) { $false } else { $null }
            foreach ($blocker in @(ConvertTo-LocalizationBlockers -Reason ([string]$coverageReason) -Scope $scope `
                    -Side $coverageEntry.side -Key $null -OldHasZhTw $oldHasZhTw)) { $blockers.Add($blocker) }
        }
    }
    if ($blockers.Count -eq 0 -and -not [string]::IsNullOrWhiteSpace($Reason) -and $Status -cne 'ready' -and $Status -cne 'automation-excluded') {
        foreach ($blocker in @(ConvertTo-LocalizationBlockers -Reason $Reason -Scope document -Side $Side -Key $null)) { $blockers.Add($blocker) }
    }
    $deduplicated = [Collections.Generic.List[object]]::new()
    $blockersByIdentity = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($blocker in $blockers) {
        $identity = @($blocker.code, $blocker.detailCode, $blocker.scope, $blocker.side, $blocker.key,
            $blocker.expression) -join "`0"
        if (-not $blockersByIdentity.ContainsKey($identity)) {
            $blockersByIdentity.Add($identity, $blocker)
            $deduplicated.Add($blocker)
            continue
        }

        $existing = $blockersByIdentity[$identity]
        $existingRequiresDecision = $null -ne $existing.humanDecision -and [bool]$existing.humanDecision.required
        $candidateRequiresDecision = $null -ne $blocker.humanDecision -and [bool]$blocker.humanDecision.required
        if (-not $existingRequiresDecision -and $candidateRequiresDecision) {
            $existing['humanDecision'] = $blocker.humanDecision
        }
    }
    $humanDecisions = [Collections.Generic.List[string]]::new()
    $decisionSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($blocker in $deduplicated) {
        if ($null -ne $blocker.humanDecision -and $blocker.humanDecision.required -and $decisionSet.Add([string]$blocker.humanDecision.decision)) {
            $humanDecisions.Add([string]$blocker.humanDecision.decision)
        }
    }
    $outcome = if ($Status -ceq 'ready') { 'ready' }
        elseif ($Status -ceq 'automation-excluded') { 'automation-excluded' }
        elseif ($humanDecisions.Count -gt 0) { 'needs-human-decision' }
        elseif ($deduplicated.Count -eq 0 -and $Status -cin @('applying', 'applied')) { 'ready' }
        else { 'technical-block' }
    [ordered]@{
        blockingContract = 'localization-blockers-v1'; outcome = $outcome
        blockers = @($deduplicated); humanDecisions = @($humanDecisions)
    }
}
Import-Module (Join-Path $PSScriptRoot 'LuaLocalizationScanner.psm1')
Import-Module (Join-Path $PSScriptRoot 'PathSafety.psm1')

Import-Module (Join-Path $PSScriptRoot 'LuaLocalizationScanner.psm1') -Scope Local -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'PathSafety.psm1') -Scope Local -ErrorAction Stop

function Assert-LocalizationWorksetPassthroughCoverage {
    param([string[]] $Prefixes, [object[]] $Units, [string[]] $Keys = @())

    # Exact game-pickup passthrough keys: no OLD or NEW unit may sit at or under
    # such a key, so no OLD zh-tw translation is silently replaced by game text.
    foreach ($key in $Keys) {
        if (-not $key) { continue }
        foreach ($unit in $Units) {
            $container = [string]$unit.containerPath
            if (([string]::Equals($container, '$') -and ([string]::Equals([string]$unit.key, $key) -or ([string]$unit.key).StartsWith('[', [StringComparison]::Ordinal))) -or
                [string]::Equals($container, '$.' + $key) -or $container.StartsWith('$.' + $key + '.', [StringComparison]::Ordinal) -or
                $container.StartsWith('$[', [StringComparison]::Ordinal)) {
                throw "A game-pickup passthrough output could replace a known localization key: $($unit.containerPath) / $($unit.key)"
            }
        }
    }

    foreach ($prefix in $Prefixes) {
        if (-not $prefix) { continue }
        foreach ($unit in $Units) {
            if (Test-LuaLocalizationUnitInRootNamespace $unit $prefix) {
                throw "A game-localized output could overwrite a known localization key: $($unit.containerPath) / $($unit.key)"
            }
        }
    }
}

function Get-LocalizationWorksetSidecarRelativePath {
    param([Collections.IDictionary] $Document, [string] $ModRelativePath, [string] $MainRelativePath)

    if (-not $Document['zhTwSidecarLocaleBindingProven'] -or
        $MainRelativePath -cnotmatch '\Ascripts/mods/[A-Za-z0-9_-]+/[A-Za-z0-9_-]+_localization\.lua\z') { return }
    $sidecar = $MainRelativePath -creplace '_localization\.lua$', '_localization_zh-tw.lua'
    $modName = ($ModRelativePath -split '/')[-1]
    if ([string]::Equals([string]$Document.zhTwSidecarPath, ($modName + '/' + $sidecar))) { $sidecar }
}

function Test-LocalizationWorksetStagedSidecarAbsent {
    param([string] $StagingRoot, [string] $RelativeSidecar)

    if (-not $RelativeSidecar) { return $false }
    $sidecar = Join-Path $StagingRoot $RelativeSidecar
    $directory = Split-Path -Parent $sidecar
    if (Test-PortableReparseItem -Path $directory -TrustedRoot $StagingRoot -Label 'Localization sidecar directory') {
        return $false
    }
    $prefix = (Split-Path -Leaf $sidecar) -creplace 'zh-tw\.lua$', ''
    @(Get-ChildItem -LiteralPath $directory -Force -ErrorAction Stop | Where-Object {
        $_.Name.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -and
            $_.Name.EndsWith('.lua', [StringComparison]::OrdinalIgnoreCase)
    }).Count -eq 0
}

function Test-LocalizationWorksetTreeSidecarAbsent {
    param([string] $Repository, [string] $Commit, [string] $ModRelativePath, [string] $RelativeSidecar)

    if (-not $RelativeSidecar -or $Commit -cnotmatch '^[a-f0-9]{40}$') { return $false }
    $paths = @(& git -C $Repository -c core.quotePath=false ls-tree -r -t --name-only $Commit -- $ModRelativePath)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot independently inspect the localization sidecar in the immutable Git tree.' }
    $prefix = $ModRelativePath + '/' + ($RelativeSidecar -creplace 'zh-tw\.lua$', '')
    @($paths | Where-Object {
        $_.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -and
            $_.EndsWith('.lua', [StringComparison]::OrdinalIgnoreCase)
    }).Count -eq 0
}

# A repeated New re-proves execution like the first run and Apply: it drops the
# scanner-proven conditional sidecar units whenever sidecar evidence exists and
# binds the sidecar as absent only after re-verifying the staged directory and
# the immutable OLD tree.
function Get-LocalizationWorksetRerunSidecarAbsence {
    param([Collections.IDictionary] $Workset, [Collections.IDictionary] $OldDocument, [Collections.IDictionary] $NewDocument,
        [string] $Repository, [string] $Commit, [string] $ModRelativePath, [string] $StagingRoot, [string] $NewMainPath)

    $evidence = $Workset.new['zhTwSidecar']
    if ($null -eq $evidence) { return $false }
    $OldDocument.units = @($OldDocument.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
    $NewDocument.units = @($NewDocument.units | Where-Object { -not $_['conditionalZhTwSidecar'] })
    if ($evidence['absenceVerified'] -ne $true) { return $false }
    $oldPath = [string]$Workset.old.path
    $oldSidecar = if ($oldPath.StartsWith($ModRelativePath + '/', [StringComparison]::Ordinal)) {
        Get-LocalizationWorksetSidecarRelativePath -Document $OldDocument -ModRelativePath $ModRelativePath `
            -MainRelativePath $oldPath.Substring($ModRelativePath.Length + 1)
    }
    $newSidecar = Get-LocalizationWorksetSidecarRelativePath -Document $NewDocument -ModRelativePath $ModRelativePath `
        -MainRelativePath ([IO.Path]::GetRelativePath($StagingRoot, $NewMainPath).Replace('\', '/'))
    if (-not ($oldSidecar -and $newSidecar -and (Test-LocalizationWorksetStagedSidecarAbsent $StagingRoot $newSidecar) -and
        (Test-LocalizationWorksetTreeSidecarAbsent $Repository $Commit $ModRelativePath $oldSidecar))) {
        throw 'Localization sidecar evidence requires separate review before re-running New.'
    }
    $true
}

function Get-LocalizationWorksetSharedTableOffsets {
    param([object[]] $Units)
    $tableOffsets = [Collections.Generic.HashSet[long]]::new()
    $sharedOffsets = [Collections.Generic.HashSet[long]]::new()
    foreach ($unit in $Units) {
        if ($null -ne $unit.tableOpenByte -and -not $tableOffsets.Add([long]$unit.tableOpenByte)) {
            $null = $sharedOffsets.Add([long]$unit.tableOpenByte)
        }
    }
    ,$sharedOffsets
}

function Test-LocalizationWorksetPositionalAppend {
    param([Collections.IDictionary] $Unit)

    return $null -ne $Unit -and [bool]$Unit['positionalLocale'] -and
        -not $Unit['blockedReason'] -and $null -eq $Unit['zhTwExpression'] -and
        $null -ne $Unit['positionalWrite'] -and [int]$Unit.positionalWrite.languageCount -eq 2
}

function Get-LocalizationWorksetPositionalZhCnValue {
    param([Collections.IDictionary] $Unit)
    if ($Unit.Contains('positionalZhCnValue')) { return $Unit.positionalZhCnValue }
    # Older worksets recorded this proof only alongside write metadata.
    if ($null -ne $Unit['positionalWrite']) { return $Unit.positionalWrite['zhCnValue'] }
}

function Get-LocalizationWorksetPositionalDecision {
    param([Collections.IDictionary] $OldUnit, [Collections.IDictionary] $NewUnit, [switch] $ReviewSimplifiedChanges)

    $action = 'AI_REQUIRED'
    if ($null -ne $OldUnit -and $null -ne $OldUnit.zhTwExpression -and
        [string]::Equals($OldUnit.sourceExpression.raw, $NewUnit.sourceExpression.raw)) {
        $action = 'RESTORE_OLD_ZH_TW'
        if ($ReviewSimplifiedChanges) {
            $oldZhCn = Get-LocalizationWorksetPositionalZhCnValue $OldUnit
            $newZhCn = Get-LocalizationWorksetPositionalZhCnValue $NewUnit
            if ($oldZhCn -isnot [string] -or $newZhCn -isnot [string]) {
                return [ordered]@{ changeType = 'blocked'; action = 'BLOCKED'; blockedReason = 'generated_positional_zh_cn_value_unproven' }
            }
            if (-not [string]::Equals($oldZhCn, $newZhCn)) { $action = 'AI_REQUIRED' }
        }
    }
    [ordered]@{ changeType = 'missing_zh_tw'; action = $action; blockedReason = $null }
}

function Get-LocalizationWorksetPositionalInsertions {
    param([object[]] $ParsedUnits, [object[]] $ReviewedUnits, [switch] $ReviewSimplifiedChanges)

    $targets = @($ParsedUnits | Where-Object { Test-LocalizationWorksetPositionalAppend $_ })
    if ($targets.Count -eq 0) { return }
    if (@($ParsedUnits | Where-Object blockedReason).Count) {
        throw 'Cannot append a positional locale while a generated translation output is unproven.'
    }

    $reviewedById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($unit in $ReviewedUnits) {
        if (-not $reviewedById.TryAdd([string]$unit.unitId, $unit)) {
            throw 'Positional writeback review contains a duplicate unit.'
        }
    }

    $localeOffsets = [Collections.Generic.HashSet[long]]::new()
    $rowOffsets = [Collections.Generic.HashSet[long]]::new()
    $plans = [Collections.Generic.List[object]]::new()
    foreach ($unit in $targets) {
        $review = if ($reviewedById.ContainsKey($unit.unitId)) { $reviewedById[$unit.unitId] }
        if ($null -eq $review -or $null -eq $review.new -or -not (Test-LocalizationWorksetPositionalAppend $review.new)) {
            throw 'Positional zh-tw writeback requires a proven translation decision for every row in the locale group.'
        }
        $decision = Get-LocalizationWorksetPositionalDecision -OldUnit $review.old -NewUnit $unit -ReviewSimplifiedChanges:$ReviewSimplifiedChanges
        $action = $decision.action
        if ($decision.blockedReason) { throw "Positional zh-tw writeback is blocked: $($unit.unitId) ($($decision.blockedReason))" }
        if (-not [string]::Equals($review.action, $action)) { throw 'Positional zh-tw action differs from the expected source-bound decision.' }
        $literal = if ([string]::Equals($action, 'RESTORE_OLD_ZH_TW') -and [string]::Equals($review.reviewStatus, 'not-required') -and
            $null -eq $review.suggestedZhTwExpression) { [string]$review.old.zhTwExpression.raw }
        elseif ([string]::Equals($action, 'AI_REQUIRED') -and [string]::Equals($review.reviewStatus, 'approved')) { [string]$review.suggestedZhTwExpression }
        else { throw 'Positional zh-tw writeback requires a proven translation decision for every row in the locale group.' }
        $provenOriginalLiteral = [string]::Equals($action, 'RESTORE_OLD_ZH_TW') -and $review.old['positionalLocale'] -and
            $review.old['positionalZhTwValue'] -is [string]
        if (-not $provenOriginalLiteral -and $literal -cnotmatch '\A"(?:[^"\\\p{Cc}]|\\["\\nrt])+"\z') {
            throw "Positional zh-tw approval must be one nonempty double-quoted Lua string: $($unit.unitId)"
        }
        if (-not (Test-LuaNonStringTokenSequence -Source ([string]$unit.sourceExpression.raw) -Translation $literal)) {
            throw "Positional zh-tw approval differs from NEW English token or format structure: $($unit.unitId)"
        }
        $localeOffset = [long]$unit.positionalWrite.localeInsertByte
        $rowOffset = [long]$unit.positionalWrite.rowInsertByte
        if ($localeOffset -le 0 -or $rowOffset -le 0 -or $localeOffset -eq $rowOffset -or -not $rowOffsets.Add($rowOffset)) {
            throw 'Positional zh-tw insertions overlap or have invalid source offsets.'
        }
        if ($localeOffsets.Add($localeOffset)) {
            $plans.Add([ordered]@{ startByte = $localeOffset; unitId = $unit.unitId; text = ', "zh-tw"'; literal = $null })
        }
        $plans.Add([ordered]@{ startByte = $rowOffset; unitId = $unit.unitId; text = ', ' + $literal; literal = $literal })
    }
    if ($localeOffsets.Overlaps($rowOffsets)) { throw 'Positional zh-tw locale and row insertions overlap.' }
    $plans.ToArray()
}

function Assert-LocalizationWorksetPositionalOutput {
    param($NewDocument, $OutputDocument, [object[]] $ReviewedUnits, [switch] $ReviewSimplifiedChanges)

    $newById = $NewDocument.sourceInventory['positionalLiteralsById']
    $outputById = $OutputDocument.sourceInventory['positionalLiteralsById']
    if ($null -eq $newById -and $null -eq $outputById) { return }

    # Use the same source-bound append plan as Apply and Receipt. All other
    # positional locales must retain their exact raw NEW literals.
    $insertedById = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($insert in @(Get-LocalizationWorksetPositionalInsertions $NewDocument.units $ReviewedUnits -ReviewSimplifiedChanges:$ReviewSimplifiedChanges)) {
        if ($null -ne $insert.literal) { $insertedById.Add($insert.unitId, $insert.literal) }
    }
    foreach ($row in $NewDocument.units) {
        if (-not $row['positionalLocale']) { continue }
        $output = if ($null -ne $outputById) { $outputById[$row.unitId] }
        if ($null -eq $output) {
            throw "Positional localization output differs from raw NEW: $($row.key)"
        }
        $expected = $newById[$row.unitId]
        foreach ($locale in $expected.GetEnumerator()) {
            if (-not [string]::Equals($output[$locale.Key], $locale.Value, [StringComparison]::Ordinal)) {
                throw "Positional localization output differs from raw NEW $($locale.Key): $($row.key)"
            }
        }
        $expectedCount = $expected.Count
        if ($insertedById.ContainsKey($row.unitId)) {
            if (-not [string]::Equals($output['zh-tw'], $insertedById[$row.unitId], [StringComparison]::Ordinal)) {
                throw "Positional localization output differs from the expected zh-tw insertion: $($row.key)"
            }
            $expectedCount++
        }
        if ($output.Count -ne $expectedCount) {
            throw "Positional localization output differs from raw NEW: unexpected locale in $($row.key)"
        }
    }
    if ($null -ne $outputById -and ($null -eq $newById -or $outputById.Count -ne $newById.Count)) {
        throw 'Positional localization output differs from raw NEW: unexpected row.'
    }
}

function Test-LocalizationWorksetNumericRestore {
    param([Collections.IDictionary] $OldUnit, [Collections.IDictionary] $NewUnit)

    if ($null -eq $OldUnit -or $null -eq $NewUnit -or $OldUnit['blockedReason'] -or $NewUnit['blockedReason'] -or
        $null -eq $OldUnit.zhTwExpression -or $null -ne $NewUnit.zhTwExpression -or
        $null -eq $OldUnit['generatedBinding'] -or $null -eq $NewUnit['generatedBinding'] -or
        -not [string]::Equals($NewUnit.generatedBinding.kind, 'numeric-loop') -or $NewUnit.generatedBinding['tostringBindingProven'] -ne $true -or
        -not [string]::Equals((ConvertTo-Json -InputObject $OldUnit.generatedBinding -Compress), (ConvertTo-Json -InputObject $NewUnit.generatedBinding -Compress)) -or
        -not [string]::Equals($OldUnit.sourceExpression.raw, $NewUnit.sourceExpression.raw)) { return $false }

    $parameter = [regex]::Escape([string]$NewUnit.generatedBinding.parameter)
    $prefix = '"(?:[^"\\\p{Cc}]|\\["\\nrt])+"'
    [string]$OldUnit.zhTwExpression.raw -cmatch ("\A" + $prefix + '[ \t]*\.\.[ \t]*tostring\([ \t]*' + $parameter + '[ \t]*\)\z')
}

function Test-LocalizationWorksetSharedLiteralRestore {
    param([Collections.IDictionary] $OldUnit, [Collections.IDictionary] $NewUnit)

    # A literal pairs loop can assign one source table to several outputs.
    # Restoring OLD zh-tw there is one write to the shared `zh-tw` field.
    if ($null -eq $OldUnit -or $null -eq $NewUnit -or $OldUnit['blockedReason'] -or $NewUnit['blockedReason'] -or
        $null -eq $OldUnit['zhTwExpression'] -or $null -eq $NewUnit['zhTwExpression'] -or
        $null -eq $OldUnit['generatedBinding'] -or $null -eq $NewUnit['generatedBinding'] -or
        -not [string]::Equals([string]$NewUnit.generatedBinding.kind, 'literal-pairs-loop') -or
        -not [string]::Equals((ConvertTo-Json -InputObject $OldUnit.generatedBinding -Compress), (ConvertTo-Json -InputObject $NewUnit.generatedBinding -Compress)) -or
        -not [string]::Equals([string]$OldUnit.sourceExpression.raw, [string]$NewUnit.sourceExpression.raw, [StringComparison]::Ordinal) -or
        $null -eq $NewUnit['tableOpenByte'] -or $null -eq $NewUnit['tableCloseByte'] -or
        $null -eq $NewUnit.zhTwExpression['fieldStartByte'] -or $null -eq $NewUnit.zhTwExpression['fieldLengthByte']) { return $false }
    $fieldStart = [long]$NewUnit.zhTwExpression.fieldStartByte
    $fieldEnd = $fieldStart + [long]$NewUnit.zhTwExpression.fieldLengthByte
    if ($fieldStart -le [long]$NewUnit.tableOpenByte -or $fieldEnd -gt [long]$NewUnit.tableCloseByte) { return $false }
    [string]$OldUnit.zhTwExpression.raw -cmatch '\A"(?:[^"\\\p{Cc}]|\\["\\nrt])*"\z'
}

function Get-LocalizationWorksetSharedLiteralRestoreViolations {
    param([object[]] $ParsedUnits, [object[]] $ReviewedUnits)

    $violations = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $restorations = @($ReviewedUnits | Where-Object {
        [string]::Equals([string]$_.action, 'RESTORE_OLD_ZH_TW') -and (Test-LocalizationWorksetSharedLiteralRestore $_.old $_.new)
    })
    if ($restorations.Count -eq 0) { return ,$violations }
    $byId = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($entry in $ReviewedUnits) { $byId[[string]$entry.unitId] = $entry }
    foreach ($group in @($restorations | Group-Object { [long]$_.new.tableOpenByte })) {
        $first = $group.Group[0]
        $parsed = @($ParsedUnits | Where-Object { $null -ne $_.tableOpenByte -and [long]$_.tableOpenByte -eq [long]$group.Name })
        $valid = $parsed.Count -eq $group.Count
        foreach ($unit in $parsed) {
            $review = if ($byId.ContainsKey([string]$unit.unitId)) { $byId[[string]$unit.unitId] }
            if ($null -eq $review -or -not [string]::Equals([string]$review.action, 'RESTORE_OLD_ZH_TW') -or
                -not (Test-LocalizationWorksetSharedLiteralRestore $review.old $unit) -or
                -not [string]::Equals([string]$review.old.zhTwExpression.raw, [string]$first.old.zhTwExpression.raw, [StringComparison]::Ordinal) -or
                [long]$unit.zhTwExpression.startByte -ne [long]$first.new.zhTwExpression.startByte -or
                [long]$unit.zhTwExpression.lengthByte -ne [long]$first.new.zhTwExpression.lengthByte) { $valid = $false }
        }
        if (-not $valid) { foreach ($entry in $group.Group) { $null = $violations.Add([string]$entry.unitId) } }
    }
    ,$violations
}

function Assert-LocalizationWorksetSharedRestorationCoverage {
    param([object[]] $ParsedUnits, [object[]] $ReviewedUnits)

    $restorations = @($ReviewedUnits | Where-Object {
        [string]::Equals($_.action, 'RESTORE_OLD_ZH_TW') -and (Test-LocalizationWorksetNumericRestore $_.old $_.new)
    })
    if ((Get-LocalizationWorksetSharedLiteralRestoreViolations -ParsedUnits $ParsedUnits -ReviewedUnits $ReviewedUnits).Count -ne 0) {
        throw 'Shared literal localization requires the same original zh-tw restore for every output of the table.'
    }
    if ($restorations.Count -eq 0) { return }
    $byId = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($entry in $ReviewedUnits) {
        if (-not $byId.TryAdd([string]$entry.unitId, $entry)) { throw 'Localization restoration contains a duplicate unit.' }
    }
    foreach ($group in @($restorations | Group-Object { [long]$_.new.tableOpenByte })) {
        $expectedExpression = [string]$group.Group[0].old.zhTwExpression.raw
        $parsed = @($ParsedUnits | Where-Object { $null -ne $_.tableOpenByte -and [long]$_.tableOpenByte -eq [long]$group.Name })
        if ($parsed.Count -ne $group.Count) { throw 'Shared numeric localization requires all generated outputs.' }
        foreach ($unit in $parsed) {
            $review = if ($byId.ContainsKey($unit.unitId)) { $byId[$unit.unitId] }
            if ($null -eq $review -or -not [string]::Equals($review.action, 'RESTORE_OLD_ZH_TW') -or
                -not (Test-LocalizationWorksetNumericRestore $review.old $unit) -or
                -not [string]::Equals([string]$review.old.zhTwExpression.raw, $expectedExpression)) {
                throw 'Shared numeric localization requires the same proven original zh-tw expression for every output.'
            }
        }
    }
}

function Get-LocalizationWorksetWriteBlockReason {
    param(
        [string] $Action,
        [Collections.IDictionary] $OldUnit,
        [Collections.IDictionary] $NewUnit,
        [switch] $SharedNewTable,
        [Collections.IDictionary] $Review
    )
    $sharedReason = 'generated_shared_translation_span_requires_review'
    if ([string]::Equals($Action, 'BLOCKED')) { return }
    if ($null -ne $OldUnit -and $null -ne $NewUnit) {
        $oldBinding = $OldUnit['generatedBinding']
        $newBinding = $NewUnit['generatedBinding']
        if (($null -ne $oldBinding -or $null -ne $newBinding) -and
            -not [string]::Equals((ConvertTo-Json -InputObject $oldBinding -Compress), (ConvertTo-Json -InputObject $newBinding -Compress))) {
            return 'generated_binding_changed_requires_review'
        }
    }
    if ([string]::Equals($Action, 'NONE')) {
        if ($SharedNewTable -and $null -ne $OldUnit -and $null -ne $NewUnit) {
            foreach ($field in @('sourceExpression', 'zhTwExpression')) {
                $oldExpression = $OldUnit[$field]
                $newExpression = $NewUnit[$field]
                $oldRaw = if ($null -ne $oldExpression) { $oldExpression['raw'] } else { $null }
                $newRaw = if ($null -ne $newExpression) { $newExpression['raw'] } else { $null }
                if (-not [string]::Equals($oldRaw, $newRaw)) { return $sharedReason }
            }
        }
        return
    }
    if ([string]::Equals($Action, 'ACCEPT_REMOVAL')) {
        if ($null -ne $OldUnit -and $OldUnit['positionalLocale'] -and $null -ne $OldUnit['zhTwExpression']) {
            return 'generated_positional_zh_tw_output_removed'
        }
        return
    }
    if ($null -ne $NewUnit -and $NewUnit['positionalLocale']) {
        if (-not $SharedNewTable -and @('AI_REQUIRED', 'RESTORE_OLD_ZH_TW').Contains($Action) -and (Test-LocalizationWorksetPositionalAppend $NewUnit)) { return }
        return 'generated_positional_locale_requires_review'
    }
    if ($null -ne $NewUnit -and $NewUnit['generatedBinding'] -and [string]::Equals($NewUnit.generatedBinding.kind, 'mood-list-loop')) {
        # Only the per-mood literal is writable. A new key can keep its in-file
        # literal through preservation review; edits cannot replace the loop.
        if ([string]::Equals($Action, 'RESTORE_OLD_ZH_TW') -and $null -ne $OldUnit -and $null -ne $OldUnit.zhTwExpression) { return }
        if ([string]::Equals($Action, 'AI_REQUIRED') -and ($null -eq $Review -or
            ([string]::Equals($Review['reviewStatus'], 'preserved') -and $null -eq $Review['suggestedZhTwExpression']))) { return }
        return 'dynamic_mood_write_unproven'
    }
    $hasLiteralTranslation = $null -ne $NewUnit -and $null -ne $NewUnit['generatedBinding'] -and
        [string]::Equals($NewUnit.generatedBinding.kind, 'literal-list-loop') -and $null -ne $NewUnit.zhTwExpression
    $isLiteralOverlay = $false
    if ($hasLiteralTranslation) {
        $fieldStart = [long]$NewUnit.zhTwExpression.fieldStartByte
        $fieldEnd = $fieldStart + [long]$NewUnit.zhTwExpression.fieldLengthByte
        $isLiteralOverlay = $fieldStart -le [long]$NewUnit.tableOpenByte -or $fieldEnd -gt [long]$NewUnit.tableCloseByte
    }
    # A shared or external literal can be approved as it stands. It is unsafe to
    # edit its shared bytes or remove only part of a separate Lua assignment.
    if ($hasLiteralTranslation -and ($SharedNewTable -or $isLiteralOverlay) -and [string]::Equals($Action, 'AI_REQUIRED')) {
        if ($null -eq $Review -or ([string]::Equals($Review['reviewStatus'], 'preserved') -and $null -eq $Review['suggestedZhTwExpression'])) { return }
        return 'generated_shared_literal_translation_requires_preservation_review'
    }
    if ($isLiteralOverlay) { return 'generated_literal_overlay_write_unproven' }
    if ($SharedNewTable) {
        if ([string]::Equals($Action, 'RESTORE_OLD_ZH_TW') -and
            ((Test-LocalizationWorksetNumericRestore $OldUnit $NewUnit) -or (Test-LocalizationWorksetSharedLiteralRestore $OldUnit $NewUnit))) { return }
        return $sharedReason
    }
}

function Get-ImmutableWorksetContractSha256 {
    param([Collections.IDictionary] $Workset)

    if ($Workset.old.Contains('coverage') -or $Workset.new.Contains('coverage') -or
        $Workset.new.Contains('coverageInputBase64') -or $Workset.new.Contains('zhTwSurvival')) {
        if ($Workset.old['coverage'] -isnot [Collections.IDictionary] -or
            $Workset.new['coverage'] -isnot [Collections.IDictionary] -or
            $Workset.old.coverage['version'] -notin @(1, 2) -or $Workset.new.coverage['version'] -ne $Workset.old.coverage['version'] -or
            $Workset.new['coverageInputBase64'] -isnot [string] -or
            $Workset.new['zhTwSurvival'] -isnot [array] -or
            [string]::IsNullOrWhiteSpace([string]$Workset.old['repositoryRoot'])) {
            throw 'Localization source coverage contract is incomplete or unsupported.'
        }
    }
    $unitContracts = @($Workset.units | ForEach-Object {
        $unitContract = [ordered]@{
            unitId = $_.unitId; sourceId = $_.sourceId; containerPath = $_.containerPath
            key = $_.key; occurrence = $_.occurrence; old = $_.old; new = $_.new
            changeType = $_.changeType; action = $_.action; blockedReason = $_.blockedReason
        }
        if ($_.Contains('zhTwPostprocessed')) { $unitContract.zhTwPostprocessed = $_.zhTwPostprocessed }
        if ($_.Contains('executionFinalZhTw')) { $unitContract.executionFinalZhTw = $_.executionFinalZhTw }
        if ($null -ne $_.new -and $_.new -is [Collections.IDictionary] -and
            $_.new.Contains('generatedExecution') -and $_.new.generatedExecution) {
            foreach ($field in @('tableOpenByte', 'tableCloseByte', 'startByte', 'lengthByte', 'fieldStartByte',
                    'fieldLengthByte', 'separatorStartByte', 'separatorLengthByte')) {
                $unitContract[$field] = if ($_.Contains($field)) { $_[$field] } else { [ordered]@{ missing = $true } }
            }
        }
        $unitContract
    })
    $contract = [ordered]@{
        schemaVersion = $Workset.schemaVersion
        workflowSchemaVersion = $Workset.workflowSchemaVersion
        generatorVersion = $Workset.generatorVersion
        baseOid = $Workset.baseOid
        sourceId = $Workset.sourceId
        modRelativePath = $Workset.modRelativePath
        old = $Workset.old
        new = $Workset.new
        counts = $Workset.counts
        units = $unitContracts
    }
    if ($Workset.Contains('blockingContract') -or $Workset.Contains('outcome') -or
        $Workset.Contains('blockers') -or $Workset.Contains('humanDecisions')) {
        if ($Workset['blockingContract'] -cne 'localization-blockers-v1' -or
            $Workset['outcome'] -cnotin @('ready', 'technical-block', 'needs-human-decision', 'automation-excluded') -or
            $Workset['blockers'] -isnot [array] -or $Workset['humanDecisions'] -isnot [array]) {
            throw 'Localization blocking contract is incomplete or unsupported.'
        }
        $contract.blockingContract = $Workset.blockingContract
        $contract.outcome = $Workset.outcome
        $contract.blockers = $Workset.blockers
        $contract.humanDecisions = $Workset.humanDecisions
    }
    switch ($Workset.generatorVersion) {
        1 {
            if ($Workset.Contains('translationBinding')) { throw 'Version 1 immutable contract cannot contain a translation binding.' }
        }
        2 {
            $binding = $Workset['translationBinding']
            if ($binding -isnot [Collections.IDictionary] -or $binding.Count -ne 6 -or
                ($binding['bindingVersion'] -isnot [int] -and $binding['bindingVersion'] -isnot [long]) -or
                $binding.bindingVersion -ne 1 -or -not @('update', 'improve').Contains($binding['mode']) -or
                $binding['modelId'] -isnot [string] -or [string]::IsNullOrWhiteSpace($binding.modelId) -or
                $binding['rulesSha256'] -isnot [string] -or $binding.rulesSha256 -cnotmatch '^[0-9a-f]{64}$' -or
                $binding['glossarySha256'] -isnot [string] -or $binding.glossarySha256 -cnotmatch '^[0-9a-f]{64}$' -or
                $binding['rulesManifest'] -isnot [array]) {
                throw 'Version 2 immutable contract requires a valid translation binding.'
            }
            $contract.translationBinding = $binding
        }
        default { throw 'Localization workset generator version is unsupported.' }
    }
    if ($Workset.Contains('positionalLabelReview')) {
        if ($Workset.generatorVersion -ne 2 -or -not [string]::Equals($Workset.positionalLabelReview, 'zh-cn-changes')) {
            throw 'Localization workset positional review scope is invalid.'
        }
        $contract.positionalLabelReview = $Workset.positionalLabelReview
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($contract | ConvertTo-Json -Depth 40 -Compress))
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function Get-LocalizationGitBlobBytes {
    param([string] $WorkingDirectory, [string] $Object, [scriptblock] $HeartbeatAction)

    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = 'git'
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.Environment['GIT_NO_LAZY_FETCH'] = '1'
    foreach ($argument in @('--no-replace-objects', '-C', $WorkingDirectory, 'cat-file', 'blob', $Object)) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $start
    $memory = [IO.MemoryStream]::new()
    try {
        if (-not $process.Start()) { throw 'Unable to start Git for immutable localization blob.' }
        $process.StandardInput.Close()
        $copyTask = $process.StandardOutput.BaseStream.CopyToAsync($memory)
        $errorTask = $process.StandardError.ReadToEndAsync()
        while (-not ($process.HasExited -and $copyTask.IsCompleted -and $errorTask.IsCompleted)) {
            if (-not $process.HasExited) { $null = $process.WaitForExit(1000) }
            else { [Threading.Tasks.Task]::Delay(50).Wait() }
            if ($HeartbeatAction) { $null = & $HeartbeatAction }
        }
        $null = $copyTask.GetAwaiter().GetResult()
        $errorText = $errorTask.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) { throw "Unable to read immutable localization blob: $errorText" }
        return ,$memory.ToArray()
    }
    finally { $memory.Dispose(); $process.Dispose() }
}

function Read-LocalizationRuleFile {
    param([string] $SkillRoot, [string] $RelativePath)

    $path = $SkillRoot
    foreach ($part in @('.') + $RelativePath.Split('/')) {
        $path = Join-Path $path $part
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Skill translation rule path is a reparse point: $path"
        }
    }
    return ,[IO.File]::ReadAllBytes($path)
}

function Get-LocalizationTranslationBinding {
    param(
        [Parameter(Mandatory)][string] $SkillRoot,
        [Parameter(Mandatory)][string] $RepositoryRoot,
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string] $BaseOid,
        [Parameter(Mandatory)][ValidateSet('update', 'improve')][string] $Mode,
        [Parameter(Mandatory)][string] $ModRelativePath,
        [string] $ModelId,
        [scriptblock] $HeartbeatAction
    )

    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $manifestBytes = Read-LocalizationRuleFile -SkillRoot $skillRoot -RelativePath 'assets/api-rules-manifest.json'
    $manifest = $utf8.GetString($manifestBytes).TrimStart([char]0xfeff) | ConvertFrom-Json -AsHashtable
    if ($manifest.manifestVersion -ne 1) { throw 'Translation rules manifest version is unsupported.' }
    if ([string]::IsNullOrEmpty($ModelId)) {
        $configBytes = Read-LocalizationRuleFile -SkillRoot $skillRoot -RelativePath 'assets/api-translation.json'
        $config = $utf8.GetString($configBytes).TrimStart([char]0xfeff) | ConvertFrom-Json -AsHashtable
        $ModelId = $config.model
    }
    if ([string]::IsNullOrWhiteSpace($ModelId)) { throw 'Translation model ID is required.' }
    $Mode = $Mode.ToLowerInvariant()
    $modName = $ModRelativePath.Split('/')[-1]
    $prefix = 'skills/auto-update-darktide-mod/'
    $selected = [Collections.Generic.SortedDictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($entry in $manifest.files) {
        if (-not @($entry.modes).Contains($Mode) -or
            ($null -ne $entry.modFilter -and -not [string]::Equals($entry.modFilter, $modName, [StringComparison]::OrdinalIgnoreCase))) {
            continue
        }
        $path = [string]$entry.path
        if (-not @('skill', 'mods').Contains($entry.repo) -or $path -cmatch '[\\:\x00-\x1f]' -or
            @($path.Split('/') | Where-Object { @('', '.', '..').Contains($_) }).Count -ne 0 -or
            ([string]::Equals($entry.repo, 'skill') -and -not $path.StartsWith($prefix, [StringComparison]::Ordinal))) {
            throw "Invalid translation rule path: $path"
        }
        $key = "$($entry.repo)`t$path"
        if ($selected.ContainsKey($key)) { throw "Duplicate translation rule: $key" }
        $selected.Add($key, $entry)
    }
    $payload = [Text.StringBuilder]::new()
    $rows = @(foreach ($key in $selected.Keys) {
        $entry = $selected[$key]
        [byte[]]$bytes = if ([string]::Equals($entry.repo, 'skill')) {
            Read-LocalizationRuleFile -SkillRoot $skillRoot -RelativePath $entry.path.Substring($prefix.Length)
        }
        else {
            Get-LocalizationGitBlobBytes -WorkingDirectory $RepositoryRoot -Object ("${BaseOid}:" + $entry.path) -HeartbeatAction $HeartbeatAction
        }
        $sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $null = $payload.Append("$key`t$sha256`n")
        [ordered]@{ repo = $entry.repo; path = $entry.path; sha256 = $sha256 }
    })
    $glossary = Get-LocalizationGitBlobBytes -WorkingDirectory $RepositoryRoot -Object "${BaseOid}:Referneces/Translation.md" -HeartbeatAction $HeartbeatAction
    [ordered]@{
        bindingVersion = 1
        mode = $Mode
        modelId = $ModelId
        rulesSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($utf8.GetBytes($payload.ToString()))).ToLowerInvariant()
        glossarySha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($glossary)).ToLowerInvariant()
        rulesManifest = $rows
    }
}

function Get-ExpressionSnapshot {
    param($Expression)
    if ($null -eq $Expression) { return $null }
    [ordered]@{
        raw = $Expression.raw; canonical = $Expression.canonical
        isDirectLocalizeCall = $Expression.isDirectLocalizeCall
        isFullyLocaleResolvedExpression = $Expression.isFullyLocaleResolvedExpression
        startByte = $Expression.startByte; lengthByte = $Expression.lengthByte
        fieldStartByte = $Expression.fieldStartByte; fieldLengthByte = $Expression.fieldLengthByte
        separatorStartByte = $Expression.separatorStartByte; separatorLengthByte = $Expression.separatorLengthByte
    }
}

function Test-LocalizationExecutionSymbolPart($Part, [int] $Depth) {
    if ($Depth -gt 24) { return $false }
    if ($Part -is [string]) { return $true }
    if ($Part -isnot [Collections.IDictionary] -or -not $Part.Contains('kind')) { return $false }
    if ($Part.kind -ceq 'call') {
        return $Part.Count -eq 3 -and $Part.Contains('name') -and $Part.Contains('args') -and
            $Part.name -cin @('Localize', 'mod:localize', 'TextUtils.localize_to_upper') -and
            $Part.args -is [array] -and $Part.args.Count -eq 1 -and $Part.args[0] -is [string]
    }
    if ($Part.kind -ceq 'concat') {
        return $Part.Count -eq 2 -and $Part.Contains('parts') -and $Part.parts -is [array] -and
            $Part.parts.Count -eq 2 -and
            ($Part.parts[0] -is [Collections.IDictionary] -or $Part.parts[1] -is [Collections.IDictionary]) -and
            (Test-LocalizationExecutionSymbolPart $Part.parts[0] ($Depth + 1)) -and
            (Test-LocalizationExecutionSymbolPart $Part.parts[1] ($Depth + 1))
    }
    $false
}

function Test-LocalizationExecutionSupportedValue($Value) {
    if ($Value -is [string]) { return $true }
    if ($Value -isnot [Collections.IDictionary] -or $Value.Count -ne 1 -or
        -not $Value.Contains('$sym') -or $Value['$sym'] -isnot [string]) { return $false }
    try {
        # Each symbolic concat adds both an object and a parts array in JSON.
        $node = ConvertFrom-Json -InputObject $Value['$sym'] -AsHashtable -Depth 64 -ErrorAction Stop
        return $node -is [Collections.IDictionary] -and (Test-LocalizationExecutionSymbolPart $node 0)
    } catch { return $false }
}

function Test-LocalizationExecutionValueEqual($Left, $Right) {
    if ($Left -is [string] -and $Right -is [string]) { return [string]::Equals($Left, $Right) }
    if ($Left -is [ValueType] -and $Right -is [ValueType] -and
        $Left.GetType() -eq $Right.GetType() -and $Left -is [IConvertible] -and $Right -is [IConvertible]) {
        return $Left.Equals($Right)
    }
    if ($Left -is [Collections.IDictionary] -and $Right -is [Collections.IDictionary] -and
        $Left.Count -eq 1 -and $Right.Count -eq 1 -and
        $Left['$sym'] -is [string] -and $Right['$sym'] -is [string]) {
        return [string]::Equals($Left['$sym'], $Right['$sym'])
    }
    return $false
}

function Test-LocalizationExecutionRowsEqual($Left, $Right, [ValidateSet('en', 'zh-tw')][string] $Language) {
    $section = if ($Language -ceq 'en') { 'final' } else { 'construction' }
    $leftRow = if ($null -ne $Left -and $Left.Contains($section)) { $Left[$section] } else { $null }
    $rightRow = if ($null -ne $Right -and $Right.Contains($section)) { $Right[$section] } else { $null }
    $leftHas = $false
    if ($null -ne $leftRow) {
        $leftHas = if ($null -ne $leftRow.PSObject.Methods['ContainsKey']) { $leftRow.ContainsKey($Language) } else { $leftRow.Contains($Language) }
    }
    $rightHas = $false
    if ($null -ne $rightRow) {
        $rightHas = if ($null -ne $rightRow.PSObject.Methods['ContainsKey']) { $rightRow.ContainsKey($Language) } else { $rightRow.Contains($Language) }
    }
    if ($leftHas -ne $rightHas) { return $false }
    if (-not $leftHas) { return $true }
    Test-LocalizationExecutionValueEqual $leftRow[$Language] $rightRow[$Language]
}

function Test-LocalizationExecutionFinalRowsEqual($Left, $Right, [ValidateSet('en', 'zh-tw')][string] $Language) {
    $leftRow = if ($null -ne $Left -and $Left.Contains('final')) { $Left['final'] } else { $null }
    $rightRow = if ($null -ne $Right -and $Right.Contains('final')) { $Right['final'] } else { $null }
    $leftHas = $false
    if ($null -ne $leftRow) {
        $leftHas = if ($null -ne $leftRow.PSObject.Methods['ContainsKey']) { $leftRow.ContainsKey($Language) } else { $leftRow.Contains($Language) }
    }
    $rightHas = $false
    if ($null -ne $rightRow) {
        $rightHas = if ($null -ne $rightRow.PSObject.Methods['ContainsKey']) { $rightRow.ContainsKey($Language) } else { $rightRow.Contains($Language) }
    }
    if ($leftHas -ne $rightHas) { return $false }
    if (-not $leftHas) { return $true }
    Test-LocalizationExecutionValueEqual $leftRow[$Language] $rightRow[$Language]
}

function Get-LocalizationExecutionDecision {
    param($OldUnit, $NewUnit)
    if ($null -eq $NewUnit) { return }
    $oldHasZhTw = if ($null -ne $OldUnit) { $null -ne $OldUnit.zhTwExpression } else { $false }
    $newHasZhTw = $null -ne $NewUnit.zhTwExpression
    $sourceExpression = if ($NewUnit.Contains('sourceExpression')) { $NewUnit.sourceExpression } else { $null }
    if (-not $oldHasZhTw -and -not $newHasZhTw -and
        $null -ne $sourceExpression -and [bool]$sourceExpression.isFullyLocaleResolvedExpression) {
        if ($null -ne $OldUnit -and $OldUnit.Contains('executionValues') -and $NewUnit.Contains('executionValues')) {
            if (-not (Test-LocalizationExecutionFinalRowsEqual $OldUnit.executionValues $NewUnit.executionValues 'zh-tw')) {
                return [ordered]@{ changeType = 'localized_source'; action = 'BLOCKED';
                    blockedReason = 'execution_translation_postprocess_changed:' + [string]$NewUnit.key }
            }
            return [ordered]@{ changeType = 'localized_source'; action = 'NONE'; blockedReason = $null }
        }
        $newHasFinalZhTw = $false
        if ($NewUnit.Contains('executionValues') -and $null -ne $NewUnit.executionValues.final) {
            $finalRow = $NewUnit.executionValues.final
            $newHasFinalZhTw = if ($null -ne $finalRow.PSObject.Methods['ContainsKey']) {
                $finalRow.ContainsKey('zh-tw')
            } else { $finalRow.Contains('zh-tw') }
        }
        if (-not $newHasFinalZhTw) {
            return [ordered]@{ changeType = 'localized_source'; action = 'NONE'; blockedReason = $null }
        }
    }
    if (-not $NewUnit.Contains('executionEn')) { return }
    if ($null -eq $OldUnit) { $change = 'new_key'; $action = 'AI_REQUIRED' }
    elseif (-not $(if ($OldUnit.Contains('executionValues') -and $NewUnit.Contains('executionValues')) {
                Test-LocalizationExecutionRowsEqual $OldUnit.executionValues $NewUnit.executionValues 'en'
            } else { Test-LocalizationExecutionValueEqual $OldUnit.executionEn $NewUnit.executionEn })) {
        $change = 'source_changed_translation_unchanged'; $action = 'AI_REQUIRED'
        $translationsEqual = if ($OldUnit.Contains('executionValues') -and $NewUnit.Contains('executionValues')) {
            Test-LocalizationExecutionRowsEqual $OldUnit.executionValues $NewUnit.executionValues 'zh-tw'
        } else {
            $oldTranslation = if ($OldUnit.zhTwExpression) { $OldUnit.zhTwExpression.canonical }
            $newTranslation = if ($NewUnit.zhTwExpression) { $NewUnit.zhTwExpression.canonical }
            [string]::Equals($oldTranslation, $newTranslation)
        }
        if (-not $translationsEqual) {
            $change = 'source_and_translation_changed'
        }
    }
    else {
        if (-not $oldHasZhTw -and -not $newHasZhTw) {
            $change = 'missing_zh_tw'; $action = 'AI_REQUIRED'
        }
        elseif ($oldHasZhTw -and $newHasZhTw -and
            $(if ($OldUnit.Contains('executionValues') -and $NewUnit.Contains('executionValues')) {
                Test-LocalizationExecutionRowsEqual $OldUnit.executionValues $NewUnit.executionValues 'zh-tw'
            } else { [string]::Equals($OldUnit.zhTwExpression.canonical, $NewUnit.zhTwExpression.canonical) })) {
            $change = 'unchanged'; $action = 'NONE'
        }
        elseif ($oldHasZhTw) { $change = 'zh_tw_only_changed'; $action = 'RESTORE_OLD_ZH_TW' }
        else { $change = 'source_and_translation_changed'; $action = 'AI_REQUIRED' }
    }
    $blockedReason = $null
    if ($action -ceq 'NONE' -and $null -ne $OldUnit -and
        $OldUnit.Contains('executionValues') -and $NewUnit.Contains('executionValues') -and
        -not (Test-LocalizationExecutionFinalRowsEqual $OldUnit.executionValues $NewUnit.executionValues 'zh-tw')) {
        $action = 'BLOCKED'
        $blockedReason = 'execution_translation_postprocess_changed:' + [string]$NewUnit.key
    }
    [ordered]@{ changeType=$change; action=$action; blockedReason=$blockedReason }
}

function Get-UnitSnapshotJson {
    param($Unit, [switch] $IncludePositionalZhCnValue)
    if ($null -eq $Unit) { return $null }
    $snapshot = [ordered]@{
        sourceId = $Unit.sourceId; containerPath = $Unit.containerPath; key = $Unit.key
        occurrence = $Unit.occurrence; unitId = $Unit.unitId; blockedReason = $Unit.blockedReason
        sourceExpression = Get-ExpressionSnapshot -Expression $Unit.sourceExpression
        zhTwExpression = Get-ExpressionSnapshot -Expression $Unit.zhTwExpression
        tableOpenByte = $Unit.tableOpenByte; tableCloseByte = $Unit.tableCloseByte
    }
    if ($Unit.Contains('positionalLocale')) { $snapshot.positionalLocale = $Unit.positionalLocale }
    if ($IncludePositionalZhCnValue) { $snapshot.positionalZhCnValue = $Unit['positionalZhCnValue'] }
    if ($Unit.Contains('positionalWrite')) { $snapshot.positionalWrite = $Unit.positionalWrite }
    if ($Unit.Contains('generatedBinding')) { $snapshot.generatedBinding = $Unit.generatedBinding }
    if ($Unit.Contains('duplicateOccurrences')) {
        $snapshot.duplicateOccurrences = @(foreach ($occurrence in @($Unit.duplicateOccurrences)) {
            [ordered]@{ unitId = $occurrence.unitId; occurrence = $occurrence.occurrence; tableOpenByte = $occurrence.tableOpenByte
                zhTwExpression = Get-ExpressionSnapshot -Expression $occurrence.zhTwExpression }
        })
    }
    $snapshot | ConvertTo-Json -Depth 20 -Compress
}

function Assert-LocalizationTranslationBinding {
    param($Binding, [string] $RepositoryRoot, [string] $BaseOid, [string] $ModRelativePath, [scriptblock] $HeartbeatAction)

    $expected = Get-LocalizationTranslationBinding -SkillRoot (Split-Path -Parent $PSScriptRoot) `
        -RepositoryRoot $RepositoryRoot -BaseOid $BaseOid -Mode $Binding.mode -ModRelativePath $ModRelativePath `
        -ModelId $Binding.modelId -HeartbeatAction $HeartbeatAction
    if (-not [string]::Equals($Binding.rulesSha256, $expected.rulesSha256) -or -not [string]::Equals($Binding.glossarySha256, $expected.glossarySha256) -or
        -not [string]::Equals((ConvertTo-Json -InputObject $Binding.rulesManifest -Depth 10 -Compress), (ConvertTo-Json -InputObject $expected.rulesManifest -Depth 10 -Compress))) {
        throw 'Localization workset translation binding differs from the immutable rules or glossary.'
    }
}

function Assert-LocalizationDocumentMetadata {
    param($Document, $Expected, [string] $Label)

    if (-not [string]::Equals($Document.sha256, $Expected.sha256) -or $Document.size -ne [int64]$Expected.size -or
        $Document.bom -ne [bool]$Expected.bom -or -not [string]::Equals($Document.newline, [string]$Expected.newline)) {
        throw "Localization workset $Label."
    }
}

function Read-ReviewedTerminologyObject {
    param([Text.Json.JsonElement] $Object, [Collections.IDictionary] $Fields)

    if ($Object.ValueKind -ne 'Object') { throw 'Reviewed terminology request requires a JSON object.' }
    $allowedFields = [Collections.Generic.HashSet[string]]::new([string[]]@($Fields.Keys), [StringComparer]::Ordinal)
    $values = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($property in $Object.EnumerateObject()) {
        if (-not $allowedFields.Contains($property.Name) -or $values.ContainsKey($property.Name)) {
            throw 'Reviewed terminology request contains a duplicate or unexpected field.'
        }
        $value = $property.Value
        switch ($Fields[$property.Name]) {
            'integer' {
                $number = [long]0
                if ($value.ValueKind -ne 'Number' -or -not $value.TryGetInt64([ref]$number) -or $number -le 0) {
                    throw 'Reviewed terminology request requires positive JSON integers.'
                }
                $values.Add($property.Name, $number)
            }
            'string' {
                if ($value.ValueKind -ne 'String') { throw 'Reviewed terminology request requires JSON strings.' }
                $string = $value.GetString()
                if ([string]::IsNullOrWhiteSpace($string) -or $string.Length -gt 8192) {
                    throw 'Reviewed terminology request contains an empty or oversized string.'
                }
                $values.Add($property.Name, $string)
            }
            'empty-array' {
                if ($value.ValueKind -ne 'Array' -or $value.GetArrayLength() -ne 0) {
                    throw 'Reviewed terminology request units must be an empty JSON array.'
                }
                $values.Add($property.Name, @())
            }
            default { $values.Add($property.Name, (Read-ReviewedTerminologyObject -Object $value -Fields $Fields[$property.Name])) }
        }
    }
    if ($values.Count -ne $Fields.Count) { throw 'Reviewed terminology request is missing a required field.' }
    $values
}

function Read-ReviewedTerminologyRequest {
    param([string] $Path)

    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        $buffer = [byte[]]::new(64KB + 1)
        $count = 0
        while ($count -lt $buffer.Length) {
            $read = $stream.Read($buffer, $count, $buffer.Length - $count)
            if ($read -eq 0) { break }
            $count += $read
        }
        if ($count -eq 0 -or $count -gt 64KB) { throw 'Reviewed terminology request must be between 1 and 65536 bytes.' }
    }
    finally { $stream.Dispose() }
    $bytes = [ReadOnlyMemory[byte]]::new($buffer, 0, $count)
    $offset = if ($count -ge 3 -and $buffer[0] -eq 0xEF -and $buffer[1] -eq 0xBB -and $buffer[2] -eq 0xBF) { 3 } else { 0 }
    $options = [Text.Json.JsonDocumentOptions]@{ MaxDepth = 5 }
    $document = [Text.Json.JsonDocument]::Parse($bytes.Slice($offset), $options)
    try {
        $sides = @{ sourceRaw = 'string'; zhTwRaw = 'string' }
        $request = Read-ReviewedTerminologyObject -Object $document.RootElement -Fields @{
            schemaVersion = 'integer'; nexusId = 'integer'; fileId = 'integer'; units = 'empty-array'
            oldSha256 = 'string'; newSha256 = 'string'; immutableContractSha256 = 'string'
            rulesSha256 = 'string'; glossarySha256 = 'string'; reviewer = 'string'; reviewReference = 'string'
            terminologyCorrection = @{
                sourceId = 'string'; containerPath = 'string'; key = 'string'; occurrence = 'integer'
                unitId = 'string'; action = 'string'; old = $sides; new = $sides; translation = 'string'
            }
        }
    }
    finally { $document.Dispose() }
    if ($request.schemaVersion -ne 1 -or $request.reviewer -cnotmatch '\A[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*\z' -or
        $request.reviewer.Length -gt 39 -or $request.reviewReference.Length -gt 2048 -or
        $request.reviewReference -cmatch '[\p{Cc}\p{Cf}]' -or -not [string]::Equals($request.reviewReference, $request.reviewReference.Trim())) {
        throw 'Reviewed terminology request has an unsupported version or malformed review attestation.'
    }
    foreach ($field in @('oldSha256', 'newSha256', 'immutableContractSha256', 'rulesSha256', 'glossarySha256')) {
        if ($request[$field] -cnotmatch '\A[0-9a-f]{64}\z') { throw 'Reviewed terminology request requires lowercase SHA-256 digests.' }
    }
    $request.Add('requestSha256', [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes.ToArray())).ToLowerInvariant())
    $request
}

function Get-ReviewedTerminologyContext {
    param($Workset, [string] $RequestPath, [string] $RawNewPath, [string] $RunRoot,
        [string] $BaseOid, [string] $ModRelativePath, [long] $NexusId, [long] $MainFileId)

    if ($Workset.generatorVersion -ne 2 -or $BaseOid -cnotmatch '\A[0-9a-f]{40}\z' -or
        -not [string]::Equals($BaseOid, $Workset.baseOid) -or $NexusId -le 0 -or $MainFileId -le 0) {
        throw 'Reviewed terminology requires a version 2 workset, pinned base OID, and trusted Nexus and MAIN file IDs.'
    }
    $modPath = $ModRelativePath.Replace('\', '/')
    if (-not [string]::Equals($modPath, $Workset.modRelativePath) -or $modPath -cmatch '[:\x00-\x1f]' -or
        @($modPath.Split('/') | Where-Object { @('', '.', '..').Contains($_) }).Count -ne 0) {
        throw 'Reviewed terminology MOD path differs from the trusted MOD path.'
    }
    $stagingRoot = [IO.Path]::GetFullPath([string]$Workset.new.root)
    $stagingPath = [IO.Path]::GetFullPath([string]$Workset.new.path)
    $target = $modPath + '/' + [IO.Path]::GetRelativePath($stagingRoot, $stagingPath).Replace('\', '/')
    if (-not [string]::Equals($target, $Workset.old.path) -or $target -cmatch '[:\x00-\x1f]' -or
        @($target.Split('/') | Where-Object { @('', '.', '..').Contains($_) }).Count -ne 0 -or
        -not $target.EndsWith('_localization.lua', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Reviewed terminology OLD and staged NEW localization must have the same safe MOD-relative path.'
    }
    $targetSha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($target))).ToLowerInvariant()
    $artifactDirectory = Join-Path $RunRoot ('artifacts/localization/' + $targetSha.Substring(0, 16))
    $expectedRawPath = [IO.Path]::GetFullPath((Join-Path $artifactDirectory 'new.lua'))
    if (-not $RawNewPath.Equals($expectedRawPath, (Get-PortablePathComparison -Paths @($RawNewPath, $expectedRawPath)))) {
        throw 'Reviewed terminology requires the fixed raw NEW localization evidence path.'
    }
    $expectedSourceId = 'nexus-' + $NexusId.ToString([Globalization.CultureInfo]::InvariantCulture)
    $request = Read-ReviewedTerminologyRequest -Path $RequestPath
    if ($request.nexusId -ne $NexusId -or $request.fileId -ne $MainFileId -or
        -not [string]::Equals($request.terminologyCorrection.sourceId, $expectedSourceId) -or
        -not [string]::Equals($Workset.sourceId, $expectedSourceId)) {
        throw 'Reviewed terminology Nexus, MAIN file, or generated source ID differs from trusted context.'
    }
    if (-not [string]::Equals($request.oldSha256, $Workset.old.sha256) -or
        -not [string]::Equals($request.newSha256, $Workset.new.sha256) -or
        -not [string]::Equals($request.immutableContractSha256, $Workset.immutableContractSha256) -or
        -not [string]::Equals($request.rulesSha256, $Workset.translationBinding.rulesSha256) -or
        -not [string]::Equals($request.glossarySha256, $Workset.translationBinding.glossarySha256)) {
        throw 'Reviewed terminology request is stale or differs from the workset and translation binding.'
    }
    $request
}

function Get-ReviewedTerminologyProtectedTokens {
    param([string] $Text)

    $pattern = @(
        '\{[^{}\r\n]*\}|[{}]'
        '</?[A-Za-z][^<>\r\n]*>'
        '%(?:%|(?:[0-9]+\$)?[-+ #0]*(?:[0-9]*|\*(?:[0-9]+\$)?)(?:\.(?:[0-9]+|\*(?:[0-9]+\$)?))?[acdiouxXeEfgGqsA])|%'
        '\r\n|[\p{Cc}\p{Cf}\p{Co}\u2028\u2029\uFE00-\uFE0F]|\uDB40[\uDD00-\uDDEF]|[\uD800-\uDBFF][\uDC00-\uDFFF]'
    ) -join '|'
    $protectedCategories = @([Globalization.UnicodeCategory]::Format, [Globalization.UnicodeCategory]::PrivateUse)
    foreach ($token in [regex]::Matches($Text, $pattern)) {
        $value = $token.Value
        if ($value.Length -ne 2 -or -not [char]::IsSurrogatePair($value, 0) -or
            $protectedCategories.Contains([Globalization.CharUnicodeInfo]::GetUnicodeCategory($value, 0)) -or
            $value -cmatch '\A\uDB40[\uDD00-\uDDEF]\z') {
            $value
        }
    }
}

function Get-ReviewedTerminologyEdit {
    param($Request, $Workset, $OldDocument, $NewDocument, [byte[]] $NewBytes)

    $correction = $Request.terminologyCorrection
    $selected = @($Workset.units | Where-Object { [string]::Equals($_.unitId, $correction.unitId) })
    $matchesLocator = { [string]::Equals($_.containerPath, $correction.containerPath) -and [string]::Equals($_.key, $correction.key) }
    $oldSelected = @($OldDocument.units | Where-Object $matchesLocator)
    $newSelected = @($NewDocument.units | Where-Object $matchesLocator)
    if ($selected.Count -ne 1 -or $oldSelected.Count -ne 1 -or $newSelected.Count -ne 1 -or
        -not [string]::Equals($selected[0].containerPath, $correction.containerPath) -or
        -not [string]::Equals($selected[0].key, $correction.key) -or
        -not [string]::Equals($selected[0].sourceId, $correction.sourceId) -or $selected[0].occurrence -ne $correction.occurrence) {
        throw 'Reviewed terminology locator is missing, relocated, or ambiguous.'
    }
    $oldUnit = $oldSelected[0]
    $newUnit = $newSelected[0]
    foreach ($unit in @($oldUnit, $newUnit)) {
        if (-not [string]::Equals($unit.unitId, $correction.unitId) -or -not [string]::Equals($unit.sourceId, $correction.sourceId) -or
            $unit.occurrence -ne $correction.occurrence -or $null -ne $unit.blockedReason) {
            throw 'Reviewed terminology locator differs from an unambiguous parsed unit.'
        }
    }
    if (-not [string]::Equals($selected[0].changeType, 'unchanged') -or
        -not [string]::Equals($selected[0].action, 'NONE') -or -not [string]::Equals($correction.action, 'NONE') -or
        -not [string]::Equals((Get-UnitSnapshotJson -Unit $selected[0].old), (Get-UnitSnapshotJson -Unit $oldUnit)) -or
        -not [string]::Equals((Get-UnitSnapshotJson -Unit $selected[0].new), (Get-UnitSnapshotJson -Unit $newUnit)) -or
        $null -eq $oldUnit.sourceExpression -or $null -eq $newUnit.sourceExpression -or
        $null -eq $oldUnit.zhTwExpression -or $null -eq $newUnit.zhTwExpression -or
        -not [string]::Equals($oldUnit.sourceExpression.raw, $newUnit.sourceExpression.raw) -or
        -not [string]::Equals($oldUnit.zhTwExpression.raw, $newUnit.zhTwExpression.raw)) {
        throw 'Reviewed terminology requires an independently verified unchanged NONE action with exact OLD and NEW literals.'
    }
    if (-not [string]::Equals($correction.old.sourceRaw, $oldUnit.sourceExpression.raw) -or
        -not [string]::Equals($correction.new.sourceRaw, $newUnit.sourceExpression.raw) -or
        -not [string]::Equals($correction.old.zhTwRaw, $oldUnit.zhTwExpression.raw) -or
        -not [string]::Equals($correction.new.zhTwRaw, $newUnit.zhTwExpression.raw)) {
        throw 'Reviewed terminology prior literals differ from independently parsed OLD or NEW bytes.'
    }
    $sharedOffsets = Get-LocalizationWorksetSharedTableOffsets -Units @($NewDocument.units)
    $shared = $null -ne $newUnit.tableOpenByte -and $sharedOffsets.Contains([long]$newUnit.tableOpenByte)
    $writeBlockReason = Get-LocalizationWorksetWriteBlockReason -Action 'TERMINOLOGY_REPLACE' `
        -OldUnit $oldUnit -NewUnit $newUnit -SharedNewTable:$shared
    if ($writeBlockReason) {
        throw "Reviewed terminology cannot replace this NEW translation span: $writeBlockReason."
    }
    $null = ConvertFrom-LuaQuotedLiteral -Expression $newUnit.sourceExpression.raw
    $prior = ConvertFrom-LuaQuotedLiteral -Expression $newUnit.zhTwExpression.raw
    $translation = $correction.translation
    if ([string]::Equals($translation, $prior)) { throw 'Reviewed terminology translation is a no-op.' }
    if ($translation -cmatch '[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]') {
        throw 'Reviewed terminology translation contains an unsupported control character.'
    }
    $newline = '\r\n|[\r\n\u2028\u2029]'
    $priorTokens = (Get-ReviewedTerminologyProtectedTokens -Text $prior) -join [char]0
    $translationTokens = (Get-ReviewedTerminologyProtectedTokens -Text $translation) -join [char]0
    $priorLines = ([regex]::Split($prior, $newline) | ForEach-Object { [string]::IsNullOrWhiteSpace($_) }) -join ','
    $translationLines = ([regex]::Split($translation, $newline) | ForEach-Object { [string]::IsNullOrWhiteSpace($_) }) -join ','
    if (-not [string]::Equals($priorTokens, $translationTokens) -or -not [string]::Equals($priorLines, $translationLines)) {
        throw 'Reviewed terminology changes protected placeholders, markup, glyphs, controls, or newline structure.'
    }
    $raw = [string]$newUnit.zhTwExpression.raw
    $quote = [string]$raw[0]
    $replacement = $quote + $translation.Replace('\', '\\').Replace($quote, '\' + $quote).Replace("`r", '\r').Replace("`n", '\n').Replace("`t", '\t') + $quote
    if (-not [string]::Equals((ConvertFrom-LuaQuotedLiteral -Expression $replacement), $translation) -or
        -not (Test-LuaNonStringTokenSequence -Source $raw -Translation $replacement)) {
        throw 'Reviewed terminology replacement cannot preserve the Lua literal and format controls.'
    }
    $expression = $newUnit.zhTwExpression
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    if (-not [string]::Equals($utf8.GetString($NewBytes, $expression.startByte, $expression.lengthByte), $raw)) {
        throw 'Reviewed terminology prior span differs from exact raw NEW bytes.'
    }
    [ordered]@{
        startByte = $expression.startByte
        lengthByte = $expression.lengthByte
        replacement = $utf8.GetBytes($replacement)
        unitId = $newUnit.unitId
        operation = 'TERMINOLOGY_REPLACE'
    }
}

function New-ReviewedTerminologyEvidence {
    param($Request, $Workset, $Edit)

    $correction = $Request.terminologyCorrection
    [ordered]@{
        schemaVersion = 1
        requestSha256 = $Request.requestSha256
        nexusId = $Request.nexusId
        fileId = $Request.fileId
        baseOid = $Workset.baseOid
        modRelativePath = $Workset.modRelativePath
        localizationRelativePath = $Workset.old.path
        oldSha256 = $Request.oldSha256
        newSha256 = $Request.newSha256
        immutableContractSha256 = $Request.immutableContractSha256
        rulesSha256 = $Request.rulesSha256
        glossarySha256 = $Request.glossarySha256
        reviewer = $Request.reviewer
        reviewReference = $Request.reviewReference
        sourceId = $correction.sourceId
        containerPath = $correction.containerPath
        key = $correction.key
        occurrence = $correction.occurrence
        unitId = $correction.unitId
        action = $correction.action
        edit = $Edit
    }
}

function Get-Sha256Bytes {
    param([byte[]] $Bytes, [scriptblock] $HeartbeatAction)
    if ($HeartbeatAction) { $null = & $HeartbeatAction }
    $hasher = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
    try {
        for ($offset = 0; $offset -lt $Bytes.Length; $offset += 1MB) {
            $count = [Math]::Min(1MB, $Bytes.Length - $offset)
            $hasher.AppendData($Bytes, $offset, $count)
            if ($HeartbeatAction) { $null = & $HeartbeatAction }
        }
        [Convert]::ToHexString($hasher.GetHashAndReset()).ToLowerInvariant()
    }
    finally { $hasher.Dispose() }
}

function Write-ByteRangeWithHeartbeat {
    param([IO.Stream] $Destination, [byte[]] $Bytes, [int64] $Offset, [int64] $Count, [scriptblock] $HeartbeatAction)
    for ($written = [int64]0; $written -lt $Count; $written += 1MB) {
        $chunk = [int][Math]::Min([int64]1MB, $Count - $written)
        $Destination.Write($Bytes, [int]($Offset + $written), $chunk)
        if ($HeartbeatAction) { $null = & $HeartbeatAction }
    }
}

function Copy-ByteRangeWithHeartbeat {
    param(
        [byte[]] $Source,
        [int64] $SourceOffset,
        [byte[]] $Destination,
        [int64] $DestinationOffset,
        [int64] $Count
    , [scriptblock] $HeartbeatAction)
    for ($copied = [int64]0; $copied -lt $Count; $copied += 1MB) {
        $chunk = [int64][Math]::Min([int64]1MB, $Count - $copied)
        [Array]::Copy($Source, $SourceOffset + $copied, $Destination, $DestinationOffset + $copied, $chunk)
        if ($HeartbeatAction) { $null = & $HeartbeatAction }
    }
}

function ConvertTo-NewlineStyle {
    param([string] $Text, [string] $NewlineStyle)
    if (-not @('lf', 'crlf').Contains($NewlineStyle)) { throw 'Workset NEW localization newline style must be uniformly LF or CRLF.' }
    $normalized = $Text -creplace '\r\n|\n\r|\r|\n', [string][char]10
    if ([string]::Equals($NewlineStyle, 'crlf')) { return $normalized.Replace([string][char]10, ([string][char]13 + [string][char]10)) }
    $normalized
}

function Get-LocalizationApprovedExpressionText {
    param([string] $Text, [string] $NewlineStyle)
    (ConvertTo-NewlineStyle -Text $Text -NewlineStyle $NewlineStyle).Trim()
}

function Test-SafeLuaExpression {
    param([string] $Expression, [scriptblock] $HeartbeatAction, [scriptblock] $SyntaxCompilerForTest, [string] $LuaJitPath, [string] $LuaJitReceiptPath)
    if ([string]::IsNullOrWhiteSpace($Expression)) { throw 'Approved zh-tw expression cannot be empty.' }
    $trimmed = $Expression.Trim()
    $wrapper = "return { unit = { en = $trimmed } }"
    $document = Get-LuaLocalizationDocument -Bytes ([Text.UTF8Encoding]::new($false, $true).GetBytes($wrapper)) -DisplayPath '<approved-expression>' -SourceId 'expression-check' -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
    if ($LuaJitReceiptPath) { Assert-LuaJitScanIntegrity $document }
    if (@($document.units).Count -ne 1 -or -not [string]::Equals($document.units[0].sourceExpression.raw, $trimmed)) {
        throw 'Approved zh-tw expression escapes a single Lua field value.'
    }
    [ordered]@{ raw = $trimmed; canonical = $document.units[0].sourceExpression.canonical }
}

function New-Edit {
    param([int64] $Start, [int64] $Length, [byte[]] $Replacement, [string] $UnitId, [string] $Operation, [scriptblock] $HeartbeatAction)
    [ordered]@{
        startByte = $Start
        lengthByte = $Length
        replacement = $Replacement
        replacementSha256 = Get-Sha256Bytes -Bytes $Replacement -HeartbeatAction $HeartbeatAction
        unitId = $UnitId
        operation = $Operation
    }
}

function Get-RemovalEdits {
    param([Collections.IDictionary] $Expression, [byte[]] $Bytes, [string] $UnitId, [scriptblock] $HeartbeatAction)
    $edits = [Collections.Generic.List[object]]::new()
    $fieldStart = [int64]$Expression.fieldStartByte
    $fieldLength = [int64]$Expression.fieldLengthByte
    if ([int64]$Expression.separatorLengthByte -gt 0) {
        $edits.Add((New-Edit -Start $fieldStart -Length $fieldLength -Replacement ([byte[]]::new(0)) -UnitId $UnitId -Operation (([char[]](82, 69, 77, 79, 86, 69)) -join '') -HeartbeatAction $HeartbeatAction))
        return @($edits)
    }
    $cursor = $fieldStart - 1
    while ($cursor -ge 0 -and $Bytes[$cursor] -in @(9, 10, 13, 32)) {
        if (($cursor -band 0xFFFFF) -eq 0) { if ($HeartbeatAction) { $null = & $HeartbeatAction } }
        $cursor--
    }
    if ($cursor -ge 0 -and $Bytes[$cursor] -in @(44, 59)) {
        $edits.Add((New-Edit -Start $cursor -Length 1 -Replacement ([byte[]]::new(0)) -UnitId $UnitId -Operation 'REMOVE_SEPARATOR' -HeartbeatAction $HeartbeatAction))
    }
    $edits.Add((New-Edit -Start $fieldStart -Length $fieldLength -Replacement ([byte[]]::new(0)) -UnitId $UnitId -Operation (([char[]](82, 69, 77, 79, 86, 69)) -join '') -HeartbeatAction $HeartbeatAction))
    @($edits)
}

function Get-InsertionEdit {
    param([Collections.IDictionary] $Unit, [string] $Expression, [byte[]] $Bytes, [string] $Newline, [scriptblock] $HeartbeatAction)
    if ($null -eq $Unit.sourceExpression) { throw 'Cannot insert zh-tw without a stable en source field.' }
    $tableClose = [int64]$Unit.tableCloseByte
    $tableOpen = [int64]$Unit.tableOpenByte
    $multiline = $false
    for ($index = $tableOpen; $index -lt $tableClose; $index++) {
        if (($index -band 0xFFFFF) -eq 0) { if ($HeartbeatAction) { $null = & $HeartbeatAction } }
        if ($Bytes[$index] -eq 10) { $multiline = $true; break }
    }
    if ($multiline) {
        $sourceStart = [int64]$Unit.sourceExpression.fieldStartByte
        $lineStart = $sourceStart - 1
        while ($lineStart -ge 0 -and $Bytes[$lineStart] -ne 10) {
            if (($lineStart -band 0xFFFFF) -eq 0) { if ($HeartbeatAction) { $null = & $HeartbeatAction } }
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
    New-Edit -Start ($tableOpen + 1) -Length 0 -Replacement ([Text.UTF8Encoding]::new($false, $true).GetBytes($replacementText)) -UnitId ([string]$Unit.unitId) -Operation 'INSERT' -HeartbeatAction $HeartbeatAction
}

function Invoke-ByteEdits {
    param([byte[]] $Bytes, [object[]] $Edits, [scriptblock] $HeartbeatAction)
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
            if ($start -gt 0) { Write-ByteRangeWithHeartbeat -Destination $memory -Bytes $result -Offset 0 -Count $start -HeartbeatAction $HeartbeatAction }
            $replacement = [byte[]]$edit.replacement
            if ($replacement.Length -gt 0) { Write-ByteRangeWithHeartbeat -Destination $memory -Bytes $replacement -Offset 0 -Count $replacement.Length -HeartbeatAction $HeartbeatAction }
            $tailStart = $start + $length
            if ($tailStart -lt $result.LongLength) {
                Write-ByteRangeWithHeartbeat -Destination $memory -Bytes $result -Offset $tailStart -Count ($result.LongLength - $tailStart) -HeartbeatAction $HeartbeatAction
            }
            $updated = $memory.ToArray()
        }
        finally { $memory.Dispose() }
        $result = $updated
        $previousStart = $start
    }
    $result
}

function Get-LocalizationWorksetRawNewArchivePath {
    param([Collections.IDictionary] $Workset, [string] $RunRoot, [scriptblock] $HeartbeatAction)

    $stagingRoot = [IO.Path]::GetFullPath([string]$Workset.new.root)
    $stagedPath = Resolve-PortableContainedPath -Root $stagingRoot -Path ([string]$Workset.new.path)
    $relativeToMod = [IO.Path]::GetRelativePath($stagingRoot, $stagedPath).Replace('\', '/')
    $relativeNew = ([string]$Workset.modRelativePath).TrimEnd('/') + '/' + $relativeToMod
    $pathHash = Get-Sha256Bytes -Bytes ([Text.Encoding]::UTF8.GetBytes($relativeNew)) -HeartbeatAction $HeartbeatAction
    Join-Path $RunRoot ('artifacts/localization/' + $pathHash.Substring(0, 16) + '/new.lua')
}

function Get-LocalizationWorksetLegacyInput {
    param([Collections.IDictionary] $Workset, [byte[]] $CurrentBytes, [string] $CurrentSha256,
        [string] $RunRoot, [scriptblock] $ReadBytes, [scriptblock] $HeartbeatAction)

    if ([string]::Equals($CurrentSha256, [string]$Workset.new.sha256, [StringComparison]::Ordinal) -and
        $CurrentBytes.LongLength -eq [int64]$Workset.new.size) {
        return ,$CurrentBytes
    }
    $rawPath = Get-LocalizationWorksetRawNewArchivePath -Workset $Workset -RunRoot $RunRoot -HeartbeatAction $HeartbeatAction
    if (Test-PortableReparseItem -Path $rawPath -TrustedRoot $RunRoot -Label 'Raw NEW localization evidence') {
        throw 'Legacy localization retry raw NEW evidence contains a symlink or reparse point.'
    }
    try { $bytes = & $ReadBytes $rawPath }
    catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
        throw 'Legacy localization retry requires its archived raw NEW evidence.'
    }
    if ($bytes.LongLength -ne [int64]$Workset.new.size -or
        -not [string]::Equals((Get-Sha256Bytes -Bytes $bytes -HeartbeatAction $HeartbeatAction), [string]$Workset.new.sha256, [StringComparison]::Ordinal)) {
        throw 'Legacy localization retry raw NEW evidence changed.'
    }
    ,$bytes
}

# Duplicate constructor key: every occurrence's zh-tw slot receives the same
# zh-tw text. Only zh-tw values are replaced; no language field is added or
# removed. A replaced (dead) occurrence's edit is a NORMALIZE_DUPLICATE edit.
function Add-LocalizationDuplicateNormalizationEdits {
    param([Collections.IDictionary] $Unit, [string] $Raw, [string] $Canonical, [Collections.Generic.List[object]] $Edits,
        [Collections.IDictionary] $ExpectedZhTw, [scriptblock] $HeartbeatAction)
    if (-not $Unit.Contains('duplicateOccurrences')) { return }
    foreach ($occurrence in @($Unit.duplicateOccurrences)) {
        if ($null -eq $occurrence.zhTwExpression) { throw ('Localization duplicate key occurrence has no zh-tw slot: {0}' -f ([string]$occurrence.unitId)) }
        if ([string]::Equals([string]$occurrence.unitId, [string]$Unit.unitId, [StringComparison]::Ordinal)) { continue }
        if (-not [string]::Equals([string]$occurrence.zhTwExpression.raw, $Raw, [StringComparison]::Ordinal)) {
            $replacement = [Text.UTF8Encoding]::new($false, $true).GetBytes($Raw)
            $Edits.Add((New-Edit -Start ([int64]$occurrence.zhTwExpression.startByte) -Length ([int64]$occurrence.zhTwExpression.lengthByte) -Replacement $replacement -UnitId ([string]$occurrence.unitId) -Operation 'NORMALIZE_DUPLICATE' -HeartbeatAction $HeartbeatAction))
        }
        $ExpectedZhTw[[string]$occurrence.unitId] = $Canonical
    }
}

function Get-LocalizationWorksetApplyPlan {
    param([Collections.IDictionary] $Workset, [Collections.IDictionary] $Before, [byte[]] $OriginalBytes,
        [Collections.IDictionary] $TermEdit, [scriptblock] $HeartbeatAction, [scriptblock] $SyntaxCompilerForTest, [string] $LuaJitPath, [string] $LuaJitReceiptPath)

    $beforeById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($unit in @($before.units)) {
        if ($unit.blockedReason) { throw "Localization apply found a blocked NEW unit: $($unit.unitId) ($($unit.blockedReason))" }
        $beforeById[[string]$unit.unitId] = $unit
    }
    $sharedOffsets = Get-LocalizationWorksetSharedTableOffsets -Units @($before.units)
    $edits = [Collections.Generic.List[object]]::new()
    $expectedZhTw = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $generatedZhTw = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    Assert-LocalizationWorksetSharedRestorationCoverage -ParsedUnits $before.units -ReviewedUnits $workset.units
    $restoredSharedOffsets = [Collections.Generic.HashSet[long]]::new()
    $restoredSharedFields = [Collections.Generic.HashSet[long]]::new()
    $positionalIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($insert in @(Get-LocalizationWorksetPositionalInsertions -ParsedUnits $before.units -ReviewedUnits $workset.units `
            -ReviewSimplifiedChanges:([string]::Equals($workset['positionalLabelReview'], 'zh-cn-changes')))) {
        if ($HeartbeatAction) { $null = & $HeartbeatAction }
        $edits.Add((New-Edit -Start $insert.startByte -Length 0 -Replacement ([Text.Encoding]::UTF8.GetBytes($insert.text)) -UnitId $insert.unitId -Operation 'INSERT' -HeartbeatAction $HeartbeatAction))
        if ($null -ne $insert.literal) {
            $null = $positionalIds.Add($insert.unitId)
            $expectedZhTw[$insert.unitId] = $insert.literal
            $generatedZhTw[$insert.unitId] = $insert.literal
        }
    }
    foreach ($unit in @($workset.units)) {
        if ($positionalIds.Contains([string]$unit.unitId)) { continue }
        $action = [string]$unit.action
        if (-not [string]::Equals($action, 'AI_REQUIRED') -and
            (-not [string]::Equals([string]$unit.reviewStatus, 'not-required') -or $null -ne $unit.suggestedZhTwExpression)) {
            throw ('Localization review fields were edited outside AI_REQUIRED: {0}' -f ([string]$unit.unitId))
        }
        if (@('NONE', 'ACCEPT_REMOVAL').Contains($action)) {
            $keptUnit = $null
            if ([string]::Equals($action, 'NONE') -and $beforeById.TryGetValue([string]$unit.unitId, [ref]$keptUnit) -and
                $keptUnit.Contains('duplicateOccurrences')) {
                Add-LocalizationDuplicateNormalizationEdits -Unit $keptUnit -Raw ([string]$keptUnit.zhTwExpression.raw) -Canonical ([string]$keptUnit.zhTwExpression.canonical) `
                    -Edits $edits -ExpectedZhTw $expectedZhTw -HeartbeatAction $HeartbeatAction
            }
            continue
        }
        if ([string]::Equals($action, 'BLOCKED')) { throw ('Blocked localization unit cannot be applied: {0}' -f ([string]$unit.unitId)) }
        if ($null -eq $unit.new) { throw ('Localization action requires a NEW unit: {0}' -f ([string]$unit.unitId)) }
        $currentUnit = $null
        if (-not $beforeById.TryGetValue([string]$unit.unitId, [ref]$currentUnit)) { throw ('Localization unit is missing from NEW bytes: {0}' -f ([string]$unit.unitId)) }
        $shared = $null -ne $currentUnit.tableOpenByte -and $sharedOffsets.Contains([long]$currentUnit.tableOpenByte)
        $writeBlockReason = Get-LocalizationWorksetWriteBlockReason -Action $action -OldUnit $unit.old -NewUnit $currentUnit -SharedNewTable:$shared -Review $unit
        if ($currentUnit.blockedReason -or $writeBlockReason) {
            $reason = if ($currentUnit.blockedReason) { $currentUnit.blockedReason } else { $writeBlockReason }
            throw ('Localization unit requires separate review before editing generated bytes: {0} ({1})' -f ([string]$unit.unitId), $reason)
        }
        $target = $null
        if ([string]::Equals($action, 'RESTORE_OLD_ZH_TW')) {
            $target = if ($null -ne $unit.old.zhTwExpression) {
                [ordered]@{ raw = ConvertTo-NewlineStyle -Text ([string]$unit.old.zhTwExpression.raw) -NewlineStyle ([string]$workset.new.newline); canonical = [string]$unit.old.zhTwExpression.canonical }
            }
            else { $null }
        }
        elseif ([string]::Equals($action, 'AI_REQUIRED')) {
            if ([string]::Equals([string]$unit.reviewStatus, 'preserved') -and $null -eq $unit.suggestedZhTwExpression) {
                if ($currentUnit.Contains('duplicateOccurrences')) {
                    Add-LocalizationDuplicateNormalizationEdits -Unit $currentUnit -Raw ([string]$currentUnit.zhTwExpression.raw) -Canonical ([string]$currentUnit.zhTwExpression.canonical) `
                        -Edits $edits -ExpectedZhTw $expectedZhTw -HeartbeatAction $HeartbeatAction
                }
                continue
            }
            if (-not [string]::Equals([string]$unit.reviewStatus, 'approved')) { throw ('AI_REQUIRED localization unit is not approved: {0}' -f ([string]$unit.unitId)) }
            $approvedExpression = Get-LocalizationApprovedExpressionText -Text ([string]$unit.suggestedZhTwExpression) -NewlineStyle ([string]$workset.new.newline)
            $target = Test-SafeLuaExpression -Expression $approvedExpression -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            if ((Test-LuaModLocalizeCall $target.raw) -and
                (Get-LuaExecutionProvenValue $target.raw) -isnot [Collections.IDictionary]) {
                throw ('AI_REQUIRED localization expression has an unproven mod:localize call: {0}' -f ([string]$unit.unitId))
            }
            if (-not (Test-LuaNonStringTokenSequence -Source ([string]$currentUnit.sourceExpression.raw) -Translation $target.raw)) {
                throw ('AI_REQUIRED localization expression token structure differs from NEW English: {0}' -f ([string]$unit.unitId))
            }
        }
        else { throw "Unsupported localization workset action: $action" }

        # Rule (c): a setting/function-derived call row is never a translation unit.
        if ($currentUnit.Contains('settingDerivedCall') -and $currentUnit.settingDerivedCall) {
            throw ('Localization setting-derived call cannot be edited: {0}' -f ([string]$unit.unitId))
        }
        if ($currentUnit.Contains('duplicateOccurrences') -and ($null -eq $target -or $null -eq $currentUnit.zhTwExpression)) {
            throw ('Localization duplicate key unit cannot add or remove a zh-tw field: {0}' -f ([string]$unit.unitId))
        }
        if ($null -eq $target -and $null -ne $currentUnit.zhTwExpression) {
            foreach ($edit in Get-RemovalEdits -Expression $currentUnit.zhTwExpression -Bytes $originalBytes -UnitId ([string]$unit.unitId) -HeartbeatAction $HeartbeatAction) { $edits.Add($edit) }
            $expectedZhTw[[string]$unit.unitId] = $null
        }
        elseif ($null -ne $target -and $null -ne $currentUnit.zhTwExpression) {
            $replacement = [Text.UTF8Encoding]::new($false, $true).GetBytes([string]$target.raw)
            # A shared literal restore writes its one shared zh-tw field once.
            if ($shared -and -not $restoredSharedFields.Add([long]$currentUnit.zhTwExpression.startByte)) {
                $expectedZhTw[[string]$unit.unitId] = [string]$target.canonical
                continue
            }
            $edits.Add((New-Edit -Start ([int64]$currentUnit.zhTwExpression.startByte) -Length ([int64]$currentUnit.zhTwExpression.lengthByte) -Replacement $replacement -UnitId ([string]$unit.unitId) -Operation 'REPLACE' -HeartbeatAction $HeartbeatAction))
            $expectedZhTw[[string]$unit.unitId] = [string]$target.canonical
            Add-LocalizationDuplicateNormalizationEdits -Unit $currentUnit -Raw ([string]$target.raw) -Canonical ([string]$target.canonical) `
                -Edits $edits -ExpectedZhTw $expectedZhTw -HeartbeatAction $HeartbeatAction
        }
        elseif ($null -ne $target) {
            $insertionNewline = if ([string]::Equals($workset.new.newline, 'crlf')) { [string][char]13 + [string][char]10 } else { [string][char]10 }
            if (-not $shared -or $restoredSharedOffsets.Add([long]$currentUnit.tableOpenByte)) {
                $edits.Add((Get-InsertionEdit -Unit $currentUnit -Expression ([string]$target.raw) -Bytes $originalBytes -Newline $insertionNewline -HeartbeatAction $HeartbeatAction))
            }
            $expectedZhTw[[string]$unit.unitId] = [string]$target.canonical
            if ($shared) { $generatedZhTw[[string]$unit.unitId] = [string]$target.raw }
        }
    }

    if ($null -ne $termEdit) {
        $edits.Add((New-Edit -Start $termEdit.startByte -Length $termEdit.lengthByte -Replacement $termEdit.replacement -UnitId $termEdit.unitId -Operation $termEdit.operation -HeartbeatAction $HeartbeatAction))
        $expectedZhTw[$termEdit.unitId] = (Test-SafeLuaExpression -Expression ([Text.Encoding]::UTF8.GetString($termEdit.replacement)) -HeartbeatAction $HeartbeatAction -SyntaxCompilerForTest $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath).canonical
    }

    $updatedBytes = Invoke-ByteEdits -Bytes $originalBytes -Edits @($edits) -HeartbeatAction $HeartbeatAction
    $serializedEdits = @($edits | ForEach-Object {
        if ($HeartbeatAction) { $null = & $HeartbeatAction }
        $oldBytes = [byte[]]::new([int64]$_.lengthByte)
        if ($oldBytes.Length -gt 0) {
            Copy-ByteRangeWithHeartbeat -Source $originalBytes -SourceOffset ([int64]$_.startByte) `
                -Destination $oldBytes -DestinationOffset 0 -Count $oldBytes.Length -HeartbeatAction $HeartbeatAction
        }
        [ordered]@{
            unitId = $_.unitId
            operation = $_.operation
            startByte = $_.startByte
            lengthByte = $_.lengthByte
            oldSha256 = Get-Sha256Bytes -Bytes $oldBytes -HeartbeatAction $HeartbeatAction
            replacementBase64 = [Convert]::ToBase64String([byte[]]$_.replacement)
            replacementSha256 = $_.replacementSha256
        }
    })
    [ordered]@{
        bytes = $updatedBytes
        sha256 = Get-Sha256Bytes -Bytes $updatedBytes -HeartbeatAction $HeartbeatAction
        edits = $serializedEdits
        expectedZhTw = $expectedZhTw
        generatedZhTw = $generatedZhTw
    }
}

function Assert-LocalizationWorksetApplyPlan {
    param([Collections.IDictionary] $Plan, [Collections.IDictionary] $Receipt,
        [byte[]] $OutputBytes, [scriptblock] $HeartbeatAction)

    $actualReceiptEdits = @($Receipt.edits)
    if ($actualReceiptEdits.Count -ne $Plan.edits.Count) { throw 'Localization apply receipt differs from the deterministic edit plan.' }
    for ($index = 0; $index -lt $Plan.edits.Count; $index++) {
        if (($index -band 0x3FF) -eq 0) { if ($HeartbeatAction) { $null = & $HeartbeatAction } }
        $actual = $actualReceiptEdits[$index]
        $expected = $Plan.edits[$index]
        $actualKeys = @($actual.Keys | Sort-Object)
        if (-not [string]::Equals(($actualKeys -join ','), 'lengthByte,oldSha256,operation,replacementBase64,replacementSha256,startByte,unitId') -or
            -not [string]::Equals([string]$actual.unitId, [string]$expected.unitId) -or
            -not [string]::Equals([string]$actual.operation, [string]$expected.operation) -or
            [int64]$actual.startByte -ne [int64]$expected.startByte -or
            [int64]$actual.lengthByte -ne [int64]$expected.lengthByte -or
            -not [string]::Equals([string]$actual.oldSha256, [string]$expected.oldSha256) -or
            -not [string]::Equals([string]$actual.replacementBase64, [string]$expected.replacementBase64) -or
            -not [string]::Equals([string]$actual.replacementSha256, [string]$expected.replacementSha256)) {
            throw 'Localization apply receipt differs from the deterministic edit plan.'
        }
    }

    if ([int64]$Receipt.outputSize -ne $Plan.bytes.LongLength -or
        -not [string]::Equals([string]$Receipt.outputSha256, $Plan.sha256, [StringComparison]::Ordinal) -or
        ($PSBoundParameters.ContainsKey('OutputBytes') -and
            ($OutputBytes.LongLength -ne $Plan.bytes.LongLength -or
                -not [string]::Equals((Get-Sha256Bytes -Bytes $OutputBytes -HeartbeatAction $HeartbeatAction), $Plan.sha256, [StringComparison]::Ordinal)))) {
        throw 'Merged localization evidence differs from the deterministic edit plan.'
    }
}

Export-ModuleMember -Function ConvertTo-NewlineStyle, Get-LocalizationWorksetRerunSidecarAbsence, Get-LocalizationApprovedExpressionText, Get-LocalizationWorksetApplyPlan, Assert-LocalizationWorksetApplyPlan, Get-LocalizationWorksetLegacyInput,
    Get-LocalizationWorksetRawNewArchivePath,
    Get-ImmutableWorksetContractSha256, Get-LocalizationTranslationBinding, Get-LocalizationGitBlobBytes,
    Test-LocalizationExecutionSupportedValue, Test-LocalizationExecutionValueEqual, Test-LocalizationExecutionRowsEqual, Test-LocalizationExecutionFinalRowsEqual, Get-LocalizationExecutionDecision, Get-UnitSnapshotJson, Assert-LocalizationTranslationBinding, Assert-LocalizationDocumentMetadata,
    Get-ReviewedTerminologyContext, Get-ReviewedTerminologyEdit,
    New-ReviewedTerminologyEvidence,
    Assert-LocalizationWorksetPositionalOutput,
    Get-LocalizationWorksetWriteBlockReason, Get-LocalizationWorksetSharedTableOffsets, Test-LocalizationWorksetSharedLiteralRestore, Get-LocalizationWorksetSharedLiteralRestoreViolations, Test-LocalizationWorksetPositionalAppend, Get-LocalizationWorksetPositionalDecision, Get-LocalizationWorksetPositionalInsertions, Assert-LocalizationWorksetSharedRestorationCoverage, Get-LocalizationWorksetSidecarRelativePath, Test-LocalizationWorksetStagedSidecarAbsent, Test-LocalizationWorksetTreeSidecarAbsent, Assert-LocalizationWorksetPassthroughCoverage,
    Get-LocalizationBlockerDescriptor, ConvertTo-LocalizationBlockers, Get-LocalizationBlockingReport
