# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

Describe 'Repository test environment' {
    BeforeAll {
        $script:RepositoryRoot = Split-Path -Parent $PSScriptRoot
        $script:ModulePath = Join-Path $script:RepositoryRoot 'scripts/TestEnvironment.psm1'
        $script:PreflightPath = Join-Path $script:RepositoryRoot 'scripts/Test-TestEnvironment.ps1'
        $script:InstallerPath = Join-Path $script:RepositoryRoot 'scripts/Install-TestEnvironment.ps1'
        Import-Module $script:ModulePath -Force

        # Runs a cmd.exe command line that switches to code page 950, then restores the caller's console code pages,
        # because chcp changes the shared console and would otherwise outlive the test run.
        function Invoke-TestCmdWithCodePage950 {
            param([Parameter(Mandatory)][string] $Command)
            $originalOutput = [Console]::OutputEncoding
            $originalInput = [Console]::InputEncoding
            try {
                $output = @(& cmd.exe /d /c ('chcp 950 >nul & ' + $Command))
                [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = ($output -join "`n") }
            }
            finally {
                try { [Console]::OutputEncoding = $originalOutput } catch { Write-Verbose "Console output encoding was not restorable: $($_.Exception.Message)" }
                try { [Console]::InputEncoding = $originalInput } catch { Write-Verbose "Console input encoding was not restorable: $($_.Exception.Message)" }
            }
        }

        function New-TestPesterManifest {
            param([string] $Root, [string] $Version)
            $moduleRoot = Join-Path $Root "Pester/$Version"
            New-Item -ItemType Directory -Path $moduleRoot -Force | Out-Null
            $manifest = Join-Path $moduleRoot 'Pester.psd1'
            [IO.File]::WriteAllText($manifest, "@{ ModuleVersion = '$Version'; RootModule = 'Pester.psm1' }`n", [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $moduleRoot 'Pester.psm1'), "# fixture`n", [Text.UTF8Encoding]::new($false))
            $manifest
        }

        # Builds a minimal offline Pester nupkg and returns its path and SHA-256.
        function New-TestPesterPackage {
            param([string] $Name)
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $source = Join-Path $TestDrive "package-source-$Name"
            New-Item -ItemType Directory -Path $source | Out-Null
            [IO.File]::WriteAllText((Join-Path $source 'Pester.psd1'), "@{ ModuleVersion = '6.3.0'; RootModule = 'Pester.psm1' }`n", [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $source 'Pester.psm1'), "# fixture`n", [Text.UTF8Encoding]::new($false))
            $package = Join-Path $TestDrive "Pester.6.3.0.$Name.nupkg"
            [IO.Compression.ZipFile]::CreateFromDirectory($source, $package)
            [pscustomobject]@{ Path = $package; Sha256 = (Get-FileHash -LiteralPath $package -Algorithm SHA256).Hash.ToLowerInvariant() }
        }

        # A luajit receipt entry in the shape the manual LuaJIT installer writes, plus fields a double cannot represent exactly.
        $script:LuaJitEntryJson = '{"commit":"3bfb8fa4ab970b36d42d108ead04e92341c49998","version":"LuaJIT 2.1.1795687819 -- fixture","sha256":"' + ('a' * 64) + '","installedAtUtc":"2026-11-28T10:59:36.8212406+05:45","files":{"jit/vmdef.lua":"' + ('b' * 64) + '"}}'
        $script:PrecisionTokens = @('0.10000000000000001234', '123456789012345678901234567890', '1.5E+300', '-0.0')

        function Assert-TestLuaJitEntryUnchanged {
            param([string] $ReceiptPath)
            $receipt = [Text.Json.Nodes.JsonNode]::Parse([IO.File]::ReadAllText($ReceiptPath))
            [Text.Json.Nodes.JsonNode]::DeepEquals($receipt['luajit'], [Text.Json.Nodes.JsonNode]::Parse($script:LuaJitEntryJson)) | Should -BeTrue
        }
    }

    # Scenario: The current shell is Windows PowerShell or older than the CI minimum.
    # Purpose: Block unsupported runtimes while showing both expected and actual values.
    It 'UnitT10_BlocksAnUnsupportedPowerShellRuntime_<edition>_<version>' -ForEach @(
        @{ edition = 'Desktop'; version = '5.1.22621.2506' },
        @{ edition = 'Core'; version = '7.5.9' }
    ) {
        $check = Test-TestEnvironmentPowerShell -Edition $edition -Version ([version]$version) -MinimumVersion ([version]'7.6.6')
        $check.status | Should -Be 'blocked'
        $check.expected | Should -Match '7\.6\.6'
        $check.actual | Should -Match ([regex]::Escape($version))
    }

    # Scenario: The current PowerShell is newer than the configured minimum.
    # Purpose: Preserve the latest-stable policy by accepting future stable versions.
    It 'UnitT11_AcceptsANewerPowerShellRuntime' {
        $check = Test-TestEnvironmentPowerShell -Edition Core -Version ([version]'7.7.0') -MinimumVersion ([version]'7.6.6')
        $check.status | Should -Be 'pass'
    }

    # Scenario: Explicit Pester manifests are older, newer, or receipt-tampered.
    # Purpose: Require the minimum version and verify receipt-bound manifest integrity.
    It 'UnitT20_ValidatesPesterVersionAndReceiptHash' {
        $old = New-TestPesterManifest -Root (Join-Path $TestDrive 'old') -Version '6.1.0'
        (Test-TestEnvironmentPester -ManifestPath $old -MinimumVersion ([version]'6.2.0')).status | Should -Be 'blocked'
        $new = New-TestPesterManifest -Root (Join-Path $TestDrive 'new') -Version '6.3.0'
        (Test-TestEnvironmentPester -ManifestPath $new -MinimumVersion ([version]'6.2.0')).status | Should -Be 'pass'
        $wrongHash = '0' * 64
        (Test-TestEnvironmentPester -ManifestPath $new -MinimumVersion ([version]'6.2.0') -ExpectedSha256 $wrongHash).status |
            Should -Be 'blocked'
    }

    # Scenario: The effective execution policy prevents ordinary script execution.
    # Purpose: Direct users to the standard runtime without normalizing policy bypasses.
    It 'UnitT30_BlocksRestrictedExecutionPolicyWithoutBypassAdvice' {
        $check = Test-TestEnvironmentExecutionPolicy -ExecutionPolicy Restricted -IsWindows $true
        $check.status | Should -Be 'blocked'
        $check.remediation | Should -Match '不要用 -ExecutionPolicy Bypass'
        $check.remediation | Should -Not -Match '(?i)建議.+-ExecutionPolicy\s+Bypass'
    }

    # Scenario: Git rejects the repository because ownership is untrusted.
    # Purpose: Surface the precise safe.directory remediation as a user decision.
    It 'UnitT40_ReportsDubiousOwnershipWithSafeDirectoryAdvice' {
        $check = Test-TestEnvironmentGitResult -RepositoryRoot 'C:\repo' -ExitCode 128 -Output 'fatal: detected dubious ownership in repository'
        $check.status | Should -Be 'blocked'
        $check.remediation | Should -Match 'git config --global --add safe\.directory'
    }

    # Scenario: Skill files move between clean, untracked, unstaged, staged, and out-of-package states.
    # Purpose: Mirror the InterT20 Git-index prerequisite without rejecting unrelated changes.
    It 'InterT50_ValidatesTheSkillPackageAgainstTheGitIndex' {
        $root = Join-Path $TestDrive 'repository'
        $skill = Join-Path $root 'skills/auto-update-darktide-mod'
        New-Item -ItemType Directory -Path $skill -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $skill 'SKILL.md'), "fixture`n", [Text.UTF8Encoding]::new($false))
        & git -C $root init --quiet
        & git -C $root config user.name fixture
        & git -C $root config user.email fixture@example.invalid
        & git -C $root add -- skills
        & git -C $root commit --quiet -m fixture

        (Test-TestEnvironmentSkillPackageIndex -RepositoryRoot $root).status | Should -Be 'pass'
        [IO.File]::WriteAllText((Join-Path $skill 'new.txt'), "new`n", [Text.UTF8Encoding]::new($false))
        $untracked = Test-TestEnvironmentSkillPackageIndex -RepositoryRoot $root
        $untracked.status | Should -Be 'blocked'
        $untracked.actual | Should -Match 'new\.txt'
        Remove-Item -LiteralPath (Join-Path $skill 'new.txt')

        [IO.File]::AppendAllText((Join-Path $skill 'SKILL.md'), "changed`n", [Text.UTF8Encoding]::new($false))
        (Test-TestEnvironmentSkillPackageIndex -RepositoryRoot $root).status | Should -Be 'blocked'
        & git -C $root add -- skills/auto-update-darktide-mod/SKILL.md
        (Test-TestEnvironmentSkillPackageIndex -RepositoryRoot $root).status | Should -Be 'pass'
        [IO.File]::WriteAllText((Join-Path $root 'outside.txt'), "outside`n", [Text.UTF8Encoding]::new($false))
        (Test-TestEnvironmentSkillPackageIndex -RepositoryRoot $root).status | Should -Be 'pass'
    }

    # Scenario: The orchestrator receives a preflight failure before importing Pester.
    # Purpose: Ensure a missing explicit manifest exits nonzero without starting Pester.
    It 'InterT60_StopsInvokeTestsBeforePesterWhenPreflightIsBlocked' {
        $missing = Join-Path $TestDrive 'missing/Pester.psd1'
        $powerShell = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $output = @(& $powerShell -NoProfile -File (Join-Path $script:RepositoryRoot 'tests/Invoke-Tests.ps1') -PesterManifestPath $missing 2>&1)
        $LASTEXITCODE | Should -Be 2
        ($output -join "`n") | Should -Match 'pester-module'
    }

    # Scenario: Invoke-Tests runs the preflight from a console that uses the zh-TW code page 950, and the preflight reports a blocked check.
    # Purpose: Ensure the preflight JSON still parses there (it is pure ASCII), so Invoke-Tests reports the blocked check and exits 2.
    # Non-ASCII text integrity is asserted by InterT62 through the parsed JSON, which does not depend on the console code page.
    It 'InterT61_ReportsBlockedPreflightFromACodePage950Console' {
        $missing = Join-Path $TestDrive 'missing/Pester.psd1'
        $powerShell = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $invokeTests = Join-Path $script:RepositoryRoot 'tests/Invoke-Tests.ps1'
        $stderrPath = Join-Path $TestDrive 'invoke-tests.stderr.txt'
        if ($IsWindows) {
            # A zh-TW console code page (950) previously turned the UTF-8 preflight JSON into invalid text.
            $command = '"{0}" -NoProfile -File "{1}" -PesterManifestPath "{2}" 2>"{3}"' -f $powerShell, $invokeTests, $missing, $stderrPath
            $exitCode = (Invoke-TestCmdWithCodePage950 -Command $command).ExitCode
            $stderr = [IO.File]::ReadAllText($stderrPath)
        }
        else {
            # ProcessStartInfo.ArgumentList keeps each path as one argument even when it contains spaces.
            $start = [Diagnostics.ProcessStartInfo]::new($powerShell)
            foreach ($argument in @('-NoProfile', '-File', $invokeTests, '-PesterManifestPath', $missing)) { [void]$start.ArgumentList.Add($argument) }
            $start.UseShellExecute = $false
            $start.RedirectStandardOutput = $true
            $start.RedirectStandardError = $true
            $process = [Diagnostics.Process]::Start($start)
            try {
                $stdoutTask = $process.StandardOutput.ReadToEndAsync()
                $stderr = $process.StandardError.ReadToEnd()
                [void]$stdoutTask.GetAwaiter().GetResult()
                $process.WaitForExit()
                $exitCode = $process.ExitCode
            }
            finally { $process.Dispose() }
        }
        $exitCode | Should -Be 2
        $stderr | Should -Match 'pester-module: expected=Pester manifest version >= 6\.2\.0; actual=manifest not found: '
        $stderr | Should -Match 'remediation=.*scripts/Install-TestEnvironment\.ps1 -Component Pester'
    }

    # Scenario: The preflight runs inside a console that uses the zh-TW code page 950.
    # Purpose: Ensure the preflight never changes the shared console code page and its JSON line stays pure ASCII.
    It 'InterT62_LeavesTheConsoleCodePageUnchangedAndEmitsAsciiJson' {
        $powerShell = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $stdoutPath = Join-Path $TestDrive 'preflight.stdout.txt'
        if ($IsWindows) {
            $command = '"{0}" -NoProfile -File "{1}" -PesterManifestPath "{2}" >"{3}" 2>nul & chcp' -f $powerShell, $script:PreflightPath, (Join-Path $TestDrive 'missing/Pester.psd1'), $stdoutPath
            $after = (Invoke-TestCmdWithCodePage950 -Command $command).Output
            # chcp reports a code page only when a console is attached; CI job objects may run without one.
            if ($after -match '\d{3,5}') { $after | Should -Match '\b950\b' }
        }
        else {
            & $powerShell -NoProfile -File $script:PreflightPath -PesterManifestPath (Join-Path $TestDrive 'missing/Pester.psd1') > $stdoutPath 2>$null
        }
        $bytes = [IO.File]::ReadAllBytes($stdoutPath)
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
        $report = ([Text.Encoding]::ASCII.GetString($bytes).Trim() -split "`r?`n")[-1] | ConvertFrom-Json
        $report.result | Should -BeExactly 'BLOCKED'
        $report.checks.remediation | Should -Contain (Test-TestEnvironmentPester -ManifestPath (Join-Path $TestDrive 'missing/Pester.psd1') -MinimumVersion ([version]'6.2.0')).remediation
    }

    # Scenario: The preflight is started by Windows PowerShell 5.1 without an explicit RepositoryRoot, as in the Codex sandbox.
    # Purpose: Ensure the script parses and resolves its own root under 5.1, then reports the runtime as BLOCKED instead of crashing.
    It 'InterT63_ReportsWindowsPowerShellAsBlockedWithoutCrashing' {
        if (-not $IsWindows) {
            # Windows PowerShell 5.1 exists only on Windows; on other platforms the pwsh runtime path is covered by UnitT10/UnitT11.
            $true | Should -BeTrue
            return
        }
        $windowsPowerShell = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
        $output = @(& $windowsPowerShell -NoProfile -ExecutionPolicy RemoteSigned -File $script:PreflightPath 2>$null)
        $LASTEXITCODE | Should -Be 2
        $report = $output[-1] | ConvertFrom-Json
        $runtime = @($report.checks | Where-Object id -eq 'powershell-runtime')[0]
        $runtime.status | Should -BeExactly 'blocked'
        $runtime.actual | Should -Match '^Desktop 5\.1'
        $report.environment.powerShell.edition | Should -BeExactly 'Desktop'
    }

    # Scenario: No explicit Pester manifest is given and the ToolRoot has no Pester installation (a fresh machine or CI runner).
    # Purpose: Ensure the preflight still emits a BLOCKED report with installation guidance instead of terminating without JSON.
    It 'InterT64_ReportsMissingPesterAsBlockedWhenToolRootIsEmpty' {
        $powerShell = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $emptyToolRoot = Join-Path $TestDrive 'empty-tool-root'
        $output = @(& $powerShell -NoProfile -File $script:PreflightPath -ToolRoot $emptyToolRoot 2>$null)
        $LASTEXITCODE | Should -Be 2
        $report = $output[-1] | ConvertFrom-Json
        $pester = @($report.checks | Where-Object id -eq 'pester-module')[0]
        $pester.status | Should -BeExactly 'blocked'
        $pester.remediation | Should -Match 'Install-TestEnvironment\.ps1'
        $report.environment.pester.version | Should -BeNullOrEmpty
    }

    # Scenario: The configured ToolRoot is on a drive that does not exist on this machine (for example F: on a CI runner).
    # Purpose: Ensure path handling never throws for a missing drive, so the preflight still reports BLOCKED with JSON.
    It 'InterT65_ReportsBlockedWhenTheToolRootDriveDoesNotExist' {
        $powerShell = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        if ($IsWindows) {
            $used = @([IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name.Substring(0, 1).ToUpperInvariant() })
            $letter = @([char[]]'QRSTUVWXYZ' | Where-Object { $used -notcontains [string]$_ })[0]
            $missingDriveRoot = "${letter}:\AI-Test-Env"
        }
        else {
            $missingDriveRoot = '/nonexistent-ai-test-env-root/AI-Test-Env'
        }
        $output = @(& $powerShell -NoProfile -File $script:PreflightPath -ToolRoot $missingDriveRoot 2>$null)
        $LASTEXITCODE | Should -Be 2
        $report = $output[-1] | ConvertFrom-Json
        $report.environment.toolRoot | Should -BeExactly $missingDriveRoot
        @($report.checks | Where-Object id -eq 'pester-module')[0].status | Should -BeExactly 'blocked'
    }

    # Scenario: The installer is called with a component name in a different letter case, which ValidateSet accepts.
    # Purpose: Ensure the accepted spelling installs the requested Pester package instead of falling into the PowerShell branch.
    It 'InterT71_InstallsPesterWhenTheComponentNameUsesLowerCase' {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $source = Join-Path $TestDrive 'package-source-lower'
        New-Item -ItemType Directory -Path $source | Out-Null
        [IO.File]::WriteAllText((Join-Path $source 'Pester.psd1'), "@{ ModuleVersion = '6.3.0'; RootModule = 'Pester.psm1' }`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $source 'Pester.psm1'), "# fixture`n", [Text.UTF8Encoding]::new($false))
        $package = Join-Path $TestDrive 'Pester.6.3.0.lower.nupkg'
        [IO.Compression.ZipFile]::CreateFromDirectory($source, $package)
        $sha = (Get-FileHash -LiteralPath $package -Algorithm SHA256).Hash.ToLowerInvariant()
        $toolRoot = Join-Path $TestDrive 'tools-lower'
        & $script:InstallerPath -ToolRoot $toolRoot -Component pester -OfflinePackagePath $package -ExpectedSha256 $sha
        Test-Path (Join-Path $toolRoot 'modules/Pester/6.3.0/Pester.psd1') | Should -BeTrue
        (Get-Content -Raw (Join-Path $toolRoot 'install-receipt.json') | ConvertFrom-Json).pester.version | Should -Be '6.3.0'
    }

    # Scenario: A locally supplied minimal Pester nupkg has a valid or invalid expected digest.
    # Purpose: Install atomically, record evidence, and leave no partial version on hash failure.
    It 'InterT70_InstallsAnOfflinePesterPackageAtomically' {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $source = Join-Path $TestDrive 'package-source'
        New-Item -ItemType Directory -Path $source | Out-Null
        [IO.File]::WriteAllText((Join-Path $source 'Pester.psd1'), "@{ ModuleVersion = '6.3.0'; RootModule = 'Pester.psm1' }`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $source 'Pester.psm1'), "# fixture`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $source 'Pester.nuspec'), '<package />', [Text.UTF8Encoding]::new($false))
        $package = Join-Path $TestDrive 'Pester.6.3.0.nupkg'
        [IO.Compression.ZipFile]::CreateFromDirectory($source, $package)
        $sha = (Get-FileHash -LiteralPath $package -Algorithm SHA256).Hash.ToLowerInvariant()
        $toolRoot = Join-Path $TestDrive 'tools-good'
        & $script:InstallerPath -ToolRoot $toolRoot -Component Pester -OfflinePackagePath $package -ExpectedSha256 $sha
        Test-Path (Join-Path $toolRoot 'modules/Pester/6.3.0/Pester.psd1') | Should -BeTrue
        (Get-Content -Raw (Join-Path $toolRoot 'install-receipt.json') | ConvertFrom-Json).pester.version | Should -Be '6.3.0'

        $badRoot = Join-Path $TestDrive 'tools-bad'
        { & $script:InstallerPath -ToolRoot $badRoot -Component Pester -OfflinePackagePath $package -ExpectedSha256 ('0' * 64) } |
            Should -Throw
        Test-Path (Join-Path $badRoot 'modules/Pester/6.3.0') | Should -BeFalse
    }

    # Scenario: The shared receipt already holds a luajit entry from the manual LuaJIT installer and numbers a double cannot represent exactly.
    # Purpose: Replace only the pester entry and keep every other field, including the luajit entry and the number tokens.
    It 'InterT72_KeepsTheLuaJitEntryAndOtherReceiptFieldsWhenInstallingPester' {
        $package = New-TestPesterPackage -Name 'keep'
        $toolRoot = Join-Path $TestDrive 'tools-keep'
        New-Item -ItemType Directory -Path $toolRoot | Out-Null
        $receiptPath = Join-Path $toolRoot 'install-receipt.json'
        $prior = '{"schemaVersion":1,"pester":null,"powerShell":{"version":"7.7.0"},"precision":[' + ($script:PrecisionTokens -join ',') + '],"luajit":' + $script:LuaJitEntryJson + '}'
        [IO.File]::WriteAllText($receiptPath, $prior, [Text.UTF8Encoding]::new($false))

        & $script:InstallerPath -ToolRoot $toolRoot -Component Pester -OfflinePackagePath $package.Path -ExpectedSha256 $package.Sha256 | Out-Null

        $text = [IO.File]::ReadAllText($receiptPath)
        foreach ($token in $script:PrecisionTokens) { $text | Should -Match ([regex]::Escape($token) + '(?=\s*[,\]])') }
        Assert-TestLuaJitEntryUnchanged -ReceiptPath $receiptPath
        $receipt = $text | ConvertFrom-Json -AsHashtable
        $receipt['pester']['version'] | Should -BeExactly '6.3.0'
        $receipt['powerShell']['version'] | Should -BeExactly '7.7.0'
        $receipt['schemaVersion'] | Should -Be 1
        @(Get-ChildItem -LiteralPath $toolRoot -Filter 'install-receipt.*.tmp' -Force).Count | Should -Be 0
    }

    # Scenario: The manual LuaJIT installer merges its luajit entry after this installer read the receipt and before it writes its own entry.
    # Purpose: Re-read the receipt under the shared lock so the other writer's entry is not lost, and keep the lock free during the install.
    It 'InterT73_KeepsAReceiptEntryWrittenByAnotherInstallerDuringTheInstall' {
        $package = New-TestPesterPackage -Name 'concurrent'
        $toolRoot = Join-Path $TestDrive 'tools-concurrent'
        New-Item -ItemType Directory -Path $toolRoot | Out-Null
        $receiptPath = Join-Path $toolRoot 'install-receipt.json'
        [IO.File]::WriteAllText($receiptPath, '{"schemaVersion":1,"pester":null,"powerShell":null}', [Text.UTF8Encoding]::new($false))
        $lockPath = Join-Path $toolRoot '.luajit-install.lock'
        $luaJitEntryJson = $script:LuaJitEntryJson
        $hookCalls = [Collections.Generic.List[string]]::new()
        $hook = {
            param($Path, $Name)
            $hookCalls.Add($Name)
            # The lock must be free here: the installer holds it only for the read-merge-write.
            $probe = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
            try {
                # Write the luajit entry the way the manual LuaJIT installer does while it holds the lock.
                $node = [Text.Json.Nodes.JsonNode]::Parse([IO.File]::ReadAllText($Path))
                $node['luajit'] = [Text.Json.Nodes.JsonNode]::Parse($luaJitEntryJson)
                [IO.File]::WriteAllText($Path, $node.ToJsonString(), [Text.UTF8Encoding]::new($false))
            }
            finally { $probe.Dispose() }
        }.GetNewClosure()

        & $script:InstallerPath -ToolRoot $toolRoot -Component Pester -OfflinePackagePath $package.Path -ExpectedSha256 $package.Sha256 -ReceiptWriteHookForTest $hook | Out-Null

        @($hookCalls) | Should -Be @('pester')
        Assert-TestLuaJitEntryUnchanged -ReceiptPath $receiptPath
        ([IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable)['pester']['version'] | Should -BeExactly '6.3.0'
    }

    # Scenario: Another process holds the receipt lock that the manual LuaJIT installer uses for the whole run.
    # Purpose: Wait for the bounded lock timeout, fail with a lock error, and leave the receipt bytes unchanged.
    It 'InterT74_FailsAfterTheReceiptLockTimeoutWithoutWritingTheReceipt' {
        $package = New-TestPesterPackage -Name 'locked'
        $toolRoot = Join-Path $TestDrive 'tools-locked'
        New-Item -ItemType Directory -Path $toolRoot | Out-Null
        $receiptPath = Join-Path $toolRoot 'install-receipt.json'
        [IO.File]::WriteAllText($receiptPath, '{"schemaVersion":1,"pester":null,"powerShell":null,"luajit":' + $script:LuaJitEntryJson + '}', [Text.UTF8Encoding]::new($false))
        $hash = (Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash
        $powerShell = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $lock = [IO.File]::Open((Join-Path $toolRoot '.luajit-install.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        $clock = [Diagnostics.Stopwatch]::StartNew()
        try {
            $output = @(& $powerShell -NoProfile -File $script:InstallerPath -ToolRoot $toolRoot -Component Pester -OfflinePackagePath $package.Path -ExpectedSha256 $package.Sha256 2>&1)
            $exitCode = $LASTEXITCODE
        }
        finally {
            $clock.Stop()
            $lock.Dispose()
        }

        $exitCode | Should -Not -Be 0
        ($output -join "`n") | Should -Match 'Unable to acquire the install receipt lock within 5000 milliseconds'
        $clock.ElapsedMilliseconds | Should -BeGreaterOrEqual 5000
        (Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash | Should -BeExactly $hash
        @(Get-ChildItem -LiteralPath $toolRoot -Filter 'install-receipt.*.tmp' -Force).Count | Should -Be 0
    }

    # Scenario: The shared receipt is a JSON array that holds a valid-looking object.
    # Purpose: Reject it like the manual LuaJIT installer does (its InterT12) without rewriting the receipt bytes.
    It 'InterT75_RejectsANonObjectReceiptAndPreservesItsBytes' {
        $package = New-TestPesterPackage -Name 'array'
        $toolRoot = Join-Path $TestDrive 'tools-array'
        New-Item -ItemType Directory -Path $toolRoot | Out-Null
        $receiptPath = Join-Path $toolRoot 'install-receipt.json'
        [IO.File]::WriteAllText($receiptPath, "[`n" + '{"schemaVersion":1,"pester":null,"powerShell":null}' + "`n]", [Text.UTF8Encoding]::new($false))
        $hash = (Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash

        { & $script:InstallerPath -ToolRoot $toolRoot -Component Pester -OfflinePackagePath $package.Path -ExpectedSha256 $package.Sha256 } |
            Should -Throw '*Install receipt must be a JSON object*'

        (Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash | Should -BeExactly $hash
        @(Get-ChildItem -LiteralPath $toolRoot -Filter 'install-receipt.*.tmp' -Force).Count | Should -Be 0
    }

    # Scenario: Repository-local minima are compared with the pinned central authority values.
    # Purpose: Detect drift; offline validation fixes the values sourced from setup-agent-environment.policy.json and validation-toolchain.json at authority pin 5119a93417dc976feedca18cfd2e23044a8ca2e7.
    It 'UnitT80_PinsTheOfflineCentralToolchainMinimums' {
        $config = Get-Content -Raw (Join-Path $script:RepositoryRoot 'config/test-environment.json') | ConvertFrom-Json
        $config.powerShell.minimumVersion | Should -Be '7.6.6'
        $config.pester.minimumVersion | Should -Be '6.2.0'
    }
}
