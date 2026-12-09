# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Duplicate constructor keys (Markers font_type_tooltip, Investigation, pulse_when_stalled_tooltip)' {
    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationWorksetContract.psm1') -Force
        Import-Module (Join-Path $scripts 'LuaLocalizationExecution.psm1') -Force
        . (Join-Path $PSScriptRoot 'LocalizationExecutionFixtureSupport.ps1')
        $script:pin = & (Get-Module LuaLocalizationExecution) { Get-LuaExecutionGameSourcePin }

        function Read-DuplicateDocument([string] $Source) {
            Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($Source)) -SourceId 'dup'
        }
        function New-DuplicateSource([string] $First = '{ en = "A1", ["zh-tw"] = "甲1" }', [string] $Second = '{ en = "A2", ["zh-tw"] = "甲2" }',
            [string] $SecondKey = 'a', [string] $Tail = '') {
            "return {`n`ta = $First,`n`tb = { en = `"B`", [`"zh-tw`"] = `"乙`" },`n`t$SecondKey = $Second,`n$Tail}`n"
        }
        # Emulates the driver for these fixtures: a later constructor table
        # replaces the earlier one and the audit run reports the duplicate. It
        # is a closure so it also runs inside the workset scripts.
        $state = @{ override = $null; emulations = @{}; pin = $script:pin }
        $script:state = $state
        $emulate = {
            param([string] $Text)
            $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($Text)) -SourceId 'dup' -SyntaxCompilerForTest { 'valid' }
            $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
            $units = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            $construction = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            $duplicates = [Collections.Generic.List[string]]::new()
            foreach ($unit in @($document.units | Sort-Object { [long]$_.tableOpenByte })) {
                $table = [Text.Encoding]::UTF8.GetString($bytes, [int]$unit.tableOpenByte, [int]$unit.tableCloseByte - [int]$unit.tableOpenByte + 1)
                $found = @{}
                foreach ($match in [regex]::Matches($table, '(?:([A-Za-z_]+)|\["([^"]+)"\])\s*=\s*"([^"]*)"')) {
                    $language = if ($match.Groups[1].Success) { $match.Groups[1].Value } else { $match.Groups[2].Value }
                    $found[$language] = $match.Groups[3].Value
                }
                $row = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
                foreach ($language in @($found.Keys | Sort-Object -CaseSensitive)) { $row[$language] = $found[$language] }
                $initial = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
                foreach ($language in @('en', 'zh-tw')) { if ($row.ContainsKey($language)) { $initial[$language] = $row[$language] } }
                $key = 'return/' + $unit.key
                if ($units.ContainsKey($key) -and -not $duplicates.Contains($key)) { $duplicates.Add($key) }
                $units[$key] = $row; $construction[$key] = $initial
            }
            if ($null -ne $state.override) { & $state.override $units $construction $duplicates }
            @{ units = $units; construction = $construction; duplicates = @($duplicates) }
        }.GetNewClosure()
        $script:emulate = $emulate
        $script:duplicateEngine = {
            param([string] $Driver, [string] $InputSha256, [byte[]] $Packet, [scriptblock] $RunProcess)
            $lines = [Text.Encoding]::ASCII.GetString($Packet).Split("`n")
            if (-not $state.emulations.ContainsKey($InputSha256)) {
                if ($lines[0].Trim() -cne 'raw') { throw 'The duplicate-key emulator expects the raw run first.' }
                $state.emulations[$InputSha256] = & $emulate ([Text.Encoding]::UTF8.GetString([Convert]::FromHexString($lines[2].Trim())))
            }
            $emulation = $state.emulations[$InputSha256]
            $data = [ordered]@{
                units = $emulation.units; globalStrings = [ordered]@{}; constructionUnits = $emulation.construction; constructionGlobalStrings = [ordered]@{}
                calls = @(); symbolCount = 0; loadedSideloads = @(); generatedKeyWrites = @(); settingReads = @()
                constructorDuplicates = if ($lines[0].Trim() -ceq 'audit') { @($emulation.duplicates) } else { @() }
                gameSource = [ordered]@{ commit = $state.pin.commit; files = @() }
            }
            @{ sha256 = $InputSha256; data = $data }
        }.GetNewClosure()
        function Get-DuplicateEmulation([string] $Text) { & $script:emulate $Text }
        function Invoke-DuplicateRows([string] $Source, [string[]] $Reported = @('return/a'), [scriptblock] $Edit) {
            $document = Read-DuplicateDocument $Source
            if ($Edit) { & $Edit $document }
            $emulation = Get-DuplicateEmulation $Source
            $run = @{ output = [ordered]@{ units = $emulation.units; globalStrings = [ordered]@{}; constructionUnits = $emulation.construction
                constructionGlobalStrings = [ordered]@{}; generatedKeyWrites = @(); constructorDuplicates = @($Reported)
                gameSource = [ordered]@{ commit = $script:pin.commit; files = @() } } }
            $rows = & (Get-Module LocalizationCoverage) { param($d, $r) Get-ExecutionRows $d $r $null } $document $run
            @{ document = $document; rows = $rows }
        }
        function New-DuplicateFixture([string] $OldSource, [string] $NewSource) {
            . "$PSScriptRoot/TestSupport.ps1"
            $repo = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-TestTranslationRepositoryTemplate -RepositoryRoot $repo
            $mod = Join-Path $repo 'mods/Spec'
            $stage = Join-Path $repo 'staging/localization-workset-input/Spec'
            $review = Join-Path $repo 'review-artifacts'
            $null = New-Item -Force -ItemType Directory -Path $mod,$stage,$review
            [IO.File]::WriteAllText("$mod/Spec_localization.lua", $OldSource)
            [IO.File]::WriteAllText("$stage/Spec_localization.lua", $NewSource)
            git -C $repo add mods
            git -C $repo commit --quiet -m base
            @{ RepositoryRoot=$repo; BaseOid=(git -C $repo rev-parse HEAD); ModRelativePath='mods/Spec'; StagingModPath=$stage; OutputPath="$review/localization-workset.json" }
        }
        function Invoke-DuplicateWorkset([string] $OldSource, [string] $NewSource) {
            $fixture = New-DuplicateFixture $OldSource $NewSource
            $runtime = @{ SyntaxCompilerForTest = { 'valid' } }
            $created = & "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru
            @{ fixture = $fixture; runtime = $runtime; created = $created }
        }
        function Invoke-DuplicateApplyAndReceipt($Context) {
            $fixture = $Context.fixture; $runtime = $Context.runtime
            $merged = Join-Path $fixture.StagingModPath 'Spec_localization.lua'
            $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
            Copy-Item -LiteralPath $merged -Destination $raw
            $applied = & "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru
            $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
                ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
            @{ applied = $applied; receipt = $receipt; merged = $merged; raw = $raw }
        }
    }
    BeforeEach {
        $script:state.override = $null
        $script:state.emulations.Clear()
        Set-LocalizationExecutionTestContext -Engine $script:duplicateEngine -Pin $null
    }
    AfterAll { Set-LocalizationExecutionTestContext -Engine $null -Pin $null }

    # Scenario: Given a duplicate constructor key, When scanned, Then the document records each occurrence's key form and value table, and the gap keeps its shape.
    # Purpose: the host needs the static occurrences of the one constructor to prove the duplicate.
    It 'UnitT7466_scanner evidence <Name>' -ForEach @(
        @{Name='identifier and string keys'; Second='{ en = "A2" }'; SecondKey='["a"]'; Constant='True,True'; Table=$true}
        @{Name='computed key'; Second='{ en = "A2" }'; SecondKey='[("a")]'; Constant=$null; Table=$true}
        @{Name='value not a single table'; Second='{ en = "A2" } or nil'; SecondKey='a'; Constant='True,True'; Table=$false}
    ) {
        $document = Read-DuplicateDocument (New-DuplicateSource -Second $Second -SecondKey $SecondKey)
        if ($null -eq $Constant) {
            @($document['duplicateKeyEvidence'] | Where-Object { $_ }).Count | Should -Be 0
            return
        }
        $evidence = @($document.duplicateKeyEvidence)
        $evidence.Count | Should -Be 1
        $evidence[0].containerPath | Should -BeExactly '$'
        $evidence[0].key | Should -BeExactly 'a'
        (@($evidence[0].occurrences | ForEach-Object { [string]$_.constantKey }) -join ',') | Should -BeExactly $Constant
        $units = @($document.units | Where-Object key -CEQ 'a' | Sort-Object { [int]$_.occurrence })
        $evidence[0].occurrences[0].tableOpenByte | Should -Be $units[0].tableOpenByte
        if ($Table) { $evidence[0].occurrences[1].tableOpenByte | Should -Be $units[1].tableOpenByte }
        else { $evidence[0].occurrences[1].tableOpenByte | Should -BeNullOrEmpty }
        @($document.sourceInventory.unprovenFields | Where-Object { $_.Contains('duplicateOccurrences') }).Count | Should -Be 0
        @($document.sourceInventory.unprovenFields | Where-Object reason -CEQ 'duplicate_static_key').Count | Should -Be 1
    }

    # Scenario: Given a proven duplicate and its observed row, When the host maps execution rows, Then the occurrence equal to the observed row is the one unit.
    # Purpose: the effective English is the pinned LuaJIT's observed value and must equal one static occurrence exactly.
    It 'UnitT7467_execution rows positive <Name>' -ForEach @(
        @{Name='differing occurrences'; First='{ en = "A1", ["zh-tw"] = "甲1" }'; Second='{ en = "A2", ["zh-tw"] = "甲2" }'; Effective='dup :: $ :: a :: 2'}
        @{Name='equal English, later adds a language'; First='{ en = "A", ["zh-tw"] = "甲" }'; Second='{ en = "A", fr = "F", ["zh-tw"] = "甲" }'; Effective='dup :: $ :: a :: 2'}
        @{Name='identical occurrences'; First='{ en = "A", ["zh-tw"] = "甲" }'; Second='{ en = "A", ["zh-tw"] = "甲" }'; Effective='dup :: $ :: a :: 2'}
    ) {
        $result = Invoke-DuplicateRows (New-DuplicateSource -First $First -Second $Second)
        $groups = @($result.rows.duplicateGroups)
        $groups.Count | Should -Be 1
        $groups[0].rowKey | Should -BeExactly 'return/a'
        $groups[0].effectiveUnitId | Should -BeExactly $Effective
        (@($groups[0].unitIds) -join '|') | Should -BeExactly 'dup :: $ :: a :: 1|dup :: $ :: a :: 2'
        $result.rows.byId.ContainsKey($Effective) | Should -BeTrue
        $result.rows.byId.ContainsKey('dup :: $ :: a :: 1') | Should -BeFalse
    }

    # Scenario: Given exactly one failed condition, When the host maps execution rows, Then it fails closed.
    # Purpose: unreported, unproven, unmatched, slotless, non-constant or cross-table duplicates never become one unit.
    It 'UnitT7467_execution rows negative <Name>' -ForEach @(
        @{Name='driver did not report it'; Reported=@(); Error='execution_static_mismatch:return/a'}
        @{Name='driver did not report identical occurrences'; Reported=@(); Second='{ en = "A1", ["zh-tw"] = "甲1" }'; Error='execution_key_collision:return/a'}
        @{Name='driver reports an unproven path'; Reported=@('return/a', 'return/b'); Error='execution_key_collision:return/b'}
        @{Name='observed value matches no occurrence'; Override={ param($u, $c, $d) $u['return/a'].en = 'A3'; $c['return/a'].en = 'A3' }; Error='execution_static_mismatch:return/a'}
        @{Name='occurrence lacks a zh-tw slot'; Second='{ en = "A2" }'; Error='execution_key_collision:return/a'}
        @{Name='non-constant key'; Edit={ param($d) $d.duplicateKeyEvidence[0].occurrences[1].constantKey = $false }; Error='execution_key_collision:return/a'}
        @{Name='occurrence in another table'; Edit={ param($d) $d.duplicateKeyEvidence[0].occurrences[1].tableOpenByte = 1 }; Error='execution_key_collision:return/a'}
        @{Name='single occurrence evidence'; Edit={ param($d) $d.duplicateKeyEvidence[0].occurrences = @($d.duplicateKeyEvidence[0].occurrences[0]) }; Error='execution_key_collision:return/a'}
        @{Name='single occurrence and unit'; Edit={ param($d)
            $d.duplicateKeyEvidence[0].occurrences = @($d.duplicateKeyEvidence[0].occurrences[1])
            $d.units = @($d.units | Where-Object { -not ($_.key -ceq 'a' -and [int]$_.occurrence -eq 1) }) }; Error='execution_key_collision:return/a'}
        @{Name='more units than occurrences'; Edit={ param($d)
            $extra = [ordered]@{}; $first = @($d.units | Where-Object key -CEQ 'a')[0]
            foreach ($field in $first.Keys) { $extra[$field] = $first[$field] }
            $extra.occurrence = 3; $extra.unitId = 'dup :: $ :: a :: 3'
            $d.units = @($d.units) + $extra }; Error='execution_key_collision:return/a'}
        @{Name='blocked occurrence'; Edit={ param($d) ($d.units | Where-Object key -CEQ 'a' | Select-Object -First 1).blockedReason = 'x' }; Error='execution_key_collision:return/a'}
    ) {
        $script:state.override = $Override
        $arguments = @{ Source = (New-DuplicateSource -Second $(if ($Second) { $Second } else { '{ en = "A2", ["zh-tw"] = "甲2" }' })) }
        if ($null -ne $Reported) { $arguments.Reported = @($Reported) }
        if ($Edit) { $arguments.Edit = $Edit }
        { Invoke-DuplicateRows @arguments } | Should -Throw $Error
    }

    # Scenario: Given OLD and NEW with a proven duplicate, When execution proof is set, Then each side keeps one unit with every zh-tw slot and only the duplicate gap is resolved.
    # Purpose: the OLD zh-TW of the unit is the observed effective one; other unproven fields stay blocked.
    It 'UnitT7468_execution pair <Name>' -ForEach @(
        @{Name='only the duplicate gap'; Tail=''; Blocked=$false}
        @{Name='another gap remains'; Tail="`tc = { en = `"C`", [`"zh-tw`"] = `"丙`", [1] = `"x`" },`n"; Blocked=$true}
    ) {
        $oldSource = New-DuplicateSource -First '{ en = "A1", ["zh-tw"] = "舊1" }' -Second '{ en = "A2", ["zh-tw"] = "舊2" }' -Tail $Tail
        $newSource = New-DuplicateSource -First '{ en = "A1", ["zh-tw"] = "新1" }' -Second '{ en = "A2", ["zh-tw"] = "新2" }' -Tail $Tail
        $old = Read-DuplicateDocument $oldSource; $new = Read-DuplicateDocument $newSource
        Set-LocalizationExecutionPair $old $new ([Text.Encoding]::UTF8.GetBytes($oldSource)) ([Text.Encoding]::UTF8.GetBytes($newSource)) $null
        foreach ($document in @($old, $new)) {
            @($document.units | Where-Object key -CEQ 'a').Count | Should -Be 1
            $unit = @($document.units | Where-Object key -CEQ 'a')[0]
            $unit.unitId | Should -BeExactly 'dup :: $ :: a :: 2'
            @($unit.duplicateOccurrences).Count | Should -Be 2
            $document.executionProof.duplicateGroups[0].effectiveUnitId | Should -BeExactly 'dup :: $ :: a :: 2'
        }
        @($old.units | Where-Object key -CEQ 'a')[0].zhTwExpression.raw | Should -BeExactly '"舊2"'
        $coverage = Get-LocalizationSourceCoverage $new $null $old
        @($coverage.executionResolvedDuplicateFields).Count | Should -Be 1
        $duplicateReasons = @($coverage.blockedReasons | Where-Object { $_ -like '*duplicate_static_key*' })
        $duplicateReasons.Count | Should -Be 0
        (@($coverage.blockedReasons).Count -gt 0) | Should -Be $Blocked
    }

    # Scenario: Given OUTPUT occurrences, When the duplicate is merged for survival, Then every occurrence must carry the identical zh-tw.
    # Purpose: the receipt rejects output in which any occurrence of the duplicated key holds other zh-tw text.
    It 'UnitT7469_output zh-tw uniformity <Name>' -ForEach @(
        @{Name='identical'; Second='{ en = "A2", ["zh-tw"] = "甲1" }'; Ok=$true}
        @{Name='differs'; Second='{ en = "A2", ["zh-tw"] = "甲2" }'; Ok=$false}
    ) {
        $result = Invoke-DuplicateRows (New-DuplicateSource -Second $Second)
        $call = { & (Get-Module LocalizationCoverage) { param($d, $g) Merge-ExecutionDuplicateUnits $d $g -RequireUniformZhTw } $result.document @($result.rows.duplicateGroups) }
        if ($Ok) { $call | Should -Not -Throw } else { $call | Should -Throw 'execution_survival_failed:duplicate_zh_tw_differs:a' }
    }

    # Scenario: Given a run whose duplicate report is empty or null and a document without duplicates, When rows are built, Then nothing is reported.
    # Purpose: an absent report never becomes an empty reported path (execution_key_collision:).
    It 'UnitT7473_empty duplicate report <Name>' -ForEach @(@{Name='null'; Value=$null}, @{Name='empty'; Value=@()}) {
        InModuleScope LocalizationCoverage -Parameters @{ Value = $Value } {
            param($Value)
            $groups = Get-ExecutionDuplicateGroups ([ordered]@{ units = @() }) @{ output = [ordered]@{ constructorDuplicates = $Value } }
            $groups.Count | Should -Be 0
        }
    }

    # Scenario: Given a duplicate unit whose action would remove or insert its zh-tw, When the apply plan is built, Then it is rejected.
    # Purpose: write-back never adds or removes a language field of any occurrence.
    It 'UnitT7472_apply plan language-field guard <Name>' -ForEach @(
        @{Name='restore without OLD zh-tw removes it'; Slot=$true; Ok=$false}
        @{Name='restore with no NEW slot inserts it'; Slot=$false; Ok=$false}
    ) {
        $source = New-DuplicateSource
        $result = Invoke-DuplicateRows $source
        & (Get-Module LocalizationCoverage) { param($d, $g) Merge-ExecutionDuplicateUnits $d $g } $result.document @($result.rows.duplicateGroups)
        $unit = @($result.document.units | Where-Object key -CEQ 'a')[0]
        if (-not $Slot) { $unit.zhTwExpression = $null }
        $old = [ordered]@{}; foreach ($field in $unit.Keys) { $old[$field] = $unit[$field] }
        $old.zhTwExpression = $null
        $workset = [ordered]@{ new = [ordered]@{ newline = 'lf' }; units = @([ordered]@{
            unitId = $unit.unitId; key = 'a'; action = 'RESTORE_OLD_ZH_TW'; reviewStatus = 'not-required'; suggestedZhTwExpression = $null
            old = $old; new = $unit }) }
        { Get-LocalizationWorksetApplyPlan -Workset $workset -Before $result.document -OriginalBytes ([Text.Encoding]::UTF8.GetBytes($source)) } |
            Should -Throw '*duplicate key unit cannot add or remove a zh-tw field*'
    }

    # Scenario: Given a workset for a duplicate key, When Apply and the receipt run, Then every occurrence gets the identical zh-tw and the replaced occurrence's edit is a duplicate normalisation.
    # Purpose: zh-TW is order-independent; only zh-tw slots change; OLD zh-TW survives.
    It 'InterT7470_write-back <Name>' -ForEach @(
        @{Name='restore OLD effective zh-TW'; Old=@('"舊1"', '"舊2"'); New=@('"新1"', '"新2"'); Action='RESTORE_OLD_ZH_TW'; Out=@('"舊2"', '"舊2"'); Operations='REPLACE:2,NORMALIZE_DUPLICATE:1'}
        @{Name='kept NEW zh-TW, dead occurrence differs'; Old=@('"舊1"', '"舊2"'); New=@('"新1"', '"舊2"'); Action='NONE'; Out=@('"舊2"', '"舊2"'); Operations='NORMALIZE_DUPLICATE:1'}
        @{Name='already uniform'; Old=@('"甲"', '"甲"'); New=@('"甲"', '"甲"'); Action='NONE'; Out=@('"甲"', '"甲"'); Operations=''}
    ) {
        $oldSource = New-DuplicateSource -First "{ en = `"A1`", [`"zh-tw`"] = $($Old[0]) }" -Second "{ en = `"A2`", [`"zh-tw`"] = $($Old[1]) }"
        $newSource = New-DuplicateSource -First "{ en = `"A1`", [`"zh-tw`"] = $($New[0]) }" -Second "{ en = `"A2`", [`"zh-tw`"] = $($New[1]) }"
        $context = Invoke-DuplicateWorkset $oldSource $newSource
        $context.created.outcome | Should -BeExactly 'ready'
        $work = Get-Content -Raw $context.fixture.OutputPath | ConvertFrom-Json -AsHashtable
        $unit = @($work.units | Where-Object key -CEQ 'a')
        $unit.Count | Should -Be 1
        $unit[0].unitId | Should -BeExactly 'dup :: $ :: a :: 2'.Replace('dup', [string]$work.sourceId)
        $unit[0].action | Should -BeExactly $Action
        @($unit[0].new.duplicateOccurrences).Count | Should -Be 2
        $done = Invoke-DuplicateApplyAndReceipt $context
        $done.applied.result | Should -BeExactly 'passed'
        $after = Read-DuplicateDocument ([IO.File]::ReadAllText($done.merged))
        (@($after.units | Where-Object key -CEQ 'a' | Sort-Object { [int]$_.occurrence } | ForEach-Object { $_.zhTwExpression.raw }) -join ',') | Should -BeExactly ($Out -join ',')
        (@($after.units | Where-Object key -CEQ 'a' | Sort-Object { [int]$_.occurrence } | ForEach-Object { $_.sourceExpression.raw }) -join ',') | Should -BeExactly '"A1","A2"'
        $work = Get-Content -Raw $context.fixture.OutputPath | ConvertFrom-Json -AsHashtable
        (@($work.apply.edits | ForEach-Object { $_.operation + ':' + ([string]$_.unitId).Split(' :: ')[-1] }) -join ',') | Should -BeExactly $Operations
        $receipt = $done.receipt; $runtime = $context.runtime
        (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru).result | Should -BeExactly 'passed'
    }

    # Scenario: Given an applied duplicate, When the recorded occurrence slots differ from the bytes, Then the receipt fails.
    # Purpose: the workset snapshot binds every occurrence's zh-tw slot to independently parsed NEW bytes.
    It 'InterT7470_receipt binds occurrence slots' {
        $oldSource = New-DuplicateSource -First '{ en = "A1", ["zh-tw"] = "舊1" }' -Second '{ en = "A2", ["zh-tw"] = "舊2" }'
        $newSource = New-DuplicateSource -First '{ en = "A1", ["zh-tw"] = "新1" }' -Second '{ en = "A2", ["zh-tw"] = "新2" }'
        $context = Invoke-DuplicateWorkset $oldSource $newSource
        $done = Invoke-DuplicateApplyAndReceipt $context
        $done.applied.result | Should -BeExactly 'passed'
        $work = Get-Content -Raw $context.fixture.OutputPath | ConvertFrom-Json -AsHashtable
        $unit = @($work.units | Where-Object key -CEQ 'a')[0]
        $unit.new.duplicateOccurrences[0].tableOpenByte = [long]$unit.new.duplicateOccurrences[0].tableOpenByte + 1
        $work.immutableContractSha256 = Get-ImmutableWorksetContractSha256 -Workset $work
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $context.fixture.OutputPath -Encoding utf8
        $receipt = $done.receipt; $runtime = $context.runtime
        { & "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru } | Should -Throw '*snapshot differs*'
    }

    # Scenario: Given an applied duplicate, When the merged bytes leave a replaced occurrence with other zh-tw, Then the receipt fails.
    # Purpose: the receipt verifies all occurrences carry the same zh-TW.
    It 'InterT7470_receipt rejects a non-uniform duplicate' {
        $oldSource = New-DuplicateSource -First '{ en = "A1", ["zh-tw"] = "舊1" }' -Second '{ en = "A2", ["zh-tw"] = "舊2" }'
        $newSource = New-DuplicateSource -First '{ en = "A1", ["zh-tw"] = "新1" }' -Second '{ en = "A2", ["zh-tw"] = "新2" }'
        $context = Invoke-DuplicateWorkset $oldSource $newSource
        $done = Invoke-DuplicateApplyAndReceipt $context
        $done.applied.result | Should -BeExactly 'passed'
        $text = [IO.File]::ReadAllText($done.merged)
        $text.IndexOf('"舊2"') | Should -BeLessThan $text.LastIndexOf('"舊2"')
        [IO.File]::WriteAllText($done.merged, ([regex]'"舊2"').Replace($text, '"舊9"', 1))
        $receipt = $done.receipt; $runtime = $context.runtime
        { & "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru } | Should -Throw
    }
}
