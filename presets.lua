-- REFERENCE ONLY — this file is NOT loaded at runtime since v3.12.
-- The built-in presets are inlined in main.lua (BUILTIN_PRESETS), because
-- pluginloader.lua appends every plugin dir to package.path and Lua caches
-- require() by bare module name: aireadingassistant.koplugin also ships a
-- presets.lua and hijacked require("presets") with its 6 AI-provider records.
-- Keep this file in sync with main.lua if you ever edit the theme list.
--
-- v3.31: 8 selected presets (deleted 太阳雨·蓝/雨夜 + 文艺复兴·鎏金/烛光,
-- all ★ markers dropped) + 10 appended 赤橙黄绿青蓝紫 黑白灰 colour-family
-- sets = 18 total. fg_note/bg_note are display-only fallbacks for the
-- font-colour preview, never used by the renderer.
-- Each preset: day/night bg + fg (book text) + ul (underline hex).

local presets = {
    -- 最基础：黑白常规（第一套，也是残缺 current_theme 的回退主题）
    { key = "bw_classic", label = "黑白·常规", fg_note = "黑字", bg_note = "白底",
      day = { bg = "#FFFFFF", fg = "#000000", ul = "#000000" },
      night = { bg = "#000000", fg = "#FFFFFF", ul = "#FFFFFF" } },

    -- 太阳雨 / 文艺复兴（源自 appearance.koplugin 的自制主题，v3.31 去 ★）
    { key = "sunrain", label = "太阳雨·晴/夜", fg_note = "蓝字", bg_note = "米白底",
      day = { bg = "#FDFBF6", fg = "#334E68", ul = "#4A90C2" },
      night = { bg = "#141E2A", fg = "#D8E4F0", ul = "#7AB8E8" } },
    { key = "ren_parchment", label = "文艺复兴·羊皮纸/夜幕", fg_note = "深棕字", bg_note = "羊皮纸底",
      day = { bg = "#EFE3C8", fg = "#3B2818", ul = "#7B3A2E" },
      night = { bg = "#1C1610", fg = "#E8D8B0", ul = "#D4A858" } },

    -- 复古 / 护眼（复古是黑字，用户点名要能一眼看出来）
    { key = "sepia", label = "Sepia·复古", fg_note = "黑字", bg_note = "复古米黄底",
      day = { bg = "#F7ECD8", fg = "#2C1A0E", ul = "#8A5A2B" },
      night = { bg = "#1A0E00", fg = "#C8A070", ul = "#C8A060" } },
    { key = "parchment", label = "羊皮纸·护眼", fg_note = "黑字", bg_note = "暖黄底",
      day = { bg = "#F5E6C8", fg = "#2C1A0E", ul = "#8A5A2B" },
      night = { bg = "#1A1008", fg = "#C8A87A", ul = "#C8A060" } },
    { key = "green_tea", label = "绿茶·护眼", fg_note = "墨绿字", bg_note = "淡绿底",
      day = { bg = "#D4E8D0", fg = "#1A3320", ul = "#548235" },
      night = { bg = "#0D1A0D", fg = "#A8C8A0", ul = "#90C090" } },

    -- 蓝色系
    { key = "arctic", label = "极地蓝", fg_note = "深蓝黑字", bg_note = "冰蓝底",
      day = { bg = "#E8F0F8", fg = "#0D1B2A", ul = "#2F5597" },
      night = { bg = "#0A1628", fg = "#8BAFD4", ul = "#7AAAD4" } },
    { key = "haze_blue", label = "雾霾蓝（Excel）", fg_note = "灰蓝字", bg_note = "雾白底",
      day = { bg = "#F7F9FA", fg = "#2F4F5F", ul = "#458891" },
      night = { bg = "#12181C", fg = "#D6E2E8", ul = "#7AB8C8" } },

    -- ---------------- v3.31 往后延伸：赤橙黄绿青蓝紫 黑白灰 ----------------
    { key = "hue_red", label = "赤·朱砂", fg_note = "绛红字", bg_note = "浅绯底",
      day = { bg = "#FDF1EF", fg = "#5C1F1C", ul = "#B23A32" },
      night = { bg = "#241010", fg = "#E8B8B2", ul = "#D88078" } },
    { key = "hue_orange", label = "橙·暖橘", fg_note = "深橙棕字", bg_note = "浅杏底",
      day = { bg = "#FDF4E9", fg = "#5A3410", ul = "#D97A2B" },
      night = { bg = "#241708", fg = "#ECC79A", ul = "#E8A860" } },
    { key = "hue_yellow", label = "黄·鹅黄", fg_note = "墨黄字", bg_note = "淡黄底",
      day = { bg = "#FDFAE8", fg = "#4A400C", ul = "#C9A227" },
      night = { bg = "#201C08", fg = "#E8DCA0", ul = "#D8C060" } },
    { key = "hue_green", label = "绿·竹绿", fg_note = "深绿字", bg_note = "浅竹底",
      day = { bg = "#EDF6EC", fg = "#14361F", ul = "#4E8B5B" },
      night = { bg = "#0C1A10", fg = "#AED5B4", ul = "#88C090" } },
    { key = "hue_cyan", label = "青·青碧", fg_note = "墨青字", bg_note = "浅碧底",
      day = { bg = "#E9F7F6", fg = "#123A3A", ul = "#2E8F8A" },
      night = { bg = "#0A1C1C", fg = "#A4D6D2", ul = "#78C4C0" } },
    { key = "hue_blue", label = "蓝·靛蓝", fg_note = "深靛字", bg_note = "浅蓝底",
      day = { bg = "#EDF2FB", fg = "#152B4A", ul = "#3A6EA5" },
      night = { bg = "#0C1626", fg = "#B0C8E6", ul = "#7AAAD4" } },
    { key = "hue_purple", label = "紫·藤紫", fg_note = "深紫字", bg_note = "浅紫底",
      day = { bg = "#F4F0FA", fg = "#33204A", ul = "#7B5AA6" },
      night = { bg = "#160F22", fg = "#CCB8E4", ul = "#B090D8" } },
    { key = "hue_black", label = "黑·浓墨", fg_note = "浓墨字", bg_note = "素灰底",
      day = { bg = "#F4F4F4", fg = "#0B0B0B", ul = "#333333" },
      night = { bg = "#0B0B0B", fg = "#F2F2F2", ul = "#BFBFBF" } },
    { key = "hue_white", label = "白·素白", fg_note = "柔黑字", bg_note = "纯白底",
      day = { bg = "#FFFFFF", fg = "#1C1C1C", ul = "#7F7F7F" },
      night = { bg = "#151515", fg = "#FFFFFF", ul = "#CCCCCC" } },
    { key = "hue_grey", label = "灰·银灰", fg_note = "炭灰字", bg_note = "浅灰底",
      day = { bg = "#EDEDED", fg = "#3A3A3A", ul = "#808080" },
      night = { bg = "#1A1A1A", fg = "#DCDCDC", ul = "#A0A0A0" } },
}

return presets
