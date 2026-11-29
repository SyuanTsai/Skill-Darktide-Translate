# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

Describe 'Schema 15 reviewed terminology' {
    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $scriptRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'skills/auto-update-darktide-mod/scripts'
        $applyScript = Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1'
        $receiptScript = Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1'
        $runner = Join-Path $scriptRoot 'mod-update.ps1'
        $candidate = Join-Path $scriptRoot 'Test-ModUpdateCandidate.ps1'
        $pin = New-TestSkillSourcePin -SkillRoot (Split-Path -Parent $scriptRoot) -OutputPath (Join-Path $TestDrive 'reviewed-skill-pin.json')
        $reviewedRunnerRoot = Join-Path (Resolve-TestPhysicalPath -Path $TestDrive) 'rr'
        $reviewedRunnerSnapshot = Join-Path $TestDrive 'rr-baseline'
        $translationRepositoryTemplate = Join-Path $TestDrive 'translation-template'
        New-TestTranslationRepositoryTemplate -RepositoryRoot $translationRepositoryTemplate

        function New-ReviewedRunnerFixture {
            $runId = [guid]::NewGuid().ToString()
            $short = $runId.Substring(0, 8)
            $repository = Join-Path $reviewedRunnerRoot "runner-$short"
            $modPath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
            $file = 'example_localization.lua'
            $runRoot = Join-Path $repository "AI Auto Update/In Progress/examplemod-$short"
            $incoming = Join-Path $runRoot ".incoming-$runId"
            $null = New-Item -ItemType Directory -Path (Join-Path $repository $modPath), $incoming -Force
            $raw = 'return { staff = { en = "Staff", ["zh-tw"] = "杖" }, other = { en = "Staff", ["zh-tw"] = "杖" } }'
            [IO.File]::WriteAllText((Join-Path $repository "$modPath/$file"), $raw)
            & git -C $repository init --quiet
            & git -C $repository config core.longpaths true
            & git -C $repository config user.name Fixture
            & git -C $repository config user.email fixture@example.invalid
            & git -C $repository add -- $modPath
            Add-TestTranslationRules -RepositoryRoot $repository
            & git -C $repository commit --quiet -m 'Base localization'
            if ($LASTEXITCODE -ne 0) { throw 'Cannot commit the runner test base.' }

            $archivePath = Join-Path $incoming 'ExampleMod.zip'
            $zip = [IO.Compression.ZipFile]::Open($archivePath, [IO.Compression.ZipArchiveMode]::Create)
            try {
                $entry = $zip.CreateEntry("ExampleMod/$file")
                $writer = [IO.StreamWriter]::new($entry.Open())
                try { $writer.Write($raw) } finally { $writer.Dispose() }
            }
            finally { $zip.Dispose() }
            $sourceRequest = Join-Path $reviewedRunnerRoot "source-$short.json"
            [ordered]@{
                schemaVersion = 2; gameDomain = 'warhammer40kdarktide'; modId = 592; mainFileId = 1201
                version = '2.0.0'; fileName = 'ExampleMod.zip'; pageUrl = 'https://www.nexusmods.com/warhammer40kdarktide/mods/592'
                pageVersion = '2.0.0'; pageUpdatedAt = '2026-01-02T00:00:00.0000000+00:00'
                mainFileUploadedAtUtc = '2026-01-01T00:00:00.0000000+00:00'
            } | ConvertTo-Json | Set-Content -LiteralPath $sourceRequest -NoNewline
            $verified = & $runner run -RepositoryRoot $repository -ModDirectory ExampleMod -RunId $runId -WorktreeParent $reviewedRunnerRoot `
                -SourceRequestPath $sourceRequest -Provider browser -DownloadedFilePath $archivePath -SkillSourcePinPath $pin `
                -ObservationIntervalMilliseconds 0 -BaseRef HEAD -Until source-verified -PassThru
            if ($verified.stage -ne 'verify-source' -or $verified.result -ne 'passed') {
                throw ('The local ZIP fixture did not pass source verification. ' + ($verified | ConvertTo-Json -Depth 10 -Compress))
            }
            $arguments = @{ RepositoryRoot = $repository; StatePath = $verified.statePath; PassThru = $true }
            $null = & $runner extract @arguments
            $null = & $runner install @arguments
            $state = Get-Content -LiteralPath $verified.statePath -Raw | ConvertFrom-TestJson -AsHashtable
            $staging = Join-Path $runRoot 'staging/localization-workset-input/ExampleMod'
            $stagedFile = Join-Path $staging $file
            $installedFile = Join-Path $state.installRoot $file
            $worksetPath = Join-Path $runRoot 'review-artifacts/localization-workset.json'
            $requestPath = Join-Path $runRoot 'review-artifacts/reviewed-request.json'
            $null = New-Item -ItemType Directory -Path $staging -Force
            [IO.File]::Copy($installedFile, $stagedFile)
            $null = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') -RepositoryRoot $repository -BaseOid $state.baseOid `
                -ModRelativePath $modPath -StagingModPath $staging -OutputPath $worksetPath -SourceId nexus-592 -PassThru
            $workset = Get-Content -LiteralPath $worksetPath -Raw | ConvertFrom-TestJson -AsHashtable
            $unit = $workset.units | Where-Object key -CEQ staff
            $request = [ordered]@{
                schemaVersion = 1; nexusId = 592; fileId = 1201
                oldSha256 = $workset.old.sha256; newSha256 = $workset.new.sha256
                immutableContractSha256 = $workset.immutableContractSha256
                rulesSha256 = $workset.translationBinding.rulesSha256; glossarySha256 = $workset.translationBinding.glossarySha256
                reviewer = 'example-reviewer'; reviewReference = 'https://github.com/example/mods/pull/42#pullrequestreview-123'
                units = @()
                terminologyCorrection = [ordered]@{
                    sourceId = 'nexus-592'; containerPath = '$'; key = 'staff'; occurrence = 1; unitId = $unit.unitId; action = 'NONE'
                    old = [ordered]@{ sourceRaw = '"Staff"'; zhTwRaw = '"杖"' }
                    new = [ordered]@{ sourceRaw = '"Staff"'; zhTwRaw = '"杖"' }
                    translation = '法杖'
                }
            }
            $request | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $requestPath -NoNewline
            @{
                Arguments = $arguments; Raw = $raw; InstalledFile = $installedFile
                Staging = $staging; StagedFile = $stagedFile; WorksetPath = $worksetPath
                RequestPath = $requestPath
            }
        }

        function Get-ReviewedRunnerFixture {
            param([switch] $Ordinary)

            # The state, repository, and worktree contain absolute references to
            # one another. Restore the whole fixture at its original location.
            Remove-Item -LiteralPath $reviewedRunnerRoot -Recurse -Force -ErrorAction Stop
            Copy-Item -LiteralPath $reviewedRunnerSnapshot -Destination $reviewedRunnerRoot -Recurse -Force
            $fixture = $reviewedRunnerFixture.Clone()
            $fixture.Arguments = $fixture.Arguments.Clone()
            $fixture.State = Get-Content -LiteralPath $fixture.Arguments.StatePath -Raw | ConvertFrom-TestJson -AsHashtable
            $fixture.Request = Get-Content -LiteralPath $fixture.RequestPath -Raw | ConvertFrom-TestJson -AsHashtable
            if ($Ordinary) {
                [IO.File]::Delete($fixture.WorksetPath)
                [IO.File]::Delete($fixture.StagedFile)
                [IO.Directory]::Delete($fixture.Staging)
                [IO.File]::Delete($fixture.RequestPath)
            }
            $fixture
        }

        function Write-ReviewedRunnerMetadata {
            param($State)

            $source = $State.sourceTuple.contract
            $values = @('592', $source.nexus.pageUrl, '2.0.0', $source.nexus.pageUpdatedAt, '1201', '2.0.0',
                $source.nexus.mainFileUploadedAtUtc, 'ExampleMod.zip', $source.archive.size, $source.archive.sha256, 'nexus-browser')
            $labels = @('Nexus MOD ID', 'Nexus URL', 'Nexus page version', 'Nexus last updated', 'Main file ID',
                'Main file version', 'Main file uploaded at UTC', 'Archive filename', 'Archive size bytes', 'Archive SHA-256', 'Acquisition method')
            $keys = @('nexus_id', 'nexus_url', 'nexus_page_version', 'nexus_last_updated', 'main_file_id',
                'version', 'main_file_uploaded_at_utc', 'filename', 'size_bytes', 'sha256', 'acquisition_method')
            $readme = for ($i = 0; $i -lt $values.Count; $i++) { "- $($labels[$i]): $($values[$i])" }
            $hash = for ($i = 0; $i -lt $values.Count; $i++) { "$($keys[$i])=$($values[$i])" }
            $null = New-Item -ItemType Directory -Path (Join-Path $State.worktreePath '.hash') -Force
            [IO.File]::WriteAllText((Join-Path $State.worktreePath 'README.md'), ($readme -join "`n"))
            [IO.File]::WriteAllText((Join-Path $State.worktreePath '.hash/examplemod.hash'), ($hash -join "`n"))
        }

        function New-ReviewedTerminologyFixture {
            param([string] $OldSource = 'Trauma Staff Effect?', [string] $NewSource = $OldSource,
                [string] $PriorText = '震盪杖特效？', [string] $Translation = '虛空爆破力場法杖特效？',
                [string] $Extra = '', [switch] $NoDrift, [string] $GeneratedSourceId)

            $expectedNexusId = 592
            $sourceId = "nexus-$expectedNexusId"
            if (-not $GeneratedSourceId) { $GeneratedSourceId = $sourceId }

            $repository = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
            Copy-Item -LiteralPath $translationRepositoryTemplate -Destination $repository -Recurse -Force
            $mod = 'mods/ExampleMod'
            $file = 'example_localization.lua'
            $relative = "$mod/$file"
            $run = Join-Path $repository 'run'
            $stage = Join-Path $run 'staging/localization-workset-input/ExampleMod'
            $review = Join-Path $run 'review-artifacts'
            $relativeSha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($relative))).ToLowerInvariant()
            $artifacts = Join-Path $run ('artifacts/localization/' + $relativeSha.Substring(0, 16))
            $null = New-Item -ItemType Directory -Path @((Join-Path $repository $mod), $stage, $review, $artifacts) -Force
            $oldText = @"
return {
    staff_circle_enabled = { en = "$OldSource", ["zh-tw"] = "$PriorText", fr = "Effet" },
    unselected = { en = "Same", ["zh-tw"] = "$PriorText" },
    drift = { en = "Stable", ["zh-tw"] = "留存" },
$Extra}
"@
            $newText = $oldText.Replace('en = "' + $OldSource + '"', 'en = "' + $NewSource + '"')
            if (-not $NoDrift) { $newText = $newText.Replace('"留存"', '"上游"') }
            $oldFile = Join-Path $repository $relative
            [IO.File]::WriteAllText($oldFile, ($oldText -replace '\r?\n', "`n"))
            & git -C $repository -c core.autocrlf=false add -- $relative
            if ($LASTEXITCODE -ne 0) { throw 'Cannot stage synthetic OLD fixture.' }
            $tree = (& git -C $repository write-tree).Trim()
            if ($LASTEXITCODE -ne 0) { throw 'Cannot write synthetic base tree.' }
            $base = (& git -C $repository -c user.name=Fixture -c user.email=fixture@example.invalid commit-tree $tree -m 'Synthetic OLD').Trim()
            if ($LASTEXITCODE -ne 0) { throw 'Cannot create synthetic immutable base.' }
            $rawNew = Join-Path $artifacts 'new.lua'
            $stageFile = Join-Path $stage $file
            $newText = $newText -replace '\r?\n', "`r`n"
            [IO.File]::WriteAllText($rawNew, $newText, [Text.UTF8Encoding]::new($true))
            [IO.File]::Copy($rawNew, $stageFile)
            $worksetPath = Join-Path $review 'localization-workset.json'
            & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') -RepositoryRoot $repository -BaseOid $base `
                -ModRelativePath $mod -StagingModPath $stage -OutputPath $worksetPath -SourceId $GeneratedSourceId -PassThru |
                Out-Null
            $workset = Get-Content -LiteralPath $worksetPath -Raw | ConvertFrom-Json -AsHashtable
            $unit = @($workset.units | Where-Object key -CEQ 'staff_circle_enabled')[0]
            $request = [ordered]@{
                schemaVersion = 1
                nexusId = $expectedNexusId
                fileId = 1201
                oldSha256 = $workset.old.sha256
                newSha256 = $workset.new.sha256
                immutableContractSha256 = $workset.immutableContractSha256
                rulesSha256 = $workset.translationBinding.rulesSha256
                glossarySha256 = $workset.translationBinding.glossarySha256
                reviewer = 'example-reviewer'
                reviewReference = 'https://github.com/example/mods/pull/42#pullrequestreview-123'
                units = @()
                terminologyCorrection = [ordered]@{
                    sourceId = $sourceId; containerPath = '$'; key = 'staff_circle_enabled'
                    occurrence = 1; unitId = $unit.unitId; action = 'NONE'
                    old = [ordered]@{ sourceRaw = '"' + $OldSource + '"'; zhTwRaw = '"' + $PriorText + '"' }
                    new = [ordered]@{ sourceRaw = '"' + $NewSource + '"'; zhTwRaw = '"' + $PriorText + '"' }
                    translation = $Translation
                }
            }
            $requestPath = Join-Path $review 'reviewed-request.json'
            $request | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $requestPath -NoNewline
            @{
                Request = $request
                Workset = $workset
                StageFile = $stageFile
                MergedPath = Join-Path $artifacts 'merged.lua'
                RunRoot = $run
                Parameters = @{
                    WorksetPath = $worksetPath; NewPath = $rawNew; RepositoryRoot = $repository
                    ExpectedBaseOid = $base; ExpectedModRelativePath = $mod; TerminologyRequestPath = $requestPath
                    ExpectedNexusId = $expectedNexusId; ExpectedMainFileId = 1201; PassThru = $true
                }
                NewText = $newText
            }
        }

        $defaultReviewedFixture = New-ReviewedTerminologyFixture
        $defaultReviewedFiles = @{}
        foreach ($path in @($defaultReviewedFixture.StageFile, $defaultReviewedFixture.Parameters.NewPath,
                $defaultReviewedFixture.Parameters.WorksetPath, $defaultReviewedFixture.Parameters.TerminologyRequestPath)) {
            $defaultReviewedFiles[$path] = [IO.File]::ReadAllBytes($path)
        }

        function Get-DefaultReviewedTerminologyFixture {
            [IO.File]::Delete($defaultReviewedFixture.MergedPath)
            [IO.File]::Delete((Join-Path $defaultReviewedFixture.RunRoot 'review-artifacts/new.lua'))
            foreach ($path in $defaultReviewedFiles.Keys) {
                [IO.File]::WriteAllBytes($path, $defaultReviewedFiles[$path])
            }
            $fixture = $defaultReviewedFixture.Clone()
            $fixture.Parameters = $fixture.Parameters.Clone()
            $fixture.Workset = Get-Content -LiteralPath $fixture.Parameters.WorksetPath -Raw | ConvertFrom-Json -AsHashtable
            $fixture.Request = Get-Content -LiteralPath $fixture.Parameters.TerminologyRequestPath -Raw | ConvertFrom-Json -AsHashtable
            $fixture
        }

        $reviewedRunnerFixture = New-ReviewedRunnerFixture
        Copy-Item -LiteralPath $reviewedRunnerRoot -Destination $reviewedRunnerSnapshot -Recurse -Force
    }

    It 'InterT10_RoutesReviewedRequestThroughLocalizationAndCandidateGate: <entry>' -ForEach @(
        @{ entry = 'first localization'; resume = $false }
        @{ entry = 'run resume'; resume = $true }
    ) {
        # Given
        $fixture = Get-ReviewedRunnerFixture
        $arguments = $fixture.Arguments
        if (-not $resume) {
            [IO.File]::Delete($fixture.WorksetPath)
            [IO.File]::Delete($fixture.StagedFile)
            [IO.Directory]::Delete($fixture.Staging)
        }

        # When
        $localized = if ($resume) { & $runner run @arguments -Until localized -TerminologyRequestPath $fixture.RequestPath }
            else { & $runner localization @arguments -TerminologyRequestPath $fixture.RequestPath }

        # Then
        $localized.result | Should -BeExactly 'passed'
        [IO.File]::ReadAllText($fixture.StagedFile) |
            Should -BeExactly $fixture.Raw.Replace('staff = { en = "Staff", ["zh-tw"] = "杖"', 'staff = { en = "Staff", ["zh-tw"] = "法杖"')
        if (-not $resume) { return }
        Write-ReviewedRunnerMetadata -State $fixture.State
        (& $runner build-commits @arguments).result | Should -BeExactly 'passed'
        [IO.File]::ReadAllText($fixture.InstalledFile) | Should -BeExactly ([IO.File]::ReadAllText($fixture.StagedFile))

        # Given
        $savedState = [IO.File]::ReadAllText($arguments.StatePath)
        $ordinaryState = $savedState | ConvertFrom-TestJson -AsHashtable
        $ordinaryState.localizationWorkset.Remove('terminologyRequest')
        $ordinaryState | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $arguments.StatePath -NoNewline

        # When / Then
        try {
            { & $candidate -StatePath $arguments.StatePath -PassThru | Out-Null } |
                Should -Throw '*Localization workset apply receipt fields are malformed*'
        }
        finally { [IO.File]::WriteAllText($arguments.StatePath, $savedState) }

        # When
        (& $runner validate @arguments).result | Should -BeExactly 'passed'

        # Then
        $state = Get-Content -LiteralPath $arguments.StatePath -Raw | ConvertFrom-TestJson -AsHashtable
        $report = Get-Content -LiteralPath $state.candidateGate.validationReportPath -Raw | ConvertFrom-TestJson -AsHashtable
        $proof = $report.terminologyCorrection
        $proof.requestSha256 | Should -BeExactly (Get-FileHash -LiteralPath $fixture.RequestPath).Hash.ToLowerInvariant()
        $proof.reviewer | Should -BeExactly $fixture.Request.reviewer
        $proof.reviewReference | Should -BeExactly $fixture.Request.reviewReference
        $report.worksetDeletion.status | Should -BeExactly 'deleted'
    }

    # Scenario: New is retried after a reviewed terminology replacement.
    # Purpose: Require fresh authorization, preserve approved output, and reject rehashed translation loss in all consumers.
    It 'InterT81_RepeatedNewChecksReviewedTerminologySurvival: <Mutation>' -ForEach @(
        @{ Mutation = 'missing' }, @{ Mutation = 'wrong' }
    ) {
        $f = New-ReviewedTerminologyFixture -PriorText 'OLD_TW' -Translation 'REVIEWED_TW' -NoDrift
        $p = $f.Parameters
        (& $applyScript @p).result | Should -BeExactly 'passed'
        $newParameters = @{
            RepositoryRoot = $p.RepositoryRoot; BaseOid = $p.ExpectedBaseOid; ModRelativePath = $p.ExpectedModRelativePath
            StagingModPath = Split-Path -Parent $f.StageFile; OutputPath = $p.WorksetPath; SourceId = 'nexus-592'; PassThru = $true
        }
        $generator = Join-Path $scriptRoot 'New-LocalizationWorkset.ps1'
        { & $generator @newParameters } | Should -Throw '*same reviewed terminology request*'
        foreach ($name in @('TerminologyRequestPath', 'ExpectedNexusId', 'ExpectedMainFileId')) { $newParameters[$name] = $p[$name] }
        (& $generator @newParameters).status | Should -BeExactly 'applied'
        (& $applyScript @p).idempotent | Should -BeTrue
        $receiptParameters = $p.Clone()
        Copy-Item $f.StageFile $f.MergedPath
        $receiptParameters.MergedPath = $f.MergedPath
        $receiptParameters.RunRoot = $f.RunRoot
        (& $receiptScript @receiptParameters).result | Should -BeExactly 'passed'
        $newParameters.ExpectedMainFileId = 9999
        { & $generator @newParameters } | Should -Throw '*trusted context*'
        $newParameters.ExpectedMainFileId = $p.ExpectedMainFileId
        $text = [IO.File]::ReadAllText($f.StageFile)
        $changed = if ($Mutation -ceq 'missing') { $text.Replace('["zh-tw"] = "REVIEWED_TW",', '') }
            else { $text.Replace('"REVIEWED_TW"', '"BROKEN"') }
        $changed | Should -Not -BeExactly $text
        [IO.File]::WriteAllText($f.StageFile, $changed)
        Copy-Item $f.StageFile $f.MergedPath
        $w = Get-Content $p.WorksetPath -Raw | ConvertFrom-Json -AsHashtable
        $w.apply.outputSha256 = (Get-FileHash $f.StageFile).Hash.ToLowerInvariant()
        $w.apply.outputSize = ([IO.File]::ReadAllBytes($f.StageFile)).Length
        $w | ConvertTo-Json -Depth 40 | Set-Content $p.WorksetPath
        $before = [IO.File]::ReadAllText($p.WorksetPath)
        { & $generator @newParameters } | Should -Throw '*OLD zh-tw survival failed: staff_circle_enabled*'
        { & $applyScript @p } | Should -Throw '*OLD zh-tw survival failed: staff_circle_enabled*'
        { & $receiptScript @receiptParameters } | Should -Throw '*OLD zh-tw survival failed: staff_circle_enabled*'
        [IO.File]::ReadAllText($p.WorksetPath) | Should -BeExactly $before
        [IO.File]::ReadAllText($f.StageFile) | Should -BeExactly $changed
    }

    It 'InterT11_PreservesOrdinaryRunnerWorksetAndBytes' {
        # Given
        $fixture = Get-ReviewedRunnerFixture -Ordinary
        $arguments = $fixture.Arguments
        $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($fixture.InstalledFile))

        # When
        $localized = & $runner localization @arguments

        # Then
        $localized.result | Should -BeExactly 'passed'
        $workset = Get-Content -LiteralPath $fixture.WorksetPath -Raw | ConvertFrom-TestJson -AsHashtable
        $workset.sourceId | Should -BeExactly 'examplemod'
        $workset.apply.Contains('terminologyCorrection') | Should -BeFalse
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($fixture.StagedFile)) | Should -BeExactly $before
    }

    It 'InterT12_RejectsMismatchedOrStaleRunnerRequestBeforeLocalizationWrite' {
        # Given
        $fixture = Get-ReviewedRunnerFixture
        $arguments = $fixture.Arguments
        $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($fixture.InstalledFile))
        $worksetBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($fixture.WorksetPath))
        $approved = Get-Content -LiteralPath $fixture.RequestPath -Raw

        foreach ($case in @(
            @{ field = 'key'; value = 'other'; error = '*Reviewed terminology*' },
            @{ field = 'fileId'; value = 1202; error = '*differs from trusted context*' },
            @{ field = 'newSha256'; value = ('0' * 64); error = '*request is stale*' }
        )) {
            # When
            $request = $approved | ConvertFrom-TestJson -AsHashtable
            if ($case.field -eq 'key') { $request.terminologyCorrection.key = $case.value }
            else { $request[$case.field] = $case.value }
            $request | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $fixture.RequestPath -NoNewline

            # Then
            { & $runner localization @arguments -TerminologyRequestPath $fixture.RequestPath } | Should -Throw $case.error
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($fixture.StagedFile)) | Should -BeExactly $before
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($fixture.InstalledFile)) | Should -BeExactly $before
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($fixture.WorksetPath)) | Should -BeExactly $worksetBefore
        }
    }

    # Scenario: InterT01 verifies one explicit unchanged terminology correction from raw OLD and NEW.
    # Purpose: Exercise generation, production Apply and independent Receipt with real Git and exact Lua bytes.
    It 'InterT01_VerifiesReviewedTerminologyAndPreservesUnselectedBytes' {
        # Given
        $fixture = New-ReviewedTerminologyFixture
        $parameters = $fixture.Parameters
        $encoding = [Text.UTF8Encoding]::new($true)
        $priorWorkset = $fixture.Workset
        $workingOld = Join-Path $parameters.RepositoryRoot $priorWorkset.old.path
        [IO.File]::WriteAllText($workingOld, 'A working-tree file that differs from the pinned blob')
        $expectedText = $fixture.NewText.Replace('["zh-tw"] = "震盪杖特效？", fr', '["zh-tw"] = "虛空爆破力場法杖特效？", fr').Replace('"上游"', '"留存"')

        # When
        $applied = & $applyScript @parameters
        [IO.File]::Copy($fixture.StageFile, $fixture.MergedPath)
        $verified = & $receiptScript @parameters -RunRoot $fixture.RunRoot -MergedPath $fixture.MergedPath

        # Then
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($fixture.StageFile)) |
            Should -BeExactly ([Convert]::ToBase64String([byte[]]($encoding.GetPreamble() + $encoding.GetBytes($expectedText))))
        $applied.result | Should -BeExactly 'passed'
        $verified.result | Should -BeExactly 'passed'
        $verified.editCount | Should -Be 2
        $proof = $verified.terminologyCorrection
        $proof.schemaVersion | Should -Be 1
        $proof.requestSha256 | Should -BeExactly ((Get-FileHash -LiteralPath $parameters.TerminologyRequestPath).Hash.ToLowerInvariant())
        $proof.nexusId | Should -Be 592
        $proof.fileId | Should -Be 1201
        $proof.sourceId | Should -BeExactly 'nexus-592'
        $proof.action | Should -BeExactly 'NONE'
        $proof.edit.operation | Should -BeExactly 'TERMINOLOGY_REPLACE'
        $proof.edit.oldSha256 | Should -BeExactly ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($encoding.GetBytes('"震盪杖特效？"'))).ToLowerInvariant())
        $proof.edit.replacementBase64 | Should -BeExactly ([Convert]::ToBase64String($encoding.GetBytes('"虛空爆破力場法杖特效？"')))
        $proof.reviewer | Should -BeExactly $fixture.Request.reviewer
        $proof.reviewReference | Should -BeExactly $fixture.Request.reviewReference
        ($applied.terminologyCorrection | ConvertTo-Json -Depth 10 -Compress) |
            Should -BeExactly ($proof | ConvertTo-Json -Depth 10 -Compress)
        $workset = Get-Content -LiteralPath $parameters.WorksetPath -Raw | ConvertFrom-Json -AsHashtable
        $workset.immutableContractSha256 | Should -BeExactly $priorWorkset.immutableContractSha256
        (ConvertTo-Json -InputObject $workset.units -Depth 20 -Compress) |
            Should -BeExactly (ConvertTo-Json -InputObject $priorWorkset.units -Depth 20 -Compress)
    }

    # Scenario: A single unchanged unit has an approved terminology correction and coverage evidence.
    # Purpose: Preserve OLD inventory while allowing only the reviewed replacement through all consumers.
    It 'InterT13_PreservesCoverageWithReviewedTerminologyAcrossApplyReceiptAndRetry' {
        $fixture = New-ReviewedTerminologyFixture -OldSource Staff -PriorText '杖' -Translation '法杖' -NoDrift
        $parameters = $fixture.Parameters
        $fixture.Workset.new.zhTwSurvival.Count | Should -Be 3
        @($fixture.Workset.new.zhTwSurvival | Where-Object reason -CNE 'preserve_old_zh_tw').Count | Should -Be 0
        $expected = $fixture.NewText.Replace('["zh-tw"] = "杖", fr', '["zh-tw"] = "法杖", fr')
        (& $applyScript @parameters).result | Should -BeExactly 'passed'
        [IO.File]::ReadAllText($fixture.StageFile) | Should -BeExactly $expected
        [IO.File]::Copy($fixture.StageFile, $fixture.MergedPath)
        (& $receiptScript @parameters -RunRoot $fixture.RunRoot -MergedPath $fixture.MergedPath).result | Should -BeExactly 'passed'
        (& $applyScript @parameters).idempotent | Should -BeTrue
        [IO.File]::ReadAllText($fixture.StageFile) | Should -BeExactly $expected
    }

    # Scenario: Output hashes are forged after changing an unapproved unit or the approved result.
    # Purpose: Receipt and already-written Apply must enforce unit-scoped, exact terminology survival.
    It 'InterT14_RejectsUnapprovedOutputDespiteReviewedTerminology: <label>' -ForEach @(
        @{ label = 'other unit'; From = 'unselected = { en = "Same", ["zh-tw"] = "杖"'; To = 'unselected = { en = "Same", ["zh-tw"] = "法杖"'; Reason = '*unselected*lost its original translation*' }
        @{ label = 'selected unit'; From = '["zh-tw"] = "法杖", fr'; To = '["zh-tw"] = "未核准", fr'; Reason = '*staff_circle_enabled*differs from reviewed terminology replacement*' }
    ) {
        $fixture = New-ReviewedTerminologyFixture -OldSource Staff -PriorText '杖' -Translation '法杖' -NoDrift
        $parameters = $fixture.Parameters
        $null = & $applyScript @parameters
        $text = [IO.File]::ReadAllText($fixture.StageFile)
        $text.Contains($From) | Should -BeTrue
        [IO.File]::WriteAllText($fixture.StageFile, $text.Replace($From, $To), [Text.UTF8Encoding]::new($true))
        [IO.File]::Copy($fixture.StageFile, $fixture.MergedPath)
        $w = Get-Content $parameters.WorksetPath -Raw | ConvertFrom-Json -AsHashtable
        $w.apply.outputSha256 = (Get-FileHash $fixture.StageFile).Hash.ToLowerInvariant()
        $w.apply.outputSize = ([IO.File]::ReadAllBytes($fixture.StageFile)).Length
        $w | ConvertTo-Json -Depth 40 | Set-Content $parameters.WorksetPath -NoNewline
        $before = (Get-FileHash $parameters.WorksetPath).Hash
        { & $applyScript @parameters } | Should -Throw $Reason
        { & $receiptScript @parameters -RunRoot $fixture.RunRoot -MergedPath $fixture.MergedPath } | Should -Throw $Reason
        (Get-FileHash $parameters.WorksetPath).Hash | Should -BeExactly $before
    }

    # Scenario: InterT02 applies the workset using only the ordinary entry points.
    # Purpose: Keep both NONE fields byte-exact and retain the ordinary evidence schema.
    It 'InterT02_PreservesOrdinaryNoneWithoutTerminologyOptions' {
        # Given
        $fixture = New-ReviewedTerminologyFixture -GeneratedSourceId 'examplemod'
        $parameters = $fixture.Parameters
        $encoding = [Text.UTF8Encoding]::new($true)
        $null = $parameters.Remove('TerminologyRequestPath')
        $null = $parameters.Remove('ExpectedNexusId')
        $null = $parameters.Remove('ExpectedMainFileId')

        # When
        $applied = & $applyScript -WorksetPath $parameters.WorksetPath -PassThru
        [IO.File]::Copy($fixture.StageFile, $fixture.MergedPath)
        $verified = & $receiptScript @parameters -RunRoot $fixture.RunRoot -MergedPath $fixture.MergedPath

        # Then
        $expectedText = $fixture.NewText.Replace('"上游"', '"留存"')
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($fixture.StageFile)) |
            Should -BeExactly ([Convert]::ToBase64String([byte[]]($encoding.GetPreamble() + $encoding.GetBytes($expectedText))))
        $applied.editCount | Should -Be 1
        $verified.editCount | Should -Be 1
        $applied.Contains('terminologyCorrection') | Should -BeFalse
        $verified.Contains('terminologyCorrection') | Should -BeFalse
    }

    # Scenario: InterT03 receives a request with stale approvals, mismatched identity, or an invalid proof shape.
    # Purpose: Reject unproven inputs before any staging or workset write.
    foreach ($case in @(
        @{ label = 'Nexus ID'; alter = { $request.nexusId++ }; expectedMessage = '*Nexus, MAIN file, or generated source ID*' }
        @{ label = 'MAIN file ID'; alter = { $request.fileId++ }; expectedMessage = '*Nexus, MAIN file, or generated source ID*' }
        @{ label = 'missing trusted MAIN file ID'; alter = { $parameters.Remove('ExpectedMainFileId') }; expectedMessage = '*trusted Nexus and MAIN file IDs*' }
        @{ label = 'request source ID'; alter = { $request.terminologyCorrection.sourceId = 'nexus-593' }; expectedMessage = '*generated source ID*' }
        @{ label = 'generated source ID'; generatedSourceId = 'nexus-593'; alter = {}; expectedMessage = '*generated source ID*' }
        @{ label = 'lookalike source ID'; alter = { $request.terminologyCorrection.sourceId += [char]0x200F }; expectedMessage = '*generated source ID*' }
        @{ label = 'unit ID'; alter = { $request.terminologyCorrection.unitId += 'x' }; expectedMessage = '*locator*' }
        @{ label = 'key'; alter = { $request.terminologyCorrection.key = 'unselected' }; expectedMessage = '*locator*' }
        @{ label = 'container'; alter = { $request.terminologyCorrection.containerPath = '$.moved' }; expectedMessage = '*locator*' }
        @{ label = 'occurrence'; alter = { $request.terminologyCorrection.occurrence++ }; expectedMessage = '*locator*' }
        @{ label = 'request action'; alter = { $request.terminologyCorrection.action = 'AI_REQUIRED' }; expectedMessage = '*unchanged NONE*' }
        @{ label = 'OLD source literal'; alter = { $request.terminologyCorrection.old.sourceRaw = '"Wrong OLD"' }; expectedMessage = '*prior literals*' }
        @{ label = 'NEW zh-tw literal'; alter = { $request.terminologyCorrection.new.zhTwRaw = '"錯誤"' }; expectedMessage = '*prior literals*' }
        @{ label = 'OLD digest'; alter = { $request.oldSha256 = 'a' * 64 }; expectedMessage = '*stale*' }
        @{ label = 'NEW digest'; alter = { $request.newSha256 = 'b' * 64 }; expectedMessage = '*stale*' }
        @{ label = 'immutable digest'; alter = { $request.immutableContractSha256 = 'c' * 64 }; expectedMessage = '*stale*' }
        @{ label = 'rules digest'; alter = { $request.rulesSha256 = 'd' * 64 }; expectedMessage = '*stale*' }
        @{ label = 'glossary digest'; alter = { $request.glossarySha256 = 'e' * 64 }; expectedMessage = '*stale*' }
        @{ label = 'base OID'; alter = { $parameters.ExpectedBaseOid = 'a' * 40 }; expectedMessage = '*pinned base OID*' }
        @{ label = 'string ID'; alter = { $request.fileId = '1201' }; expectedMessage = '*positive JSON integers*' }
        @{ label = 'nonempty units'; alter = { $request.units = @('another unit') }; expectedMessage = '*empty JSON array*' }
        @{ label = 'extra proof field'; alter = { $request.terminologyCorrection.new.extra = 'extra' }; expectedMessage = '*duplicate or unexpected field*' }
        @{ label = 'missing proof field'; alter = { $request.terminologyCorrection.old.Remove('zhTwRaw') }; expectedMessage = '*missing a required field*' }
        @{ label = 'malformed reviewer'; alter = { $request.reviewer = 'example reviewer' }; expectedMessage = '*malformed review attestation*' }
        @{ label = 'no-op'; alter = { $request.terminologyCorrection.translation = '震盪杖特效？' }; expectedMessage = '*no-op*' }
    )) {
        It "InterT03_RejectsInvalidReviewedRequest: $($case.label)" -ForEach @($case) {
            param($alter, $expectedMessage, $generatedSourceId)

            # Given
            $fixture = if ($generatedSourceId) { New-ReviewedTerminologyFixture -GeneratedSourceId $generatedSourceId }
                else { Get-DefaultReviewedTerminologyFixture }
            $request = $fixture.Request
            $parameters = $fixture.Parameters
            $worksetHash = (Get-FileHash -LiteralPath $parameters.WorksetPath).Hash
            $stageHash = (Get-FileHash -LiteralPath $fixture.StageFile).Hash
            . $alter
            $request | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $parameters.TerminologyRequestPath -NoNewline

            # When / Then
            { & $applyScript @parameters } | Should -Throw $expectedMessage
            (Get-FileHash -LiteralPath $parameters.WorksetPath).Hash | Should -BeExactly $worksetHash
            (Get-FileHash -LiteralPath $fixture.StageFile).Hash | Should -BeExactly $stageHash
        }
    }

    # Scenario: InterT04 receives duplicate keys, non-JSON syntax, or an oversized request.
    # Purpose: Check the raw JSON proof before PowerShell can collapse a duplicate property.
    It 'InterT04_RejectsInvalidProofBytes: <label>' -ForEach @(
        @{ label = 'top-level duplicate'; alter = { $json -replace '"nexusId":592', '"nexusId":592,"nexusId":592' }; expectedMessage = '*duplicate or unexpected field*' }
        @{ label = 'nested escaped duplicate'; alter = { $json -replace '"sourceRaw":', '"\u0073ourceRaw":"bad","sourceRaw":' }; expectedMessage = '*duplicate or unexpected field*' }
        @{ label = 'invalid syntax'; alter = { $json + '}' }; expectedMessage = '*Json*' }
        @{ label = 'oversized'; alter = { $json + (' ' * 65536) }; expectedMessage = '*65536 bytes*' }
    ) {
        # Given
        $fixture = Get-DefaultReviewedTerminologyFixture
        $parameters = $fixture.Parameters
        $json = $fixture.Request | ConvertTo-Json -Depth 10 -Compress
        [IO.File]::WriteAllText($parameters.TerminologyRequestPath, (& $alter))

        # When / Then
        { & $applyScript @parameters } | Should -Throw $expectedMessage
    }

    # Scenario: InterT05 targets parsed bytes that cannot prove one unchanged literal.
    # Purpose: Prevent a changed action, duplicate or dynamic locator, or expression from becoming a terminology edit.
    It 'InterT05_RejectsUnprovenParsedUnit: <label>' -ForEach @(
        @{ label = 'changed English'; fixtureArgs = @{ NewSource = 'Changed effect?' }; expectedMessage = '*unchanged NONE*' }
        @{ label = 'changed English format control'; fixtureArgs = @{ NewSource = ('Trauma Staff Effect?' + [char]0x200F) }; expectedMessage = '*unchanged NONE*' }
        @{ label = 'concatenated source'; fixtureArgs = @{ OldSource = 'Trauma" .. " Staff Effect?' }; expectedMessage = '*quoted Lua literal*' }
        @{ label = 'concatenated translation'; fixtureArgs = @{ PriorText = '震盪杖" .. "特效？' }; expectedMessage = '*quoted Lua literal*' }
        @{ label = 'non-UTF-8 escape'; fixtureArgs = @{ PriorText = '震盪杖\xFF特效？' }; expectedMessage = '*decodes as UTF-8*' }
        @{ label = 'duplicate unit'; fixtureArgs = @{ Extra = 'staff_circle_enabled = { en = "Trauma Staff Effect?", ["zh-tw"] = "震盪杖特效？" },' }; expectedMessage = '*Blocked localization workset*' }
        @{ label = 'duplicate scalar key'; fixtureArgs = @{ Extra = '["staff_circle_enabled"] = false,' }; expectedMessage = '*Blocked localization workset*' }
        @{ label = 'computed key'; fixtureArgs = @{ Extra = '[unknownKey] = false,' }; expectedMessage = '*Blocked localization workset*' }
    ) {
        # Given
        $fixture = New-ReviewedTerminologyFixture @fixtureArgs
        $parameters = $fixture.Parameters
        $beforeHash = (Get-FileHash -LiteralPath $fixture.StageFile).Hash
        if ($label -cin @('computed key', 'duplicate unit', 'duplicate scalar key')) {
            # Document proof rejects ambiguous keys before terminology locator resolution.
            $workset = Get-Content -LiteralPath $parameters.WorksetPath -Raw | ConvertFrom-Json -AsHashtable
            $workset.status | Should -BeExactly 'blocked'
            $reason = if ($label -ceq 'computed key') { 'unproven_computed_key' } else { 'duplicate_static_key' }
            @($workset.new.coverage.unprovenFields).reason | Should -Contain $reason
        }

        # When / Then
        { & $applyScript @parameters } | Should -Throw $expectedMessage
        (Get-FileHash -LiteralPath $fixture.StageFile).Hash | Should -BeExactly $beforeHash
    }

    # Scenario: InterT06 presents an explicit translation that changes existing protected structure.
    # Purpose: Retain named and printf argument order, Darktide markup, glyphs, format controls, and line shape.
    It 'InterT06_RejectsChangedProtectedContent: <label>' -ForEach @(
        @{ label = 'named argument order'; from = '{name} {count}'; to = '{count} {name}' }
        @{ label = 'printf argument order'; from = '%s %02d'; to = '%02d %s' }
        @{ label = 'markup'; from = '{#color(255,0,0)}'; to = '{#color(0,0,0)}' }
        @{ label = 'BMP PUA'; from = [string][char]0xE001; to = [string][char]0xE002 }
        @{ label = 'supplementary PUA'; from = [char]::ConvertFromUtf32(0xF0001); to = [char]::ConvertFromUtf32(0xF0002) }
        @{ label = 'format control'; from = [string][char]0x200F; to = '' }
        @{ label = 'supplementary format control'; from = [char]::ConvertFromUtf32(0xE0001); to = '' }
        @{ label = 'newline'; from = "`n"; to = ' ' }
        @{ label = 'blank line'; from = "`n`n第二列`n第三列"; to = "`n第二列`n`n第三列" }
    ) {
        # Given
        $prior = '{#color(255,0,0)}舊 {name} {count} %s %02d ' + [char]0xE001 + [char]::ConvertFromUtf32(0xF0001) +
            [char]0x200F + [char]::ConvertFromUtf32(0xE0001) + '\n\n第二列\n第三列{#reset()}'
        $approved = $prior.Replace('舊', '新').Replace('\n', "`n").Replace($from, $to)
        $fixture = New-ReviewedTerminologyFixture -PriorText $prior -Translation $approved
        $parameters = $fixture.Parameters

        # When / Then
        { & $applyScript @parameters } | Should -Throw '*protected*'
    }

    # Scenario: InterT07 applies reviewed plain text with intact placeholders, controls, glyphs, and newlines.
    # Purpose: Verify that safe literal encoding supports valid protected content and quotes without changing the file layout.
    It 'InterT07_PreservesProtectedTokensAndEscapesApprovedText' {
        # Given
        $prior = '{#color(255,0,0)}舊 {name} %s %02d ' + [char]0xE001 + '\n次列{#reset()}'
        $literal = $prior.Replace('舊', '新\"術語\"')
        $approved = $literal.Replace('\n', "`n").Replace('\"', '"')
        $fixture = New-ReviewedTerminologyFixture -PriorText $prior -Translation $approved -NoDrift
        $parameters = $fixture.Parameters

        # When
        $null = & $applyScript @parameters
        [IO.File]::Copy($fixture.StageFile, $fixture.MergedPath)
        $verified = & $receiptScript @parameters -RunRoot $fixture.RunRoot -MergedPath $fixture.MergedPath

        # Then
        $verified.editCount | Should -Be 1
        [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($verified.terminologyCorrection.edit.replacementBase64)) |
            Should -BeExactly ('"' + $literal + '"')
    }

    # Scenario: InterT08 reopens a completed run with a modified request or a modified artifact.
    # Purpose: Require Receipt to verify the actual proof, edit, and source/output bytes independently.
    It 'InterT08_ReconstructsProofAndRejectsTampering: <label>' -ForEach @(
        @{ label = 'request attestation'; alter = { $request.reviewer = 'other-reviewer' }; expectedMessage = '*independently reconstructed request and edit*' }
        @{ label = 'persisted evidence'; alter = { $workset.apply.terminologyCorrection.reviewReference = 'review-99' }; expectedMessage = '*independently reconstructed request and edit*' }
        @{ label = 'recorded edit'; alter = { $workset.apply.edits[-1].oldSha256 = 'a' * 64 }; expectedMessage = '*deterministic edit plan*' }
        @{ label = 'raw NEW file'; alter = { [IO.File]::AppendAllText($parameters.NewPath, '-- tampered') }; expectedMessage = '*Raw NEW localization evidence differs*' }
        @{ label = 'relocated raw NEW file'; alter = {
            $other = Join-Path $fixture.RunRoot 'review-artifacts/new.lua'
            [IO.File]::Copy($parameters.NewPath, $other)
            $parameters.NewPath = $other
        }; expectedMessage = '*fixed raw NEW localization evidence path*' }
        @{ label = 'merged evidence'; alter = { [IO.File]::AppendAllText($fixture.MergedPath, '-- tampered') }; expectedMessage = '*Merged localization evidence differs*' }
        @{ label = 'staged output'; alter = { [IO.File]::AppendAllText($fixture.StageFile, '-- tampered') }; expectedMessage = '*staged output differs*' }
        @{ label = 'missing terminology options'; alter = {
            $null = $parameters.Remove('TerminologyRequestPath')
            $null = $parameters.Remove('ExpectedNexusId')
            $null = $parameters.Remove('ExpectedMainFileId')
        }; expectedMessage = '*receipt fields are malformed*' }
    ) {
        # Given
        $fixture = Get-DefaultReviewedTerminologyFixture
        $parameters = $fixture.Parameters
        $null = & $applyScript @parameters
        [IO.File]::Copy($fixture.StageFile, $fixture.MergedPath)
        $workset = Get-Content -LiteralPath $parameters.WorksetPath -Raw | ConvertFrom-Json -AsHashtable
        $request = $fixture.Request
        $requestPath = $parameters.TerminologyRequestPath
        . $alter
        $request | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $requestPath -NoNewline
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $parameters.WorksetPath -NoNewline

        # When / Then
        { & $receiptScript @parameters -RunRoot $fixture.RunRoot -MergedPath $fixture.MergedPath } | Should -Throw $expectedMessage
    }

    # Scenario: InterT09 resumes a pending receipt on either side of the staged file write.
    # Purpose: Recover only with the original review and reject a missing, stale, or substituted request.
    It 'InterT09_RecoversOnlyWithTheSameRequest: <label>' -ForEach @(
        @{ label = 'before target write'; alreadyWritten = $false }
        @{ label = 'after target write'; alreadyWritten = $true }
    ) {
        # Given
        $fixture = Get-DefaultReviewedTerminologyFixture
        $parameters = $fixture.Parameters
        $requestBytes = [IO.File]::ReadAllBytes($parameters.TerminologyRequestPath)
        $first = & $applyScript @parameters
        $outputHash = (Get-FileHash -LiteralPath $fixture.StageFile).Hash
        $pending = Get-Content -LiteralPath $parameters.WorksetPath -Raw | ConvertFrom-Json -AsHashtable
        $pending.status = 'applying'
        $pending.apply.status = 'pending'
        $pending | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $parameters.WorksetPath -NoNewline
        if (-not $alreadyWritten) { [IO.File]::Copy($parameters.NewPath, $fixture.StageFile, $true) }
        $pendingHash = (Get-FileHash -LiteralPath $parameters.WorksetPath).Hash
        $stageHash = (Get-FileHash -LiteralPath $fixture.StageFile).Hash

        # When / Then
        { & $applyScript -WorksetPath $parameters.WorksetPath -PassThru } | Should -Throw '*same reviewed terminology request*'
        $originalDigest = $fixture.Request.newSha256
        $fixture.Request.newSha256 = 'a' * 64
        $fixture.Request | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $parameters.TerminologyRequestPath -NoNewline
        { & $applyScript @parameters } | Should -Throw '*stale*'
        $fixture.Request.newSha256 = $originalDigest
        $fixture.Request.reviewReference = 'another-review'
        $fixture.Request | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $parameters.TerminologyRequestPath -NoNewline
        { & $applyScript @parameters } | Should -Throw '*recorded receipt*'
        (Get-FileHash -LiteralPath $parameters.WorksetPath).Hash | Should -BeExactly $pendingHash
        (Get-FileHash -LiteralPath $fixture.StageFile).Hash | Should -BeExactly $stageHash
        [IO.File]::WriteAllBytes($parameters.TerminologyRequestPath, $requestBytes)
        $recovered = & $applyScript @parameters
        $recovered.idempotent | Should -Be $alreadyWritten
        $recovered.terminologyCorrection.requestSha256 | Should -BeExactly $first.terminologyCorrection.requestSha256
        (Get-FileHash -LiteralPath $fixture.StageFile).Hash | Should -BeExactly $outputHash
        $repeated = & $applyScript @parameters
        $repeated.idempotent | Should -BeTrue
        $repeated.worksetSha256 | Should -BeExactly $recovered.worksetSha256
    }
}
