# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Lua localization execution host checks' {
    BeforeAll {
        Import-Module "$PSScriptRoot/../skills/auto-update-darktide-mod/scripts/LuaLocalizationExecution.psm1" -Force
        . "$PSScriptRoot/LocalizationExecutionFixtureSupport.ps1"
    }
    BeforeEach { Set-LocalizationExecutionTestContext -Engine $null -Pin $null }
    AfterEach { Set-LocalizationExecutionTestContext -Engine $null -Pin $null }
    It 'UnitT743Fix11_Uses isolated host deadlines for official and empirical execution' {
        InModuleScope LuaLocalizationExecution {
            Set-LuaExecutionTestSettings -Engine $null -Pin $null
            Get-LuaExecutionProcessTimeoutMilliseconds | Should -Be 60000
            Set-LuaExecutionTestSettings -Engine $null -Pin $null -VerifyPureCalls
            Get-LuaExecutionProcessTimeoutMilliseconds | Should -Be 120000
            Set-LuaExecutionTestSettings -Engine $null -Pin $null
            Get-LuaExecutionProcessTimeoutMilliseconds | Should -Be 60000
        }
    }
    # Scenario: Given source and no receipt, when execution is requested.
    # Purpose: A PATH executable cannot supply execution evidence.
    It 'UnitT10_Requires an integrity receipt' {
        $result = Invoke-LuaLocalizationExecution -Bytes ([byte[]](65))
        $result.blockers[0].code | Should -BeExactly 'execution_unavailable'
        $result.blockers[0].stage | Should -BeExactly 'execution-proof'
    }

    # Scenario: Given changed sidecar bytes under an earlier digest, submit the binding.
    # Purpose: Reject content substitution before starting the interpreter.
    It 'UnitT50_Rejects an inconsistent sidecar digest' {
        $binding = @{ path='data/x'; bytes=[Text.Encoding]::UTF8.GetBytes('return {}'); sha256='0' * 64 }
        $engine = { throw "Invalid bindings must not reach the engine." }
        Set-LocalizationExecutionTestContext -Engine $engine
        $result = Invoke-LuaLocalizationExecution -Bytes $binding.bytes -Sideloads @($binding)
        $result.blockers[0].code | Should -BeExactly execution_invalid_binding
    }

    # Scenario: Given different results from successive process runs, request one proof.
    # Purpose: A single successful run cannot authorize a nondeterministic source.
    It 'UnitT60_Rejects disagreement between process runs' {
        InModuleScope LuaLocalizationExecution {
            Mock Get-LuaJitInstallIntegrity { @{ executable='test'; reason=''; evidence=@{} } }
            Mock Invoke-ExecutionProcess { @{ sha256=[guid]::NewGuid().ToString(); data=@{} } }
            $result = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes('return {}'))
            $result.blockers[0].code | Should -BeExactly execution_nondeterministic
            $result.blockers[0].key | Should -BeExactly raw
            $result.outputSha256 | Should -BeNullOrEmpty
        }
    }

    # Scenario: Given runs that differ in one output field, When the proof is requested, Then the blocker names that field.
    # Purpose: a nondeterminism blocker points at the differing row or call; it still blocks the proof.
    It 'UnitT61_Names the differing output <Name>' -ForEach @(
        @{Name='raw row'; Second=@{ units=[ordered]@{ a=[ordered]@{ en='A' }; b=[ordered]@{ en='C' } }; calls=@('x') }; Changed='raw'; Key='raw.units.b'}
        @{Name='audit call'; Second=@{ units=[ordered]@{ a=[ordered]@{ en='A' }; b=[ordered]@{ en='B' } }; calls=@('y') }; Changed='audit'; Key='audit.calls[0]'}
    ) {
        InModuleScope LuaLocalizationExecution -Parameters @{ Second = $Second; Changed = $Changed; Key = $Key } {
            param($Second, $Changed, $Key)
            $state = @{ raw = 0 }
            Mock Get-LuaJitInstallIntegrity { @{ executable='test'; reason=''; evidence=@{} } }
            Mock Invoke-ExecutionProcess {
                $packetMode = [Text.Encoding]::ASCII.GetString($Packet).Split("`n")[0].Trim()
                if ($packetMode -ceq 'raw') { $state.raw++ }
                $differs = ($Changed -ceq 'raw' -and $packetMode -ceq 'raw' -and $state.raw -eq 2) -or ($Changed -ceq 'audit' -and $packetMode -ceq 'audit')
                $data = if ($differs) { $Second } else { @{ units=[ordered]@{ a=[ordered]@{ en='A' }; b=[ordered]@{ en='B' } }; calls=@('x') } }
                @{ sha256 = $(if ($differs) { 'b' * 64 } else { 'a' * 64 }); data = $data }
            }
            $result = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes('return {}'))
            $result.blockers[0].code | Should -BeExactly execution_nondeterministic
            $result.blockers[0].key | Should -BeExactly $Key
        }
    }

    # Scenario: Bytecode reaches the PowerShell execution entry point.
    # Purpose: Reject it before calling the execution engine.
    It 'UnitT51_Rejects bytecode before invoking the engine' {
        $bytes = [Text.Encoding]::UTF8.GetBytes(([char]27 + 'LJ'))
        $engine = { throw 'Bytecode must not reach the engine.' }
        Set-LocalizationExecutionTestContext -Engine $engine
        $result = Invoke-LuaLocalizationExecution -Bytes $bytes
        $result.succeeded | Should -BeFalse
        $result.blockers[0].code | Should -BeExactly execution_bytecode
    }

    # Scenario: A caller attempts to replay an input absent from the recorded LuaJIT fixtures.
    # Purpose: Surface the SHA-256 mismatch and regeneration instruction instead of mapping it to an execution blocker.
    It 'UnitT70_Reports an unrecorded fixture input' {
        $null = New-LocalizationExecutionFixtureEngine -FixtureDirectory "$PSScriptRoot/fixtures/localization-execution"
        $bytes = [Text.Encoding]::UTF8.GetBytes('return {unrecorded_fixture_input={en="Absent"}}')
        { Invoke-LuaLocalizationExecution -Bytes $bytes } |
            Should -Throw '*input or packet SHA-256 changed*RegenerateFixtures*'
    }

    # Scenario: Replay is requested with a driver that differs from the recorded driver.
    # Purpose: Refuse stale LuaJIT results with a regeneration instruction before looking up the packet.
    It 'UnitT71_Reports a changed fixture driver' {
        $engine = New-LocalizationExecutionFixtureEngine -FixtureDirectory "$PSScriptRoot/fixtures/localization-execution"
        $driver = Join-Path $TestDrive 'changed-driver.lua'
        [IO.File]::WriteAllText($driver, '-- changed test driver')
        { & $engine $driver ('0' * 64) ([byte[]]::new(0)) } |
            Should -Throw '*driver SHA-256 changed*RegenerateFixtures*'
    }

    # Scenario: The pinned game dependency is checked against its declared export and write allowlists.
    # Purpose: Reject an export that the game module is not allowed to write.
    It 'UnitT12000_Rejects exports outside the game write allowlist' {
        $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
        $pin.exportGlobals = @('NotWritable')
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin } {
            { Get-LuaExecutionGameSourceBindings $Pin $null } | Should -Throw '*execution_invalid_binding*'
        }
    }

    # Scenario: A pin grants stub writes to an unknown stub or a non-identifier member.
    # Purpose: Reject malformed stub capabilities before they enter the Lua packet.
    It 'UnitT12007_Rejects malformed stub member write allowances' {
        $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
        foreach ($allowance in @('NotAStub.warning', 'Application.not-a-member')) {
            $pin.stubMemberWrites = @($allowance)
            InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin } {
                { Get-LuaExecutionGameSourceBindings $Pin $null } | Should -Throw '*execution_invalid_binding*'
            }
        }
    }

    # Scenario: A pin declares engine globals that are absent in the controlled execution environment.
    # Purpose: Accept only sorted, unique Lua identifiers disjoint from every pinned global capability.
    It 'UnitT12008_Rejects malformed absent engine global allowances' {
        $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
        foreach ($names in @(
            ,@('not-an-identifier'),
            ,@('Color'),
            ,@('fassert'),
            ,@('Application'),
            ,@('Pad2', 'Pad1'),
            ,@('Pad1', 'Pad1')
        )) {
            $pin.absentEngineGlobals = $names
            InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin } {
                { Get-LuaExecutionGameSourceBindings $Pin $null } | Should -Throw '*execution_invalid_binding*'
            }
        }
    }

    It 'UnitT12009_Rejects malformed call-time pure declarations' {
        foreach ($case in @('missing','not-array','duplicate','unknown','wrong-file','bad-hash','extra-field')) {
            $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
            switch ($case) {
                'missing' { $null = $pin.Remove('callTimePureFunctions') }
                'not-array' { $pin.callTimePureFunctions = @{} }
                'duplicate' { $pin.callTimePureFunctions += $pin.callTimePureFunctions[0] }
                'unknown' { $pin.callTimePureFunctions[0]['function'] = 'Color.anything' }
                'wrong-file' { $pin.callTimePureFunctions[0].file = 'scripts/foundation/utilities/string.lua' }
                'bad-hash' { $pin.callTimePureFunctions[0].sha256 = 'not-a-sha256' }
                'extra-field' { $pin.callTimePureFunctions[0]['unexpected'] = $true }
            }
            InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin; Case = $case } {
                { Get-LuaExecutionGameSourceBindings $Pin $null } | Should -Throw '*execution_invalid_binding*' -Because $Case
            }
        }
    }

    It 'UnitT12010_Disables all pure declarations when one pinned hash differs' {
        $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
        $pin.callTimePureFunctions[1].sha256 = '0' * 64
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin } {
            $bindings = Get-LuaExecutionGameSourceBindings $Pin $null
            @($bindings.pureFunctions).Count | Should -Be 0
        }
    }

    # Scenario: PathSafety uses its writable-root parameter set after the external root is prepared.
    # Purpose: Observe every such call in the nested module and require a pre-existing cache entry.
    It 'UnitT743Fix21b_PathSafety root comparisons always hit the read-only warmed cache' {
        $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
        $targetRootForFilter = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $controlRootForFilter = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $targetRootForFilter, $controlRootForFilter
        Copy-Item -Path (Join-Path $PSScriptRoot 'fixtures/game-source/*') -Destination $targetRootForFilter -Recurse
        $null = New-Item -ItemType File -Path (Join-Path $controlRootForFilter 'control.txt')

        $pathSafety = (Get-Module LuaLocalizationExecution).NestedModules | Where-Object Name -CEQ 'PathSafety'
        $originalComparisonCommand = & $pathSafety { Get-Command Get-PortablePathComparison -CommandType Function }
        $comparisonCache = & $pathSafety { ,$script:PortablePathComparisonByRoot }
        $comparisonCache.ContainsKey($targetRootForFilter) | Should -BeFalse
        & $pathSafety { param($ControlRoot) $null = Get-PortablePathComparison -Paths @($ControlRoot) } $controlRootForFilter

        Mock Get-PortablePathComparison -ModuleName 'LuaLocalizationExecution/PathSafety' -MockWith {
            & $originalComparisonCommand @PesterBoundParameters
        }
        Mock Get-PortablePathComparison -ModuleName 'LuaLocalizationExecution/PathSafety' -ParameterFilter {
            $PesterBoundParameters.ContainsKey('Root')
        } -MockWith {
            if (-not $comparisonCache.ContainsKey([IO.Path]::GetFullPath($PesterBoundParameters['Root']))) {
                throw "Unexpected uncached writable-root comparison: $($PesterBoundParameters['Root'])"
            }
            & $originalComparisonCommand @PesterBoundParameters
        }
        InModuleScope 'LuaLocalizationExecution/PathSafety' -Parameters @{ ControlRoot = $controlRootForFilter } {
            $null = Get-PortablePathComparison -Root $ControlRoot
        }
        Should -Invoke Get-PortablePathComparison -ModuleName 'LuaLocalizationExecution/PathSafety' -Times 1 -Exactly -ParameterFilter {
            $PesterBoundParameters.ContainsKey('Root') -and $PesterBoundParameters['Root'] -ceq $controlRootForFilter
        }

        $rootWithSeparator = $targetRootForFilter + [IO.Path]::DirectorySeparatorChar
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin; Root = $rootWithSeparator } {
            $bindings = Get-LuaExecutionGameSourceBindings $Pin $Root
            $bindings.enabled | Should -BeTrue
            @($bindings.sources).Count | Should -Be $Pin.files.Count
        }
        $comparisonCache.ContainsKey($targetRootForFilter) | Should -BeTrue
        Should -Invoke Get-PortablePathComparison -ModuleName 'LuaLocalizationExecution/PathSafety' -Times 1 -ParameterFilter {
            $PesterBoundParameters.ContainsKey('Root') -and $PesterBoundParameters['Root'] -ceq $targetRootForFilter
        }
    }

    # Scenario: An existing source root has hidden and nested entries.
    # Purpose: Binding preserves the complete tree and leaves no case-comparison probe behind.
    It 'UnitT743Fix21b_Game source binding preserves the complete root tree' {
        $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root
        Copy-Item -Path (Join-Path $PSScriptRoot 'fixtures/game-source/*') -Destination $root -Recurse
        $hiddenPath = Join-Path $root '.hidden-observer'
        [IO.File]::WriteAllText($hiddenPath, 'synthetic hidden entry')
        if ($IsWindows) { [IO.File]::SetAttributes($hiddenPath, [IO.FileAttributes]::Hidden) }
        $before = @(Get-ChildItem -LiteralPath $root -Force -Recurse | Sort-Object FullName -CaseSensitive | ForEach-Object {
            [pscustomobject]@{
                path = [IO.Path]::GetRelativePath($root, $_.FullName)
                attributes = [int]$_.Attributes
                length = if ($_.PSIsContainer) { $null } else { $_.Length }
            }
        })
        @($before | Where-Object { [IO.Path]::GetFileName($_.path) -like '.casecheck-*' }).Count | Should -Be 0
        @($before | Where-Object path -CEQ '.hidden-observer').Count | Should -Be 1
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin; Root = $root } {
            $bindings = Get-LuaExecutionGameSourceBindings $Pin $Root
            $bindings.enabled | Should -BeTrue
            @($bindings.sources).Count | Should -Be $Pin.files.Count
        }
        $after = @(Get-ChildItem -LiteralPath $root -Force -Recurse | Sort-Object FullName -CaseSensitive | ForEach-Object {
            [pscustomobject]@{
                path = [IO.Path]::GetRelativePath($root, $_.FullName)
                attributes = [int]$_.Attributes
                length = if ($_.PSIsContainer) { $null } else { $_.Length }
            }
        })
        @($after | Where-Object { [IO.Path]::GetFileName($_.path) -like '.casecheck-*' }).Count | Should -Be 0
        (ConvertTo-Json -InputObject $after -Compress) | Should -BeExactly (ConvertTo-Json -InputObject $before -Compress)
    }

    # Scenario: The current user cannot create a file at the source root.
    # Purpose: Binding succeeds while keeping the external checkout read-only.
    It 'UnitT743Fix21b_Binds a source root that denies file creation' {
        $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root
        Copy-Item -Path (Join-Path $PSScriptRoot 'fixtures/game-source/*') -Destination $root -Recurse
        $originalAcl = $null
        try {
            $uid0Exempt = $false
            if ($IsWindows) {
                $originalAcl = Get-Acl -LiteralPath $root -ErrorAction Stop
                $restrictedAcl = Get-Acl -LiteralPath $root -ErrorAction Stop
                $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
                $denyRights = [Security.AccessControl.FileSystemRights]::CreateFiles -bor [Security.AccessControl.FileSystemRights]::AppendData -bor [Security.AccessControl.FileSystemRights]::CreateDirectories
                $denyCreate = [Security.AccessControl.FileSystemAccessRule]::new(
                    $sid, $denyRights,
                    [Security.AccessControl.InheritanceFlags]::None, [Security.AccessControl.PropagationFlags]::None,
                    [Security.AccessControl.AccessControlType]::Deny)
                $restrictedAcl.AddAccessRule($denyCreate)
                Set-Acl -LiteralPath $root -AclObject $restrictedAcl -ErrorAction Stop
            }
            else {
                $uid = & id -u
                if ($LASTEXITCODE -ne 0 -or $uid -notmatch '^\d+$') { throw 'id -u failed' }
                $uid0Exempt = $uid -eq '0'
                & chmod 555 $root
                if ($LASTEXITCODE -ne 0) { throw 'chmod 555 failed' }
            }

            if ($uid0Exempt) {
                Write-Information 'UnitT743Fix21b read-only root branch: uid0-exempt' -InformationAction Continue
            }
            else {
                Write-Information 'UnitT743Fix21b read-only root branch: strict' -InformationAction Continue
            }

            $creationDenied = $false
            $testPath = Join-Path $root ('.permission-check-' + [guid]::NewGuid().ToString('N'))
            try {
                $testStream = [IO.File]::Open($testPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
                $testStream.Dispose()
                [IO.File]::Delete($testPath)
            }
            catch [UnauthorizedAccessException] { $creationDenied = $true }
            if ($uid0Exempt) {
                Write-Warning 'Unix uid 0 is exempt from the file-creation denial assertion.'
            }
            else {
                $creationDenied | Should -BeTrue
            }
            InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin; Root = $root } {
                $bindings = Get-LuaExecutionGameSourceBindings $Pin $Root
                $bindings.enabled | Should -BeTrue
                @($bindings.sources).Count | Should -Be $Pin.files.Count
            }
            @((Get-ChildItem -LiteralPath $root -Force -Recurse) | Where-Object Name -Like '.casecheck-*').Count | Should -Be 0
        }
        finally {
            if ($IsWindows) {
                if ($null -ne $originalAcl) { Set-Acl -LiteralPath $root -AclObject $originalAcl -ErrorAction Stop }
            }
            else {
                & chmod 755 $root
                if ($LASTEXITCODE -ne 0) { throw 'chmod 755 failed' }
            }
        }
    }

    # Scenario: The root has no case-flippable entries, or the read-only comparison throws.
    # Purpose: Fail closed with the first pinned path before any writable-root fallback.
    It 'UnitT743Fix21b_Fails closed when read-only cache initialization is unavailable' {
        $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root
        $null = New-Item -ItemType File -Path (Join-Path $root '123-456')
        Mock Get-PortablePathComparison -ModuleName 'LuaLocalizationExecution/PathSafety' -ParameterFilter {
            $PesterBoundParameters.ContainsKey('Root')
        } -MockWith { throw 'Writable-root fallback is forbidden' }
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin; Root = $root } {
            { Get-LuaExecutionGameSourceBindings $Pin $Root } | Should -Throw "*execution_game_source_unavailable:$($Pin.preload[0])*"
        }
        Should -Invoke Get-PortablePathComparison -ModuleName 'LuaLocalizationExecution/PathSafety' -Times 0 -Exactly -ParameterFilter {
            $PesterBoundParameters.ContainsKey('Root')
        }

        $pin.preload = @()
        $pin.exportGlobals = @()
        $pin.exportStringExtensions = @()
        $pin.exportSources = @{}
        $pin.callTimePureFunctions = @()
        $pin.strictMissingMembers = @()
        $firstFile = [string]($pin.files.Keys | Sort-Object -CaseSensitive | Select-Object -First 1)
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin; Root = $root; FirstFile = $firstFile } {
            { Get-LuaExecutionGameSourceBindings $Pin $Root } | Should -Throw "*execution_game_source_unavailable:$FirstFile*"
        }
        Should -Invoke Get-PortablePathComparison -ModuleName 'LuaLocalizationExecution/PathSafety' -Times 0 -Exactly -ParameterFilter {
            $PesterBoundParameters.ContainsKey('Root')
        }
    }

    # Scenario: The read-only comparison fails for a reason other than an empty root.
    # Purpose: Map any exception to the existing unavailable error without a writable-root fallback.
    It 'UnitT743Fix21b_Maps comparison exceptions to the first preload' {
        $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root
        $null = New-Item -ItemType File -Path (Join-Path $root 'entry.txt')
        Mock Get-PortablePathComparison -ModuleName LuaLocalizationExecution -MockWith { throw [InvalidOperationException]::new('synthetic comparison failure') }
        Mock Get-PortablePathComparison -ModuleName 'LuaLocalizationExecution/PathSafety' -ParameterFilter {
            $PesterBoundParameters.ContainsKey('Root')
        } -MockWith { throw 'Writable-root fallback is forbidden' }
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin; Root = $root } {
            { Get-LuaExecutionGameSourceBindings $Pin $Root } | Should -Throw "*execution_game_source_unavailable:$($Pin.preload[0])*"
        }
        Should -Invoke Get-PortablePathComparison -ModuleName LuaLocalizationExecution -Times 1 -Exactly
        Should -Invoke Get-PortablePathComparison -ModuleName 'LuaLocalizationExecution/PathSafety' -Times 0 -Exactly -ParameterFilter {
            $PesterBoundParameters.ContainsKey('Root')
        }
    }

    # Scenario: A CRLF checkout matches the LF pinned digest after normalization.
    # Purpose: Pass the verified normalized buffer to Lua, not the original checkout bytes.
    It 'UnitT12001_Loads the exact CRLF-normalized buffer that passed SHA-256' {
        $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root
        Copy-Item -Path (Join-Path $PSScriptRoot 'fixtures/game-source/*') -Destination $root -Recurse
        $relative = [string]$pin.preload[0]
        $path = Join-Path $root ($relative.Replace('/', [IO.Path]::DirectorySeparatorChar))
        $expected = [IO.File]::ReadAllBytes($path)
        $text = [Text.UTF8Encoding]::new($false, $true).GetString($expected)
        [IO.File]::WriteAllBytes($path, [Text.Encoding]::UTF8.GetBytes($text.Replace("`n", "`r`n")))
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin; Root = $root; Expected = $expected } {
            $bindings = Get-LuaExecutionGameSourceBindings $Pin $Root
            $loaded = @($bindings.sources | Where-Object path -CEQ $Pin.preload[0])[0].bytes
            [Convert]::ToHexString($loaded) | Should -BeExactly ([Convert]::ToHexString([byte[]]$Expected))
        }
    }

    # Scenario: A verified dependency file is changed or replaced after the binding read.
    # Purpose: Reject non-CRLF changes and prove the execution packet still uses the verified buffer.
    It 'UnitT12002_Rejects changed bytes and packets the verified buffer after replacement' {
        $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root
        Copy-Item -Path (Join-Path $PSScriptRoot 'fixtures/game-source/*') -Destination $root -Recurse
        $relative = [string]$pin.preload[0]
        $path = Join-Path $root ($relative.Replace('/', [IO.Path]::DirectorySeparatorChar))
        $expected = [IO.File]::ReadAllBytes($path)
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin; Root = $root; SourcePath = $path; Expected = $expected; Relative = $relative } {
            $inputBuffer = [IO.File]::ReadAllBytes($SourcePath)
            $verifiedRaw = Get-VerifiedExecutionSourceBuffer $inputBuffer $Pin.files[$Relative]
            [object]::ReferenceEquals($inputBuffer, $verifiedRaw) | Should -BeTrue
            $bindings = Get-LuaExecutionGameSourceBindings $Pin $Root
            $loaded = @($bindings.sources | Where-Object path -CEQ $Pin.preload[0])[0].bytes
            $sources = [Collections.Generic.Dictionary[string,byte[]]]::new([StringComparer]::Ordinal)
            $sources.Add('', [Text.Encoding]::UTF8.GetBytes('return {}'))
            [IO.File]::WriteAllText($SourcePath, '-- replaced after verification')
            $packet = New-LuaExecutionPacket raw '-' $sources $bindings
            $packetText = [Text.Encoding]::ASCII.GetString($packet)
            $verifiedHex = [Convert]::ToHexString([byte[]]$loaded)
            $packetText.Contains($verifiedHex) | Should -BeTrue
            $changed = [Text.Encoding]::UTF8.GetBytes('changed')
            [IO.File]::WriteAllBytes($SourcePath, $changed)
            { Get-LuaExecutionGameSourceBindings $Pin $Root } | Should -Throw "*execution_game_source_unavailable:$($Pin.preload[0])*"
        }
        $bareCrRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $bareCrRoot
        Copy-Item -Path (Join-Path $PSScriptRoot 'fixtures/game-source/*') -Destination $bareCrRoot -Recurse
        $bareCrPath = Join-Path $bareCrRoot ($relative.Replace('/', [IO.Path]::DirectorySeparatorChar))
        $withBareCr = [byte[]]::new($expected.Length + 1)
        [Array]::Copy($expected, 0, $withBareCr, 0, $expected.Length)
        $withBareCr[$withBareCr.Length - 1] = 13
        [IO.File]::WriteAllBytes($bareCrPath, $withBareCr)
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin = $pin; Root = $bareCrRoot } {
            { Get-LuaExecutionGameSourceBindings $Pin $Root } | Should -Throw "*execution_game_source_unavailable:$($Pin.preload[0])*"
        }
    }

    # Scenario: A caller attempts to supply a different pin through a production command.
    # Purpose: Keep test pin injection available only through the module's internal test harness.
    It 'UnitT12003_Removes test pin parameters from production entry points' {
        $entryPoints = @(
            "$PSScriptRoot/../skills/auto-update-darktide-mod/scripts/New-LocalizationWorkset.ps1",
            "$PSScriptRoot/../skills/auto-update-darktide-mod/scripts/Apply-LocalizationWorkset.ps1",
            "$PSScriptRoot/../skills/auto-update-darktide-mod/scripts/Test-LocalizationWorksetReceipt.ps1",
            "$PSScriptRoot/../skills/auto-update-darktide-mod/scripts/Test-ModUpdateCandidate.ps1",
            "$PSScriptRoot/../skills/auto-update-darktide-mod/scripts/mod-update.ps1"
        )
        foreach ($path in $entryPoints) {
            [IO.File]::ReadAllText($path) | Should -Not -Match 'GameSourcePinForTest'
        }
    }

    # Scenario: A required preload file is missing from the supplied game-source checkout.
    # Purpose: Fail closed with the precise pinned path before Lua starts.
    It 'UnitT12004_Rejects a missing pinned preload' {
        $pin = Get-Content -LiteralPath "$PSScriptRoot/fixtures/game-source-pin.json" -Raw | ConvertFrom-Json -AsHashtable
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root
        Copy-Item -Path (Join-Path $PSScriptRoot 'fixtures/game-source/*') -Destination $root -Recurse
        $path = [string]$pin.preload[0]
        $missing = Join-Path $root ($path.Replace('/', [IO.Path]::DirectorySeparatorChar))
        Remove-Item -LiteralPath $missing -Force
        InModuleScope LuaLocalizationExecution -Parameters @{ Pin=$pin; Root=$root; MissingPath=$path } {
            { Get-LuaExecutionGameSourceBindings $Pin $Root } |
                Should -Throw "*execution_game_source_unavailable:$MissingPath*"
        }
    }

    # Scenario: Inspect the public execution command metadata.
    # Purpose: Keep synthetic engine and pin injection out of formal execution parameters.
    It 'UnitT12005_Excludes test engine and pin injection parameters' {
        $command = Get-Command Invoke-LuaLocalizationExecution
        $command.Parameters.ContainsKey('ExecutionEngineForTest') | Should -BeFalse
        $command.Parameters.ContainsKey('GameSourcePin') | Should -BeFalse
    }

    # Scenario: Inspect the supported workset and update entry-point parameter blocks.
    # Purpose: Keep runtime pin and test-handle injection unavailable to formal callers.
    It 'UnitT12006_Excludes pin and handle parameters from formal entry points' {
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        $privateParameterPattern = '(?i)(pin|handle|executionengine|verifypure)'
        'VerifyPureCalls' | Should -Match $privateParameterPattern
        foreach ($name in @('New-LocalizationWorkset.ps1','Apply-LocalizationWorkset.ps1',
                'Test-LocalizationWorksetReceipt.ps1','Test-ModUpdateCandidate.ps1','mod-update.ps1')) {
            $tokens = $null; $errors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $scripts $name), [ref]$tokens, [ref]$errors)
            $errors.Count | Should -Be 0 -Because $name
            $parameters = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
            @($parameters | Where-Object {
                $_ -match $privateParameterPattern -and
                    -not [string]::Equals($_, 'SkillSourcePinPath', [StringComparison]::Ordinal)
            }).Count | Should -Be 0 -Because $name
        }
    }
}
