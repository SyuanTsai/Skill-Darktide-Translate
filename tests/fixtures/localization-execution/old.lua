-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0
local mod = get_mod("example")
if not mod then return end
mod:add_global_localize_strings({ planet = { en = "Planet", ["zh-tw"] = "星球" } })
return { button = { en = "Go " .. Localize("loc_near"), ["zh-tw"] = "前往" }, age = { en = "Day", ["zh-tw"] = "天" } }
