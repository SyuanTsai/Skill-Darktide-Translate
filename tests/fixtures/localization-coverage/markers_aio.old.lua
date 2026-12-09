-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0
-- Reduced from markers_aio 2.17.2 (Nexus 447 file 10089) with Mods 887f6f6 zh-tw rows (blob ba2938bb).
local loc = {}

local proximity_localizations = {
	tab_proximity = {
		en = "Proximity Alerts",
		fr = "Alertes de proximité",
		ru = "Оповещения о близости",
		["zh-tw"] = "接近警告",
		["zh-cn"] = "邻近警告",
	},
	proximity_message_destination_tooltip = {
		en = "Where proximity alerts appear.",
		fr = "Où afficher les alertes de proximité.",
		ru = "Где отображать оповещения о близости.",
		["zh-tw"] = "接近警告的顯示位置。",
		["zh-cn"] = "显示邻近警告的位置",
	},
}

local proximity_type_names = {
	tome = {
		en = "Tome",
		fr = "Tome",
		ru = "Том",
		["zh-tw"] = "書籍",
		["zh-cn"] = "书籍",
	},
	stimm = {
		en = "Stimm",
		fr = "Stim",
		ru = "Стим",
		["zh-tw"] = "興奮劑",
		["zh-cn"] = "刺激剂",
	},
}

for key, value in pairs(proximity_localizations) do
	loc[key] = value
end

for key, value in pairs(proximity_type_names) do
	loc["proximity_" .. key] = value
	loc["proximity_type_" .. key] = value
end

return loc
