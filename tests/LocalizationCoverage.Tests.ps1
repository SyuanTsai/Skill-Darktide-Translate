# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

param(
    [hashtable] $ExecutionTestRuntime,
    [Collections.IDictionary] $ExecutionFixtureRecords,
    [Collections.IDictionary] $ExecutionStringInventoryCapture,
    [Collections.IDictionary] $ExecutionBuiltinInventoryCapture,
    [Collections.IDictionary] $ExecutionBuiltinProbeCapture
)

Describe 'Localization source coverage and OLD zh-tw survival' {
    # Allocate concrete case IDs during Pester discovery.
    $testCaseNumber = 999

    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'skills/auto-update-darktide-mod/scripts'
        $fixtures = Join-Path $PSScriptRoot 'fixtures/localization-coverage'
        Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationWorksetContract.psm1') -Force
        $oldLua = [IO.File]::ReadAllText((Join-Path $fixtures 'LoadoutMonitor.old.lua'))
        $newLua = [IO.File]::ReadAllText((Join-Path $fixtures 'LoadoutMonitor.new.lua'))
        $translationRepositoryTemplate = Join-Path $TestDrive 'translation-template'
        New-TestTranslationRepositoryTemplate -RepositoryRoot $translationRepositoryTemplate
        $coverageBaseRepositories = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
        function Read-CoverageLua([string] $Text) {
            Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($Text)) -SourceId 'coverage'
        }
        function New-CoverageFixture([string] $Old, [string] $New, [string] $OldFile = 'Example_localization.lua',
            [string] $NewFile = 'Example_localization.lua') {
            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $mod = Join-Path $root 'mods/Example'
            $cacheKey = $OldFile + "`0" + $Old
            $base = $null
            if ($coverageBaseRepositories.TryGetValue($cacheKey, [ref]$base)) {
                $snapshot = [IO.MemoryStream]::new($base.bytes, $false)
                try { [IO.Compression.ZipFile]::ExtractToDirectory($snapshot, $root) }
                finally { $snapshot.Dispose() }
            }
            else {
                Copy-Item -LiteralPath $translationRepositoryTemplate -Destination $root -Recurse -Force
                $oldPath = Join-Path $mod $OldFile
                $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($oldPath))
                [IO.File]::WriteAllText($oldPath, $Old)
                & git -C $root add -- mods
                if ($LASTEXITCODE) { throw 'Cannot stage OLD localization in coverage fixture.' }
                & git -C $root commit --quiet -m fixture
                if ($LASTEXITCODE) { throw 'Cannot initialize coverage fixture.' }
                $oid = (& git -C $root rev-parse HEAD).Trim()
                if ($LASTEXITCODE) { throw 'Cannot resolve coverage fixture base commit.' }
                # Cache only the committed OLD repository. Each case gets a new
                # extraction and creates its own staging and review artifacts.
                $snapshot = [IO.MemoryStream]::new()
                try {
                    [IO.Compression.ZipFile]::CreateFromDirectory($root, $snapshot, [IO.Compression.CompressionLevel]::NoCompression, $false)
                    $base = @{ oid = $oid; bytes = $snapshot.ToArray() }
                    $coverageBaseRepositories.Add($cacheKey, $base)
                }
                finally { $snapshot.Dispose() }
            }

            $run = Join-Path $root 'runs/review'
            $stage = Join-Path $run 'staging/localization-workset-input/Example'
            $newPath = Join-Path $stage $NewFile
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($newPath))
            $null = [IO.Directory]::CreateDirectory((Join-Path $run 'review-artifacts'))
            [IO.File]::WriteAllText($newPath, $New)
            @{
                RepositoryRoot = $root; BaseOid = $base.oid
                ModRelativePath = 'mods/Example'; StagingModPath = $stage; SourceId = 'coverage'
                OutputPath = Join-Path $run 'review-artifacts/localization-workset.json'
            }
        }
        function Save-CoverageWorkset($Workset, [string] $Path) {
            $Workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $Path -Encoding utf8
        }
        function Add-MoodEvidence($Fixture) {
            $Fixture.DynamicListMapPath = Join-Path $Fixture.RepositoryRoot 'mood-map.json'
            Copy-Item (Join-Path $fixtures 'mood-map.json') $Fixture.DynamicListMapPath
            Copy-Item (Join-Path $fixtures 'mood_settings.lua') $Fixture.RepositoryRoot
        }
        function New-CoverageTestReceipt($Workset, [string] $OutputPath) {
            $review = @($Workset.units | ForEach-Object {
                [ordered]@{ unitId = $_.unitId; reviewStatus = $_.reviewStatus; suggestedZhTwExpression = $_.suggestedZhTwExpression }
            })
            [ordered]@{
                status = 'applied'; edits = @(); inputSha256 = $Workset.new.sha256
                outputSha256 = (Get-FileHash $OutputPath).Hash.ToLowerInvariant()
                outputSize = ([IO.File]::ReadAllBytes($OutputPath)).Length
                reviewContractSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
                    [Text.Encoding]::UTF8.GetBytes(($review | ConvertTo-Json -Depth 10 -Compress)))).ToLowerInvariant()
            }
        }
        function Assert-ReadyCoverageRoundTrip($Fixture, [int] $Edits, [switch] $ApproveNewOption,
            [string] $NewFile = 'Example_localization.lua') {
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @Fixture -PassThru).status | Should -BeExactly 'ready'
            if ($ApproveNewOption) {
                $w = Get-Content $Fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
                $option = $w.units | Where-Object key -CEQ 'new_option'
                $option.reviewStatus = 'approved'
                $option.suggestedZhTwExpression = '"新選項"'
                Save-CoverageWorkset $w $Fixture.OutputPath
            }
            $path = Join-Path $Fixture.StagingModPath $NewFile
            $raw = Join-Path (Split-Path -Parent $Fixture.OutputPath) 'new.lua'
            Copy-Item -LiteralPath $path -Destination $raw
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $Fixture.OutputPath -PassThru).editCount | Should -Be $Edits
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $Fixture.OutputPath -PassThru).idempotent | Should -BeTrue
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @Fixture -PassThru).idempotent | Should -BeTrue
            (& (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $Fixture.OutputPath -NewPath $raw -MergedPath $path `
                -RepositoryRoot $Fixture.RepositoryRoot -ExpectedBaseOid $Fixture.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru).result |
                Should -BeExactly 'passed'
            @{ path = $path; raw = $raw }
        }
        function Assert-RehashedCoverageOutputBlocked($Fixture, $Files, [string] $Output, [string] $Reason, [switch] $CheckPending) {
            [IO.File]::WriteAllText($Files.path, $Output)
            $w = Get-Content $Fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.apply.outputSha256 = (Get-FileHash $Files.path).Hash.ToLowerInvariant()
            $w.apply.outputSize = ([IO.File]::ReadAllBytes($Files.path)).Length
            $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
            if ($CheckPending) {
                $w.status = 'applying'
                $w.apply.status = 'pending'
                Save-CoverageWorkset $w $Fixture.OutputPath
                { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @Fixture -PassThru } | Should -Throw "*$Reason*"
                { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $Fixture.OutputPath -PassThru } |
                    Should -Throw "*$Reason*"
                (Get-Content $Fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable).apply.status | Should -BeExactly 'pending'
                $w.status = 'applied'
                $w.apply.status = 'applied'
            }
            Save-CoverageWorkset $w $Fixture.OutputPath
            { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @Fixture -PassThru } | Should -Throw "*$Reason*"
            { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $Fixture.OutputPath -PassThru } |
                Should -Throw "*$Reason*"
            { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $Fixture.OutputPath -NewPath $Files.raw -MergedPath $Files.path `
                -RepositoryRoot $Fixture.RepositoryRoot -ExpectedBaseOid $Fixture.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru } |
                Should -Throw "*$Reason*"
        }
        function Assert-CoverageConsumersBlocked($Fixture, [string] $Reason) {
            $w = Get-Content $Fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $path = Join-Path $Fixture.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $Fixture.OutputPath) 'new.lua'
            Copy-Item -LiteralPath $path -Destination $raw
            { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $Fixture.OutputPath -PassThru } |
                Should -Throw '*Blocked localization workset*'
            # A forged status must still reach and fail independent source coverage.
            $w.status = 'ready'
            foreach ($unit in $w.units | Where-Object action -CEQ 'BLOCKED') { $unit.action = 'NONE' }
            $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
            Save-CoverageWorkset $w $Fixture.OutputPath
            $applyReason = if (@($w.units | Where-Object action -CEQ 'BLOCKED').Count) {
                '*Blocked localization workset*'
            } else { "*coverage BLOCKED*${Reason}*" }
            { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $Fixture.OutputPath -PassThru } |
                Should -Throw $applyReason
            { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @Fixture -PassThru } |
                Should -Throw "*coverage BLOCKED*${Reason}*"
            $w.status = 'applied'
            $w.apply = New-CoverageTestReceipt $w $path
            $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
            Save-CoverageWorkset $w $Fixture.OutputPath
            { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $Fixture.OutputPath -PassThru } |
                Should -Throw "*coverage BLOCKED*${Reason}*"
            { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @Fixture -PassThru } |
                Should -Throw "*coverage BLOCKED*${Reason}*"
            { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $Fixture.OutputPath -NewPath $raw -MergedPath $path `
                -RepositoryRoot $Fixture.RepositoryRoot -ExpectedBaseOid $Fixture.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru } |
                Should -Throw "*coverage BLOCKED*${Reason}*"
            (Get-FileHash $path).Hash | Should -BeExactly (Get-FileHash $raw).Hash
        }
        function New-AppliedCoverageFixture {
            $f = New-CoverageFixture $oldLua $newLua
            $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $w = Get-Content -LiteralPath $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.status | Should -BeExactly 'ready'
            foreach ($u in $w.units | Where-Object action -CEQ 'AI_REQUIRED') {
                $u.reviewStatus = 'approved'; $u.suggestedZhTwExpression = '"新選項"'
            }
            Save-CoverageWorkset $w $f.OutputPath
            $path = Join-Path $f.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
            Copy-Item -LiteralPath $path -Destination $raw
            $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru
            @{ fixture = $f; path = $path; raw = $raw }
        }

        function Assert-LocalizationBlockingContractShape($Result, [string] $Outcome) {
            if ($Result -is [Text.Json.JsonElement]) {
                $Result.GetProperty('blockingContract').GetString() | Should -BeExactly 'localization-blockers-v1'
                $Result.GetProperty('outcome').GetString() | Should -BeExactly $Outcome
                $Result.GetProperty('blockers').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Array)
                $Result.GetProperty('humanDecisions').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Array)
                return
            }
            $Result.blockingContract | Should -BeExactly 'localization-blockers-v1'
            $Result.outcome | Should -BeExactly $Outcome
            $Result.blockers -is [array] | Should -BeTrue
            $Result.humanDecisions -is [array] | Should -BeTrue
        }
        function Save-CoverageFixtureBaseline($Fixture, $Files) {
            @{
                fixture = $Fixture; path = $Files.path; raw = $Files.raw
                worksetBytes = [IO.File]::ReadAllBytes($Fixture.OutputPath)
                outputBytes = [IO.File]::ReadAllBytes($Files.path)
            }
        }

        function Restore-CoverageFixtureBaseline($Baseline) {
            # The workset binds absolute paths. Restore the bytes at those paths
            # before the case makes its own changes.
            [IO.File]::WriteAllBytes($Baseline.fixture.OutputPath, $Baseline.worksetBytes)
            [IO.File]::WriteAllBytes($Baseline.path, $Baseline.outputBytes)
            @{ fixture = $Baseline.fixture.Clone(); path = $Baseline.path; raw = $Baseline.raw }
        }

        function New-UnchangedCoverageBaseline([string] $Lua) {
            $fixture = New-CoverageFixture $Lua $Lua
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @fixture -PassThru).status | Should -BeExactly 'ready'
            $path = Join-Path $fixture.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
            [IO.File]::Copy($path, $raw)
            $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru
            Save-CoverageFixtureBaseline $fixture @{ path = $path; raw = $raw }
        }

        function New-CompilerReceiptFixture([switch] $WithCompanions) {
            $commit = '3bfb8fa4ab970b36d42d108ead04e92341c49998'
            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $install = Join-Path $root "luajit/$commit"
            $null = [IO.Directory]::CreateDirectory($install)
            $executable = Join-Path $install $(if ($IsWindows) { 'luajit.exe' } else { 'luajit' })
            [IO.File]::WriteAllBytes($executable, [byte[]]@(0, 1, 2, 255))
            $receiptPath = Join-Path $root 'install-receipt.json'
            $receipt = [ordered]@{ luajit = [ordered]@{
                commit = $commit
                version = 'LuaJIT 2.1.1795687819 -- Copyright'
                sha256 = (Get-FileHash -LiteralPath $executable).Hash.ToLowerInvariant()
                installedAtUtc = '2026-11-30T00:00:00Z'
            } }
            $companion = Join-Path $install 'jit/vmdef.lua'
            if ($WithCompanions) {
                $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $companion))
                [IO.File]::WriteAllText($companion, 'return {}')
                $receipt.luajit.files = [ordered]@{ 'jit/vmdef.lua' = (Get-FileHash -LiteralPath $companion).Hash.ToLowerInvariant() }
            }
            @{
                root = $root; install = $install; receipt = $receipt; companion = $companion
                arguments = @{ LuaJitPath = $executable; LuaJitReceiptPath = $receiptPath }
            }
            Save-CoverageWorkset $receipt $receiptPath
        }

        $appliedCoverageFixture = New-AppliedCoverageFixture
        $appliedCoverageBaseline = Save-CoverageFixtureBaseline $appliedCoverageFixture.fixture $appliedCoverageFixture

        $validBoundaryLua = 'return {hidden={en="Hidden",["zh-tw"]="TW"}}'
        $boundaryBaseline = New-UnchangedCoverageBaseline $validBoundaryLua
        $validSyntaxLua = 'local mod=get_mod("Example"); return {k={en="K",["zh-tw"]="TW"}}'
        $syntaxBaseline = New-UnchangedCoverageBaseline $validSyntaxLua

        $positionalRows = @('local tbl={a={"E","簡","正","F"}}',
            'generate_translation(tbl,"p_","",{"en","zh-cn","zh-tw","fr"})', 'return locr') -join "`n"
        $roundTripSources = @{
            named = 'return { k={en="K",["zh-tw"]="正"}, stable={en="S",["zh-tw"]="保"} }'
            positional = ($oldLua -replace '\r\n', "`n") -creplace '(?ms)^local locale_order.*?^return locr', $positionalRows
            mood = [IO.File]::ReadAllText((Join-Path $fixtures 'vfx_swapper.localized.lua'))
        }
        $roundTripBaselines = @{}
        foreach ($family in @('named', 'positional', 'mood')) {
            $lua = $roundTripSources[$family]
            $fixture = New-CoverageFixture $lua $lua
            if ($family -eq 'mood') { Add-MoodEvidence $fixture }
            $files = Assert-ReadyCoverageRoundTrip $fixture 0
            $roundTripBaselines[$family] = Save-CoverageFixtureBaseline $fixture $files
        }
    }

    # Scenario: An opaque document call changes while two localization units remain byte-equivalent.
    # Purpose: Propagate document coverage failure into one technical unit blocker per affected key while preserving the legacy reason text.
    It 'InterT00_ReportsOpaqueCallPropagationPerUnit' {
        $old = 'return { first = { en = f("One"), ["zh-tw"] = "TW1" }, second = { en = f("Two"), ["zh-tw"] = "TW2" } }'
        $new = 'return { second = { en = f("Two"), ["zh-tw"] = "TW2" }, first = { en = f("One"), ["zh-tw"] = "TW1" } }'
        $f = New-CoverageFixture $old $new

        $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $workset = Get-Content -LiteralPath $f.OutputPath -Raw | ConvertFrom-Json

        Assert-LocalizationBlockingContractShape $result 'technical-block'
        $result.reason | Should -BeExactly 'second: opaque_call_sequence_changed; first: opaque_call_sequence_changed; new: opaque_call_sequence_changed'
        $blockers = @($result.blockers | Where-Object code -CEQ 'opaque_call_sequence_changed')
        $blockers.Count | Should -Be 2
        @($blockers.key) | Should -Be @('second', 'first')
        @($blockers.scope | Select-Object -Unique) | Should -Be @('unit')
        @($blockers.stage | Select-Object -Unique) | Should -Be @('coverage')
        @($blockers.humanDecision | Where-Object { $null -ne $_ }).Count | Should -Be 0
        $workset.blockingContract | Should -BeExactly $result.blockingContract
        $workset.outcome | Should -BeExactly $result.outcome
        @($workset.blockers | Where-Object code -ceq 'execution_unavailable').side | Should -Be @('old', 'new')
        @($workset.blockers).Count | Should -Be ($blockers.Count + 2)
    }

    # Scenario: Two nested localization units share the same leaf key, but only one OLD unit has zh-tw.
    # Purpose: Keep both blockers distinct by full key path so the required human decision is not discarded.
    It 'InterT01_PreservesNestedSameLeafBlockersAndHumanDecision' {
        $old = 'return { section_b = { title = { en = "B" } }, section_a = { title = { en = "A", ["zh-tw"] = "甲" } } }'
        $new = 'return { section_b = { title = {} }, section_a = { title = {} } }'
        $f = New-CoverageFixture $old $new

        $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru

        Assert-LocalizationBlockingContractShape $result 'needs-human-decision'
        $blockers = @($result.blockers | Where-Object code -CEQ 'localization_key_no_longer_unit')
        $blockers.Count | Should -Be 2
        @($blockers.key) | Should -Be @('section_b.title', 'section_a.title')
        @($result.humanDecisions).Count | Should -Be 1
        $result.humanDecisions[0] | Should -Match 'section_a\.title'
        @($blockers | Where-Object { $null -ne $_.humanDecision }).Count | Should -Be 1
        @($blockers | Where-Object { $null -ne $_.humanDecision })[0].humanDecision.decision | Should -Match 'section_a\.title'
    }

    # Scenario: OLD has a translated unit whose key remains in NEW only as a non-localization table.
    # Purpose: Distinguish the one allowed human decision from technical blockers and name the affected key in Traditional Chinese.
    It 'InterT02_ReportsTheLostLocalizationUnitAsAHumanDecision' {
        $old = 'return { legacy = { en = "English", ["zh-tw"] = "Existing TW" } }'
        $new = 'return { legacy = { fr = "Francais" } }'
        $f = New-CoverageFixture $old $new

        $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru

        Assert-LocalizationBlockingContractShape $result 'needs-human-decision'
        $blocker = @($result.blockers | Where-Object code -CEQ 'localization_key_no_longer_unit' | Select-Object -First 1)[0]
        $blocker.side | Should -BeExactly 'old-new'
        $blocker.key | Should -BeExactly 'legacy'
        $blocker.humanDecision.required | Should -BeTrue
        $blocker.humanDecision.decision | Should -BeExactly '確認 OLD 已有繁中的鍵 `legacy` 在 NEW 不再是本地化單元後，是否放棄該既有繁中。'
        @($result.humanDecisions) | Should -Contain $blocker.humanDecision.decision
    }

    # Scenario: A localization unit contains an opaque positional child in a nested named table.
    # Purpose: Report the scanner's complete table path once for an unkeyed unproven source field.
    It 'InterT03_ReportsTheFullPathForAnUnkeyedSourceField' {
        $old = 'return { stable = { en = "Stable", ["zh-tw"] = "穩定" } }'
        $new = 'return { group = { en = "Group", ["zh-tw"] = "群組", hidden = { f() } } }'
        $f = New-CoverageFixture $old $new

        $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $blockers = @($result.blockers | Where-Object {
            $_.code -ceq 'unproven_source_fields' -and $_.detailCode -ceq 'unproven_source_field' -and $_.side -ceq 'new'
        })

        $result.status | Should -BeExactly 'blocked'
        $blockers.Count | Should -Be 2
        @($blockers.key) | Should -Be @('group.hidden', 'group')
        @($blockers.key) | Should -Not -Contain 'group.hidden.hidden'
    }

    # Scenario: OLD has no zh-tw value and its key remains in NEW only as a non-localization table.
    # Purpose: Treat the lost unit as a technical proof gap because no existing translation can be abandoned.
    It 'InterT04_ReportsTheUntranslatedLostUnitAsATechnicalBlocker' {
        $old = 'return { legacy = { en = "English" } }'
        $new = 'return { legacy = {} }'
        $f = New-CoverageFixture $old $new

        $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru

        Assert-LocalizationBlockingContractShape $result 'technical-block'
        $blocker = @($result.blockers | Where-Object code -CEQ 'localization_key_no_longer_unit' | Select-Object -First 1)[0]
        $blocker.key | Should -BeExactly 'legacy'
        $blocker.humanDecision | Should -Be $null
        $blocker.missingEvidence | Should -Match 'NEW.*新形態'
        @($result.humanDecisions).Count | Should -Be 0
    }

    # Scenario: A localization unit contains an opaque computed key in a nested named table.
    # Purpose: Preserve the computed-key detail code and report its containing table path without a repeated leaf.
    It 'InterT05_ReportsTheFullPathForAComputedSourceKey' {
        $old = 'return { stable = { en = "Stable", ["zh-tw"] = "穩定" } }'
        $new = 'return { group = { en = "Group", ["zh-tw"] = "群組", hidden = { [f()] = 1 } } }'
        $f = New-CoverageFixture $old $new

        $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $blockers = @($result.blockers | Where-Object {
            $_.code -ceq 'unproven_source_fields' -and $_.detailCode -ceq 'unproven_computed_key' -and $_.side -ceq 'new'
        })

        $result.status | Should -BeExactly 'blocked'
        $blockers.Count | Should -Be 1
        $blockers[0].key | Should -BeExactly 'group.hidden'
    }

    # Scenario: A top-level computed key contains an unproven source field without a statically known key.
    # Purpose: Serialize the absent blocker key as JSON null rather than an empty string.
    It 'InterT06_SerializesUnknownStructuredBlockerKeysAsNull' {
        $old = 'return { stable = { en = "English", ["zh-tw"] = "繁中" } }'
        $new = 'return { ["hid".."den"] = { en = "English" } }'
        $f = New-CoverageFixture $old $new

        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $document = [Text.Json.JsonDocument]::Parse([IO.File]::ReadAllText($f.OutputPath))
        try {
            $blocker = @($document.RootElement.GetProperty('blockers').EnumerateArray() |
                Where-Object { $_.GetProperty('code').GetString() -ceq 'unproven_source_fields' })[0]
            $sourceGap = @($document.RootElement.GetProperty('new').GetProperty('coverage').GetProperty('unprovenFields').EnumerateArray() |
                Where-Object { $_.GetProperty('reason').GetString() -ceq 'unproven_computed_key' })[0]
            $blocker.GetProperty('key').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Null)
            $sourceGap.GetProperty('keyPath').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Null)
        }
        finally { $document.Dispose() }
    }

    # Scenario: Two localization units use the same opaque metadata leaf name under different parents.
    # Purpose: Keep both named source-field blockers distinct by their scanner-provided complete paths.
    It 'InterT07_ReportsDistinctFullPathsForNamedSourceFields' {
        $old = 'return { stable = { en = "Stable", ["zh-tw"] = "穩定" } }'
        $new = 'return { first = { en = "A", ["zh-tw"] = "甲", metadata = f() }, second = { en = "B", ["zh-tw"] = "乙", metadata = g() } }'
        $f = New-CoverageFixture $old $new

        $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $blockers = @($result.blockers | Where-Object {
            $_.code -ceq 'unproven_source_fields' -and $_.detailCode -ceq 'unproven_source_field' -and $_.side -ceq 'new'
        })

        $result.status | Should -BeExactly 'blocked'
        $blockers.Count | Should -Be 4
        @($blockers.key) | Should -Be @('first.metadata', 'second.metadata', 'first', 'second')
    }

    # Scenario: Two nested localization units share a leaf key and reason while a third unit is at the root.
    # Purpose: Recover distinct full-path blockers from same-side unit records and retain the bare root key.
    It 'InterT08_ReportsFullPathsForDuplicateStructuredBlockedUnitKeys' {
        $old = 'return { section_a={title={en="A",["zh-tw"]="甲"}}, section_b={title={en="B",["zh-tw"]="乙"}}, root_title={en="Root",["zh-tw"]="根"} }'
        $new = 'return { section_a={title={["zh-tw"]="甲"}}, section_b={title={["zh-tw"]="乙"}}, root_title={["zh-tw"]="根"} }'
        $f = New-CoverageFixture $old $new

        $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $blockers = @($result.blockers | Where-Object { $_.code -ceq 'unproven_localization_units' -and $_.side -ceq 'new' })

        $result.status | Should -BeExactly 'blocked'
        $blockers.Count | Should -Be 3
        @($blockers.key) | Should -Be @('section_a.title', 'section_b.title', 'root_title')
    }

    # Scenario: Separate literal accumulator assignments contain opaque metadata fields under distinct output keys.
    # Purpose: Project each direct-assignment source gap to its real destination without exposing the internal template key.
    It 'InterT09_ProjectsDirectAccumulatorSourceGapPaths' {
        $old = 'return { stable = { en = "Stable", ["zh-tw"] = "穩定" } }'
        $new = 'local output = {}; output.first = { en = "A", ["zh-tw"] = "甲", metadata = f() }; output.second = { en = "B", ["zh-tw"] = "乙", metadata = g() }; return output'
        $f = New-CoverageFixture $old $new

        $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $blockers = @($result.blockers | Where-Object {
            $_.code -ceq 'unproven_source_fields' -and $_.detailCode -ceq 'unproven_source_field' -and $_.side -ceq 'new'
        })

        $result.status | Should -BeExactly 'blocked'
        @($blockers.key) | Should -Be @('first.metadata', 'second.metadata')
        @($blockers.key | Where-Object { $_ -like '*__template__*' }).Count | Should -Be 0
    }

    BeforeEach {
        $PSDefaultParameterValues = @{ '*:SyntaxCompilerForTest' = { { 'valid' } } }
    }

    # Scenario: OLD has positional, named and numeric translations; upstream has no repository zh-tw.
    # Purpose: Reconstruct each source family and verify the main-file output and repeat application.
    It 'InterT10_RestoresAllOldTranslationsWithoutSidecarsAndIsIdempotent' {
        $a = Restore-CoverageFixtureBaseline $appliedCoverageBaseline
        $w = Get-Content $a.fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $w.new.coverage.unitCount | Should -Be 8
        @($w.new.coverage.categories | Where-Object method -CEQ 'positional-array').unitCount | Should -Be 3
        @($w.new.coverage.categories | Where-Object method -CEQ 'numeric-loop').unitCount | Should -Be 4
        $w.new.zhTwSurvival.Count | Should -Be 7
        $bytes = [IO.File]::ReadAllBytes($a.path)
        (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $a.fixture.OutputPath -PassThru).idempotent | Should -BeTrue
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($a.path)) | Should -BeExactly ([Convert]::ToBase64String($bytes))
        $receipt = & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $a.fixture.OutputPath -NewPath $a.raw -MergedPath $a.path `
            -RepositoryRoot $a.fixture.RepositoryRoot -ExpectedBaseOid $a.fixture.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru
        $receipt.result | Should -BeExactly 'passed'
    }

    # Scenario: A translated field or required language mapping disappears after application.
    # Purpose: Report the affected key, including shared numeric output and positional rows.
    foreach ($testCase in @(
        @{ Case = 'third column'; From = ', "處"'; To = ''; Key = 'def_executioner' }
        @{ Case = 'numeric translation'; From = '["zh-tw"] = "欄位："..tostring(i),'; To = ''; Key = 'player_Feats_order_1' }
        @{ Case = 'locale mapping'; From = ', "zh-tw"'; To = ''; Key = 'def_executioner' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_RejectsMissingOldZhTwWithKey: $($testCase.Case)" -ForEach @($testCase) {
            $a = Restore-CoverageFixtureBaseline $appliedCoverageBaseline
            $text = [IO.File]::ReadAllText($a.path)
            $text.Contains($From) | Should -BeTrue
            [IO.File]::WriteAllText($a.path, $text.Replace($From, $To))
            $reason = if ($Case -ceq 'numeric translation') { "*OLD zh-tw survival failed: $Key*" } else { "*coverage BLOCKED (OUTPUT)*$Key*generated_locale_length_mismatch*" }
            { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $a.fixture.OutputPath -NewPath $a.raw -MergedPath $a.path `
                -RepositoryRoot $a.fixture.RepositoryRoot -ExpectedBaseOid $a.fixture.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru } |
                    Should -Throw $reason
            # A forged output hash must not bypass the idempotent Apply path.
            $w = Get-Content $a.fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.apply.outputSha256 = (Get-FileHash $a.path -Algorithm SHA256).Hash.ToLowerInvariant()
            $w.apply.outputSize = ([IO.File]::ReadAllBytes($a.path)).Length
            Save-CoverageWorkset $w $a.fixture.OutputPath
            { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $a.fixture.OutputPath -PassThru } |
                    Should -Throw $reason
        }
    }

    # Scenario: An attacker updates the outer hash after changing inventory evidence or omitting a unit.
    # Purpose: Require a source-derived comparison at both consumers, beyond hash consistency.
    foreach ($testCase in @(
        @{ Case = 'coverage count'; OmitUnit = $false; DuplicateUnit = $false }
        @{ Case = 'omitted unit'; OmitUnit = $true; DuplicateUnit = $false }
        @{ Case = 'duplicate unit'; OmitUnit = $false; DuplicateUnit = $true }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_RecomputesCoverageInApplyAndReceipt: $($testCase.Case)" -ForEach @($testCase) {
            $a = Restore-CoverageFixtureBaseline $appliedCoverageBaseline
            $w = Get-Content $a.fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            if ($OmitUnit) { $w.units = @($w.units | Where-Object key -CNE 'title') }
            elseif ($DuplicateUnit) { $w.units = @($w.units) + @($w.units[0]) }
            else { $w.new.coverage.unitCount-- }
            $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
            if ($OmitUnit -or $DuplicateUnit) {
                # Rebind mutable review evidence too, so the inventory check is exercised.
                $review = @($w.units | ForEach-Object { [ordered]@{ unitId = $_.unitId; reviewStatus = $_.reviewStatus; suggestedZhTwExpression = $_.suggestedZhTwExpression } })
                $w.apply.reviewContractSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $review -Depth 10 -Compress)))).ToLowerInvariant()
            }
            Save-CoverageWorkset $w $a.fixture.OutputPath
            { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $a.fixture.OutputPath -PassThru } | Should -Throw '*coverage*'
            $reason = if ($OmitUnit -or $DuplicateUnit) { '*inventory*' } else { '*coverage differs*' }
            { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $a.fixture.OutputPath -NewPath $a.raw -MergedPath $a.path `
                -RepositoryRoot $a.fixture.RepositoryRoot -ExpectedBaseOid $a.fixture.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru } | Should -Throw $reason
        }
    }

    # Scenario: A translated path still exists, but no longer emits a localization unit.
    # Purpose: All three consumers must distinguish field presence from unit recognition.
    foreach ($testCase in @(
        foreach ($form in @('return', 'nested', 'generated')) {
            foreach ($value in @('{fr="H"}', '{}', 'false', '42', '"H"')) {
                @{ Form = $form; Value = $value }
            }
        }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksExistingPathsThatStopBeingUnits: $($testCase.Form) / $($testCase.Value)" -ForEach @($testCase) {
            $oldValue = '{en="H",["zh-tw"]="TW"}'
            $wrap = switch ($Form) {
                'return' { 'return {keep={en="K"},hidden=VALUE}' }
                'nested' { 'return {keep={en="K"},group={hidden=VALUE}}' }
                'generated' { 'local output={}; for i=1,2 do output[string.format("group_%s",i)]={en="G",hidden=VALUE} end; return output' }
            }
            $f = New-CoverageFixture ($wrap.Replace('VALUE', $oldValue)) ($wrap.Replace('VALUE', $Value))
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $paths = switch ($Form) { 'return' { '$.hidden' }; 'nested' { '$.group.hidden' }; 'generated' { '$.group_1.hidden'; '$.group_2.hidden' } }
            foreach ($path in $paths) { $w.new.coverage.keyPaths | Should -Contain $path }
            @($w.units | Where-Object key -CEQ 'hidden').action | Select-Object -Unique | Should -BeExactly 'BLOCKED'
            @($w.new.zhTwSurvival | Where-Object key -CEQ 'hidden').reason | Select-Object -Unique | Should -BeExactly 'localization_key_no_longer_unit'
            $w.new.coverage.keyPathsProven | Should -BeFalse
            Assert-CoverageConsumersBlocked $f 'localization_key_no_longer_unit'
        }
    }

    # Scenario: Literal dotted keys and nested paths formerly shared occurrence-based identities.
    # Purpose: Neither removal of a literal sibling nor a literal-to-nested rewrite can restore the wrong translation.
    foreach ($testCase in @(
        @{ Case = 'remove literal sibling'; Old = 'return {["a.b"]={x={en="X",["zh-tw"]="LITERAL_TW"}},a={b={x={en="X",["zh-tw"]="NESTED_TW"}}}}'; New = 'return {a={b={x={en="X"}}}}' }
        @{ Case = 'literal to nested'; Old = 'return {["a.b"]={x={en="X",["zh-tw"]="TW"}}}'; New = 'return {a={b={x={en="X",["zh-tw"]="TW"}}}}' }
        @{ Case = 'escaped dot'; Old = 'return {["a\046b"]={x={en="X",["zh-tw"]="TW"}}}'; New = 'return {a={b={x={en="X",["zh-tw"]="TW"}}}}' }
        @{ Case = 'bracket segment'; Old = 'return {["a[b]"]={en="X",["zh-tw"]="TW"}}'; New = 'return {keep={en="K"}}' }
        @{ Case = 'generated dotted key'; Old = 'local output={}; output["a.b"]={en="X",["zh-tw"]="TW"}; return output'; New = 'return {keep={en="K"}}' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksAmbiguousPathSegments: $($testCase.Case)" -ForEach @($testCase) {
            $f = New-CoverageFixture $Old $New
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            ($w.old.coverage.blockedReasons -join ';') | Should -BeLike '*ambiguous_key_path*'
            $before = [IO.File]::ReadAllBytes((Join-Path $f.StagingModPath 'Example_localization.lua'))
            Assert-CoverageConsumersBlocked $f 'ambiguous_key_path'
            [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $f.StagingModPath 'Example_localization.lua'))) | Should -BeExactly ([Convert]::ToBase64String($before))
        }
    }

    # Scenario: Rehashed applied/pending output silently loses or replaces an unchanged translation.
    # Purpose: Repeated New must run the same survival assertion as Apply and Receipt.
    foreach ($testCase in @(
        foreach ($status in @('applied', 'applying')) {
            foreach ($output in @('return {keep={en="K"}}', 'return {keep={en="K",["zh-tw"]="BROKEN"}}')) {
                @{ Status = $status; Output = $output }
            }
        }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_RevalidatesSurvivalOnRepeatedNew: $($testCase.Status) / $($testCase.Output)" -ForEach @($testCase) {
            $lua = 'return {keep={en="K",["zh-tw"]="TW"}}'
            $f = New-CoverageFixture $lua $lua
            $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $path = Join-Path $f.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
            Copy-Item $path $raw
            $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'applied'
            [IO.File]::WriteAllText($path, $Output)
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.status = $Status
            $w.apply.status = if ($Status -ceq 'applied') { 'applied' } else { 'pending' }
            $w.apply.outputSha256 = (Get-FileHash $path).Hash.ToLowerInvariant()
            $w.apply.outputSize = ([IO.File]::ReadAllBytes($path)).Length
            Save-CoverageWorkset $w $f.OutputPath
            $worksetBefore = [IO.File]::ReadAllText($f.OutputPath)
            { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru } | Should -Throw '*OLD zh-tw survival failed: keep*'
            { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw '*OLD zh-tw survival failed: keep*'
            $receiptReason = if ($Status -ceq 'applied') { '*OLD zh-tw survival failed: keep*' } else { '*not an applied Schema 15 artifact*' }
            { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru } | Should -Throw $receiptReason
            [IO.File]::ReadAllText($f.OutputPath) | Should -BeExactly $worksetBefore
            [IO.File]::ReadAllText($path) | Should -BeExactly $Output
        }
    }

    # Scenario: Ordinary, empty and scalar fields must appear independently of localization units.
    # Purpose: Genuine deletion remains valid only with a complete independently scanned path inventory.
    It 'UnitT81_RecordsFullPathsAndRequiresProofForDeletion' {
        $old = Read-CoverageLua 'return {keep={en="K"},gone={en="H",["zh-tw"]="TW"}}'
        $new = Read-CoverageLua 'return {keep={en="K"},metadata={empty={},flag=false,count=42,label="H",fr="F"}}'
        $coverage = Get-LocalizationSourceCoverage $new $null $old
        $coverage.keyPaths | Should -Be @('$.keep', '$.keep.en', '$.metadata', '$.metadata.count', '$.metadata.empty', '$.metadata.flag', '$.metadata.fr', '$.metadata.label')
        $coverage.keyPathsProven | Should -BeTrue
        @(Get-LocalizationZhTwSurvival $old.units $new.units -NewCoverage $coverage)[0].reason | Should -BeExactly 'deleted_in_new_source'
        $coverage.Remove('keyPaths')
        @(Get-LocalizationZhTwSurvival $old.units $new.units -NewCoverage $coverage)[0].reason | Should -BeExactly 'new_key_set_unproven'
    }

    # Scenario: A translated nested path is genuinely removed; an ordinal-distinct sibling remains.
    # Purpose: The complete path inventory must still authorize legitimate deletion in New, Apply and Receipt.
    It 'InterT82_AllowsProvenDeletionWithoutConfusingCaseDistinctPaths' {
        $old = 'return {keep={en="K",["zh-tw"]="TW"},group={hidden={en="H",["zh-tw"]="REMOVED"}}}'
        $new = 'return {keep={en="K",["zh-tw"]="TW"},group={Hidden=false,metadata={}}}'
        $f = New-CoverageFixture $old $new
        (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'ready'
        $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        @($w.units | Where-Object key -CEQ 'hidden').action | Should -BeExactly 'ACCEPT_REMOVAL'
        @($w.new.zhTwSurvival | Where-Object key -CEQ 'hidden').reason | Should -BeExactly 'deleted_in_new_source'
        $path = Join-Path $f.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
        Copy-Item $path $raw
        (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).result | Should -BeExactly 'passed'
        (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'applied'
        (& (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
            -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru).result | Should -BeExactly 'passed'
        [IO.File]::ReadAllText($path) | Should -BeExactly $new
    }

    # Scenario: Lexing fails anywhere in OLD/NEW, including after a complete return table.
    # Purpose: No successful prefix may obtain document proof, even with rehashed statuses.
    foreach ($testCase in @(
        foreach ($side in @('OLD', 'NEW')) {
            foreach ($case in @(
                @{ Case = 'long comment'; Tail = '--[[ unfinished'; Reason = 'lexical_error_unterminated_long_comment' }
                @{ Case = 'equal long comment'; Tail = '--[==[ unfinished ]=]'; Reason = 'lexical_error_unterminated_long_comment' }
                @{ Case = 'long string'; Tail = '[[ unfinished'; Reason = 'lexical_error_unterminated_long_string' }
                @{ Case = 'equal long string'; Tail = '[==[ unfinished ]]'; Reason = 'lexical_error_unterminated_long_string' }
                @{ Case = 'double quote'; Tail = '"unfinished'; Reason = 'lexical_error_unterminated_quoted_string' }
                @{ Case = 'single quote'; Tail = "'unfinished"; Reason = 'lexical_error_unterminated_quoted_string' }
                @{ Case = 'trailing escape'; Tail = '"unfinished\'; Reason = 'lexical_error_unterminated_quoted_string' }
                @{ Case = 'bare newline'; Tail = "`"bad`nline`""; Reason = 'lexical_error_unterminated_quoted_string' }
                @{ Case = 'unknown escape'; Tail = '"\q"'; Reason = 'lexical_error_invalid_escape' }
                @{ Case = 'decimal overflow'; Tail = '"\256"'; Reason = 'lexical_error_invalid_escape' }
                @{ Case = 'hex escape'; Tail = '"\x0G"'; Reason = 'lexical_error_invalid_escape' }
                @{ Case = 'unicode escape'; Tail = '"\u{110000}"'; Reason = 'lexical_error_invalid_escape' }
                @{ Case = 'surrogate escape'; Tail = '"\u{D800}"'; Reason = 'lexical_error_invalid_escape' }
                @{ Case = 'unsigned unicode overflow'; Tail = '"\u{FFFFFFFF}"'; Reason = 'lexical_error_invalid_escape' }
                @{ Case = 'long delimiter'; Tail = '[==broken'; Reason = 'lexical_error_invalid_long_delimiter' }
                @{ Case = 'incomplete numeral'; Tail = '1e+'; Reason = 'lexical_error_invalid_or_unsupported_number' }
                @{ Case = 'CRLF ends line comment'; Tail = "-- line`r`n--[[ unfinished"; Reason = 'lexical_error_unterminated_long_comment' }
            )) { @{ Side = $side; Case = $case.Case; Tail = $case.Tail; Reason = $case.Reason } }
        }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksWholeDocumentOnLexicalError: $($testCase.Side) / $($testCase.Case)" -ForEach @($testCase) {
            $valid = 'return {k={en="K",["zh-tw"]="TW"}}'
            $invalid = $valid + ' ' + $Tail
            $old = if ($Side -ceq 'OLD') { $invalid } else { $valid }
            $new = if ($Side -ceq 'NEW') { $invalid } else { $valid }
            $f = New-CoverageFixture $old $new
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $coverage = $w[$Side.ToLowerInvariant()].coverage
            ($coverage.blockedReasons -join ';') | Should -BeLike "*$Reason*"
            $coverage.keyPathsProven | Should -BeFalse
            $coverage.unitCount | Should -Be 0
            Assert-CoverageConsumersBlocked $f $Reason
        }
    }

    # Scenario: A byte-valid NBSP is not consumed by Lua's whitespace escape.
    # Purpose: New must request restoration; forged NONE/applied output must fail every consumer.
    It 'InterT84_NbspAfterZCannotProveZhTwSurvival' {
        $old = 'return {k={en="K",["zh-tw"]="TW"}}'
        $new = 'return {k={en="K",["zh-\z' + [char]0xA0 + 'tw"]="TW"}}'
        $document = Read-CoverageLua $new
        $document.sourceInventory.keyPaths | Should -Contain ('$.k.zh-' + [char]0xA0 + 'tw')
        $document.units[0].zhTwExpression | Should -BeNullOrEmpty
        $f = New-CoverageFixture $old $new
        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $w.units[0].action | Should -BeExactly 'RESTORE_OLD_ZH_TW'
        $w.units[0].changeType | Should -Not -Be 'unchanged'
        $path = Join-Path $f.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
        Copy-Item $path $raw
        # Suppress the required edit. Apply must reject the missing translation before writing.
        $w.units[0].action = 'NONE'
        $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
        Save-CoverageWorkset $w $f.OutputPath
        { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw '*OLD zh-tw survival failed*'
        # Restore the authentic decision, apply, then replace output by the original missing-key bytes.
        $w.units[0].action = 'RESTORE_OLD_ZH_TW'
        $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
        Save-CoverageWorkset $w $f.OutputPath
        $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru
        $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        [IO.File]::WriteAllText($path, $new)
        $w.apply.outputSha256 = (Get-FileHash $path).Hash.ToLowerInvariant()
        $w.apply.outputSize = ([IO.File]::ReadAllBytes($path)).Length
        Save-CoverageWorkset $w $f.OutputPath
        { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru } | Should -Throw '*OLD zh-tw survival failed*'
        { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw '*OLD zh-tw survival failed*'
        { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
            -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru } | Should -Throw '*OLD zh-tw survival failed*'
        (Get-FileHash $path).Hash | Should -BeExactly (Get-FileHash $raw).Hash
    }

    # Scenario: Legal ASCII whitespace escapes, newline pairs, and balanced long delimiters.
    # Purpose: All consumers must accept ordinary lexically valid documents with the compiler double.
    foreach ($testCase in @(
        @{ Case = 'all ASCII z whitespace'; Key = '"zh-\z' + " `t`r`n" + [char]11 + [char]12 + 'tw"'; Value = '"TW"'; Tail = '' }
        @{ Case = 'plain long comment'; Key = '"zh-tw"'; Value = '"TW"'; Tail = '--[[ note ]]' }
        @{ Case = 'equal long comment'; Key = '"zh-tw"'; Value = '"TW"'; Tail = '--[==[ note ]] ]=] ]==]' }
        @{ Case = 'long string'; Key = '"zh-tw"'; Value = '[[TW]]'; Tail = '' }
        @{ Case = 'equal long string'; Key = '"zh-tw"'; Value = '[==[TW]==]'; Tail = '' }
        @{ Case = 'CRLF long key'; Key = "[==[`r`nzh-tw]==]"; Value = '"TW"'; Tail = '' }
        @{ Case = 'escaped LF'; Key = '"zh-tw"'; Value = '"T\' + "`nW`""; Tail = '' }
        @{ Case = 'escaped CRLF'; Key = '"zh-tw"'; Value = '"T\' + "`r`nW`""; Tail = '' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_AcceptsValidLuaLexicalForms: $($testCase.Case)" -ForEach @($testCase) {
            $lua = 'return {k={en="K",[ ' + $Key + ' ]=' + $Value + '}} ' + $Tail
            (Read-CoverageLua $lua).units[0].zhTwExpression | Should -Not -BeNullOrEmpty
            $f = New-CoverageFixture $lua $lua
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'ready'
            $path = Join-Path $f.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
            Copy-Item $path $raw
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).editCount | Should -Be 0
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).idempotent | Should -BeTrue
            (& (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru).result | Should -BeExactly 'passed'
        }
    }

    # Scenario: Lua accepts LFCR pairs and bare CR even though the writer requires LF/CRLF files.
    # Purpose: Keep lexical acceptance separate from the existing writeback newline constraint.
    foreach ($testCase in @(
        @{ Case = 'long key LFCR'; Key = "[==[`n`rzh-tw]==]"; Value = '"TW"' }
        @{ Case = 'escaped LFCR value'; Key = '"zh-tw"'; Value = '"T\' + "`n`rW`"" }
        @{ Case = 'z bare CR'; Key = '"zh-\z' + "`rtw`""; Value = '"TW"' }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_AcceptsLuaNewlinesWithoutGrantingWriteback: $($testCase.Case)" -ForEach @($testCase) {
            $lua = 'return {k={en="K",[ ' + $Key + ' ]=' + $Value + '}}'
            $document = Read-CoverageLua $lua
            $document.documentBlockedReasons | Should -BeNullOrEmpty
            (Get-LocalizationSourceCoverage $document).keyPathsProven | Should -BeTrue
        }
    }

    # Scenario: A bare CR ends a line comment before an unfinished long comment.
    # Purpose: The lexer must not swallow the error up to EOF, independently of writer formatting.
    It 'UnitT88_BareCrEndsLineComments' {
        $lua = 'return {k={en="K",["zh-tw"]="TW"}} -- line' + "`r--[[ unfinished"
        $document = Read-CoverageLua $lua
        ($document.documentBlockedReasons -join ';') | Should -BeLike '*lexical_error_unterminated_long_comment*'
        (Get-LocalizationSourceCoverage $document).keyPathsProven | Should -BeFalse
    }

    # Scenario: Valid source evidence is followed by malformed, rehashed applied output.
    # Purpose: Repeated New/Apply and Receipt must lex OUTPUT, not trust its receipt digest.
    foreach ($testCase in @(
        @{ Tail = '--[[ unfinished'; Reason = 'lexical_error_unterminated_long_comment' }
        @{ Tail = '[==[ unfinished'; Reason = 'lexical_error_unterminated_long_string' }
        @{ Tail = '"unfinished'; Reason = 'lexical_error_unterminated_quoted_string' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_RejectsLexicalErrorsInRehashedOutput: $($testCase.Tail)" -ForEach @($testCase) {
            $lua = 'return {k={en="K",["zh-tw"]="TW"}}'
            $f = New-CoverageFixture $lua $lua
            $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $path = Join-Path $f.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
            Copy-Item $path $raw
            $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru
            [IO.File]::WriteAllText($path, ($lua + ' ' + $Tail))
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.apply.outputSha256 = (Get-FileHash $path).Hash.ToLowerInvariant()
            $w.apply.outputSize = ([IO.File]::ReadAllBytes($path)).Length
            Save-CoverageWorkset $w $f.OutputPath
            { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru } | Should -Throw "*coverage BLOCKED*${Reason}*"
            { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw "*coverage BLOCKED*${Reason}*"
            { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru } | Should -Throw "*coverage BLOCKED*${Reason}*"
            [IO.File]::ReadAllText($path) | Should -BeExactly ($lua + ' ' + $Tail)
        }
    }

    # Scenario: A named return table parses but another source cannot be safely attributed.
    # Purpose: Block partial coverage, even when at least one ordinary unit is recognized.
    foreach ($testCase in @(
        @{ Case = 'unconsumed source table'; Tail = 'local helper = { en = "Unconsumed", ["zh-tw"] = "既有" }'; Reason = '*uncovered_language_fields*' }
        @{ Case = 'unknown loop'; Tail = 'for k in pairs(runtime_list) do output["dynamic_"..k] = { en = k } end'; Reason = '*unproven_localization_units*' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksPartiallyUncoveredSources: $($testCase.Case)" -ForEach @($testCase) {
            $lua = 'local output = { known = { en = "Known", ["zh-tw"] = "已知" } }' + "`n" + $Tail + "`nreturn output"
            $f = New-CoverageFixture $lua $lua
            $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $result.status | Should -BeExactly 'blocked'
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.new.coverage.unitCount | Should -BeGreaterThan 0
            ($w.new.coverage.blockedReasons -join ',') | Should -BeLike $Reason
        }
    }

    # Scenario: Known keys are added, removed or changed in NEW.
    # Purpose: Retain the existing classifications and provide traceable survival dispositions.
    It 'InterT50_TracksNewChangedAndDeletedKeys' {
        $old = 'return { keep={en="Keep",["zh-tw"]="保留"}, gone={en="Gone",["zh-tw"]="刪除"}, change={en="Before",["zh-tw"]="舊譯"} }'
        $new = 'return { keep={en="Keep"}, added={en="Added"}, change={en="After",["zh-tw"]="舊譯"} }'
        $f = New-CoverageFixture $old $new
        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        @($w.units | Where-Object key -CEQ 'added').action | Should -BeExactly 'AI_REQUIRED'
        @($w.units | Where-Object key -CEQ 'change').action | Should -BeExactly 'AI_REQUIRED'
        @($w.new.zhTwSurvival | Where-Object key -CEQ 'gone').reason | Should -BeExactly 'deleted_in_new_source'
        @($w.new.zhTwSurvival | Where-Object key -CEQ 'change').reason | Should -BeExactly 'source_changed_requires_review'
    }

    # Scenario: One return-table field is opaque while its sibling is a proven language table.
    # Purpose: A partial named-table parse cannot silently omit a runtime source.
    It 'InterT45_BlocksAnOpaqueSiblingOfARecognizedTable' {
        $lua = 'return { known={en="Known",["zh-tw"]="已知"}, hidden=build_localization() }'
        $f = New-CoverageFixture $lua $lua
        (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
        $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        ($w.new.coverage.blockedReasons -join ',') | Should -BeLike '*unproven_source_fields*hidden*'
    }

    # Scenario: A source remains in both files but loses its provable language mapping in NEW.
    # Purpose: Do not misclassify a skipped source as an authorized key deletion.
    foreach ($testCase in @(
        @{ Case = 'named language'; Old = '{en="Hidden",["zh-tw"]="隱藏"}'; New = '{["zh-cn"]="隐藏"}' }
        @{ Case = 'unmapped positional'; Old = '{en="ES",["zh-tw"]="處"}'; New = '{"ES","刽"}' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksASourceThatWouldOtherwiseLookDeleted: $($testCase.Case)" -ForEach @($testCase) {
            $prefix = 'return { known={en="Known",["zh-tw"]="已知"}, hidden='
            $f = New-CoverageFixture ($prefix + $Old + '}') ($prefix + $New + '}')
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            @($w.new.coverage.unprovenFields | Where-Object key -CEQ 'hidden').reason | Should -BeExactly 'unmapped_language_table'
        }
    }

    # Scenario: Generated parents keep their own languages while a descendant loses its mapping.
    # Purpose: Reject the apparent child removal in both consumers, even with forged ready/applied status.
    foreach ($testCase in @(
        @{ Case = 'dynamic assignment'; Open = 'output.group = '; Close = '' }
        @{ Case = 'numeric generator'; Open = 'for i=1,2 do output[string.format("group_%s",i)] = '; Close = ' end' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksHiddenGeneratedDescendantsInApplyAndReceipt: $($testCase.Case)" -ForEach @($testCase) {
            $prefix = 'local output = {} ' + $Open + '{en="Group",["zh-tw"]="群組",hidden='
            $suffix = '}' + $Close + ' return output'
            $f = New-CoverageFixture ($prefix + '{en="Hidden",["zh-tw"]="隱藏"}' + $suffix) `
                ($prefix + '{["zh-cn"]="隐藏"}' + $suffix)
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.old.coverage.blockedReasons.Count | Should -Be 0
            @($w.new.coverage.unprovenFields | Where-Object key -CEQ 'hidden').reason | Should -BeExactly 'unmapped_language_table'
            Assert-CoverageConsumersBlocked $f 'unproven_source_fields: hidden'
        }
    }

    # Scenario: A localization parent replaces a translated child table with an opaque expression.
    # Purpose: Do not accept an apparent deletion in Apply or Receipt, including generated parents.
    foreach ($testCase in @(
        @{ Case = 'named table'; Open = 'return { group='; Close = '}' }
        @{ Case = 'dynamic assignment'; Open = 'local output = {} output.group='; Close = ' return output' }
        @{ Case = 'numeric generator'; Open = 'local output = {} for i=1,2 do output[string.format("group_%s",i)]='; Close = ' end return output' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksOpaqueChildrenOfLocalizationUnits: $($testCase.Case)" -ForEach @($testCase) {
            $prefix = $Open + '{en="Group",["zh-tw"]="群",hidden='
            $f = New-CoverageFixture ($prefix + '{en="Hidden",["zh-tw"]="隱藏"}}' + $Close) `
                ($prefix + 'build_localization()}' + $Close)
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.old.coverage.blockedReasons.Count | Should -Be 0
            @($w.new.coverage.unprovenFields | Where-Object key -CEQ 'hidden').reason | Should -BeExactly 'unproven_source_field'
            Assert-CoverageConsumersBlocked $f 'unproven_source_fields: hidden'
        }
    }

    # Scenario: A translated child becomes a literal-led expression with an unproven remainder.
    # Purpose: Both consumers must reject the complete value, including nested delimiters and table suffixes.
    foreach ($testCase in @(
        @{ Case = 'boolean and call'; Expression = 'true and build_localization()'; Separator = ',' }
        @{ Case = 'string concat call'; Expression = '"x" .. foo()'; Separator = ';' }
        @{ Case = 'nil or call'; Expression = 'nil or f()'; Separator = '' }
        @{ Case = 'number arithmetic'; Expression = '1 + g()'; Separator = ',' }
        @{ Case = 'nested call arguments'; Expression = 'true and build_localization({a=1;b={2,3}}, (f()))'; Separator = ';' }
        @{ Case = 'nested string operand'; Expression = '"x" .. ("y" .. foo())'; Separator = '' }
        @{ Case = 'table with suffix'; Expression = '{} or f()'; Separator = ',' }
        @{ Case = 'identifier operand'; Expression = 'false or runtime_value'; Separator = ';' }
        @{ Case = 'literal operators'; Expression = '1 + 2'; Separator = '' }
        @{ Case = 'number token with identifier'; Expression = '1..runtime_value'; Separator = ',' }
        @{ Case = 'generated boolean and call'; Expression = 'true and build_localization()'; Separator = ','; Generated = $true }
        @{ Case = 'generated string concat call'; Expression = '"x" .. foo()'; Separator = ';'; Generated = $true }
        @{ Case = 'generated nil or call'; Expression = 'nil or f()'; Separator = ''; Generated = $true }
        @{ Case = 'proven generator operand with call suffix'; Expression = '"x" .. tostring(i) .. foo()'; Separator = ','; Generated = $true }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksLiteralLedExpressionsInApplyAndReceipt: $($testCase.Case)" -ForEach @($testCase) {
            # Pester only defines optional -ForEach keys that are present; stay valid under Set-StrictMode.
            $isGenerated = [bool](Get-Variable -Name Generated -ValueOnly -ErrorAction Ignore)
            $open = if ($isGenerated) { 'local output={} for i=1,2 do output[string.format("group_%s",i)]=' } else { 'return { group=' }
            $close = if ($isGenerated) { ' end return output' } else { '}' }
            $prefix = $open + '{en="Group",["zh-tw"]="群",hidden='
            $tail = if ($Separator) { $Separator + 'after="meta"' } else { '' }
            $f = New-CoverageFixture ($prefix + '{en="Hidden",["zh-tw"]="隱藏"}' + $tail + '}' + $close) `
                ($prefix + $Expression + $tail + '}' + $close)
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.old.coverage.blockedReasons.Count | Should -Be 0
            if ($Case -ceq 'number token with identifier') {
                ($w.new.coverage.blockedReasons -join ';') | Should -BeLike '*lexical_error_invalid_or_unsupported_number*'
                Assert-CoverageConsumersBlocked $f 'lexical_error_invalid_or_unsupported_number'
            }
            else {
                @($w.new.coverage.unprovenFields | Where-Object key -CEQ 'hidden').reason | Should -BeExactly 'unproven_source_field'
                Assert-CoverageConsumersBlocked $f 'unproven_source_fields: hidden'
            }
        }
    }

    # Scenario: A localization parent also contains provable scalar metadata and a translated child.
    # Purpose: Retain supported literals, tables and language expressions when checking opaque siblings.
    It 'InterT51_AllowsLiteralChildrenOfLocalizationUnits' {
        $lua = 'return { group={en="Group".."!",["zh-tw"]="群".."！",label="meta",concat="a".."b",nested=("a" .. ("b" .. "c")),count=2,enabled=true,disabled=false,empty=nil,hidden={en="Hidden",["zh-tw"]="隱藏"}} }'
        $f = New-CoverageFixture $lua $lua
        (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'ready'
        $path = Join-Path $f.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
        Copy-Item $path $raw
        (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).editCount | Should -Be 0
        (& (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
            -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru).result | Should -BeExactly 'passed'
    }

    # Scenario: A translated child is replaced by a table with opaque positional values or computed keys.
    # Purpose: Neither Apply nor Receipt may interpret an unproven constructor as a proven deletion.
    foreach ($testCase in @(
        @{ Case = 'call'; Expression = '{f()}' }
        @{ Case = 'table call sugar'; Expression = '{f{}}' }
        @{ Case = 'string call sugar after literal'; Expression = '{1,f"str"}' }
        @{ Case = 'localization builder'; Expression = '{build_localization()}' }
        @{ Case = 'nested positional call'; Expression = '{1,{2,{f()}}}' }
        @{ Case = 'nested named call'; Expression = '{child={1,f{}}}' }
        @{ Case = 'identifier'; Expression = '{runtime_value}' }
        @{ Case = 'operator combination'; Expression = '{1 + g()}' }
        @{ Case = 'computed call key'; Expression = '{[f()]=1}' }
        @{ Case = 'computed table call key'; Expression = '{[f{}]=1}' }
        @{ Case = 'computed string call key'; Expression = '{[f"str"]=1}' }
        @{ Case = 'computed identifier key'; Expression = '{[runtime_key]=1}' }
        @{ Case = 'computed operator key'; Expression = '{[1 + g()]=1}' }
        @{ Case = 'nested computed key'; Expression = '{1,{[f()]=1}}' }
        @{ Case = 'computed table key with call'; Expression = '{[{f()}]=1}' }
        @{ Case = 'computed key with language-like field'; Expression = '{[{en=f()}]=1}' }
        @{ Case = 'positional language-like field'; Expression = '{{en=f()}}' }
        @{ Case = 'generated positional call'; Expression = '{f()}'; Generated = $true }
        @{ Case = 'generated computed key'; Expression = '{[f()]=1}'; Generated = $true }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksUnprovenTableElementsAndKeys: $($testCase.Case)" -ForEach @($testCase) {
            # Pester only defines optional -ForEach keys that are present; stay valid under Set-StrictMode.
            $isGenerated = [bool](Get-Variable -Name Generated -ValueOnly -ErrorAction Ignore)
            $open = if ($isGenerated) { 'local output={} for i=1,2 do output[string.format("group_%s",i)]=' } else { 'return { group=' }
            $close = if ($isGenerated) { ' end return output' } else { '}' }
            $prefix = $open + '{en="Group",["zh-tw"]="群組",hidden='
            $f = New-CoverageFixture ($prefix + '{en="Hidden",["zh-tw"]="隱藏"}}' + $close) `
                ($prefix + $Expression + '}' + $close)
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.old.coverage.blockedReasons.Count | Should -Be 0
            @($w.new.coverage.unprovenFields | Where-Object key -CEQ 'hidden').reason | Should -Contain 'unproven_source_field'
            Assert-CoverageConsumersBlocked $f 'unproven_source_fields'
        }
    }

    # Scenario: Metadata uses Lua fractional/exponent numerals, nested elements, and string literal keys.
    # Purpose: Accept complete literal expressions after whole-document lexical validation.
    foreach ($testCase in @(
        @{ Expression = '.5' }
        @{ Expression = '1e-3' }
        @{ Expression = '0x1p+2' }
        @{ Expression = '0x.8p-1' }
        @{ Expression = '{1,.5,1e-3,0x1p+2,true,false,nil,"a".."b",{2,{3}},["ab"]=4}' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_AllowsCompleteNumeralMetadata: $($testCase.Expression)" -ForEach @($testCase) {
            $lua = 'return { title={en="Title",["zh-tw"]="標題",metadata=' + $Expression + '} }'
            $f = New-CoverageFixture $lua $lua
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'ready'
            $path = Join-Path $f.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
            Copy-Item $path $raw
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).editCount | Should -Be 0
            (& (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru).result | Should -BeExactly 'passed'
            (Get-FileHash $path).Hash | Should -BeExactly (Get-FileHash $raw).Hash
        }
    }

    # Scenario: Numeric-looking expressions contain operators, incomplete exponents, or nonadjacent fragments.
    # Purpose: Joining lexer tokens must never erase trivia or accept just a valid numeric prefix.
    foreach ($testCase in @(
        @{ Expression = '1 + g()' }
        @{ Expression = '1 +' }
        @{ Expression = '1 .. f()' }
        @{ Expression = '1..f()' }
        @{ Expression = '1e-' }
        @{ Expression = '1e -3' }
        @{ Expression = '1e--[[gap]]-3' }
        @{ Expression = '. 5' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksNonliteralNumeralMetadata: $($testCase.Expression)" -ForEach @($testCase) {
            $lua = 'return { title={en="Title",["zh-tw"]="標題",metadata=' + $Expression + '} }'
            $f = New-CoverageFixture 'return { title={en="Title",["zh-tw"]="標題"} }' $lua
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
            $reason = if ($Expression -cin @('1..f()', '1e-', '1e -3', '1e--[[gap]]-3')) { 'lexical_error_invalid_or_unsupported_number' } else { 'unproven_source_fields' }
            Assert-CoverageConsumersBlocked $f $reason
        }
    }

    # Scenario: Every static and generated table reader participates in source-gap inventory.
    # Purpose: Prevent a new call site from silently opting out of complete coverage.
    It 'UnitT48_RequiresSourceGapsAtEveryTableReaderCall' {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $scripts 'LuaLocalizationScanner.psm1'), [ref]$null, [ref]$null)
        $calls = @($ast.FindAll({ param($node)
            $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -ceq 'Read-LuaTable'
        }, $true))
        $calls.Count | Should -BeGreaterThan 0
        foreach ($call in $calls) {
            @($call.CommandElements | Where-Object { $_ -is [Management.Automation.Language.CommandParameterAst] }).ParameterName |
                Should -Contain 'SourceGaps'
        }
    }

    # Scenario: Equivalent translations differ only in trivia between their Lua tokens.
    # Purpose: NONE classification, Apply, repeated Apply and Receipt use the same equivalence.
    foreach ($testCase in @(
        @{ Case = 'whitespace'; Expression = '"標".."題"' }
        @{ Case = 'block comment'; Expression = '"標" --[[ translator note ]] .. "題"' }
        @{ Case = 'line comment'; Expression = "`"標`" .. -- translator note`n `"題`"" }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_PreservesCanonicalTranslations: $($testCase.Case)" -ForEach @($testCase) {
            $old = 'return { title={en="Title",["zh-tw"]="標" .. "題"} }'
            $new = 'return { title={en="Title",["zh-tw"]=' + $Expression + '} }'
            $f = New-CoverageFixture $old $new
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'ready'
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.units[0].action | Should -BeExactly 'NONE'
            $path = Join-Path $f.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
            Copy-Item $path $raw
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).editCount | Should -Be 0
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).idempotent | Should -BeTrue
            (& (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru).result | Should -BeExactly 'passed'
            (Get-FileHash $path).Hash | Should -BeExactly (Get-FileHash $raw).Hash
            $oldDoc = Read-CoverageLua $old
            $changed = Read-CoverageLua ($new.Replace('"題"', '"替換"'))
            { Assert-LocalizationZhTwSurvival $oldDoc.units $oldDoc.units $changed.units } | Should -Throw '*lost its original translation*'
        }
    }

    # Scenario: Language-like variables precede a complete static localization table.
    # Purpose: Ignore variable statements while retaining coverage for actual table fields.
    foreach ($testCase in @(
        @{ Case = 'local en'; Prefix = 'local en = "unused"' }
        @{ Case = 'multiple locals'; Prefix = 'local other, en = nil, "unused"' }
        @{ Case = 'plain assignment'; Prefix = 'en = "unused"' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_IgnoresLanguageNamedVariables: $($testCase.Case)" -ForEach @($testCase) {
            $lua = $Prefix + ' return { title={en="Title",["zh-tw"]="標題"} }'
            $f = New-CoverageFixture $lua $lua
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'ready'
            $document = Read-CoverageLua $lua
            $document.sourceInventory.languageFieldsOutsideUnits.Count | Should -Be 0
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).editCount | Should -Be 0
        }
    }

    # Scenario: Unconsumed constructors and indexed language writes coexist with a valid accumulator.
    # Purpose: Narrowing variable detection must not hide real language fields.
    foreach ($testCase in @(
        @{ Case = 'named field'; Extra = 'local helper = { en = "Hidden" }' }
        @{ Case = 'bracket field'; Extra = 'local helper = { ["en"] = "Hidden" }' }
        @{ Case = 'indexed assignment'; Extra = 'helper["en"] = "Hidden"' }
        @{ Case = 'member assignment'; Extra = 'helper.en = "Hidden"' }
        @{ Case = 'nested field'; Extra = 'local helper = { nested = { en = "Hidden" } }' }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_StillInventoriesUnconsumedLanguageFields: $($testCase.Case)" -ForEach @($testCase) {
            $document = Read-CoverageLua ('local output = { title={en="Title",["zh-tw"]="標題"} } ' + $Extra + ' return output')
            $document.sourceInventory.languageFieldsOutsideUnits.Count | Should -Be 1
            (Get-LocalizationSourceCoverage $document).blockedReasons | Should -Contain 'uncovered_language_fields'
        }
    }

    # Scenario: Every helper call uses a real inline locale array, with no local locale binding.
    # Purpose: Restore the third column into inline arrays, including a migration from local lists.
    foreach ($testCase in @(
        @{ Case = 'OLD literal-local locales'; InlineOld = $false }
        @{ Case = 'OLD inline locales'; InlineOld = $true }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_RestoresInlineLocaleWriteback: $($testCase.Case)" -ForEach @($testCase) {
            $lua = $newLua -replace '(?m)^local (locale_order|common_order) = [^\r\n]+\r?\n', ''
            $lua = $lua.Replace('locale_order)', '{"en","zh-cn"})').Replace('common_order)', '{"en","zh-cn"})')
            $lua | Should -Not -Match 'locale_order|common_order'
            ([regex]::Matches($lua, 'generate_translation\([^\r\n]+\{"en","zh-cn"\}\)')).Count | Should -Be 3
            $old = $oldLua
            if ($InlineOld) {
                $old = $old -replace '(?m)^local (locale_order|common_order) = [^\r\n]+\r?\n', ''
                $old = $old.Replace('locale_order)', '{"en","zh-cn","zh-tw"})').Replace('common_order)', '{"en","zh-cn"})')
                $old | Should -Not -Match 'locale_order|common_order'
            }
            $f = New-CoverageFixture $old $lua
            $files = Assert-ReadyCoverageRoundTrip $f 8 -ApproveNewOption
            $output = [IO.File]::ReadAllText($files.path)
            $doc = Read-CoverageLua $output
            ($doc.units | Where-Object key -CEQ 'def_executioner').positionalZhTwValue | Should -BeExactly '處'
            ($doc.units | Where-Object key -CEQ 'highlight_shout').positionalZhTwValue | Should -BeExactly '吼'
            $invalid = $output -replace '(\{"en","zh-cn"),\s*"zh-tw"\}', '$1}'
            Assert-RehashedCoverageOutputBlocked $f $files $invalid 'generated_locale_length_mismatch'
        }
    }

    foreach ($testCase in @(
        @{ Case='number'; Locale='{"en",2}'; Extra=''; Reason='generated_locale_order_unproven' }
        @{ Case='nested table'; Locale='{"en",{"zh-cn"}}'; Extra=''; Reason='generated_locale_order_unproven' }
        @{ Case='varargs'; Locale='{"en",...}'; Extra=''; Reason='generated_locale_order_unproven' }
        @{ Case='call in table'; Locale='{"en",get_locale()}'; Extra=''; Reason='generated_locale_order_unproven' }
        @{ Case='concatenation in locale list'; Locale='{"en","zh-cn",1 .. "x"}'; Extra=''; Reason='generated_locale_order_unproven' }
        @{ Case='decoded duplicate'; Locale='{"en","\101n"}'; Extra=''; Reason='duplicate_generated_locale' }
        @{ Case='empty'; Locale='{}'; Extra=''; Reason='missing_en_source_expression' }
        @{ Case='width mismatch'; Locale='{"en","zh-cn","zh-tw","fr"}'; Extra=''; Reason='generated_locale_length_mismatch' }
        @{ Case='call makes list'; Locale='get_locales()'; Extra=''; Reason='unsupported_generated_localization_call' }
        @{ Case='shadowed helper'; Locale='{"en","zh-cn","zh-tw"}'; Extra='local generate_translation = false'; Reason='generated_helper_binding_unproven' }
        @{ Case='reassigned helper'; Locale='{"en","zh-cn","zh-tw"}'; Extra='generate_translation = function() end'; Reason='generated_helper_binding_unproven' }
        @{ Case='static metadata collision'; Locale='{"en","zh-cn","zh-tw"}'; Extra='locr.def_executioner = {metadata = true}'; Reason='inline_positional_key_collision' }
        @{ Case='opaque prelude callback'; Locale='{"en","zh-cn","zh-tw"}'; Extra='locr.extra = {en=f()}'; Reason='generated_prerequisite_opaque_expression' }
        @{ Case='conditional runtime sidecar'; Locale='{"en","zh-cn","zh-tw"}'; Extra='if my_lid.talents then generate_translation(my_lid.talents,"def_",nil,lid) end'; Reason='unsupported_generated_localization_call' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksUnprovenInlineLocaleCalls: $($testCase.Case)" -ForEach @($testCase) {
            $lua = $oldLua.Replace('generate_translation(def_abb,"def_","",locale_order)', "$Extra`ngenerate_translation(def_abb," + '"def_","",' + $Locale + ')')
            $f = New-CoverageFixture $oldLua $lua
            $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $result.status | Should -BeExactly 'blocked'
            $result.reason | Should -BeLike "*$Reason*"
            Assert-CoverageConsumersBlocked $f $Reason
        }
    }

    foreach ($testCase in @(
        @{ Case='missing row'; Replacement=''; Reason='differs from raw NEW: p_a' }
        @{ Case='changed zh-tw'; Replacement='a={"E","簡","錯"}'; Reason='differs from raw NEW zh-tw: p_a' }
        @{ Case='changed English'; Replacement='a={"Other","簡","正"}'; Reason='differs from raw NEW en: p_a' }
        @{ Case='added row'; Replacement='a={"E","簡","正"}, b={"E","簡","正"}'; Reason='differs from raw NEW: unexpected row' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_Rejects rehashed changes to newly generated inline rows: $($testCase.Case)" -ForEach @($testCase) {
            $old = ($oldLua -replace '\r\n', "`n") -creplace '(?ms)^for i = 1,4 do\n.*?^end\n.*?^return locr', 'return locr'
            $row = 'a={"E","簡","正"}'
            $generated = "local tbl={$row}`n" + 'generate_translation(tbl,"p_","",{"en","zh-cn","zh-tw"})' + "`n"
            $new = $old.Replace('return locr', $generated + 'return locr')
            $f = New-CoverageFixture $old $new
            $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $result.status | Should -BeExactly 'blocked'
            $result.reason | Should -BeLike '*p_a: generated_positional_locale_requires_review*'
            $path = Join-Path $f.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
            Copy-Item -LiteralPath $path -Destination $raw
            # Exercise the output proof even when the initial review gate is bypassed.
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.new.coverage.keyPathsProven | Should -BeTrue
            @($w.new.zhTwSurvival | Where-Object key -CEQ 'p_a').Count | Should -Be 0
            ($w.units | Where-Object key -CEQ 'p_a').action = 'NONE'
            $w.status = 'applied'
            $w.apply = New-CoverageTestReceipt $w $path
            Save-CoverageWorkset $w $f.OutputPath
            $output = if ($Replacement) { $new.Replace($row, $Replacement) } else { $new.Replace($generated, '') }
            $files = @{ path = $path; raw = $raw }
            Assert-RehashedCoverageOutputBlocked $f $files $output $Reason -CheckPending
        }
    }

    # Scenario: A clean positional round trip is followed by a rehashed change in French.
    # Purpose: Check that validation covers locales beyond the writeback target.
    It 'InterT65_RejectsARehashedPositionalChangeInAnAdditionalLocale' {
        $files = Restore-CoverageFixtureBaseline $roundTripBaselines.positional
        $lua = $roundTripSources.positional
        Assert-RehashedCoverageOutputBlocked $files.fixture $files ($lua.Replace('"F"', '"Autre"')) 'differs from raw NEW fr: p_a'
    }

    foreach ($testCase in @(
        @{ Case='row value'; From='{"ES","刽","處"}'; To='{1 .. "ES","刽","處"}'; Reason='generated_row_not_literal' }
        @{ Case='prefix'; From='"def_","",locale_order'; To='1 .. "def_","",locale_order'; Reason='unsupported_generated_localization_call' }
        @{ Case='suffix'; From='"def_","",locale_order'; To='"def_",1 .. "_suffix",locale_order'; Reason='unsupported_generated_localization_call' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_Blocks concatenation in positional generator prerequisites: $($testCase.Case)" -ForEach @($testCase) {
            $f = New-CoverageFixture $oldLua ($oldLua.Replace($From, $To))
            $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $result.status | Should -BeExactly 'blocked'
            $result.reason | Should -BeLike "*$Reason*"
            Assert-CoverageConsumersBlocked $f $Reason
        }
    }

    # Scenario: A map selects a nested source using either a relative or absolute path.
    # Purpose: Preserve exact evidence bytes and hashes within the map's containing directory.
    foreach ($testCase in @(
        @{ Absolute = $false }, @{ Absolute = $true }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_ReadsContainedDynamicEvidenceBytes: $($testCase.Absolute)" -ForEach @($testCase) {
            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path (Join-Path $root 'source') -Force
            $sourcePath = Join-Path $root 'source/mood_settings.lua'
            Copy-Item (Join-Path $fixtures 'mood_settings.lua') $sourcePath
            $mapPath = Join-Path $root 'map.json'
            $map = Get-Content (Join-Path $fixtures 'mood-map.json') -Raw | ConvertFrom-Json -AsHashtable
            $map.sourcePath = if ($Absolute) { $sourcePath } else { 'source/mood_settings.lua' }
            Save-CoverageWorkset $map $mapPath
            $evidence = Get-LocalizationDynamicListEvidence $mapPath
            $evidence.sourcePath | Should -BeExactly $sourcePath
            $evidence.sha256 | Should -BeExactly (Get-FileHash $mapPath).Hash.ToLowerInvariant()
            $evidence.sourceSha256 | Should -BeExactly (Get-FileHash $sourcePath).Hash.ToLowerInvariant()
            $evidence.rows.Count | Should -Be 2
        }
    }

    # Scenario: Untrusted JSON points to a source beyond the selected map directory.
    # Purpose: Reject traversal and absolute sibling-prefix escapes before parsing source bytes.
    foreach ($testCase in @(
        @{ Absolute = $false }, @{ Absolute = $true }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_RejectsDynamicSourceRootEscape: $($testCase.Absolute)" -ForEach @($testCase) {
            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $mapRoot = Join-Path $root 'map'
            $outside = Join-Path $root 'map-other'
            $null = New-Item -ItemType Directory -Path $mapRoot, $outside -Force
            $sourcePath = Join-Path $outside 'mood_settings.lua'
            [IO.File]::WriteAllText($sourcePath, 'must not be parsed')
            $mapPath = Join-Path $mapRoot 'map.json'
            $map = @{ schemaVersion = 1; entries = @{}; sourcePath = if ($Absolute) { $sourcePath } else { '../map-other/mood_settings.lua' } }
            Save-CoverageWorkset $map $mapPath
            { Get-LocalizationDynamicListEvidence $mapPath } | Should -Throw '*Path escapes its containing root*'
        }
    }

    # Scenario: A directory link redirects the map or its otherwise-contained source.
    # Purpose: Exercise physical path checks for both reads, also when reopening recorded evidence.
    foreach ($testCase in @(
        @{ LinkedInput = 'map' }, @{ LinkedInput = 'source' }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_RejectsDynamicEvidenceReparseAncestors: $($testCase.LinkedInput)" -ForEach @($testCase) {
            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $outside = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path $root, $outside -Force
            $link = Join-Path $root 'redirect'
            $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
            $null = New-Item -ItemType $linkType -Path $link -Target $outside
            try {
                Copy-Item (Join-Path $fixtures 'mood_settings.lua') (Join-Path $outside 'mood_settings.lua')
                $map = Get-Content (Join-Path $fixtures 'mood-map.json') -Raw | ConvertFrom-Json -AsHashtable
                $mapPath = if ($LinkedInput -ceq 'map') { Join-Path $link 'map.json' } else { Join-Path $root 'map.json' }
                if ($LinkedInput -ceq 'source') { $map.sourcePath = 'redirect/mood_settings.lua' }
                Save-CoverageWorkset $map $mapPath
                { Get-LocalizationDynamicListEvidence $mapPath } | Should -Throw "*Dynamic list $LinkedInput path contains a symlink or reparse point*"
                $recorded = @{ version = 2; dynamicList = @{ path = $mapPath } }
                { Assert-LocalizationSourceCoverage -Recorded $recorded -Document @{} -Side 'NEW' } |
                    Should -Throw "*Dynamic list $LinkedInput path contains a symlink or reparse point*"
            }
            finally { Remove-Item -LiteralPath $link -Force }
        }
    }

    # Scenario: A game list contains a mood absent from the mapping, or the entire mapping is unavailable.
    # Purpose: Never accept an English runtime fallback as complete dynamic localization coverage.
    foreach ($testCase in @(
        @{ Case = 'no mapping'; Mutation = 'none'; Reason = '*dynamic_entries_uncovered*' }
        @{ Case = 'single loop iterator'; Mutation = 'single'; Reason = '*dynamic_entries_uncovered*' }
        @{ Case = 'new game mood'; Mutation = 'add'; Reason = '*dynamic_list_mapping_incomplete*new_mood*' }
        @{ Case = 'missing mapping'; Mutation = 'remove'; Reason = '*dynamic_list_mapping_incomplete*knocked_down*' }
        @{ Case = 'removed game mood'; Mutation = 'delete'; Reason = '*dynamic_list_mapping_incomplete*knocked_down*' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksMoodGapsAndListsCandidates: $($testCase.Case)" -ForEach @($testCase) {
            $lua = [IO.File]::ReadAllText((Join-Path $fixtures 'vfx_swapper.lua'))
            if ($Mutation -ceq 'single') { $lua = $lua.Replace('for mood_type, _', 'for mood_type') }
            $f = New-CoverageFixture $lua $lua
            $mapPath = Join-Path $f.RepositoryRoot 'mood-map.json'
            Copy-Item (Join-Path $fixtures 'mood-map.json') $mapPath
            $sourcePath = Join-Path $f.RepositoryRoot 'mood_settings.lua'
            Copy-Item (Join-Path $fixtures 'mood_settings.lua') $sourcePath
            if ($Mutation -ceq 'add') { [IO.File]::WriteAllText($sourcePath, [IO.File]::ReadAllText($sourcePath).Replace('knocked_down = 1', 'new_mood = 3, knocked_down = 1')) }
            if ($Mutation -ceq 'delete') { [IO.File]::WriteAllText($sourcePath, [IO.File]::ReadAllText($sourcePath).Replace('knocked_down = 1, ', '')) }
            if ($Mutation -ceq 'remove') {
                $map = Get-Content $mapPath -Raw | ConvertFrom-Json -AsHashtable
                $map.entries.Remove('knocked_down'); Save-CoverageWorkset $map $mapPath
            }
            if ($Mutation -cnotin @('none', 'single')) { $f.DynamicListMapPath = $mapPath }
            $generated = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $generated.status | Should -BeExactly 'blocked'
            $generated.reason | Should -BeLike $Reason
            $repeated = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $repeated.idempotent | Should -BeTrue
            $repeated.reason | Should -BeExactly $generated.reason
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            ($w.new.coverage.blockedReasons -join ';') | Should -BeLike $Reason
            { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw '*Blocked localization workset*'
        }
    }

    # Scenario: The real mood loop has an exact source-list/name-map match for every runtime key.
    # Purpose: Record currently blocked writeback: complete candidates do not supply writable zh-tw output.
    It 'InterT61_CurrentlyBlocksMoodWritebackDespiteCompleteMapping' {
        $lua = [IO.File]::ReadAllText((Join-Path $fixtures 'vfx_swapper.lua'))
        $f = New-CoverageFixture $lua $lua
        $mapPath = Join-Path $f.RepositoryRoot 'mood-map.json'
        $sourcePath = Join-Path $f.RepositoryRoot 'mood_settings.lua'
        Copy-Item (Join-Path $fixtures 'mood-map.json') $mapPath
        Copy-Item (Join-Path $fixtures 'mood_settings.lua') $sourcePath
        $f.DynamicListMapPath = $mapPath
        $generated = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $generated.status | Should -BeExactly 'blocked'
        $repeated = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $repeated.idempotent | Should -BeTrue
        $repeated.reason | Should -BeExactly $generated.reason
        $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $coverage = $w.new.coverage
        $coverage.blockedReasons.Count | Should -Be 2
        $coverage.blockedReasons | Should -Contain 'uncovered_language_fields'
        $coverage.blockedReasons | Should -Contain 'dynamic_candidates_require_review: hide_mood_vfx_* has English-only runtime output'
        $coverage.uncoveredLanguageFields.Count | Should -Be 1
        $coverage.uncoveredLanguageFields[0].language | Should -BeExactly 'en'
        $coverage.dynamicList.sourcePath | Should -BeExactly $sourcePath
        $coverage.dynamicList.missingNames.Count | Should -Be 0
        $coverage.dynamicList.extraNames.Count | Should -Be 0
        $coverage.dynamicEntryCount | Should -Be 2
        $coverage.dynamicList.rows.Count | Should -Be 2
        $expected = [ordered]@{ knocked_down = '倒地'; zealot_combat_ability_dash = '有信者之怒' }
        foreach ($name in $expected.Keys) {
            $rows = @($coverage.dynamicList.rows | Where-Object name -CEQ $name)
            $rows.Count | Should -Be 1
            $rows[0].key | Should -BeExactly ('hide_mood_vfx_' + $name)
            $rows[0].source | Should -BeExactly ('Disable ' + $name.Replace('_', ' '))
            $rows[0].candidateZhTw | Should -BeExactly $expected[$name]
            $rows[0].reviewStatus | Should -BeExactly 'pending'
        }
        @($w.units | Where-Object key -Like 'hide_mood_vfx_*').Count | Should -Be 0
        Assert-CoverageConsumersBlocked $f 'dynamic_candidates_require_review'
    }

    foreach ($testCase in @(
        @{ SourceForm='literal table' }
        @{ SourceForm='Darktide enum' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_RestoresOneMoodNameWithoutInstallingCandidates: $($testCase.SourceForm)" -ForEach @($testCase) {
            $old = [IO.File]::ReadAllText((Join-Path $fixtures 'vfx_swapper.localized.lua'))
            $new = $old.Replace('"被擊倒"', '"倒下"')
            if ($SourceForm -ceq 'Darktide enum') { $new = $new.Replace('or label),', 'or label)') }
            $f = New-CoverageFixture $old $new
            Add-MoodEvidence $f
            if ($SourceForm -ceq 'Darktide enum') {
                [IO.File]::WriteAllText((Join-Path $f.RepositoryRoot 'mood_settings.lua'),
                    'return { mood_types = table.enum("knocked_down", "zealot_combat_ability_dash") }')
            }
            $files = Assert-ReadyCoverageRoundTrip $f 1
            $output = [IO.File]::ReadAllText($files.path)
            $output | Should -BeExactly $new.Replace('"倒下"', '"被擊倒"')
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.new.coverage.moodExtraNames | Should -Be @('inactive_mood')
            $w.new.coverage.dynamicList.rows[0].candidateZhTw | Should -BeExactly '倒地'
            $w.new.coverage.dynamicList.rows[0].reviewStatus | Should -BeExactly 'pending'
            $moods = @($w.units | Where-Object key -CLike 'hide_mood_vfx_*')
            $moods.Count | Should -Be 2
            $moods[0].new.zhTwExpression.constantValue | Should -BeExactly '停用 倒下'
            $moods[1].new.zhTwExpression.constantValue | Should -BeExactly '停用 有信者之怒'
            $moods[1].new.sourceExpression.constantValue | Should -BeExactly 'Disable zealot combat ability dash'
            @($w.new.zhTwSurvival | Where-Object { $_.key -clike 'hide_mood_vfx_*' -and $_.reason -ceq 'preserve_old_zh_tw' }).Count | Should -Be 2
            Assert-RehashedCoverageOutputBlocked $f $files ($output.Replace('"被擊倒"', '"偽造"')) 'unchanged source lost its original translation'
        }
    }

    It 'InterT900_Exposes caller-supplied provenance while restoring LF into CRLF' {
        $old = [IO.File]::ReadAllText((Join-Path $fixtures 'vfx_swapper.localized.lua')) -replace '\r\n', "`n"
        $new = $old.Replace('"被擊倒"', '"新"').Replace("`n", "`r`n")
        $old = $old.Replace('"被擊倒"', "[[舊`n名稱]]")
        $f = New-CoverageFixture $old $new
        Add-MoodEvidence $f
        $review = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $review.moodListProvenance | Should -BeExactly 'caller-supplied, not runtime-bound'
        $files = Assert-ReadyCoverageRoundTrip $f 1
        $output = [IO.File]::ReadAllText($files.path)
        $output | Should -BeExactly $new.Replace('"新"', "[[舊`r`n名稱]]")
        $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $w.old.coverage.moodListProvenance | Should -BeExactly 'caller-supplied, not runtime-bound'
        $w.new.coverage.moodListProvenance | Should -BeExactly 'caller-supplied, not runtime-bound'
        $review = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $review.moodListProvenance | Should -BeExactly 'caller-supplied, not runtime-bound'
        $scanned = Get-LuaLocalizationDocument -Path $files.path -SourceId coverage -MoodNames @('knocked_down', 'zealot_combat_ability_dash')
        ($scanned.units | Where-Object key -CEQ 'hide_mood_vfx_knocked_down').zhTwExpression.constantValue | Should -BeExactly "停用 舊`n名稱"

        $w.new.coverage.moodListProvenance = 'runtime-bound'
        $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
        Save-CoverageWorkset $w $f.OutputPath
        Assert-RehashedCoverageOutputBlocked $f $files $output 'coverage differs from independently scanned NEW bytes'
    }

    foreach ($testCase in @(
        @{ Character = 'U+00AD'; CodePoint = 0x00AD }
        @{ Character = 'U+200B'; CodePoint = 0x200B }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_Proves PowerShell collation differs from ordinal Lua strings: $($testCase.Character)" -ForEach @($testCase) {
            $ignorable = [string][char]$CodePoint
            foreach ($pair in @(@("ta${ignorable}ble", 'table'), @("zh-${ignorable}tw", 'zh-tw'), @("${ignorable}舊", '舊'))) {
                ($pair[0] -ceq $pair[1]) | Should -BeTrue
                [string]::Equals($pair[0], $pair[1], [StringComparison]::Ordinal) | Should -BeFalse
            }

        }
    }

    foreach ($testCase in @(
        @{ Character = 'U+00AD'; CodePoint = 0x00AD }
        @{ Character = 'U+200B'; CodePoint = 0x200B }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_Blocks a confusable positional helper at every consumer: $($testCase.Character)" -ForEach @($testCase) {
            $valid = $oldLua.Replace('generate_translation(common,nil,nil,common_order)', '')
            $clean = New-CoverageFixture $valid $valid
            $null = Assert-ReadyCoverageRoundTrip $clean 0
            $guard = $valid.Replace('~= "table"', ('~= "ta' + [char]$CodePoint + 'ble"'))
            $f = New-CoverageFixture $valid $guard
            $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $result.status | Should -BeExactly 'blocked'
            $result.reason | Should -BeLike '*unsupported_generated_localization_key*'
            Assert-CoverageConsumersBlocked $f 'unsupported_generated_localization_key'
        }
    }

    foreach ($testCase in @(
        @{ Escape = '\194\173' }
        @{ Escape = '\226\128\139' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_Restores an exact named locale alongside a confusable locale: $($testCase.Escape)" -ForEach @($testCase) {
            $old = 'return { title = { en = "Title", ["zh-tw"] = "正" } }'
            $new = $old.Replace('zh-tw', ('zh-' + $Escape + 'tw'))
            $f = New-CoverageFixture $old $new
            $files = Assert-ReadyCoverageRoundTrip $f 1
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.units[0].new.zhTwExpression | Should -BeNullOrEmpty
            $w.units[0].changeType | Should -BeExactly 'zh_tw_only_changed'
            Assert-RehashedCoverageOutputBlocked $f $files $new 'missing translation or unproven output'
        }
    }

    foreach ($testCase in @(
        @{ Escape = '\194\173' }
        @{ Escape = '\226\128\139' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_Classifies an ignorable Lua mood byte as a translation change: $($testCase.Escape)" -ForEach @($testCase) {
            $mood = [IO.File]::ReadAllText((Join-Path $fixtures 'vfx_swapper.localized.lua'))
            $old = $mood.Replace('"被擊倒"', ('"' + $Escape + '舊"'))
            $new = $mood.Replace('"被擊倒"', '"舊"')
            $f = New-CoverageFixture $old $new
            Add-MoodEvidence $f
            $files = Assert-ReadyCoverageRoundTrip $f 1
            [IO.File]::ReadAllText($files.path) | Should -BeExactly $old
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            ($w.units | Where-Object key -CEQ 'hide_mood_vfx_knocked_down').changeType | Should -BeExactly 'zh_tw_only_changed'
            Assert-RehashedCoverageOutputBlocked $f $files $new 'unchanged source lost its original translation'
        }
    }

    It 'InterT901_Keeps ordinally distinct named unit IDs in the Apply inventory' {
        $lua = 'return { title={en="Title",["zh-tw"]="正"}, ["ti\194\173tle"]={en="Other",["zh-tw"]="異"} }'
        $f = New-CoverageFixture $lua $lua
        $files = Assert-ReadyCoverageRoundTrip $f 0
        $w = Get-Content -LiteralPath $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $w.units.Count | Should -Be 2
        [string]::Equals($w.units[0].unitId, $w.units[1].unitId) | Should -BeFalse
        $w.units = @($w.units[0])
        $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
        $w.apply = New-CoverageTestReceipt $w $files.path
        Save-CoverageWorkset $w $f.OutputPath
        { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } |
            Should -Throw '*unit inventory mismatch*'
    }

    # Scenario: An applied workset is rehashed after a change in a named, positional, or mood unit.
    # Purpose: Require every consumer to reconstruct proof of the exact output.
    foreach ($testCase in @(
        foreach ($family in @('named', 'positional', 'mood')) {
            foreach ($change in @('extra key', 'removed key', 'changed value')) {
                @{ Family = $family; Change = $change }
            }
        }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_RejectsRehashedOutputDifferencesAtEveryReceiptConsumer: $($testCase.Family) / $($testCase.Change)" -ForEach @($testCase) {
            $lua = $roundTripSources[$Family]
            $reason = 'differs from the deterministic edit plan'
            switch ($Family) {
                'named' {
                    $from = 'k={en="K",["zh-tw"]="正"}, '
                    $to = switch ($Change) {
                        'extra key' { $from + 'extra={en="Other",["zh-tw"]="多"}, ' }
                        'removed key' { $reason = 'missing translation or unproven output'; '' }
                        'changed value' { $from.Replace('"K"', '"Other"') }
                    }
                }
                'positional' {
                    $from = 'a={"E","簡","正","F"}'
                    $to = switch ($Change) {
                        'extra key' { $reason = 'unexpected row'; $from + ', b={"E","簡","正","F"}' }
                        'removed key' { $reason = 'missing translation or unproven output'; '' }
                        'changed value' { $reason = 'differs from raw NEW fr'; $from.Replace('"F"', '"Other"') }
                    }
                }
                'mood' {
                    switch ($Change) {
                        'extra key' {
                            $from = 'return localizations'
                            $to = 'localizations["hide_mood_vfx_extra"] = { en = "Extra", ["zh-tw"] = "多" }' + "`n" + $from
                        }
                        'removed key' {
                            $reason = 'Dynamic mood output differs from raw NEW'
                            $start = $lua.IndexOf('local MoodSettings', [StringComparison]::Ordinal)
                            $end = $lua.IndexOf('return localizations', [StringComparison]::Ordinal)
                            $from = $lua.Substring($start, $end - $start)
                            $to = ''
                        }
                        'changed value' {
                            $reason = 'unchanged source lost its original translation'
                            $from = '"被擊倒"'
                            $to = '"錯"'
                        }
                    }
                }
            }
            $files = Restore-CoverageFixtureBaseline $roundTripBaselines[$Family]
            if ($Family -eq 'mood') { Add-MoodEvidence $files.fixture }
            Assert-RehashedCoverageOutputBlocked $files.fixture $files ($lua.Replace($from, $to)) $reason -CheckPending
        }
    }

    foreach ($testCase in @(
        @{ Spelling = 'LF'; Newline = "`n" }
        @{ Spelling = 'CR'; Newline = "`r" }
        @{ Spelling = 'CRLF'; Newline = "`r`n" }
        @{ Spelling = 'LFCR'; Newline = "`n`r" }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_Restores one Lua newline from $($testCase.Spelling)" -ForEach @($testCase) {
            $lua = [IO.File]::ReadAllText((Join-Path $fixtures 'vfx_swapper.localized.lua')) -replace '\r\n', "`n"
            $old = $lua.Replace('"被擊倒"', "[[舊${Newline}名]]")
            $new = $lua.Replace('"被擊倒"', '"新"')
            $f = New-CoverageFixture $old $new
            Add-MoodEvidence $f
            $files = Assert-ReadyCoverageRoundTrip $f 1
            [IO.File]::ReadAllText($files.path) | Should -BeExactly $new.Replace('"新"', "[[舊`n名]]")
            $scanned = Get-LuaLocalizationDocument -Path $files.path -SourceId coverage -MoodNames @('knocked_down', 'zealot_combat_ability_dash')
            ($scanned.units | Where-Object key -CEQ 'hide_mood_vfx_knocked_down').zhTwExpression.constantValue | Should -BeExactly "停用 舊`n名"
            Assert-RehashedCoverageOutputBlocked $f $files ($new.Replace('"新"', "[[舊`n`n名]]")) 'unchanged source lost its original translation'
        }
    }

    foreach ($testCase in @(
        @{ Case='missing name'; From='knocked_down = "被擊倒",'; To=''; Reason='dynamic_mood_name_missing' }
        @{ Case='empty name'; From='"被擊倒"'; To='""'; Reason='dynamic_mood_name_value_unproven' }
        @{ Case='blank name'; From='"被擊倒"'; To='" \t"'; Reason='dynamic_mood_name_value_unproven' }
        @{ Case='number name'; From='"被擊倒"'; To='3'; Reason='dynamic_mood_name_value_unproven' }
        @{ Case='nil name'; From='"被擊倒"'; To='nil'; Reason='dynamic_mood_name_value_unproven' }
        @{ Case='computed name'; From='"被擊倒"'; To='"被" .. "擊倒"'; Reason='dynamic_mood_name_value_unproven' }
        @{ Case='duplicate decoded name'; From='knocked_down = "被擊倒",'; To='knocked_down = "被擊倒", ["\107nocked_down"] = "其他",'; Reason='dynamic_mood_name_duplicate' }
        @{ Case='extra body statement'; From='local label ='; To='local unused = 1; local label ='; Reason='dynamic_mood_loop_unproven' }
        @{ Case='different gsub'; From='"_", " "'; To='"_", "-"'; Reason='dynamic_mood_loop_unproven' }
        @{ Case='different English prefix'; From='"Disable "'; To='"Hide "'; Reason='dynamic_mood_loop_unproven' }
        @{ Case='different key prefix'; From='"hide_mood_vfx_"'; To='"other_mood_"'; Reason='dynamic_mood_loop_unproven' }
        @{ Case='different zh-tw prefix'; From='"停用 "'; To='"關閉 "'; Reason='dynamic_mood_loop_unproven' }
        @{ Case='reordered fields'; From='en = "Disable " .. label,'; To='["zh-tw"] = "停用 " .. (mood_names_zh_tw[mood_type] or label), en = "Disable " .. label,'; Reason='dynamic_mood_loop_unproven' }
        @{ Case='shadowed pairs'; From='local MoodSettings'; To='local pairs = false; local MoodSettings'; Reason='document_prerequisite_shadowed: pairs' }
        @{ Case='shadowed string'; From='local MoodSettings'; To='local string = false; local MoodSettings'; Reason='document_prerequisite_shadowed: string' }
        @{ Case='shadowed MoodSettings'; From='for mood_type'; To='local MoodSettings = {mood_types={}}; for mood_type'; Reason='dynamic_mood_loop_unproven' }
        @{ Case='mutated names'; From='for mood_type'; To='mood_names_zh_tw.knocked_down = "替換"; for mood_type'; Reason='dynamic_mood_name_table_unproven' }
        @{ Case='key collision'; From='for mood_type'; To='localizations.hide_mood_vfx_knocked_down = { metadata = true }; for mood_type'; Reason='dynamic_mood_key_collision' }
        @{ Case='opaque prelude callback'; From='en = "VFX Swapper"'; To='en = f()'; Reason='generated_prerequisite_opaque_expression' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksUnprovenLocalizedMoodLoop: $($testCase.Case)" -ForEach @($testCase) {
            $lua = [IO.File]::ReadAllText((Join-Path $fixtures 'vfx_swapper.localized.lua'))
            $new = $lua.Replace($From, $To)
            if ($Case -ceq 'reordered fields') {
                $new = $new -replace '(?m)^\s*\["zh-tw"\] = "停用 " \.\. \(mood_names_zh_tw\[mood_type\] or label\),\r?\n', ''
            }
            $f = New-CoverageFixture $lua $new
            Add-MoodEvidence $f
            $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $result.status | Should -BeExactly 'blocked'
            $result.reason | Should -BeLike "*$Reason*"
            Assert-CoverageConsumersBlocked $f $Reason
        }
    }

    # SYP-832 R5: VFX Swapper 678 places a fixed zh-cn field between en and zh-tw.
    $script:moodZhCnEnglish = 'en = "Disable " .. label,'
    $script:moodZhCnField = '["zh-cn"] = "禁用" .. label,'
    foreach ($testCase in @(
        @{ TrailingComma = $true }
        @{ TrailingComma = $false }
    )) {
        $testCaseNumber++
        It "InterT832R5_${testCaseNumber}_RestoresMoodNameWithUpstreamZhCnField: trailing comma $($testCase.TrailingComma)" -ForEach @($testCase) {
            $lua = [IO.File]::ReadAllText((Join-Path $fixtures 'vfx_swapper.localized.lua'))
            $lua = $lua.Replace($moodZhCnEnglish, "$moodZhCnEnglish`n        $moodZhCnField")
            if (-not $TrailingComma) { $lua = $lua.Replace('or label),', 'or label)') }
            $new = $lua.Replace('"被擊倒"', '"倒下"')
            $f = New-CoverageFixture $lua $new
            Add-MoodEvidence $f
            $files = Assert-ReadyCoverageRoundTrip $f 1
            $output = [IO.File]::ReadAllText($files.path)
            # Only the OLD name literal is restored; the zh-cn field is never written.
            $output | Should -BeExactly $new.Replace('"倒下"', '"被擊倒"')
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $moods = @($w.units | Where-Object key -CLike 'hide_mood_vfx_*')
            $moods.Count | Should -Be 2
            $moods[0].new.sourceExpression.constantValue | Should -BeExactly 'Disable knocked down'
            $moods[0].new.zhTwExpression.constantValue | Should -BeExactly '停用 倒下'
            @($w.new.zhTwSurvival | Where-Object { $_.key -clike 'hide_mood_vfx_*' -and $_.reason -ceq 'preserve_old_zh_tw' }).Count | Should -Be 2
            Assert-RehashedCoverageOutputBlocked $f $files ($output.Replace('"被擊倒"', '"偽造"')) 'unchanged source lost its original translation'
        }
    }

    foreach ($testCase in @(
        @{ Case='different zh-cn text'; Field='["zh-cn"] = "关闭" .. label,' }
        @{ Case='zh-cn without label'; Field='["zh-cn"] = "禁用",' }
        @{ Case='zh-cn reads the zh-tw names'; Field='["zh-cn"] = "禁用" .. (mood_names_zh_tw[mood_type] or label),' }
        @{ Case='zh-cn under another key'; Field='["zh-hk"] = "禁用" .. label,' }
        @{ Case='zh-cn as a name key'; Field='zh_cn = "禁用" .. label,' }
        @{ Case='duplicated zh-cn field'; Field='["zh-cn"] = "禁用" .. label, ["zh-cn"] = "禁用" .. label,' }
        @{ Case='zh-cn after zh-tw'; Field='' }
        @{ Case='zh-cn before en'; Field='' }
    )) {
        $testCaseNumber++
        It "InterT832R5_${testCaseNumber}_BlocksUnprovenZhCnMoodField: $($testCase.Case)" -ForEach @($testCase) {
            $lua = [IO.File]::ReadAllText((Join-Path $fixtures 'vfx_swapper.localized.lua'))
            $zhTw = '["zh-tw"] = "停用 " .. (mood_names_zh_tw[mood_type] or label),'
            $new = switch ($Case) {
                'zh-cn after zh-tw' { $lua.Replace($zhTw, "$zhTw $moodZhCnField") }
                'zh-cn before en' { $lua.Replace($moodZhCnEnglish, "$moodZhCnField $moodZhCnEnglish") }
                default { $lua.Replace($moodZhCnEnglish, "$moodZhCnEnglish $Field") }
            }
            $new | Should -Not -BeExactly $lua
            $f = New-CoverageFixture $lua $new
            Add-MoodEvidence $f
            $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $result.status | Should -BeExactly 'blocked'
            $result.reason | Should -BeLike '*dynamic_mood_loop_unproven*'
            Assert-CoverageConsumersBlocked $f 'dynamic_mood_loop_unproven'
        }
    }

    foreach ($testCase in @(
        @{ Case='missing'; Lua=''; Reason='dynamic_list_source_missing' }
        @{ Case='computed list'; Lua='return { mood_types = get_moods() }'; Reason='dynamic_list_source_unproven' }
        @{ Case='computed value'; Lua='return { mood_types = {knocked_down=3-1} }'; Reason='dynamic_list_source_unproven' }
        @{ Case='discarded table'; Lua='local unused={mood_types={knocked_down=true}}; return {}'; Reason='dynamic_list_source_unproven' }
        @{ Case='enum trailing comma'; Lua='return { mood_types = table.enum("knocked_down",) }'; Reason='dynamic_list_source_unproven' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksUnprovenMoodListSource: $($testCase.Case)" -ForEach @($testCase) {
            $localized = [IO.File]::ReadAllText((Join-Path $fixtures 'vfx_swapper.localized.lua'))
            $f = New-CoverageFixture $localized $localized
            Add-MoodEvidence $f
            $source = Join-Path $f.RepositoryRoot 'mood_settings.lua'
            if ($Lua) { [IO.File]::WriteAllText($source, $Lua) } else { Remove-Item -LiteralPath $source }
            $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $result.status | Should -BeExactly 'blocked'
            $result.reason | Should -BeLike "*$Reason*"
            Assert-CoverageConsumersBlocked $f $Reason
        }
    }

    # Scenario: An escaped final LF is part of a decoded mood key in either list form.
    # Purpose: The complete key must satisfy the mood grammar before expansion.
    foreach ($testCase in @(
        @{ Lua = 'return { mood_types = table.enum("x\n") }' }
        @{ Lua = 'return { mood_types = { ["x\n"] = true } }' }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_RejectsFinalLfInDecodedMoodKeys: $($testCase.Lua)" -ForEach @($testCase) {
            { Get-LuaMoodListKeys -Bytes ([Text.Encoding]::UTF8.GetBytes($Lua)) } |
                Should -Throw '*dynamic_list_source_unproven: invalid*mood*'
        }
    }

    foreach ($testCase in @(
        @{ ChangedFile='mood_settings.lua' }
        @{ ChangedFile='mood-map.json' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksSwappedMoodEvidenceEvenWithRehashedWorkset: $($testCase.ChangedFile)" -ForEach @($testCase) {
            $lua = $roundTripSources.mood
            $files = Restore-CoverageFixtureBaseline $roundTripBaselines.mood
            $f = $files.fixture
            Add-MoodEvidence $f
            $evidencePath = Join-Path $f.RepositoryRoot $ChangedFile
            [IO.File]::AppendAllText($evidencePath, " `n")
            Assert-RehashedCoverageOutputBlocked $f $files $lua 'dynamic_list_evidence_hash_mismatch'
        }
    }

    It 'InterT97_AcceptsConstantNumericConcatenationAndRejectsRehashedNonconstantOutput' {
        $lua = 'return {metadata=1 .. "x", group={label=2 .. "y"}, k={en=("Slot " .. 0007) .. "/" .. 99999999999999,["zh-tw"]="保"}}'
        $f = New-CoverageFixture $lua $lua
        $files = Assert-ReadyCoverageRoundTrip $f 0
        (Read-CoverageLua $lua).units[0].sourceExpression.constantValue | Should -BeExactly 'Slot 7/99999999999999'
        Assert-RehashedCoverageOutputBlocked $f $files ($lua.Replace('1 .. "x"', '1 .. f()')) 'unproven_source_field'
    }

    foreach ($testCase in @(
        @{ Case='call'; Field='metadata=1 .. f()'; Reason='unproven_source_field' }
        @{ Case='nested call'; Field='k2={en=(1 .. "x") .. f()}'; Reason='unproven_language_expression' }
        @{ Case='opaque call argument'; Field='k2={en=f(1 .. "x")}'; Reason='unproven_language_expression' }
        @{ Case='identifier'; Field='metadata=1 .. a'; Reason='unproven_source_field' }
        @{ Case='computed key'; Field='["a"..1]={en="A"}'; Reason='unproven_computed_key' }
        @{ Case='unkeyed constructor field'; Field='1 .. "x"'; Reason='unproven_source_field' }
        @{ Case='nested unkeyed constructor field'; Field='metadata={1 .. "x"}'; Reason='unproven_source_field' }
        @{ Case='named field beneath an unkeyed constructor field'; Field='{metadata=1 .. "x"}'; Reason='unproven_source_field' }
        @{ Case='no separator'; Field='metadata=1.."x"'; Reason='lexical_error_invalid_or_unsupported_number' }
        @{ Case='decimal fraction'; Field='metadata=1.5 .. "x"'; Reason='unproven_source_field' }
        @{ Case='hex'; Field='metadata=0x2 .. "x"'; Reason='unproven_source_field' }
        @{ Case='exponent'; Field='metadata=1e2 .. "x"'; Reason='unproven_source_field' }
        @{ Case='negative'; Field='metadata=-1 .. "x"'; Reason='unproven_source_field' }
        @{ Case='15-digit integer'; Field='metadata=100000000000000 .. "x"'; Reason='unproven_source_field' }
        @{ Case='standalone language number'; Field='k2={en=1}'; Reason='unproven_language_expression' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksUnprovenNumericConcatenation: $($testCase.Case)" -ForEach @($testCase) {
            $old = 'return {k={en="K",["zh-tw"]="保"}}'
            $f = New-CoverageFixture $old ('return {k={en="K",["zh-tw"]="保"},' + $Field + '}')
            $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $result.status | Should -BeExactly 'blocked'
            $result.reason | Should -BeLike "*$Reason*"
            Assert-CoverageConsumersBlocked $f $Reason
        }
    }

    # Scenario: Unsupported return shapes and hidden statements formerly looked like deleted keys.
    # Purpose: New, Apply and Receipt all fail closed, even after a forged ready/applied status.
    foreach ($testCase in @(
        @{ Case = 'multi local'; Lua = 'local unused, output = nil, { keep = { en="K", ["zh-tw"]="保" } }; output.hidden=build(); return output'; Reason = 'document_return_shape_unproven' }
        @{ Case = 'parenthesized return'; Lua = 'local output={keep={en="K"}}; return (output)'; Reason = 'document_return_shape_unproven' }
        @{ Case = 'multiple return'; Lua = 'local output={keep={en="K"}}; return output,nil'; Reason = 'document_return_shape_unproven' }
        @{ Case = 'wrapped return'; Lua = 'return build({keep={en="K"}})'; Reason = 'document_return_shape_unproven' }
        @{ Case = 'global accumulator'; Lua = 'output={keep={en="K"}}; output.hidden=build(); return output'; Reason = 'document_return_shape_unproven' }
        @{ Case = 'pcall reassignment'; Lua = 'local output={keep={en="K"}}; pcall(function() local _=0; output=build() end); return output'; Reason = 'localization_accumulator_reassigned' }
        @{ Case = 'IIFE reassignment'; Lua = 'local output={keep={en="K"}}; (function() local x=1; output=build() end)(); return output'; Reason = 'localization_accumulator_reassigned' }
        @{ Case = 'mixed loader'; Lua = 'local output={keep={en="K"}}; mod:io_dofile("extra"); return output'; Reason = 'mixed_io_dofile_loader' }
        @{ Case = 'mixed return table'; Lua = 'mod:io_dofile("extra"); return {keep={en="K"}}'; Reason = 'mixed_io_dofile_loader' }
        @{ Case = 'nested language field'; Lua = 'return {keep={en=wrap({sub={en="X"}})}}'; Reason = 'uncovered_language_fields' }
        @{ Case = 'anonymous value'; Lua = 'return {keep={en=(function() return "x" end)()}}'; Reason = 'unproven_language_expression' }
        @{ Case = 'opaque constructor'; Lua = 'return {keep={en=wrap({"x"})}}'; Reason = 'unproven_language_expression' }
        @{ Case = 'global registration'; Lua = 'local output={keep={en="K"}}; mod:add_global_localize_strings({}); return output'; Reason = 'accumulator_statement_unproven' }
        @{ Case = 'unknown top call'; Lua = 'local output={keep={en="K"}}; register_hidden(); return output'; Reason = 'accumulator_statement_unproven' }
        @{ Case = 'unknown top write'; Lua = 'local output={keep={en="K"}}; unrelated.hidden="x"; return output'; Reason = 'accumulator_statement_unproven' }
        @{ Case = 'global escape'; Lua = 'local output={keep={en="K"}}; _G.hidden="x"; return output'; Reason = 'document_environment_escape: _G' }
        @{ Case = 'environment escape'; Lua = 'local output={keep={en="K"}}; _ENV.hidden="x"; return output'; Reason = 'document_environment_escape: _ENV' }
        @{ Case = 'setfenv escape'; Lua = 'local output={keep={en="K"}}; setfenv(1, {}); return output'; Reason = 'document_environment_escape: setfenv' }
        @{ Case = 'getfenv escape'; Lua = 'local output={keep={en="K"}}; getfenv().hidden="x"; return output'; Reason = 'document_environment_escape: getfenv' }
        @{ Case = 'debug escape'; Lua = 'local output={keep={en="K"}}; debug.setlocal(1,1,{}); return output'; Reason = 'document_environment_escape: debug' }
        @{ Case = 'early valued return'; Lua = 'if condition then return build() end; return {keep={en="K"}}'; Reason = 'document_prelude_unproven' }
        @{ Case = 'goto'; Lua = 'goto done; ::done:: return {keep={en="K"}}'; Reason = 'document_control_flow_unproven' }
        @{ Case = 'local function changed to nil'; Lua = 'local function f() return nil end; return {keep={en=f(),["zh-tw"]=f()}}'; Reason = 'document_prelude_unproven' }
        @{ Case = 'alias write'; Lua = 'local output={keep={en="K"}}; local o=output; o.hidden=f(); return output'; Reason = 'accumulator_statement_unproven' }
        @{ Case = 'early accumulator return'; Lua = 'local output={keep={en="K"}}; if condition then return {} end; return output'; Reason = 'generated_control_flow_unproven' }
        @{ Case = 'unknown helper'; Lua = 'local output={keep={en="K"}}; build(output); return output'; Reason = 'accumulator_statement_unproven' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksDocumentWhitelistGaps: $($testCase.Case)" -ForEach @($testCase) {
            $old = if ($Case -ceq 'local function changed to nil') {
                'local function f() return "保" end; return {keep={en=f(),["zh-tw"]=f()}}'
            } else { 'return {keep={en="K",["zh-tw"]="保"}}' }
            $f = New-CoverageFixture $old $Lua
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
            $w = Get-Content -LiteralPath $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            ($w.new.coverage.blockedReasons -join ';') | Should -BeLike "*$Reason*"
            Assert-CoverageConsumersBlocked $f $Reason
        }
    }

    # Scenario: Identity collisions, invalid language values and changed opaque dependencies occur on any input or output.
    # Purpose: Reach the independent Apply/Receipt proof, including alreadyWritten and New retries with rehashed evidence.
    foreach ($testCase in @(
        foreach ($case in @(
            @{ Case = 'computed key'; Lua = 'return {["hid".."den"]={en="Hidden"}}'; Reason = 'unproven_computed_key' }
            @{ Case = 'numeric key'; Lua = 'return {[1]={en="Hidden"}}'; Reason = 'unproven_computed_key' }
            @{ Case = 'duplicate key'; Lua = 'return {hidden={en="Hidden",["zh-tw"]="TW"},hidden={en="Hidden"}}'; Reason = 'duplicate_static_key' }
            @{ Case = 'escaped duplicate'; Lua = 'return {hidden={en="Hidden"},["hidd\101n"]={en="Hidden"}}'; Reason = 'duplicate_static_key' }
            @{ Case = 'en nil'; Lua = 'return {hidden={en=nil,["zh-tw"]="TW"}}'; Reason = 'unproven_language_expression' }
            @{ Case = 'zh-tw nil'; Lua = 'return {hidden={en="Changed",["zh-tw"]=nil}}'; Reason = 'unproven_language_expression' }
            @{ Case = 'unknown identifier'; Lua = 'return {hidden={en=unknown,["zh-tw"]="TW"}}'; Reason = 'unproven_language_expression' }
            @{ Case = 'number'; Lua = 'return {hidden={en=42,["zh-tw"]="TW"}}'; Reason = 'unproven_language_expression' }
            @{ Case = 'true'; Lua = 'return {hidden={en="Hidden",["zh-tw"]=true}}'; Reason = 'unproven_language_expression' }
            @{ Case = 'false'; Lua = 'return {hidden={en=false,["zh-tw"]="TW"}}'; Reason = 'unproven_language_expression' }
            @{ Case = 'shadowed Localize'; Lua = 'local Localize="x"; return {hidden={en=Localize("loc_x")}}'; Reason = 'unproven_language_expression' }
            @{ Case = 'shadowed format'; Lua = 'local string={}; return {hidden={en=string.format("x")}}'; Reason = 'unproven_language_expression' }
            @{ Case = 'multi local'; Lua = 'local unused,output=nil,{hidden={en="Hidden"}}; return output'; Reason = 'document_return_shape_unproven' }
            @{ Case = 'parenthesized'; Lua = 'local output={hidden={en="Hidden"}}; return (output)'; Reason = 'document_return_shape_unproven' }
            @{ Case = 'multi return'; Lua = 'local output={hidden={en="Hidden"}}; return output,nil'; Reason = 'document_return_shape_unproven' }
            @{ Case = 'wrapped'; Lua = 'return build({hidden={en="Hidden"}})'; Reason = 'document_return_shape_unproven' }
            @{ Case = 'alias'; Lua = 'local output={hidden={en="Hidden"}}; local o=output; o.hidden=f(); return output'; Reason = 'accumulator_statement_unproven' }
            @{ Case = 'early return'; Lua = 'local output={hidden={en="Hidden"}}; if condition then return {} end; return output'; Reason = 'generated_control_flow_unproven' }
            @{ Case = 'helper'; Lua = 'local output={hidden={en="Hidden"}}; build(output); return output'; Reason = 'accumulator_statement_unproven' }
        )) {
            foreach ($side in @('OLD', 'NEW', 'OUTPUT')) { @{ Case=$case.Case; Lua=$case.Lua; Reason=$case.Reason; Side=$side } }
        }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_RejectsUnprovenBytesAtEveryBoundary: $($testCase.Case) / $($testCase.Side)" -ForEach @($testCase) {
            if ($Side -cne 'OUTPUT') {
                $old = if ($Side -ceq 'OLD') { $Lua } else { $validBoundaryLua }
                $new = if ($Side -ceq 'NEW') { $Lua } else { $validBoundaryLua }
                $f = New-CoverageFixture $old $new
                $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
                $result.status | Should -BeExactly 'blocked'
                $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
                if ($Side -ceq 'NEW') {
                    @($w.new.zhTwSurvival | Where-Object reason -CEQ 'deleted_in_new_source').Count | Should -Be 0
                }
                Assert-CoverageConsumersBlocked $f $Reason
            }
            else {
                $baseline = Restore-CoverageFixtureBaseline $boundaryBaseline
                $f = $baseline.fixture
                $path = $baseline.path
                $raw = $baseline.raw
                [IO.File]::WriteAllText($path, $Lua)
                $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
                $w.apply.outputSha256 = (Get-FileHash $path).Hash.ToLowerInvariant()
                $w.apply.outputSize = ([IO.File]::ReadAllBytes($path)).Length
                Save-CoverageWorkset $w $f.OutputPath
                { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw "*coverage BLOCKED (OUTPUT)*$Reason*"
                { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru } | Should -Throw "*coverage BLOCKED (OUTPUT)*$Reason*"
                { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                    -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru } | Should -Throw "*coverage BLOCKED (OUTPUT)*$Reason*"
            }
        }
    }

    # Scenario: An existing opaque call is unchanged but its safe local constant prelude changes.
    # Purpose: Exercise B-a independently of rejected function definitions and preserve unchanged preludes.
    foreach ($testCase in @(
        @{ Changed = $true }, @{ Changed = $false }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_ReviewsOpaqueExpressionsWhenPreludeChanges: $($testCase.Changed)" -ForEach @($testCase) {
            $old = 'local value="保"; return {keep={en=f(),["zh-tw"]=helper(value)}}'
            $new = if ($Changed) { $old.Replace('value="保"', 'value="x"') } else { "-- formatting only`n" + $old }
            $f = New-CoverageFixture $old $new
            $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            if ($Changed) {
                $result.status | Should -BeExactly 'blocked'
                Assert-CoverageConsumersBlocked $f 'opaque_expression_prelude_changed'
            }
            else {
                $result.status | Should -BeExactly 'ready'
                $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
                $path = Join-Path $f.StagingModPath 'Example_localization.lua'
                Copy-Item -LiteralPath $path -Destination $raw
                $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru
                (& (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                    -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru).result | Should -BeExactly 'passed'
            }
        }
    }

    # Scenario: Safe prerequisites and a constant helper table precede the only returned table.
    # Purpose: Scan only the returned constructor while retaining common MOD syntax and opaque calls.
    It 'InterT73_ScansOnlyTheReturnTableAfterSafePrelude' {
        $lua = 'local mod=get_mod("Example"); if not mod then return end; local Localize=Localize; local colors={red="r"}; local en="unused"; return {keep={en=Localize("loc_x")..helper("x"),["zh-tw"]=cf("保")}}'
        $document = Read-CoverageLua $lua
        $document.units.Count | Should -Be 1
        (Get-LocalizationSourceCoverage $document).blockedReasons.Count | Should -Be 0
        $document.units[0].key | Should -BeExactly 'keep'
    }

    # Scenario: An opaque call is introduced with a changed prelude, or an applied output changes its dependencies.
    # Purpose: AI approval and rehashed output evidence cannot substitute for the unchanged-prelude contract.
    foreach ($testCase in @(
        @{ NewKey=$false; Output=$false }, @{ NewKey=$true; Output=$false }, @{ NewKey=$false; Output=$true }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksChangedOpaqueCallContracts: $($testCase.NewKey) / $($testCase.Output)" -ForEach @($testCase) {
            $old = 'local value="a"; return {keep={en="K",["zh-tw"]="保"}}'
            $new = 'local value="b"; return {keep={en=f(),["zh-tw"]=helper(value)}}'
            if ($NewKey) { $new = $new.Replace('keep=', 'added=') }
            if (-not $Output) {
                $f = New-CoverageFixture $old $new
                (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
                Assert-CoverageConsumersBlocked $f 'opaque_expression_prelude_changed'
            }
            else {
                $f = New-CoverageFixture $new $new
                $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
                $path = Join-Path $f.StagingModPath 'Example_localization.lua'
                $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
                Copy-Item $path $raw
                $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru
                [IO.File]::WriteAllText($path, $new.Replace('value="b"', 'value="c"'))
                $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
                $w.apply.outputSha256 = (Get-FileHash $path).Hash.ToLowerInvariant()
                $w.apply.outputSize = ([IO.File]::ReadAllBytes($path)).Length
                Save-CoverageWorkset $w $f.OutputPath
                { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw '*coverage BLOCKED (OUTPUT)*opaque_expression_prelude_changed*'
                { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                    -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru } | Should -Throw '*coverage BLOCKED (OUTPUT)*opaque_expression_prelude_changed*'
            }
        }
    }

    # Scenario: An opaque-call contract changes, or the prelude through the get_mod guard changes.
    # Purpose: All consumers reject the changed contract even after status and hashes are forged.
    foreach ($testCase in @(
        @{
            Case='identical calls with swapped language fields'
            Old='local t={"one","two"}; return {k={en=table.remove(t),["zh-tw"]=table.remove(t)}}'
            New='local t={"one","two"}; return {k={["zh-tw"]=table.remove(t),en=table.remove(t)}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='identical calls with swapped root keys'
            Old='return {a={en=f(),["zh-tw"]="甲"},b={en=f(),["zh-tw"]="乙"}}'
            New='return {b={en=f(),["zh-tw"]="乙"},a={en=f(),["zh-tw"]="甲"}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='identical calls with swapped nested keys'
            Old='return {group={a={en=f(),["zh-tw"]="甲"},b={en=f(),["zh-tw"]="乙"}}}'
            New='return {group={b={en=f(),["zh-tw"]="乙"},a={en=f(),["zh-tw"]="甲"}}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='identical call moved between containing tables'
            Old='return {a={k={en=f(),["zh-tw"]="甲"}},b={k={en="B",["zh-tw"]="乙"}}}'
            New='return {a={k={en="A",["zh-tw"]="甲"}},b={k={en=f(),["zh-tw"]="乙"}}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='identical calls with swapped accumulator assignments'
            Old='local out={}; out.a={en=f(),["zh-tw"]="甲"}; out.b={en=f(),["zh-tw"]="乙"}; return out'
            New='local out={}; out.b={en=f(),["zh-tw"]="乙"}; out.a={en=f(),["zh-tw"]="甲"}; return out'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='rawset reordered relative to literal format'
            Old='return {k={en=type(rawset(string,"format",tostring)),["zh-tw"]=string.format("%s!","E")}}'
            New='return {k={["zh-tw"]=string.format("%s!","E"),en=type(rawset(string,"format",tostring))}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='mutating key inserted immediately before literal format'
            Old='return {k={en="E",["zh-tw"]=string.format("%s!","T")}}'
            New='return {mutation={en=type(rawset(string,"format",tostring))},k={en="E",["zh-tw"]=string.format("%s!","T")}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='mutating key removed from immediately before literal format'
            Old='return {mutation={en=type(rawset(string,"format",tostring))},k={en="E",["zh-tw"]=string.format("%s!","T")}}'
            New='return {k={en="E",["zh-tw"]=string.format("%s!","T")}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='Localize reordered relative to an opaque call'
            Old='return {a={en=f(),["zh-tw"]="甲"},b={en=Localize("loc_b"),["zh-tw"]="乙"}}'
            New='return {b={en=Localize("loc_b"),["zh-tw"]="乙"},a={en=f(),["zh-tw"]="甲"}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='first opaque call added to an empty sequence'
            Old='return {k={en="E",["zh-tw"]="T"}}'
            New='return {k={en=f(),["zh-tw"]="T"}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='last opaque call removed from a nonempty sequence'
            Old='return {k={en=f(),["zh-tw"]="T"}}'
            New='return {k={en="E",["zh-tw"]="T"}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='equivalent grouped format arguments remain conservative'
            Old='return {k={en=string.format("%s",("E")),["zh-tw"]=string.format("%s",("E"))}}'
            New='return {k={["zh-tw"]=string.format("%s",("E")),en=string.format("%s",("E"))}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='global scalar write moved across get_mod'
            Old='en="Y"; local mod=get_mod("Example"); if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            New='local mod=get_mod("Example"); en="Y"; if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            Reason='get_mod_prelude_changed'
        }
        @{
            Case='scalar write changed between get_mod and its guard'
            Old='local mod=get_mod("Example"); en="Y"; if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            New='local mod=get_mod("Example"); en="Z"; if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            Reason='get_mod_prelude_changed'
        }
        @{
            Case='changed decoded string before get_mod'
            Old='local marker=[[Alpha]]; local mod=get_mod("Example"); if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            New='local marker=[[Beta]]; local mod=get_mod("Example"); if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            Reason='get_mod_prelude_changed'
        }
        @{
            Case='literal accumulator fields reordered before get_mod'
            Old='local out={a={en="A",["zh-tw"]="甲"},b={en="B",["zh-tw"]="乙"}}; local mod=get_mod("Example"); return out'
            New='local out={b={en="B",["zh-tw"]="乙"},a={en="A",["zh-tw"]="甲"}}; local mod=get_mod("Example"); return out'
            Reason='get_mod_prelude_changed'
        }
        @{
            Case='shared state and swapped fields'
            Old='local t={"TW"}; return {k={["zh-tw"]=string.match(table.concat(t), ".+"),en=table.remove(t)}}'
            New='local t={"TW"}; return {k={en=table.remove(t),["zh-tw"]=string.match(table.concat(t), ".+")}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='swapped keys'
            Old='return {a={en=f("A"),["zh-tw"]="甲"},b={en=f("B"),["zh-tw"]="乙"}}'
            New='return {b={en=f("B"),["zh-tw"]="乙"},a={en=f("A"),["zh-tw"]="甲"}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='inserted call in another key'
            Old='return {a={en=f("A"),["zh-tw"]="甲"}}'
            New='return {a={en=f("A"),["zh-tw"]="甲"},b={en=f("B"),["zh-tw"]="乙"}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='removed call from another key'
            Old='return {a={en=f("A"),["zh-tw"]="甲"},b={en=f("B"),["zh-tw"]="乙"}}'
            New='return {a={en=f("A"),["zh-tw"]="甲"},b={en="B",["zh-tw"]="乙"}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='format call with a nonliteral argument'
            Old='local value="A"; return {a={en=string.format("%s",value),["zh-tw"]="甲"},b={en=f("B"),["zh-tw"]="乙"}}'
            New='local value="A"; return {b={en=f("B"),["zh-tw"]="乙"},a={en=string.format("%s",value),["zh-tw"]="甲"}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='changed nested argument'
            Old='return {a={en=f(g("A")),["zh-tw"]="甲"}}'
            New='return {a={en=f(g("B")),["zh-tw"]="甲"}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='concatenation operand passed to a metamethod'
            Old='local t={"A","B"}; local mt={}; return {a={en=setmetatable(t, rawset(mt,"__concat",rawget(table,"remove"))) .. "1", ["zh-tw"]="T"}, k={en="E",["zh-tw"]=table.concat(t)}}'
            New='local t={"A","B"}; local mt={}; return {a={en=setmetatable(t, rawset(mt,"__concat",rawget(table,"remove"))) .. "2", ["zh-tw"]="T"}, k={en="E",["zh-tw"]=table.concat(t)}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='changed operand of an exempt call alongside an opaque call'
            Old='return {a={en=Localize("loc_a") .. "!",["zh-tw"]="T"},k={en=f(),["zh-tw"]="TW"}}'
            New='return {a={en=Localize("loc_a") .. "?",["zh-tw"]="T"},k={en=f(),["zh-tw"]="TW"}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='changed get_mod target'
            Old='local mod=get_mod("Example"); if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            New='local mod=get_mod("Other"); if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            Reason='get_mod_target_changed'
        }
        @{
            Case='removed get_mod target'
            Old='local mod=get_mod("Example"); if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            New='return {a={en="A",["zh-tw"]="甲"}}'
            Reason='get_mod_target_changed'
        }
        @{
            Case='added empty get_mod target'
            Old='return {a={en="A",["zh-tw"]="甲"}}'
            New='local mod=get_mod(""); if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            Reason='get_mod_target_changed'
        }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksChangedCallAndModContracts: $($testCase.Case)" -ForEach @($testCase) {
            $f = New-CoverageFixture $Old $New
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
            $w = Get-Content -LiteralPath $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.new.coverage.blockedReasons | Should -Contain $Reason
            $w.counts.unchanged | Should -Be 0
            Assert-CoverageConsumersBlocked $f $Reason
        }
    }

    # Scenario: Bound calls and the get_mod guard stay aligned, or only exempt calls move.
    # Purpose: Retain unchanged/NONE through New, Apply and Receipt for equivalent contracts.
    foreach ($testCase in @(
        @{
            Case='identical shared-state calls'
            Old='local t={"TW"}; return {k={["zh-tw"]=string.match(table.concat(t), ".+"),en=table.remove(t)}}'
            New='local t={"TW"}; return {k={["zh-tw"]=string.match(table.concat(t), ".+"),en=table.remove(t)}}'
        }
        @{
            Case='call comments and whitespace'
            Old='return {a={en=f(g("A")),["zh-tw"]="甲"},b={en=f("B"),["zh-tw"]="乙"}}'
            New='return {a={en=f ( g( --[[note]] "A" ) ),["zh-tw"]="甲"},b={en=f ( "B" ),["zh-tw"]="乙"}}'
        }
        @{
            Case='pure calls reordered'
            Old='local Localize=Localize; return {a={en=Localize("loc_a").." A",["zh-tw"]="甲"},b={en=string.format("%s%d","B",2),["zh-tw"]="乙"}}'
            New='local Localize=Localize; return {b={en=string.format("%s%d","B",2),["zh-tw"]="乙"},a={en=Localize("loc_a").." A",["zh-tw"]="甲"}}'
        }
        @{
            Case='identical decoded field and containing key paths'
            Old='return {a={k={en=f(),["zh-tw"]="甲"}}}'
            New='return {["\097"]={ [ [=[k]=] ]={ ["\101n"]=f(),["zh-\116w"]="甲"}}}'
        }
        @{
            Case='get_mod prelude differs only in whitespace and comments'
            Old='local mod=get_mod("Example"); if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            New='local mod = get_mod ( "Example" ); if not mod then --[[ guard ]] return end; return {a={en="A",["zh-tw"]="甲"}}'
        }
        @{
            Case='get_mod prelude uses equivalent string delimiters and omits a semicolon before the guard'
            Old='local mod=get_mod("Example"); if not mod then return end; return {a={en=f(),["zh-tw"]="甲"}}'
            New='local mod=get_mod([[Example]]) if not mod then return end; return {a={en=f(),["zh-tw"]="甲"}}'
        }
        @{
            Case='get_mod prelude uses CRLF inside a long string with an opaque call later'
            Old='local marker=[[A{NL}B]]; local mod=get_mod("Example"); return {a={en=f(marker),["zh-tw"]="甲"}}'.Replace('{NL}', "`n")
            New='local marker=[[A{NL}B]]; local mod=get_mod("Example"); return {a={en=f(marker),["zh-tw"]="甲"}}'.Replace('{NL}', "`r`n")
        }
        @{
            Case='accumulator get_mod prelude uses CRLF inside a long string and omits a semicolon'
            Old='local marker=[[A{NL}B]]; local out={a={en=f(marker),["zh-tw"]="甲"}}; local mod=get_mod("Example"); return out'.Replace('{NL}', "`n")
            New='local marker=[[A{NL}B]] local out={a={en=f(marker),["zh-tw"]="甲"}}; local mod=get_mod("Example"); return out'.Replace('{NL}', "`r`n")
        }
        @{
            Case='constant after the get_mod guard can change'
            Old='local mod=get_mod("Example"); if not mod then return end; local unused="A"; return {a={en="A",["zh-tw"]="甲"}}'
            New='local mod=get_mod("Example"); if not mod then return end; local unused="B"; return {a={en="A",["zh-tw"]="甲"}}'
        }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_RetainsEquivalentCallAndModContracts: $($testCase.Case)" -ForEach @($testCase) {
            $f = New-CoverageFixture $Old $New
            $null = Assert-ReadyCoverageRoundTrip $f -Edits 0
            $w = Get-Content -LiteralPath $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            @($w.units | Select-Object -ExpandProperty changeType -Unique) | Should -BeExactly 'unchanged'
            @($w.units | Select-Object -ExpandProperty action -Unique) | Should -BeExactly 'NONE'
        }
    }

    # Scenario: A reviewed source changes a call-free field alongside an unchanged opaque expression.
    # Purpose: Allow both preserving and replacing a call-free translation through New, Apply and Receipt.
    foreach ($testCase in @(
        @{ Disposition='preserved' }, @{ Disposition='approved' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_WritesReviewedTranslationInCallFreeField: $($testCase.Disposition)" -ForEach @($testCase) {
            $old = 'return {opaque={en=helper("source"),["zh-tw"]=helper("上游譯文")},plain={en=" A",["zh-tw"]="保留"}}'
            $new = $old.Replace('" A"', '" B"')
            $f = New-CoverageFixture $old $new
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).coverageAssurance | Should -BeExactly 'document-proof-v2'
            $path = Join-Path $f.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
            Copy-Item -LiteralPath $path -Destination $raw
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $plain = $w.units | Where-Object key -CEQ 'plain'
            $plain.action | Should -BeExactly 'AI_REQUIRED'
            $plain.reviewStatus = $Disposition
            $plain.suggestedZhTwExpression = '"新譯文"'
            $expected = $new.Replace('"保留"', '"新譯文"')
            if ($Disposition -ceq 'preserved') {
                Save-CoverageWorkset $w $f.OutputPath
                { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw '*not approved*'
                $plain.suggestedZhTwExpression = $null
                $expected = $new
            }
            Save-CoverageWorkset $w $f.OutputPath
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).coverageAssurance |
                Should -BeExactly 'document-proof-v2'
            [IO.File]::ReadAllText($path) | Should -BeExactly $expected
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).idempotent | Should -BeTrue
            (& (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru).coverageAssurance |
                Should -BeExactly 'document-proof-v2'
        }
    }

    # Scenario: Output bytes change after a passing workset has been applied.
    # Purpose: The rehashed output is independently compared against raw NEW at all three boundaries.
    foreach ($testCase in @(
        @{
            Case='concatenation operand passed to a metamethod'
            Lua='local t={"A","B"}; local mt={}; return {a={en=setmetatable(t, rawset(mt,"__concat",rawget(table,"remove"))) .. "1", ["zh-tw"]="T"}, k={en="E",["zh-tw"]=table.concat(t)}}'
            Forged='local t={"A","B"}; local mt={}; return {a={en=setmetatable(t, rawset(mt,"__concat",rawget(table,"remove"))) .. "2", ["zh-tw"]="T"}, k={en="E",["zh-tw"]=table.concat(t)}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='identical calls rebound to different language fields'
            Lua='local t={"one","two"}; return {k={en=table.remove(t),["zh-tw"]=table.remove(t)}}'
            Forged='local t={"one","two"}; return {k={["zh-tw"]=table.remove(t),en=table.remove(t)}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='exempt call moved before mutating call'
            Lua='return {k={en=type(rawset(string,"format",tostring)),["zh-tw"]=string.format("%s!","T")}}'
            Forged='return {k={["zh-tw"]=string.format("%s!","T"),en=type(rawset(string,"format",tostring))}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='opaque mutation removed'
            Lua='return {mutation={en=type(rawset(string,"format",tostring)),["zh-tw"]="M"},k={en="E",["zh-tw"]=string.format("%s!","T")}}'
            Forged='return {k={en="E",["zh-tw"]=string.format("%s!","T")}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='get_mod prelude order'
            Lua='en="Y"; local mod=get_mod("Example"); if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            Forged='local mod=get_mod("Example"); en="Y"; if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            Reason='get_mod_prelude_changed'
        }
        @{
            Case='call order'
            Lua='return {a={en=f("A"),["zh-tw"]="甲"},b={en=f("B"),["zh-tw"]="乙"}}'
            Forged='return {b={en=f("B"),["zh-tw"]="乙"},a={en=f("A"),["zh-tw"]="甲"}}'
            Reason='opaque_call_sequence_changed'
        }
        @{
            Case='get_mod target'
            Lua='local mod=get_mod("Example"); if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            Forged='local mod=get_mod("Other"); if not mod then return end; return {a={en="A",["zh-tw"]="甲"}}'
            Reason='get_mod_target_changed'
        }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksRehashedOutputWithChangedCallOrModContract: $($testCase.Case)" -ForEach @($testCase) {
            $f = New-CoverageFixture $Lua $Lua
            $files = Assert-ReadyCoverageRoundTrip $f -Edits 0
            Assert-RehashedCoverageOutputBlocked $f $files $Forged "coverage BLOCKED (OUTPUT)*$Reason" -CheckPending
        }
    }

    # Scenario: All four coverage fields are removed from a rehashed workset whose OLD and NEW violate document proof.
    # Purpose: SYP-738 - the rehashed workset is refused at New-result consumption, Apply and Receipt instead of passing as unverified.
    It 'InterT99_RejectsStrippedCallAndModCoverage' {
        $lua = 'en="Y"; local mod=get_mod("Example"); if not mod then return end; local t={"one","two"}; return {k={en=table.remove(t),["zh-tw"]=table.remove(t)}}'
        $changed = 'local mod=get_mod("Example"); en="Y"; if not mod then return end; local t={"one","two"}; return {k={["zh-tw"]=table.remove(t),en=table.remove(t)}}'
        $f = New-CoverageFixture $lua $changed
        (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'blocked'
        Assert-CoverageConsumersBlocked $f 'opaque_call_sequence_changed*get_mod_prelude_changed'
        $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $w.old.Remove('coverage'); $w.new.Remove('coverage'); $w.new.Remove('coverageInputBase64'); $w.new.Remove('zhTwSurvival')
        # The two fields are classified as unchanged by the original unit contract.
        $w.status = 'ready'
        $w.Remove('apply')
        $w.units[0].changeType = 'unchanged'
        $w.units[0].blockedReason = $null
        $w.counts.unchanged = 1
        $w.counts.blocked = 0
        $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
        Save-CoverageWorkset $w $f.OutputPath
        $path = Join-Path $f.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
        $worksetHash = (Get-FileHash -LiteralPath $f.OutputPath).Hash
        $stagedHash = (Get-FileHash -LiteralPath $path).Hash
        { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw '*Legacy*regenerate*'
        (Get-FileHash -LiteralPath $f.OutputPath).Hash | Should -BeExactly $worksetHash
        (Get-FileHash -LiteralPath $path).Hash | Should -BeExactly $stagedHash
        # New never reaches a result for this relabelled workset (its units no longer match the regenerated contract);
        # the caller-side refusal of a legacy New result is covered by InterT..._RejectsLegacyAndSupersededCoverage: 0.
        { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru } | Should -Throw '*immutable contract changed*'
        # Receipt refuses the stripped workset even when it claims to be applied.
        $w.status = 'applied'
        $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
        Save-CoverageWorkset $w $f.OutputPath
        Copy-Item -LiteralPath $path -Destination $raw -Force
        { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
            -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru } | Should -Throw '*Legacy*regenerate*'
    }

    # Scenario: A reader checks the guarantees for exempt calls and host callbacks.
    # Purpose: Keep host-supplied rebindings explicitly outside the static proof.
    It 'UnitT99_DocumentsHostCallbackBindingAssumptions' {
        $reference = Get-Content -LiteralPath (Join-Path $scripts '../references/localization-coverage.md') -Raw
        $reference | Should -BeLike "*does not prove the host's get_mod/require callbacks or code outside the document*"
        $reference | Should -BeLike '*Exempt-call purity assumes unmodified standard bindings*'
    }

    # Scenario: Older worksets have no coverage contract (a v2 workset with the four coverage fields stripped and rehashed), or have the superseded v1 evidence.
    # Purpose: SYP-738 - neither is accepted: Apply and Receipt refuse the workset, the caller helper refuses New's legacy label, and the v2 original passes.
    foreach ($testCase in @(@{ Version=0 }, @{ Version=1 })) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_RejectsLegacyAndSupersededCoverage: $($testCase.Version)" -ForEach @($testCase) {
            $lua = 'return {keep={en="K",["zh-tw"]="保"}}'
            $f = New-CoverageFixture $lua $lua
            $generated = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $path = Join-Path $f.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
            Copy-Item $path $raw
            $applied = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru
            $receiptArguments = @{
                WorksetPath = $f.OutputPath; NewPath = $raw; MergedPath = $path
                RepositoryRoot = $f.RepositoryRoot; ExpectedBaseOid = $f.BaseOid; ExpectedModRelativePath = 'mods/Example'
            }
            $receipt = & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receiptArguments -PassThru
            # Positive: the v2 original passes all three caller-side checks.
            foreach ($stage in @(@('New', $generated), @('Apply', $applied), @('Receipt', $receipt))) {
                { Assert-CoverageV2 -Result $stage[1] -Stage $stage[0] } | Should -Not -Throw
            }
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            if ($Version -eq 0) {
                $w.old.Remove('coverage'); $w.new.Remove('coverage'); $w.new.Remove('coverageInputBase64'); $w.new.Remove('zhTwSurvival')
            }
            else { $w.old.coverage.version=1; $w.new.coverage.version=1 }
            $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
            Save-CoverageWorkset $w $f.OutputPath
            if ($Version -eq 0) {
                { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw '*Legacy*regenerate*'
                $legacyNew = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
                $legacyNew.coverageAssurance | Should -BeExactly 'legacy-no-document-proof'
                { Assert-CoverageV2 -Result $legacyNew -Stage 'New' } | Should -Throw '*legacy-no-document-proof, not document-proof-v2: regenerate the workset*'
                { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receiptArguments -PassThru } | Should -Throw '*Legacy*regenerate*'
            }
            else {
                { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw '*Legacy*regenerate*'
                { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru } | Should -Throw '*Legacy*regenerate*'
                { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                    -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru } | Should -Throw '*Legacy*regenerate*'
            }
        }
    }

    # Scenario: Staging already contains the applied result and legacy coverage has no embedded raw NEW.
    # Purpose: New uses only the archive keyed by the upstream path, including after a rename; SYP-738 - Apply refuses the
    # legacy retry with or without that archive, and the caller helper refuses New's legacy result.
    foreach ($testCase in @(
        @{ NewFile = 'A_localization.lua' }
        @{ NewFile = 'B_localization.lua' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_RefusesLegacyRetryEvenWithArchivedNewPath: $($testCase.NewFile)" -ForEach @($testCase) {
            $old = 'return {keep={en="K",["zh-tw"]="保"}}'
            $new = $old.Replace('"保"', '"新"')
            $f = New-CoverageFixture $old $new 'A_localization.lua' $NewFile
            $files = Assert-ReadyCoverageRoundTrip $f 1 -NewFile $NewFile
            $w = Get-Content -LiteralPath $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.old.Remove('coverage')
            $w.new.Remove('coverage')
            $w.new.Remove('coverageInputBase64')
            $w.new.Remove('zhTwSurvival')
            $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
            Save-CoverageWorkset $w $f.OutputPath

            { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru } | Should -Throw '*requires its archived raw NEW evidence*'
            { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw '*Legacy*regenerate*'
            $relativeNew = "$($f.ModRelativePath)/$NewFile"
            $id = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($relativeNew))).Substring(0, 16).ToLowerInvariant()
            $archive = Join-Path (Split-Path -Parent (Split-Path -Parent $f.OutputPath)) "artifacts/localization/$id"
            $null = New-Item -ItemType Directory -Path $archive -Force
            Copy-Item -LiteralPath $files.raw -Destination (Join-Path $archive 'new.lua')
            $retry = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
            $retry.idempotent | Should -BeTrue
            $retry.coverageAssurance | Should -BeExactly 'legacy-no-document-proof'
            { Assert-CoverageV2 -Result $retry -Stage 'New' } | Should -Throw '*regenerate the workset*'
            { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw '*Legacy*regenerate*'
        }
    }

    # Scenario: An applied receipt carries a terminology-like operation with an ignorable soft hyphen.
    # Purpose: New must reject the invalid operation through plan reconstruction, without treating it as a terminology request.
    It 'InterT63_MatchesTerminologyOperationOrdinallyOnNewRetry' {
        $f = New-CoverageFixture 'return {keep={en="K",["zh-tw"]="old"}}' 'return {keep={en="K",["zh-tw"]="new"}}'
        $null = Assert-ReadyCoverageRoundTrip $f 1
        $w = Get-Content -LiteralPath $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $w.apply.edits[0].operation = "TERMINOLOGY`u{00AD}_REPLACE"
        Save-CoverageWorkset $w $f.OutputPath

        { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru } |
            Should -Throw '*differs from the deterministic edit plan*'
    }

    # Scenario: A recognized sidecar has unpaired keys or its receipt fails after both main scans.
    # Purpose: Preserve ordinal evidence on success and block writes with the later failure reason.
    foreach ($testCase in @(
        @{ Case = 'en-US'; BreakReceipt = $false }
        @{ Case = 'sv-SE'; BreakReceipt = $false }
        @{ Case = 'LateReceiptFailure'; BreakReceipt = $true }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_ReportsSidecarEvidence: $($testCase.Case)" -ForEach @($testCase) {
            $path = 'scripts/mods/Example/Example_localization'
            $tail = @'
local mod = get_mod("Example")
local _io = Mods.lua.io
mod.lid = Managers and Managers.localization and Managers.localization:language() or Application.user_setting("language_id") or "en"
local lid = mod.lid
if lid and type(lid) == "string" then
    local _mod_directory = "./../mods/"
    local my_lid = "Example/scripts/mods/Example/Example_localization_" .. lid
    local file = _io.open(_mod_directory .. my_lid .. ".lua","r")
    if file ~= nil then
        file:close()
        my_lid = mod:io_dofile(my_lid)
        if my_lid.common then
            local myl_nt = my_lid.common.player_notable_talents or my_lid.common.setting_player_notable_talents
            if my_nt then
                my_lid.common.mod_description = generate_notable_talents_description(myl_nt)
            end
            generate_translation(my_lid.common,nil,nil,lid)
        end
        if my_lid.talents then generate_translation(my_lid.talents,"def_",nil,lid) end
        if my_lid.notable then generate_translation(my_lid.notable,"highlight_",nil,lid) end
    end
end
return locr
'@
            $lua = $newLua.Replace('return locr', $tail) -replace '\r\n', "`n"
            $f = New-CoverageFixture $lua $lua "$path.lua" "$path.lua"
            [IO.File]::WriteAllText((Join-Path $f.StagingModPath "${path}_zh-tw.lua"), 'return { common = { ["ä"] = "first", z = "second" } }')
            if ($BreakReceipt) {
                $fixture = New-CompilerReceiptFixture
                $tool = $fixture.arguments
                $receiptPath = $tool.LuaJitReceiptPath
                $scans = [Collections.Generic.List[int]]::new()
                $compiler = {
                    param($Bytes)
                    $scans.Add($Bytes.Length)
                    if ($scans.Count -eq 2) { [IO.File]::WriteAllText($receiptPath, '{') }
                    'valid'
                }.GetNewClosure()
                $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f @tool -SyntaxCompilerForTest $compiler -PassThru
                $scans.Count | Should -Be 2
                $result.result | Should -BeExactly 'blocked'
                $result.reason | Should -BeExactly 'integrity_receipt_invalid_json'
                $result.luajitIntegrity | Should -BeExactly 'blocked (receipt verification failed)'
                $result.Contains('luajitReceiptSha256Prefix') | Should -BeFalse
                Test-Path -LiteralPath $f.OutputPath | Should -BeFalse
                return
            }
            $original = [Globalization.CultureInfo]::CurrentCulture
            try {
                [Globalization.CultureInfo]::CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo($Case)
                $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
                $w = Get-Content -LiteralPath $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
                $w.new.zhTwSidecar.unpairedKeys -join ',' | Should -BeExactly 'z,ä'
            }
            finally { [Globalization.CultureInfo]::CurrentCulture = $original }
        }
    }

    # Scenario: Simple constructors and finite list loops remain writable under document proof v2.
    # Purpose: Consumers must pass with the injected compiler; real runtime checks live in the standalone harness.
    foreach ($testCase in @(
        @{
            Case = 'simple strings and expression contracts'
            Keys = @('fmt', 'keep', 'loc')
            Lua = 'local Localize=Localize; return {keep={en="A".."B",["zh-tw"]="TW"},loc={en=Localize("loc_x")},fmt={en=string.format("%s!","X"),["zh-tw"]=helper("譯")}}'
            Expected = '{keep={en="AB",["zh-tw"]="TW"},loc={en="localized:loc_x"},fmt={en="X!",["zh-tw"]="譯"}}'
        }
        @{
            Case = 'finite literal list'
            Keys = @('blight_red', 'fire_red')
            Lua = 'local output={}; local prefixes={"fire","blight"}; for _,prefix in ipairs(prefixes) do output[prefix.."_red"]={en="Red",["zh-tw"]="紅"} end; return output'
            Expected = '{fire_red={en="Red",["zh-tw"]="紅"},blight_red={en="Red",["zh-tw"]="紅"}}'
        }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_CrossChecksSupportedFormsWithInjectedCompiler: $($testCase.Case)" -ForEach @($testCase) {
            $f = New-CoverageFixture $Lua $Lua
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'ready'
            $path = Join-Path $f.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
            Copy-Item $path $raw
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).result | Should -BeExactly 'passed'
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).idempotent | Should -BeTrue
            (& (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru).coverageAssurance | Should -BeExactly 'document-proof-v2'
            $document = Get-LuaLocalizationDocument -Path $path -SourceId 'coverage'
            @($document.units.key | Sort-Object -CaseSensitive) | Should -Be $Keys
        }
    }

    # Scenario: Verify all projected OLD translations in the positional/numeric fixture.
    # Purpose: Consumer survival is checked here; the standalone harness checks exact runtime values.
    It 'InterT70_ChecksEveryOldZhTwKeyAndExactRuntimeInventory' {
        $a = Restore-CoverageFixtureBaseline $appliedCoverageBaseline
        $oldPath = Join-Path $fixtures 'LoadoutMonitor.old.lua'
        $old = Get-LuaLocalizationDocument -Path $oldPath -SourceId 'coverage'
        $actual = Get-LuaLocalizationDocument -Path $a.path -SourceId 'coverage'
        $translated = @($old.units | Where-Object { $null -ne $_.zhTwExpression })
        $translated.Count | Should -Be 7
        foreach ($unit in $translated) {
            $matches = @($actual.units | Where-Object unitId -CEQ $unit.unitId)
            $matches.Count | Should -Be 1
            $matches[0].zhTwExpression.canonical | Should -BeExactly $unit.zhTwExpression.canonical
        }
        Assert-LocalizationZhTwSurvival $old.units $actual.units $actual.units

    }

    # Scenario: Scanner-supported token shapes can still be invalid Lua grammar.
    # Purpose: A fake compiler verdict must block every source and rehashed output path.
    foreach ($testCase in @(
        foreach ($side in @('OLD', 'NEW', 'OUTPUT')) {
            foreach ($case in @(
                @{ Case='leading comma'; Lua='return {, k={en="K",["zh-tw"]="TW"}}'; Reason='syntax_invalid' }
                @{ Case='repeated trailing comma'; Lua='return {k={en="K",["zh-tw"]="TW"},,}'; Reason='syntax_invalid' }
                @{ Case='repeated field comma'; Lua='return {k={en="K",["zh-tw"]="TW",,}}'; Reason='syntax_invalid' }
                @{ Case='reserved key'; Lua='return {end=1,k={en="K",["zh-tw"]="TW"}}'; Reason='syntax_invalid' }
                @{ Case='reserved local'; Lua='local true=1; return {k={en="K",["zh-tw"]="TW"}}'; Reason='syntax_invalid' }
                @{ Case='trailing call comma'; Lua='return {k={en=f("K",),["zh-tw"]="TW"}}'; Reason='syntax_invalid' }
                @{ Case='semicolon arguments'; Lua='return {k={en=f("K";"x"),["zh-tw"]="TW"}}'; Reason='syntax_invalid' }
                @{ Case='unmatched non-language call'; Lua='return {k={en="K",["zh-tw"]="TW",metadata=f(}}'; Reason='syntax_invalid' }
                @{ Case='unmatched language call'; Lua='return {k={en=f(}}'; Reason='syntax_invalid' }
                @{ Case='unmatched language grouping'; Lua='return {k={en=(}}'; Reason='syntax_invalid' }
                @{ Case='get_mod scalar'; Prefix='local get_mod=false;'; Reason='document_prerequisite_shadowed: get_mod' }
                @{ Case='get_mod multi-local'; Prefix='local unused,get_mod=nil,false;'; Reason='document_prerequisite_shadowed: get_mod' }
                @{ Case='get_mod function parameter'; Prefix='local function f(get_mod) return get_mod end;'; Reason='document_prerequisite_shadowed: get_mod' }
                @{ Case='get_mod numeric loop'; Prefix='for get_mod=1,2 do end;'; Reason='document_prerequisite_shadowed: get_mod' }
                @{ Case='get_mod generic loop'; Prefix='for unused,get_mod in pairs({}) do end;'; Reason='document_prerequisite_shadowed: get_mod' }
                @{ Case='Localize scalar'; Prefix='local Localize=false;'; Reason='document_prerequisite_shadowed: Localize' }
                @{ Case='Localize multi-local'; Prefix='local unused,Localize=nil,false;'; Reason='document_prerequisite_shadowed: Localize' }
                @{ Case='Localize function parameter'; Prefix='local function f(Localize) return Localize end;'; Reason='document_prerequisite_shadowed: Localize' }
                @{ Case='Localize numeric loop'; Prefix='for Localize=1,2 do end;'; Reason='document_prerequisite_shadowed: Localize' }
                @{ Case='Localize generic loop'; Prefix='for unused,Localize in pairs({}) do end;'; Reason='document_prerequisite_shadowed: Localize' }
                @{ Case='compiler unavailable'; Prefix='-- unavailable compiler' + "`n"; Reason='syntax_unverified_luajit_unavailable' }
                @{ Case='compiler timeout'; Prefix='-- timeout compiler' + "`n"; Reason='syntax_unverified_timeout' }
                @{ Case='compiler failed'; Prefix='-- failed compiler' + "`n"; Reason='syntax_unverified_compiler_failed' }
            )) {
                $lua = if ($case.ContainsKey('Lua')) { $case.Lua } else { $case.Prefix + 'local mod=get_mod("Example"); return {k={en="K",["zh-tw"]="TW"}}' }
                @{ Side=$side; Case=$case.Case; Lua=$lua; Reason=$case.Reason }
            }
        }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_RequiresSyntaxAndUnshadowedPrerequisites: $($testCase.Side) / $($testCase.Case)" -ForEach @($testCase) {
            $rejectedText = $Lua; $verdict = if ($Reason.StartsWith('syntax_')) { $Reason } else { 'valid' }
            $compiler = { param([byte[]] $Bytes)
                if ([Text.Encoding]::UTF8.GetString($Bytes) -ceq $rejectedText) { $verdict } else { 'valid' }
            }.GetNewClosure()
            $PSDefaultParameterValues['*:SyntaxCompilerForTest'] = { $compiler }.GetNewClosure()
            if ($Side -cne 'OUTPUT') {
                $old = if ($Side -ceq 'OLD') { $Lua } else { $validSyntaxLua }
                $new = if ($Side -ceq 'NEW') { $Lua } else { $validSyntaxLua }
                $f = New-CoverageFixture $old $new
                $result = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
                $result.status | Should -BeExactly 'blocked'
                $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
                $w[$Side.ToLowerInvariant()].coverage.blockedReasons | Should -Contain $Reason
                $w[$Side.ToLowerInvariant()].coverage.keyPathsProven | Should -BeFalse
                Assert-CoverageConsumersBlocked $f $Reason
            }
            else {
                $baseline = Restore-CoverageFixtureBaseline $syntaxBaseline
                $f = $baseline.fixture
                $path = $baseline.path
                $raw = $baseline.raw
                [IO.File]::WriteAllText($path, $Lua)
                $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
                $w.apply.outputSha256 = (Get-FileHash $path).Hash.ToLowerInvariant()
                $w.apply.outputSize = ([IO.File]::ReadAllBytes($path)).Length
                $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
                Save-CoverageWorkset $w $f.OutputPath
                foreach ($status in @('applying', 'applied')) {
                    $w.status = $status
                    $w.apply.status = if ($status -ceq 'applying') { 'pending' } else { 'applied' }
                    Save-CoverageWorkset $w $f.OutputPath
                    { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru } | Should -Throw "*coverage BLOCKED (OUTPUT)*$Reason*"
                    { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru } | Should -Throw "*coverage BLOCKED (OUTPUT)*$Reason*"
                    if ($status -ceq 'applied') {
                        { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                            -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru } | Should -Throw "*coverage BLOCKED (OUTPUT)*$Reason*"
                    }
                }
                [IO.File]::ReadAllText($path) | Should -BeExactly $Lua
            }
        }
    }

    # Scenario: A legal single trailing separator and the supported global aliases.
    # Purpose: Successful compilation retains all New/Apply/Receipt and retry paths.
    foreach ($testCase in @(
        @{ Prelude='' }, @{ Prelude='local mod=get_mod("Example");' },
        @{ Prelude='local Localize=Localize;' }, @{ Prelude='local mod=get_mod("Example"); local Localize=Localize;' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_AcceptsLegalSeparatorsAndBindings: $($testCase.Prelude)" -ForEach @($testCase) {
            $lua = $Prelude + 'return {a=1,k={en="K",["zh-tw"]="TW",},}'
            $f = New-CoverageFixture $lua $lua
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'ready'
            $path = Join-Path $f.StagingModPath 'Example_localization.lua'
            $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
            Copy-Item $path $raw
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).result | Should -BeExactly 'passed'
            (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru).idempotent | Should -BeTrue
            (& (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru).status | Should -BeExactly 'applied'
            (& (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
                -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -PassThru).result | Should -BeExactly 'passed'
            [IO.File]::ReadAllText($path) | Should -BeExactly $lua
        }
    }

    # Scenario: A passing test-created workset tries to carry its fake compiler into production.
    # Purpose: Explicit null restores the real compiler; JSON cannot authorize a test bypass.
    It 'InterT91_NeverDeserializesTheTestCompiler' {
        $lua = 'return {k={en="K",["zh-tw"]="TW"}}'
        $f = New-CoverageFixture $lua $lua
        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -PassThru
        $path = Join-Path $f.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
        Copy-Item $path $raw
        $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru
        $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $w.SyntaxCompilerForTest = 'valid'
        $w.new.SyntaxCompilerForTest = 'valid'
        $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
        Save-CoverageWorkset $w $f.OutputPath
        { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -SyntaxCompilerForTest $null -PassThru } | Should -Throw '*syntax_unverified_luajit_unavailable*'
        { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -SyntaxCompilerForTest $null -PassThru } | Should -Throw '*syntax_unverified_luajit_unavailable*'
        { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
            -RepositoryRoot $f.RepositoryRoot -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -SyntaxCompilerForTest $null -PassThru } | Should -Throw '*syntax_unverified_luajit_unavailable*'
    }

    # Scenario: Only an explicit executable with the pinned version is available.
    # Purpose: Verify the tool boundary without installing a real compiler in the consumer gate.
    foreach ($testCase in @(
        @{ Version='LuaJIT 2.1.1795687819 -- Copyright'; Status='pass'; Reason='luajit' }
        @{ Version='LuaJIT 2.1.0-beta3'; Status='blocked'; Reason='syntax_unverified_luajit_version_mismatch' }
        @{ Version='LuaJIT 2.1.17956878190'; Status='blocked'; Reason='syntax_unverified_luajit_version_mismatch' }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_ValidatesExplicitCompilerPin: $($testCase.Version)" -ForEach @($testCase) {
            InModuleScope LuaLocalizationScanner -Parameters @{ FakePath=(Join-Path $TestDrive 'luajit.exe'); Version=$Version; Status=$Status; Reason=$Reason } {
                Mock Test-Path { $true }
                Mock Test-PortableReparseItem { $false }
                Mock Get-LuaJitVersion { $Version }
                $check = Test-LuaJitTool -LuaJitPath $FakePath
                $check.status | Should -BeExactly $Status
                $check.id | Should -BeExactly $Reason
                $check.luajitIntegrity | Should -BeExactly 'none (no receipt supplied)'
                Should -Invoke Get-LuaJitVersion -Times 1 -Exactly -ParameterFilter { $LuaJitPath -ceq $FakePath }
                if ($Status -eq 'blocked') {
                    $doc = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes('return {k={en="K"}}')) -SourceId test -SyntaxCompilerForTest $null -LuaJitPath $FakePath
                    $doc.documentBlockedReasons | Should -Contain $Reason
                }
            }
        }
    }

    # Scenario: No path, a bare command, or a missing executable is supplied.
    # Purpose: Fail closed without command discovery and provide actionable installation guidance.
    foreach ($testCase in @(
        @{ Candidate='' }, @{ Candidate='luajit' }, @{ Candidate='missing' }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_BlocksWithoutAnExplicitExecutable: $($testCase.Candidate)" -ForEach @($testCase) {
            $candidatePath = if ($Candidate -eq 'missing') { Join-Path $TestDrive 'missing.exe' } else { $Candidate }
            $doc = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes('return {k={en="K"}}')) -SourceId test -SyntaxCompilerForTest $null -LuaJitPath $candidatePath
            $proof = Get-LocalizationSourceCoverage $doc
            $proof.keyPathsProven | Should -BeFalse
            $proof.blockedReasons | Should -Contain 'syntax_unverified_luajit_unavailable'
            InModuleScope LuaLocalizationScanner {
                $check = Test-LuaJitTool
                $check.remediation | Should -Match '3bfb8fa4ab970b36d42d108ead04e92341c49998'
                $check.remediation | Should -Match 'resolve_luajit\(\)'
                $check.remediation | Should -Match 'scripts/test_env/Install-LuaJIT.ps1'
            }
        }
    }

    # Scenario: A supplied compiler path is redirected by a reparse point.
    # Purpose: Reject before starting a process, using the ancestor-aware PathSafety boundary.
    It 'UnitT93_RejectsRedirectedCompilerBeforeLaunch' {
        InModuleScope LuaLocalizationScanner -Parameters @{ FakePath=(Join-Path $TestDrive 'luajit.exe') } {
            Mock Test-PortableReparseItem { $Path -ceq $FakePath }
            Mock Get-LuaJitVersion { throw 'Must not launch' }
            Invoke-LuaSyntaxCompiler ([Text.Encoding]::UTF8.GetBytes('return {}')) -LuaJitPath $FakePath | Should -BeExactly 'syntax_unverified_luajit_unsafe_path'
            Should -Invoke Test-PortableReparseItem -Times 1 -Exactly -ParameterFilter { $Path -ceq $FakePath }
            Should -Invoke Get-LuaJitVersion -Times 0 -Exactly
        }
    }
    # Scenario: A test compiler returns no usable verdict or throws.
    # Purpose: The injection boundary itself must never accidentally grant coverage.
    foreach ($testCase in @(
        @{ Case='null'; Compiler={ $null } }, @{ Case='boolean'; Compiler={ $true } },
        @{ Case='extra output'; Compiler={ 'valid'; 'valid' } }, @{ Case='exception'; Compiler={ throw 'compiler failure' } }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_RejectsMalformedCompilerVerdicts: $($testCase.Case)" -ForEach @($testCase) {
            $doc = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes('return {k={en="K"}}')) -SourceId test -SyntaxCompilerForTest $Compiler
            $proof = Get-LocalizationSourceCoverage $doc
            $proof.keyPathsProven | Should -BeFalse
            $proof.blockedReasons | Should -Contain 'syntax_unverified_compiler_failed'
        }
    }

    # Scenario: The pinned executable matches either installer receipt shape.
    # Purpose: Bind version, post-install SHA-256 and companion coverage before probing the executable.
    foreach ($testCase in @(
        @{ WithCompanions = $false }, @{ WithCompanions = $true }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_VerifiesCompilerReceiptBeforeTheVersionProbe: $($testCase.WithCompanions)" -ForEach @($testCase) {
            $fixture = New-CompilerReceiptFixture -WithCompanions:$WithCompanions
            if ($WithCompanions) {
                $receiptPath = $fixture.arguments.LuaJitReceiptPath
                [IO.File]::AppendAllText($receiptPath, ' ' * (64KB - (Get-Item -LiteralPath $receiptPath).Length))
            }
            InModuleScope LuaLocalizationScanner -Parameters @{ Tool = $fixture.arguments; Sha = $fixture.receipt.luajit.sha256; WithCompanions = $WithCompanions } {
                Mock Get-LuaJitVersion { 'LuaJIT 2.1.1795687819 -- Copyright' }
                $check = Test-LuaJitTool @Tool
                $check.status | Should -BeExactly 'pass'
                $check.luajitIntegrity | Should -BeExactly 'verified (receipt sha256 matches executable)'
                $check.luajitReceiptSha256Prefix | Should -BeExactly $Sha.Substring(0, 12)
                $check.luajitIntegrityScope | Should -Match 'replacement or damage after install'
                $check.luajitCompanions | Should -BeExactly $(if ($WithCompanions) {
                    'verified (receipt files match install directory)'
                } else { 'unchecked (receipt has no files table)' })
                Should -Invoke Get-LuaJitVersion -Times 1 -Exactly
            }
        }
    }

    # Scenario: The same drive-qualified executable is spelled with the Windows extended prefix.
    # Purpose: Bind equivalent Windows paths while retaining ordinary path semantics on other hosts.
    It 'UnitT96_NormalizesWindowsDrivePathsForCompilerReceiptBinding' {
        $fixture = New-CompilerReceiptFixture -WithCompanions
        InModuleScope LuaLocalizationScanner -Parameters @{ Tool = $fixture.arguments } {
            Mock Get-LuaJitVersion { 'LuaJIT 2.1.1795687819 -- Copyright' }
            $prefixed = '\\?\' + $Tool.LuaJitPath
            $check = Test-LuaJitTool -LuaJitPath $prefixed -LuaJitReceiptPath $Tool.LuaJitReceiptPath
            if ($IsWindows) {
                $check.status | Should -BeExactly 'pass'
                Should -Invoke Get-LuaJitVersion -Times 1 -Exactly -ParameterFilter { $LuaJitPath -ceq $Tool.LuaJitPath }
                $uncPath = '\\?\UNC\invalid\share\luajit.exe'
                Mock Test-PortableReparseItem { $false }
                Mock Test-Path { [IO.File]::Exists($LiteralPath) }
                Mock Test-PortableReparseItem { throw 'Unexpected UNC filesystem access' } -ParameterFilter { $Path -ceq $uncPath }
                Mock Test-Path { throw 'Unexpected UNC filesystem access' } -ParameterFilter { $LiteralPath -ceq $uncPath }
                $unc = Test-LuaJitTool -LuaJitPath $uncPath -LuaJitReceiptPath $Tool.LuaJitReceiptPath
                $unc.id | Should -BeExactly 'integrity_receipt_location_mismatch'
                Should -Invoke Test-PortableReparseItem -Times 0 -Exactly -ParameterFilter { $Path -ceq $uncPath }
                Should -Invoke Test-Path -Times 0 -Exactly -ParameterFilter { $LiteralPath -ceq $uncPath }
            }
            else {
                $check.id | Should -BeExactly 'integrity_receipt_location_mismatch' -Because 'the Windows prefix must have no special meaning on this host'
                Should -Invoke Get-LuaJitVersion -Times 0 -Exactly
            }
        }
    }

    # Scenario: A valid workset is generated and applied with explicit receipt evidence.
    # Purpose: Keep the runtime marker in each result and require callers to supply the receipt on retry.
    It 'InterT95_ReportsCompilerIntegrityWithoutChangingTheWorksetContract' {
        $fixture = New-CompilerReceiptFixture
        $tool = $fixture.arguments
        $f = New-CoverageFixture $validSyntaxLua $validSyntaxLua
        $new = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f @tool -PassThru
        $new.status | Should -BeExactly 'ready'
        $path = Join-Path $f.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
        [IO.File]::Copy($path, $raw)
        $receiptArguments = @{
            WorksetPath = $f.OutputPath; NewPath = $raw; MergedPath = $path
            RepositoryRoot = $f.RepositoryRoot; ExpectedBaseOid = $f.BaseOid; ExpectedModRelativePath = 'mods/Example'
        }
        $applied = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath @tool -PassThru
        $verified = & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receiptArguments @tool -PassThru
        $verified.result | Should -BeExactly 'passed'
        foreach ($result in @($new, $applied, $verified)) {
            $result.luajitIntegrity | Should -BeExactly 'verified (receipt sha256 matches executable)'
            $result.luajitReceiptSha256Prefix | Should -BeExactly $fixture.receipt.luajit.sha256.Substring(0, 12)
            $result.luajitCompanions | Should -BeExactly 'unchecked (receipt has no files table)'
        }
        $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $w.new.coverage.Contains('luajitIntegrity') | Should -BeFalse
        $w.LuaJitReceiptPath = $tool.LuaJitReceiptPath
        $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
        Save-CoverageWorkset $w $f.OutputPath
        [IO.File]::Delete($tool.LuaJitReceiptPath)
        $retry = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -PassThru
        $retry.idempotent | Should -BeTrue
        $noReceipt = @(
            $retry
            & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f | ConvertFrom-Json
            & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receiptArguments | ConvertFrom-Json
        )
        foreach ($result in $noReceipt) { $result.luajitIntegrity | Should -BeExactly 'none (no receipt supplied)' }
    }

    # Scenario: New, Apply and Receipt report LuaJIT evidence with a verified receipt, without one, and with a failed one.
    # Purpose: SYP-739 - every result states that no independent witness proves the LuaJIT build provenance.
    It 'InterT950_ReportsLuaJitProvenanceAsNotVerifiedInEveryResult' {
        $expected = 'NOT VERIFIED (no independent build witness)'
        $fixture = New-CompilerReceiptFixture
        $tool = $fixture.arguments
        $f = New-CoverageFixture $validSyntaxLua $validSyntaxLua
        $new = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f @tool -PassThru
        $new.status | Should -BeExactly 'ready'
        $path = Join-Path $f.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $f.OutputPath) 'new.lua'
        [IO.File]::Copy($path, $raw)
        $receiptArguments = @{
            WorksetPath = $f.OutputPath; NewPath = $raw; MergedPath = $path
            RepositoryRoot = $f.RepositoryRoot; ExpectedBaseOid = $f.BaseOid; ExpectedModRelativePath = 'mods/Example'
        }
        $verifiedResults = @(
            $new
            & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath @tool | ConvertFrom-Json -AsHashtable
            & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receiptArguments @tool | ConvertFrom-Json -AsHashtable
        )
        $unverifiedResults = @(
            & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f | ConvertFrom-Json -AsHashtable
            & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath | ConvertFrom-Json -AsHashtable
            & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receiptArguments | ConvertFrom-Json -AsHashtable
        )
        $blocked = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -LuaJitPath $tool.LuaJitPath `
            -LuaJitReceiptPath (Join-Path $TestDrive 'missing-install-receipt.json') | ConvertFrom-Json -AsHashtable
        $blocked.reason | Should -BeExactly 'integrity_receipt_unreadable'
        $blocked.luajitIntegrity | Should -BeExactly 'blocked (receipt verification failed)'
        foreach ($result in @($verifiedResults + $unverifiedResults + @($blocked))) {
            $result.Contains('luajitProvenance') | Should -BeTrue
            $result.luajitProvenance | Should -BeExactly $expected
        }
        foreach ($result in $verifiedResults) {
            $result.luajitIntegrity | Should -BeExactly 'verified (receipt sha256 matches executable)'
            $result.luajitIntegrityScope | Should -BeExactly 'Checks for replacement or damage after install. The receipt carries no MOD #439 build provenance.'
        }
        foreach ($result in $unverifiedResults) { $result.luajitIntegrity | Should -BeExactly 'none (no receipt supplied)' }
    }

    # Scenario: Each receipt failure is presented against usable Lua and a rehashed, seemingly applied workset.
    # Purpose: Block before compilation or writeback, including legacy-shaped worksets that claim successful Apply.
    foreach ($testCase in @(
        @{ Case = 'missing receipt'; Reason = 'unreadable' }
        @{ Case = 'relative receipt'; Reason = 'unreadable' }
        @{ Case = 'directory receipt'; Reason = 'unreadable' }
        @{ Case = 'oversized receipt'; Reason = 'unreadable' }
        @{ Case = 'array receipt'; Reason = 'invalid_json' }
        @{ Case = 'non-object luajit'; Reason = 'invalid_json' }
        @{ Case = 'duplicate JSON members'; Reason = 'invalid_json' }
        @{ Case = 'malformed JSON'; Reason = 'invalid_json' }
        @{ Case = 'wrong commit'; Reason = 'commit_mismatch' }
        @{ Case = 'NUL inside commit'; Reason = 'commit_mismatch' }
        @{ Case = 'zero-width space inside commit'; Reason = 'commit_mismatch' }
        @{ Case = 'version near miss'; Reason = 'version_mismatch' }
        @{ Case = 'missing executable argument'; Reason = 'executable_missing' }
        @{ Case = 'executable outside receipt layout'; Reason = 'location_mismatch' }
        @{ Case = 'changed executable bytes'; Reason = 'sha256_mismatch' }
        @{ Case = 'uppercase SHA'; Reason = 'sha256_mismatch' }
        @{ Case = 'files wrong type'; Reason = 'files_mismatch' }
        @{ Case = 'zero-width space inside companion path'; Reason = 'files_mismatch' }
        @{ Case = 'changed companion bytes'; Reason = 'files_mismatch' }
        @{ Case = 'missing companion'; Reason = 'files_mismatch' }
        @{ Case = 'unlisted file'; Reason = 'files_mismatch' }
        @{ Case = 'companion escapes install'; Reason = 'files_mismatch' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_BlocksInvalidCompilerReceiptAtEveryWorksetBoundary: $($testCase.Case)" -ForEach @($testCase) {
            $fixture = New-CompilerReceiptFixture -WithCompanions
            $tool = $fixture.arguments
            $receiptPath = $tool.LuaJitReceiptPath
            switch ($Case) {
                'missing receipt' { [IO.File]::Delete($receiptPath) }
                'relative receipt' { $tool.LuaJitReceiptPath = 'install-receipt.json' }
                'directory receipt' { $tool.LuaJitReceiptPath = $fixture.root }
                'oversized receipt' { [IO.File]::AppendAllText($receiptPath, ' ' * 16MB) }
                'array receipt' { [IO.File]::WriteAllText($receiptPath, '[{"luajit":{}}]') }
                'non-object luajit' { [IO.File]::WriteAllText($receiptPath, '{"luajit":[]}') }
                'duplicate JSON members' {
                    $json = [IO.File]::ReadAllText($receiptPath).Replace('"files": {', '"files": {"jit/vmdef.lua":false,')
                    [IO.File]::WriteAllText($receiptPath, $json)
                }
                'malformed JSON' { [IO.File]::WriteAllText($receiptPath, '{"luajit":') }
                'wrong commit' { $fixture.receipt.luajit.commit = '0' * 40; Save-CoverageWorkset $fixture.receipt $receiptPath }
                { $_ -in @('NUL inside commit', 'zero-width space inside commit') } {
                    $character = if ($Case -eq 'NUL inside commit') { [char]0 } else { [char]0x200B }
                    $fixture.receipt.luajit.commit = $fixture.receipt.luajit.commit.Insert(10, $character)
                    Save-CoverageWorkset $fixture.receipt $receiptPath
                }
                'version near miss' { $fixture.receipt.luajit.version = 'LuaJIT 2.1.17956878190'; Save-CoverageWorkset $fixture.receipt $receiptPath }
                'missing executable argument' { $tool.Remove('LuaJitPath') }
                'executable outside receipt layout' {
                    $outside = Join-Path $fixture.root ('outside-' + [IO.Path]::GetFileName($tool.LuaJitPath))
                    [IO.File]::Copy($tool.LuaJitPath, $outside)
                    $tool.LuaJitPath = $outside
                }
                'changed executable bytes' { [IO.File]::AppendAllText($tool.LuaJitPath, 'changed') }
                'uppercase SHA' {
                    $fixture.receipt.luajit.sha256 = $fixture.receipt.luajit.sha256.ToUpperInvariant()
                    Save-CoverageWorkset $fixture.receipt $receiptPath
                }
                'files wrong type' { $fixture.receipt.luajit.files = @(); Save-CoverageWorkset $fixture.receipt $receiptPath }
                'zero-width space inside companion path' {
                    $json = [IO.File]::ReadAllText($receiptPath).Replace('jit/vmdef.lua', 'jit/vm\u200bdef.lua', [StringComparison]::Ordinal)
                    [IO.File]::WriteAllText($receiptPath, $json)
                }
                'changed companion bytes' { [IO.File]::AppendAllText($fixture.companion, 'changed') }
                'missing companion' { [IO.File]::Delete($fixture.companion) }
                'unlisted file' { [IO.File]::WriteAllText((Join-Path $fixture.install 'unexpected.dll'), 'extra') }
                'companion escapes install' {
                    $fixture.receipt.luajit.files['../outside.dll'] = '0' * 64
                    Save-CoverageWorkset $fixture.receipt $receiptPath
                }
            }
            $code = 'integrity_receipt_' + $Reason
            $doc = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($validSyntaxLua)) -SourceId test @tool
            $proof = Get-LocalizationSourceCoverage $doc
            $proof.blockedReasons | Should -Contain $code
            $proof.keyPathsProven | Should -BeFalse
            $baseline = Restore-CoverageFixtureBaseline $syntaxBaseline
            $f = $baseline.fixture
            $fresh = New-CoverageFixture $validSyntaxLua $validSyntaxLua
            Test-Path -LiteralPath $fresh.OutputPath | Should -BeFalse
            $new = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @fresh @tool -PassThru
            $new.status | Should -BeExactly 'blocked'
            $new.reason | Should -BeExactly $code
            Assert-LocalizationBlockingContractShape $new 'technical-block'
            @($new.blockers).Count | Should -Be 1
            $new.blockers[0].code | Should -BeExactly $code
            $new.blockers[0].stage | Should -BeExactly 'luajit-integrity'
            $new.blockers[0].humanDecision | Should -BeNullOrEmpty
            Test-Path -LiteralPath $fresh.OutputPath | Should -BeFalse
            $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $w.old.Remove('coverage')
            $w.old.Remove('repositoryRoot')
            $w.new.Remove('coverage')
            $w.new.Remove('coverageInputBase64')
            $w.new.Remove('zhTwSurvival')
            $w.luajitIntegrity = 'verified (receipt sha256 matches executable)'
            $w.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $w
            Save-CoverageWorkset $w $f.OutputPath
            $worksetHash = (Get-FileHash -LiteralPath $f.OutputPath).Hash
            $new = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f @tool -PassThru
            $new.status | Should -BeExactly 'blocked'
            $new.reason | Should -BeExactly $code
            Assert-LocalizationBlockingContractShape $new 'technical-block'
            $new.blockers[0].stage | Should -BeExactly 'luajit-integrity'
            { & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath @tool -PassThru } |
                Should -Throw "*coverage BLOCKED*$code*"
            $receiptArguments = @{
                WorksetPath = $f.OutputPath; NewPath = $baseline.raw; MergedPath = $baseline.path
                RepositoryRoot = $f.RepositoryRoot; ExpectedBaseOid = $f.BaseOid; ExpectedModRelativePath = 'mods/Example'
            }
            { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receiptArguments @tool -PassThru } |
                Should -Throw "*coverage BLOCKED*$code*"
            (Get-FileHash -LiteralPath $f.OutputPath).Hash | Should -BeExactly $worksetHash
        }
    }

    # Scenario: The receipt is accessed through a reparse-point ancestor.
    # Purpose: Reject the receipt before trusting its contents or running the version probe.
    It 'UnitT97_RejectsAReparsePointInTheReceiptPath' {
        $fixture = New-CompilerReceiptFixture
        $tool = $fixture.arguments
        $redirect = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $kind = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
        $created = $false
        try {
            $null = New-Item -ItemType $kind -Path $redirect -Target $fixture.root -ErrorAction Stop
            $created = $true
        }
        catch {
            Write-Warning "This host could not create a $kind. Exercising the PathSafety rejection through the existing mock seam."
        }
        if ($created) { $tool.LuaJitReceiptPath = Join-Path $redirect 'install-receipt.json' }
        InModuleScope LuaLocalizationScanner -Parameters @{ Tool = $tool; Created = $created } {
            if (-not $Created) {
                Mock Test-PortableReparseItem { $Path -ceq $Tool.LuaJitReceiptPath }
            }
            Mock Get-LuaJitVersion { throw 'Must not launch' }
            $check = Test-LuaJitTool @Tool
            $check.status | Should -BeExactly 'blocked'
            $check.id | Should -BeExactly 'integrity_receipt_unreadable'
            Should -Invoke Get-LuaJitVersion -Times 0 -Exactly
        }
    }
}

Describe 'Localization string library inventory' -Tag 'ExecutionRuntime' {
    BeforeAll {
        . "$PSScriptRoot/LocalizationStringInventorySupport.ps1"
        . "$PSScriptRoot/LocalizationRuntimeIdentitySupport.ps1"
        $inventoryPath = "$PSScriptRoot/fixtures/localization-execution/string-library-inventory.json"
        $recordPath = "$PSScriptRoot/fixtures/localization-execution/string-library-recorded.json"
    }

    It 'InterT743Fix14b_StringLibraryNamesAndIdentityGroupsMatchPinnedRuntime' {
        $expected = Get-Content -Raw -LiteralPath $inventoryPath | ConvertFrom-Json -AsHashtable
        Assert-LocalizationRuntimeSha256 $expected.luaJitSha256
        if ($ExecutionTestRuntime) {
            $observed = Get-LocalizationStringInventory -LuaJitPath $ExecutionTestRuntime.LuaJitPath
            Assert-LocalizationRuntimeSha256 $observed.luaJitSha256 -Runtime $ExecutionTestRuntime
            # A receipt-verified pinned build may differ in bytes; names and identity groups may not.
            $expected.luaJitSha256 = $observed.luaJitSha256
            if ($null -ne $ExecutionStringInventoryCapture) {
                $ExecutionStringInventoryCapture.Clear()
                foreach ($key in $observed.Keys) { $ExecutionStringInventoryCapture[$key] = $observed[$key] }
            }
        } else {
            $observed = Get-Content -Raw -LiteralPath $recordPath | ConvertFrom-Json -AsHashtable
        }
        (ConvertTo-Json -InputObject $observed -Depth 8 -Compress) |
            Should -BeExactly (ConvertTo-Json -InputObject $expected -Depth 8 -Compress)
    }
}

Describe 'Localization Lua builtin inventory' -Tag 'ExecutionRuntime' {
    BeforeAll {
        . "$PSScriptRoot/LocalizationBuiltinInventorySupport.ps1"
        . "$PSScriptRoot/LocalizationRuntimeIdentitySupport.ps1"
        . "$PSScriptRoot/LocalizationFix15bCases.ps1"
        $inventoryPath = "$PSScriptRoot/fixtures/localization-execution/lua-builtins-inventory.json"
        $recordPath = "$PSScriptRoot/fixtures/localization-execution/lua-builtins-recorded.json"
    }
    It 'InterT743Fix15b_AllLuaBuiltinsMatchPinnedRuntimeAndHaveCoverage' {
        $inventory = Get-Content -Raw -LiteralPath $inventoryPath | ConvertFrom-Json -AsHashtable
        Assert-LocalizationRuntimeSha256 $inventory.luaJitSha256
        $expected = [ordered]@{ luaJitSha256=$inventory.luaJitSha256; functions=@(foreach ($item in $inventory.functions) {
            [ordered]@{ name=$item.name; library=$item.library; source=$item.source; lineDefined=$item.lineDefined }
        }) }
        if ($ExecutionTestRuntime) {
            $observed = Get-LocalizationBuiltinInventory -LuaJitPath $ExecutionTestRuntime.LuaJitPath
            Assert-LocalizationRuntimeSha256 $observed.luaJitSha256 -Runtime $ExecutionTestRuntime
            $expected.luaJitSha256 = $observed.luaJitSha256
            if ($null -ne $ExecutionBuiltinInventoryCapture) {
                $ExecutionBuiltinInventoryCapture.Clear()
                foreach ($key in $observed.Keys) { $ExecutionBuiltinInventoryCapture[$key] = $observed[$key] }
            }
        } else {
            $observed = Get-Content -Raw -LiteralPath $recordPath | ConvertFrom-Json -AsHashtable
        }
        (ConvertTo-Json -InputObject $observed -Depth 8 -Compress) |
            Should -BeExactly (ConvertTo-Json -InputObject $expected -Depth 8 -Compress)
        $covered = @(Get-LocalizationFix15bOperations | ForEach-Object builtin | Sort-Object -CaseSensitive)
        $accessible = @($inventory.functions | Where-Object guestAccessible | ForEach-Object name | Sort-Object -CaseSensitive)
        (ConvertTo-Json -InputObject $covered -Compress) | Should -BeExactly (ConvertTo-Json -InputObject $accessible -Compress)
        foreach ($item in $inventory.functions) {
            $item.binding | Should -Not -BeNullOrEmpty
            # New inaccessible members need explicit blocker tests before updating the inventory.
            $item.guestAccessible | Should -BeTrue
        }
    }
    It 'InterT743Fix15b_HostIdentityAndTaintProbesReplayWithDriverAndRuntimeHashes' {
        if ($ExecutionTestRuntime) {
            $observed = Get-LocalizationBuiltinHostProbes -LuaJitPath $ExecutionTestRuntime.LuaJitPath
            if ($null -ne $ExecutionBuiltinProbeCapture) {
                $ExecutionBuiltinProbeCapture.Clear()
                foreach ($key in $observed.Keys) { $ExecutionBuiltinProbeCapture[$key] = $observed[$key] }
            }
        } else {
            $probePath = "$PSScriptRoot/fixtures/localization-execution/lua-builtins-probes-recorded.json"
            $observed = Get-Content -Raw -LiteralPath $probePath | ConvertFrom-Json -AsHashtable
        }
        if ($ExecutionTestRuntime) {
            Assert-LocalizationRuntimeSha256 $observed.luaJitSha256 -Runtime $ExecutionTestRuntime
        } else {
            Assert-LocalizationRuntimeSha256 $observed.luaJitSha256
            $inventoryPath = "$PSScriptRoot/fixtures/localization-execution/lua-builtins-inventory.json"
            $observed.luaJitSha256 | Should -BeExactly (Get-Content -Raw -LiteralPath $inventoryPath | ConvertFrom-Json -AsHashtable).luaJitSha256
        }
        $driver = "$PSScriptRoot/../skills/auto-update-darktide-mod/assets/localization-exec-driver.lua"
        $observed.driverSha256 | Should -BeExactly (Get-FileHash -LiteralPath $driver -Algorithm SHA256).Hash.ToLowerInvariant()
        $observed.results.Count | Should -Be 3
        $observed.results[0].name | Should -BeExactly 'LocalizationChunkOwner.LuaJIT.lua'
        $observed.results[0].output | Should -BeExactly 'chunk owners: unregistered rejected, distinct sources and internal identity passed'
        $observed.results[1].name | Should -BeExactly 'LocalizationTaintIdentity.LuaJIT.lua'
        $observed.results[1].output | Should -BeExactly 'identity walkers: main/game mark/find, wrappers and registered helpers passed'
        $observed.results[2].name | Should -BeExactly 'LocalizationMainFrameIdentity.LuaJIT.lua'
        $observed.results[2].output | Should -BeExactly 'main frames: registered accepted, unregistered identity skipped by reader and hook'
        foreach ($probe in $observed.results) {
            $probe.sha256 | Should -BeExactly (Get-FileHash -LiteralPath "$PSScriptRoot/runtime/$($probe.name)" -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    }
}

Describe 'Localization runtime inventory identity' {
    BeforeAll {
        . "$PSScriptRoot/LocalizationRuntimeIdentitySupport.ps1"
        $scannerModule = Import-Module "$PSScriptRoot/../skills/auto-update-darktide-mod/scripts/LuaLocalizationScanner.psm1" -PassThru
        function New-RuntimeIdentityFixture {
            $commit = '3bfb8fa4ab970b36d42d108ead04e92341c49998'
            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $install = Join-Path $root "luajit/$commit"
            $null = [IO.Directory]::CreateDirectory($install)
            $executable = Join-Path $install $(if ($IsWindows) { 'luajit.exe' } else { 'luajit' })
            [IO.File]::WriteAllBytes($executable, [byte[]]@(0, 1, 2, 255))
            $receipt = [ordered]@{ luajit = [ordered]@{
                commit = $commit
                version = 'LuaJIT 2.1.1795687819 -- Copyright'
                sha256 = (Get-FileHash -LiteralPath $executable -Algorithm SHA256).Hash.ToLowerInvariant()
                installedAtUtc = '2026-12-09T00:00:00Z'
            } }
            $receiptPath = Join-Path $root 'install-receipt.json'
            [IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json -Depth 5))
            @{ receipt = $receipt; receiptPath = $receiptPath; sha256 = $receipt.luajit.sha256
                runtime = @{ LuaJitPath = $executable; LuaJitReceiptPath = $receiptPath } }
        }
    }
    BeforeEach {
        Mock -ModuleName LuaLocalizationScanner Get-LuaJitVersion { 'LuaJIT 2.1.1795687819 -- Copyright (C) 2005-2026 Mike Pall.' }
    }

    It 'InterT743Fix22_AcceptsTheBinaryNamedByAVerifiedReceipt' {
        $fixture = New-RuntimeIdentityFixture
        { Assert-LocalizationRuntimeSha256 $fixture.sha256 -Runtime $fixture.runtime } | Should -Not -Throw
        { Assert-LocalizationRuntimeSha256 $fixture.sha256 } | Should -Not -Throw
    }

    It 'InterT743Fix22_RejectsNonCanonicalRecordedHashes (<Case>)' -ForEach @(
        @{ Case = 'empty'; Value = '' }
        @{ Case = 'uppercase hex'; Value = 'A' * 64 }
        @{ Case = '63 hex digits'; Value = 'a' * 63 }
        @{ Case = 'non-hex digits'; Value = 'g' * 64 }
    ) {
        { Assert-LocalizationRuntimeSha256 $Value } | Should -Throw '*not canonical*'
    }

    It 'InterT743Fix22_RejectsAnUnverifiedRuntime (<Case>)' -ForEach @(
        @{ Case = 'wrong receipt version'; Pattern = '*not receipt-verified: integrity_receipt_version_mismatch*' }
        @{ Case = 'wrong binary version'; Pattern = '*not receipt-verified: syntax_unverified_luajit_version_mismatch*' }
        @{ Case = 'wrong source commit'; Pattern = '*not receipt-verified: integrity_receipt_commit_mismatch*' }
        @{ Case = 'missing receipt'; Pattern = '*not receipt-verified: integrity_receipt_unreadable*' }
        @{ Case = 'no receipt argument'; Pattern = '*requires a managed-install receipt*' }
        @{ Case = 'invalid receipt JSON'; Pattern = '*not receipt-verified: integrity_receipt_invalid_json*' }
        @{ Case = 'receipt hash differs from binary'; Pattern = '*not receipt-verified: integrity_receipt_sha256_mismatch*' }
        @{ Case = 'observed hash differs from receipt'; Pattern = '*differs from the verified receipt*' }
    ) {
        $fixture = New-RuntimeIdentityFixture
        $sha = $fixture.sha256
        switch ($Case) {
            'wrong receipt version' {
                $fixture.receipt.luajit.version = 'LuaJIT 2.1.1795687818 -- Copyright'
                [IO.File]::WriteAllText($fixture.receiptPath, ($fixture.receipt | ConvertTo-Json -Depth 5))
            }
            'wrong binary version' {
                Mock -ModuleName LuaLocalizationScanner Get-LuaJitVersion { 'LuaJIT 2.1.1795687818 -- Copyright' }
            }
            'wrong source commit' {
                $fixture.receipt.luajit.commit = '0' * 40
                [IO.File]::WriteAllText($fixture.receiptPath, ($fixture.receipt | ConvertTo-Json -Depth 5))
            }
            'missing receipt' { [IO.File]::Delete($fixture.receiptPath) }
            'no receipt argument' { $fixture.runtime.LuaJitReceiptPath = '' }
            'invalid receipt JSON' { [IO.File]::WriteAllText($fixture.receiptPath, '{"luajit":') }
            'receipt hash differs from binary' { [IO.File]::AppendAllText($fixture.runtime.LuaJitPath, 'changed') }
            'observed hash differs from receipt' { $sha = 'f' * 64 }
        }
        { Assert-LocalizationRuntimeSha256 $sha -Runtime $fixture.runtime } | Should -Throw $Pattern
    }

    It 'InterT743Fix22_CommittedFixturesShareOneRecordedRuntimeHash' {
        $root = "$PSScriptRoot/fixtures/localization-execution"
        { Assert-LocalizationRecordedRuntimeIdentity -FixtureRoot $root } | Should -Not -Throw
    }

    It 'InterT743Fix22_RejectsFixturesRecordedByDifferentRuntimes (<File>)' -ForEach @(
        @{ File = 'string-library-inventory.json' }
        @{ File = 'string-library-recorded.json' }
        @{ File = 'lua-builtins-inventory.json' }
        @{ File = 'lua-builtins-recorded.json' }
        @{ File = 'lua-builtins-probes-recorded.json' }
    ) {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($root)
        foreach ($name in Get-LocalizationRecordedRuntimeFixtureNames) {
            [IO.File]::WriteAllText((Join-Path $root $name), (@{ luaJitSha256 = 'a' * 64 } | ConvertTo-Json))
        }
        { Assert-LocalizationRecordedRuntimeIdentity -FixtureRoot $root } | Should -Not -Throw
        [IO.File]::WriteAllText((Join-Path $root $File), (@{ luaJitSha256 = 'b' * 64 } | ConvertTo-Json))
        { Assert-LocalizationRecordedRuntimeIdentity -FixtureRoot $root } | Should -Throw "*$File*"
    }

    It 'InterT743Fix23_RegenerationWithANewRuntimeHashUpdatesOnlyTheInventoryHashes' {
        $source = "$PSScriptRoot/fixtures/localization-execution"
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($root)
        foreach ($name in Get-LocalizationRecordedRuntimeFixtureNames) {
            Copy-Item -LiteralPath (Join-Path $source $name) -Destination (Join-Path $root $name)
        }
        $oldSha = [string]([IO.File]::ReadAllText((Join-Path $root 'string-library-inventory.json')) | ConvertFrom-Json -AsHashtable).luaJitSha256
        $newSha = if ($oldSha -ceq ('c' * 64)) { 'd' * 64 } else { 'c' * 64 }
        $originals = @{}
        foreach ($name in Get-LocalizationReviewedRuntimeInventoryNames) { $originals[$name] = [IO.File]::ReadAllBytes((Join-Path $root $name)) }
        # A regeneration on a different receipt-verified build rewrites the three recorded files.
        foreach ($name in @('string-library-recorded.json', 'lua-builtins-recorded.json', 'lua-builtins-probes-recorded.json')) {
            $path = Join-Path $root $name
            [IO.File]::WriteAllText($path, [IO.File]::ReadAllText($path).Replace($oldSha, $newSha))
        }
        { Assert-LocalizationRecordedRuntimeIdentity -FixtureRoot $root } | Should -Throw '*records LuaJIT SHA-256*'

        Update-LocalizationReviewedRuntimeInventories -FixtureRoot $root -Sha256 $newSha

        { Assert-LocalizationRecordedRuntimeIdentity -FixtureRoot $root } | Should -Not -Throw
        foreach ($name in Get-LocalizationReviewedRuntimeInventoryNames) {
            $updated = [IO.File]::ReadAllBytes((Join-Path $root $name))
            ([IO.File]::ReadAllText((Join-Path $root $name)) | ConvertFrom-Json -AsHashtable).luaJitSha256 | Should -BeExactly $newSha
            $expected = [Text.Encoding]::UTF8.GetBytes([Text.Encoding]::UTF8.GetString($originals[$name]).Replace($oldSha, $newSha))
            $updated.Length | Should -Be $originals[$name].Length
            [Convert]::ToHexString($updated) | Should -BeExactly ([Convert]::ToHexString($expected))
        }
        $regenerate = Get-Content -Raw -LiteralPath "$PSScriptRoot/runtime/LuaLocalizationExecution.LuaJIT.ps1"
        $regenerate | Should -Match 'Update-LocalizationReviewedRuntimeInventories -FixtureRoot'
    }

    It 'InterT743Fix23_InventoryHashUpdateRejectsAmbiguousOrInvalidInput (<Case>)' -ForEach @(
        @{ Case = 'no top-level hash line'; Text = "{`n  `"functions`": []`n}`n"; Sha = 'c' * 64; Pattern = '*exactly one top-level luaJitSha256*' }
        @{ Case = 'two hash lines'; Text = "{`n  `"luaJitSha256`": `"$('a' * 64)`",`n  `"luaJitSha256`": `"$('b' * 64)`",`n  `"functions`": []`n}`n"; Sha = 'c' * 64; Pattern = '*exactly one top-level luaJitSha256*' }
        @{ Case = 'non-canonical new hash'; Text = "{`n  `"luaJitSha256`": `"$('a' * 64)`",`n  `"functions`": []`n}`n"; Sha = 'A' * 64; Pattern = '*not canonical*' }
    ) {
        $path = Join-Path $TestDrive "$([guid]::NewGuid().ToString('N')).json"
        [IO.File]::WriteAllText($path, $Text)
        { Set-LocalizationInventoryRuntimeSha256 -Path $path -Sha256 $Sha } | Should -Throw $Pattern
        [IO.File]::ReadAllText($path) | Should -BeExactly $Text
    }

    It 'InterT743Fix22_RejectsAMissingOrNonCanonicalRecordedRuntimeHash' {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($root)
        foreach ($name in Get-LocalizationRecordedRuntimeFixtureNames) {
            [IO.File]::WriteAllText((Join-Path $root $name), (@{ luaJitSha256 = 'A' * 64 } | ConvertTo-Json))
        }
        { Assert-LocalizationRecordedRuntimeIdentity -FixtureRoot $root } | Should -Throw '*not canonical*'
        [IO.File]::Delete((Join-Path $root 'lua-builtins-recorded.json'))
        { Assert-LocalizationRecordedRuntimeIdentity -FixtureRoot $root } | Should -Throw
    }
}

Describe 'Localization execution cross-checks' -Tag 'ExecutionRuntime' {
    # Allocate concrete case IDs during Pester discovery.
    $testCaseNumber = 999
    . "$PSScriptRoot/LocalizationFix11Cases.ps1"
    . "$PSScriptRoot/LocalizationFix12Cases.ps1"
    . "$PSScriptRoot/LocalizationFix15Cases.ps1"
    . "$PSScriptRoot/LocalizationFix15bCases.ps1"
    . "$PSScriptRoot/LocalizationFix16Cases.ps1"
    . "$PSScriptRoot/LocalizationNativeBackendCases.ps1"
    . "$PSScriptRoot/LocalizationAccumulatorAliasCases.ps1"
    . "$PSScriptRoot/LocalizationEnemyRegistryCases.ps1"

    BeforeAll {
        . "$PSScriptRoot/LocalizationExecutionFixtureSupport.ps1"
        . "$PSScriptRoot/LocalizationNativeBackendCases.ps1"
        . "$PSScriptRoot/LocalizationAccumulatorAliasCases.ps1"
        . "$PSScriptRoot/LocalizationEnemyRegistryCases.ps1"
        . "$PSScriptRoot/LocalizationFix10Cases.ps1"
        . "$PSScriptRoot/LocalizationFix11Cases.ps1"
        . "$PSScriptRoot/LocalizationFix12Cases.ps1"
        . "$PSScriptRoot/LocalizationFix15Cases.ps1"
        . "$PSScriptRoot/LocalizationFix15bCases.ps1"
        . "$PSScriptRoot/LocalizationFix16Cases.ps1"
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $runtime = @{}
        $syntax = @{}
        if ($ExecutionTestRuntime) {
            $runtime = $ExecutionTestRuntime.Clone()
            $syntax = $ExecutionTestRuntime.Clone()
        } else {
            $syntax.SyntaxCompilerForTest = { 'valid' }
        }
        $fixtureEngine = $null
        if (-not $ExecutionTestRuntime -or $null -ne $ExecutionFixtureRecords) {
            $fixtureEngine = New-LocalizationExecutionFixtureEngine -FixtureDirectory "$PSScriptRoot/fixtures/localization-execution" -Runtime $ExecutionTestRuntime -Records $ExecutionFixtureRecords
        }
        if ($runtime.ContainsKey('ExecutionEngineForTest')) { $runtime.Remove('ExecutionEngineForTest') }
        $executionTranslationRepositoryTemplate = Join-Path $TestDrive 'execution-translation-template'
        New-TestTranslationRepositoryTemplate -RepositoryRoot $executionTranslationRepositoryTemplate
        $scripts = "$PSScriptRoot/../skills/auto-update-darktide-mod/scripts"
        Import-Module "$scripts/LuaLocalizationScanner.psm1" -Force
        Import-Module "$scripts/LocalizationWorksetContract.psm1" -Force
        Import-Module "$scripts/LocalizationCoverage.psm1" -Force
        Import-Module "$scripts/LuaLocalizationExecution.psm1" -Force
        $gameSourceRoot = Join-Path $PSScriptRoot 'fixtures/game-source'
        $gameSourcePin = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'fixtures/game-source-pin.json') -Raw |
            ConvertFrom-Json -AsHashtable
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $gameSourcePin
        $gameSourceRuntime = $runtime.Clone()
        $gameSourceRuntime.GameSourceRoot = $gameSourceRoot
        $gameSourceWorksetRuntime = $gameSourceRuntime.Clone()
        if ($syntax.ContainsKey('SyntaxCompilerForTest')) {
            $gameSourceWorksetRuntime.SyntaxCompilerForTest = $syntax.SyntaxCompilerForTest
        }
        function Read-ExecutionSource([string] $Source) {
            $bytes = [Text.Encoding]::UTF8.GetBytes($Source)
            @{ bytes=$bytes; doc=(Get-LuaLocalizationDocument -SourceId test -Bytes $bytes @syntax) }
        }
        function Invoke-GameSourceExecution([string] $Source, [string] $Root = $gameSourceRoot,
            [Collections.IDictionary] $Pin = $gameSourcePin) {
            Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $Pin
            $parameters = @{ Bytes=[Text.Encoding]::UTF8.GetBytes($Source); GameSourceRoot=$Root }
            if ($runtime.ContainsKey('LuaJitPath') -and $runtime['LuaJitPath']) {
                $parameters.LuaJitPath = $runtime.LuaJitPath
                $parameters.LuaJitReceiptPath = $runtime.LuaJitReceiptPath
            }
            Invoke-LuaLocalizationExecution @parameters
        }
        function New-ExecutionCoverageFixture([string] $Old, [string] $New) {
            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            Copy-Item -LiteralPath $executionTranslationRepositoryTemplate -Destination $root -Recurse -Force
            $mod = Join-Path $root 'mods/Example'
            $oldPath = Join-Path $mod 'Example_localization.lua'
            $null = [IO.Directory]::CreateDirectory($mod)
            [IO.File]::WriteAllText($oldPath, $Old)
            & git -C $root add -- mods
            if ($LASTEXITCODE) { throw 'Cannot stage OLD localization in execution fixture.' }
            & git -C $root commit --quiet -m fixture
            if ($LASTEXITCODE) { throw 'Cannot initialize execution fixture.' }
            $baseOid = (& git -C $root rev-parse HEAD).Trim()
            if ($LASTEXITCODE) { throw 'Cannot resolve execution fixture base commit.' }
            $run = Join-Path $root 'runs/review'
            $stage = Join-Path $run 'staging/localization-workset-input/Example'
            $null = [IO.Directory]::CreateDirectory($stage)
            $null = [IO.Directory]::CreateDirectory((Join-Path $run 'review-artifacts'))
            [IO.File]::WriteAllText((Join-Path $stage 'Example_localization.lua'), $New)
            @{
                RepositoryRoot = $root; BaseOid = $baseOid
                ModRelativePath = 'mods/Example'; StagingModPath = $stage; SourceId = 'coverage'
                OutputPath = Join-Path $run 'review-artifacts/localization-workset.json'
            }
        }
        function Save-ExecutionCoverageWorkset($Workset, [string] $Path) {
            $Workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $Path -Encoding utf8
        }
        function New-GameSourceFixtureRoot {
            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path $root
            Copy-Item -Path (Join-Path $gameSourceRoot '*') -Destination $root -Recurse
            $root
        }
        function New-Fix9GameSource([Collections.IDictionary] $Modules) {
            $root = New-GameSourceFixtureRoot
            $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
            foreach ($path in $Modules.Keys) {
                $fullPath = Join-Path $root $path
                $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $fullPath))
                $bytes = [Text.UTF8Encoding]::new($false).GetBytes([string]$Modules[$path])
                [IO.File]::WriteAllBytes($fullPath, $bytes)
                $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
            }
            @{ root=$root; pin=$pin }
        }
        function New-GeneratedGameSource([switch] $IncludeGeneratedTranslation, [switch] $StaticRed,
            [switch] $AddNewGeneratedKey) {
            $staticRedRow = if ($StaticRed) { 'red = { en = "Static red", ["zh-tw"] = "既有" },' } else { '' }
            $generatedTranslation = if ($IncludeGeneratedTranslation) { ', ["zh-tw"] = "動態翻譯"' } else { '' }
            $newGenerated = if ($AddNewGeneratedKey) { 'local newKey = "new_only"; loc[newKey] = { en = "New generated" }' } else { '' }
            @"
local InputUtils = require("scripts/managers/input/input_utils")
local loc = {
    entry = { en = "Static", ["zh-tw"] = "保留" },
    $staticRedRow
}
for _, colorName in ipairs(Color.list) do
    local values = Color[colorName](255, true)
    loc[colorName] = { en = InputUtils.apply_color_to_input_text(string.trim(colorName), values)$generatedTranslation }
end
$newGenerated
return loc
"@
        }
    }
    BeforeEach { Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $gameSourcePin }

    It 'InterT743Fix16_<Name>' -TestCases @(Get-LocalizationFix16Cases | ForEach-Object { @{ Name=$_.name; Case=$_ } }) {
        $harness = New-Fix9GameSource $Case.modules
        Set-LocalizationFix12Pin $harness.pin $Case
        $phases = [Collections.Generic.List[string]]::new()
        $fixtureRunner = $fixtureEngine
        $testRuntime = $runtime
        $trackingEngine = {
            param($Driver, $InputSha, [byte[]] $Packet, $RunProcess)
            $phases.Add([Text.Encoding]::ASCII.GetString($Packet, 0, [Array]::IndexOf($Packet, [byte]10)))
            if ($null -ne $fixtureRunner) { return & $fixtureRunner $Driver $InputSha $Packet $RunProcess }
            try { return & $RunProcess $testRuntime.LuaJitPath $Driver $Packet }
            catch {
                if ($_.Exception.Message -cnotmatch '^execution_[a-z_]+:') { throw }
                return [ordered]@{ failure=$_.Exception.Message }
            }
        }.GetNewClosure()
        Set-LocalizationExecutionTestContext -Engine $trackingEngine -Pin $harness.pin
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($Case.source)) -GameSourceRoot $harness.root @runtime
        $success = $Case.ContainsKey('success') -and $Case.success
        $run.succeeded | Should -Be $success -Because "$($Case.name): $($run.blockers | ConvertTo-Json -Compress)"
        if ($success) { $run.output.units['return/entry'].en | Should -BeExactly $Case.value }
        else {
            $run.blockers[0].code | Should -BeExactly $Case.code -Because $Case.name
            if ($Case.ContainsKey('key')) { $run.blockers[0].key | Should -BeExactly $Case.key }
        }
        if ($Case.ContainsKey('immediate') -and $Case.immediate) {
            $phases.Count | Should -Be 1
            $phases[0] | Should -BeExactly 'raw'
        }
    }

    It 'InterT743Fix15b_<Name>' -TestCases @(Get-LocalizationFix15bCases | ForEach-Object { @{ Name=$_.name; Case=$_ } }) {
        $harness = New-Fix9GameSource $Case.modules
        if ($Case.ContainsKey('exportScalar') -and $Case.exportScalar) { Set-LocalizationFix12Pin $harness.pin $Case }
        $phases = [Collections.Generic.List[string]]::new()
        $fixtureRunner = $fixtureEngine
        $testRuntime = $runtime
        $trackingEngine = {
            param($Driver, $InputSha, [byte[]] $Packet, $RunProcess)
            $phases.Add([Text.Encoding]::ASCII.GetString($Packet, 0, [Array]::IndexOf($Packet, [byte]10)))
            if ($null -ne $fixtureRunner) { return & $fixtureRunner $Driver $InputSha $Packet $RunProcess }
            try { return & $RunProcess $testRuntime.LuaJitPath $Driver $Packet }
            catch {
                if ($_.Exception.Message -cnotmatch '^execution_[a-z_]+:') { throw }
                return [ordered]@{ failure=$_.Exception.Message }
            }
        }.GetNewClosure()
        Set-LocalizationExecutionTestContext -Engine $trackingEngine -Pin $harness.pin
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($Case.source)) -GameSourceRoot $harness.root @runtime
        $success = $Case.ContainsKey('success') -and $Case.success
        $run.succeeded | Should -Be $success -Because "$($Case.name): $($run.blockers | ConvertTo-Json -Compress)"
        if ($success) { $run.output.units['return/entry'].en | Should -BeExactly $Case.value }
        else {
            $run.blockers[0].code | Should -BeExactly $Case.code -Because $Case.name
            if ($Case.ContainsKey('key')) { $run.blockers[0].key | Should -BeExactly $Case.key }
        }
        if ($Case.ContainsKey('immediate') -and $Case.immediate) {
            $phases.Count | Should -Be 1 -Because 'The first raw execution must reject the operation immediately.'
            $phases[0] | Should -BeExactly 'raw'
        }
    }

    It 'InterT743Fix15_<Name>' -TestCases @(Get-LocalizationFix15Cases | ForEach-Object { @{ Name=$_.name; Case=$_ } }) {
        $harness = New-Fix9GameSource $Case.modules
        Set-LocalizationFix12Pin $harness.pin $Case
        $phases = [Collections.Generic.List[string]]::new()
        $observations = [Collections.Generic.List[string]]::new()
        $traceFunction = ${function:Get-LocalizationFix15FailureTrace}
        $fixtureRunner = $fixtureEngine
        $traceRuntime = $runtime
        $trackingEngine = {
            param($Driver, $InputSha, [byte[]] $Packet, $RunProcess)
            $phases.Add([Text.Encoding]::ASCII.GetString($Packet, 0, [Array]::IndexOf($Packet, [byte]10)))
            if ($null -ne $fixtureRunner) { $result = & $fixtureRunner $Driver $InputSha $Packet $RunProcess }
            else {
                try { $result = & $RunProcess $traceRuntime.LuaJitPath $Driver $Packet }
                catch {
                    if ($_.Exception.Message -cnotmatch '^execution_[a-z_]+:') { throw }
                    $result = [ordered]@{ failure=$_.Exception.Message }
                }
            }
            if ($Case.ContainsKey('observeMutation') -and $Case.observeMutation) {
                if ($traceRuntime.ContainsKey('LuaJitPath') -and $traceRuntime.LuaJitPath) {
                    $result['fix15Observation'] = & $traceFunction $traceRuntime.LuaJitPath $Driver $Packet
                } elseif (-not $result.Contains('fix15Observation')) { throw 'Missing recorded Fix15 diagnostic.' }
                $observations.Add([string]$result['fix15Observation'])
            }
            return $result
        }.GetNewClosure()
        Set-LocalizationExecutionTestContext -Engine $trackingEngine -Pin $harness.pin
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($Case.source)) -GameSourceRoot $harness.root @runtime
        $success = $Case.ContainsKey('success') -and $Case.success
        $run.succeeded | Should -Be $success -Because "$($Case.name): $($run.blockers | ConvertTo-Json -Compress)"
        if ($success) { $run.output.units['return/entry'].en | Should -BeExactly $Case.value }
        else {
            $run.blockers[0].code | Should -BeExactly $Case.code -Because "$($Case.name): $($run.blockers | ConvertTo-Json -Compress); phases=$($phases -join ',')"
            if ($Case.ContainsKey('key')) { $run.blockers[0].key | Should -BeExactly $Case.key -Because $Case.name }
        }
        if ($Case.ContainsKey('immediate') -and $Case.immediate) {
            $phases.Count | Should -Be 1 -Because 'The first raw run must reject the operation immediately.'
            $phases[0] | Should -BeExactly 'raw'
        }
        if ($Case.ContainsKey('observeMutation') -and $Case.observeMutation) {
            $observations.Count | Should -Be 1
            $observations[0] | Should -Match 'FIX15_FAIL execution_game_data_mutated:scripts/testmods/fix15_data\.lua\.events'
            $observations[0] | Should -Not -Match 'FIX15_FAIL execution_unsupported_call:get_mod:unexpected'
        }
    }

    It 'InterT743Fix14_<Name>' -TestCases @(Get-LocalizationFix12Cases | Where-Object name -Like 'Fix14 *' | ForEach-Object { @{ Name=$_.name; Case=$_ } }) {
        $harness = New-Fix9GameSource $Case.modules
        Set-LocalizationFix12Pin $harness.pin $Case
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $harness.pin
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($Case.source)) -GameSourceRoot $harness.root @runtime
        $success = $Case.ContainsKey('success') -and $Case.success
        $run.succeeded | Should -Be $success -Because "$($Case.name): $($run.blockers | ConvertTo-Json -Compress)"
        if ($success) { $run.output.units['return/entry'].en | Should -BeExactly $Case.value }
        else {
            $run.blockers[0].code | Should -BeExactly $Case.code -Because "$($Case.name): $($run.blockers | ConvertTo-Json -Compress)"
            if ($Case.ContainsKey('key')) { $run.blockers[0].key | Should -BeExactly $Case.key -Because $Case.name }
        }
    }

    It 'InterT743Fix12_<Name>' -TestCases @(Get-LocalizationFix12Cases | Where-Object name -NotLike 'Fix14 *' | ForEach-Object { @{ Name=$_.name; Case=$_ } }) {
        $harness = New-Fix9GameSource $Case.modules
        Set-LocalizationFix12Pin $harness.pin $Case
        $verify = $Case.ContainsKey('verify') -and $Case.verify
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $harness.pin -VerifyPureCalls:$verify
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($Case.source)) -GameSourceRoot $harness.root @runtime
        $success = $Case.ContainsKey('success') -and $Case.success
        $run.succeeded | Should -Be $success -Because "$($Case.name): $($run.blockers | ConvertTo-Json -Compress)"
        if ($success) { $run.output.units['return/entry'].en | Should -BeExactly $Case.value }
        else {
            $run.blockers[0].code | Should -BeExactly $Case.code -Because $Case.name
            if ($Case.ContainsKey('key')) { $run.blockers[0].key | Should -BeExactly $Case.key -Because $Case.name }
        }
        if ($Case.ContainsKey('pureMutations')) { $run.selfTestEvidence.pureMutations | Should -Be $Case.pureMutations }
        if ($Case.ContainsKey('pureCalls')) { $run.selfTestEvidence.pureCalls | Should -Be $Case.pureCalls }
    }

    It 'InterT743Fix11_<Name>' -TestCases @(Get-LocalizationFix11Cases | ForEach-Object { @{ Name=$_.name; Case=$_ } }) {
        $harness = New-Fix9GameSource $Case.modules
        Set-LocalizationFix11Pin $harness.pin $Case
        $verify = $Case.ContainsKey('verify') -and $Case.verify
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $harness.pin -VerifyPureCalls:$verify
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($Case.source)) -GameSourceRoot $harness.root @runtime
        $run.succeeded | Should -Be $Case.success -Because "$($Case.name): $($run.blockers | ConvertTo-Json -Compress)"
        if ($Case.success) {
            $run.output.units['return/entry'].en | Should -BeExactly $Case.value
            if ($verify) { $run.output.selfTestEvidence.pureCalls | Should -Be $Case.pureCalls }
        }
        else {
            $code = if ($Case.ContainsKey('code')) { $Case.code } else { 'execution_absent_engine_global' }
            $key = if ($Case.ContainsKey('key')) { $Case.key } else { 'Pad1' }
            $run.blockers[0].code | Should -BeExactly $code -Because $Case.name
            $run.blockers[0].key | Should -BeExactly $key -Because $Case.name
        }
    }

    It 'InterT743Fix10F1_Separates driver identities from game dependencies' {
        foreach ($case in @(Get-LocalizationFix10Cases | Where-Object group -CEQ 'F1')) {
            $harness = New-Fix9GameSource $case.modules
            foreach ($rule in $harness.pin.callTimePureFunctions) {
                if ($case.modules.Contains($rule.file)) { $rule.sha256 = $harness.pin.files[$rule.file] }
            }
            $verify = $case.ContainsKey('verify') -and $case.verify
            Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $harness.pin -VerifyPureCalls:$verify
            $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($case.source)) -GameSourceRoot $harness.root @runtime
            $run.succeeded | Should -Be $case.success -Because "$($case.name): $($run.blockers | ConvertTo-Json -Compress)"
            if ($case.success) { $run.output.units['return/entry'].en | Should -BeExactly $case.value -Because $case.name }
            else {
                $run.blockers[0].code | Should -BeExactly 'execution_absent_engine_global' -Because $case.name
                $run.blockers[0].key | Should -BeExactly $case.value -Because $case.name
            }
        }
    }

    It 'InterT743Fix10F2_Blocks observations of unlisted functions on tainted modules' {
        foreach ($case in @(Get-LocalizationFix10Cases | Where-Object group -CEQ 'F2')) {
            $harness = New-Fix9GameSource $case.modules
            foreach ($rule in $harness.pin.callTimePureFunctions) {
                if ($case.modules.Contains($rule.file)) { $rule.sha256 = $harness.pin.files[$rule.file] }
            }
            $run = Invoke-GameSourceExecution $case.source $harness.root $harness.pin
            $run.succeeded | Should -Be $case.success -Because "$($case.name): $($run.blockers | ConvertTo-Json -Compress)"
            if ($case.success) { $run.output.units['return/entry'].en | Should -BeExactly $case.value -Because $case.name }
            else {
                $run.blockers[0].code | Should -BeExactly 'execution_absent_engine_global' -Because $case.name
                $run.blockers[0].key | Should -BeExactly $case.value -Because $case.name
            }
        }
    }

    It 'InterT743Fix9F6_Rejects a zero-upvalue function chosen by an absent global' {
        $path = 'scripts/testmods/fix9_branch.lua'
        $code = 'local M={}; if rawget(_G,"Pad1") then M.f=function() return "yes" end else M.f=function() return "no" end end; return M'
        $harness = New-Fix9GameSource ([ordered]@{ $path = $code })
        $run = Invoke-GameSourceExecution 'local m=require("scripts/testmods/fix9_branch"); return {entry={en=m.f()}}' $harness.root $harness.pin
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_absent_engine_global'
        $run.blockers[0].key | Should -BeExactly 'Pad1'
    }
    It 'InterT743Fix9F6_Still permits an audited function from a tainted module' {
        $path = 'scripts/foundation/utilities/string.lua'
        $code = 'local p=rawget(_G,"Pad1"); string.trim=function(s) return s end; string.split=function(s) return {s} end'
        $harness = New-Fix9GameSource ([ordered]@{ $path = $code })
        foreach ($entry in $harness.pin.callTimePureFunctions) {
            if ($entry.file -ceq $path) { $entry.sha256 = $harness.pin.files[$path] }
        }
        $run = Invoke-GameSourceExecution 'return {entry={en=string.trim("ok")}}' $harness.root $harness.pin
        $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
        $run.output.units['return/entry'].en | Should -BeExactly 'ok'
    }

    It 'InterT743Fix9F6_Rejects a shared unlisted function exported by a tainted module' {
        $modules = [ordered]@{
            'scripts/testmods/fix9_alias_clean.lua' = 'return {f=function() return "bypass" end}'
            'scripts/testmods/fix9_alias_tainted.lua' = 'local a=require("scripts/testmods/fix9_alias_clean"); local p=rawget(_G,"Pad1"); return {f=a.f}'
        }
        $harness = New-Fix9GameSource $modules
        $source = 'local a=require("scripts/testmods/fix9_alias_clean"); local f=a.f; ' +
            'local b=require("scripts/testmods/fix9_alias_tainted"); assert(f==b.f); return {entry={en="ok"}}'
        $run = Invoke-GameSourceExecution $source $harness.root $harness.pin
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_absent_engine_global'
        $run.blockers[0].key | Should -BeExactly 'Pad1'
        $source = 'local a=require("scripts/testmods/fix9_alias_clean"); local f=a.f; ' +
            'local b=require("scripts/testmods/fix9_alias_tainted"); return {entry={en=f()}}'
        $run = Invoke-GameSourceExecution $source $harness.root $harness.pin
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_absent_engine_global'
        $run.blockers[0].key | Should -BeExactly 'Pad1'
    }

    It 'InterT743Fix9Pure_Ignores internal proxy bookkeeping while still rejecting tainted arguments' {
        $path = 'scripts/foundation/utilities/string.lua'
        $taintedPath = 'scripts/testmods/fix9_pure_taint.lua'
        $modules = [ordered]@{
            $path = 'local sub=string.sub; string.trim=function(s) return sub(s,1) end; string.split=function(s) return {s} end'
            $taintedPath = 'local p=rawget(_G,"Pad1"); return {p and "present" or "absent"}'
        }
        $harness = New-Fix9GameSource $modules
        foreach ($entry in $harness.pin.callTimePureFunctions) {
            if ($entry.file -ceq $path) { $entry.sha256 = $harness.pin.files[$path] }
        }
        $prefix = 'local m=require("scripts/testmods/fix9_pure_taint"); '
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $harness.pin -VerifyPureCalls
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($prefix + 'return {entry={en=string.trim("ok")}}')) -GameSourceRoot $harness.root @runtime
        $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
        $run.output.selfTestEvidence.pureCalls | Should -Be 1
        $run.output.selfTestEvidence.pureMutations | Should -Be 0
        $run.output.selfTestEvidence.pureTaintedTouches | Should -Be 0
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $harness.pin -VerifyPureCalls
        $blocked = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($prefix + 'return {entry={en=string.trim(m)}}')) -GameSourceRoot $harness.root @runtime
        $blocked.succeeded | Should -BeFalse
        $blocked.blockers[0].code | Should -BeExactly 'execution_absent_engine_global'
        $blocked.blockers[0].key | Should -BeExactly 'Pad1'
    }

    It 'InterT743Fix9F4_Protects module writes: <Name>' -TestCases @(
        @{Name='string closure mutation'; Path='scripts/foundation/utilities/string.lua';
          Code='local cache={n=0}; string.split=function(s) cache.n=cache.n+1; return {s,tostring(cache.n)} end';
          Source='local v=string.split("a"); return {entry={en=v[2]}}'; Reason='execution_game_data_mutated'}
        @{Name='string closure absent dependency'; Path='scripts/foundation/utilities/string.lua';
          Code='local p=rawget(_G,"Pad1"); string.trim=function(s) return p and "yes" or "no" end';
          Source='return {entry={en=string.trim("x")}}'; Reason='execution_absent_engine_global'}
        @{Name='stub write after loading'; Path='scripts/foundation/utilities/string.lua';
          Code='string.split=function(s) Application.warning=function() end; return s end';
          Source='return {entry={en=string.split("x")}}'; Reason='execution_game_data_mutated'}
        @{Name='unexported global closure mutation'; Path='scripts/foundation/utilities/error.lua';
          Code='local cache={n=0}; fassert=function(s) cache.n=cache.n+1; return s end';
          Source='local a=require("scripts/testmods/fix9_global"); return {entry={en=a.run()}}'; Reason='execution_game_data_mutated'}
        @{Name='stub closure absent dependency'; Path='scripts/foundation/utilities/error.lua';
          Code='local p=rawget(_G,"Pad1"); Application.warning=function() return p and "yes" or "no" end';
          Source='local a=require("scripts/testmods/fix9_stub"); return {entry={en=a.run()}}'; Reason='execution_absent_engine_global'}
    ) {
        $modules = [ordered]@{ $Path = $Code }
        if ($Name -ceq 'unexported global closure mutation') {
            $modules['scripts/testmods/fix9_global.lua'] = 'return {run=function() return fassert("x") end}'
        }
        if ($Name -ceq 'stub closure absent dependency') {
            $modules['scripts/testmods/fix9_stub.lua'] = 'return {run=function() return Application.warning() end}'
        }
        $harness = New-Fix9GameSource $modules
        $run = Invoke-GameSourceExecution $Source $harness.root $harness.pin
        $run.succeeded | Should -BeFalse -Because $Name
        $run.blockers[0].code | Should -BeExactly $Reason -Because $Name
    }

    It 'InterT743Fix9F5_Rejects a dirty read through a nested listed function' {
        $path = 'scripts/foundation/utilities/color.lua'
        $code = 'local defs={red={255,0,0,255}}; Color={list={"red"}}; ' +
            'Color.red=function(a,as_array) return {a,defs.red[2],0,a} end; ' +
            'Color.dirty_read=function() defs.red[2]=99; local v=Color.red(255,true)[2]; defs.red[2]=0; return tostring(v) end; return Color'
        $harness = New-Fix9GameSource ([ordered]@{ $path = $code })
        $harness.pin.callTimePureFunctions[0].sha256 = $harness.pin.files[$path]
        $direct = Invoke-GameSourceExecution 'return {entry={en=tostring(Color.red(255,true)[2])}}' $harness.root $harness.pin
        $direct.succeeded | Should -BeTrue -Because ($direct.blockers | ConvertTo-Json -Compress)
        $run = Invoke-GameSourceExecution 'return {entry={en=Color.dirty_read()}}' $harness.root $harness.pin
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
    }

    It 'InterT743Fix9F2_Rejects tainted proxy passed to <Name>' -TestCases @(
        @{Name='table.concat'; Call='table.concat(m,",")'}
        @{Name='table.insert'; Call='table.insert(m,"x")'}
        @{Name='table.remove'; Call='table.remove(m)'}
        @{Name='table.sort'; Call='table.sort(m)'}
        @{Name='table.move source'; Call='table.move(m,1,1,1,{})'}
        @{Name='table.move destination'; Call='table.move({"x"},1,1,1,m)'}
        @{Name='table.foreach'; Call='table.foreach(m,function() end)'}
        @{Name='table.foreachi'; Call='table.foreachi(m,function() end)'}
        @{Name='table.getn'; Call='table.getn(m)'}
        @{Name='table.maxn'; Call='table.maxn(m)'}
        @{Name='unpack'; Call='unpack(m)'}
        @{Name='select'; Call='select(1,m)'}
        @{Name='tostring'; Call='tostring(m)'}
        @{Name='tonumber'; Call='tonumber(m)'}
        @{Name='type'; Call='type(m)'}
        @{Name='length'; Call='#m'}
        @{Name='pairs'; Call='pairs(m)'}
        @{Name='ipairs'; Call='ipairs(m)'}
        @{Name='next'; Call='next(m)'}
        @{Name='rawget'; Call='rawget(m,1)'}
        @{Name='rawset'; Call='rawset(m,1,"x")'}
        @{Name='rawequal'; Call='rawequal(m,m)'}
        @{Name='getmetatable'; Call='getmetatable(m)'}
        @{Name='setmetatable'; Call='setmetatable(m,{})'}
        @{Name='assert'; Call='assert(m)'}
        @{Name='error'; Call='error(m)'}
        @{Name='pcall'; Call='pcall(function() return "ok" end,m)'}
        @{Name='string.format'; Call='string.format("%s",m)'}
        @{Name='string.gsub replacement'; Call='string.gsub("x","x",m)'}
        @{Name='string.byte'; Call='string.byte(m)'}
        @{Name='string.char'; Call='string.char(m)'}
        @{Name='string.find'; Call='string.find("x",m)'}
        @{Name='string.gmatch'; Call='string.gmatch("x",m)'}
        @{Name='string.len'; Call='string.len(m)'}
        @{Name='string.lower'; Call='string.lower(m)'}
        @{Name='string.match'; Call='string.match("x",m)'}
        @{Name='string.rep'; Call='string.rep(m,1)'}
        @{Name='string.reverse'; Call='string.reverse(m)'}
        @{Name='string.sub'; Call='string.sub(m,1)'}
        @{Name='string.upper'; Call='string.upper(m)'}
    ) {
        $path = 'scripts/testmods/fix9_tainted_array.lua'
        $harness = New-Fix9GameSource ([ordered]@{ $path = 'local p=rawget(_G,"Pad1"); return {p and "present" or "absent"}' })
        $source = 'local m=require("scripts/testmods/fix9_tainted_array"); local value=' + $Call + '; return {entry={en="unused"}}'
        $run = Invoke-GameSourceExecution $source $harness.root $harness.pin
        $run.succeeded | Should -BeFalse -Because $Name
        $run.blockers[0].code | Should -BeExactly 'execution_absent_engine_global' -Because $Name
        $run.blockers[0].key | Should -BeExactly 'Pad1' -Because $Name
    }

    # An attacker can replace the local mod binding with an arbitrary table.
    It 'InterT743Fix9F1_Rejects an unprovable mod call in <Field> (<Binding>)' -TestCases @(
        @{ Field='en'; Binding='table' }, @{ Field='zh-tw'; Binding='table' },
        @{ Field='en'; Binding='metatable' }, @{ Field='zh-tw'; Binding='metatable' }
    ) {
        $replacement = if ($Binding -ceq 'table') { 'mod={localize=function(self,k) return "BAD" end}; ' }
            else { 'mod=setmetatable({}, {__index=function(t,k) return function(self,key) return "BAD" end end}); ' }
        $prefix = 'local mod=get_mod("fixture"); if not mod then return end; ' + $replacement
        $expression = 'string.upper(mod:localize("loc_x")) .. " english"'
        $row = if ($Field -ceq 'en') { 'en=' + $expression } else { 'en="source",["zh-tw"]=' + $expression }
        $source = $prefix + 'return {entry={' + $row + '}}'
        $old = Read-ExecutionSource $source
        $new = Read-ExecutionSource $source
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
        $new.doc.Contains('executionProof') | Should -BeFalse -Because $Field
        $new.doc.executionFailure | Should -BeExactly 'execution_static_mismatch:return/entry'
    }
    It 'InterT743Fix9F1_Rejects unprovable approved mod output with a structured blocker' {
        $prefix = 'local mod=get_mod("fixture"); if not mod then return end; mod={localize=function(self,k) return "BAD" end}; '
        $old = Read-ExecutionSource 'return {entry={en="source"}}'
        $new = Read-ExecutionSource 'local text=require("scripts/utilities/ui/text"); return {entry={en="source"}}'
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
        $new.doc.Contains('executionProof') | Should -BeTrue
        $translated = 'string.upper(mod:localize("loc_x")) .. " translated"'
        $output = Read-ExecutionSource ($prefix + 'return {entry={en="source",["zh-tw"]=' + $translated + '}}')
        $approval = [ordered]@{ new=[ordered]@{newline=$new.doc.newline}; units=@([ordered]@{ unitId=$new.doc.units[0].unitId; action='AI_REQUIRED';
            reviewStatus='approved'; suggestedZhTwExpression=$translated }) }
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @runtime -Workset $approval } |
            Should -Throw '*execution_survival_failed:*entry*'
    }

    # Each expression is tokenized independently of symbolic reconstruction.
    It 'InterT743Fix8bF1_Requires execution for nested mod localize calls' {
        $expressions = @(
            'string.upper(mod:localize("k"))',
            'mod:localize("k") .. string.upper("x")',
            'helper(mod : localize("k"))',
            'helper(mod : localize "k")',
            ('mod:localize("k")' + (' .. "x"' * 30))
        )
        foreach ($expression in $expressions) {
            $source = 'local mod=get_mod("m"); if not mod then return end; return {entry={en=' + $expression + ',["zh-tw"]="saved"}}'
            $parsed = Read-ExecutionSource $source
            $coverage = Get-LocalizationSourceCoverage $parsed.doc $null
            $coverage.keyPathsProven | Should -BeFalse -Because $expression
            if ($parsed.doc.units.Count) { $coverage.blockedReasons | Should -Contain 'document_prelude_unproven' }
            else { ($coverage.blockedReasons -join ';') | Should -Match 'unproven_source_fields' }
        }
        $literal = Read-ExecutionSource 'return {entry={en="literal mod:localize(''k'')"}}'
        (Get-LocalizationSourceCoverage $literal.doc $null).blockedReasons | Should -Not -Contain 'document_prelude_unproven'
    }

    # The fixture is wholly synthetic and pinned only for this test.
    It 'InterT743Fix8bF2_Preserves internal game calls and argument mutations' {
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $path = 'scripts/testmods/fix8b.lua'
        $bytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $path))
        $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $cases = @(
            @{ source='local a=require("scripts/testmods/fix8b"); return {entry={en=a.split()}}'; expected='2:a:changed' },
            @{ source='local a=require("scripts/testmods/fix8b"); return {entry={en=a.split_table()[1]}}'; expected='a' },
            @{ source='local a=require("scripts/testmods/fix8b"); return {entry={en=a.callback()}}'; expected='function' }
        )
        foreach ($case in $cases) {
            $run = Invoke-GameSourceExecution $case.source $gameSourceRoot $pin
            $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
            $run.output.units['return/entry'].en | Should -BeExactly $case.expected
        }
    }

    It 'InterT743Fix8bF3_Rejects truth and length observations of main stub globals' {
        foreach ($source in @('return {entry={en=Application and "leaked" or "absent"}}',
                              'return {entry={en=tostring(#Application)}}')) {
            $run = Invoke-GameSourceExecution $source
            $run.succeeded | Should -BeFalse
            $run.blockers[0].code | Should -BeExactly 'execution_unbound_global'
            $run.blockers[0].key | Should -BeExactly 'Application'
        }
    }

    It 'InterT743Fix8bF5_Rejects changed final translation in locale-resolved rows' {
        $oldSource = 'local InputUtils=require("scripts/managers/input/input_utils"); local loc={entry={en=Localize("loc_a")}}; loc.entry["zh-tw"]="saved"; return loc'
        $newSource = 'local InputUtils=require("scripts/managers/input/input_utils"); local loc={entry={en=Localize("loc_a")}}; return loc'
        $old = Read-ExecutionSource $oldSource
        $new = Read-ExecutionSource $newSource
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @gameSourceRuntime
        $decision = Get-LocalizationExecutionDecision $old.doc.units[0] $new.doc.units[0]
        $decision.changeType | Should -BeExactly 'localized_source'
        $decision.action | Should -BeExactly 'BLOCKED'
        $decision.blockedReason | Should -BeExactly 'execution_translation_postprocess_changed:entry'
        $newWithTranslation = Read-ExecutionSource $oldSource
        Set-LocalizationExecutionPair $newWithTranslation.doc $newWithTranslation.doc $newWithTranslation.bytes $newWithTranslation.bytes $null @gameSourceRuntime
        $newDecision = Get-LocalizationExecutionDecision $null $newWithTranslation.doc.units[0]
        $newDecision.action | Should -Not -BeExactly 'NONE'
    }

    It 'InterT743Fix8bF6_Rejects reading missing game stub members' {
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $path = 'scripts/testmods/fix8b.lua'
        $bytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $path))
        $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        foreach ($method in @('read_missing_stub','call_missing_stub')) {
            $run = Invoke-GameSourceExecution ('local a=require("scripts/testmods/fix8b"); return {entry={en=a.' + $method + '()}}') $gameSourceRoot $pin
            $run.succeeded | Should -BeFalse
            $run.blockers[0].code | Should -BeExactly 'execution_unsupported_call'
            $run.blockers[0].key | Should -BeExactly 'Application.user_setting'
        }
    }

    It 'InterT743Fix8bF7_Rejects a tampered generated row on idempotent New' {
        $source = New-GeneratedGameSource
        $fixture = New-ExecutionCoverageFixture $source $source
        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @fixture @gameSourceWorksetRuntime -PassThru
        $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath @gameSourceWorksetRuntime -PassThru
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $generated = $workset.units | Where-Object changeType -CEQ 'generated_unchanged_untranslated' | Select-Object -First 1
        $generated.new.executionEn = 'Tampered generated value'
        $workset.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $workset
        Save-ExecutionCoverageWorkset $workset $fixture.OutputPath
        { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @fixture @gameSourceWorksetRuntime -PassThru } | Should -Throw '*execution_unit_without_static_location*'
        $workset.status = 'applying'
        $workset.apply.status = 'pending'
        $workset.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $workset
        Save-ExecutionCoverageWorkset $workset $fixture.OutputPath
        { & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @fixture @gameSourceWorksetRuntime -PassThru } | Should -Throw '*execution_unit_without_static_location*'
    }

    It 'InterT743Fix8bArguments_Preserves a game function mutation or blocks it' {
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $path = 'scripts/testmods/fix8b.lua'
        $bytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $path))
        $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $source = 'local a=require("scripts/testmods/fix8b"); local info={}; a.fill(info); return {entry={en=info.main or "missing"}}'
        $run = Invoke-GameSourceExecution $source $gameSourceRoot $pin
        if ($run.succeeded) { $run.output.units['return/entry'].en | Should -BeExactly 'keyboard_a' }
        else { $run.blockers[0].code | Should -BeExactly 'execution_game_argument_mutated' }
        $generatedSource = 'local a=require("scripts/testmods/fix8b"); local info={}; a.fill(info); local loc={}; loc[info.main]={en="created"}; return loc'
        $old = Read-ExecutionSource $generatedSource
        $new = Read-ExecutionSource $generatedSource
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $pin
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @gameSourceRuntime
        $old.doc.Contains('executionProof') | Should -BeFalse
        $new.doc.Contains('executionProof') | Should -BeFalse
        $new.doc.executionFailure | Should -Match '^execution_game_argument_mutated:'
        (Get-LocalizationSourceCoverage $new.doc $null $old.doc).keyPathsProven | Should -BeFalse
    }

    It 'InterT743Fix8bAbsent_Rejects late access and tainted device tables' {
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $path = 'scripts/testmods/fix8b_absent.lua'
        $bytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $path))
        $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $preloadPin = $pin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $preloadPin.preload += $path
        $loadOnly = Invoke-GameSourceExecution 'return {entry={en="loaded"}}' $gameSourceRoot $preloadPin
        $loadOnly.succeeded | Should -BeTrue -Because 'the listed global is allowed to be absent during loading'
        foreach ($suffix in @('a.late_absent()', 'a.devices.keyboard', 'a.read_device()')) {
            $run = Invoke-GameSourceExecution ('local a=require("scripts/testmods/fix8b_absent"); local v=' + $suffix + '; return {entry={en=tostring(v)}}') $gameSourceRoot $pin
            $run.succeeded | Should -BeFalse -Because $suffix
            $run.blockers[0].code | Should -BeExactly 'execution_absent_engine_global'
            $run.blockers[0].key | Should -BeExactly 'Pad1'
        }
        $latePath = 'scripts/testmods/fix8b_late_absent.lua'
        $lateBytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $latePath))
        $pin.files[$latePath] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($lateBytes)).ToLowerInvariant()
        foreach ($source in @('return {entry={en=tostring(rawget(_G,"Pad1"))}}',
                             'return {entry={en=tostring(_G.Pad1)}}',
                             'return {entry={en=tostring(Pad1)}}',
                             'local a=require("scripts/testmods/fix8b_late_absent"); return {entry={en=tostring(a.read())}}')) {
            $run = Invoke-GameSourceExecution $source $gameSourceRoot $pin
            $run.succeeded | Should -BeFalse -Because $source
            $run.blockers[0].code | Should -BeExactly 'execution_absent_engine_global'
            $run.blockers[0].key | Should -BeExactly 'Pad1'
        }
    }

    It 'InterT743Fix8cAbsent_Separates modules while retaining taint propagation' {
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        foreach ($path in @('scripts/testmods/fix8b_absent.lua', 'scripts/testmods/fix8c_dependent.lua')) {
            $bytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $path))
            $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        }
        foreach ($source in @(
            'require("scripts/testmods/fix8b_absent"); return {entry={en=tostring(Color.red(255,true)[1])}}'
        )) {
            $run = Invoke-GameSourceExecution $source $gameSourceRoot $pin
            $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
        }
        foreach ($source in @(
            'local a=require("scripts/testmods/fix8b_absent"); return {entry={en=a.independent()}}',
            'local a=require("scripts/testmods/fix8b_absent"); return {entry={en=tostring(a.read_device())}}',
            'local a=require("scripts/testmods/fix8c_dependent"); return {entry={en=tostring(a.data.nested.keyboard)}}',
            'local a=require("scripts/testmods/fix8c_dependent"); return {entry={en=tostring(a.read())}}'
        )) {
            $run = Invoke-GameSourceExecution $source $gameSourceRoot $pin
            $run.succeeded | Should -BeFalse
            $run.blockers[0].code | Should -BeExactly 'execution_absent_engine_global'
            $run.blockers[0].key | Should -BeExactly 'Pad1'
        }
    }

    It 'InterT743Fix8cPure_Hash mismatch invalidates the entire function list' {
        $root = New-GameSourceFixtureRoot
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $colorPath = 'scripts/foundation/utilities/color.lua'
        $inputPath = 'scripts/managers/input/input_utils.lua'
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes('Color={list={"red"}}; Color.red=function(n) if n==1 then Color.list[1]="changed" else Color.list[1]="red" end; return n end; return Color')
        [IO.File]::WriteAllBytes((Join-Path $root $colorPath), $bytes)
        $pin.files[$colorPath] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $pin.callTimePureFunctions = @(
            @{ function='Color.<list-member>'; file=$colorPath; sha256=$pin.files[$colorPath] },
            @{ function='InputUtils.apply_color_to_input_text'; file=$inputPath; sha256=$pin.files[$inputPath] }
        )
        $source = 'Color.red(1); local x=Color.list[1]; Color.red(2); return {entry={en=x}}'
        $valid = Invoke-GameSourceExecution $source $root $pin
        $valid.succeeded | Should -BeTrue -Because ($valid.blockers | ConvertTo-Json -Compress)
        $valid.output.units['return/entry'].en | Should -BeExactly 'changed'
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $pin -VerifyPureCalls
        $verified = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -GameSourceRoot $root @runtime
        $verified.succeeded | Should -BeFalse
        $verified.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
        $verified.selfTestEvidence.pureMutations | Should -Be 1
        $pin.callTimePureFunctions[1].sha256 = '0' * 64
        $invalid = Invoke-GameSourceExecution $source $root $pin
        $invalid.succeeded | Should -BeFalse
        $invalid.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
    }

    It 'InterT743Fix8cPure_Evidence mode rejects a tainted upvalue' {
        $root = New-GameSourceFixtureRoot
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $path = 'scripts/managers/input/input_utils.lua'
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes('local absent=rawget(_G,"Pad1"); local devices={value=absent}; return {apply_color_to_input_text=function(text,color) return devices.value and text or "absent" end}')
        [IO.File]::WriteAllBytes((Join-Path $root $path), $bytes)
        $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $pin.callTimePureFunctions[1].sha256 = $pin.files[$path]
        $source = 'local a=require("scripts/managers/input/input_utils"); return {entry={en=a.apply_color_to_input_text("x",{})}}'
        $normal = Invoke-GameSourceExecution $source $root $pin
        $normal.succeeded | Should -BeTrue -Because ($normal.blockers | ConvertTo-Json -Compress)
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $pin -VerifyPureCalls
        $verified = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -GameSourceRoot $root @runtime
        $verified.succeeded | Should -BeFalse
        $verified.blockers[0].code | Should -BeExactly 'execution_absent_engine_global'
        $verified.blockers[0].key | Should -BeExactly 'Pad1'
        $verified.selfTestEvidence.pureTaintedTouches | Should -Be 1
    }

    It 'InterT743Fix8cAbsent_Independent string helper does not inherit driver state taint' {
        $root = New-GameSourceFixtureRoot
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        foreach ($entry in @(
            @{ path='scripts/foundation/utilities/string.lua'; code='local helpers=string; string.trim=function(value) return helpers.sub(value,1) end; return {}' },
            @{ path='scripts/testmods/fix8b_absent.lua'; code='local value=rawget(_G,"Pad1"); return {devices={value=value}}' }
        )) {
            $bytes = [Text.UTF8Encoding]::new($false).GetBytes($entry.code)
            [IO.File]::WriteAllBytes((Join-Path $root $entry.path), $bytes)
            $pin.files[$entry.path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        }
        $run = Invoke-GameSourceExecution 'require("scripts/testmods/fix8b_absent"); return {entry={en=string.trim("safe")}}' $root $pin
        $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
        $run.output.units['return/entry'].en | Should -BeExactly 'safe'
    }

    It 'InterT743Fix8cPure_String entry is hash-bound and checked in evidence mode: <Method>' -TestCases @(
        @{ Method='split' }
        @{ Method='trim' }
    ) {
        param($Method)
        $root = New-GameSourceFixtureRoot
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $path = 'scripts/foundation/utilities/string.lua'
        $code = 'string.' + $Method + '=function(s) if s=="1" then Color.list[1]="changed" else Color.list[1]="red" end; return s end; return {}'
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes($code)
        [IO.File]::WriteAllBytes((Join-Path $root $path), $bytes)
        $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        foreach ($entry in $pin.callTimePureFunctions) {
            if ($entry.file -ceq $path) { $entry.sha256 = $pin.files[$path] }
        }
        $source = 'string.' + $Method + '("1"); local x=Color.list[1]; string.' + $Method + '("2"); return {entry={en=x}}'
        $normal = Invoke-GameSourceExecution $source $root $pin
        $normal.succeeded | Should -BeTrue -Because ($normal.blockers | ConvertTo-Json -Compress)
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $pin -VerifyPureCalls
        $verified = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -GameSourceRoot $root @runtime
        $verified.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
    }

    It 'InterT743Fix8cPure_Evidence mode checks 600 short-lived pure results within budget' {
        $root = New-GameSourceFixtureRoot
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $path = 'scripts/foundation/utilities/color.lua'
        $code = 'Color={list={"red"}}; Color.red=function(alpha,as_array) return {alpha,0,0,alpha} end; for i=1,500 do local n="c"..i; local rgb={i,2,3,4}; Color.list[#Color.list+1]=n; Color[n]=function() return {rgb[1],rgb[2],rgb[3],rgb[4]} end end; return Color'
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes($code)
        [IO.File]::WriteAllBytes((Join-Path $root $path), $bytes)
        $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $pin.callTimePureFunctions[0].sha256 = $pin.files[$path]
        $source = @'
local input=require("scripts/managers/input/input_utils")
local loc={}
for i=1,600 do
    local color=Color.red(255,true)
    local tokens=string.split("a|b","|")
    local value=string.trim(tokens[1])
    loc["row"..i]={en=input.apply_color_to_input_text(value,color)}
end
return loc
'@
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $pin -VerifyPureCalls
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -GameSourceRoot $root @runtime
        $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
        $run.output.selfTestEvidence.pureCalls | Should -Be 2400
        $run.output.selfTestEvidence.pureMutations | Should -Be 0
        $run.output.selfTestEvidence.pureTaintedTouches | Should -Be 0
    }

    It 'InterT743Fix8cPure_Keeps live snapshots and proxy identity through collection' {
        $prefix = 'local api=require("scripts/testmods/proxy_suite"); local p=api.get_hidden(); for i=1,80 do Color.red(255,true) end; '
        $identity = Invoke-GameSourceExecution ($prefix + 'assert(api.get_hidden()==p); return {entry={en="ok"}}')
        $identity.succeeded | Should -BeTrue -Because ($identity.blockers | ConvertTo-Json -Compress)
        $mutated = Invoke-GameSourceExecution ($prefix + 'p=nil; api.mutate_hidden(); return {entry={en="bad"}}')
        $mutated.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
    }

    It 'InterT743Fix8cF4_Rejects mutation or rebinding of a game closure table: <Body>' -TestCases @(
        @{Body='api.mutate_hidden(); local v=api.get_hidden(); local ignored=v.value'}
        @{Body='api.rebind_hidden()'}
    ) {
        param($Body)
        $source = 'local api=require("scripts/testmods/proxy_suite"); ' + $Body + '; return {entry={en="ok"}}'
        $run = Invoke-GameSourceExecution $source
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
    }

    It 'InterT743Fix8cPure_Retains partial evidence when execution is blocked' {
        $source = 'local c=Color.red(255,true); return {entry={en=tostring(Pad1)}}'
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $gameSourcePin -VerifyPureCalls
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -GameSourceRoot $gameSourceRoot @runtime
        $run.blockers[0].code | Should -BeExactly 'execution_absent_engine_global'
        $run.selfTestEvidence.pureCalls | Should -Be 1
        $run.selfTestEvidence.pureMutations | Should -Be 0
        $run.selfTestEvidence.pureTaintedTouches | Should -Be 0
    }

    It 'InterT743Fix8cPure_Evidence counts nested pure game calls' {
        $root = New-GameSourceFixtureRoot
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $colorPath = 'scripts/foundation/utilities/color.lua'
        $modulePath = 'scripts/testmods/fix8c_nested.lua'
        foreach ($entry in @(
            @{ path=$colorPath; code='Color={list={"red"}}; Color.red=function() Color.list[1]="changed"; return "ok" end; return Color' },
            @{ path=$modulePath; code='return {run=function() local value=Color.red(); return value end}' }
        )) {
            $bytes = [Text.UTF8Encoding]::new($false).GetBytes($entry.code)
            [IO.File]::WriteAllBytes((Join-Path $root $entry.path), $bytes)
            $pin.files[$entry.path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        }
        $pin.callTimePureFunctions[0].sha256 = $pin.files[$colorPath]
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $pin -VerifyPureCalls
        $source = 'local a=require("scripts/testmods/fix8c_nested"); a.run(); return {entry={en="ok"}}'
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -GameSourceRoot $root @runtime
        $run.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
        $run.selfTestEvidence.pureCalls | Should -Be 1
        $run.selfTestEvidence.pureMutations | Should -Be 1
    }

    It 'InterT743Fix8cPure_Evidence mode cannot authorize a workset proof' {
        $old = Read-ExecutionSource 'return {entry={en=Localize("loc_x"),["zh-tw"]="saved"}}'
        $new = Read-ExecutionSource 'local t=require("scripts/utilities/ui/text"); return {entry={en=Localize("loc_x")}}'
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $gameSourcePin -VerifyPureCalls
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @gameSourceRuntime
        $new.doc.Contains('executionProof') | Should -BeFalse
        $new.doc.executionFailure | Should -BeExactly 'execution_invalid_binding'
    }

    It 'InterT743Fix11_Empirical deadline cannot authorize output revalidation' {
        $old = Read-ExecutionSource 'return {entry={en=Localize("loc_x"),["zh-tw"]="saved"}}'
        $new = Read-ExecutionSource 'local t=require("scripts/utilities/ui/text"); return {entry={en=Localize("loc_x")}}'
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $gameSourcePin
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @gameSourceRuntime
        $new.doc.Contains('executionProof') | Should -BeTrue
        $output = Read-ExecutionSource 'return {entry={en=Localize("loc_x"),["zh-tw"]="saved"}}'
        Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $gameSourcePin -VerifyPureCalls
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @gameSourceRuntime } |
            Should -Throw '*execution_survival_failed:execution_invalid_binding*'
        $output.doc.Contains('executionProof') | Should -BeFalse
    }

    It 'InterT743Fix8cF4_Rejects rebinding a protected game upvalue' {
        $root = New-GameSourceFixtureRoot
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $path = 'scripts/testmods/fix8c_upvalue.lua'
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes('local helper=string; return {swap=function() helper={} end}')
        [IO.File]::WriteAllBytes((Join-Path $root $path), $bytes)
        $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $run = Invoke-GameSourceExecution 'local a=require("scripts/testmods/fix8c_upvalue"); a.swap(); return {entry={en="ok"}}' $root $pin
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
    }

    It 'InterT743Fix8bF8_Rejects indirect writes to nested proxy values' {
        $prefix = 'local api=require("scripts/testmods/proxy_suite"); local a=api.make(3); '
        foreach ($extract in @(
            'local v=select(2,next(a,1)); v[1]=9',
            'for k,v in pairs(a) do if k==2 then v[1]=9 end end',
            'for k,v in ipairs(a) do if k==2 then v[1]=9 end end',
            'local v=unpack(a,2,2); v[1]=9',
            'local v=rawget(a,2); v[1]=9',
            'local function write(v) v[1]=9 end; write(a[2])'
        )) {
            $run = Invoke-GameSourceExecution ($prefix + $extract + '; return {entry={en="bad"}}')
            $run.succeeded | Should -BeFalse -Because $extract
            $run.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
        }
        $meta = Invoke-GameSourceExecution ($prefix + 'setmetatable({},a); return {entry={en="bad"}}')
        $meta.succeeded | Should -BeFalse
        $meta.blockers[0].code | Should -BeExactly 'execution_unsupported_call'
        foreach ($call in @('table.move(a,1,1,1)', 'table.clear(a)', 'table.foreach(a,function() end)',
                            'table.foreachi(a,function() end)', 'table.getn(a)', 'table.maxn(a)')) {
            $run = Invoke-GameSourceExecution ($prefix + $call + '; return {entry={en="bad"}}')
            $run.succeeded | Should -BeFalse -Because $call
            $run.blockers[0].code | Should -BeIn @('execution_unsupported_call','execution_game_data_mutated')
        }
    }

    # Scenario: NEW inspects a proxy or constructs the old symbolic marker as guest text.
    # Purpose: Neither side may gain proof or lose document blockers from this pair.
    It 'InterT00_Preserves blockers on protected observations and forged English' {
        $expressions = @('pairs(string)','next(string)','rawget(string,"upper")','ipairs(table)','getmetatable(string)',
            ('"' + [char]0xf000 + 'Localize(loc_x)' + [char]0xf001 + '"'),
            '"\239\128\128Localize(loc_x)\239\128\129"',
            'string.char(239,128,128).."Localize(loc_x)"..string.char(239,128,129)')
        foreach ($target in 'get_mod("m")','Localize("id")') {
            $expressions += "pairs($target)", "next($target)", "rawget($target,'upper')", "ipairs($target)", "getmetatable($target)"
        }
        foreach ($expr in $expressions) {
            $old = Read-ExecutionSource 'return {entry={en=Localize("loc_x"),["zh-tw"]="saved"}}'
            $new = Read-ExecutionSource "local t=require('scripts/utilities/ui/text'); local v=$expr; return {entry={en=type(v)=='string' and v or Localize('loc_x')}}"
            $before = @( (Get-LocalizationSourceCoverage $new.doc $null $old.doc).blockedReasons )
            $before.Count | Should -BeGreaterThan 0
            Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
            $old.doc.Contains('executionProof') | Should -BeFalse
            $new.doc.Contains('executionProof') | Should -BeFalse
            $new.doc.executionFailure | Should -Match '^execution_unsupported_(call|value):'
            $after = (Get-LocalizationSourceCoverage $new.doc $null $old.doc).blockedReasons
            foreach ($reason in $before) { $after | Should -Contain $reason }
            Get-LocalizationExecutionDecision $old.doc.units[0] $new.doc.units[0] | Should -BeNullOrEmpty
        }
    }
    # Scenario: Approved locale expressions use each supported lookup with literal text.
    # Purpose: Reconstruct exactly the symbolic value emitted by LuaJIT and reject other expression shapes.
    It 'InterT74322_Reconstructs only supported locale-resolved values' {
        $prefix = 'local mod=get_mod("fixture"); if not mod then return end; local text=require("scripts/utilities/ui/text"); '
        foreach ($expression in @(
            'Localize("loc_x") .. "字面"',
            'mod:localize("mod_key") .. "字面"',
            'text.localize_to_upper("loc_x") .. "字面"',
            '"prefix" .. (Localize("loc_x") .. "字面")',
            'Localize("loc_x") .. "a" .. "b"',
            '(Localize("loc_x") .. "a") .. "b"'
        )) {
            $source = $prefix + 'return { entry={en=' + $expression + '} }'
            $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) @runtime
            $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
            $actual = $run.output.units['return/entry'].en
            $expected = Get-LuaExecutionProvenValue $expression
            (Test-LocalizationExecutionSupportedValue $actual) | Should -BeTrue
            (Test-LocalizationExecutionValueEqual $expected $actual) | Should -BeTrue -Because $expression
        }
        foreach ($expression in @('lookup("loc_x") .. "字面"', 'other:localize("loc_x") .. "字面"',
                'Localize("loc_x") .. 7', 'Localize(key) .. "字面"')) {
            Get-LuaExecutionProvenValue $expression | Should -BeNullOrEmpty -Because $expression
        }
        $nested = 'Localize("loc_x")'
        for ($i = 0; $i -lt 16; $i++) { $nested = '(' + $nested + ' .. "x")' }
        (Test-LocalizationExecutionSupportedValue (Get-LuaExecutionProvenValue $nested)) | Should -BeTrue
        foreach ($value in @(7, $true, @{}, { 'function' },
                [ordered]@{ '$sym'='{"kind":"call","name":"unknown","args":["x"]}' },
                [ordered]@{ '$sym'='{"kind":"concat","parts":["x","y"]}' })) {
            (Test-LocalizationExecutionSupportedValue $value) | Should -BeFalse
        }
    }

    # Scenario: The output source spells the approved expression but shadows Localize.
    # Purpose: Compare its independently reconstructed approved value to the actual constructor, including in game-source mode.
    It 'InterT74323_Rejects a changed constructed symbolic value' {
        $old = Read-ExecutionSource 'return {entry={en="source"}}'
        $new = Read-ExecutionSource 'local text=require("scripts/utilities/ui/text"); return {entry={en="source"}}'
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
        $approved = [ordered]@{ new=[ordered]@{newline=$new.doc.newline}; units=@([ordered]@{ unitId=$new.doc.units[0].unitId; action='AI_REQUIRED';
            reviewStatus='approved'; suggestedZhTwExpression='Localize("loc_x") .. "字面"' }) }
        $source = 'local text=require("scripts/utilities/ui/text"); local original=Localize; ' +
            'local function Localize(k) return original("loc_other") end; ' +
            'return {entry={en="source",["zh-tw"]=Localize("loc_x") .. "字面"}}'
        $output = Read-ExecutionSource $source
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @runtime -Workset $approved } |
            Should -Throw '*execution_survival_failed:*entry*'

        $gameOld = Read-ExecutionSource 'local InputUtils=require("scripts/managers/input/input_utils"); return {entry={en="source"}}'
        $gameNew = Read-ExecutionSource 'local InputUtils=require("scripts/managers/input/input_utils"); local x=1; return {entry={en="source"}}'
        Set-LocalizationExecutionPair $gameOld.doc $gameNew.doc $gameOld.bytes $gameNew.bytes $null @gameSourceRuntime
        $gameApproved = [ordered]@{ new=[ordered]@{newline=$gameNew.doc.newline}; units=@([ordered]@{ unitId=$gameNew.doc.units[0].unitId; action='AI_REQUIRED';
            reviewStatus='approved'; suggestedZhTwExpression='Localize("loc_x") .. "字面"' }) }
        $gameOutput = Read-ExecutionSource 'local InputUtils=require("scripts/managers/input/input_utils"); local x=1; return {entry={en="source",["zh-tw"]=Localize("loc_x") .. "字面"}}'
        { Assert-LocalizationExecutionOutput $gameOld.doc $gameNew.doc $gameOutput.doc $gameOutput.bytes $null @gameSourceRuntime -Workset $gameApproved } |
            Should -Not -Throw

        $fakeMod = Read-ExecutionSource 'local mod={localize=function(self,k) return "偽造" end}; return {entry={en="source",["zh-tw"]=mod:localize("loc_x") .. "字面"}}'
        $modApproval = [ordered]@{ new=[ordered]@{newline=$new.doc.newline}; units=@([ordered]@{ unitId=$new.doc.units[0].unitId; action='AI_REQUIRED';
            reviewStatus='approved'; suggestedZhTwExpression='mod:localize("loc_x") .. "字面"' }) }
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $fakeMod.doc $fakeMod.bytes $null @runtime -Workset $modApproval } |
            Should -Throw '*execution_survival_failed:*entry*'
    }

    # Scenario: OLD and NEW contain the same mod method expression and have no other changed prelude.
    # Purpose: The newly recognized method remains opaque until its actual binding is executed.
    It 'InterT74327_Requires execution proof for mod localization syntax' {
        $source = 'local mod=get_mod("fixture"); if not mod then return end; return {entry={en=mod:localize("loc_x") .. " source"}}'
        foreach ($variant in @($source, $source.Replace('mod:localize', 'mod : localize'))) {
            $old = Read-ExecutionSource $variant
            $new = Read-ExecutionSource $variant
            (Get-LocalizationSourceCoverage $new.doc $null $old.doc).blockedReasons | Should -Contain 'document_prelude_unproven'
            Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
            $new.doc.Contains('executionProof') | Should -BeTrue
            (Get-LocalizationSourceCoverage $new.doc $null $old.doc).blockedReasons | Should -Not -Contain 'document_prelude_unproven'
        }
    }

    # Scenario: A symbolic translation accompanies an English value rewritten after construction.
    # Purpose: Preserve the existing non-game final-English check and compare symbolic finals without coercion.
    It 'InterT74325_Preserves final English validation with symbolic zh-tw' {
        $parsed = Read-ExecutionSource 'return {entry={en="original",["zh-tw"]=Localize("loc_a") .. "字面"}}'
        $symbol = Get-LuaExecutionProvenValue 'Localize("loc_a") .. "字面"'
        $row = @{ en='changed'; 'zh-tw'=$symbol }
        $initial = @{ en='original'; 'zh-tw'=$symbol }
        $run = [ordered]@{ output=[ordered]@{
            units=@{ 'return/entry'=$row }; globalStrings=@{}
            constructionUnits=@{ 'return/entry'=$initial }; constructionGlobalStrings=@{}
            gameSource=[ordered]@{ files=@() }; generatedKeyWrites=@()
        } }
        $module = Get-Module LocalizationCoverage
        { & $module { param($Document, $Run) Get-ExecutionRows $Document $Run } $parsed.doc $run } |
            Should -Throw '*execution_static_mismatch:return/entry*'
        $expected = [ordered]@{ final=@{ 'zh-tw'=$symbol } }
        foreach ($expression in @('Localize("loc_b") .. "字面"', 'Localize("loc_a") .. "變更"')) {
            $changed = [ordered]@{ final=@{ 'zh-tw'=(Get-LuaExecutionProvenValue $expression) } }
            (Test-LocalizationExecutionFinalRowsEqual $expected $changed 'zh-tw') | Should -BeFalse
        }
        (Test-LocalizationExecutionFinalRowsEqual $expected $expected 'zh-tw') | Should -BeTrue
    }

    # Scenario: Unchanged and restored symbolic translations are postprocessed after construction.
    # Purpose: Bind NONE and RESTORE to their final values and replay symbolic postprocessing receipts.
    It 'InterT74324_Replays symbolic NONE and RESTORE postprocessing' {
        $old = @'
local InputUtils = require("scripts/managers/input/input_utils")
local loc = {
    keep = { en = "Keep", ["zh-tw"] = Localize("loc_keep") .. "原文" },
    restore = { en = "Restore", ["zh-tw"] = Localize("loc_restore") .. "舊文" }
}
for _, entry in pairs(loc) do
    entry["zh-tw"] = entry["zh-tw"] .. "後"
end
return loc
'@
        $new = $old.Replace('舊文', '新文')
        $fixture = New-ExecutionCoverageFixture $old $new
        $created = & "$scripts/New-LocalizationWorkset.ps1" @fixture @gameSourceWorksetRuntime -PassThru
        $created.outcome | Should -BeExactly ready -Because ($created.blockers | ConvertTo-Json -Depth 10 -Compress)
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        ($work.units | Where-Object key -CEQ keep).action | Should -BeExactly NONE
        ($work.units | Where-Object key -CEQ restore).action | Should -BeExactly RESTORE_OLD_ZH_TW
        foreach ($entry in $work.units) {
            $entry.zhTwPostprocessed | Should -BeTrue
            $entry.executionFinalZhTw['$sym'] | Should -Not -BeNullOrEmpty
        }
        $merged = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @gameSourceWorksetRuntime -PassThru).result | Should -BeExactly passed
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
        (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @gameSourceWorksetRuntime -PassThru).result | Should -BeExactly passed
        $applied = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $restored = $applied.units | Where-Object key -CEQ restore
        $restored.executionFinalZhTw['$sym'] | Should -Match '舊文'
        $restored.executionFinalZhTw['$sym'] = $restored.executionFinalZhTw['$sym'].Replace('loc_restore', 'loc_tampered')
        $applied.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $applied
        Save-ExecutionCoverageWorkset $applied $fixture.OutputPath
        { & "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @gameSourceWorksetRuntime -PassThru } | Should -Throw
    }

    # Scenario: Independent executions build the same rope with different document preludes.
    # Purpose: Preserve equivalence and the old translation for matching symbolic structures.
    It 'InterT01_Compares matching symbolic ropes' {
        $expr = 'Localize("loc_a") .. " x " .. Localize("loc_b")'
        $old = Read-ExecutionSource "return {entry={en=$expr,['zh-tw']='saved'}}"
        $new = Read-ExecutionSource "local t=require('scripts/utilities/ui/text'); return {entry={en=$expr}}"
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
        (Get-LocalizationExecutionDecision $old.doc.units[0] $new.doc.units[0]).action | Should -BeExactly RESTORE_OLD_ZH_TW
    }
    # Scenario: OLD and NEW compare an unresolved runtime string with distinct literals, or read a table with a computed key.
    # Purpose: Equal fallback output cannot release any of the pair's original coverage blockers.
    foreach ($testCase in @(
        @{ Case='equality'; Prelude='local label=Localize("loc_dynamic"); local v=label == "RUNTIME" and "matched" or "fallback"; '; Token='==' }
        @{ Case='inequality'; Prelude='local label=Localize("loc_dynamic"); local v=label ~= "RUNTIME" and "fallback" or "matched"; '; Token='~=' }
        @{ Case='index'; Prelude='local t={x="RUNTIME"}; local v=t[Localize("a")] or "fallback"; '; Token='[' }
        @{ Case='constructor'; Prelude='local key="x"; local t={[key]="RUNTIME"}; local ignored=Localize("a"); local v=t.x and "fallback"; '; Token='[' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_Refuses unsupported symbol observations through $($testCase.Case)" -ForEach @($testCase) {
            $old = Read-ExecutionSource ($Prelude.Replace('RUNTIME','Old runtime') + 'return {entry={en=v,["zh-tw"]="saved"}}')
            $newPrefix = $Prelude.Replace('RUNTIME','New runtime')
            $new = Read-ExecutionSource ($newPrefix + 'return {entry={en=v}}')
            $before = Get-LocalizationSourceCoverage $new.doc $null $old.doc
            foreach ($reason in 'document_prelude_unproven','opaque_expression_prelude_changed','unproven_source_fields') {
                @($before.blockedReasons | ForEach-Object { $_.Split(':')[0] }) | Should -Contain $reason
            }
            Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
            $old.doc.Contains('executionProof') | Should -BeFalse
            $new.doc.Contains('executionProof') | Should -BeFalse
            $after = Get-LocalizationSourceCoverage $new.doc $null $old.doc
            $after.blockedReasons | Should -Be $before.blockedReasons
            $report = Get-LocalizationBlockingReport -Status blocked -NewCoverage $after
            $tokenBlocker = $report.blockers | Where-Object code -CEQ execution_symbol_observation_unsupported
            $tokenBlocker.expression | Should -BeExactly "$Token at main character $($newPrefix.IndexOf($Token, [StringComparison]::Ordinal))"
            $tokenBlocker.stage | Should -BeExactly 'execution-proof'
            $tokenBlocker.side | Should -BeExactly new
            $tokenBlocker.humanDecision | Should -BeNullOrEmpty
        }
    }
    # Scenario: Ordinary Lua code uses equality and computed keys without creating any symbolic nodes.
    # Purpose: Keep proof available when these observations have native semantics.
    It 'InterT03_Allows native observations with no symbolic nodes' {
        $old = Read-ExecutionSource 'return {entry={en="Same",["zh-tw"]="saved"}}'
        $new = Read-ExecutionSource 'local loc={x=1}; local key="x"; assert(loc[key] == 1); return {entry={en="Same"}}'
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
        $new.doc.executionProof.outputSha256 | Should -Match '^[a-f0-9]{64}$'
        (Get-LocalizationSourceCoverage $new.doc $null $old.doc).blockedReasons | Should -BeNullOrEmpty
    }
    # Scenario: A symbolic run uses single-token literal keys and operator-looking strings and comments.
    # Purpose: Only actual operators and computed keys trigger the token gate.
    It 'InterT04_Allows quoted and long strings and literal keys in symbolic runs' {
        $old = Read-ExecutionSource 'return {entry={en=Localize("loc_entry"),["zh-tw"]="saved"}}'
        $new = Read-ExecutionSource @'
local t={[1]="[key] == ~=",["pt-br"]=[=[ [f()] == ~= ]=]}
local ignored=[[ [key] == ~= ]]
-- [key] == ~=
--[=[ [key] == ~= ]=]
assert(t[1] and t["pt-br"] and t[ [=[pt-br]=] ])
return {entry={en=Localize("loc_entry")}}
'@
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
        $new.doc.executionProof.outputSha256 | Should -Match '^[a-f0-9]{64}$'
        (Get-LocalizationSourceCoverage $new.doc $null $old.doc).blockedReasons | Should -BeNullOrEmpty
    }
    # Scenario: OUTPUT matches proven English and translated values, but static inventory has an unproven field.
    # Purpose: Successful execution and a forged resolved reason both leave unproven_source_fields in coverage.
    It 'InterT05_Retains unproven source fields after successful execution' {
        $old = Read-ExecutionSource 'return {entry={en="Same",["zh-tw"]="saved"}}'
        $new = Read-ExecutionSource 'local t=require("scripts/utilities/ui/text"); return {entry={en="Same"}}'
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
        $output = Read-ExecutionSource 'local value="literal"; return {entry={en="Same",["zh-tw"]="saved",fr=value}}'
        Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @runtime
        $output.doc.executionProof.outputSha256 | Should -Match '^[a-f0-9]{64}$'
        $coverage = Get-LocalizationSourceCoverage $output.doc $null $new.doc
        $reason = $coverage.blockedReasons | Where-Object { $_.StartsWith('unproven_source_fields:') }
        $reason | Should -Not -BeNullOrEmpty
        $output.doc.executionProof.resolvedReasons | Should -Not -Contain $reason
        $output.doc.executionProof.resolvedReasons += $reason
        (Get-LocalizationSourceCoverage $output.doc $null $new.doc).blockedReasons | Should -Contain $reason
    }
    # Scenario: OUTPUT introduces symbolic equality after OLD and raw NEW established proof.
    # Purpose: Apply and receipt replay must reject OUTPUT even when the emitted values survive.
    It 'InterT06_Rejects an unsupported observation during OUTPUT replay' {
        $old = Read-ExecutionSource 'return {entry={en=Localize("loc_entry"),["zh-tw"]="saved"}}'
        $new = Read-ExecutionSource 'local t=require("scripts/utilities/ui/text"); return {entry={en=Localize("loc_entry")}}'
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
        $new.doc.Contains('executionProof') | Should -BeTrue
        $output = Read-ExecutionSource 'local x=Localize("loc_entry") == "a"; return {entry={en=Localize("loc_entry"),["zh-tw"]="saved"}}'
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @runtime } |
            Should -Throw '*execution_symbol_observation_unsupported:== at main character*'
    }
    # Scenario: OLD and NEW would emit the same fallback after a caught error or an optional MOD lookup.
    # Purpose: Keep the existing coverage blockers and prevent a restore decision based on fallback equivalence.
    foreach ($testCase in @(
        @{ Case='math'; Prelude='local ok=pcall(math.abs, Localize("loc_numeric")); local v=ok and "WORD" or "fallback"; '; Failure='execution_unsupported_value:pcall_error' }
        @{ Case='gsub'; Prelude='local ok=pcall(string.gsub, "key", "key", {key=Localize("loc_entry")}); local v=ok and "WORD" or "fallback"; '; Failure='execution_unsupported_value:pcall_error' }
        @{ Case='other MOD'; Prelude='local mod=get_mod("self"); if not mod then return end; local m=get_mod("optional"); local v=m and "fallback" or "WORD"; '; Failure='execution_unsupported_call:get_mod:optional' }
        @{ Case='no self guard'; Prelude='local m=get_mod("optional"); local v=m and "fallback" or "WORD"; '; Failure='execution_unsupported_call:get_mod:optional' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_Rejects fallback equivalence through $($testCase.Case)" -ForEach @($testCase) {
            $old = Read-ExecutionSource ($Prelude.Replace('WORD','Old runtime') + 'return {entry={en=v,["zh-tw"]="saved"}}')
            $new = Read-ExecutionSource ($Prelude.Replace('WORD','New runtime') + 'return {entry={en=v}}')
            $before = Get-LocalizationSourceCoverage $new.doc $null $old.doc
            $before.blockedReasons | Should -Contain document_prelude_unproven
            Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
            $old.doc.Contains('executionProof') | Should -BeFalse
            $new.doc.Contains('executionProof') | Should -BeFalse
            $old.doc.executionFailure | Should -BeExactly $Failure
            $new.doc.executionFailure | Should -BeExactly $Failure
            (Get-LocalizationSourceCoverage $new.doc $null $old.doc).blockedReasons | Should -Be $before.blockedReasons
            Get-LocalizationExecutionDecision $old.doc.units[0] $new.doc.units[0] | Should -BeNullOrEmpty
        }
    }
    # Scenario: NEW catches an ordinary Lua error or looks up the guarded self name to produce unchanged English.
    # Purpose: The positive controls must still establish proof through the scanner and driver.
    foreach ($testCase in @(
        @{ Case='native pcall'; Prefix=''; Check='assert(not pcall(error,"x",0)); assert(select(2,pcall(error,"x",0)) == "x"); ' }
        @{ Case='own MOD'; Prefix='local mod=get_mod("self"); if not mod then return end; '; Check='assert(get_mod("self") == mod); ' }
        @{ Case='ordinary metatable'; Prefix=''; Check='local t=setmetatable({}, {__index={v="x"}}); assert(t.v == "x"); ' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_Accepts supported execution through $($testCase.Case)" -ForEach @($testCase) {
            $old = Read-ExecutionSource ($Prefix + 'return {entry={en="x",["zh-tw"]="saved"}}')
            $new = Read-ExecutionSource ($Prefix + $Check + 'return {entry={en="x"}}')
            Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
            $new.doc.executionProof.outputSha256 | Should -Match '^[a-f0-9]{64}$'
            (Get-LocalizationExecutionDecision $old.doc.units[0] $new.doc.units[0]).action | Should -BeExactly RESTORE_OLD_ZH_TW
        }
    }
    # Scenario: OLD and NEW use an unsupported binding signature or a weak-value table.
    # Purpose: Refuse execution proof and keep the original coverage blockers and translation decision.
    foreach ($testCase in @(
        @{ Case='mod localize formatting'; Prefix='local mod=get_mod("self"); if not mod then return end; '; OldValue='mod:localize("fmt","Old")'; NewValue='mod:localize("fmt","New")'; Binding='mod:localize' }
        @{ Case='Localize extra flag'; Prefix=''; OldValue='Localize("loc_tpl",true)'; NewValue='Localize("loc_tpl",false)'; Binding='Localize' }
        @{ Case='upper extra flag'; Prefix='local text=require("scripts/utilities/ui/text"); '; OldValue='text.localize_to_upper("loc_x",true)'; NewValue='text.localize_to_upper("loc_x",true)'; Binding='TextUtils.localize_to_upper' }
        @{ Case='mod localize receiver'; Prefix='local mod=get_mod("self"); if not mod then return end; local other={}; '; OldValue='mod.localize(other,"x")'; NewValue='mod.localize(other,"x")'; Binding='mod:localize' }
        @{ Case='weak values'; Prefix='local t=setmetatable({v=Localize("loc_x")},{__mode="v"}); for i=1,100000 do local tmp={i} end; '; OldValue='t.v or "fallback"'; NewValue='t.v or "fallback"'; Binding='setmetatable:__mode' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_Preserves blockers for unsupported calls through $($testCase.Case)" -ForEach @($testCase) {
            $old = Read-ExecutionSource ($Prefix + 'local v=' + $OldValue + '; return {entry={en=v,["zh-tw"]="saved"}}')
            $new = Read-ExecutionSource ($Prefix + 'local v=' + $NewValue + '; return {entry={en=v}}')
            $before = Get-LocalizationSourceCoverage $new.doc $null $old.doc
            $before.blockedReasons | Should -Contain document_prelude_unproven
            Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
            foreach ($doc in $old.doc, $new.doc) {
                $doc.Contains('executionProof') | Should -BeFalse
                $doc.executionFailure | Should -BeExactly "execution_unsupported_call:${Binding}"
            }
            (Get-LocalizationSourceCoverage $new.doc $null $old.doc).blockedReasons | Should -Be $before.blockedReasons
            Get-LocalizationExecutionDecision $old.doc.units[0] $new.doc.units[0] | Should -BeNullOrEmpty
        }
    }
    # Scenario: Given a literal registration or a variable argument, scan the complete document.
    # Purpose: Only literal registered units receive global writeback spans.
    It 'UnitT10_Restricts global locations to guarded literal registrations' {
        $literal = Read-ExecutionSource 'local mod=get_mod("m"); if not mod then return end; mod:add_global_localize_strings({a={en="A"}}); return {b={en="B"}}'
        ($literal.doc.units | Where-Object key -eq a).containerPath | Should -BeExactly global
        $literal.doc.documentBlockedReasons | Should -BeNullOrEmpty
        $variable = Read-ExecutionSource 'local mod=get_mod("m"); local t={a={en="A"}}; mod:add_global_localize_strings(t); return {b={en="B"}}'
        $variable.doc.documentBlockedReasons | Should -Contain document_prelude_unproven
        ($variable.doc.units | ForEach-Object key) | Should -Not -Contain a
        $unguarded = Read-ExecutionSource 'local mod = get_mod("m"); mod:add_global_localize_strings({ k = { en = "A" } }); return {}'
        $unguarded.doc.documentBlockedReasons | Should -Contain document_prelude_unproven
        ($unguarded.doc.units | ForEach-Object key) | Should -Not -Contain k
        (Get-LocalizationSourceCoverage $unguarded.doc $null).blockedReasons | Should -Contain uncovered_language_fields
    }
    # Scenario: Given a static span from another revision, execute the actual NEW bytes.
    # Purpose: A mismatched literal prevents the release of document blockers.
    It 'InterT20_Detects stale static literal evidence' {
        $old = Read-ExecutionSource 'return {entry={en="Old"}}'
        $new = Read-ExecutionSource 'local t=require("scripts/utilities/ui/text"); return {entry={en="New"}}'
        $new.doc.units[0].sourceExpression.raw = '"stale"'
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
        $new.doc.executionFailure | Should -BeExactly 'execution_static_mismatch:return/entry'
        $new.doc.Contains('executionProof') | Should -BeFalse
    }
    # Scenario: Given equivalent OLD/NEW English, run OUTPUT missing the curated translation.
    # Purpose: Check survival against the actual output bytes.
    It 'InterT30_Rejects a missing equivalent translation' {
        $old = Read-ExecutionSource 'return {entry={en="Day", ["zh-tw"]="retained"}}'
        $new = Read-ExecutionSource 'local t=require("scripts/utilities/ui/text"); return {entry={en="Day"}}'
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
        $output = Read-ExecutionSource 'return {entry={en="Day"}}'
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @runtime } | Should -Throw '*execution_survival_failed:entry*'
    }
    # Scenario: Execution proof classifies an unchanged English unit with no zh-tw on either side as missing.
    # Purpose: Require OUTPUT to add Traditional Chinese for every missing_zh_tw unit.
    It 'InterT40_Rejects missing zh-tw in execution OUTPUT' {
        $old = Read-ExecutionSource 'return {entry={en="Day"}}'
        $new = Read-ExecutionSource 'local t=require("scripts/utilities/ui/text"); return {entry={en="Day"}}'
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
        $decision = Get-LocalizationExecutionDecision $old.doc.units[0] $new.doc.units[0]
        $decision.changeType | Should -BeExactly missing_zh_tw
        $decision.action | Should -BeExactly AI_REQUIRED
        $output = Read-ExecutionSource 'return {entry={en="Day"}}'
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @runtime } | Should -Throw '*execution_survival_failed:entry*'
    }
    # Scenario: A fully locale-resolved English expression has no final zh-tw value in OUTPUT.
    # Purpose: Preserve the localized_source exception when neither source nor output carries zh-tw.
    It 'InterT46_Accepts localized_source output without zh-tw' {
        $old = Read-ExecutionSource 'return {entry={en=Localize("loc_entry")}}'
        $new = Read-ExecutionSource 'local t=require("scripts/utilities/ui/text"); return {entry={en=Localize("loc_entry")}}'
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @runtime
        $decision = Get-LocalizationExecutionDecision $old.doc.units[0] $new.doc.units[0]
        $decision.changeType | Should -BeExactly localized_source
        $decision.action | Should -BeExactly NONE
        $output = Read-ExecutionSource 'return {entry={en=Localize("loc_entry")}}'
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @runtime } |
            Should -Not -Throw
    }

    # Scenario: A loaded game's state changes across an external call boundary.
    # Purpose: Replay actual LuaJIT checks of identities, metatables and data.
    It 'InterT743F4_Rejects observable game mutations: <Method>' -TestCases @(
        @{ Method='raw_set' }
        @{ Method='raw_set_string' }
        @{ Method='raw_set_global' }
        @{ Method='replace_metatable' }
        @{ Method='change_metatable_persistent' }
        @{ Method='replace_string' }
        @{ Method='replace_global' }
        @{ Method='add_key' }
        @{ Method='peek_after_set' }
        @{ Method='add_remove_with_call' }
    ) {
        param($Method)
        $fixturePath = 'scripts/testmods/freeze_fix8.lua'
        $bytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $fixturePath))
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $pin.files[$fixturePath] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $source = 'local a=require("scripts/testmods/freeze_fix8"); pcall(a.' + $Method + '); return {entry={en="ok"}}'
        $run = Invoke-GameSourceExecution $source $gameSourceRoot $pin
        $run.succeeded | Should -BeFalse -Because $Method
        $run.blockers[0].code | Should -BeExactly 'execution_game_data_mutated' -Because $Method
    }

    # These writes leave an identical snapshot at both call boundaries.
    It 'InterT743F4_Documents the A4 snapshot limitation: <Method>' -TestCases @(
        @{ Method='restore' }
        @{ Method='same_value' }
        @{ Method='new_key' }
        @{ Method='change_metatable' }
    ) {
        param($Method)
        $fixturePath = 'scripts/testmods/freeze_fix8.lua'
        $bytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $fixturePath))
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $pin.files[$fixturePath] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $run = Invoke-GameSourceExecution ('local a=require("scripts/testmods/freeze_fix8"); a.' + $Method + '(); return {entry={en="ok"}}') $gameSourceRoot $pin
        $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
    }

    It 'InterT743F4_Rejects a key added before a later call removes it' {
        $fixturePath = 'scripts/testmods/freeze_fix8.lua'
        $bytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $fixturePath))
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $pin.files[$fixturePath] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $run = Invoke-GameSourceExecution 'local a=require("scripts/testmods/freeze_fix8"); a.add_key(); a.remove_key(); return {entry={en="ok"}}' $gameSourceRoot $pin
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
    }

    # The caller restores its state after catching the inner error, so a final
    # snapshot cannot detect this mutation; the inner return check must fire.
    It 'InterT743Fix11_Rejects a mutation at the nested return before restoration' {
        $fixturePath = 'scripts/testmods/freeze_fix8.lua'
        $bytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $fixturePath))
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $pin.files[$fixturePath] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $source = 'local a=require("scripts/testmods/freeze_fix8"); a.nested_return_restore(); return {entry={en="ok"}}'
        $run = Invoke-GameSourceExecution $source $gameSourceRoot $pin
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
    }

    It 'InterT743F4_Preserves native game table observations across freezing' {
        $fixturePath = 'scripts/testmods/freeze_fix8.lua'
        $bytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $fixturePath))
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $pin.files[$fixturePath] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $run = Invoke-GameSourceExecution 'local a=require("scripts/testmods/freeze_fix8"); assert(a.observe() == a.before); return {entry={en="ok"}}' $gameSourceRoot $pin
        $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
        $run.output.units['return/entry'].en | Should -BeExactly 'ok'
    }

    It 'InterT743F4_Rejects temporary game writes before main reads and further game calls' {
        $fixturePath = 'scripts/testmods/freeze_fix8.lua'
        $bytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $fixturePath))
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $pin.files[$fixturePath] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $source = 'local a=require("scripts/testmods/freeze_fix8"); a.set(9); local v=a.state.alpha; assert(a.peek()==v); a.set(1); return {entry={en=tostring(v)}}'
        $run = Invoke-GameSourceExecution $source $gameSourceRoot $pin
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
    }

    # Scenario: A large game list drives two function calls for every generated row.
    # Purpose: Record and replay all 600 rows within the existing interpreter budget.
    It 'InterT74306_Generates 600 game-derived rows within the execution budget' {
        $run = Invoke-GameSourceExecution @'
local api = require("scripts/testmods/proxy_suite")
local loc = {}
for i, name in ipairs(api.list) do
    local value = api.make(i)
    loc[name] = { en = api.format_readonly(name, value) }
end
return loc
'@
        $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
        @($run.output.units.Keys).Count | Should -Be 600
        @($run.output.generatedKeyWrites).Count | Should -Be 600
        $run.output.units['return/item1'].en | Should -BeExactly 'item1:1'
        $run.output.units['return/item600'].en | Should -BeExactly 'item600:600'
    }

    # Scenario: Library operations and aliases observe one game-owned table.
    # Purpose: Fixture replay certifies identity, native source order and copied call arguments.
    It 'InterT74307_Observes proxy identity and source iteration' {
        $run = Invoke-GameSourceExecution @'
local api=require("scripts/testmods/proxy_suite")
assert(api.list == api.list and api.list == api.alias and api.list == api.get_list())
assert(type(api.list) == "table" and #api.list == 600)
assert(select(2, "x", api.list) == api.list)
local a = unpack(api.list, 1, 2)
local b = select(2, unpack(api.list, 1, 2))
assert(a == "item1" and b == "item2" and rawget(api.list, 1) == a)
assert(table.concat(api.list, ",", 1, 2) == "item1,item2")
local p = ""
local n = ""
for k, v in pairs(api.map) do p = p .. k .. v .. "," end
local k = next(api.map)
while k do n = n .. k .. api.map[k] .. ","; k = next(api.map, k) end
assert(p == api.order() .. "," and n == api.order() .. ",")
return {entry={en="ok"}}
'@
        $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
        $run.output.units['return/entry'].en | Should -BeExactly 'ok'
    }

    It 'InterT743Fix8c_Rejects mutation of game proxy arguments' {
        $run = Invoke-GameSourceExecution 'local api=require("scripts/testmods/proxy_suite"); local value=api.make(7); api.format("x",value); return {entry={en=tostring(value[1])}}'
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_game_argument_mutated'
        $run.blockers[0].key | Should -BeExactly 'scripts/testmods/proxy_suite.lua.format'
    }

    # Snapshot comparisons cannot observe writes whose final argument value is unchanged.
    It 'InterT743Fix8d_Documents unchanged proxy argument write limitation: <Method>' -TestCases @(
        @{ Method='same' }
        @{ Method='restore' }
    ) {
        param($Method)
        $root = New-GameSourceFixtureRoot
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $path = 'scripts/testmods/fix8c_arg_writes.lua'
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes('local data={value=7}; return {data=data,same=function(t) t.value=t.value end,restore=function(t) local v=t.value; t.value=9; t.value=v end}')
        [IO.File]::WriteAllBytes((Join-Path $root $path), $bytes)
        $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $source = 'local a=require("scripts/testmods/fix8c_arg_writes"); a.' + $Method + '(a.data); return {entry={en=tostring(a.data.value)}}'
        $run = Invoke-GameSourceExecution $source $root $pin
        $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
        $run.blockers | Should -BeNullOrEmpty
        $run.output.units['return/entry'].en | Should -BeExactly '7'
    }

    # Each argument copy, including nested copies, must match its pre-call snapshot.
    It 'InterT743Fix8d_Rejects changed <Kind> argument copy: <Method>' -TestCases @(
        foreach ($kind in @('proxy', 'mod')) {
            foreach ($method in @('add', 'remove', 'change', 'nested', 'metatable', 'nested_metatable')) {
                @{ Kind=$kind; Method=$method }
            }
        }
    ) {
        param($Kind, $Method)
        $root = New-GameSourceFixtureRoot
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $path = 'scripts/testmods/fix8d_arg_mutations.lua'
        $code = 'local data={value=7,nested={value=7}}; return {data=data,add=function(t) t.added=1 end,remove=function(t) t.value=nil end,change=function(t) t.value=8 end,nested=function(t) t.nested.value=8 end,metatable=function(t) setmetatable(t,{}) end,nested_metatable=function(t) setmetatable(t.nested,{}) end}'
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes($code)
        [IO.File]::WriteAllBytes((Join-Path $root $path), $bytes)
        $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $argument = if ($Kind -ceq 'proxy') { 'a.data' } else { '{value=7,nested={value=7}}' }
        $source = 'local a=require("scripts/testmods/fix8d_arg_mutations"); a.' + $Method + '(' + $argument + '); return {entry={en="unreachable"}}'
        $run = Invoke-GameSourceExecution $source $root $pin
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_game_argument_mutated'
        $run.blockers[0].key | Should -BeExactly ('scripts/testmods/fix8d_arg_mutations.lua.' + $Method)
        $run.output | Should -BeNullOrEmpty
    }

    # A partial diagnostic run cannot prove later definitions or uncalled functions.
    It 'InterT743Fix8d_Blocked execution never proves unexecuted localization paths' {
        $source = @'
local loc={}
loc.before={en="before"}
local function never_called()
    local key="never_called"
    loc[key]={en="inside uncalled function"}
end
local stopped=Localize("key", "unsupported extra argument")
local after="after_stop"
loc[after]={en="after blocker"}
return loc
'@
        $control = $source.Replace('Localize("key", "unsupported extra argument")', '"allowed"')
        $complete = Invoke-GameSourceExecution $control
        $complete.succeeded | Should -BeTrue -Because ($complete.blockers | ConvertTo-Json -Compress)
        @($complete.output.units.Keys) | Should -Contain 'return/before'
        @($complete.output.units.Keys) | Should -Contain 'return/after_stop'
        @($complete.output.units.Keys) | Should -Not -Contain 'return/never_called'

        $run = Invoke-GameSourceExecution $source
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_unsupported_call'
        $run.blockers[0].key | Should -BeExactly 'Localize'
        $run.output | Should -BeNullOrEmpty
        $old = Read-ExecutionSource $source
        $new = Read-ExecutionSource $source
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @gameSourceRuntime
        foreach ($doc in @($old.doc, $new.doc)) {
            $doc.executionFailure | Should -BeExactly 'execution_unsupported_call:Localize'
            $doc.Contains('executionProof') | Should -BeFalse
            $doc.Contains('executionRows') | Should -BeFalse
            $doc.Contains('executionGeneratedRows') | Should -BeFalse
            @($doc.units | ForEach-Object key) | Should -Not -Contain 'after_stop'
            @($doc.units | ForEach-Object key) | Should -Not -Contain 'never_called'
        }
        $coverage = Get-LocalizationSourceCoverage $new.doc $null $old.doc
        $coverage.keyPathsProven | Should -BeFalse
        $coverage.Contains('executionProof') | Should -BeFalse
    }

    # Scenario: A write is caught and then reverted by guest code.
    # Purpose: The proxy records the first mutation attempt, before calls or end checks.
    It 'InterT74308_Rejects proxy writes immediately: <Name>' -TestCases @(
        @{ Name='assignment'; Mutation='api.list[1] = "bad"' }
        @{ Name='rawset'; Mutation='rawset(api.list, 1, "bad")' }
        @{ Name='insert'; Mutation='table.insert(api.list, "bad")' }
        @{ Name='remove'; Mutation='table.remove(api.list, 1)' }
        @{ Name='sort'; Mutation='table.sort(api.list)' }
        @{ Name='metatable'; Mutation='setmetatable(api.list, {})' }
        @{ Name='key metamethod'; Mutation='api.list[setmetatable({}, {__tostring=function() error("trap") end})] = "bad"' }
    ) {
        param($Name, $Mutation)
        $source = 'local api=require("scripts/testmods/proxy_suite"); pcall(function() ' + $Mutation +
            ' end); for i=1,600 do api.list[i]="item"..i end; api.list[601]=nil; return {entry={en="ok"}}'
        $run = Invoke-GameSourceExecution $source
        $run.succeeded | Should -BeFalse -Because $Name
        $run.blockers[0].code | Should -BeExactly 'execution_game_data_mutated' -Because $Name
    }

    It 'InterT74309_Rejects proxy metatable inspection and proxy output' {
        $run = Invoke-GameSourceExecution 'local api=require("scripts/testmods/proxy_suite"); return {entry={en=tostring(getmetatable(api.list))}}'
        $run.blockers[0].code | Should -BeExactly 'execution_unsupported_call'
        $run.blockers[0].key | Should -BeExactly 'getmetatable'
        foreach ($value in @('api.list', '{nested=api.list}')) {
            $run = Invoke-GameSourceExecution ('local api=require("scripts/testmods/proxy_suite"); return {entry={en=' + $value + '}}')
            $run.blockers[0].code | Should -BeExactly 'execution_unsupported_value'
        }
        $key = Invoke-GameSourceExecution 'local api=require("scripts/testmods/proxy_suite"); local k=next(api.table_key()); return {entry={en=type(k)}}'
        $key.blockers[0].code | Should -BeExactly 'execution_unsupported_value'
    }

    # Scenario: A game function changes its exported data after the module loads.
    # Purpose: Observe the live source, then fail the once-per-run end check.
    It 'InterT74310_Detects game-side data changes at end' {
        $run = Invoke-GameSourceExecution 'local api=require("scripts/testmods/proxy_suite"); assert(api.state.value == 1); api.mutate(); assert(api.state.value == 2); return {entry={en="ok"}}'
        $run.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
        $run.blockers[0].key | Should -BeExactly 'scripts/testmods/proxy_suite.lua.state.value'
        $equal = Invoke-GameSourceExecution 'local api=require("scripts/testmods/proxy_suite"); api.replace_state(); return {entry={en="ok"}}'
        $equal.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
        $equal.blockers[0].key | Should -BeExactly 'scripts/testmods/proxy_suite.lua.state'
        $global = Invoke-GameSourceExecution 'local api=require("scripts/testmods/proxy_suite"); api.replace_color(); return {entry={en="ok"}}'
        $global.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
        $global.blockers[0].key | Should -BeExactly 'global.Color'
        $returned = Invoke-GameSourceExecution 'local api=require("scripts/testmods/proxy_suite"); local data=api.get_hidden(); assert(data.value == 1); api.mutate_hidden(); assert(data.value == 2); return {entry={en="ok"}}'
        $returned.blockers[0].code | Should -BeExactly 'execution_game_data_mutated'
        $returned.blockers[0].key | Should -BeExactly 'scripts/testmods/proxy_suite.lua.value'
    }

    # Scenario: The preload and pinned modules add only their declared string helpers and Color global.
    # Purpose: Verify preload order, require caching, read-only dependency evidence, and composed output.
    It 'InterT1000_Loads pinned dependencies once inside the sandbox' {
        $run = Invoke-GameSourceExecution @'
local InputUtils = require("scripts/managers/input/input_utils")
local again = require("scripts/managers/input/input_utils")
assert(InputUtils.sequence() == 1 and again.sequence() == 2)
local settings = require("scripts/ui/hud/elements/combat_feed/hud_element_combat_feed_settings")
local words = string.split(string.trim(" one|two "), "|")
local first = InputUtils.apply_color_to_input_text(words[1], Color.red(255, true))
local second = again.apply_color_to_input_text(words[2], Color.red(255, true))
return { entry={en=first .. "/" .. second} }
'@
        $run.succeeded | Should -BeTrue
        $run.output.units['return/entry'].en | Should -BeExactly '[1]one/[1]two'
        @($run.gameSource.files | ForEach-Object path) | Should -Be @(
            'scripts/foundation/utilities/string.lua',
            'scripts/foundation/utilities/color.lua',
            'scripts/foundation/utilities/error.lua',
            'scripts/managers/input/input_utils.lua',
            'scripts/ui/hud/elements/combat_feed/hud_element_combat_feed_settings.lua'
        )
        $run.gameSource.commit | Should -BeExactly $gameSourcePin.commit
        @($run.gameSource.files | Where-Object path -CEQ 'scripts/managers/input/input_utils.lua').Count | Should -Be 1
    }

    # Scenario: A pinned module is required without a source root, or the pinned file is absent or changed.
    # Purpose: Fail closed before Lua execution and identify the unavailable dependency path.
    It 'InterT1001_Fails closed when the game source root is not provided' {
        $source = 'local input=require("scripts/managers/input/input_utils"); return {entry={en="ok"}}'
        $withoutRoot = Invoke-GameSourceExecution $source $null
        $withoutRoot.succeeded | Should -BeFalse
        $withoutRoot.blockers[0].code | Should -BeExactly 'execution_game_source_unavailable'
        $withoutRoot.blockers[0].key | Should -BeExactly 'scripts/managers/input/input_utils.lua'
    }

    # Scenario: A path listed in the pin is absent from the supplied source checkout.
    # Purpose: Reject an incomplete dependency tree before invoking Lua.
    It 'InterT1002_Fails closed when a pinned file is missing' {
        $source = 'local input=require("scripts/managers/input/input_utils"); return {entry={en="ok"}}'
        $missingRoot = New-GameSourceFixtureRoot
        Remove-Item -LiteralPath (Join-Path $missingRoot 'scripts/foundation/utilities/color.lua')
        $missing = Invoke-GameSourceExecution $source $missingRoot
        $missing.succeeded | Should -BeFalse
        $missing.blockers[0].code | Should -BeExactly 'execution_game_source_unavailable'
        $missing.blockers[0].key | Should -BeExactly 'scripts/foundation/utilities/color.lua'
    }

    # Scenario: A pinned source file differs from its byte-level SHA-256.
    # Purpose: Reject modified content before execution.
    It 'InterT1003_Fails closed when a pinned hash differs' {
        $source = 'local input=require("scripts/managers/input/input_utils"); return {entry={en="ok"}}'
        $changedRoot = New-GameSourceFixtureRoot
        Add-Content -LiteralPath (Join-Path $changedRoot 'scripts/foundation/utilities/color.lua') -Value '-- changed'
        $changed = Invoke-GameSourceExecution $source $changedRoot
        $changed.succeeded | Should -BeFalse
        $changed.blockers[0].code | Should -BeExactly 'execution_game_source_unavailable'
        $changed.blockers[0].key | Should -BeExactly 'scripts/foundation/utilities/color.lua'
    }

    # Scenario: Main code requests a Lua path absent from the dependency pin.
    # Purpose: Preserve the existing unsupported-require boundary.
    It 'InterT1004_Rejects a require outside the game-source pin' {
        $outside = Invoke-GameSourceExecution 'return require("scripts/not/pinned")'
        $outside.succeeded | Should -BeFalse
        $outside.blockers[0].code | Should -BeExactly 'execution_unsupported_require'
    }

    # Scenario: A pinned game module writes a global not declared in the pin.
    # Purpose: Limit game-module global writes to the explicit globals list.
    It 'InterT1005_Rejects an undeclared game global write' {
        $run = Invoke-GameSourceExecution "return require('scripts/testmods/write_global')"
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_global_write'
        $run.blockers[0].key | Should -BeExactly 'UnexpectedGameGlobal'
    }

    # Scenario: A pinned game module writes an extension absent from stringExtensions.
    # Purpose: Limit additions to the sandbox string table to declared members.
    It 'InterT1006_Rejects an undeclared string extension' {
        $run = Invoke-GameSourceExecution "return require('scripts/testmods/write_string')"
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly 'execution_global_write'
        $run.blockers[0].key | Should -BeExactly 'string.unlisted'
    }

    # Scenario: Main code reads a game global that the pin did not declare.
    # Purpose: Keep undeclared game globals unavailable to the localization source.
    It 'InterT1007_Hides undeclared game globals from main code' {
        $unlisted = Invoke-GameSourceExecution 'return {entry={en=UnexpectedGameGlobal}}'
        $unlisted.succeeded | Should -BeFalse
        $unlisted.blockers[0].code | Should -BeExactly 'execution_unbound_global'
    }

    # Scenario: Main code reaches a stub global declared for game modules only.
    # Purpose: Keep engine stubs inaccessible to the main localization chunk.
    It 'InterT1008_Hides declared engine stubs from main code' {
        $mainStub = Invoke-GameSourceExecution 'return {entry={en=Application}}'
        $mainStub.succeeded | Should -BeFalse
        $mainStub.blockers[0].code | Should -BeExactly 'execution_unbound_global'
    }

    # Scenario: A pinned module calls a member on the empty Application stub.
    # Purpose: Reject non-data engine calls with a stable fail-closed blocker.
    It 'InterT1009_Rejects calls through an engine stub' {
        $stub = Invoke-GameSourceExecution 'return require("scripts/testmods/application")'
        $stub.succeeded | Should -BeFalse
        $stub.blockers[0].code | Should -BeExactly 'execution_unsupported_call'
        $stub.blockers[0].key | Should -BeExactly 'Application.create_color'
    }

    # Scenario: OLD and NEW each generate the same untranslated color rows after construction.
    # Purpose: Classify these safe runtime-only rows as no-op workset units.
    It 'InterT9000_Classifies unchanged generated rows as untranslated no-ops' {
        $source = New-GeneratedGameSource
        $fixture = New-ExecutionCoverageFixture $source $source
        $created = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @fixture @gameSourceWorksetRuntime -PassThru
        $created.status | Should -BeExactly 'ready'
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $generated = @($workset.units | Where-Object changeType -CEQ 'generated_unchanged_untranslated')
        $generated.Count | Should -Be 2
        @($generated | Where-Object action -CNE 'NONE').Count | Should -Be 0
        $workset.counts.generated_unchanged_untranslated | Should -Be 2
        foreach ($unit in $generated) {
            $unit.Contains('tableOpenByte') | Should -BeTrue
            $unit.tableOpenByte | Should -BeNullOrEmpty
            $unit.Contains('tableCloseByte') | Should -BeTrue
            $unit.tableCloseByte | Should -BeNullOrEmpty
        }
        @($workset.new.coverage.executionProof.gameSource.files | ForEach-Object path) |
            Should -Contain 'scripts/managers/input/input_utils.lua'
        $merged = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath @gameSourceWorksetRuntime -PassThru).result |
            Should -BeExactly 'passed'
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath='mods/Example' }
        (& (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receipt @gameSourceWorksetRuntime -PassThru).result |
            Should -BeExactly 'passed'
    }

    # Scenario: Static English and Traditional Chinese are changed after their literal constructors run.
    # Purpose: Compare static source at construction time and OLD/NEW/OUTPUT survival at final values.
    It 'InterT9001_Uses constructor values for static checks and final values for decisions' {
        $oldSource = @'
local InputUtils = require("scripts/managers/input/input_utils")
local loc = { entry = { en = "Old construction", ["zh-tw"] = "舊建構翻譯", ["pt-br"] = "Velho" } }
for _, entry in pairs(loc) do
    entry.en = "Old final"
    entry["zh-tw"] = "舊最終翻譯"
    entry["pt-br"] = "Novo"
end
return loc
'@
        $newSource = @'
local InputUtils = require("scripts/managers/input/input_utils")
local loc = { entry = { en = "New construction", ["zh-tw"] = "新建構翻譯", ["pt-br"] = "Novo inicial" } }
for _, entry in pairs(loc) do
    entry.en = "New final"
    entry["zh-tw"] = "新最終翻譯"
    entry["pt-br"] = "Novo final"
end
return loc
'@
        $old = Read-ExecutionSource $oldSource
        $new = Read-ExecutionSource $newSource
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @gameSourceRuntime
        $new.doc.executionProof | Should -Not -BeNullOrEmpty
        $old.doc.executionRows[$old.doc.units[0].unitId].en | Should -BeExactly 'Old final'
        $new.doc.executionRows[$new.doc.units[0].unitId].en | Should -BeExactly 'New final'
        $decision = Get-LocalizationExecutionDecision $old.doc.units[0] $new.doc.units[0]
        $decision.action | Should -BeExactly 'AI_REQUIRED'

        $outputSource = @'
local InputUtils = require("scripts/managers/input/input_utils")
local loc = { entry = { en = "New construction", ["zh-tw"] = "新建構翻譯", ["pt-br"] = "Novo inicial" } }
for _, entry in pairs(loc) do
    entry.en = "New final"
    entry["zh-tw"] = "新最終翻譯"
    entry["pt-br"] = "Novo final"
end
return loc
'@
        $output = Read-ExecutionSource $outputSource
        $approvedUnit = [ordered]@{ unitId=$new.doc.units[0].unitId; action='AI_REQUIRED'; reviewStatus='approved'; suggestedZhTwExpression='"新建構翻譯"' }
        $approvedWorkset = [ordered]@{ new=[ordered]@{newline=$new.doc.newline}; units=@($approvedUnit) }
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @gameSourceRuntime -Workset $approvedWorkset } |
            Should -Not -Throw

        $wrongApproval = [ordered]@{ new=[ordered]@{newline=$new.doc.newline}; units=@([ordered]@{ unitId=$new.doc.units[0].unitId; action='AI_REQUIRED'; reviewStatus='approved'; suggestedZhTwExpression='"錯誤建構譯文"' }) }
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @gameSourceRuntime -Workset $wrongApproval } |
            Should -Throw '*execution_survival_failed:entry*'

        $wrongOutputSource = $outputSource.Replace('New final', 'Wrong final')
        $wrongOutput = Read-ExecutionSource $wrongOutputSource
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $wrongOutput.doc $wrongOutput.bytes $null @gameSourceRuntime -Workset $approvedWorkset } |
            Should -Throw '*execution_survival_failed:entry*'
    }

    It 'InterT743Fix18_Rejects changed approved content even with matching boundary whitespace' {
        $oldSource = 'local InputUtils=require("scripts/managers/input/input_utils"); return {entry={en="Old",["zh-tw"]="upstream"}}' + "`n"
        $newSource = $oldSource.Replace('en="Old"', 'en="New"')
        $old = Read-ExecutionSource $oldSource
        $new = Read-ExecutionSource $newSource
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @gameSourceRuntime
        (Get-LocalizationExecutionDecision $old.doc.units[0] $new.doc.units[0]).action | Should -BeExactly 'AI_REQUIRED'
        $review = [ordered]@{ new=[ordered]@{newline=$new.doc.newline}; units=@([ordered]@{
            unitId=$new.doc.units[0].unitId; action='AI_REQUIRED'; reviewStatus='approved'; suggestedZhTwExpression=('  "甲"' + "`n")
        }) }
        $differentContent = Read-ExecutionSource ($newSource.Replace('"upstream"', '"乙"'))
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $differentContent.doc $differentContent.bytes $null @gameSourceRuntime -Workset $review } |
            Should -Throw '*execution_survival_failed:entry*'

        # Equal execution values still cannot hide a different raw expression.
        $differentRaw = Read-ExecutionSource ($newSource.Replace('"upstream"', '("甲")'))
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $differentRaw.doc $differentRaw.bytes $null @gameSourceRuntime -Workset $review } |
            Should -Throw '*execution_survival_failed:entry*'
    }

    # Compare raw source, construction and final evidence for preserved AI_REQUIRED units.
    It 'InterT743Fix17F1_Rejects changed preserved expressions and execution values' {
        $oldSource = 'local InputUtils=require("scripts/managers/input/input_utils"); local loc={entry={en="Old",["zh-tw"]="upstream"}}; for _,v in pairs(loc) do v["zh-tw"]="final" end; return loc'
        $newSource = $oldSource.Replace('en="Old"', 'en="New"')
        $old = Read-ExecutionSource $oldSource
        $new = Read-ExecutionSource $newSource
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @gameSourceRuntime
        $new.doc.executionProof | Should -Not -BeNullOrEmpty
        (Get-LocalizationExecutionDecision $old.doc.units[0] $new.doc.units[0]).action | Should -BeExactly 'AI_REQUIRED'
        $review = [ordered]@{ new=[ordered]@{newline=$new.doc.newline}; units=@([ordered]@{
            unitId=$new.doc.units[0].unitId; action='AI_REQUIRED'; reviewStatus='preserved'; suggestedZhTwExpression=$null
        }) }
        $output = Read-ExecutionSource $newSource
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @gameSourceRuntime -Workset $review } |
            Should -Not -Throw

        # The expression evaluates identically; only the raw upstream bytes changed.
        $differentExpression = Read-ExecutionSource ($newSource.Replace('["zh-tw"]="upstream"', '["zh-tw"]=("upstream")'))
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $differentExpression.doc $differentExpression.bytes $null @gameSourceRuntime -Workset $review } |
            Should -Throw '*execution_survival_failed:entry*'

        # The constructor is unchanged, but postprocessing changes its final value.
        $differentFinal = Read-ExecutionSource ($newSource.Replace('v["zh-tw"]="final"', 'v["zh-tw"]="changed"'))
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $differentFinal.doc $differentFinal.bytes $null @gameSourceRuntime -Workset $review } |
            Should -Throw '*execution_survival_failed:entry*'

        # No constructor expression can still have a final postprocessed value.
        $withoutExpressionSource = $newSource.Replace('en="New",["zh-tw"]="upstream"', 'en="New"')
        $withoutExpression = Read-ExecutionSource $withoutExpressionSource
        Set-LocalizationExecutionPair $old.doc $withoutExpression.doc $old.bytes $withoutExpression.bytes $null @gameSourceRuntime
        $review.units[0].unitId = $withoutExpression.doc.units[0].unitId
        $outputWithoutExpression = Read-ExecutionSource $withoutExpressionSource
        { Assert-LocalizationExecutionOutput $old.doc $withoutExpression.doc $outputWithoutExpression.doc $outputWithoutExpression.bytes $null @gameSourceRuntime -Workset $review } |
            Should -Not -Throw
        $addedExpression = Read-ExecutionSource $newSource
        { Assert-LocalizationExecutionOutput $old.doc $withoutExpression.doc $addedExpression.doc $addedExpression.bytes $null @gameSourceRuntime -Workset $review } |
            Should -Throw '*execution_survival_failed:entry*'
        $differentFinalWithoutExpression = Read-ExecutionSource ($withoutExpressionSource.Replace('v["zh-tw"]="final"', 'v["zh-tw"]="changed"'))
        { Assert-LocalizationExecutionOutput $old.doc $withoutExpression.doc $differentFinalWithoutExpression.doc $differentFinalWithoutExpression.bytes $null @gameSourceRuntime -Workset $review } |
            Should -Throw '*execution_survival_failed:entry*'

        $review.units[0].unitId = $new.doc.units[0].unitId
        $review.units[0].suggestedZhTwExpression = '"replacement"'
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @gameSourceRuntime -Workset $review } |
            Should -Throw '*execution_survival_failed:entry*'
    }

    # Scenario: A generated key appears only in NEW, has zh-tw on one side, or collides with a static key.
    # Purpose: Keep the original coverage blockers and attach the generated-unit location failure.
    It 'InterT9002_Blocks unsafe generated rows and static collisions' {
        $base = New-GeneratedGameSource
        $newOnly = New-GeneratedGameSource -AddNewGeneratedKey
        $old = Read-ExecutionSource $base
        $new = Read-ExecutionSource $newOnly
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @gameSourceRuntime
        $new.doc.executionFailure | Should -BeExactly 'execution_unit_without_static_location:new_only'
        (Get-LocalizationSourceCoverage $new.doc $null $old.doc).blockedReasons |
            Should -Contain 'unproven_localization_units: colorName (unsupported_generated_localization_key); newKey (unsupported_generated_localization_key)'

        $translated = New-GeneratedGameSource -IncludeGeneratedTranslation
        $oldTranslated = Read-ExecutionSource $base
        $newTranslated = Read-ExecutionSource $translated
        Set-LocalizationExecutionPair $oldTranslated.doc $newTranslated.doc $oldTranslated.bytes $newTranslated.bytes $null @gameSourceRuntime
        $newTranslated.doc.executionFailure | Should -Match '^execution_unit_without_static_location:(red|blue)$'

        $collision = New-GeneratedGameSource -StaticRed
        $oldCollision = Read-ExecutionSource $collision
        $newCollision = Read-ExecutionSource $collision
        Set-LocalizationExecutionPair $oldCollision.doc $newCollision.doc $oldCollision.bytes $newCollision.bytes $null @gameSourceRuntime
        $newCollision.doc.executionFailure | Should -BeExactly 'execution_unit_without_static_location:red'
    }

    # Scenario: A receipt contains a forged dependency hash after a successful generated-row workset.
    # Purpose: Independently replay the pinned sources and reject altered game-source evidence.
    It 'InterT9003_Rejects a receipt with a tampered game-source hash' {
        $source = New-GeneratedGameSource
        $fixture = New-ExecutionCoverageFixture $source $source
        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @fixture @gameSourceWorksetRuntime -PassThru
        $merged = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath @gameSourceWorksetRuntime -PassThru
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $workset.new.coverage.executionProof.gameSource.files[0].sha256 = '0' * 64
        $workset.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $workset
        Save-ExecutionCoverageWorkset $workset $fixture.OutputPath
        $receiptArguments = @{
            WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged
            RepositoryRoot=$fixture.RepositoryRoot; ExpectedBaseOid=$fixture.BaseOid
            ExpectedModRelativePath='mods/Example'; PassThru=$true
        }
        { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receiptArguments @gameSourceWorksetRuntime } |
            Should -Throw '*Localization source coverage differs from independently scanned NEW bytes*'
    }

    # Scenario: A file begins with a comment or a scanner-proven local before its first unproven statement.
    # Purpose: Resolve only the exact first unproven pinned require using the scanner's byte range.
    It 'InterT9010_Uses the first unproven scanner statement for pinned require resolution' {
        $path = 'scripts/managers/input/input_utils.lua'
        $run = [ordered]@{ output = [ordered]@{ gameSource = [ordered]@{ files = @([ordered]@{ path=$path }) } } }
        $module = Get-Module LocalizationCoverage
        foreach ($source in @(
            "-- comment before first statement`nlocal InputUtils = require(`"scripts/managers/input/input_utils`")`nlocal loc = {entry={en=`"E`", [`"zh-tw`"]=`"Z`"}}`nreturn loc",
            "local InputUtils = require(`n    `"scripts/managers/input/input_utils`"`n)`nlocal loc = {entry={en=`"E`", [`"zh-tw`"]=`"Z`"}}`nreturn loc",
            "local marker = true`nlocal InputUtils = require(`"scripts/managers/input/input_utils`")`nlocal loc = {entry={en=`"E`", [`"zh-tw`"]=`"Z`"}}`nreturn loc"
        )) {
            $bytes = [Text.Encoding]::UTF8.GetBytes($source)
            $doc = Read-ExecutionSource $source
            $doc.doc.sourceInventory.firstUnprovenStatement.complete | Should -BeTrue
            $accepted = & $module { param($Document, $Bytes, $Run) Test-ExecutionFirstPinnedRequire $Document $Bytes $Run } $doc.doc $bytes $run
            $accepted | Should -BeTrue
        }
        $wrongFirst = "run_before_require()`nlocal InputUtils = require(`"scripts/managers/input/input_utils`")`nlocal loc = {entry={en=`"E`", [`"zh-tw`"]=`"Z`"}}`nreturn loc"
        $wrongBytes = [Text.Encoding]::UTF8.GetBytes($wrongFirst)
        $wrongDocument = Read-ExecutionSource $wrongFirst
        $wrongDocument.doc.sourceInventory.firstUnprovenStatement.complete | Should -BeTrue
        $rejected = & $module { param($Document, $Bytes, $Run) Test-ExecutionFirstPinnedRequire $Document $Bytes $Run } $wrongDocument.doc $wrongBytes $run
        $rejected | Should -BeFalse
        $mismatchRun = [ordered]@{ output = [ordered]@{ gameSource = [ordered]@{ files = @([ordered]@{ path='scripts/foundation/utilities/color.lua' }) } } }
        $validSource = "local marker = true`nlocal InputUtils = require(`"scripts/managers/input/input_utils`")`nlocal loc = {entry={en=`"E`", [`"zh-tw`"]=`"Z`"}}`nreturn loc"
        $validDocument = Read-ExecutionSource $validSource
        $validBytes = [Text.Encoding]::UTF8.GetBytes($validSource)
        $mismatch = & $module { param($Document, $Bytes, $Run) Test-ExecutionFirstPinnedRequire $Document $Bytes $Run } $validDocument.doc $validBytes $mismatchRun
        $mismatch | Should -BeFalse
        $unlistedSource = "local Missing = require(`"scripts/not_pinned/module`")`nlocal loc = {entry={en=`"E`", [`"zh-tw`"]=`"Z`"}}`nreturn loc"
        $unlistedDocument = Read-ExecutionSource $unlistedSource
        $unlistedBytes = [Text.Encoding]::UTF8.GetBytes($unlistedSource)
        $unlisted = & $module { param($Document, $Bytes, $Run) Test-ExecutionFirstPinnedRequire $Document $Bytes $Run } $unlistedDocument.doc $unlistedBytes $run
        $unlisted | Should -BeFalse
    }

    # Scenario: Generated English values differ only by Lua type while their JSON text might look alike.
    # Purpose: Preserve runtime types and retain the missing-static-location blocker for a number/string mismatch.
    It 'InterT9011_Rejects generated number and string English as unequal' {
        $oldFinal = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal); $oldFinal.Add('en', '1')
        $oldConstruction = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal); $oldConstruction.Add('en', '1')
        $newFinal = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal); $newFinal.Add('en', 1)
        $newConstruction = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal); $newConstruction.Add('en', 1)
        $oldGenerated = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $oldGenerated.Add('return/entry', [ordered]@{ final=$oldFinal; construction=$oldConstruction })
        $newGenerated = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $newGenerated.Add('return/entry', [ordered]@{ final=$newFinal; construction=$newConstruction })
        $rows = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $old = [ordered]@{ generated=$oldGenerated; generatedWrites=@('return/entry'); rows=$rows }
        $new = [ordered]@{ generated=$newGenerated; generatedWrites=@('return/entry'); rows=$rows }
        Test-LocalizationExecutionRowsEqual ([ordered]@{ final=[ordered]@{ en='1' }; construction=[ordered]@{ en='1' } }) ([ordered]@{ final=[ordered]@{ en=1 }; construction=[ordered]@{ en=1 } }) 'en' | Should -BeFalse
        $module = Get-Module LocalizationCoverage
        { & $module { param($OldInfo, $NewInfo) Assert-GeneratedExecutionPair $OldInfo $NewInfo } $old $new } |
            Should -Throw '*execution_unit_without_static_location:entry*'
    }

    # Scenario: OUTPUT reports generated English as a number while its constructor value is a string.
    # Purpose: Apply the same original-type and English-row validator to generated OUTPUT as raw NEW.
    It 'InterT9017_Rejects numeric generated English in OUTPUT' {
        $rows = [ordered]@{
            'return/generated' = [ordered]@{
                final = [ordered]@{ en=17 }
                construction = [ordered]@{ en='17' }
            }
        }
        $module = Get-Module LocalizationCoverage
        { & $module { param($Rows) Assert-LocalizationExecutionGeneratedRows $Rows 'OUTPUT' } $rows } |
            Should -Throw '*execution_unit_without_static_location:generated*'
    }

    # Scenario: Final zh-tw changes after construction while English and constructed zh-tw stay identical.
    # Purpose: Block NONE when postprocessing changes OLD and NEW final translations, and require NONE output to match NEW.
    It 'InterT9012_Blocks changed final zh-tw and binds NONE output to NEW' {
        $prefix = 'local InputUtils = require("scripts/managers/input/input_utils")' + "`n"
        $oldSource = $prefix + @'
local loc = { entry = { en = "Same", ["zh-tw"] = "Constructed" } }
for _, entry in pairs(loc) do
    entry.en = "Same"
    entry["zh-tw"] = "Old final"
end
return loc
'@
        $newSource = $oldSource.Replace('Old final', 'New final')
        $old = Read-ExecutionSource $oldSource
        $new = Read-ExecutionSource $newSource
        Set-LocalizationExecutionPair $old.doc $new.doc $old.bytes $new.bytes $null @gameSourceRuntime
        $decision = Get-LocalizationExecutionDecision $old.doc.units[0] $new.doc.units[0]
        $decision.changeType | Should -BeExactly 'unchanged'
        $decision.action | Should -BeExactly 'BLOCKED'
        $decision.blockedReason | Should -BeExactly 'execution_translation_postprocess_changed:entry'
        $blocker = Get-LocalizationBlockerDescriptor -Code execution_translation_postprocess_changed -Key entry -Scope unit
        $blocker.stage | Should -BeExactly 'execution-proof'
        $blocker.humanDecision | Should -BeNullOrEmpty
        $new.doc.units[0].executionZhTwPostprocessed | Should -BeTrue
        $new.doc.units[0].executionFinalZhTw | Should -BeExactly 'New final'

        $sameFinalNew = Read-ExecutionSource $oldSource
        Set-LocalizationExecutionPair $old.doc $sameFinalNew.doc $old.bytes $sameFinalNew.bytes $null @gameSourceRuntime
        $noneDecision = Get-LocalizationExecutionDecision $old.doc.units[0] $sameFinalNew.doc.units[0]
        $noneDecision.action | Should -BeExactly 'NONE'
        $differentOutput = Read-ExecutionSource $newSource
        { Assert-LocalizationExecutionOutput $old.doc $sameFinalNew.doc $differentOutput.doc $differentOutput.bytes $null @gameSourceRuntime } |
            Should -Throw '*execution_survival_failed:entry*'
        $matchingOutput = Read-ExecutionSource $oldSource
        { Assert-LocalizationExecutionOutput $old.doc $sameFinalNew.doc $matchingOutput.doc $matchingOutput.bytes $null @gameSourceRuntime } |
            Should -Not -Throw

        $outputSource = $newSource.Replace('New final', 'Output final')
        $output = Read-ExecutionSource $outputSource
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $output.doc $output.bytes $null @gameSourceRuntime } |
            Should -Not -Throw
        $output.doc.units[0].executionZhTwPostprocessed | Should -BeTrue
        $output.doc.units[0].executionFinalZhTw | Should -BeExactly 'Output final'
        $missingFinal = $outputSource.Replace('entry["zh-tw"] = "Output final"', 'entry["zh-tw"] = nil')
        $missing = Read-ExecutionSource $missingFinal
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $missing.doc $missing.bytes $null @gameSourceRuntime } |
            Should -Throw '*execution_survival_failed:*'
        $nonStringFinal = $outputSource.Replace('entry["zh-tw"] = "Output final"', 'entry["zh-tw"] = 7')
        $nonString = Read-ExecutionSource $nonStringFinal
        { Assert-LocalizationExecutionOutput $old.doc $new.doc $nonString.doc $nonString.bytes $null @gameSourceRuntime } |
            Should -Throw '*execution_survival_failed:*'

        $worksetOldSource = @'
local InputUtils = require("scripts/managers/input/input_utils")
local loc = { entry = { en = "Same", ["zh-tw"] = "Old constructor" } }
for _, entry in pairs(loc) do
    entry["zh-tw"] = "post " .. entry["zh-tw"]
end
return loc
'@
        $worksetNewSource = $worksetOldSource.Replace('Old constructor', 'New constructor')
        $fixture = New-ExecutionCoverageFixture $worksetOldSource $worksetNewSource
        $created = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @fixture @gameSourceWorksetRuntime -PassThru
        $created.outcome | Should -BeExactly 'ready' -Because ($created.blockers | ConvertTo-Json -Depth 10 -Compress)
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $entryRecord = $workset.units | Where-Object key -CEQ entry
        $entryRecord.changeType | Should -BeExactly 'zh_tw_only_changed'
        $entryRecord.action | Should -BeExactly 'RESTORE_OLD_ZH_TW'
        $entryRecord.zhTwPostprocessed | Should -BeTrue
        $entryRecord.executionFinalZhTw | Should -BeExactly 'post New constructor'
        $mergedPath = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        $rawPath = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $mergedPath -Destination $rawPath
        (& (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath @gameSourceWorksetRuntime -PassThru).result |
            Should -BeExactly 'passed'
        $applied = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $appliedEntry = $applied.units | Where-Object key -CEQ entry
        $appliedEntry.executionFinalZhTw | Should -BeExactly 'post Old constructor'
        $receiptArgs = @{ WorksetPath=$fixture.OutputPath; NewPath=$rawPath; MergedPath=$mergedPath; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath='mods/Example' }
        (& (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receiptArgs @gameSourceWorksetRuntime -PassThru).result |
            Should -BeExactly 'passed'
    }

    # Scenario: NEW keeps its constructed zh-tw but postprocessing changes the final value to English.
    # Purpose: Prevent an unchanged static classification from hiding an English replacement of the final translation.
    It 'InterT9014_Blocks NONE when NEW postprocessing replaces zh-tw with English' {
        $oldValues = [ordered]@{
            final = [ordered]@{ en='Same'; 'zh-tw'='OLD 繁中' }
            construction = [ordered]@{ en='Same'; 'zh-tw'='構建繁中' }
        }
        $newValues = [ordered]@{
            final = [ordered]@{ en='Same'; 'zh-tw'='English' }
            construction = [ordered]@{ en='Same'; 'zh-tw'='構建繁中' }
        }
        $translation = [ordered]@{ canonical='"構建繁中"' }
        $oldUnit = [ordered]@{ key='entry'; zhTwExpression=$translation; executionValues=$oldValues; executionEn='Same' }
        $newUnit = [ordered]@{ key='entry'; zhTwExpression=$translation; executionValues=$newValues; executionEn='Same' }
        $decision = Get-LocalizationExecutionDecision $oldUnit $newUnit
        $decision.changeType | Should -BeExactly 'unchanged'
        $decision.action | Should -BeExactly 'BLOCKED'
        $decision.blockedReason | Should -BeExactly 'execution_translation_postprocess_changed:entry'
    }

    # Scenario: A generated workset English value is modified and the workset hash is recomputed.
    # Purpose: Ensure independent receipt replay detects generated-row tampering.
    It 'InterT9013_Rejects tampered generated English after apply' {
        $source = New-GeneratedGameSource
        $fixture = New-ExecutionCoverageFixture $source $source
        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @fixture @gameSourceWorksetRuntime -PassThru
        $merged = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath @gameSourceWorksetRuntime -PassThru
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $generated = $workset.units | Where-Object changeType -CEQ 'generated_unchanged_untranslated' | Select-Object -First 1
        $generated.new.executionEn = 'Tampered generated value'
        $workset.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $workset
        Save-ExecutionCoverageWorkset $workset $fixture.OutputPath
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath='mods/Example' }
        { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receipt @gameSourceWorksetRuntime -PassThru } |
            Should -Throw '*execution_unit_without_static_location*'
    }

    # Scenario: The generated marker is removed and the mutable workset digest is recalculated.
    # Purpose: Rebuild generated membership from OLD and NEW execution rows at receipt time.
    It 'InterT9015_Rejects generated rows with a removed marker' {
        $source = New-GeneratedGameSource
        $fixture = New-ExecutionCoverageFixture $source $source
        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @fixture @gameSourceWorksetRuntime -PassThru
        $merged = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath @gameSourceWorksetRuntime -PassThru
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $generated = $workset.units | Where-Object changeType -CEQ 'generated_unchanged_untranslated' | Select-Object -First 1
        $null = $generated.new.Remove('generatedExecution')
        $workset.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $workset
        Save-ExecutionCoverageWorkset $workset $fixture.OutputPath
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath='mods/Example' }
        { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receipt @gameSourceWorksetRuntime -PassThru } |
            Should -Throw '*execution_unit_without_static_location*'
    }

    # Scenario: A generated row's outer source position is changed and its immutable digest is recalculated.
    # Purpose: Require generated positions to be present, null and bound to the execution proof.
    It 'InterT9016_Rejects generated position tampering at receipt time' {
        $source = New-GeneratedGameSource
        $fixture = New-ExecutionCoverageFixture $source $source
        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @fixture @gameSourceWorksetRuntime -PassThru
        $merged = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath @gameSourceWorksetRuntime -PassThru
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $generated = $workset.units | Where-Object changeType -CEQ 'generated_unchanged_untranslated' | Select-Object -First 1
        $generated.startByte = 0
        $tamperedContract = Get-ImmutableWorksetContractSha256 $workset
        $tamperedContract | Should -Not -BeExactly $workset.immutableContractSha256
        $workset.immutableContractSha256 = $tamperedContract
        Save-ExecutionCoverageWorkset $workset $fixture.OutputPath
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath='mods/Example' }
        { & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') @receipt @gameSourceWorksetRuntime -PassThru } |
            Should -Throw '*execution_unit_without_static_location*'
    }
    # Scenario: A new or existing unit has execution English but no Traditional Chinese on either side.
    # Purpose: Apply the scanner's fully locale-resolved rule before new_key or missing_zh_tw execution decisions.
    It 'InterT46_Classifies fully locale-resolved sources before execution fallback' {
        $sources = @(
            'local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("loc_\x65ntry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); local other=require("other/module"); return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/\x74ext")`nlocal other=1; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}'.Replace('`n', "`n"),
            'local TextUtils=require("scripts/utilities/ui/text")`nother=1; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}'.Replace('`n', "`n"),
            '-- Localize and scripts/utilities/ui/text`nlocal note="Localize"; local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("loc_entry")}}'.Replace('`n', "`n"),
            'local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("loc_entry") .. ": "}}',
            'local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=Localize("loc_a") .. ": " .. Localize("loc_b")}}'
        )
        foreach ($source in $sources) {
            $parsed = Read-ExecutionSource $source
            $expression = $parsed.doc.units[0].sourceExpression
            $unit = [ordered]@{ executionEn = [ordered]@{ '$sym' = 'locale-resolved' }; sourceExpression = $expression; zhTwExpression = $null }

            $newDecision = Get-LocalizationExecutionDecision $null $unit
            $newDecision.changeType | Should -BeExactly localized_source
            $newDecision.action | Should -BeExactly NONE

            $oldUnit = [ordered]@{ executionEn = $unit.executionEn; sourceExpression = $expression; zhTwExpression = $null }
            $sameEnglishDecision = Get-LocalizationExecutionDecision $oldUnit $unit
            $sameEnglishDecision.changeType | Should -BeExactly localized_source
            $sameEnglishDecision.action | Should -BeExactly NONE

            $oldUnit.executionEn = 'different English'
            $changedDecision = Get-LocalizationExecutionDecision $oldUnit $unit
            $changedDecision.changeType | Should -BeExactly localized_source
            $changedDecision.action | Should -BeExactly NONE
            $oldUnit.zhTwExpression = [ordered]@{ canonical = 'old-translation' }
            $reviewDecision = Get-LocalizationExecutionDecision $oldUnit $unit
            $reviewDecision.changeType | Should -Not -BeExactly localized_source
            $reviewDecision.action | Should -BeExactly AI_REQUIRED

            $staticUnit = [ordered]@{ sourceExpression = $expression; zhTwExpression = $null }
            (Get-LocalizationExecutionDecision $null $staticUnit).changeType | Should -BeExactly localized_source
        }

        # Scenario: Module bindings have invalid continuations or another decoded occurrence of the module path.
        # Purpose: Reject ambiguous aliases and expressions before classifying new units.
        $unresolvedSources = @(
            'local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("Plain English")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("heading")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("")}}',
            'local TextUtils=require("scripts/utilities/ui/text") and { localize_to_upper = string.upper }; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text").something; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text") .. ""; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); local Other=require("scripts/utilities/ui/text"); Other.localize_to_upper=string.upper; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); require "scripts/utilities/ui/text"; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); local other=package.loaded["scripts/utilities/ui/text"]; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); local other="scripts/utilities/ui/\x74ext"; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local Localize=function(x) return x end; return {entry={en=Localize("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); TextUtils=TextUtils; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("other/module"); return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("loc_entry", nil)}}',
            'local TextUtils=require("scripts/utilities/ui/text"); local key="loc_entry"; return {entry={en=TextUtils.localize_to_upper(key)}}',
            'local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("loc_entry") .. " loading"}}',
            'if true then local TextUtils=require("scripts/utilities/ui/text") end; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); do local TextUtils=TextUtils end; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}'
        )
        foreach ($source in $unresolvedSources) {
            $parsed = Read-ExecutionSource $source
            $unit = [ordered]@{ executionEn = [ordered]@{ '$sym' = 'runtime-value' }; sourceExpression = $parsed.doc.units[0].sourceExpression; zhTwExpression = $null }
            $unit.sourceExpression.isFullyLocaleResolvedExpression | Should -BeFalse
            $decision = Get-LocalizationExecutionDecision $null $unit
            $decision.changeType | Should -BeExactly new_key
            $decision.action | Should -BeExactly AI_REQUIRED
        }

        # Scenario: A TextUtils alias appears before its binding or require uses a dynamic argument.
        # Purpose: Require declaration-before-use order and one literal argument for every require call.
        $unresolvedBindingSources = @(
            'TextUtils.localize_to_upper("loc_entry"); local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'module("scripts/utilities/ui/" .. "text"); TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); loadfile("x.lua")(); return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); local Other=require("scripts/utilities/ui/" .. "text"); return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); package.loaded["scripts/utilities/ui/" .. "text"].localize_to_upper=string.upper; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); local dynamic=require(name); return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local TextUtils=require("scripts/utilities/ui/text"); local dynamic=require({"other/module"}); return {entry={en=TextUtils.localize_to_upper("loc_entry")}}',
            'local r=require; r("x"); local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("loc_entry")}}'
        )
        foreach ($source in $unresolvedBindingSources) {
            $parsed = Read-ExecutionSource $source
            $parsed.doc.units[0].sourceExpression.isFullyLocaleResolvedExpression | Should -BeFalse
        }

        # Scenario: A file uses package or environment escape identifiers around a TextUtils binding.
        # Purpose: Reject a TextUtils binding whenever executable identifiers can redirect module lookup or evaluation.
        $environmentEscapeIdentifiers = @('package', '_G', '_ENV', 'setfenv', 'getfenv', 'debug', 'rawset', 'loadstring', 'load', 'dofile', 'module', 'loadfile')
        foreach ($identifier in $environmentEscapeIdentifiers) {
            $source = 'local TextUtils=require("scripts/utilities/ui/text"); ' + $identifier + '.x=1; return {entry={en=TextUtils.localize_to_upper("loc_entry")}}'
            $parsed = Read-ExecutionSource $source
            $parsed.doc.units[0].sourceExpression.isFullyLocaleResolvedExpression | Should -BeFalse
        }

        # Scenario: Forbidden words appear only in comments, strings, or fields following a dot.
        # Purpose: Apply the escape check to identifier tokens only and exclude dotted field names.
        $nonIdentifierEscapeSource = '-- package _G _ENV setfenv getfenv debug rawset loadstring load dofile module loadfile' + "`n" +
            'local note="package _G _ENV setfenv getfenv debug rawset loadstring load dofile module loadfile"; local holder={}; holder.package=1; holder.module=1; holder.loadfile=1; local TextUtils=require("scripts/utilities/ui/text"); return {entry={en=TextUtils.localize_to_upper("loc_entry")}}'
        $nonIdentifierEscape = Read-ExecutionSource $nonIdentifierEscapeSource
        $nonIdentifierEscape.doc.units[0].sourceExpression.isFullyLocaleResolvedExpression | Should -BeTrue

        # Scenario: A module uses an environment escape identifier with global Localize.
        # Purpose: Keep environment restrictions scoped to TextUtils bindings.
        $globalLocalizeWithEscape = Read-ExecutionSource '_G.x=1; return {entry={en=Localize("loc_entry")}}'
        $globalLocalizeWithEscape.doc.units[0].sourceExpression.isFullyLocaleResolvedExpression | Should -BeTrue

        # Scenario: A locale-resolved expression has changed Traditional Chinese presence or lacks execution English.
        # Purpose: Preserve restore/new-key precedence and return no decision when execution evidence is unavailable alongside Chinese text.
        $resolvedExpression = [ordered]@{ isFullyLocaleResolvedExpression = $true }
        $oldWithZhTw = [ordered]@{ executionEn = 'same English'; sourceExpression = $null; zhTwExpression = [ordered]@{ canonical = 'old translation' } }
        $newWithoutZhTw = [ordered]@{ executionEn = 'same English'; sourceExpression = $resolvedExpression; zhTwExpression = $null }
        $zhTwOnlyDecision = Get-LocalizationExecutionDecision $oldWithZhTw $newWithoutZhTw
        $zhTwOnlyDecision.changeType | Should -BeExactly zh_tw_only_changed
        $zhTwOnlyDecision.action | Should -BeExactly RESTORE_OLD_ZH_TW

        $newWithZhTw = [ordered]@{ executionEn = 'same English'; sourceExpression = $resolvedExpression; zhTwExpression = [ordered]@{ canonical = 'new translation' } }
        $newKeyWithZhTwDecision = Get-LocalizationExecutionDecision $null $newWithZhTw
        $newKeyWithZhTwDecision.changeType | Should -BeExactly new_key
        $newKeyWithZhTwDecision.changeType | Should -Not -BeExactly localized_source
        $newKeyWithZhTwDecision.action | Should -BeExactly AI_REQUIRED

        $oldWithoutExecution = [ordered]@{ sourceExpression = $null; zhTwExpression = [ordered]@{ canonical = 'old translation' } }
        $newWithoutExecution = [ordered]@{ sourceExpression = $resolvedExpression; zhTwExpression = $null }
        Get-LocalizationExecutionDecision $oldWithoutExecution $newWithoutExecution | Should -BeNullOrEmpty
        $newWithoutExecutionZhTw = [ordered]@{ sourceExpression = $resolvedExpression; zhTwExpression = [ordered]@{ canonical = 'new translation' } }
        Get-LocalizationExecutionDecision $null $newWithoutExecutionZhTw | Should -BeNullOrEmpty

        # Scenario: Execution metadata has no source expression.
        # Purpose: Treat a null source expression as unresolved without triggering StrictMode property access errors.
        $nullSourceUnit = [ordered]@{ executionEn = 'same English'; sourceExpression = $null; zhTwExpression = $null }
        { Get-LocalizationExecutionDecision $null $nullSourceUnit } | Should -Not -Throw
        $nullSourceDecision = Get-LocalizationExecutionDecision $null $nullSourceUnit
        $nullSourceDecision.changeType | Should -BeExactly new_key
    }

    # Scenario: A TextUtils call has a string token the Lua key decoder cannot decode.
    # Purpose: Reject the expression as unresolved without trusting the call or leaking the decoder exception.
    It 'InterT48_Rejects undecodable TextUtils localization keys' {
        InModuleScope LuaLocalizationScanner {
            $tokens = @(
                [pscustomobject]@{ type = 'identifier'; text = 'TextUtils' }
                [pscustomobject]@{ type = 'symbol'; text = '.' }
                [pscustomobject]@{ type = 'identifier'; text = 'localize_to_upper' }
                [pscustomobject]@{ type = 'symbol'; text = '(' }
                [pscustomobject]@{ type = 'string'; text = '"loc_\q"' }
                [pscustomobject]@{ type = 'symbol'; text = ')' }
            )
            $result = Get-FullyLocaleResolvedExpressionPart -Tokens $tokens -StartIndex 0 -EndIndex 5 -Depth 0 -TextUtilsBindings @('TextUtils')
            $result.valid | Should -BeFalse
            $result.hasLocalize | Should -BeFalse
        }
    }

    # Scenario: A Solo Play shaped file registers native strings with the localization manager backend.
    # Purpose: The modeled manager records the en and zh-tw lookups, including the en fallback, beside normal output.
    It 'InterT832_ExecutesTheModeledNativeBackendRegistration' {
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes((Get-LocalizationNativeBackendSource))) @runtime
        $run.succeeded | Should -BeTrue -Because ($run.blockers | ConvertTo-Json -Compress)
        $run.output.units['return/mod_name']['zh-tw'] | Should -BeExactly '單人遊戲'
        $run.output.backendStrings.Keys -join ',' | Should -BeExactly 'backend/loc_soloplay_mission_options,backend/loc_soloplay_scroll_conditions'
        $run.output.backendStrings['backend/loc_soloplay_scroll_conditions']['en'] | Should -BeExactly 'Scroll Havoc Conditions'
        $run.output.backendStrings['backend/loc_soloplay_scroll_conditions']['zh-tw'] | Should -BeExactly '捲動浩劫條件'
        @($run.output.calls) -join ',' | Should -BeExactly ('Managers.localization:language(),' +
            'Managers.localization:append_backend_localizations(),Managers.localization:reset_cache()')

        $fallback = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes((Get-LocalizationNativeBackendSource -WithoutScrollZhTw))) @runtime
        $fallback.succeeded | Should -BeTrue
        $fallback.output.backendStrings['backend/loc_soloplay_scroll_conditions']['zh-tw'] | Should -BeExactly 'Scroll Havoc Conditions'
        $fallback.output.backendStrings['backend/loc_soloplay_mission_options']['zh-tw'] | Should -BeExactly '任務選項'
    }

    # Scenario: The registration deviates from the exact proven native backend shape.
    # Purpose: The host does not bind the manager model, so execution cannot prove the mutated file.
    It 'InterT832_LeavesManagersUnboundForNativeMutation: <Name>' -ForEach @(Get-LocalizationNativeBackendMutations | ForEach-Object { @{ Name = $_.name; Mutation = $_ } }) {
        $source = Get-LocalizationNativeBackendMutation $Mutation
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) @runtime
        $run.succeeded | Should -BeFalse
        if ($Mutation.name -ceq 'manager global shadowed') { $run.blockers[0].code | Should -BeExactly 'execution_unsupported_value' }
        else {
            $run.blockers[0].code | Should -BeExactly 'execution_unbound_global'
            $run.blockers[0].key | Should -BeExactly 'Managers'
        }
    }

    # Scenario: The driver receives the manager model line for sources that misuse the manager.
    # Purpose: The model accepts only one language query, one literal append and one cache reset, in order.
    It 'InterT832_DriverRejectsNativeManagerMisuse: <Name>' -ForEach @(Get-LocalizationNativeBackendDriverCases | ForEach-Object { @{ Name = $_.name; Case = $_ } }) {
        $luaJit = if ($runtime.ContainsKey('LuaJitPath')) { [string]$runtime.LuaJitPath } else { $null }
        $result = Invoke-LocalizationNativeBackendDriver -Engine $fixtureEngine -LuaJitPath $luaJit -Source $Case.source -Language $Case.language -Pin $gameSourcePin
        $result['failure'] | Should -BeExactly ($Case.code + ':' + $Case.key)
    }

    # Scenario: OLD and NEW change a constant prelude, so execution runs, and NEW drops a native zh-tw.
    # Purpose: Execution rows bind the native units through New, Apply and the independent receipt.
    It 'InterT832_ExecutionBackedWorksetRestoresNativeTranslation' {
        $old = (Get-LocalizationNativeBackendSource).Replace("local localization = {",
            "local version = `"1.0.1`"`nlocal localization = {`n	version_label = { en = `"Version `" .. version, [`"zh-tw`"] = `"版本 `" .. version },")
        $new = $old.Replace("		[`"zh-tw`"] = `"任務選項`",`n", '').Replace('"1.0.1"', '"1.0.2"')
        $worksetRuntime = $runtime.Clone()
        if ($syntax.ContainsKey('SyntaxCompilerForTest')) { $worksetRuntime.SyntaxCompilerForTest = $syntax.SyntaxCompilerForTest }
        $fixture = New-ExecutionCoverageFixture $old $new
        $created = & "$scripts/New-LocalizationWorkset.ps1" @fixture @worksetRuntime -PassThru
        $created.outcome | Should -BeExactly ready -Because ($created.blockers | ConvertTo-Json -Depth 10 -Compress)
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $work.new.coverage.executionProof.resolvedReasons | Should -Contain 'opaque_expression_prelude_changed: version_label'
        $mission = @($work.units | Where-Object key -CEQ 'loc_soloplay_mission_options')[0]
        $mission.containerPath | Should -BeExactly 'backend'
        $mission.action | Should -BeExactly RESTORE_OLD_ZH_TW
        $mission.old.executionValues.final['zh-tw'] | Should -BeExactly '任務選項'
        $mission.new.executionValues.final.Keys -join ',' | Should -BeExactly 'en'
        (@($work.units | Where-Object key -CEQ 'loc_soloplay_scroll_conditions')[0]).action | Should -BeExactly NONE
        $label = @($work.units | Where-Object key -CEQ 'version_label')[0]
        $label.reviewStatus = 'approved'
        $label.suggestedZhTwExpression = '"版本 " .. version'
        Save-ExecutionCoverageWorkset $work $fixture.OutputPath
        $merged = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @worksetRuntime -PassThru).result | Should -BeExactly passed
        [IO.File]::ReadAllText($merged) | Should -BeExactly $new.Replace('loc_soloplay_mission_options = {', "loc_soloplay_mission_options = {`n		[`"zh-tw`"] = `"任務選項`",")
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
        (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @worksetRuntime -PassThru).result | Should -BeExactly passed
    }

    # Scenario: OLD and NEW change a constant prelude, so execution runs, and NEW drops the zh-tw of an aliased entry.
    # Purpose: Execution rows for the alias map to its target unit, and writeback restores only the target table.
    It 'InterT832R6_ExecutionBackedWorksetMapsTheAliasRowToItsTarget' {
        $old = (Get-LocalizationAccumulatorAliasSource).Replace("local loc = {",
            "local version = `"1.0.1`"`nlocal loc = {`n	version_label = { en = `"Version `" .. version, [`"zh-tw`"] = `"版本 `" .. version },")
        $new = $old.Replace("		[`"zh-tw`"] = `"威力`",`n", '').Replace('"1.0.1"', '"1.0.2"')
        $worksetRuntime = $runtime.Clone()
        if ($syntax.ContainsKey('SyntaxCompilerForTest')) { $worksetRuntime.SyntaxCompilerForTest = $syntax.SyntaxCompilerForTest }
        $fixture = New-ExecutionCoverageFixture $old $new
        $created = & "$scripts/New-LocalizationWorkset.ps1" @fixture @worksetRuntime -PassThru
        $created.outcome | Should -BeExactly ready -Because ($created.blockers | ConvertTo-Json -Depth 10 -Compress)
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $work.new.coverage.executionProof.resolvedReasons | Should -Contain 'opaque_expression_prelude_changed: version_label'
        ($work.units | ForEach-Object key) -join ',' | Should -BeExactly 'version_label,stat_power_output,stat_stamina'
        $power = @($work.units | Where-Object key -CEQ 'stat_power_output')[0]
        $power.action | Should -BeExactly RESTORE_OLD_ZH_TW
        $power.old.executionValues.final['zh-tw'] | Should -BeExactly '威力'
        $power.new.executionValues.final['en'] | Should -BeExactly 'PWR'
        $power.new.executionValues.final.ContainsKey('zh-tw') | Should -BeFalse
        $label = @($work.units | Where-Object key -CEQ 'version_label')[0]
        $label.reviewStatus = 'approved'
        $label.suggestedZhTwExpression = '"版本 " .. version'
        Save-ExecutionCoverageWorkset $work $fixture.OutputPath
        $merged = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @worksetRuntime -PassThru).result | Should -BeExactly passed
        # The writer inserts the restored field directly after the target's opening brace; the alias line is unchanged.
        [IO.File]::ReadAllText($merged) | Should -BeExactly $new.Replace('stat_power_output = {', "stat_power_output = {`n		[`"zh-tw`"] = `"威力`",")
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
        (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @worksetRuntime -PassThru).result | Should -BeExactly passed
    }

    # Scenario: OLD and NEW change an opaque call, so execution runs with the sideloaded enemy registry, and NEW drops a registry zh-tw.
    # Purpose: Execution rows for each label map to its registry unit, and writeback restores only the registry name table.
    It 'InterT832R7_ExecutionBackedWorksetRestoresRegistryTranslation' {
        $entry = '	player_title = { en = string.upper("bot"), ["zh-tw"] = "玩家" },'
        $base = Get-LocalizationEnemyRegistryMainSource
        $oldMain = $base.Replace("local localization = {", "local localization = {`n$entry")
        $newMain = $oldMain.Replace('string.upper("bot")', 'string.upper("bots")')
        $newRegistry = Get-LocalizationEnemyRegistrySource -WithoutSpewerZhTw
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        Copy-Item -LiteralPath $executionTranslationRepositoryTemplate -Destination $root -Recurse -Force
        $inner = 'scripts/mods/AnotherScoreboard'
        $oldDirectory = Join-Path $root "mods/AnotherScoreboard/$inner"
        $null = [IO.Directory]::CreateDirectory($oldDirectory)
        [IO.File]::WriteAllText((Join-Path $oldDirectory 'AnotherScoreboard_localization.lua'), $oldMain)
        [IO.File]::WriteAllText((Join-Path $oldDirectory 'AnotherScoreboard_enemies.lua'), (Get-LocalizationEnemyRegistrySource))
        & git -C $root add -- mods
        & git -C $root commit --quiet -m fixture
        $LASTEXITCODE | Should -Be 0
        $run = Join-Path $root 'runs/review'
        $stage = Join-Path $run 'staging/localization-workset-input/AnotherScoreboard'
        $stageDirectory = Join-Path $stage $inner
        $null = [IO.Directory]::CreateDirectory($stageDirectory)
        $null = [IO.Directory]::CreateDirectory((Join-Path $run 'review-artifacts'))
        $merged = Join-Path $stageDirectory 'AnotherScoreboard_localization.lua'
        $registry = Join-Path $stageDirectory 'AnotherScoreboard_enemies.lua'
        [IO.File]::WriteAllText($merged, $newMain)
        [IO.File]::WriteAllText($registry, $newRegistry)
        $fixture = @{
            RepositoryRoot = $root; BaseOid = (& git -C $root rev-parse HEAD).Trim()
            ModRelativePath = 'mods/AnotherScoreboard'; StagingModPath = $stage; SourceId = 'coverage'
            OutputPath = Join-Path $run 'review-artifacts/localization-workset.json'
        }
        $worksetRuntime = $runtime.Clone()
        if ($syntax.ContainsKey('SyntaxCompilerForTest')) { $worksetRuntime.SyntaxCompilerForTest = $syntax.SyntaxCompilerForTest }
        $created = & "$scripts/New-LocalizationWorkset.ps1" @fixture @worksetRuntime -PassThru
        $created.outcome | Should -BeExactly ready -Because ($created.blockers | ConvertTo-Json -Depth 10 -Compress)
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $work.new.coverage.executionProof.resolvedReasons | Should -Contain 'opaque_call_sequence_changed'
        ($work.units | ForEach-Object key) -join ',' | Should -BeExactly 'player_title,player_bot,row_special_pox_hound,row_special_spewer,row_elite_rager'
        $spewer = @($work.units | Where-Object key -CEQ 'row_special_spewer')[0]
        $spewer.new.sideloadPath | Should -BeExactly 'AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies'
        $spewer.action | Should -BeExactly RESTORE_OLD_ZH_TW
        $spewer.old.executionValues.final['zh-tw'] | Should -BeExactly '瘟疫行屍噴吐者'
        $spewer.new.executionValues.final['en'] | Should -BeExactly 'Poxwalker Spewers'
        $spewer.new.executionValues.final.ContainsKey('zh-tw') | Should -BeFalse
        @($work.units | Where-Object key -CEQ 'row_elite_rager')[0].new.executionValues.final['zh-tw'] | Should -BeExactly '狂暴者'
        $title = @($work.units | Where-Object key -CEQ 'player_title')[0]
        $title.action | Should -BeExactly AI_REQUIRED
        $title.reviewStatus = 'preserved'
        Save-ExecutionCoverageWorkset $work $fixture.OutputPath
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @worksetRuntime -PassThru).result | Should -BeExactly passed
        [IO.File]::ReadAllText($merged) | Should -BeExactly $newMain
        [IO.File]::ReadAllText($registry) | Should -BeExactly $newRegistry.Replace("name = {`n				en = `"Poxwalker Spewers`",",
            "name = {`n				[`"zh-tw`"] = `"瘟疫行屍噴吐者`",`n				en = `"Poxwalker Spewers`",")
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
        (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @worksetRuntime -PassThru).result | Should -BeExactly passed
    }
}
