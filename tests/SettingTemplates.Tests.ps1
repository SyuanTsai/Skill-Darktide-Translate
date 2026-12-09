# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Markers settings templates (rule 4, static and host)' {
    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        $script:scanner = Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force -PassThru
        $script:coverage = Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force -PassThru
        $script:execution = Import-Module (Join-Path $scripts 'LuaLocalizationExecution.psm1') -Force -PassThru
        # In the full suite other modules keep nested scanner copies, so Get-Module can return several; bind the imported modules.
        $script:templates = & $script:scanner { $script:LuaSettingTemplates }
        function New-SettingSource([string] $Toggle = 'toggle_pizazz_v2', [hashtable] $Edit = @{}, [string] $Before = '', [string] $After = '') {
            $text = @{}
            foreach ($name in $script:templates.Keys) { $text[$name] = $script:templates[$name].text }
            foreach ($name in $Edit.Keys) {
                $text[$name].Contains($Edit[$name][0]) | Should -BeTrue
                $text[$name] = $text[$name].Replace($Edit[$name][0], $Edit[$name][1])
            }
            "local mod = get_mod(`"markers_aio`")`n$Before`nlocal loc = {`n`tmod_name = { en = `"M`", [`"zh-tw`"] = `"甲`" },`n" +
                "`tmod_name_boring = { en = `"M`", [`"zh-tw`"] = `"甲`" },`n`tmod_name_pizazz = { en = `"P`", [`"zh-tw`"] = `"乙`" },`n" +
                "`tmarker_colour = { en = `"Colour`", [`"zh-tw`"] = `"顏色`" },`n}`n" +
                $text.apply_color_to_text + "`n" + $text.apply_colours + "`napply_colours()`n" + $text[$Toggle] + "`nmod.toggle_pizazz()`n$After`nreturn loc`n"
        }
        function Read-SettingDocument([string] $Source) {
            Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($Source)) -SourceId 'markers-settings'
        }
    }

    # Scenario: Given the exact Markers settings code (v1 and v2 toggles), When scanned, Then both templates are proven.
    # Purpose: only these exact shapes may reach a user setting during execution.
    It 'UnitT7457_proven templates <Toggle>' -ForEach @(@{Toggle='toggle_pizazz_v1'}, @{Toggle='toggle_pizazz_v2'}) {
        (@((Read-SettingDocument (New-SettingSource $Toggle))['settingTemplates']) -join ',') | Should -BeExactly "apply_colours,$Toggle"
    }

    # Scenario: Given exactly one deviation, When scanned, Then the affected template is not proven.
    # Purpose: bad setting-ID shapes, key creation in a branch and shadowed globals fail closed.
    It 'UnitT7458_single-condition negative <Name>' -ForEach @(
        @{Name='setting ID without suffix'; Edit=@{ apply_colours = @('mod:get(key .. "_R")', 'mod:get(key)') }; Expected='toggle_pizazz_v2'}
        @{Name='setting ID other literal'; Edit=@{ toggle_pizazz_v2 = @('"mod_name_pizazz_toggle"', '"other_toggle"') }; Expected='apply_colours'}
        @{Name='key creation in the setting branch'; Edit=@{ apply_colours = @('loc[key][language] = text', 'loc[key .. "_x"] = { [language] = text }') }; Expected='toggle_pizazz_v2'}
        @{Name='toggle writes another key'; Edit=@{ toggle_pizazz_v2 = @('loc.mod_name[language] = name', 'loc.mod_title[language] = name') }; Expected='apply_colours'}
        @{Name='helper differs'; Edit=@{ apply_color_to_text = @('"{#reset()}"', '"{#reset()}x"') }; Expected='toggle_pizazz_v2'}
        @{Name='helper reassigned'; After='apply_color_to_text = nil'; Expected='toggle_pizazz_v2'}
        @{Name='pairs shadowed'; Before='local pairs = pairs'; Expected=''}
        @{Name='string shadowed'; Before='local string = {}'; Expected=''}
        @{Name='type assigned'; Before='type = print'; Expected=''}
        @{Name='duplicate template'; After='local apply_colours_again = nil'; Duplicate=$true; Expected=''}
    ) {
        $source = New-SettingSource -Edit $Edit -Before ([string]$Before) -After ([string]$After)
        if ($Duplicate) { $source = $source.Replace('return loc', $script:templates.apply_colours.text + "`nreturn loc") }
        (@((Read-SettingDocument $source)['settingTemplates'] | Where-Object { $_ }) -join ',') | Should -BeExactly $Expected
    }

    # Scenario: Given proven templates, When the host prepares the execution source, Then only the setting snippets are rewritten and line numbers are kept.
    # Purpose: every mod:get outside a proven template still reaches the unsupported mod:get.
    It 'UnitT7459_host rewrite' {
        $source = New-SettingSource
        $rewritten = ConvertTo-LuaExecutionSettingSource $source @('apply_colours', 'toggle_pizazz_v2')
        $rewritten.Split("`n").Count | Should -Be $source.Split("`n").Count
        $rewritten | Should -Not -Match 'mod:get'
        $rewritten | Should -Match ([regex]::Escape('__localization_setting ( key .. "_G" )'))
        $rewritten | Should -Match ([regex]::Escape('for key , values in __localization_setting_pairs ( loc ) do'))
        ([regex]::Matches($rewritten, 'in pairs \( loc \)')).Count | Should -Be 0
        $rewritten | Should -Match ([regex]::Escape('if __localization_setting_branch ( "all_ne_nil" , r , g , b ) then'))
        $rewritten | Should -Match ([regex]::Escape('__localization_setting_branch ( "ne_false" , __localization_setting ( "mod_name_pizazz_toggle" ) )'))
        $rewritten | Should -Not -Match 'ood_naoe'
        ConvertTo-LuaExecutionSettingSource $source @() | Should -BeExactly $source
        { ConvertTo-LuaExecutionSettingSource $source @('toggle_pizazz_v1') } | Should -Throw 'execution_invalid_binding'
    }

    # Scenario: Given a source that names a setting entry point, When execution is prepared, Then it is rejected before running.
    # Purpose: MOD code can never reach the host-only setting functions.
    It 'UnitT7460_reserved setting entry points' {
        . (Join-Path $PSScriptRoot 'LocalizationExecutionFixtureSupport.ps1')
        $captured = [Collections.Generic.List[object]]::new()
        $engine = { param($Driver, $InputSha256, [byte[]] $Packet, $RunProcess) $captured.Add($Packet); @{ failure = 'execution_test_stop' } }.GetNewClosure()
        Set-LocalizationExecutionTestContext -Engine $engine
        try {
            $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes("local mod = get_mod(`"A`")`nlocal x = __localization_setting(`"a`")`nreturn {}"))
        } finally { Set-LocalizationExecutionTestContext -Engine $null }
        $captured.Count | Should -Be 0
        @($run.blockers | ForEach-Object { $_.code }) | Should -Be @('execution_unsupported_value')
    }

    # Scenario: Given the proven apply_colours template, When execution runs, Then one raw run iterates the key snapshot ascending and the other descending, and any differing output blocks.
    # Purpose: the snapshot is accepted only when the rows and calls do not depend on the traversal order.
    It 'UnitT7493_apply_colours snapshot order runs <Name>' -ForEach @(
        @{Name='order-independent output'; Bind=$true; Desc='A'; Modes='raw,raw-desc,audit'; Failure='execution_test_stop:'}
        @{Name='row value depends on order'; Bind=$true; Desc='B'; Modes='raw,raw-desc'; Failure='execution_nondeterministic:raw.units.return/x'}
        @{Name='row key depends on order'; Bind=$true; Desc='key'; Modes='raw,raw-desc'; Failure='execution_nondeterministic:raw.units.return/x'}
        @{Name='call depends on order'; Bind=$true; Desc='call'; Modes='raw,raw-desc'; Failure='execution_nondeterministic:raw.calls[0]'}
        @{Name='template not bound'; Bind=$false; Desc='A'; Modes='raw,raw,audit'; Failure='execution_test_stop:'}
    ) {
        . (Join-Path $PSScriptRoot 'LocalizationExecutionFixtureSupport.ps1')
        $seen = [Collections.Generic.List[string]]::new()
        $descending = $Desc
        $engine = {
            param($Driver, $InputSha256, [byte[]] $Packet, $RunProcess)
            $mode = [Text.Encoding]::ASCII.GetString($Packet).Split([char]10)[0]
            $seen.Add($mode)
            if ($mode -ceq 'audit') { return @{ failure = 'execution_test_stop' } }
            $units = [ordered]@{ 'return/x' = [ordered]@{ en = 'A' } }
            $calls = @('mod:localize(a)')
            if ($mode -ceq 'raw-desc') {
                switch ($descending) {
                    'B' { $units = [ordered]@{ 'return/x' = [ordered]@{ en = 'B' } } }
                    'key' { $units = [ordered]@{ 'return/y' = [ordered]@{ en = 'A' } } }
                    'call' { $calls = @('mod:localize(b)') }
                }
            }
            $data = [ordered]@{ calls = $calls; units = $units }
            $json = $data | ConvertTo-Json -Depth 8 -Compress
            @{ data = $data; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json))).ToLowerInvariant() }
        }.GetNewClosure()
        Set-LocalizationExecutionTestContext -Engine $engine
        try {
            $arguments = @{ Bytes = [Text.Encoding]::UTF8.GetBytes((New-SettingSource)) }
            if ($Bind) { $arguments.SettingTemplates = @('apply_colours', 'toggle_pizazz_v2') }
            $run = Invoke-LuaLocalizationExecution @arguments
        } finally { Set-LocalizationExecutionTestContext -Engine $null }
        ($seen -join ',') | Should -BeExactly $Modes
        (@($run.blockers | ForEach-Object { "$($_.code):$($_.key)" }) -join "`n") | Should -BeExactly $Failure
    }

    # Scenario: Given a border row added by the proven apply_colours template, When rows are classified, Then only the exact decoration shape is a passthrough row.
    # Purpose: the colour-wrapped English name is decoration, never a translation unit; any other shape stays without a static location.
    It 'UnitT7497_border decoration rows <Name>' -ForEach @(
        @{Name='positive'; Edit=''; Ok=$true}
        @{Name='template not proven'; Edit='noTemplate'; Ok=$false}
        @{Name='other name'; Edit='name'; Ok=$false}
        @{Name='non-numeric colour'; Edit='colour'; Ok=$false}
        @{Name='not a generated write'; Edit='notWritten'; Ok=$false}
        @{Name='empty row'; Edit='empty'; Ok=$false}
        @{Name='construction values'; Edit='construction'; Ok=$false}
        @{Name='no source row'; Edit='noSource'; Ok=$false}
        @{Name='language not in the source row'; Edit='language'; Ok=$false}
        @{Name='value differs from the key (OLD translated zh-tw)'; Edit='value'; Ok=$false}
        @{Name='non-string value'; Edit='number'; Ok=$false}
    ) {
        $decorated = '{#color(120,57,0)}Tarnished{#reset()}'
        $key = "return/$decorated"
        $row = [ordered]@{ en = $decorated; 'zh-tw' = $decorated }
        $construction = [ordered]@{}
        $rows = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $rows['return/Tarnished'] = [ordered]@{ en = 'Tarnished'; 'zh-tw' = '鏽' }
        $writes = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $null = $writes.Add($key)
        $document = [ordered]@{ settingTemplates = @('apply_colours', 'toggle_pizazz_v2') }
        switch ($Edit) {
            'noTemplate' { $document.settingTemplates = @('toggle_pizazz_v2') }
            'name' { $key = 'return/{#color(120,57,0)}Bronze{#reset()}'; $null = $writes.Add($key) }
            'colour' { $key = 'return/{#color(r,57,0)}Tarnished{#reset()}'; $null = $writes.Add($key) }
            'notWritten' { $writes.Clear() }
            'empty' { $row = [ordered]@{} }
            'construction' { $construction = [ordered]@{ en = $decorated } }
            'noSource' { $null = $rows.Remove('return/Tarnished') }
            'language' { $row['fr'] = $decorated }
            'value' { $row['zh-tw'] = '鏽' }
            'number' { $row['zh-tw'] = 1 }
        }
        $result = & $script:coverage { param($k, $r, $c, $w, $d, $rs) Test-ExecutionBorderDecorationRow $k $r $c $w $d $rs } $key $row $construction $writes $document $rows
        $result | Should -Be $Ok
    }

    # Scenario: Given a border passthrough row, When OLD or NEW has a static unit with the same key, Then the pair blocks.
    # Purpose: a passthrough never drops or overwrites an OLD translation of a border row; the source rows stay ordinary units.
    It 'UnitT7498_border passthrough against static units <Name>' -ForEach @(
        @{Name='no static unit'; Static=''; Side='new'; Failure=$null}
        @{Name='OLD static unit with zh-tw'; Static='old'; Side='new'; Failure='execution_unit_without_static_location:return/{#color(120,57,0)}Tarnished{#reset()}'}
        @{Name='NEW static unit'; Static='new'; Side='old'; Failure='execution_unit_without_static_location:return/{#color(120,57,0)}Tarnished{#reset()}'}
        @{Name='source row unit only'; Static='source'; Side='new'; Failure=$null}
    ) {
        $decorated = '{#color(120,57,0)}Tarnished{#reset()}'
        $old = [ordered]@{ units = @() }; $new = [ordered]@{ units = @() }
        $unit = [ordered]@{ containerPath = '$'; key = $decorated; zhTwExpression = @{ raw = '"{#color(120,57,0)}鏽{#reset()}"' } }
        $sourceUnit = [ordered]@{ containerPath = '$'; key = 'Tarnished'; zhTwExpression = @{ raw = '"鏽"' } }
        switch ($Static) { 'old' { $old.units = @($unit) } 'new' { $new.units = @($unit) } 'source' { $old.units = @($sourceUnit); $new.units = @($sourceUnit) } }
        $pass = [ordered]@{}; $pass["return/$decorated"] = [ordered]@{ en = $decorated }
        $oldRows = [ordered]@{ passthrough = $(if ($Side -ceq 'old') { $pass } else { [ordered]@{} }) }
        $newRows = [ordered]@{ passthrough = $(if ($Side -ceq 'new') { $pass } else { [ordered]@{} }) }
        $check = { & $script:coverage { param($a, $b, $c, $d) Assert-ExecutionBorderPassthroughPair $a $b $c $d } $old $oldRows $new $newRows }
        if ($null -eq $Failure) { $check | Should -Not -Throw } else { $check | Should -Throw $Failure }
    }

    # Scenario: Given executed toggle rows, When the settings row rule runs, Then only rows whose other-world key set is provably equal pass.
    # Purpose: a setting may change values but never the key set, and a branch may never drop a language (OLD zh-tw included).
    It 'UnitT7461_toggle rows <Name>' -ForEach @(
        @{Name='v2 positive'; Variant='toggle_pizazz_v2'; Target='{"en":"P","zh-tw":"乙"}'; Initial='{"en":"M","zh-tw":"甲"}'; Pizazz='{"en":"P","zh-tw":"乙"}'; Boring='{"en":"M","zh-tw":"甲"}'; Ok=$true}
        @{Name='v2 other world adds a language'; Variant='toggle_pizazz_v2'; Target='{"en":"P","zh-tw":"乙"}'; Initial='{"en":"M"}'; Pizazz='{"en":"P","zh-tw":"乙"}'; Boring='{"en":"M"}'; Ok=$false}
        @{Name='v2 copy differs'; Variant='toggle_pizazz_v2'; Target='{"en":"P","zh-tw":"甲"}'; Initial='{"en":"M","zh-tw":"甲"}'; Pizazz='{"en":"P","zh-tw":"乙"}'; Boring='{"en":"M","zh-tw":"甲"}'; Ok=$false}
        @{Name='v1 positive'; Variant='toggle_pizazz_v1'; Target='{"en":"M","zh-tw":"甲"}'; Initial='{"en":"X","zh-tw":"丙"}'; Pizazz='{"en":"P","zh-tw":"乙"}'; Boring='{"en":"M","zh-tw":"甲"}'; Ok=$true}
        @{Name='v1 other world drops zh-tw'; Variant='toggle_pizazz_v1'; Target='{"en":"M","zh-tw":"甲"}'; Initial='{"en":"X","zh-tw":"丙"}'; Pizazz='{"en":"P"}'; Boring='{"en":"M","zh-tw":"甲"}'; Ok=$false}
        @{Name='v1 executed world drops zh-tw'; Variant='toggle_pizazz_v1'; Target='{"en":"M"}'; Initial='{"en":"X","zh-tw":"丙"}'; Pizazz='{"en":"P","zh-tw":"乙"}'; Boring='{"en":"M"}'; Ok=$false}
        @{Name='v1 other language outside the en/zh-tw construction row'; Variant='toggle_pizazz_v1'; Target='{"en":"M","ru":"Б","zh-tw":"甲"}'; Initial='{"en":"X","zh-tw":"丙"}'; Pizazz='{"en":"P","ru":"П","zh-tw":"乙"}'; Boring='{"en":"M","ru":"Б","zh-tw":"甲"}'; Ok=$true}
        @{Name='v1 final zh-tw not in the construction row'; Variant='toggle_pizazz_v1'; Target='{"en":"M","zh-tw":"甲"}'; Initial='{"en":"X"}'; Pizazz='{"en":"P","zh-tw":"乙"}'; Boring='{"en":"M","zh-tw":"甲"}'; Ok=$false}
        @{Name='v1 other world drops another language'; Variant='toggle_pizazz_v1'; Target='{"en":"M","ru":"Б","zh-tw":"甲"}'; Initial='{"en":"X","zh-tw":"丙"}'; Pizazz='{"en":"P","zh-tw":"乙"}'; Boring='{"en":"M","ru":"Б","zh-tw":"甲"}'; Ok=$false}
        @{Name='v1 other language differs from the executed copy'; Variant='toggle_pizazz_v1'; Target='{"en":"M","ru":"X","zh-tw":"甲"}'; Initial='{"en":"X","zh-tw":"丙"}'; Pizazz='{"en":"P","ru":"П","zh-tw":"乙"}'; Boring='{"en":"M","ru":"Б","zh-tw":"甲"}'; Ok=$false}
        @{Name='no construction row'; Variant='toggle_pizazz_v2'; Target='{"en":"P"}'; Initial=$null; Pizazz='{"en":"P"}'; Boring='{"en":"M"}'; Ok=$false}
    ) {
        $rows = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $rows['return/mod_name'] = ConvertFrom-Json -AsHashtable $Target
        $rows['return/mod_name_pizazz'] = ConvertFrom-Json -AsHashtable $Pizazz
        $rows['return/mod_name_boring'] = ConvertFrom-Json -AsHashtable $Boring
        $construction = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        if ($Initial) { $construction['return/mod_name'] = ConvertFrom-Json -AsHashtable $Initial }
        $document = @{ settingTemplates = @('apply_colours', $Variant) }
        $call = { & $script:coverage { param($d, $r, $c) Assert-ExecutionSettingRows $d $r $c } $document $rows $construction }
        if ($Ok) { $call | Should -Not -Throw } else { $call | Should -Throw 'execution_setting_row_unproven:mod_name' }
    }

    # Scenario: Given a document with proven templates, When the host environment is built, Then the templates are bound for execution.
    # Purpose: the rewrite runs only for scanner-proven templates.
    It 'UnitT7462_host environment' {
        $environment = Get-LocalizationExecutionHostEnvironment (Read-SettingDocument (New-SettingSource)) $false
        (@($environment.settingTemplates) -join ',') | Should -BeExactly 'apply_colours,toggle_pizazz_v2'
        Get-LocalizationExecutionHostEnvironment (Read-SettingDocument (New-SettingSource -Before 'local pairs = pairs')) $false | Should -BeNullOrEmpty
    }

    # Scenario: Given raw and audit runs that differ only in the setting IDs read, When execution compares them, Then only a different set of IDs is nondeterministic.
    # Purpose: setting reads are a set; Markers may revisit a loc key while adding keys during pairs(loc), so only the read count may differ.
    It 'UnitT7464_setting read set <Name>' -ForEach @(
        @{Name='same reads'; Audit=@('a_R', 'a_R', 'b_G'); Nondeterministic=$false}
        @{Name='other count'; Audit=@('a_R', 'b_G'); Nondeterministic=$false}
        @{Name='missing ID'; Audit=@('a_R', 'a_R'); Nondeterministic=$true}
        @{Name='other ID'; Audit=@('a_R', 'a_R', 'c_G'); Nondeterministic=$true}
    ) {
        . (Join-Path $PSScriptRoot 'LocalizationExecutionFixtureSupport.ps1')
        $pin = & $script:execution { Get-LuaExecutionGameSourcePin }
        $script:runIndex = 0
        $auditReads = @($Audit)
        $engine = {
            param($Driver, $InputSha256, [byte[]] $Packet, $RunProcess)
            $script:runIndex++
            $reads = if ($script:runIndex -eq 3) { $auditReads } else { @('a_R', 'a_R', 'b_G') }
            @{ sha256 = 'same'; data = [ordered]@{
                units = [ordered]@{}; globalStrings = [ordered]@{}; constructionUnits = [ordered]@{}; constructionGlobalStrings = [ordered]@{}
                calls = @(); symbolCount = 0; loadedSideloads = @(); generatedKeyWrites = @(); settingReads = $reads
                gameSource = [ordered]@{ commit = $pin.commit; files = @() } } }
        }.GetNewClosure()
        Set-LocalizationExecutionTestContext -Engine $engine
        try {
            $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes("local mod = get_mod(`"A`")`nreturn {}"))
        } finally { Set-LocalizationExecutionTestContext -Engine $null }
        $codes = @($run.blockers | ForEach-Object { $_.code })
        if ($Nondeterministic) { $codes | Should -Contain 'execution_nondeterministic' } else { $codes | Should -Not -Contain 'execution_nondeterministic' }
    }

    # Scenario: Given apply_colours rows, When the settings row rule runs, Then every row the setting branch could rewrite must hold only plain strings.
    # Purpose: the other world rewrites exactly the same languages with a decoration of the same text, so no language can be dropped or replaced by other text.
    It 'UnitT7465_apply_colours rows <Name>' -ForEach @(
        @{Name='plain strings'; Key='return/marker_colour'; Final='{"en":"C","zh-tw":"色"}'; Construction='{"en":"C","zh-tw":"色"}'; Ok=$true}
        @{Name='setting suffix key is not rewritten'; Key='return/marker_colour_R'; Final='{"en":{"$sym":"{}"}}'; Construction='{"en":"C"}'; Ok=$true}
        @{Name='symbolic zh-tw'; Key='return/marker_colour'; Final='{"en":"C","zh-tw":{"$sym":"{}"}}'; Construction='{"en":"C","zh-tw":"色"}'; Ok=$false}
        @{Name='symbolic construction'; Key='return/marker_colour'; Final='{"en":"C"}'; Construction='{"en":{"$sym":"{}"}}'; Ok=$false}
        @{Name='construction lacks a final language'; Key='return/marker_colour'; Final='{"en":"C","zh-tw":"色"}'; Construction='{"en":"C"}'; Ok=$false}
        @{Name='other final language not in the en/zh-tw construction row'; Key='return/marker_colour'; Final='{"en":"C","ru":"Ц","zh-tw":"色"}'; Construction='{"en":"C","zh-tw":"色"}'; Ok=$true}
        @{Name='other final language symbolic'; Key='return/marker_colour'; Final='{"en":"C","ru":{"$sym":"{}"},"zh-tw":"色"}'; Construction='{"en":"C","zh-tw":"色"}'; Ok=$false}
    ) {
        $finalRows = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $finalRows[$Key] = ConvertFrom-Json -AsHashtable $Final
        $initialRows = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $initialRows[$Key] = ConvertFrom-Json -AsHashtable $Construction
        $document = @{ settingTemplates = @('apply_colours') }
        $call = { & $script:coverage { param($d, $r, $c) Assert-ExecutionSettingRows $d $r $c } $document $finalRows $initialRows }
        if ($Ok) { $call | Should -Not -Throw } else { $call | Should -Throw 'execution_setting_row_unproven:*' }
    }

    # Scenario: Given rows parsed by the execution host (ordinal generic dictionaries), When the settings row rule runs, Then language lookups work as for hashtables.
    # Purpose: the host never yields hashtables for rows; the Markers run failed with a Contains overload error on them.
    It 'UnitT7488_host dictionary rows <Variant>' -ForEach @(@{Variant='toggle_pizazz_v1'}, @{Variant='toggle_pizazz_v2'}) {
        function New-Row([hashtable] $Values) {
            $row = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            foreach ($key in $Values.Keys) { $row[$key] = $Values[$key] }
            ,$row
        }
        $rows = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $construction = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $rows['return/marker_colour'] = New-Row @{ en = 'C'; 'zh-tw' = '色' }
        $construction['return/marker_colour'] = New-Row @{ en = 'C'; 'zh-tw' = '色' }
        $rows['return/mod_name_pizazz'] = New-Row @{ en = 'P'; 'zh-tw' = '乙' }
        $rows['return/mod_name_boring'] = New-Row @{ en = 'M'; 'zh-tw' = '甲' }
        $rows['return/mod_name'] = if ($Variant -ceq 'toggle_pizazz_v1') { New-Row @{ en = 'M'; 'zh-tw' = '甲' } } else { New-Row @{ en = 'P'; 'zh-tw' = '乙' } }
        $construction['return/mod_name'] = New-Row @{ en = 'M'; 'zh-tw' = '甲' }
        $document = @{ settingTemplates = @('apply_colours', $Variant) }
        { & $script:coverage { param($d, $r, $c) Assert-ExecutionSettingRows $d $r $c } $document $rows $construction } | Should -Not -Throw
        $construction['return/marker_colour'] = New-Row @{ en = 'C' }
        { & $script:coverage { param($d, $r, $c) Assert-ExecutionSettingRows $d $r $c } $document $rows $construction } |
            Should -Throw 'execution_setting_row_unproven:marker_colour'
    }

    # Scenario: Given a toggle that copies mod_name_pizazz into mod_name, When execution rows are matched to static units, Then the mod_name unit is compared with its construction row.
    # Purpose: rule 4 keeps the static mod_name unit at its construction value; the final row is setting-derived and proven by the toggle row rule.
    It 'UnitT7474_setting-derived mod_name unit <Name>' -ForEach @(
        @{Name='construction equals static'; Templates=$true; Construction='{"en":"M","zh-tw":"甲"}'; Failure=$null}
        @{Name='templates not proven'; Templates=$false; Construction='{"en":"M","zh-tw":"甲"}'; Failure='execution_static_mismatch:return/mod_name'}
        @{Name='construction differs'; Templates=$true; Construction='{"en":"X","zh-tw":"甲"}'; Failure='execution_static_mismatch:return/mod_name'}
        @{Name='no construction row'; Templates=$true; Construction=$null; Failure='execution_static_mismatch:return/mod_name'}
    ) {
        $document = Read-SettingDocument (New-SettingSource)
        # Template-generated rows are out of scope here (game-source mode handles them).
        $document.units = @($document.units | Where-Object { -not $_.blockedReason })
        if (-not $Templates) { $document.settingTemplates = @() }
        $units = [ordered]@{
            'return/mod_name' = @{ en = 'P'; 'zh-tw' = '乙' }
            'return/mod_name_boring' = @{ en = 'M'; 'zh-tw' = '甲' }
            'return/mod_name_pizazz' = @{ en = 'P'; 'zh-tw' = '乙' }
            'return/marker_colour' = @{ en = 'Colour'; 'zh-tw' = '顏色' }
        }
        $initial = [ordered]@{}
        foreach ($key in $units.Keys) { if ($key -cne 'return/mod_name') { $initial[$key] = $units[$key] } }
        if ($Construction) { $initial['return/mod_name'] = ConvertFrom-Json -AsHashtable $Construction }
        $run = @{ output = [ordered]@{ units = $units; globalStrings = [ordered]@{}; constructionUnits = $initial
            constructionGlobalStrings = [ordered]@{}; generatedKeyWrites = @(); gameSource = @{ files = @() }; constructorDuplicates = @() } }
        $call = { & $script:coverage { param($d, $r) Get-ExecutionRows $d $r 'zh-tw' } $document $run }
        if ($Failure) { $call | Should -Throw $Failure; return }
        $rows = & $call
        $unit = @($document.units | Where-Object key -CEQ 'mod_name')[0]
        ($rows.byId[$unit.unitId] | ConvertTo-Json -Compress) | Should -BeExactly '{"en":"M","zh-tw":"甲"}'
    }
}
