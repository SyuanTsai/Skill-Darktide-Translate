# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
[CmdletBinding()]
param(
    [string] $OldPath,
    [string] $MergedPath,
    [string] $ExpectedLua,
    [string] $LuaJitPath,
    [string] $MoodSourcePath,
    [string] $RealModRoot,
    [string] $RealDynamicListMapPath,
    [switch] $SelfTest,
    [string] $LuaJitReceiptPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '../../skills/auto-update-darktide-mod/scripts'
Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
$module = Get-Module LuaLocalizationScanner
$check = & $module { param($path, $receiptPath) Test-LuaJitTool -LuaJitPath $path -LuaJitReceiptPath $receiptPath } $LuaJitPath $LuaJitReceiptPath
if ($check.status -cne 'pass') { throw "$($check.id): $($check.actual) $($check.remediation)" }
if ($SelfTest) {
    Write-Host "luajitIntegrity = '$($check.luajitIntegrity)'"
    if ($LuaJitReceiptPath) {
        Write-Host "Receipt SHA-256 prefix $($check.luajitReceiptSha256Prefix). Companions $($check.luajitCompanions). $($check.luajitIntegrityScope)"
    }
    $scripts = Join-Path $PSScriptRoot '../../skills/auto-update-darktide-mod/scripts'
    Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
    Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
    $module = Get-Module LuaLocalizationScanner
    function ConvertTo-RuntimeLuaString([string] $Value) {
        $escaped = [regex]::Replace($Value, '[\x00-\x1f"\\]', {
            param($match)
            '\' + ([int][char]$match.Value[0]).ToString('000', [Globalization.CultureInfo]::InvariantCulture)
        })
        '"' + $escaped + '"'
    }
    function Assert-ScannerRuntimeInventory($Document, [string] $Source, [string] $MoodSource) {
        $fields = @(foreach ($unit in $Document.units) {
            if ($unit.containerPath -cne '$' -or $unit.occurrence -ne 1) {
                throw "Runtime inventory requires a unique root unit: $($unit.unitId)"
            }
            $languages = @(foreach ($locale in @('en', 'zh-tw')) {
                $expression = if ($locale -ceq 'en') { $unit.sourceExpression } else { $unit.zhTwExpression }
                if ($null -eq $expression) { continue }
                $value = if ($expression.Contains('constantValue')) { $expression.constantValue }
                    else { ConvertFrom-LuaQuotedLiteral $expression.raw }
                '[' + (ConvertTo-RuntimeLuaString $locale) + ']=' + (ConvertTo-RuntimeLuaString $value)
            })
            '[' + (ConvertTo-RuntimeLuaString $unit.key) + ']={' + ($languages -join ',') + '}'
        })
        foreach ($item in $Document.sourceInventory['numericConcatenations']) {
            $fields += '[' + (ConvertTo-RuntimeLuaString $item.key) + ']=' + (ConvertTo-RuntimeLuaString $item.value)
        }
        & $PSCommandPath -MergedPath $Source -ExpectedLua ('{' + ($fields -join ',') + '}') -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -MoodSourcePath $MoodSource
    }
    $previousInit = $env:LUA_INIT
    $root = Join-Path ([IO.Path]::GetTempPath()) ('syp700-runtime-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $root
    $count = 0
    try {
        $env:LUA_INIT = 'error("LUA_INIT must not execute during compilation")'
        foreach ($lua in @('error("source must never execute")', 'while true do end', 'os.execute("source must never execute")')) {
            $status = & $module { param($b, $path, $receiptPath) Invoke-LuaSyntaxCompiler $b -LuaJitPath $path -LuaJitReceiptPath $receiptPath } ([Text.Encoding]::UTF8.GetBytes($lua)) $LuaJitPath $LuaJitReceiptPath
            if ($status -cne 'valid') { throw "Compile-only driver rejected valid inert source: $status" }
            $count++
        }
        $invalid = @(
            'return {, k={en="K",["zh-tw"]="TW"}}'
            'return {k={en="K",["zh-tw"]="TW"},,}'
            'return {k={en="K",["zh-tw"]="TW",,}}'
            'return {end=1,k={en="K",["zh-tw"]="TW"}}'
            'local true=1; return {k={en="K",["zh-tw"]="TW"}}'
            'return {k={en=f("K",),["zh-tw"]="TW"}}'
            'return {k={en=f("K";"x"),["zh-tw"]="TW"}}'
            'return {k={en="K",["zh-tw"]="TW",metadata=f(}}'
            'return {k={en=f(}}'
            'return {k={en=(}}'
        )
        $base = 'return {k={en="K",["zh-tw"]="TW"}}'
        foreach ($tail in @('--[[ unfinished','--[==[ unfinished ]=]','[[ unfinished','[==[ unfinished ]]',
            '"unfinished', "'unfinished", '"unfinished\', "`"bad`nline`"", '"\q"', '"\256"', '"\x0G"',
            '"\u{110000}"', '"\u{D800}"', '"\u{FFFFFFFF}"', '[==broken', '1e+', "-- line`r`n--[[ unfinished", "-- line`r--[[ unfinished")) {
            $invalid += $base + ' ' + $tail
        }
        foreach ($lua in $invalid) {
            $doc = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($lua)) -SourceId runtime -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            $proof = Get-LocalizationSourceCoverage $doc
            if ($proof.keyPathsProven -or 'syntax_invalid' -cnotin $proof.blockedReasons) { throw "Invalid Lua obtained coverage: $lua" }
            $count++
        }
        foreach ($name in @('get_mod', 'Localize')) {
            foreach ($prefix in @("local $name=false;", "local unused,$name=nil,false;", "local function f($name) return $name end;",
                "for $name=1,2 do end;", "for unused,$name in pairs({}) do end;")) {
                $lua = $prefix + 'local mod=get_mod("Example");' + $base
                $bytes = [Text.Encoding]::UTF8.GetBytes($lua)
                $status = & $module { param($b, $path, $receiptPath) Invoke-LuaSyntaxCompiler $b -LuaJitPath $path -LuaJitReceiptPath $receiptPath } $bytes $LuaJitPath $LuaJitReceiptPath
                if ($status -cne 'valid') { throw "Shadowing fixture must compile: $lua" }
                $proof = Get-LocalizationSourceCoverage (Get-LuaLocalizationDocument -Bytes $bytes -SourceId runtime -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath)
                if ($proof.keyPathsProven -or "document_prerequisite_shadowed: $name" -cnotin $proof.blockedReasons) { throw "Shadowed prerequisite obtained coverage: $lua" }
                $count++
            }
        }
        $env:LUA_INIT = $null # Runtime harness intentionally executes only trusted fixtures below.
        $valid = @(
            @{ Lua='return {a=1,k={en="K",["zh-tw"]="TW",},}'; Expected=$null }
            @{ Lua='local mod=get_mod("Example"); local Localize=Localize; return {k={en=Localize("loc_x"),["zh-tw"]="TW"}}'; Expected='{k={en="localized:loc_x",["zh-tw"]="TW"}}' }
            @{ Lua='local Localize=Localize; return {keep={en="A".."B",["zh-tw"]="TW"},loc={en=Localize("loc_x")},fmt={en=string.format("%s!","X"),["zh-tw"]=helper("TW")}}'; Expected='{keep={en="AB",["zh-tw"]="TW"},loc={en="localized:loc_x"},fmt={en="X!",["zh-tw"]="TW"}}' }
            @{ Lua='local output={}; local prefixes={"fire","blight"}; for _,prefix in ipairs(prefixes) do output[prefix.."_red"]={en="Red",["zh-tw"]="TW"} end; return output'; Expected='{fire_red={en="Red",["zh-tw"]="TW"},blight_red={en="Red",["zh-tw"]="TW"}}' }
            @{ Lua='local value="TW"; return {keep={en=f(),["zh-tw"]=helper(value)}}'; Expected='{keep={en="fixture",["zh-tw"]="TW"}}' }
        )
        foreach ($key in @(('"zh-\z' + " `t`r`n" + [char]11 + [char]12 + 'tw"'), '"zh-tw"', "[==[`r`nzh-tw]==]", "[==[`n`rzh-tw]==]", ('"zh-\z' + "`rtw`""))) {
            $valid += @{ Lua='return {k={en="K",[ ' + $key + ' ]=[==[TW]==]}} --[==[ note ]] ]=] ]==]'; Expected='{k={en="K",["zh-tw"]="TW"}}' }
        }
        foreach ($case in $valid) {
            $proof = Get-LocalizationSourceCoverage (Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($case.Lua)) -SourceId runtime -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath)
            if (-not $proof.keyPathsProven) { throw "Valid source blocked: $($proof.blockedReasons -join ';')" }
            if ($case.Expected) {
                $source = Join-Path $root 'valid.lua'
                [IO.File]::WriteAllText($source, $case.Lua)
                & $PSCommandPath -MergedPath $source -ExpectedLua $case.Expected -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            }
            $count++
        }
        $sharedStateOld = 'local t={"TW"}; return {k={["zh-tw"]=string.match(table.concat(t), ".+"),en=table.remove(t)}}'
        $oldSource = Join-Path $root 'opaque-old.lua'
        $newSource = Join-Path $root 'opaque-new.lua'
        [IO.File]::WriteAllText($oldSource, $sharedStateOld)
        $oldDocument = Get-LuaLocalizationDocument -Path $oldSource -SourceId runtime -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        $oldCoverage = Get-LocalizationSourceCoverage $oldDocument
        if (-not $oldCoverage.keyPathsProven) { throw "Shared-state OLD failed coverage: $($oldCoverage.blockedReasons -join ', ')" }
        $sameValues = '{k={en="TW",["zh-tw"]="TW"}}'
        & $PSCommandPath -MergedPath $oldSource -ExpectedLua $sameValues -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        foreach ($case in @(
            @{ Name='identical source'; Lua=$sharedStateOld; Expected=$sameValues; Blocked=$false }
            @{
                Name='identical call order with comments'
                Lua='local t = {"TW"}; return {k={["zh-tw"]=string.match( --[[ read first ]] table.concat(t), ".+"),en=table.remove ( t )}}'
                Expected=$sameValues; Blocked=$false
            }
            @{
                Name='table.remove before string.match'
                Lua='local t={"TW"}; return {k={en=table.remove(t),["zh-tw"]=string.match(table.concat(t), ".+")}}'
                Expected='{k={en="TW"}}'; Blocked=$true
            }
        )) {
            [IO.File]::WriteAllText($newSource, $case.Lua)
            & $PSCommandPath -MergedPath $newSource -ExpectedLua $case.Expected -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            $newDocument = Get-LuaLocalizationDocument -Path $newSource -SourceId runtime -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            $proof = Get-LocalizationSourceCoverage $newDocument $null $oldDocument
            if ($case.Blocked) {
                if ($proof.keyPathsProven -or $proof.blockedReasons.Count -ne 1 -or
                    $proof.blockedReasons[0] -cne 'opaque_call_sequence_changed') { throw "Unexpected coverage verdict: $($case.Name)" }
                Write-Output 'verified shared-state reorder: en=TW, zh-tw=nil, coverage BLOCKED'
            }
            else {
                if (-not $proof.keyPathsProven) { throw "Equivalent sequence blocked: $($case.Name)" }
                Write-Output "verified $($case.Name): en=TW, zh-tw=TW, coverage passed"
            }
            $count++
        }
        foreach ($case in @(
            @{
                Name='identical calls bound to swapped language fields'
                Old='local t={"one","two"}; return {k={en=table.remove(t),["zh-tw"]=table.remove(t)}}'
                New='local t={"one","two"}; return {k={["zh-tw"]=table.remove(t),en=table.remove(t)}}'
                OldExpected='{k={en="two",["zh-tw"]="one"}}'; NewExpected='{k={en="one",["zh-tw"]="two"}}'
                Reason='opaque_call_sequence_changed'
            }
            @{
                Name='rawset moved across literal format'
                Old='return {k={en=type(rawset(string,"format",tostring)),["zh-tw"]=string.format("%s!","E")}}'
                New='return {k={["zh-tw"]=string.format("%s!","E"),en=type(rawset(string,"format",tostring))}}'
                OldExpected='{k={en="table",["zh-tw"]="%s!"}}'; NewExpected='{k={en="table",["zh-tw"]="E!"}}'
                Reason='opaque_call_sequence_changed'
            }
            @{
                Name='concatenation operand passed to a metamethod'
                Old='local t={"A","B"}; local mt={}; return {a={en=setmetatable(t, rawset(mt,"__concat",rawget(table,"remove"))) .. "1", ["zh-tw"]="T"}, k={en="E",["zh-tw"]=table.concat(t)}}'
                New='local t={"A","B"}; local mt={}; return {a={en=setmetatable(t, rawset(mt,"__concat",rawget(table,"remove"))) .. "2", ["zh-tw"]="T"}, k={en="E",["zh-tw"]=table.concat(t)}}'
                OldExpected='{a={en="A",["zh-tw"]="T"},k={en="E",["zh-tw"]="B"}}'
                NewExpected='{a={en="B",["zh-tw"]="T"},k={en="E",["zh-tw"]="A"}}'
                Reason='opaque_call_sequence_changed'
            }
            @{
                Name='inserted mutating key before literal format'
                Old='return {k={en="E",["zh-tw"]=string.format("%s!","T")}}'
                New='return {mutation={en=type(rawset(string,"format",tostring))},k={en="E",["zh-tw"]=string.format("%s!","T")}}'
                OldExpected='{k={en="E",["zh-tw"]="T!"}}'; NewExpected='{mutation={en="table"},k={en="E",["zh-tw"]="%s!"}}'
                Reason='opaque_call_sequence_changed'
            }
            @{
                Name='get_mod observes global write before its guard'
                Old='en="Y"; local mod=get_mod("guard-fixture"); if not mod then return end; return {k={en="E",["zh-tw"]="TW"}}'
                New='local mod=get_mod("guard-fixture"); en="Y"; if not mod then return end; return {k={en="E",["zh-tw"]="TW"}}'
                OldExpected='{k={en="E",["zh-tw"]="TW"}}'; NewExpected='nil'
                Reason='get_mod_prelude_changed'
            }
            @{
                Name='equivalent grouped format expressions conservatively blocked'
                Old='return {k={en=string.format("%s",("E")),["zh-tw"]=string.format("%s",("E"))}}'
                New='return {k={["zh-tw"]=string.format("%s",("E")),en=string.format("%s",("E"))}}'
                OldExpected='{k={en="E",["zh-tw"]="E"}}'; NewExpected='{k={en="E",["zh-tw"]="E"}}'
                Reason='opaque_call_sequence_changed'
            }
        )) {
            [IO.File]::WriteAllText($oldSource, $case.Old)
            [IO.File]::WriteAllText($newSource, $case.New)
            & $PSCommandPath -MergedPath $oldSource -ExpectedLua $case.OldExpected -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            & $PSCommandPath -MergedPath $newSource -ExpectedLua $case.NewExpected -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            $oldDocument = Get-LuaLocalizationDocument -Path $oldSource -SourceId runtime -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            $newDocument = Get-LuaLocalizationDocument -Path $newSource -SourceId runtime -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            if (-not (Get-LocalizationSourceCoverage $oldDocument).keyPathsProven) { throw "Fixture OLD blocked: $($case.Name)" }
            foreach ($proof in @((Get-LocalizationSourceCoverage $newDocument $null $oldDocument),
                    (Get-LocalizationSourceCoverage $oldDocument $null $newDocument))) {
                if ($proof.keyPathsProven -or $case.Reason -cnotin $proof.blockedReasons) {
                    throw "Unexpected coverage verdict for $($case.Name): $($proof.blockedReasons -join ', ')"
                }
            }
            Write-Output "verified $($case.Name) with LuaJIT: coverage BLOCKED in both directions"
            $count++
        }
        $getModOld = 'local marker=[[A{NL}B]]; local mod=get_mod("Example"); if not mod then return end; return {k={en=helper(marker),["zh-tw"]="TW"}}'.Replace('{NL}', "`n")
        $getModNew = $getModOld.Replace("`n", "`r`n").Replace('get_mod("Example");', 'get_mod([[Example]])')
        [IO.File]::WriteAllText($oldSource, $getModOld)
        [IO.File]::WriteAllText($newSource, $getModNew)
        $oldDocument = Get-LuaLocalizationDocument -Path $oldSource -SourceId runtime -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        $newDocument = Get-LuaLocalizationDocument -Path $newSource -SourceId runtime -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        foreach ($source in @($oldSource, $newSource)) {
            & $PSCommandPath -MergedPath $source -ExpectedLua '{k={en="A\nB",["zh-tw"]="TW"}}' -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        }
        $proof = Get-LocalizationSourceCoverage $newDocument $null $oldDocument
        if (-not $proof.keyPathsProven) { throw "Equivalent get_mod prelude blocked: $($proof.blockedReasons -join ', ')" }
        Write-Output 'verified equivalent get_mod strings and optional separator with LuaJIT'
        $count++
        # Check the NBSP key with the real VM; it is valid Lua but not zh-tw.
        $nbsp = 'return {k={en="K",["zh-\z' + [char]0xA0 + 'tw"]="TW"}}'
        $source = Join-Path $root 'nbsp.lua'
        [IO.File]::WriteAllText($source, $nbsp)
        & $PSCommandPath -MergedPath $source -ExpectedLua '{k={en="K"}}' -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        $count++

        # Retain the seven-OLD/eight-output runtime acceptance with real production
        # New/Apply/Receipt calls. Only this fresh fixture repository is committed.
        . (Join-Path $PSScriptRoot '../TestSupport.ps1')
        $repo = Join-Path $root 'repository'
        $mod = Join-Path $repo 'mods/Example'
        $run = Join-Path $repo 'runs/review'
        $stage = Join-Path $run 'staging/localization-workset-input/Example'
        $null = New-Item -ItemType Directory -Path $mod, $stage, (Join-Path $run 'review-artifacts') -Force
        $fixtures = Join-Path $PSScriptRoot '../fixtures/localization-coverage'
        $fixtureList = Get-LocalizationDynamicListEvidence (Join-Path $fixtures 'mood-map.json')
        $inline = [IO.File]::ReadAllText((Join-Path $fixtures 'LoadoutMonitor.old.lua'))
        $inline = $inline -replace '(?ms)^for i = 1,4 do\r?\n.*?^end\r?\n', ''
        $inline = $inline.Replace('locale_order)', '{"en","zh-cn","zh-tw"})').Replace('common_order)', '{"en","zh-cn"})')
        $inlinePath = Join-Path $root 'inline.lua'
        [IO.File]::WriteAllText($inlinePath, $inline)
        $numericPath = Join-Path $root 'numeric.lua'
        [IO.File]::WriteAllText($numericPath, 'return {metadata=1 .. "x", k={en=("Slot " .. 0007) .. "/" .. 99999999999999,["zh-tw"]=0 .. " / " .. (2147483648 .. " 個")}}')
        $enumPath = Join-Path $root 'mood_settings.lua'
        [IO.File]::WriteAllText($enumPath, 'return { mood_types = table.enum("knocked_down", "zealot_combat_ability_dash") }')
        Copy-Item (Join-Path $fixtures 'mood-map.json') $root
        $enumList = Get-LocalizationDynamicListEvidence (Join-Path $root 'mood-map.json')
        $moodPath = Join-Path $fixtures 'vfx_swapper.localized.lua'
        foreach ($case in @(
            @{ Name='inline locale arrays'; Path=$inlinePath; List=$null; Units=4 }
            @{ Name='numeric concatenation'; Path=$numericPath; List=$null; Units=1 }
            @{ Name='literal mood table'; Path=$moodPath; List=$fixtureList; Units=3 }
            @{ Name='Darktide mood enum'; Path=$moodPath; List=$enumList; Units=3 }
        )) {
            $names = @(if ($case.List) { $case.List.rows | ForEach-Object name })
            $doc = Get-LuaLocalizationDocument -Path $case.Path -SourceId runtime -MoodNames $names -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            $proof = Get-LocalizationSourceCoverage $doc $case.List
            if (-not $proof.keyPathsProven -or $proof.unitCount -ne $case.Units) {
                throw "$($case.Name) was not fully scanned: $($proof.blockedReasons -join '; ')"
            }
            if ($case.Path -ceq $numericPath -and $doc.sourceInventory.numericConcatenations[0].value -cne '1x') {
                throw 'The scanner did not compute the numeric metadata value.'
            }
            $moodSource = if ($case.List) { $case.List.sourcePath } else { '' }
            "$($case.Name) scanner-to-LuaJIT comparison"
            Assert-ScannerRuntimeInventory $doc $case.Path $moodSource
            $count++
        }
        $unspaced = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes('return {metadata=1.."x"}')) -SourceId runtime -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        $proof = Get-LocalizationSourceCoverage $unspaced
        if ($proof.keyPathsProven -or 'syntax_invalid' -cnotin $proof.blockedReasons) { throw 'LuaJIT accepted an unspaced numeric concatenation.' }
        $count++

        $positionalPath = Join-Path $root 'unkeyed-numeric.lua'
        [IO.File]::WriteAllText($positionalPath, 'return {1 .. "x", k={en="E",["zh-tw"]="正"}}')
        & $PSCommandPath -MergedPath $positionalPath -ExpectedLua '{[1]="1x", k={en="E",["zh-tw"]="正"}}' -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        $doc = Get-LuaLocalizationDocument -Path $positionalPath -SourceId runtime -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        $proof = Get-LocalizationSourceCoverage $doc
        if ($proof.keyPathsProven -or $doc.documentBlockedReasons.Count -or
            $proof.unprovenFields.reason -cnotcontains 'unproven_source_field') {
            throw 'Lua-valid numeric concatenation in an unkeyed constructor field must block static coverage.'
        }
        $count++

        $longMoodPath = Join-Path $root 'long-mood.lua'
        $moodLua = [IO.File]::ReadAllText($moodPath) -replace '\r\n', "`n"
        foreach ($newline in @("`n", "`r", "`r`n", "`n`r")) {
            [IO.File]::WriteAllText($longMoodPath, $moodLua.Replace('"被擊倒"', "[[舊${newline}名]]"))
            $doc = Get-LuaLocalizationDocument -Path $longMoodPath -SourceId runtime -MoodNames @($fixtureList.rows.name) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            if (-not (Get-LocalizationSourceCoverage $doc $fixtureList).keyPathsProven) { throw 'Mood long string did not pass static coverage.' }
            $unit = $doc.units | Where-Object key -CEQ 'hide_mood_vfx_knocked_down'
            if (-not [string]::Equals($unit.zhTwExpression.constantValue, "停用 舊`n名")) { throw 'Scanner did not decode exactly one mood newline.' }
            Assert-ScannerRuntimeInventory $doc $longMoodPath $fixtureList.sourcePath
            $count++
        }

        if ($RealDynamicListMapPath -and -not $RealModRoot) { throw 'RealDynamicListMapPath requires RealModRoot.' }
        if ($RealModRoot) {
            $realList = Get-LocalizationWorksetDynamicList $null $RealDynamicListMapPath
            foreach ($name in @('LoadoutMonitor', 'vfx_swapper')) {
                $source = Join-Path $RealModRoot "mods/$name/scripts/mods/$name/$($name)_localization.lua"
                $list = if ($name -ceq 'vfx_swapper') { $realList }
                $names = @(if ($null -ne $list -and $list.Contains('rows')) { $list.rows | ForEach-Object name })
                $doc = Get-LuaLocalizationDocument -Path $source -SourceId $name -MoodNames $names -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
                $proof = Get-LocalizationSourceCoverage $doc $list
                if ($proof.keyPathsProven) {
                    "$name real source scanner-to-LuaJIT comparison"
                    $moodSource = if ($list) { $list.sourcePath } else { '' }
                    Assert-ScannerRuntimeInventory $doc $source $moodSource
                }
                else {
                    "$name real source BLOCKED ($($proof.unitCount) diagnostic units, $($doc.ioDofileLoaderCallCount) io_dofile calls)"
                    $proof.blockedReasons
                }
                $count++
            }
            # Exercise the complete real VFX file with the same reduced list as
            # the fixture. This is a runtime projection, without game-list provenance.
            $doc = Get-LuaLocalizationDocument -Path $source -SourceId $name -MoodNames @($fixtureList.rows.name) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            $proof = Get-LocalizationSourceCoverage $doc $fixtureList
            if (-not $proof.keyPathsProven) { throw "Real VFX source with the reduced list blocked: $($proof.blockedReasons -join '; ')" }
            'vfx_swapper real source with reduced fixture mood list'
            Assert-ScannerRuntimeInventory $doc $source $fixtureList.sourcePath
            $count++
        }
        $oldPath = Join-Path $fixtures 'LoadoutMonitor.old.lua'
        Copy-Item $oldPath (Join-Path $mod 'Example_localization.lua')
        Copy-Item (Join-Path $fixtures 'LoadoutMonitor.new.lua') (Join-Path $stage 'Example_localization.lua')
        & git -C $repo init --quiet
        & git -C $repo config user.name 'Runtime Fixture'
        & git -C $repo config user.email 'runtime@example.invalid'
        & git -C $repo config core.autocrlf false
        Add-TestTranslationRules $repo
        & git -C $repo add -- mods
        & git -C $repo commit --quiet -m fixture
        if ($LASTEXITCODE) { throw 'Cannot initialize runtime fixture.' }
        $f = @{
            RepositoryRoot=$repo; BaseOid=(& git -C $repo rev-parse HEAD).Trim()
            ModRelativePath='mods/Example'; StagingModPath=$stage; SourceId='runtime'
            OutputPath=(Join-Path $run 'review-artifacts/localization-workset.json')
        }
        $created = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -PassThru
        if ($created.status -cne 'ready') { throw "Real compiler blocked supported fixture: $($created.reason)" }
        $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        foreach ($u in $w.units | Where-Object action -CEQ 'AI_REQUIRED') {
            $u.reviewStatus = 'approved'
            $u.suggestedZhTwExpression = '"新選項"'
        }
        $w | ConvertTo-Json -Depth 40 | Set-Content $f.OutputPath -Encoding utf8
        $path = Join-Path $stage 'Example_localization.lua'
        $raw = Join-Path $root 'raw-new.lua'
        Copy-Item $path $raw
        $applied = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -PassThru
        $retry = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -PassThru
        if (-not $retry.idempotent) { throw 'Real compiler retry was not idempotent.' }
        $recreated = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -PassThru
        $receipt = & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
            -RepositoryRoot $repo -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -PassThru
        if ($receipt.result -cne 'passed') { throw 'Real compiler receipt failed.' }
        foreach ($result in @($created, $applied, $retry, $recreated, $receipt)) {
            if ($result.luajitIntegrity -cne $check.luajitIntegrity -or
                ($LuaJitReceiptPath -and $result.luajitReceiptSha256Prefix -cne $check.luajitReceiptSha256Prefix)) {
                throw 'Real compiler integrity evidence differs across workset operations.'
            }
        }
        & $PSCommandPath -OldPath $oldPath -MergedPath $path -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        $expected = '{title={en="Loadout Monitor",["zh-tw"]="配裝監控"},def_executioner={en="ES",["zh-tw"]="處"},highlight_shout={en="VoC",["zh-tw"]="吼"},new_option={en="New option",["zh-tw"]="新選項"}'
        foreach ($i in 1..4) { $expected += ',player_Feats_order_' + $i + '={en="Slot: ' + $i + '",["zh-tw"]="欄位：' + $i + '"}' }
        $expected += '}'
        & $PSCommandPath -MergedPath $path -ExpectedLua $expected -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        $count++

        $guardPath = Join-Path $root 'different-guard.lua'
        $guard = [IO.File]::ReadAllText($oldPath).Replace('~= "table"', ('~= "ta' + [char]0x00AD + 'ble"'))
        [IO.File]::WriteAllText($guardPath, $guard)
        $guardDoc = Get-LuaLocalizationDocument -Path $guardPath -SourceId runtime -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        $guardProof = Get-LocalizationSourceCoverage $guardDoc
        if ($guardProof.keyPathsProven -or -not @($guardProof.blockedUnits | Where-Object reason -CEQ 'unsupported_generated_localization_key').Count) {
            throw 'Scanner proved a different Lua helper guard.'
        }
        $guardExpected = '{title={en="Loadout Monitor",["zh-tw"]="配裝監控"}'
        foreach ($i in 1..4) { $guardExpected += ',player_Feats_order_' + $i + '={en="Slot: ' + $i + '",["zh-tw"]="欄位：' + $i + '"}' }
        & $PSCommandPath -MergedPath $guardPath -ExpectedLua ($guardExpected + '}') -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        $count++

        $moodExpected = '{title={en="VFX Swapper",["zh-tw"]="特效切換"},' +
            'hide_mood_vfx_knocked_down={en="Disable knocked down",["zh-tw"]="停用 MOOD_NAME"},' +
            'hide_mood_vfx_zealot_combat_ability_dash={en="Disable zealot combat ability dash",["zh-tw"]="停用 有信者之怒"}}'
        foreach ($case in @(
            @{
                Key = 'title'; Mood = $false
                Old = 'return { title = { en = "Title", ["zh-tw"] = "正" } }'
                New = 'return { title = { en = "Title", ["zh-\194\173tw"] = "正" } }'
                OldExpected = '{title={en="Title",["zh-tw"]="正"}}'
                NewExpected = '{title={en="Title"}}'
            }
            @{
                Key = 'hide_mood_vfx_knocked_down'; Mood = $true
                Old = $moodLua.Replace('"被擊倒"', '"\194\173舊"')
                New = $moodLua.Replace('"被擊倒"', '"舊"')
                OldExpected = $moodExpected.Replace('MOOD_NAME', '\194\173舊')
                NewExpected = $moodExpected.Replace('MOOD_NAME', '舊')
            }
        )) {
            $fixtureOld = Join-Path $mod 'Example_localization.lua'
            [IO.File]::WriteAllText($fixtureOld, $case.Old)
            [IO.File]::WriteAllText($path, $case.New)
            [IO.File]::WriteAllText($raw, $case.New)
            & git -C $repo add -- mods
            & git -C $repo commit --quiet -m 'ordinal runtime fixture'
            if ($LASTEXITCODE) { throw 'Cannot record ordinal runtime fixture OLD.' }
            $fixture = $f.Clone()
            $fixture.BaseOid = (& git -C $repo rev-parse HEAD).Trim()
            Remove-Item -LiteralPath $fixture.OutputPath
            $moodSource = if ($case.Mood) { $fixtureList.sourcePath } else { '' }
            if ($case.Mood) { $fixture.DynamicListMapPath = Join-Path $fixtures 'mood-map.json' }
            & $PSCommandPath -MergedPath $fixtureOld -ExpectedLua $case.OldExpected -MoodSourcePath $moodSource -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            & $PSCommandPath -MergedPath $raw -ExpectedLua $case.NewExpected -MoodSourcePath $moodSource -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            $created = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @fixture -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -PassThru
            if ($created.status -cne 'ready') { throw "Scanner blocked an ordinal restoration fixture: $($case.Key)" }
            $w = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $unit = $w.units | Where-Object { [string]::Equals($_.key, $case.Key) }
            if ($unit.changeType -cne 'zh_tw_only_changed' -or $unit.action -cne 'RESTORE_OLD_ZH_TW' -or
                (-not $case.Mood -and $null -ne $unit.new.zhTwExpression)) {
                throw "Scanner overlooked a Lua string difference: $($case.Key)"
            }
            $applied = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -PassThru
            $receipt = & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $fixture.OutputPath -NewPath $raw -MergedPath $path `
                -RepositoryRoot $repo -ExpectedBaseOid $fixture.BaseOid -ExpectedModRelativePath 'mods/Example' -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -PassThru
            if ($applied.editCount -ne 1 -or $receipt.result -cne 'passed') { throw "Ordinal restoration did not verify: $($case.Key)" }
            & $PSCommandPath -MergedPath $path -ExpectedLua $case.OldExpected -MoodSourcePath $moodSource -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            $count++
        }
        "passed LuaJIT standalone syntax/binding/runtime cases: $count"
    }
    finally {
        $env:LUA_INIT = $previousInit
        # root is a fresh, harness-owned directory; never remove caller paths.
        Remove-Item -LiteralPath $root -Recurse -Force
    }
    return
}
if (-not $MergedPath) { throw 'MergedPath or SelfTest is required.' }

$harness = Join-Path ([IO.Path]::GetTempPath()) ('syp700-' + [guid]::NewGuid().ToString('N') + '.lua')
try {
    $program = @'
local function load_main(path)
    local function load_mood_settings(module_name)
        assert(module_name == "scripts/settings/camera/mood/mood_settings" and arg[3] ~= "-")
        local chunk = assert(loadfile(arg[3]))
        setfenv(chunk, {table = {enum = function(...)
            local result = {}
            for _, key in ipairs({...}) do result[key] = key end
            return result
        end}})
        return chunk()
    end
    local isolated_string = {}
    for key, value in pairs(string) do isolated_string[key] = value end
    local env
    env = {pairs=pairs, ipairs=ipairs, type=type, tostring=tostring, string=isolated_string, rawset=rawset,
        setmetatable=setmetatable, rawget=rawget,
        table={concat=table.concat, remove=table.remove},
        Localize=function(key) return "localized:"..key end,
        get_mod=function(name)
            if name == "guard-fixture" and env.en ~= "Y" then return nil end
            return {}
        end, helper=function(value) return value end,
        f=function() return "fixture" end, cf=function(value) return value end,
        require=load_mood_settings}
    local chunk = assert(loadfile(path))
    setfenv(chunk, env) -- only the explicit trusted mood source is require-able
    return chunk()
end
'@
    if ($ExpectedLua) {
        $program += "`nlocal expected = " + $ExpectedLua + "`n" + @'
local actual = load_main(arg[2])
if expected == nil or actual == nil then
    assert(actual == expected, "unexpected early return")
    print("verified nil runtime return")
    return
end
local count = 0
for key, languages in pairs(expected) do
    if type(languages) == "table" then
        assert(type(actual[key]) == "table", "missing key: "..key)
        for _, locale in ipairs({"en", "zh-tw"}) do
            assert(actual[key][locale] == languages[locale], "wrong value: "..key.."/"..locale)
            assert(languages[locale] == nil or type(actual[key][locale]) == "string", "non-string: "..key)
        end
    else
        assert(actual[key] == languages, "wrong scalar value: "..key)
    end
    count = count + 1
end
for key in pairs(actual) do assert(expected[key], "unexpected key: "..key) end
print("verified exact runtime inventory: "..count.." keys")
'@
    }
    else {
        if (-not $OldPath) { throw 'OldPath or ExpectedLua is required.' }
        $program += "`n" + @'
local old, actual = load_main(arg[1]), load_main(arg[2])
local count = 0
for key, languages in pairs(old) do
    if languages["zh-tw"] then
        assert(actual[key] and actual[key]["zh-tw"] == languages["zh-tw"], "OLD zh-tw missing: "..key)
        count = count + 1
    end
end
assert(count == 7, "unexpected OLD inventory")
for i=1,4 do assert(actual["player_Feats_order_"..i]["zh-tw"] == "欄位："..i) end
print("verified "..count.." OLD zh-tw keys")
'@
    }
    $program | Set-Content -LiteralPath $harness -Encoding utf8
    & ([IO.Path]::GetFullPath($LuaJitPath)) -E $harness $(if ($OldPath) { $OldPath } else { '-' }) $MergedPath $(if ($MoodSourcePath) { $MoodSourcePath } else { '-' })
    if ($LASTEXITCODE -ne 0) { throw "LuaJIT survival check failed (exit $LASTEXITCODE)." }
}
finally { Remove-Item -LiteralPath $harness -Force -ErrorAction SilentlyContinue }
