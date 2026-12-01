-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0
local mod = get_mod("example")
if not mod then return end
local text = require("scripts/utilities/ui/text")
mod:add_global_localize_strings({ planet = { en = "Planet" } })
return { button = { en = "Go " .. Localize("loc_near"), ["zh-tw"] = "前往" }, age = { en = "Week" }, extra = { en = text.localize_to_upper("orbit") .. Localize("loc_far") } }
