# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Audit rewrite of assignments to plain names (Markers utils/gradient_text shape)' {
    BeforeAll {
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
        function Get-LuaTokensForTest([string] $Text) {
            & @(Get-Module LuaLocalizationScanner)[0] { param($t) @(Get-LuaTokens $t | ForEach-Object { $_.text }) } $Text
        }
    }

    # Scenario: Given an assignment whose targets are only plain names, When the audit rewrite runs, Then the statement is kept unchanged.
    # Purpose: Plain names are locals or globals, never table fields, so the write recorder has nothing to observe;
    # gradient_text declares `local start_r, start_g, start_b = ...`.
    It 'UnitT7437_plain-name assignment kept <Name>' -ForEach @(
        @{Name='local declaration list'; Source='local a, b, c = 1, 2, 3'}
        @{Name='swap of existing names'; Source='local a, b = 1, 2 a, b = b, a'}
        @{Name='after a call statement'; Source='local a, b f() a, b = 1, 2'}
        @{Name='single name'; Source='local a = 1'}
    ) {
        $rewritten = ConvertTo-LuaExecutionAuditSource $Source # When
        # Then: no writer is introduced and every token is preserved in order.
        $rewritten.Contains('__localization_writer', [StringComparison]::Ordinal) | Should -BeFalse
        (@(Get-LuaTokensForTest $rewritten) -join ' ') | Should -BeExactly (@(Get-LuaTokensForTest $Source) -join ' ')
    }

    # Scenario: Given exactly one target that is not a plain name, When the audit rewrite runs, Then it stays unsupported.
    # Purpose: A table field in a multiple assignment would bypass the write recorder.
    It 'UnitT7438_non-plain target in a list rejected <Name>' -ForEach @(
        @{Name='field first'; Source='local t, a = {} t.x, a = 1, 2'; Reason='assignment_target'}
        @{Name='index first'; Source='local t, a = {} t[1], a = 1, 2'; Reason='assignment_target'}
        @{Name='call field first'; Source='local a f().x, a = 1, 2'; Reason='assignment_target'}
        @{Name='method-like field first'; Source='local t, a = {} t.y.x, a = 1, 2'; Reason='assignment_target'}
        @{Name='field last'; Source='local t, a = {} a, t.x = 1, 2'; Reason='multiple_assignment'}
        @{Name='index last'; Source='local t, a = {} a, t[1] = 1, 2'; Reason='multiple_assignment'}
        @{Name='field in the middle'; Source='local t, a, b = {} a, t.x, b = 1, 2, 3'; Reason='assignment_target'}
    ) {
        { ConvertTo-LuaExecutionAuditSource $Source } | Should -Throw "execution_unsupported_value:$Reason" # When / Then
    }

    # Scenario: Given a single field assignment, When the audit rewrite runs, Then it still goes through the writer.
    # Purpose: The plain-name rule must not change the existing field-write rewrite.
    It 'UnitT7439_single field write still recorded' {
        $rewritten = ConvertTo-LuaExecutionAuditSource 'local t = {} t[1] = 2' # When
        $rewritten | Should -BeExactly 'local t = (__localization_constructor{}) __localization_writer(t)[ 1 ] = 2' # Then
    }
}
