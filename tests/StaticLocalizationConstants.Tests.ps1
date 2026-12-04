# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

Describe 'Static localization constant proofs' {
    BeforeAll {
        $PSDefaultParameterValues = @{ '*:SyntaxCompilerForTest' = { { 'valid' } } }
        $scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'skills/auto-update-darktide-mod/scripts'
        $scannerModule = Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force -PassThru
        Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
        function Read-StaticConstants([string] $Source) {
            Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($Source)) -SourceId 'static-constants'
        }
    }

    # Scenario: A single top-level string local is concatenated in English, Traditional Chinese and another locale.
    # Purpose: Prove all three fields without replacing their canonical source tokens.
    It 'UnitT00_ProvesLiteralLocalInEachLanguage' {
        $document = Read-StaticConstants 'local version="1.0.1"; return {k={en="Version " .. version,["zh-tw"]="版本 " .. version,["zh-cn"]="版本 " .. version}}'
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -Be 0
        $document.units[0].sourceExpression.canonical | Should -BeExactly '"Version "..version'
        $document.units[0].zhTwExpression.canonical | Should -BeExactly '"版本 "..version'
        $document.units[0].zhTwExpression.requiresPreludeReview | Should -BeTrue
    }

    # Scenario: A single top-level string table supplies multiple members in language values.
    # Purpose: Accept direct read-only member concatenations while retaining the prelude dependency.
    It 'UnitT10_ProvesLiteralTableMembers' {
        $document = Read-StaticConstants 'local colours={title="200,140,20",text="169,191,153"}; return {k={en="(" .. colours.title .. ")",["zh-tw"]="(" .. colours.text .. ")"}}'
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -Be 0
        $document.units[0].zhTwExpression.requiresPreludeReview | Should -BeTrue
    }

    # Scenario: Another named locale concatenates both a string local and a literal-table member.
    # Purpose: Keep the proven constant forms available beyond the explicitly identified target locales.
    It 'UnitT11_ProvesConstantsInAnotherNamedLocale' {
        $document = Read-StaticConstants 'local version="1"; local colours={text="red"}; return {k={en="E",fr="V"..version..colours.text}}'
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -Be 0
    }

    # Scenario: A non-target locale concatenates a proven Localize call, a literal and a proven local table member.
    # Purpose: Prove only the narrow unshadowed call form in other language fields.
    It 'UnitT20_ProvesLocalizeInOtherLocale' {
        $document = Read-StaticConstants 'local colours={text="ok"}; return {k={en="E",["zh-cn"]=Localize("loc_difficulty") .. "%s" .. colours.text}}'
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -Be 0
    }

    # Scenario: English and another non-target locale are duplicated within one localization unit.
    # Purpose: Follow Lua last-write semantics and keep all earlier fields inventoried.
    It 'UnitT30_UsesLastProvenLocaleValue' {
        $document = Read-StaticConstants 'return {k={en="first",["zh-cn"]="first",en="last",["zh-cn"]="last",["zh-tw"]="保"}}'
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -Be 0
        $document.units[0].sourceExpression.raw | Should -BeExactly '"last"'
        $document.sourceInventory.languageFieldsOutsideUnits.Count | Should -Be 0
    }

    # Scenario: A decoded escaped English key precedes the same literal English key.
    # Purpose: Resolve duplicate identity after Lua string decoding and inventory the earlier occurrence.
    It 'UnitT31_UsesLastValueForDecodedDuplicateEnglish' {
        $document = Read-StaticConstants 'return {k={["\101n"]="first",en="last",["zh-tw"]="TW"}}'
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -Be 0
        $document.units[0].sourceExpression.raw | Should -BeExactly '"last"'
        $document.sourceInventory.languageFieldsOutsideUnits.Count | Should -Be 0
    }

    # Scenario: An unrecognized locale appears twice alongside English and Traditional Chinese.
    # Purpose: Keep both Lua fields in place while preserving the unaffected translation unit.
    It 'UnitT32_AcceptsDuplicateRussianWithoutChangingTranslationUnit' {
        $document = Read-StaticConstants 'return {k={en="English",ru="first",ru="last",["zh-tw"]="TW"}}'
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -Be 0
        @($document.units).Count | Should -Be 1
        $document.units[0].sourceExpression.raw | Should -BeExactly '"English"'
        $document.units[0].zhTwExpression.raw | Should -BeExactly '"TW"'
    }

    # Scenario: Duplicate non-language fields contain independently provable literals or constants.
    # Purpose: Apply the duplicate exception to every unit key without classifying it as a locale.
    It 'UnitT33_AcceptsDuplicateArbitraryFields: <Case>' -ForEach @(
        @{Case='short metadata'; Source='return {k={en="E",id="first",id="last"}}'}
        @{Case='long metadata'; Source='return {k={en="E",metadata="first",metadata="last"}}'}
        @{Case='numeric literals'; Source='return {k={en="E",id=1,id=2}}'}
        @{Case='constant concatenation'; Source='local v="1"; return {k={en="E",id="first"..v,id="last"..v}}'}
        @{Case='decoded key'; Source='return {k={en="E",["\105d"]="first",id="last"}}'}
    ) {
        (Get-LocalizationSourceCoverage (Read-StaticConstants $Source)).blockedReasons.Count | Should -Be 0
    }

    # Scenario: A guarded global localization unit contains repeated Russian and metadata keys.
    # Purpose: Apply the same duplicate rule to global units and prove literal metadata values.
    It 'UnitT34_AcceptsArbitraryDuplicateFieldsInGlobalUnit' {
        $source = 'local mod=get_mod("M"); if not mod then return end; mod:add_global_localize_strings({k={en="E",ru="first",ru="last",id=1,id=2,metadata="first",metadata="last",["zh-tw"]="TW"}}); return {other={en="E"}}'
        $document = Read-StaticConstants $source
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -Be 0
        $unit = @($document.units | Where-Object { $_.containerPath -ceq 'global' -and $_.key -ceq 'k' })
        $unit.Count | Should -Be 1
        $unit[0].sourceExpression.raw | Should -BeExactly '"E"'
        $unit[0].zhTwExpression.raw | Should -BeExactly '"TW"'
    }

    # Scenario: English and Traditional Chinese combine existing Localize calls with a proven string local.
    # Purpose: Retain the language fields' existing Localize rules while accepting the new concatenation operand.
    It 'UnitT35_KeepsLanguageLocalizeRulesWithConstants' {
        $document = Read-StaticConstants 'local version="1"; return {k={en=Localize("loc_x!").." "..version,["zh-tw"]=Localize("loc_tw").." "..version}}'
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -Be 0
    }

    # Scenario: A guarded literal global registration contains proven constants and repeated locale fields.
    # Purpose: Apply the same field proof and last-English semantics to every recognized named localization unit.
    It 'UnitT36_ProvesConstantsAndDuplicateLocalesInGlobalUnits' {
        $source = 'local mod=get_mod("M"); if not mod then return end; local version="1"; local colours={text="red"}; mod:add_global_localize_strings({g={en="first",en="V"..version,["zh-cn"]=Localize("loc_x")..colours.text,["zh-cn"]="last",["zh-tw"]="T"..version}}); return {k={en="K"}}'
        $document = Read-StaticConstants $source
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -Be 0
        @($document.units | Where-Object { $_.containerPath -ceq 'global' -and $_.key -ceq 'g' })[0].sourceExpression.raw | Should -BeExactly '"V"..version'
    }

    # Scenario: Global registration contains a single metadata field previously outside its prelude grammar.
    # Purpose: Limit the new global exception to duplicate fields, leaving other recognition unchanged.
    It 'UnitT37_KeepsGlobalNonduplicatePreludeRestrictions: <Case>' -ForEach @(
        @{Case='long key'; Field='metadata="one"'}
        @{Case='numeric value'; Field='id=1'}
    ) {
        $source = 'local mod=get_mod("M"); if not mod then return end; mod:add_global_localize_strings({k={en="E",' + $Field + '}}); return {other={en="E"}}'
        (Get-LocalizationSourceCoverage (Read-StaticConstants $source)).blockedReasons | Should -Contain 'document_prelude_unproven'
    }

    # Scenario: Repeated English and Chinese fields in a global unit concatenate only string literals.
    # Purpose: Accept independently proven repeated values and select the final English expression.
    It 'UnitT38_AcceptsDuplicateLiteralConcatenationsInGlobalLocales' {
        $source = 'local mod=get_mod("M"); if not mod then return end; mod:add_global_localize_strings({k={en="old".."E",en="new".."E",["zh-cn"]="old".."C",["zh-cn"]="new".."C"}}); return {other={en="E"}}'
        $document = Read-StaticConstants $source
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -Be 0
        @($document.units | Where-Object { $_.containerPath -ceq 'global' -and $_.key -ceq 'k' })[0].sourceExpression.raw | Should -BeExactly '"new".."E"'
    }

    # Scenario: One occurrence violates a whole-file string or table binding proof.
    # Purpose: Reject rebinding, shadowing, dynamic construction, escaping and writes even when a valid concatenation remains.
    It 'UnitT40_RejectsUnsafeBindings: <Case>' -ForEach @(
        @{Case='reassignment'; Source='local version="1"; version="2"; return {k={en="V"..version}}'}
        @{Case='multiple assignment'; Source='local version="1"; x,version=1,"2"; return {k={en="V"..version}}'}
        @{Case='nested local'; Source='local version="1"; local function f() local version="2" end; return {k={en="V"..version}}'}
        @{Case='parameter shadow'; Source='local version="1"; local function f(version) end; return {k={en="V"..version}}'}
        @{Case='loop shadow'; Source='local version="1"; for version=1,2 do end; return {k={en="V"..version}}'}
        @{Case='nested declaration'; Source='local function f() local version="1" end; return {k={en="V"..version}}'}
        @{Case='use before declaration'; Source='local x="V"..version; local version="1"; return {k={en="V"..version}}'}
        @{Case='numeric local'; Source='local version=1; return {k={en="V"..version}}'}
        @{Case='call local'; Source='local version=f(); return {k={en="V"..version}}'}
        @{Case='concatenated local'; Source='local version="1".."2"; return {k={en="V"..version}}'}
        @{Case='multi local'; Source='local version,other="1","2"; return {k={en="V"..version}}'}
        @{Case='unconcatenated local'; Source='local version="1"; return {k={en=version}}'}
        @{Case='nonstring member'; Source='local colours={text=1}; return {k={en="x"..colours.text}}'}
        @{Case='computed member'; Source='local colours={["text"]="x"}; return {k={en="x"..colours.text}}'}
        @{Case='nested member'; Source='local colours={text={a="x"}}; return {k={en="x"..colours.text}}'}
        @{Case='duplicate member'; Source='local colours={text="x",text="y"}; return {k={en="x"..colours.text}}'}
        @{Case='positional member'; Source='local colours={"x",text="y"}; return {k={en="x"..colours.text}}'}
        @{Case='missing member'; Source='local colours={text="x"}; return {k={en="x"..colours.missing}}'}
        @{Case='bracket read'; Source='local colours={text="x"}; return {k={en="x"..colours.text,["zh-cn"]="x"..colours["text"]}}'}
        @{Case='passed table'; Source='local colours={text="x"}; return {k={en="x"..colours.text,metadata=f(colours)}}'}
        @{Case='member assignment'; Source='local colours={text="x"}; colours.text="y"; return {k={en="x"..colours.text}}'}
        @{Case='setmetatable'; Source='local colours={text="x"}; setmetatable(colours,{}); return {k={en="x"..colours.text}}'}
        @{Case='rawset'; Source='local colours={text="x"}; rawset(colours,"text","y"); return {k={en="x"..colours.text}}'}
        @{Case='table alias'; Source='local colours={text="x"}; local c=colours; return {k={en="x"..colours.text}}'}
        @{Case='other operand call'; Source='local colours={text="x"}; return {k={en="x"..colours.text, ["zh-cn"]=f()..colours.text}}'}
    ) {
        $document = Read-StaticConstants $Source
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -BeGreaterThan 0
        @($document.sourceInventory.unprovenFields | Where-Object key -CEQ 'en').Count | Should -BeGreaterThan 0
    }

    # Scenario: Other locale expressions contain an unsafe Localize call or unrelated dynamic operand.
    # Purpose: Do not use the new grammar to approve shadowed, malformed or dynamic values.
    It 'UnitT50_RejectsUnsafeOtherLocaleCalls: <Case>' -ForEach @(
        @{Case='shadowed'; Source='local Localize=f; return {k={en="E",["zh-cn"]=Localize("loc_x").."%s"}}'}
        @{Case='bad key'; Source='return {k={en="E",["zh-cn"]=Localize("wrong").."%s"}}'}
        @{Case='invalid key characters'; Source='return {k={en="E",["zh-cn"]=Localize("loc_x!").."%s"}}'}
        @{Case='extra parameter'; Source='return {k={en="E",["zh-cn"]=Localize("loc_x", "extra").."%s"}}'}
        @{Case='dynamic operand'; Source='return {k={en="E",["zh-cn"]=Localize("loc_x")..f()}}'}
        @{Case='two Localize operands'; Source='return {k={en="E",["zh-cn"]=Localize("loc_x")..Localize("loc_y")}}'}
        @{Case='metadata'; Source='return {k={en="E",metadata=Localize("loc_x").."%s"}}'}
        @{Case='ambiguous short metadata'; Source='return {k={en="E",id=Localize("loc_x").."%s"}}'}
    ) {
        (Get-LocalizationSourceCoverage (Read-StaticConstants $Source)).blockedReasons.Count | Should -BeGreaterThan 0
    }

    # Scenario: A target or entry key collides, or one repeated field has an unproven expression.
    # Purpose: Preserve collision guards outside unit metadata and independently prove every repeated value.
    It 'UnitT60_RejectsUnsafeDuplicates: <Case>' -ForEach @(
        @{Case='zh-tw'; Source='return {k={en="E",["zh-tw"]="一",["zh-tw"]="二"}}'}
        @{Case='decoded zh-tw'; Source='return {k={en="E",["zh-tw"]="one",["zh-\116w"]="two"}}'}
        @{Case='different entries'; Source='return {k={en="one"},k={en="two"}}'}
        @{Case='duplicate nonlocale parent'; Source='return {group={en="E"},group={en="F"}}'}
        @{Case='duplicate global entry'; Source='local mod=get_mod("M"); if not mod then return end; mod:add_global_localize_strings({k={en="one"},k={en="two"}}); return {other={en="E"}}'}
        @{Case='nested non-unit'; Source='return {k={en="E",metadata={id="one",id="two"}}}'}
        @{Case='unproven first en'; Source='return {k={en=unknown,en="last"}}'}
        @{Case='unproven first locale'; Source='return {k={en="E",["zh-cn"]=unknown,["zh-cn"]="last"}}'}
        @{Case='numeric first locale'; Source='return {k={en="E",["zh-cn"]=1,["zh-cn"]="last"}}'}
        @{Case='unproven first Russian'; Source='return {k={en="E",ru=unknown,ru="last"}}'}
        @{Case='unproven last Russian'; Source='return {k={en="E",ru="first",ru=unknown}}'}
        @{Case='unproven first metadata'; Source='return {k={en="E",id=unknown,id="last"}}'}
        @{Case='unproven last metadata'; Source='return {k={en="E",id="first",id=unknown}}'}
        @{Case='Russian Localize concatenation'; Source='return {k={en="E",ru=Localize("loc_x").."s",ru="last"}}'}
        @{Case='metadata Localize concatenation'; Source='return {k={en="E",id=Localize("loc_x").."s",id="last"}}'}
        @{Case='global Russian Localize concatenation'; Source='local mod=get_mod("M"); if not mod then return end; mod:add_global_localize_strings({k={en="E",ru=Localize("loc_x").."s",ru="last"}}); return {other={en="E"}}'}
        @{Case='global metadata Localize concatenation'; Source='local mod=get_mod("M"); if not mod then return end; mod:add_global_localize_strings({k={en="E",id=Localize("loc_x").."s",id="last"}}); return {other={en="E"}}'}
    ) {
        (Get-LocalizationSourceCoverage (Read-StaticConstants $Source)).blockedReasons.Count | Should -BeGreaterThan 0
    }

    # Scenario: Either occurrence of a repeated non-target field contains an unknown value.
    # Purpose: Identify the unproven value itself as the blocker instead of the duplicate key.
    It 'UnitT61_ReportsUnprovenDuplicateValues: <Case>' -ForEach @(
        @{Case='Russian first'; Key='ru'; Source='return {k={en="E",ru=unknown,ru="last"}}'}
        @{Case='Russian last'; Key='ru'; Source='return {k={en="E",ru="first",ru=unknown}}'}
        @{Case='metadata first'; Key='id'; Source='return {k={en="E",id=unknown,id="last"}}'}
        @{Case='metadata last'; Key='id'; Source='return {k={en="E",id="first",id=unknown}}'}
    ) {
        $document = Read-StaticConstants $Source
        @($document.sourceInventory.unprovenFields | Where-Object { $_.key -ceq $Key -and $_.reason -ceq 'unproven_source_field' }).Count | Should -Be 1
        @($document.sourceInventory.unprovenFields | Where-Object { $_.key -ceq $Key -and $_.reason -ceq 'duplicate_static_key' }).Count | Should -Be 0
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -BeGreaterThan 0
    }

    # Scenario: Traditional Chinese repeats in one unit or the same entry is declared twice.
    # Purpose: Retain the specific decoded-key collision evidence for both protected boundaries.
    It 'UnitT62_ReportsProtectedDuplicateKeys: <Case>' -ForEach @(
        @{Case='Traditional Chinese'; Key='zh-tw'; Source='return {k={en="E",["zh-tw"]="one",["zh-\116w"]="two"}}'}
        @{Case='entries'; Key='k'; Source='return {k={en="one"},["\107"]={en="two"}}'}
    ) {
        $document = Read-StaticConstants $Source
        @($document.sourceInventory.unprovenFields | Where-Object { $_.key -ceq $Key -and $_.reason -ceq 'duplicate_static_key' }).Count | Should -Be 1
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -BeGreaterThan 0
    }

    # Scenario: Repeated child keys in returned or globally registered units include a table in any occurrence.
    # Purpose: Report the identity collision before overwritten child translations can be treated as safe.
    It 'UnitT63_ReportsDuplicateNestedTableKeys: <Case>' -ForEach @(
        foreach ($placement in @('return', 'global')) {
            foreach ($example in @(
                @{ Name='two child tables'; Fields='child={en="First",["zh-tw"]="一"},child={en="Second",["zh-tw"]="二"}' }
                @{ Name='table then scalar'; Fields='child={en="First",["zh-tw"]="一"},child="scalar"' }
                @{ Name='scalar then table'; Fields='child="scalar",child={en="Second",["zh-tw"]="二"}' }
                @{ Name='table between scalars'; Fields='child="first",child={en="Middle",["zh-tw"]="中"},child="last"' }
                @{ Name='table before two scalars'; Fields='child={en="First",["zh-tw"]="一"},child="middle",child="last"' }
                @{ Name='decoded child key'; Fields='["\099hild"]={en="First",["zh-tw"]="一"},child="scalar"' }
                @{ Name='nonlocalization table'; Fields='child={id=1},child="scalar"' }
                @{ Name='deeper duplicate child'; Key='grandchild'; Fields='child={en="Q",grandchild={en="First",["zh-tw"]="一"},grandchild="scalar"}' }
                @{ Name='repeated locale field'; Key='fr'; Fields='fr={en="First",["zh-tw"]="一"},fr="scalar"' }
                @{ Name='English overwritten by table'; Key='en'; Fields='en={en="Second",["zh-tw"]="二"}' }
            )) {
                $unit = 'parent={en="P",' + $example.Fields + '}'
                $source = if ($placement -ceq 'return') { 'return {' + $unit + '}' } else {
                    'local mod=get_mod("M"); if not mod then return end; mod:add_global_localize_strings({' + $unit + '}); return {other={en="E"}}'
                }
                $key = if ($example.ContainsKey('Key')) { $example.Key } else { 'child' }
                @{ Case=$placement + ' / ' + $example.Name; Placement=$placement; Source=$source; Key=$key }
            }
        }
    ) {
        $document = Read-StaticConstants $Source
        @($document.sourceInventory.unprovenFields | Where-Object { $_.key -ceq $Key -and $_.reason -ceq 'duplicate_static_key' }).Count | Should -BeGreaterThan 0
        @((Get-LocalizationSourceCoverage $document).blockedReasons | Where-Object { $_ -like "unproven_source_fields: *$Key (duplicate_static_key)*" }).Count | Should -BeGreaterThan 0
        if ($Placement -ceq 'global') {
            $document.documentBlockedReasons | Should -Contain 'document_prelude_unproven'
            $document.unlocatedGlobalRegistration | Should -BeTrue
            @($document.units | Where-Object { $_.containerPath -ceq 'global' }).Count | Should -Be 0
        }
    }

    # Scenario: A unit field is repeated with table and scalar values in either order, or with scalars only.
    # Purpose: Make the recursive source proof reject every repeated table value while retaining scalar duplicates.
    It 'UnitT64_ProvesOnlyScalarDuplicateFields: <Case>' -ForEach @(
        @{Case='table then table'; Fields='child={en="First"},child={en="Second"}'; Expected=$false}
        @{Case='table then scalar'; Fields='child={en="First"},child="last"'; Expected=$false}
        @{Case='scalar then table'; Fields='child="first",child={en="Last"}'; Expected=$false}
        @{Case='table between scalars'; Fields='child="first",child={en="Middle"},child="last"'; Expected=$false}
        @{Case='scalar duplicates'; Fields='child="first",child="last"'; Expected=$true}
    ) {
        $actual = & $scannerModule {
            param($Fields)
            $tokens = @(Get-LuaTokens ('{en="P",' + $Fields + '}'))
            Test-ProvenLuaSourceFieldValue $tokens 0 ($tokens.Count - 1) $null -LanguageFieldsInventoried
        } $Fields
        $actual | Should -BeExactly $Expected
    }

    # Scenario: A globally registered language table repeats a key with either table or scalar values.
    # Purpose: Keep its prelude proof consistent with the recursive source proof for every occurrence.
    It 'UnitT65_ProvesOnlyScalarDuplicateGlobalFields: <Case>' -ForEach @(
        @{Case='table then table'; Fields='child={en="First"},child={en="Second"}'; Expected=$false}
        @{Case='table then scalar'; Fields='child={en="First"},child="last"'; Expected=$false}
        @{Case='scalar then table'; Fields='child="first",child={en="Last"}'; Expected=$false}
        @{Case='table between scalars'; Fields='child="first",child={en="Middle"},child="last"'; Expected=$false}
        @{Case='scalar duplicates'; Fields='child="first",child="last"'; Expected=$true}
    ) {
        $actual = & $scannerModule {
            param($Fields)
            $tokens = @(Get-LuaTokens ('{en="P",' + $Fields + '}'))
            Test-LuaLiteralLanguageTable $tokens 0 ($tokens.Count - 1) -AllLocales
        } $Fields
        $actual | Should -BeExactly $Expected
    }

    # Scenario: OUTPUT overwrites an existing translated child with a scalar after coverage was recorded.
    # Purpose: Require the output coverage check to reject the collision before existing zh-tw can be lost.
    It 'UnitT66_RejectsDuplicateChildAtOutputCoverageCheck' {
        $original = Read-StaticConstants 'return {parent={en="P",child={en="First",["zh-tw"]="一"}}}'
        $output = Read-StaticConstants 'return {parent={en="P",child={en="First",["zh-tw"]="一"},child="scalar"}}'
        $recorded = Get-LocalizationSourceCoverage $original
        { Assert-LocalizationSourceCoverage $recorded $output 'OUTPUT' } | Should -Throw '*duplicate_static_key*'
    }

    # Scenario: A guarded global registration has a malformed unit and the compiler rejects or cannot verify it.
    # Purpose: Return structured syntax and prelude blockers without locating or scanning the unproven unit.
    It 'UnitT67_BlocksMalformedGlobalRegistrationWithoutThrowing: <Case>' -ForEach @(
        @{Case='missing comma'; Fields='en="Hello" ["zh-tw"]="你好"'; Verdict='syntax_invalid'}
        @{Case='missing value'; Fields='en='; Verdict='syntax_invalid'}
        @{Case='unclosed bracket'; Fields='en="Hello",["zh-tw"="你好"'; Verdict='syntax_invalid'}
        @{Case='compiler unavailable'; Fields='en='; Verdict='syntax_unverified_luajit_unavailable'}
    ) {
        $source = 'local mod=get_mod("M"); if not mod then return end; mod:add_global_localize_strings({k={' + $Fields + '}}); return {other={en="E"}}'
        $compiler = { $Verdict }.GetNewClosure()
        $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -SourceId 'invalid-global' -SyntaxCompilerForTest $compiler
        $document.documentBlockedReasons | Should -Contain $Verdict
        $document.documentBlockedReasons | Should -Contain 'document_prelude_unproven'
        $document.unlocatedGlobalRegistration | Should -BeTrue
        @($document.units | Where-Object { $_.containerPath -ceq 'global' }).Count | Should -Be 0
        $coverage = Get-LocalizationSourceCoverage $document
        $coverage.blockedReasons | Should -Contain $Verdict
        $coverage.blockedReasons | Should -Contain 'document_prelude_unproven'
        $coverage.keyPathsProven | Should -BeFalse
    }

    # Scenario: A proven value changes in the prelude while both localization expressions retain their raw tokens.
    # Purpose: Preserve the existing opaque prelude comparison and controlled-execution trigger.
    It 'UnitT70_KeepsChangedConstantPreludeBlocked' {
        $old = Read-StaticConstants 'local version="1.0.1"; return {k={en="Version "..version,["zh-tw"]="版本 "..version}}'
        $new = Read-StaticConstants 'local version="1.0.2"; return {k={en="Version "..version,["zh-tw"]="版本 "..version}}'
        $coverage = Get-LocalizationSourceCoverage -Document $new -PreviousDocument $old
        $coverage.blockedReasons | Should -Contain 'opaque_expression_prelude_changed: k'
    }

    # Scenario: Only a non-target locale refers to a constant whose OLD and NEW literal values differ.
    # Purpose: Do not silently bypass the existing prelude-change review when that locale is newly provable.
    It 'UnitT75_ReviewsChangedConstantUsedOnlyByAnotherLocale' {
        $old = Read-StaticConstants 'local version="1"; return {k={en="E",["zh-tw"]="T",["zh-cn"]="C"..version}}'
        $new = Read-StaticConstants 'local version="2"; return {k={en="E",["zh-tw"]="T",["zh-cn"]="C"..version}}'
        $coverage = Get-LocalizationSourceCoverage -Document $new -PreviousDocument $old
        $coverage.blockedReasons | Should -Contain 'opaque_expression_prelude_changed: k'
    }

    # Scenario: An overwritten English value uses a constant whose OLD and NEW literal values differ.
    # Purpose: Keep the prelude review even when the last English expression is a literal.
    It 'UnitT76_ReviewsChangedConstantUsedByOverwrittenEnglish' {
        $old = Read-StaticConstants 'local version="1"; return {k={en="V"..version,en="E",["zh-tw"]="T"}}'
        $new = Read-StaticConstants 'local version="2"; return {k={en="V"..version,en="E",["zh-tw"]="T"}}'
        (Get-LocalizationSourceCoverage -Document $new -PreviousDocument $old).blockedReasons | Should -Contain 'opaque_expression_prelude_changed: k'
    }

    # Scenario: OUTPUT changes a Traditional Chinese constant concatenation while English is unchanged.
    # Purpose: Survival must reject loss of the previously verified canonical translation.
    It 'UnitT80_RejectsChangedConstantTranslationAtSurvivalCheck' {
        $old = Read-StaticConstants 'local version="1"; return {k={en="V"..version,["zh-tw"]="保"..version}}'
        $output = Read-StaticConstants 'local version="1"; return {k={en="V"..version,["zh-tw"]="改"..version}}'
        $coverage = Get-LocalizationSourceCoverage $old
        { Assert-LocalizationZhTwSurvival $old.units $old.units $output.units -NewCoverage $coverage } |
            Should -Throw '*OLD zh-tw survival failed: k*'
    }
}
