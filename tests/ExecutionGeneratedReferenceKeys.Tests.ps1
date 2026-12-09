# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Ambiguous key path of generated reference placeholders (Markers template writes)' {
    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
        # Markers shape: a function rewrites a language of each accumulator row.
        $script:source = "local mod = get_mod(`"m`")`nlocal loc = {`n`ta = { en = `"A`" },`n}`nlocal f = function()`n" +
            "`tfor key, values in pairs(loc) do`n`t`tlocal t = g(values)`n`t`tloc[key].en = t`n`tend`nend`nf()`nreturn loc`n"
        $script:reason = 'ambiguous_key_path: values)loc[key]'
        function Read-ReferenceDocument {
            Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($script:source)) -SourceId 'markers-reference'
        }
        function Get-Resolved($Document, [bool] $GameSource = $true, [bool] $PairVerified = $true) {
            $files = if ($GameSource) { @(@{ path = 'scripts/x.lua' }) } else { @() }
            $run = @{ output = [ordered]@{ gameSource = @{ files = $files } } }
            $coverage = @{ blockedReasons = @($script:reason); blockedUnits = @() }
            @(& (Get-Module LocalizationCoverage) { param($d, $c, $r, $p) Get-ExecutionResolvedReasons $d $c ([byte[]]@()) $r $p $null } $Document $coverage $run $PairVerified)
        }
    }

    # Scenario: Given an ambiguous key path that only names a generated reference placeholder, When game-source execution verified the generated pair, Then the reason is resolved.
    # Purpose: the name is the scanner's context label for an unproven accumulator reference that the execution proof already resolves.
    It 'UnitT7487_placeholder name is resolved' {
        $document = Read-ReferenceDocument
        @($document.documentBlockedReasons) | Should -Contain $script:reason
        Get-Resolved $document | Should -Contain $script:reason
    }

    # Scenario: Given one condition broken, When reasons are resolved, Then the ambiguous key path stays.
    # Purpose: only game-source mode with a verified pair, and only names carried solely by generated placeholders, qualify.
    It 'UnitT7487_placeholder name stays blocked <Name>' -ForEach @(
        @{Name='no game source'; Edit='gameSource'}
        @{Name='pair not verified'; Edit='pair'}
        @{Name='a static unit has the key'; Edit='static'}
        @{Name='a root unit with a generated reason has the key'; Edit='root'}
        @{Name='placeholder blocked for another reason'; Edit='reason'}
        @{Name='no unit has the key'; Edit='missing'}
    ) {
        $document = Read-ReferenceDocument
        $placeholder = @($document.units | Where-Object key -CEQ 'values)loc[key]')[0]
        $gameSource = $true; $pair = $true
        switch ($Edit) {
            'gameSource' { $gameSource = $false }
            'pair' { $pair = $false }
            'static' { $document.units = @($document.units) + @([ordered]@{ containerPath = '$'; key = 'values)loc[key]'; blockedReason = $null }) }
            'root' { $document.units = @($document.units) + @([ordered]@{ containerPath = '$'; key = 'values)loc[key]'; blockedReason = 'localization_accumulator_reference_unproven' }) }
            'reason' { $placeholder.blockedReason = 'generated_pairs_key_collision_unproven' }
            'missing' { $document.units = @($document.units | Where-Object key -CNE 'values)loc[key]') }
        }
        Get-Resolved $document $gameSource $pair | Should -Not -Contain $script:reason
    }

    # Scenario: Given an unsupported generated key placeholder, When tested, Then it qualifies like an accumulator reference placeholder.
    # Purpose: both generated details are resolved by the same execution proof.
    It 'UnitT7487_unsupported generated key placeholder' {
        $document = Read-ReferenceDocument
        @($document.units | Where-Object key -CEQ 'values)loc[key]')[0].blockedReason = 'unsupported_generated_localization_key'
        Get-Resolved $document | Should -Contain $script:reason
    }
}
