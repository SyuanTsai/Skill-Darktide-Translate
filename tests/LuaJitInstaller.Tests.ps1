# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

Describe 'Manual LuaJIT installer' {
    BeforeAll {
        Set-StrictMode -Version Latest
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $fixtureRoot = Resolve-TestPhysicalPath $TestDrive
        $fixtureRepo = Join-Path $fixtureRoot 'repo'
        $checkout = Join-Path $fixtureRoot 'source checkout'
        $sourceFiles = Join-Path $checkout 'src'
        $jitDirectory = Join-Path $sourceFiles 'jit'
        New-Item -ItemType Directory -Path $jitDirectory -Force | Out-Null
        & git -C $checkout init -q
        if ($LASTEXITCODE -ne 0) { throw 'Could not initialize offline LuaJIT fixture.' }
        & git -C $checkout -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false `
            commit --allow-empty -qm 'Offline LuaJIT source fixture'
        if ($LASTEXITCODE -ne 0) { throw 'Could not commit offline LuaJIT fixture.' }
        $sourceCommit = (& git -C $checkout rev-parse HEAD).Trim()
        if ($LASTEXITCODE -ne 0) { throw 'Could not resolve offline LuaJIT fixture HEAD.' }

        $exeName = if ($IsWindows) { 'luajit.exe' } else { 'luajit' }
        $buildArtifact = Join-Path $sourceFiles $exeName
        [IO.File]::WriteAllText($buildArtifact, 'fake LuaJIT executable')
        [IO.File]::WriteAllText((Join-Path $jitDirectory 'vmdef.lua'), 'fake jit module')
        if ($IsWindows) { [IO.File]::WriteAllText((Join-Path $sourceFiles 'lua51.dll'), 'fake DLL') }

        $pinRelative = 'skills/auto-update-darktide-mod/assets/luajit-pin.json'
        $originalPin = Join-Path $repoRoot $pinRelative
        $pin = Get-Content -LiteralPath $originalPin -Raw | ConvertFrom-Json -AsHashtable
        $pin['luajit']['commit'] = $sourceCommit
        $versionPrefix = [string]$pin['luajit']['expectedVersion']
        $versionBanner = "$versionPrefix -- fixture"
        $versionProbe = { param($Executable) $versionBanner }.GetNewClosure()
        $buildCommand = { param($SourcePath) Join-Path $SourcePath "src/$exeName" }.GetNewClosure()
        $fixturePin = Join-Path $fixtureRepo $pinRelative
        New-Item -ItemType Directory -Path (Split-Path -Parent $fixturePin) -Force | Out-Null
        $pin | ConvertTo-Json | Set-Content -LiteralPath $fixturePin
        $installerRelative = 'scripts/Install-LuaJit.ps1'
        $installer = Join-Path $fixtureRepo $installerRelative
        foreach ($relative in @($installerRelative, 'config/test-environment.json', 'skills/auto-update-darktide-mod/scripts/PathSafety.psm1')) {
            $target = Join-Path $fixtureRepo $relative
            New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
            $source = Join-Path $repoRoot $relative
            if (Test-Path -LiteralPath $source -PathType Leaf) { Copy-Item -LiteralPath $source -Destination $target }
        }

        $priorReceipt = '{"schemaVersion":1,"pester":{"version":"6.2.0","installedAtUtc":"2026-11-28T10:59:36.8212406+00:00"},"powerShell":{"version":"7.7.0"},"other":[1,2]}'
        function New-PreviousLuaJitInstall {
            [void][IO.Directory]::CreateDirectory($installDirectory)
            [IO.File]::WriteAllText($installedExecutable, 'previous LuaJIT executable')
            [IO.File]::WriteAllText($receiptPath, $priorReceipt)
        }
    }

    BeforeEach {
        $toolRoot = Join-Path $fixtureRoot ('tool root ' + [guid]::NewGuid().ToString('N'))
        $installParent = Join-Path $toolRoot 'luajit'
        $installDirectory = Join-Path $installParent $sourceCommit
        $installedExecutable = Join-Path $installDirectory $exeName
        $receiptPath = Join-Path $toolRoot 'install-receipt.json'
        $installArguments = @{
            ToolRoot = $toolRoot
            SourceDirectory = $checkout
            BuildCommandForTest = $buildCommand
            VersionProbeForTest = $versionProbe
        }
    }

    # Scenario: The tool root already contains a receipt for Pester and PowerShell.
    # Purpose: Publish all LuaJIT artifacts and merge the MOD #439 receipt fields.
    It 'InterT10_InstallsLuaJitAndPreservesOtherReceiptEntries' {
        [void][IO.Directory]::CreateDirectory($toolRoot)
        [IO.File]::WriteAllText($receiptPath, $priorReceipt)

        $output = @(& $installer @installArguments 6>&1)

        $output | Should -Contain $installedExecutable
        ($output -join "`n") | Should -Match 'pass .* explicitly as -LuaJitPath'
        ($output -join "`n") | Should -Match 'machine/build-specific'
        Get-Content -LiteralPath $installedExecutable -Raw | Should -BeExactly 'fake LuaJIT executable'
        Test-Path -LiteralPath (Join-Path $installDirectory 'jit/vmdef.lua') -PathType Leaf | Should -BeTrue
        if ($IsWindows) { Test-Path -LiteralPath (Join-Path $installDirectory 'lua51.dll') -PathType Leaf | Should -BeTrue }
        $receipt = Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable -DateKind String
        ($receipt['luajit'].Keys -join ',') | Should -BeExactly 'commit,version,sha256,installedAtUtc'
        $receipt['luajit']['commit'] | Should -BeExactly $sourceCommit
        $receipt['luajit']['version'] | Should -BeExactly $versionBanner
        $receipt['luajit']['sha256'] | Should -BeExactly (Get-FileHash -LiteralPath $installedExecutable).Hash.ToLowerInvariant()
        [DateTimeOffset]::Parse($receipt['luajit']['installedAtUtc']).Offset | Should -Be ([TimeSpan]::Zero)
        $receipt.Remove('luajit')
        ($receipt | ConvertTo-Json -Compress) | Should -BeExactly $priorReceipt
    }

    # Scenario: A second invocation finds the same executable, version and receipt digest.
    # Purpose: Preserve the existing receipt and return the path without starting a build.
    It 'InterT20_ReusesVerifiedInstallWithoutRebuilding' {
        & $installer @installArguments | Out-Null
        $previous = Get-Content -LiteralPath $receiptPath -Raw
        $installArguments['BuildCommandForTest'] = { throw 'Build must not run on verified re-install.' }

        $output = @(& $installer @installArguments 6>&1)

        $output | Should -Contain $installedExecutable
        ($output -join "`n") | Should -Match 'already installed and matches its receipt'
        Get-Content -LiteralPath $receiptPath -Raw | Should -BeExactly $previous
    }

    # Scenario: Installed bytes or the full reported version diverge from the receipt.
    # Purpose: Rebuild an invalid install even when its version prefix is still correct.
    It 'InterT25_RebuildsAfter<Change>Mismatch' -ForEach @(@{ Change = 'Hash' }, @{ Change = 'Version' }) {
        & $installer @installArguments | Out-Null
        if ($Change -eq 'Hash') {
            [IO.File]::WriteAllText($installedExecutable, 'stale executable')
        }
        else {
            $previous = Get-Content -LiteralPath $receiptPath -Raw
            [IO.File]::WriteAllText($receiptPath, $previous.Replace($versionBanner, "$versionPrefix -- stale"))
        }

        & $installer @installArguments | Out-Null

        Get-Content -LiteralPath $installedExecutable -Raw | Should -BeExactly 'fake LuaJIT executable'
        $receipt = Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable
        $receipt['luajit']['version'] | Should -BeExactly $versionBanner
        $receipt['luajit']['sha256'] | Should -BeExactly (Get-FileHash -LiteralPath $installedExecutable).Hash.ToLowerInvariant()
    }

    # Scenario: The build or staged artifact produces a different version banner.
    # Purpose: Reject either artifact before changing the install or receipt.
    It 'InterT30_RejectsVersionMismatchAt<Phase>' -ForEach @(@{ Phase = 'Build' }, @{ Phase = 'Staging' }) {
        $installArguments['VersionProbeForTest'] = {
            param($Executable)
            if ($Phase -eq 'Build' -or $Executable -ne $buildArtifact) { 'LuaJIT unexpected version' }
            else { $versionBanner }
        }.GetNewClosure()

        { & $installer @installArguments } | Should -Throw '*LuaJIT version mismatch*'

        Test-Path -LiteralPath $installDirectory | Should -BeFalse
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
        @(Get-ChildItem -LiteralPath $installParent -ErrorAction SilentlyContinue).Count | Should -Be 0
    }

    # Scenario: The supplied checkout points at a different commit.
    # Purpose: Refuse unpinned sources before building or publishing.
    It 'InterT40_RejectsSourceCommitMismatchBeforeBuilding' {
        $wrongCheckout = Join-Path $fixtureRoot 'wrong checkout'
        & git clone -q --no-hardlinks $checkout $wrongCheckout
        if ($LASTEXITCODE -ne 0) { throw 'Could not clone the offline fixture.' }
        & git -C $wrongCheckout -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false `
            commit --allow-empty -qm 'Wrong commit'
        if ($LASTEXITCODE -ne 0) { throw 'Could not create the wrong fixture commit.' }
        $installArguments['SourceDirectory'] = $wrongCheckout
        $installArguments['BuildCommandForTest'] = { throw 'Build must not run for an unpinned checkout.' }

        { & $installer @installArguments } | Should -Throw '*Source commit verification failed*'

        Test-Path -LiteralPath $installDirectory | Should -BeFalse
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    # Scenario: Renaming the staged directory fails after the previous directory was backed up.
    # Purpose: Restore the prior executable and keep its receipt unchanged.
    It 'InterT50_RestoresPreviousInstallWhenDirectoryPublicationFails' {
        New-PreviousLuaJitInstall
        Mock Rename-Item { [IO.Directory]::Move($LiteralPath, (Join-Path (Split-Path -Parent $LiteralPath) $NewName)) }
        Mock Rename-Item { throw 'simulated directory publication failure' } -ParameterFilter { $LiteralPath -like '*.staging-*' }

        { & $installer @installArguments } | Should -Throw '*simulated directory publication failure*'

        Get-Content -LiteralPath $installedExecutable -Raw | Should -BeExactly 'previous LuaJIT executable'
        Get-Content -LiteralPath $receiptPath -Raw | Should -BeExactly $priorReceipt
        @(Get-ChildItem -LiteralPath $installParent).Count | Should -Be 1
        @(Get-ChildItem -LiteralPath $toolRoot -Filter 'install-receipt.*.tmp').Count | Should -Be 0
    }

    # Scenario: The new receipt is staged and its rename fails after executable publication.
    # Purpose: Show the complete new JSON exists beside the old receipt and rollback keeps the old bytes.
    It 'InterT60_StagesReceiptBesideTargetAndRollsBackOnAtomicPublishFailure' {
        New-PreviousLuaJitInstall
        Mock Rename-Item { [IO.Directory]::Move($LiteralPath, (Join-Path (Split-Path -Parent $LiteralPath) $NewName)) }
        Mock Rename-Item {
            $root = Split-Path -Parent (Split-Path -Parent $LiteralPath)
            $oldReceipt = Join-Path $root 'install-receipt.json'
            $temporary = @(Get-ChildItem -LiteralPath $root -Filter 'install-receipt.*.tmp')
            $temporary.Count | Should -Be 1
            $stagedReceipt = Get-Content -LiteralPath $temporary[0].FullName -Raw | ConvertFrom-Json -AsHashtable
            $stagedReceipt['luajit']['sha256'] | Should -Match '^[0-9a-f]{64}$'
            (Get-Content -LiteralPath $oldReceipt -Raw | ConvertFrom-Json -AsHashtable).Contains('luajit') | Should -BeFalse
            [IO.Directory]::Move($LiteralPath, (Join-Path (Split-Path -Parent $LiteralPath) $NewName))
            [IO.File]::Delete($temporary[0].FullName)
        } -ParameterFilter { $LiteralPath -like '*.staging-*' }

        { & $installer @installArguments } | Should -Throw '*install-receipt.*.tmp*'

        Get-Content -LiteralPath $installedExecutable -Raw | Should -BeExactly 'previous LuaJIT executable'
        Get-Content -LiteralPath $receiptPath -Raw | Should -BeExactly $priorReceipt
        @(Get-ChildItem -LiteralPath $installParent).Count | Should -Be 1
        @(Get-ChildItem -LiteralPath $toolRoot -Filter 'install-receipt.*.tmp').Count | Should -Be 0
    }

    # Scenario: Git cannot be resolved on PATH when a build is needed.
    # Purpose: Fail offline with clear prerequisite remediation.
    It 'InterT70_ReportsHowToInstallMissingGit' {
        Mock Get-Command {} -ParameterFilter { $Name -eq 'git' }

        { & $installer @installArguments } | Should -Throw '*Install Git and ensure git is on PATH*'

        Test-Path -LiteralPath $installDirectory | Should -BeFalse
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    # Scenario: The configured override is unusable and an explicit absolute path is supplied.
    # Purpose: Keep explicit tool root selection ahead of the environment default.
    It 'InterT75_UsesExplicitToolRootBeforeEnvironmentOverride' {
        $overrideName = (Get-Content -LiteralPath (Join-Path $repoRoot 'config/test-environment.json') -Raw | ConvertFrom-Json).toolRoot.environmentOverride
        $previousOverride = [Environment]::GetEnvironmentVariable($overrideName)
        try {
            [Environment]::SetEnvironmentVariable($overrideName, 'relative-override')
            & $installer @installArguments | Should -BeExactly $installedExecutable
        }
        finally { [Environment]::SetEnvironmentVariable($overrideName, $previousOverride) }
    }

    # Scenario: ToolRoot is a relative path or redirects through a filesystem link.
    # Purpose: Keep publication inside the selected absolute physical directory.
    It 'InterT80_RejectsUnsafeToolRoots' {
        $installArguments['ToolRoot'] = 'relative-tool-root'
        { & $installer @installArguments } | Should -Throw '*ToolRoot must be an absolute path*'

        [void][IO.Directory]::CreateDirectory($toolRoot)
        $link = "$toolRoot-link"
        New-TestReparsePoint -Path $link -Target $toolRoot | Out-Null
        $installArguments['ToolRoot'] = $link
        { & $installer @installArguments } | Should -Throw '*reparse points or symbolic links*'
        @(Get-ChildItem -LiteralPath $toolRoot -Force).Count | Should -Be 0
    }

    # Scenario: Repository scripts and workflows are inspected without running them.
    # Purpose: Keep the installer out of consumer and test automation.
    It 'UnitT90_InstallerIsAbsentFromOtherScriptsAndWorkflows' {
        $candidates = & git -C $repoRoot ls-files --cached --others --exclude-standard -- `
            '*.ps1' '*.psm1' '*.psd1' '*.py' '*.sh' '*.cmd' '*.bat' '.github/workflows/*.yml' '.github/workflows/*.yaml'
        if ($LASTEXITCODE -ne 0) { throw 'Could not enumerate repository scripts for the manual-only contract.' }
        $otherScripts = @($candidates | Where-Object { $_ -notin @($installerRelative, 'tests/LuaJitInstaller.Tests.ps1') })
        $references = @(foreach ($path in $otherScripts) {
            Select-String -LiteralPath (Join-Path $repoRoot $path) -Pattern '(?<!test_env[/\\])Install-LuaJit' |
                Where-Object { $path -ne 'tests/RepositoryContract.Tests.ps1' -or $_.Line.Trim() -ne "'scripts/Install-LuaJit.ps1'," }
        })
        $references.Count | Should -Be 0 -Because ($references -join "`n")
    }

    # Scenario: A successful install reads the fixture pin, and the packaged pin is compared with Git HEAD.
    # Purpose: Protect both pin files from writes and keep the portable SHA-256 unset.
    It 'InterT95_PreservesPinBytesAndLeavesPortableHashUnset' {
        $before = (Get-FileHash -LiteralPath $fixturePin).Hash
        $packagedPin = Get-Content -LiteralPath $originalPin -Raw | ConvertFrom-Json -AsHashtable
        $packagedPin['luajit'].Contains('expectedSha256') | Should -BeTrue
        $packagedPin['luajit']['expectedSha256'] | Should -BeNullOrEmpty

        & $installer @installArguments | Out-Null

        (Get-FileHash -LiteralPath $fixturePin).Hash | Should -BeExactly $before
        $actualOid = & git -C $repoRoot hash-object --no-filters -- $originalPin
        if ($LASTEXITCODE -ne 0) { throw 'Could not hash the packaged LuaJIT pin.' }
        $headOid = & git -C $repoRoot rev-parse "HEAD:$pinRelative"
        if ($LASTEXITCODE -ne 0) { throw 'Could not read the packaged LuaJIT pin from Git HEAD.' }
        $actualOid | Should -BeExactly $headOid
    }
}
