# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Nested io_dofile side loads (Markers utils/gradient_text shape)' {
    BeforeAll {
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
        $script:Target = 'M/scripts/mods/M/utils/gradient_text'
        function New-NestedSideloadFixture {
            param([string] $Root)
            $mod = Join-Path $Root 'mods/M'
            $dir = Join-Path $mod 'scripts/mods/M'
            $null = [IO.Directory]::CreateDirectory((Join-Path $dir 'utils/deeper'))
            $null = [IO.Directory]::CreateDirectory((Join-Path $mod 'scripts/mods/Other'))
            $files = [ordered]@{
                'scripts/mods/M/M_localization.lua' = 'return {}'
                'scripts/mods/M/utils/gradient_text.lua' = 'return function(t) return t end'
                'scripts/mods/M/utils/unreferenced.lua' = 'return 1'
                'scripts/mods/M/utils/deeper/leaf.lua' = 'return 2'
                'scripts/mods/M/utils/notes.txt' = 'x'
                'scripts/mods/Other/helper.lua' = 'return 3'
                'scripts/outside.lua' = 'return 4'
            }
            foreach ($name in $files.Keys) { [IO.File]::WriteAllText((Join-Path $mod $name), $files[$name]) }
            & git -C $Root init --quiet; & git -C $Root add -A; & git -C $Root -c user.name=t -c user.email=t@t commit --quiet -m fixture
            $commit = (& git -C $Root rev-parse HEAD).Trim()
            # OLD reads the immutable tree: a later working-copy edit must not be bound.
            [IO.File]::WriteAllText((Join-Path $dir 'utils/gradient_text.lua'), 'return "working copy"')
            [pscustomobject]@{ mod = $mod; commit = $commit }
        }
        function Get-NestedSideloadSource {
            param([string] $Kind, [string] $Root, $Fixture)
            if ($Kind -ceq 'tree') {
                return [ordered]@{ kind='tree'; repository=$Root; commit=$Fixture.commit; modRelativePath='mods/M'; mainPath='mods/M/scripts/mods/M/M_localization.lua' }
            }
            [ordered]@{ kind='staged'; root=$Fixture.mod; mainPath=(Join-Path $Fixture.mod 'scripts/mods/M/M_localization.lua'); modRelativePath='mods/M' }
        }
    }

    # Scenario: Given mod:io_dofile calls with one exact string literal argument, When the scanner reads the file, Then only those literal paths are recorded.
    # Purpose: Nested side loads are bound only for paths the chunk names literally; other call shapes give no binding.
    It 'UnitT7431_io_dofile literal targets <Name>' -ForEach @(
        @{Name='single literal'; Source="local mod = get_mod(`"M`")`nlocal g = mod:io_dofile(`"M/scripts/mods/M/utils/gradient_text`")`nreturn {}"; Expected='M/scripts/mods/M/utils/gradient_text'}
        @{Name='two literals sorted and unique'; Source="local mod = get_mod(`"M`")`nmod:io_dofile(`"M/b`")`nmod:io_dofile(`"M/a`")`nmod:io_dofile(`"M/b`")`nreturn {}"; Expected='M/a,M/b'}
        @{Name='variable argument'; Source="local mod = get_mod(`"M`")`nlocal p = `"M/x`"`nmod:io_dofile(p)`nreturn {}"; Expected=''}
        @{Name='concatenated argument'; Source="local mod = get_mod(`"M`")`nmod:io_dofile(`"M/`" .. `"x`")`nreturn {}"; Expected=''}
        @{Name='other receiver'; Source="local mod = get_mod(`"M`")`nlocal o = mod`no:io_dofile(`"M/x`")`nreturn {}"; Expected=''}
        @{Name='no io_dofile'; Source="local mod = get_mod(`"M`")`nreturn {}"; Expected=''}
    ) {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Source) # Given
        $document = Get-LuaLocalizationDocument -Bytes $bytes -SourceId 'nested-io-dofile' -SyntaxCompilerForTest { 'valid' } # When
        (@($document['ioDofileLiteralTargets']) -join ',') | Should -BeExactly $Expected # Then
    }

    # Scenario: Given a literal io_dofile target in a subdirectory of the localization directory, When side loads are bound, Then the exact file is bound from the tree (OLD) or the staged snapshot (NEW).
    # Purpose: Markers loads utils/gradient_text; the binding must use the immutable bytes for OLD and the staged bytes for NEW.
    It 'UnitT7432_nested literal side load is bound <Kind>' -ForEach @(@{Kind='tree'}, @{Kind='staged'}) {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $fixture = New-NestedSideloadFixture $root
        $source = Get-NestedSideloadSource $Kind $root $fixture
        $document = [ordered]@{ ioDofileLoaderCallCount = 1; ioDofileLiteralTargets = @($script:Target) } # Given
        $sideloads = @(Get-LocalizationExecutionSideloads -Source $source -Document $document) # When
        # Then
        (@($sideloads.path) -join ',') | Should -BeExactly $script:Target
        $expected = if ($Kind -ceq 'tree') { 'return function(t) return t end' } else { 'return "working copy"' }
        [Text.Encoding]::UTF8.GetString($sideloads[0].bytes) | Should -BeExactly $expected
        $sideloads[0].sha256 | Should -BeExactly ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($sideloads[0].bytes)).ToLowerInvariant())
    }

    # Scenario: Given exactly one violated condition per case, When side loads are bound, Then no nested file is bound.
    # Purpose: Only an exact, existing, regular .lua below the localization directory of the same MOD may be bound.
    It 'UnitT7433_nested side load stays unbound <Name> <Kind>' -ForEach @(
        foreach ($kind in @('tree', 'staged')) {
            @{Kind=$kind; Name='not named literally'; Targets=@(); Calls=1}
            @{Kind=$kind; Name='no io_dofile call'; Targets=@('M/scripts/mods/M/utils/gradient_text'); Calls=0}
            @{Kind=$kind; Name='other MOD prefix'; Targets=@('X/scripts/mods/M/utils/gradient_text'); Calls=1}
            @{Kind=$kind; Name='sibling MOD directory'; Targets=@('M/scripts/mods/Other/helper'); Calls=1}
            @{Kind=$kind; Name='outside scripts/mods'; Targets=@('M/scripts/outside'); Calls=1}
            @{Kind=$kind; Name='dot-dot segment'; Targets=@('M/scripts/mods/M/utils/../utils/gradient_text'); Calls=1}
            @{Kind=$kind; Name='explicit .lua suffix'; Targets=@('M/scripts/mods/M/utils/gradient_text.lua'); Calls=1}
            @{Kind=$kind; Name='missing file'; Targets=@('M/scripts/mods/M/utils/absent'); Calls=1}
            @{Kind=$kind; Name='non-Lua file'; Targets=@('M/scripts/mods/M/utils/notes'); Calls=1}
            @{Kind=$kind; Name='case mismatch'; Targets=@('M/scripts/mods/M/Utils/gradient_text'); Calls=1}
        }
    ) {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $fixture = New-NestedSideloadFixture $root
        $source = Get-NestedSideloadSource $Kind $root $fixture
        $document = [ordered]@{ ioDofileLoaderCallCount = $Calls; ioDofileLiteralTargets = @($Targets) } # Given
        $sideloads = @(Get-LocalizationExecutionSideloads -Source $source -Document $document) # When
        @($sideloads | Where-Object { $_.path -clike 'M/scripts/mods/M/*/*' -or $_.path -cnotlike 'M/scripts/mods/M/*' }).Count | Should -Be 0 # Then
    }

    # Scenario: Given a deeper literal target, When side loads are bound, Then any depth below the localization directory is accepted.
    # Purpose: DMF resolves <mod>/<path> relative to the MOD root; depth alone is not a reason to refuse.
    It 'UnitT7434_deeper nested literal side load <Kind>' -ForEach @(@{Kind='tree'}, @{Kind='staged'}) {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $fixture = New-NestedSideloadFixture $root
        $source = Get-NestedSideloadSource $Kind $root $fixture
        $document = [ordered]@{ ioDofileLoaderCallCount = 1; ioDofileLiteralTargets = @('M/scripts/mods/M/utils/deeper/leaf') } # Given
        $sideloads = @(Get-LocalizationExecutionSideloads -Source $source -Document $document) # When
        (@($sideloads.path) -join ',') | Should -BeExactly 'M/scripts/mods/M/utils/deeper/leaf' # Then
        [Text.Encoding]::UTF8.GetString($sideloads[0].bytes) | Should -BeExactly 'return 2'
    }

    # Scenario: Given a staged nested directory that is a junction, When side loads are bound, Then binding fails closed.
    # Purpose: A reparse point could redirect the bound bytes outside the staged snapshot.
    It 'UnitT7435_staged nested reparse point fails closed' -Skip:(-not $IsWindows) {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $fixture = New-NestedSideloadFixture $root
        $outside = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($outside)
        [IO.File]::WriteAllText((Join-Path $outside 'gradient_text.lua'), 'return "outside"')
        $utils = Join-Path $fixture.mod 'scripts/mods/M/utils'
        Remove-Item -LiteralPath $utils -Recurse -Force
        $null = New-Item -ItemType Junction -Path $utils -Target $outside
        $source = Get-NestedSideloadSource 'staged' $root $fixture
        $document = [ordered]@{ ioDofileLoaderCallCount = 1; ioDofileLiteralTargets = @($script:Target) } # Given
        { Get-LocalizationExecutionSideloads -Source $source -Document $document } | Should -Throw '*reparse*' # When / Then
    }

    # Scenario: Given a same-directory sibling and a nested literal target, When side loads are bound, Then both are bound once.
    # Purpose: The nested rule extends the existing same-directory binding without changing it.
    It 'UnitT7436_same-directory and nested side loads together' {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $fixture = New-NestedSideloadFixture $root
        [IO.File]::WriteAllText((Join-Path $fixture.mod 'scripts/mods/M/M_lookup.lua'), 'return 5')
        $source = Get-NestedSideloadSource 'staged' $root $fixture
        $document = [ordered]@{ ioDofileLoaderCallCount = 2; ioDofileLiteralTargets = @('M/scripts/mods/M/M_lookup', $script:Target) } # Given
        $sideloads = @(Get-LocalizationExecutionSideloads -Source $source -Document $document) # When
        (@($sideloads.path | Sort-Object -CaseSensitive) -join ',') | Should -BeExactly ('M/scripts/mods/M/M_lookup,' + $script:Target) # Then
    }
}
