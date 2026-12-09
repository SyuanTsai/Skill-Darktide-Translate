# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Pinned game font definitions (host)' {
    BeforeAll {
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scripts 'LuaLocalizationExecution.psm1') -Force
        $script:module = Get-Module LuaLocalizationExecution
        # Same shape as the pinned 1.14.0 file, with synthetic names and values.
        $script:fontSource = @"
-- chunkname: @scripts/managers/ui/ui_fonts_definitions.lua

local FONT_TYPES = table.enum("serif", "sans_serif")
local definitions = {
`tbase_path = "content/ui/fonts/",
`tcustom_font = "custom_regular",
`tFontTypes = FONT_TYPES,
`tfonts = {
`t`tface_one = FONT_TYPES.sans_serif,
`t`tface_two_bold = FONT_TYPES.serif,
`t},
`tlocale_specific_fonts = {
`t`tja = {
`t`t`tmachine_medium = "noto_a",
`t`t`tpackage = "packages/ui/fonts/slug_ja",
`t`t`t[FONT_TYPES.sans_serif] = "noto_b",
`t`t},
`t`t["zh-tw"] = {
`t`t`t[FONT_TYPES.serif] = {
`t`t`t`t"noto_c",
`t`t`t},
`t`t},
`t},
}

return definitions
"@.Replace("`r`n", "`n") + "`n"
        function Get-TestFonts([string] $Text, [switch] $Bom) {
            $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
            if ($Bom) { $bytes = [byte[]](0xEF, 0xBB, 0xBF) + $bytes }
            & $script:module { param($b) Get-LuaExecutionFontDefinitions $b } $bytes
        }
    }

    # Scenario: Given the pinned data module shape, When the host extracts fonts, Then it yields name/type pairs in file order.
    # Purpose: FONT_TYPES = table.enum maps each type to its own name, so the pairs equal the game's `fonts` table.
    It 'UnitT7452_extracts fonts from the pinned shape' {
        (Get-TestFonts $script:fontSource -Bom) -join ',' | Should -BeExactly 'face_one,sans_serif,face_two_bold,serif'
        (Get-TestFonts $script:fontSource) -join ',' | Should -BeExactly 'face_one,sans_serif,face_two_bold,serif'
    }

    # Scenario: Given exactly one deviation from the pinned shape, When the host extracts fonts, Then it throws.
    # Purpose: a pin update with a different module shape can never yield a guessed font list.
    It 'UnitT7453_rejects shape change <Name>' -ForEach @(
        @{Name='enum gains a type'; From='table.enum("serif", "sans_serif")'; To='table.enum("serif", "sans_serif", "mono")'}
        @{Name='font value not an enum member'; From='face_one = FONT_TYPES.sans_serif'; To='face_one = "sans_serif"'}
        @{Name='font value other member'; From='face_one = FONT_TYPES.sans_serif'; To='face_one = FONT_TYPES.mono'}
        @{Name='duplicate font'; From='face_two_bold = FONT_TYPES.serif'; To='face_one = FONT_TYPES.serif'}
        @{Name='font key computed'; From='face_one = FONT_TYPES.sans_serif'; To='[name] = FONT_TYPES.sans_serif'}
        @{Name='statement after table'; From="return definitions"; To="definitions.fonts.extra = FONT_TYPES.serif`n`nreturn definitions"}
        @{Name='call inside locale table'; From='machine_medium = "noto_a",'; To='machine_medium = f(),'}
        @{Name='require added'; From='local FONT_TYPES'; To="local X = require(`"x`")`nlocal FONT_TYPES"}
        @{Name='empty fonts'; From="`t`tface_one = FONT_TYPES.sans_serif,`n`t`tface_two_bold = FONT_TYPES.serif,`n"; To=''}
        @{Name='other chunkname'; From='@scripts/managers/ui/ui_fonts_definitions.lua'; To='@scripts/other.lua'}
    ) {
        $text = $script:fontSource.Replace($From, $To)
        $text | Should -Not -BeExactly $script:fontSource
        { Get-TestFonts $text } | Should -Throw 'execution_invalid_binding'
    }

    # Scenario: Given game-source bindings with and without font definitions, When the packet is built, Then the font pairs are its final list.
    # Purpose: the driver receives only host-extracted pairs.
    It 'UnitT7454_packet carries font pairs <Name>' -ForEach @(
        @{Name='bound'; Fonts=@('face_one','sans_serif'); Expected=('2|' + [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes('face_one')) + '|' + [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes('sans_serif')))}
        @{Name='unbound'; Fonts=@(); Expected='0'}
    ) {
        $sources = [Collections.Generic.Dictionary[string,byte[]]]::new([StringComparer]::Ordinal)
        $sources.Add('', [Text.Encoding]::UTF8.GetBytes("return {}"))
        $pin = & $script:module { Get-LuaExecutionGameSourcePin }
        $bindings = & $script:module { param($p) Get-LuaExecutionGameSourceBindings $p '' } $pin
        $bindings.fontDefinitions = @($Fonts)
        $packet = & $script:module { param($s, $b) New-LuaExecutionPacket 'raw' 'A' $s $b '' @() @() } $sources $bindings
        $lines = [Text.Encoding]::ASCII.GetString($packet).TrimEnd("`n").Split("`n")
        $count = @($Fonts).Count
        ($lines[(-1 - $count)..-1] -join '|') | Should -BeExactly $Expected
    }

    # Scenario: Given the committed game-source pin, When it is read, Then the font module is pinned by hash.
    # Purpose: font names come only from the hash-verified 1.14.0 file.
    It 'UnitT7455_font module is pinned' {
        $pin = & $script:module { Get-LuaExecutionGameSourcePin }
        $pin.commit | Should -BeExactly '293af811c4b37f6dee21188801624e37d3a2cb68'
        $pin.files['scripts/managers/ui/ui_fonts_definitions.lua'] | Should -BeExactly 'd668dfd13f337e685143bee99f4fb2357e425a81a952e1438608840c7c73e14f'
    }
}
