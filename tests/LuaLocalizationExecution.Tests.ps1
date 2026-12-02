# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Lua localization execution host checks' {
    BeforeAll {
        Import-Module "$PSScriptRoot/../skills/auto-update-darktide-mod/scripts/LuaLocalizationExecution.psm1" -Force
        . "$PSScriptRoot/LocalizationExecutionFixtureSupport.ps1"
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
        $result = Invoke-LuaLocalizationExecution -Bytes $binding.bytes -Sideloads @($binding) -ExecutionEngineForTest { throw "Invalid bindings must not reach the engine." }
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
            $result.outputSha256 | Should -BeNullOrEmpty
        }
    }

    # Scenario: Bytecode reaches the PowerShell execution entry point.
    # Purpose: Reject it before calling the execution engine.
    It 'UnitT51_Rejects bytecode before invoking the engine' {
        $bytes = [Text.Encoding]::UTF8.GetBytes(([char]27 + 'LJ'))
        $result = Invoke-LuaLocalizationExecution -Bytes $bytes -ExecutionEngineForTest { throw 'Bytecode must not reach the engine.' }
        $result.succeeded | Should -BeFalse
        $result.blockers[0].code | Should -BeExactly execution_bytecode
    }

    # Scenario: A caller attempts to replay an input absent from the recorded LuaJIT fixtures.
    # Purpose: Surface the SHA-256 mismatch and regeneration instruction instead of mapping it to an execution blocker.
    It 'UnitT70_Reports an unrecorded fixture input' {
        $engine = New-LocalizationExecutionFixtureEngine -FixtureDirectory "$PSScriptRoot/fixtures/localization-execution"
        $bytes = [Text.Encoding]::UTF8.GetBytes('return {unrecorded_fixture_input={en="Absent"}}')
        { Invoke-LuaLocalizationExecution -Bytes $bytes -ExecutionEngineForTest $engine } |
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
}
