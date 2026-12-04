-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0
local localizations = { title = { en = "VFX Swapper", ["zh-tw"] = "特效切換" } }
local MoodSettings = require("scripts/settings/camera/mood/mood_settings")
local mood_names_zh_tw = {
    knocked_down = "被擊倒",
    ["zealot_combat_ability_dash"] = "有信者之怒",
    inactive_mood = "停用的氛圍",
}
for mood_type, _ in pairs(MoodSettings.mood_types) do
    local label = string.gsub(mood_type, "_", " ")
    localizations["hide_mood_vfx_" .. mood_type] = {
        en = "Disable " .. label,
        ["zh-tw"] = "停用 " .. (mood_names_zh_tw[mood_type] or label),
    }
end
return localizations
