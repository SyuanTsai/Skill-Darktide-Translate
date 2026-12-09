-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0
-- Reduced from markers_aio 2.18.0 (Nexus 447 file 10384, SHA-256 70aecf12...aa81c85).
local loc = {}

local category_toggle_localizations = {
	category_toggle_tooltip = {
		en = "Show or hide this settings category. When disabled, its individual settings and marker features are ignored.",
		fr = "Afficher ou masquer cette catégorie de paramètres. Lorsqu'elle est désactivée, ses paramètres individuels et ses fonctionnalités de marqueur sont ignorés.",
		ru = "Показать или скрыть эту категорию настроек. При отключении её отдельные настройки и функции маркеров игнорируются.",
		["zh-tw"] = "顯示或隱藏此設定類別。停用時，其個別設定與標記功能都會被忽略。",
		["zh-cn"] = "显示或隐藏此设置类别。禁用时，其单独设置和标记功能都会被忽略。",
	},
}

for key, value in pairs(category_toggle_localizations) do
	loc[key] = value
end

local proximity_localizations = {
	tab_proximity = {
		en = "Proximity Alerts",
		fr = "Alertes de proximité",
		ru = "Оповещения о близости",
		["zh-tw"] = "鄰近警告",
		["zh-cn"] = "邻近警告",
	},
	proximity_message_destination_tooltip = {
		en = "Choose where proximity alerts appear.",
		fr = "Où afficher les alertes de proximité.",
		ru = "Где отображать оповещения о близости.",
		["zh-tw"] = "顯示鄰近警告的位置",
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
		["zh-tw"] = "刺激劑",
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
