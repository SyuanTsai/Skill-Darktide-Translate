# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
param([string] $LuaJitPath, [string] $LuaJitReceiptPath)
# Runner-only entry (tests/Invoke-MarkersRuntime.ps1). Not *.Tests.ps1: it needs the receipt-bound LuaJIT.
BeforeAll {
    $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
    Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
    Import-Module (Join-Path $scripts 'LuaLocalizationExecution.psm1') -Force
    if (-not $LuaJitPath -or -not $LuaJitReceiptPath) { throw 'MarkersRuntime needs an existing receipt-bound LuaJIT; no fake runtime or skip.' }
    function Invoke-MarkersRun([string] $Body) {
        $source = "local mod = get_mod(`"markers_aio`")`n$Body`nreturn {`n`ttitle = {`n`t`ten = `"Title`",`n`t},`n}`n"
        Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
    }
    function Get-RunFailure($Run) { @($Run.blockers | ForEach-Object { "$($_.code):$($_.key)" }) -join "`n" }
}

Describe 'Markers runtime rules' -Tag 'RuntimeWorkset' {
    # Scenario: Given DMF logging calls and reads of MOD fields the localization file never wrote, When the pinned LuaJIT runs it, Then only the documented shapes succeed.
    # Purpose: DMF loads mod_localization before mod_data and mod_script, so unwritten non-DMF fields are nil; logging prints only.
    It 'RuntimeT7440_DMF load order and logging <Name>' -ForEach @(
        @{Name='OLD Markers shape'; Body='mod:info("installed, version: " .. tostring(mod.version))'; Failure=$null}
        @{Name='all logging methods'; Body='mod:echo("a") mod:warning("b %s", 1) mod:error("c") mod:debug("d", true) mod:notify("e", nil)'; Failure=$null}
        @{Name='unwritten field is nil'; Body='if mod.version ~= nil then error("x") end'; Failure=$null}
        @{Name='written field still read back'; Body='mod.version = "2" if mod.version ~= "2" then error("x") end'; Failure=$null}
        @{Name='reserved DMF method read'; Body='local v = mod.get'; Failure='execution_unsupported_call:mod:get'}
        @{Name='reserved class member read'; Body='local v = mod.new'; Failure='execution_unsupported_call:mod:new'}
        @{Name='DMF instance data read'; Body='local v = mod._data'; Failure='execution_unsupported_call:mod:_data'}
        @{Name='non-string key read'; Body='local v = mod[1]'; Failure='execution_unsupported_call:mod:1'}
        @{Name='logging wrong receiver'; Body='mod.info({}, "x")'; Failure='execution_unsupported_call:mod:info'}
        @{Name='logging non-string message'; Body='mod:info(1)'; Failure='execution_unsupported_call:mod:info'}
        @{Name='logging table argument'; Body='mod:info("%s", {})'; Failure='execution_unsupported_call:mod:info'}
        @{Name='logging symbolic message'; Body='mod:info(Localize("loc_x"))'; Failure='execution_unsupported_call:mod:info'}
        @{Name='logging symbolic argument'; Body='mod:echo("%s", Localize("loc_x"))'; Failure='execution_unsupported_call:mod:echo'}
    ) {
        $run = Invoke-MarkersRun $Body
        if ($null -eq $Failure) {
            Get-RunFailure $run | Should -BeExactly ''
            $run.succeeded | Should -BeTrue
        } else {
            $run.succeeded | Should -BeFalse
            Get-RunFailure $run | Should -BeExactly $Failure
        }
    }
}
