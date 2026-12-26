--[[
Theme Suite (阅读背景)  v1.5.11-bg — self-contained (Kindle 测试版)
===============================================
One tap applies a coordinated theme: book text colour + page background
colour + a single user-chosen background image + underline colour + page
margins + page mode. Saved as a named theme and applied as global defaults.

Implementation notes:
  * Text/background colour: hook ReaderStyleTweak:getCssText() and inject
    body { color / background-color } for reflowable documents.
  * Background image (B&W e-ink): crengine renders a plain white page with
    black text; ReaderView:paintTo is wrapped to invert the engine page into
    a text mask and composite it onto a cached 16-level ordered-dither BB8
    wallpaper. All blits stay on KOReader's C fast path. This keeps the
    wallpaper out of crengine's redraw and avoids page-turn ghosting.
  * Background image (colour e-ink): a colour PNG cache is handed to
    doc:setBackgroundImage() with native colour rendering.
  * Underline colour: replace the resolveLineColor upvalue of pagegrid's
    drawLines via debug.getupvalue/setupvalue; call the original resolver
    when no colour applies.
  * Night mode: wrap DeviceListener:onToggleNightMode to re-apply colours
    and background.
  * Margins: write document.configurable + ReaderTypeset.unscaled_margins
    and fire one SetPageMargins event; listen to the same event to adopt
    values set from the native menu. A block picker covers 0..400.
  * Page mode: "text" (default) or "comic"; comic mode skips the background
    image, zeroes margins at runtime and injects full-page image CSS.
  * Settings: settings/theme_suite.lua (current theme + saved themes).

Constraints:
  * `_` is the gettext function: never use it as a loop index.
  * Keep the "themesuite_" module prefix and inline built-in presets in
    BUILTIN_PRESETS; never require a bare "presets" module name.
  * Defer settings writes / widget shows / re-layouts to the next UI tick
    via UIManager:nextTick + pcall so callbacks never re-enter render stacks.
  * Only read document C APIs from safe entry points, never inside getCssText
    or menu painting.
]]

local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local ConfirmBox = require("ui/widget/confirmbox")
local SpinWidget = require("ui/widget/spinwidget")
local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local Blitbuffer = require("ffi/blitbuffer")
local Screen = require("device").screen
local lfs = require("libs/libkoreader-lfs")
local ReaderStyleTweak = require("apps/reader/modules/readerstyletweak")
local ReaderView = require("apps/reader/modules/readerview")
local DeviceListener = require("device/devicelistener")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local BUILTIN_PRESETS = {
    -- 最基础：黑白常规（第一套，也是残缺 current_theme 的回退主题）
    { key = "bw_classic", label = "黑白·常规", fg_note = "黑字", bg_note = "白底",
      day = { bg = "#FFFFFF", fg = "#000000", ul = "#000000" },
      night = { bg = "#000000", fg = "#FFFFFF", ul = "#FFFFFF" } },

    -- 文艺复兴（先前自制主题）
    { key = "ren_parchment", label = "文艺复兴·羊皮纸", fg_note = "深棕字", bg_note = "羊皮纸底",
      day = { bg = "#EFE3C8", fg = "#3B2818", ul = "#7B3A2E" },
      night = { bg = "#1C1610", fg = "#E8D8B0", ul = "#D4A858" } },

    { key = "mint", label = "薄荷绿", fg_note = "墨黑字", bg_note = "薄荷绿底",
      day = { bg = "#C0EDC6", fg = "#0B0B0B", ul = "#E53935" },
      night = { bg = "#000000", fg = "#ADADAD", ul = "#FE4D55" } },
    { key = "kraft", label = "牛皮纸", fg_note = "深褐字", bg_note = "牛皮纸底",
      day = { bg = "#DDC090", fg = "#3E3422", ul = "#834E00" },
      night = { bg = "#3C3F43", fg = "#DCDFE1", ul = "#FE4D55" } },
    { key = "bamboo", label = "竹青", fg_note = "橄榄字", bg_note = "竹青底",
      day = { bg = "#C2D8AA", fg = "#596C44", ul = "#E53935" },
      night = { bg = "#3C3F43", fg = "#88C16F", ul = "#FE4D55" } },
    { key = "lilac", label = "淡紫", fg_note = "灰紫字", bg_note = "淡紫底",
      day = { bg = "#DBB8E2", fg = "#68516C", ul = "#801314" },
      night = { bg = "#3C3F43", fg = "#F6AEAE", ul = "#90BFF5" } },
    { key = "sky", label = "浅蓝", fg_note = "蓝灰字", bg_note = "浅蓝底",
      day = { bg = "#ABCEE0", fg = "#3D4C54", ul = "#E53935" },
      night = { bg = "#3C3F43", fg = "#90BFF5", ul = "#FE4D55" } },
}
local presets = BUILTIN_PRESETS

-- Guard the plugin-local module against name collisions.
local ok_marginblocks, MarginBlocksWidget = pcall(require, "themesuite_marginblocks")
local ok_alphablocks, AlphaBlocksWidget = pcall(require, "themesuite_alphablocks")

local ThemeSuite = WidgetContainer:extend{
    name = "theme_suite",
    is_doc_only = false,
}

-- ---------------------------------------------------------------- storage --
local SUITE_FILE = DataStorage:getSettingsDir() .. "/theme_suite.lua"
local suite_settings = LuaSettings:open(SUITE_FILE)
local SAVED_THEMES_KEY = "themes"
local CURRENT_THEME_KEY = "current_theme"
local BG_IMAGE_KEY = "bg_image"          -- single chosen background image path
local BG_IMAGE_NIGHT_KEY = "bg_image_night"  -- optional separate night image
-- Wallpaper transparency, 0..100 in steps of 5 (0 = image as is, 100 = image
-- invisible). Device-level like the fixed-background switch: it is NOT part of
-- a theme snapshot, so applying a theme never changes it.
local BG_IMAGE_TRANSPARENCY_KEY = "bg_image_transparency"
-- How the wallpaper is placed on the screen (UI-layer painting only):
--   bg_fit   = "crop" (裁剪铺满，默认) | "fit" (整张可见) | "stretch" (拉伸铺满)
--   bg_align = "center" (默认) | "left" | "right" | "top" | "bottom"
-- Both are device-level as well: never saved inside a theme snapshot.
local BG_FIT_KEY = "bg_fit"
local BG_ALIGN_KEY = "bg_align"

local UI_BG_KEY = "ui_bg_enabled"

-- v1.5.4-bg only: keep the wallpaper bands of the page frozen and refresh
-- just the engine text block on page turns (text books, B&W and 彩墨屏 alike).
-- Device-level switch, never saved inside a theme snapshot. The key matches
-- the v1.32–v1.38 branch lineage; "fixed_bg_enabled" (the key used by the
-- first 1.5.3-bg build) is still read once for a seamless upgrade.
local FIXED_BG_KEY = "fixed_bg"
local FIXED_BG_LEGACY_KEY = "fixed_bg_enabled"

local COLOR_EINK_KEY = "color_eink"

-- Underline color policy (global, stored in settings/theme_suite.lua):
--   "follow_font" -> current theme's font color (fg)
--   "theme"       -> current theme's own underline preset (ul)
--   "custom"      -> a fixed hex chosen by the user
--   "off"         -> leave underline colour completely untouched
local UNDERLINE_MODE_KEY = "underline_mode"
local UNDERLINE_HEX_KEY = "underline_hex"

local TEXT_COLOR_MODE_KEY = "text_color_mode"
local TEXT_COLOR_HEX_KEY = "text_color_hex"
local BG_COLOR_MODE_KEY = "bg_color_mode"
local BG_COLOR_HEX_KEY = "bg_color_hex"

-- Page margins (unscaled units, same as KOReader's h_page_margins /
-- t_page_margin / b_page_margin). Stored globally AND inside each saved theme
-- under theme.margins = { h = .., t = .., b = .. }.
-- "theme" -> theme suite manages margins; "off" -> leave KOReader alone.
local MARGIN_MODE_KEY = "margin_mode"
local MARGIN_H_KEY = "margin_h"
local MARGIN_T_KEY = "margin_t"
local MARGIN_B_KEY = "margin_b"
local MARGIN_MIN = 0
local MARGIN_MAX = 400   -- KOReader's own UI stops at 140; engine has no cap
local MARGIN_STEP = 1
local MARGIN_HOLD_STEP = 10

local PAGE_MODE_KEY = "page_mode"
local PAGE_FIT_KEY = "page_fit"                 -- "contain" | "stretch"
local COMIC_KEEP_BG_KEY = "comic_keep_bg"
local COMIC_OVERLAP_KEY = "comic_overlap"
local PRE_COMIC_OVERLAP_KEY = "pre_comic_overlap" -- legacy native value to restore
local COMIC_SCOPE_KEY = "comic_scope"

-- Keys describing the CURRENT appearance. SAVED_THEMES_KEY is deliberately
-- NOT here: "重置为默认设置" must never delete themes the user saved.
local RESETTABLE_KEYS = {
    CURRENT_THEME_KEY, BG_IMAGE_KEY, BG_IMAGE_NIGHT_KEY, UI_BG_KEY,
    BG_IMAGE_TRANSPARENCY_KEY, BG_FIT_KEY, BG_ALIGN_KEY,
    COLOR_EINK_KEY, FIXED_BG_KEY, FIXED_BG_LEGACY_KEY,
    UNDERLINE_MODE_KEY, UNDERLINE_HEX_KEY,
    TEXT_COLOR_MODE_KEY, TEXT_COLOR_HEX_KEY,
    BG_COLOR_MODE_KEY, BG_COLOR_HEX_KEY,
    MARGIN_MODE_KEY, MARGIN_H_KEY, MARGIN_T_KEY, MARGIN_B_KEY,
    PAGE_MODE_KEY, PAGE_FIT_KEY,
    COMIC_KEEP_BG_KEY, COMIC_OVERLAP_KEY, PRE_COMIC_OVERLAP_KEY,
    COMIC_SCOPE_KEY,
}

local COLOR_PRESET_GROUPS = {
    { title = _("黑 / 白 / 灰阶（正文常用）"), colors = {
        { _("纯黑"), "#000000" }, { _("柔黑"), "#1A1A1A" },
        { _("深灰"), "#333333" }, { _("炭灰"), "#4A4A4A" },
        { _("中灰"), "#595959" }, { _("银灰"), "#808080" },
        { _("暖灰"), "#7F7F7F" }, { _("浅灰"), "#BFBFBF" },
        { _("柔灰"), "#E8E8E8" }, { _("淡灰"), "#CCCCCC" },
        { _("纯白（夜间）"), "#FFFFFF" },
    } },
    { title = _("纸色 / 护眼背景"), colors = {
        { _("羊皮纸"), "#FAF0E6" }, { _("米黄"), "#F5F5DC" },
        { _("淡杏"), "#FDF6E3" }, { _("护眼绿"), "#C7EDCC" },
        { _("浅雾蓝"), "#E6F0FA" }, { _("夜间深灰"), "#1E1E1E" },
    } },
    { title = _("棕褐 / 羊皮纸系"), colors = {
        { _("深棕"), "#3E2723" }, { _("巧克力"), "#4B3832" },
        { _("咖啡棕"), "#5D4037" }, { _("赭褐"), "#8B5A2B" },
        { _("暖褐"), "#A0522D" }, { _("复古棕"), "#704214" },
    } },
    { title = _("冷墨色系"), colors = {
        { _("墨蓝"), "#1F3864" }, { _("藏青"), "#203864" },
        { _("深蓝灰"), "#2C3E50" }, { _("墨绿"), "#2E5A3E" },
        { _("松绿"), "#375623" }, { _("靛紫"), "#4B0082" },
    } },
    { title = _("夜间浅色字"), colors = {
        { _("象牙白"), "#FFFFF0" }, { _("乳白"), "#F6F8F5" },
        { _("霜白"), "#EEF3F7" }, { _("藕白"), "#F7F0F0" },
    } },
    { title = _("蓝色系（原有预设）"), colors = {
        { _("雾霾蓝"), "#458891" }, { _("海军蓝"), "#2F5597" },
        { _("Excel 蓝"), "#4472C4" }, { _("海洋蓝"), "#0070C0" },
        { _("青蓝"), "#00B0F0" },
    } },
    { title = _("绿 / 暖 / 红紫系（原有预设）"), colors = {
        { _("护眼绿"), "#70AD47" }, { _("橄榄绿"), "#548235" },
        { _("赭黄"), "#BF9000" }, { _("橙红"), "#ED7D31" },
        { _("砖红"), "#C00000" }, { _("紫罗兰"), "#7030A0" },
    } },

    { title = _("赤 · 朱砂系"), colors = {
        { _("绯白"), "#FDECEA" }, { _("浅朱"), "#F4B8B2" },
        { _("朱砂"), "#C0392B" }, { _("绛红"), "#8E2B24" },
        { _("胭脂"), "#5C1F1C" }, { _("暗绛"), "#3B1210" },
    } },
    { title = _("橙 · 暖橘系"), colors = {
        { _("浅杏"), "#FDEBD9" }, { _("杏橙"), "#F5C08A" },
        { _("暖橘"), "#E8873A" }, { _("琥珀"), "#C26A1C" },
        { _("焦糖"), "#8A4A12" }, { _("深橙棕"), "#5A3410" },
    } },
    { title = _("黄 · 鹅黄系"), colors = {
        { _("鹅黄"), "#FDFAE8" }, { _("浅金"), "#F5E7A8" },
        { _("麦黄"), "#E3C860" }, { _("赭金"), "#B08D24" },
        { _("暗金"), "#8A6D1F" }, { _("墨黄"), "#4A400C" },
    } },
    { title = _("绿 · 竹绿系"), colors = {
        { _("浅竹"), "#EDF6EC" }, { _("新绿"), "#C9E6C6" },
        { _("竹绿"), "#5E9E68" }, { _("苔绿"), "#3F7A46" },
        { _("深松"), "#26542E" }, { _("墨绿"), "#14361F" },
    } },
    { title = _("青 · 青碧系"), colors = {
        { _("浅碧"), "#E9F7F6" }, { _("淡青"), "#A8D8D4" },
        { _("青碧"), "#2E8F8A" }, { _("深青碧"), "#1F6F6B" },
        { _("墨青"), "#123A3A" }, { _("靛青"), "#0C2E2E" },
    } },
    { title = _("蓝 · 靛蓝系"), colors = {
        { _("冰蓝"), "#EDF2FB" }, { _("浅靛"), "#AEC6E4" },
        { _("湖蓝"), "#3A6EA5" }, { _("藏蓝"), "#244A78" },
        { _("深墨蓝"), "#183252" }, { _("深靛"), "#152B4A" },
    } },
    { title = _("紫 · 藤紫系"), colors = {
        { _("浅藤"), "#F4F0FA" }, { _("淡紫"), "#CCB8E4" },
        { _("藤紫"), "#7B5AA6" }, { _("深堇"), "#5D3F85" },
        { _("暗紫"), "#3E2A5C" }, { _("墨紫"), "#33204A" },
    } },
    { title = _("黑 · 浓墨阶"), colors = {
        { _("浓墨"), "#0B0B0B" }, { _("玄黑"), "#111315" },
        { _("煤黑"), "#202426" }, { _("铁灰"), "#2B3033" },
        { _("石墨"), "#3D4247" }, { _("夜黑"), "#050608" },
    } },
    { title = _("白 · 素白阶"), colors = {
        { _("素白"), "#F7F7F7" }, { _("雪白"), "#FBFBFD" },
        { _("瓷白"), "#F2F4F3" }, { _("米瓷"), "#F7F3EA" },
        { _("月白"), "#EFF2F6" }, { _("柔白"), "#FAFAF8" },
    } },
    { title = _("灰 · 银灰阶"), colors = {
        { _("浅银"), "#EDEDED" }, { _("银灰白"), "#D9DCDC" },
        { _("中银"), "#A6AAAD" }, { _("暖灰蓝"), "#8C8C88" },
        { _("炭灰"), "#4F5356" }, { _("深灰夜"), "#26292B" },
    } },
}
-- Compatibility aliases: older code / regression scripts may still refer to
-- the two original names; both now resolve to the SAME unified board.
local TEXT_PRESET_GROUPS = COLOR_PRESET_GROUPS
local ACCENT_PRESET_GROUPS = COLOR_PRESET_GROUPS

local function savedThemes()
    local list = suite_settings:readSetting(SAVED_THEMES_KEY)
    if type(list) ~= "table" then return {} end
    return list
end

local function writeSavedThemes(list)
    suite_settings:saveSetting(SAVED_THEMES_KEY, list)
    local ok, err = pcall(suite_settings.flush, suite_settings)
    if not ok then logger.warn("theme-suite: flush saved themes failed:", err) end
end

local function normalizeHex(value)
    if type(value) ~= "string" then return nil end
    local hex = value:match("^#?(%x%x%x%x%x%x)$")
        or value:match("^#?(%x%x%x)$")
    if not hex then return nil end
    if #hex == 3 then
        hex = hex:sub(1, 1) .. hex:sub(1, 1)
            .. hex:sub(2, 2) .. hex:sub(2, 2)
            .. hex:sub(3, 3) .. hex:sub(3, 3)
    end
    return "#" .. hex:upper()
end

-- CSS colors may carry alpha. crengine's parse_color_value() accepts #RGBA
-- and #RRGGBBAA (and "transparent"), with standard CSS alpha semantics:
-- AA=FF opaque, AA=00 fully transparent. Used for background color so a
-- translucent tint can be layered over the engine-level background image.
local function normalizeCssHex(value)
    if type(value) ~= "string" then return nil end
    if value:lower():match("^transparent$") then return "transparent" end
    local hex = value:match("^#?(%x%x%x%x%x%x%x%x)$")
        or value:match("^#?(%x%x%x%x)$")
        or value:match("^#?(%x%x%x%x%x%x)$")
        or value:match("^#?(%x%x%x)$")
    if not hex then return nil end
    if #hex == 3 or #hex == 4 then
        local expanded = {}
        for i = 1, #hex do
            local c = hex:sub(i, i)
            expanded[#expanded + 1] = c .. c
        end
        hex = table.concat(expanded)
    end
    if #hex == 6 then hex = hex .. "FF" end
    return "#" .. hex:upper()
end

local function isValidTheme(t)
    if type(t) ~= "table" then return false end
    local d, n = t.day, t.night
    if type(d) ~= "table" or type(n) ~= "table" then return false end
    return type(d.bg) == "string" or type(d.fg) == "string"
        or type(n.bg) == "string" or type(n.fg) == "string"
end

local function notify(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout or 3 })
end

-- Everything that writes settings or shows a widget from inside a Button /
-- TouchMenu callback is deferred to the next UI tick and fully guarded.
-- Button:onTapSelectButton keeps using `self` after callback() returns, and
-- the menu may still be iterating the very settings.data table we would
-- otherwise mutate in place. Doing either synchronously in the callback stack
-- has repeatedly hard-crashed KOReader on the device.
local function defer(fn, tag)
    UIManager:nextTick(function()
        local ok, err = pcall(fn)
        if not ok then
            logger.warn("theme-suite: deferred " .. (tag or "task") .. " failed:", err)
        end
    end)
end

local function safeFlush(settings, tag)
    local ok, err = pcall(settings.flush, settings)
    if not ok then
        logger.warn("theme-suite: " .. (tag or "flush") .. " failed:", err)
    end
end

local function refreshMenuItem(touchmenu_instance)
    if not touchmenu_instance then return end
    local ok, err = pcall(touchmenu_instance.updateItems, touchmenu_instance)
    if not ok then
        logger.warn("theme-suite: menu refresh failed:", err)
    end
end

-- Group label is built once, outside any loop: no `_()` call inside a loop.
local GROUP_LABEL = _("%1（%2 色）")

local function paletteMenu(groups, apply, tag)
    local items = {}
    for _i, group in ipairs(groups) do
        local colors = group.colors
        items[#items + 1] = {
            text = T(GROUP_LABEL, group.title, tostring(#colors)),
            sub_item_table_func = function()
                local sub = {}
                for _j, preset in ipairs(colors) do
                    local hex = preset[2]
                    sub[#sub + 1] = {
                        text = preset[1] .. "  " .. hex,
                        callback = function()
                            defer(function() apply(hex) end, tag or "palette color")
                        end,
                    }
                end
                return sub
            end,
        }
    end
    return items
end

-- Build a fresh, serialisable copy of the saved-theme list. savedThemes()
-- returns the LIVE suite_settings.data table; never append/remove on it.
-- Self-contained (no forward reference to cloneTheme, which is declared below).
local function copySavedThemeList()
    local old = savedThemes()
    local list = {}
    for i = 1, #old do
        local t = old[i]
        if type(t) == "table" then
            local copy = {}
            for k, v in pairs(t) do
                if type(v) == "table" then
                    local inner = {}
                    for k2, v2 in pairs(v) do inner[k2] = v2 end
                    copy[k] = inner
                else
                    copy[k] = v
                end
            end
            list[#list + 1] = copy
        end
    end
    return list
end

-- -------------------------------------------------------- current theme --
local current = { day = {}, night = {} }
local bg_image = nil
local bg_image_night = nil
local bg_image_transparency = 0   -- 0..100, steps of 5; see BG_IMAGE_TRANSPARENCY_KEY
local bg_fit = "crop"            -- "crop" (默认) | "fit" | "stretch"
local bg_align = "center"         -- "center" | "left" | "right" | "top" | "bottom"
local ui_bg_enabled = true
local color_eink_enabled = false
local fixed_bg_enabled = false
local underline_mode = "follow_font"
local underline_hex = nil
local text_color_mode = "theme"
local text_color_hex = nil
local bg_color_mode = "theme"
local bg_color_hex = nil
local margin_mode = "theme"
local margin_h = nil   -- nil = not initialised yet; adopt KOReader's current value
local margin_t = nil
local margin_b = nil
local page_mode = "text"
local page_fit = "contain"
local comic_keep_bg = false   -- comic mode never tiles the wallpaper
local comic_overlap = false   -- never touch KOReader's native footer setting
local comic_scope = "all"     -- "comic" means comic, no probe can veto it

local function normalizeMargin(value)
    local n = tonumber(value)
    if not n then return nil end
    n = math.floor(n)
    if n < MARGIN_MIN then return MARGIN_MIN end
    if n > MARGIN_MAX then return MARGIN_MAX end
    return n
end

-- 背景图透明度：0 = 图原样，100 = 图完全看不见。一律落到 5 的整数倍，
-- 这样方块条、标题数字和 −/＋ 永远说的是同一个值。
local function normalizeTransparency(value)
    local n = tonumber(value)
    if not n then return nil end
    n = math.floor(n / 5 + 0.5) * 5
    if n < 0 then return 0 end
    if n > 100 then return 100 end
    return n
end

-- Themes are plain tables. `presets.lua` returns a shared table cached by
-- require(); assigning it to `current` directly and then mutating `current`
-- would permanently pollute the built-in presets for the whole session. Always
-- copy a theme before making it the active one.
local function cloneTheme(t)
    if type(t) ~= "table" then return { day = {}, night = {} } end
    local out = {}
    for k, v in pairs(t) do
        if type(v) == "table" then
            local inner = {}
            for k2, v2 in pairs(v) do inner[k2] = v2 end
            out[k] = inner
        else
            out[k] = v
        end
    end
    return out
end

local function deriveUiBgEnabled()
    return (page_mode == "text") and not color_eink_enabled
end

local function loadState()
    local saved = suite_settings:readSetting(CURRENT_THEME_KEY)
    current = isValidTheme(saved) and cloneTheme(saved) or cloneTheme(presets[1])
    bg_image = suite_settings:readSetting(BG_IMAGE_KEY)
    bg_image_night = nil
    suite_settings:saveSetting(BG_IMAGE_NIGHT_KEY, nil)
    bg_image_transparency = normalizeTransparency(
        suite_settings:readSetting(BG_IMAGE_TRANSPARENCY_KEY)) or 0
    local fit_saved = suite_settings:readSetting(BG_FIT_KEY)
    bg_fit = (fit_saved == "fit" or fit_saved == "stretch") and fit_saved or "crop"
    local align_saved = suite_settings:readSetting(BG_ALIGN_KEY)
    bg_align = (align_saved == "left" or align_saved == "right"
        or align_saved == "top" or align_saved == "bottom") and align_saved or "center"
    local mode = suite_settings:readSetting(UNDERLINE_MODE_KEY)
    underline_mode = (mode == "follow_font" or mode == "theme"
        or mode == "custom" or mode == "off") and mode or "follow_font"
    underline_hex = normalizeHex(suite_settings:readSetting(UNDERLINE_HEX_KEY))
    text_color_mode = suite_settings:readSetting(TEXT_COLOR_MODE_KEY) == "custom"
        and "custom" or "theme"
    bg_color_mode = suite_settings:readSetting(BG_COLOR_MODE_KEY) == "custom"
        and "custom" or "theme"
    text_color_hex = normalizeCssHex(suite_settings:readSetting(TEXT_COLOR_HEX_KEY))
    bg_color_hex = normalizeCssHex(suite_settings:readSetting(BG_COLOR_HEX_KEY))
    margin_mode = suite_settings:readSetting(MARGIN_MODE_KEY) == "off" and "off" or "theme"
    margin_h = normalizeMargin(suite_settings:readSetting(MARGIN_H_KEY))
    margin_t = normalizeMargin(suite_settings:readSetting(MARGIN_T_KEY))
    margin_b = normalizeMargin(suite_settings:readSetting(MARGIN_B_KEY))
    page_mode = suite_settings:readSetting(PAGE_MODE_KEY) == "comic" and "comic" or "text"
    page_fit = suite_settings:readSetting(PAGE_FIT_KEY) == "stretch" and "stretch" or "contain"
    -- Retired menu switches are pinned to their safe defaults. The internal
    -- logic still reads them, but nothing can flip them anymore.
    comic_keep_bg = false       -- comic mode never tiles the wallpaper
    comic_overlap = false       -- never touch KOReader's native footer setting
    comic_scope = "all"         -- "comic" means comic, no probe can veto it
    color_eink_enabled = suite_settings:readSetting(COLOR_EINK_KEY) == true
    local fixed_saved = suite_settings:readSetting(FIXED_BG_KEY)
    if fixed_saved == nil then
        fixed_saved = suite_settings:readSetting(FIXED_BG_LEGACY_KEY)
    end
    fixed_bg_enabled = fixed_saved == true
    ui_bg_enabled = deriveUiBgEnabled()
end
loadState()

-- Single source of truth for all three consumers (CSS hook, footnote popup,
-- underline color). A custom override replaces the theme's fg/bg for both
-- day and night scenes; the theme's ul stays untouched.
-- scene ("day"/"night") overrides Screen.night_mode; used by the theme
-- snapshot to record BOTH colour sets exactly as they really render.
local function activeColorSet(scene)
    local which = scene or (Screen.night_mode and "night" or "day")
    local set = (which == "night" and current.night or current.day) or {}
    local fg = (text_color_mode == "custom" and text_color_hex)
        or normalizeCssHex(set.fg)
    local bg = (bg_color_mode == "custom" and bg_color_hex)
        or normalizeCssHex(set.bg)
    return { fg = fg, bg = bg, ul = normalizeHex(set.ul) }
end

-- Underlines need an opaque RGB color; strip the CSS alpha byte.
local function stripAlpha(hex)
    if type(hex) ~= "string" or hex == "transparent" then return nil end
    local rgb = hex:match("^#(%x%x%x%x%x%x)")
    return rgb and ("#" .. rgb:upper()) or nil
end

-- Hex color the underline should use right now, or nil to fall back to the
-- original grayscale resolver.
local function currentUnderlineHex()
    if underline_mode == "off" then return nil end
    if underline_mode == "custom" then return underline_hex end
    local set = activeColorSet()
    if underline_mode == "theme" then return normalizeHex(set.ul) end
    return stripAlpha(set.fg) -- follow_font
end

-- ------------------------------------------------------------ page mode --
-- Decide the page mode ONCE, outside the stylesheet/render stack, and cache it.
-- Never call document C APIs from getCssText, which runs on every book switch.
function ThemeSuite:refreshEffectiveMode()
    local mode = (page_mode == "comic") and "comic" or "text"
    self._effective_mode = mode
    return mode
end

-- Pure read, no C calls. Safe to call from getCssText / paint paths.
function ThemeSuite:effectivePageMode()
    if self._effective_mode == "comic" then return "comic" end
    return "text"
end

local function comicCssText()
    if page_fit == "stretch" then
        return "html, body { margin: 0 !important; padding: 0 !important; }\n"
            .. "img, image, svg { max-width: 100% !important; width: 100% !important; height: 100% !important; }\n"
    end
    return "html, body { margin: 0 !important; padding: 0 !important; }\n"
        .. "img, image, svg { max-width: 100% !important; max-height: 100% !important; }\n"
end

function ThemeSuite:applyStatusBarOverlap(enable)
    local footer = self.ui and self.ui.view and self.ui.view.footer
    if not footer or type(footer.settings) ~= "table" then return end
    local saved = suite_settings:readSetting(PRE_COMIC_OVERLAP_KEY)
    if saved == nil then return end
    local desired = (saved == true)
    local cur = footer.settings.reclaim_height and true or false
    if cur ~= desired then
        footer.settings.reclaim_height = desired
        footer.reclaim_height = desired
        self._last_margin_signature = nil
    end
    suite_settings:saveSetting(PRE_COMIC_OVERLAP_KEY, nil)
    safeFlush(suite_settings, "suite settings")
end

function ThemeSuite:applyPageMode()
    local mode = self:effectivePageMode()
    self:applyStatusBarOverlap(mode == "comic")
    return mode
end

-- --------------------------------------------------------------- CSS hook --
local last_bg_doc = nil
local deferred_apply_pending = false

-- KOReader creates a fresh ReaderUI for every opened book and keeps the old
-- one alive briefly while switching. ThemeSuite.instance is global, so during
-- the overlap it can still point at the OLD ReaderUI whose document is about
-- to be destroyed. Calling per-document C APIs on that instance crashes the
-- whole app. Always resolve the instance belonging to THIS ReaderStyleTweak.
-- Deliberately NO fallback to ui["theme-suite"]: on a book switch that slot
-- may still hold the old ReaderUI's instance, whose document is being torn
-- down. When the instance doesn't belong to this ui, do nothing here; the new
-- ReaderUI's init() sets ThemeSuite.instance and calls onReaderReady() itself.
local function instanceFor(ui)
    local inst = ThemeSuite.instance
    if inst and inst.ui == ui then return inst end
    return nil
end

-- getCssText is called while crengine (re)generates the stylesheet. Doing
-- setPageMargins / setBackgroundImage / footer changes right there re-enters
-- the rendering pipeline. Defer to the next UI tick and guard everything.
local function scheduleDocumentApply(inst, expected_doc)
    if not inst or deferred_apply_pending then return end
    deferred_apply_pending = true
    UIManager:nextTick(function()
        deferred_apply_pending = false
        local ok, err = pcall(function()
            if not inst.ui or not inst.ui.document then return end
            if inst.ui.document ~= expected_doc then return end -- switched again
            inst:refreshEffectiveMode()   -- pure state, no C call
            inst:applyPageMode()
            inst:applyBackgroundImage()
            -- DELIBERATELY no applyMargins() here. getCssText runs on every
            -- stylesheet (re)generation / re-layout. Re-applying our global
            -- margin values there made two margin systems fight: KOReader's
            -- own menu (and its ReaderTypeset.unscaled_margins) vs. the
            -- plugin's stored values, so settings "randomly" stopped working.
            -- Margins are now applied ONLY on explicit user actions.
        end)
        if not ok then logger.warn("theme-suite: deferred doc apply failed:", err) end
    end)
end

local original_getCssText = ReaderStyleTweak.getCssText
function ReaderStyleTweak:getCssText()
    -- getCssText runs when a document's stylesheet is (re)generated, which
    -- always happens once on open. Use it to (re)apply the background image
    -- for a newly opened document (setBackgroundImage is per-document).
    local doc = self.ui and self.ui.document
    local instance = instanceFor(self.ui)
    if doc and doc ~= last_bg_doc then
        last_bg_doc = doc
        scheduleDocumentApply(instance, doc)
    end

    local original_css = original_getCssText(self) or ""
    local comic_mode = false
    if instance then
        local ok, mode = pcall(instance.effectivePageMode, instance)
        comic_mode = ok and mode == "comic"
    end
    local set = activeColorSet()
    local fg, bg = set.fg, set.bg
    if ui_bg_enabled then
        fg, bg = "#000000FF", "#FFFFFFFF"
    end
    local parts = {}
    if bg then parts[#parts + 1] = "background-color: " .. bg .. " !important;" end
    if fg then parts[#parts + 1] = "color: " .. fg .. " !important;" end
    local css = ""
    if #parts > 0 then
        css = "body {\n  " .. table.concat(parts, "\n  ") .. "\n}\n"
    end
    if comic_mode then css = comicCssText() .. css end
    if css == "" then return original_css end
    return util.trim(css .. original_css)
end

local FootnoteWidget = require("ui/widget/footnotewidget")
local original_FootnoteWidget_init = FootnoteWidget.init
function FootnoteWidget:init()
    original_FootnoteWidget_init(self)
    local set = activeColorSet()
    local fg, bg = set.fg, set.bg
    if not fg and not bg then return end
    local htmlwidget = self.htmlwidget
    if not htmlwidget then return end
    local parts = {}
    if bg then parts[#parts + 1] = "background-color: " .. bg .. " !important;" end
    if fg then parts[#parts + 1] = "color: " .. fg .. " !important;" end
    local css = "body {\n  " .. table.concat(parts, "\n  ") .. "\n}\n"
    htmlwidget.css = util.trim(css .. (htmlwidget.css or ""))
    if htmlwidget.htmlbox_widget then
        htmlwidget.htmlbox_widget:setContent(htmlwidget.html_body, htmlwidget.css,
            htmlwidget.default_font_size, htmlwidget.is_xhtml, nil,
            htmlwidget.html_resource_directory)
    end
end

-- ------------------------------------------------------ background image --
local function getPluginDir()
    return debug.getinfo(1, "S").source:sub(2):match("(.*/)")
end

local function hashString(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + string.byte(s, i)) % 2147483648 end
    return string.format("%x", h)
end

local function getCacheDir()
    local dir = getPluginDir() .. "cache/"
    if lfs.attributes(dir, "mode") ~= "directory" then pcall(function() lfs.mkdir(dir) end) end
    return dir
end

-- 1.5.7-bg 崩溃检修：缓存 PNG 一律「写临时文件 → 校验 → 原子改名」。
-- 原因：writeToFile 是同步写，但写到一半被强杀/断电/内存不足时会在 cache/
-- 里留下半截 PNG。下次启动只按「文件存在」判定缓存有效，就把这张坏图交给
-- crengine 当整页背景图；引擎解码失败得到 0×0 位图，铺图时内部除零直接
-- SIGFPE（日志里那句 Floating point exception / core dumped，没有任何 Lua
-- traceback，正是原生层炸掉的样子）。校验不过就删掉、回退原图，绝不把坏
-- 图交出去。
-- 缓存代次：旧版本是「直接写目标文件」，崩在半路/断电都会留下半截图。
-- 换代次时把 cache/ 里的 png 全删一遍，保证升级后不会读到旧坏图。
-- （常量直接写在函数里：主 chunk 的局部量已经贴着 Lua 的 200 个上限了。）

local function sweepCacheDir()
    local dir = getCacheDir()
    local marker = dir .. ".epoch"
    local stamp
    local probe = io.open(marker, "r")
    if probe then
        stamp = probe:read("*l")
        probe:close()
    end
    if stamp == "2" then return end
    local ok, iter, dir_obj = pcall(lfs.dir, dir)
    if ok and iter and dir_obj then
        local removed = 0
        for name in iter, dir_obj do
            if name ~= "." and name ~= ".."
                and (name:match("%.png$") or name:match("%.png%.tmp$")) then
                if pcall(os.remove, dir .. name) then removed = removed + 1 end
            end
        end
        logger.info("theme-suite: cleared", removed, "stale wallpaper cache file(s)")
    elseif not ok then
        return   -- 拿不到目录就不要写标记，下次启动再试
    end
    local out = io.open(marker, "w")
    if out then
        out:write("2")
        out:close()
    end
end

local function cacheFileUsable(path)
    if not path then return false end
    local size = lfs.attributes(path, "size")
    return type(size) == "number" and size >= 4096
end

local function writeCachePng(bb, cache)
    local tmp = cache .. ".tmp"
    if lfs.attributes(tmp, "mode") == "file" then pcall(os.remove, tmp) end
    bb:writeToFile(tmp, "png")
    if not cacheFileUsable(tmp) then
        pcall(os.remove, tmp)
        error("cache png write failed: " .. tostring(cache))
    end
    -- 再解一次确认尺寸对得上：坏图/半截图在这里就被拦下，不会流到引擎。
    local RenderImage = require("ui/renderimage")
    local probe = RenderImage:renderImageFile(tmp, false, nil, nil)
    if not probe then
        pcall(os.remove, tmp)
        error("cache png unreadable: " .. tostring(cache))
    end
    local pw, ph = probe:getWidth(), probe:getHeight()
    probe:free()
    if pw ~= bb:getWidth() or ph ~= bb:getHeight() then
        pcall(os.remove, tmp)
        error(string.format("cache png size mismatch %sx%s", tostring(pw), tostring(ph)))
    end
    pcall(os.remove, cache)
    if not os.rename(tmp, cache) then
        pcall(os.remove, tmp)
        error("cache png rename failed: " .. tostring(cache))
    end
    return cache
end

-- ---------------------------------------------- wallpaper fit / position --
-- 铺满方式（bg_fit）：
--   "fit"     — 适应：等比缩到整张都能看见，空出来的地方就是页底色；
--   "stretch" — 拉伸铺满：强行拉成整屏，比例会变（1.5.5-bg 及以前的行为）；
--   "crop"    — 裁剪铺满：等比放大到填满屏幕，多出来的部分按位置裁掉。
-- 位置（bg_align）：center / left / right 管横向，top / bottom 管纵向；
-- 适应时决定留白在哪边，裁剪时决定从哪边裁。
-- 留白一律不填颜色：画布先铺白，随后由主题底色叠加（和原来的合成顺序一致），
-- 所以白底主题下就是纯白，纸色主题下就是那张纸。
local function fitCanvasSize(iw, ih, w, h, fit)
    if not iw or not ih or iw <= 0 or ih <= 0 then return w, h end
    if fit == "fit" then
        local s = math.min(w / iw, h / ih)
        return math.max(1, math.floor(iw * s + 0.5)), math.max(1, math.floor(ih * s + 0.5))
    elseif fit == "crop" then
        local s = math.max(w / iw, h / ih)
        return math.max(1, math.floor(iw * s + 0.5)), math.max(1, math.floor(ih * s + 0.5))
    end
    return w, h
end

-- 多出来的空间（spare）放在哪边：first / second 是这一轴两端的对齐名。
local function alignOffset(spare, align, first, second)
    if not spare or spare <= 0 then return 0 end
    if align == first then return 0 end
    if align == second then return spare end
    return math.floor(spare / 2)
end

-- 把 src 摆到 w×h 的画布上。返回的画布由调用方 free；src 始终只读。
local function buildWallpaperCanvas(src, w, h, fit, align)
    local iw, ih = src:getWidth(), src:getHeight()
    if not iw or not ih or iw <= 0 or ih <= 0 then return nil end
    if not w or not h or w <= 0 or h <= 0 then return nil end
    local RenderImage = require("ui/renderimage")

    if fit == "crop" then
        -- 裁剪铺满：先在原图上裁出屏幕上真正会露出来的那一块，再把它缩到整屏。
        -- 旧写法是先把整张图等比放大到「刚好盖住屏幕」，遇到极端长宽比（全景
        -- 图、长截图）会放大成几千万像素 —— MuPDF 做这种缩放要整块分配内存，
        -- Kindle 上直接爆掉，缓存也就写不完整。先裁后缩，中间最多是原图 + 一屏。
        local s = math.max(w / iw, h / ih)
        local cw = math.min(iw, math.max(1, math.ceil(w / s) + 1))
        local ch = math.min(ih, math.max(1, math.ceil(h / s) + 1))
        local win, owns_win = src, false
        if cw < iw or ch < ih then
            local x0 = alignOffset(iw - cw, align, "left", "right")
            local y0 = alignOffset(ih - ch, align, "top", "bottom")
            local wbb = Blitbuffer.new(cw, ch, src:getType())
            if not wbb then return nil end
            local okwin = pcall(function() wbb:blitFrom(src, 0, 0, x0, y0, cw, ch) end)
            if not okwin then
                pcall(function() wbb:free() end)
                return nil
            end
            win, owns_win = wbb, true
        end
        local tw = math.max(w, math.ceil(cw * s))
        local th = math.max(h, math.ceil(ch * s))
        local scaled, owns_scaled = win, false
        if tw ~= cw or th ~= ch then
            -- free_orig_bb = false: `win` 可能是调用方的 src。
            scaled = RenderImage:scaleBlitBuffer(win, tw, th, false)
            owns_scaled = true
        end
        if not scaled then
            if owns_win then pcall(function() win:free() end) end
            return nil
        end
        local out = Blitbuffer.new(w, h, scaled:getType())
        local built = false
        if out then
            built = pcall(function()
                out:paintRect(0, 0, w, h, Blitbuffer.COLOR_WHITE)
                local sx = alignOffset(tw - w, align, "left", "right")
                local sy = alignOffset(th - h, align, "top", "bottom")
                out:blitFrom(scaled, 0, 0, sx, sy, w, h)
            end)
        end
        if owns_scaled and scaled ~= win then pcall(function() scaled:free() end) end
        if owns_win then pcall(function() win:free() end) end
        if not built then
            if out then pcall(function() out:free() end) end
            return nil
        end
        return out
    end

    local tw, th = fitCanvasSize(iw, ih, w, h, fit)
    if tw > w then tw = w end
    if th > h then th = h end
    local scaled, owns_scaled = src, false
    if tw ~= iw or th ~= ih then
        -- free_orig_bb = false: `src` belongs to the caller.
        scaled = RenderImage:scaleBlitBuffer(src, tw, th, false)
        owns_scaled = true
    end
    if not scaled then return nil end
    local out = Blitbuffer.new(w, h, scaled:getType())
    local built = false
    if out then
        built = pcall(function()
            out:paintRect(0, 0, w, h, Blitbuffer.COLOR_WHITE)
            local dx = alignOffset(w - tw, align, "left", "right")
            local dy = alignOffset(h - th, align, "top", "bottom")
            out:blitFrom(scaled, dx, dy, 0, 0, tw, th)
        end)
    end
    if owns_scaled and scaled ~= src then scaled:free() end
    if not built then
        if out then pcall(function() out:free() end) end
        return nil
    end
    return out
end

local function scaledBackgroundPath(source_path, force)
    if not source_path or source_path == "" then return nil end
    if lfs.attributes(source_path, "mode") ~= "file" then return nil end
    local w, h = Screen:getWidth(), Screen:getHeight()
    local fit = bg_fit or "crop"
    local align = bg_align or "center"
    -- Orientation is part of the name: a rotation gets its own cache file and
    -- is re-fitted to the new screen instead of stretching the old render.
    local cache = getCacheDir() .. string.format("%dx%d_%s_%s_%s_dither.png", w, h,
        hashString(source_path), fit, align)
    if not force and cacheFileUsable(cache) then return cache end
    local ok, result = pcall(function()
        local RenderImage = require("ui/renderimage")
        local src = RenderImage:renderImageFile(source_path, false, nil, nil)
        if not src then return nil end
        local canvas = buildWallpaperCanvas(src, w, h, fit, align)
        src:free()
        if not canvas then return nil end
        -- BBRGB32 -> BB8 via the native ordered-dither path.
        local gray = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        gray:ditherblitFrom(canvas, 0, 0, 0, 0, w, h)
        canvas:free()
        local written = writeCachePng(gray, cache)
        gray:free()
        return written
    end)
    if ok and result then return result end
    logger.warn("theme-suite: b&w wallpaper cache failed:", tostring(result))
    return source_path
end

-- 彩墨屏走引擎原生铺图（crengine 自己画，不受 UI 层影响）。引擎只会把给它的
-- 图拉到整页，所以铺满方式/位置/透明度这三样全部烘进彩色缓存：先用和黑白屏
-- 同一个 buildWallpaperCanvas 按 fit/align 合成出整屏画布，再朝白底淡出，写成
-- PNG 交给引擎——引擎拉的是一张已经裁好/摆好的整屏图，等于恒等拉伸。
-- 缓存名带上铺满方式、位置与透明度，改任何一项就是另一个文件，不会读到旧的。
local function scaledColorBackgroundPath(source_path, force)
    if not source_path or source_path == "" then return nil end
    if lfs.attributes(source_path, "mode") ~= "file" then return nil end
    local w, h = Screen:getWidth(), Screen:getHeight()
    local trans = bg_image_transparency or 0
    local fit = bg_fit or "crop"
    local align = bg_align or "center"
    local cache = getCacheDir() .. string.format("%dx%d_%s_color_%s_%s_%d.png", w, h,
        hashString(source_path), fit, align, trans)
    if not force and cacheFileUsable(cache) then return cache end
    local ok, result = pcall(function()
        local RenderImage = require("ui/renderimage")
        local src = RenderImage:renderImageFile(source_path, false, nil, nil)
        if not src then return nil end
        local final = buildWallpaperCanvas(src, w, h, fit, align)
        src:free()
        if not final then return nil end
        -- Same uniform-alpha trick as fadeUiBg(): blend the whole frame toward
        -- white, one C call, no per-pixel Lua loop.
        local alpha = math.floor(255 * (tonumber(trans) or 0) / 100 + 0.5)
        if alpha > 0 then
            local pcall_ok = pcall(function()
                if alpha >= 255 then
                    final:paintRect(0, 0, w, h, Blitbuffer.COLOR_WHITE)
                else
                    local m = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
                    m:paintRect(0, 0, w, h, Blitbuffer.Color8(alpha))
                    final:colorblitFrom(m, 0, 0, 0, 0, w, h, Blitbuffer.COLOR_WHITE)
                    m:free()
                end
            end)
            if not pcall_ok then
                logger.warn("theme-suite: colour wallpaper fade failed")
            end
        end
        local written = writeCachePng(final, cache)  -- BBRGB32 -> colour PNG, no dithering
        final:free()
        -- 透明度/铺满方式/位置任一变化都换一个缓存名，旧档没有复用价值：留着
        -- 只占卡。顺手清掉同一张图、同一方向下的其它彩色缓存。
        pcall(function()
            local dir = getCacheDir()
            local base = cache:match("[^/]+$")
            local prefix = string.format("%dx%d_%s_color_", w, h, hashString(source_path))
            local iter, dir_obj = lfs.dir(dir)
            for name in iter, dir_obj do
                if name ~= base and name:sub(1, #prefix) == prefix
                    and name:match("%.png$") then
                    os.remove(dir .. name)
                end
            end
        end)
        return written
    end)
    if ok and result then return result end
    logger.warn("theme-suite: colour wallpaper cache failed:", tostring(result))
    return source_path
end

local ui_bg_bb = nil
local ui_bg_src_path, ui_bg_src_gray, ui_bg_src_alpha, ui_bg_src_night
local ui_bg_src_w, ui_bg_src_h, ui_bg_src_trans
-- Wallpaper before fade/tint; see ensureUiBgBase().
local ui_bg_base_bb = nil
local ui_bg_base_path, ui_bg_base_w, ui_bg_base_h
local mask_bb = nil
local mask_w, mask_h = 0, 0
local ui_hooks_installed = false
local bg_trans_preview_timer = nil

-- "#RRGGBBAA" -> gray, alpha (0..255), using KOReader's own RGB->gray weights.
local function cssColorParts(hex)
    if type(hex) ~= "string" then return nil end
    local s = hex:match("^#?(%x%x%x%x%x%x%x%x)$")
    if not s then return nil end
    local r = tonumber(s:sub(1, 2), 16)
    local g = tonumber(s:sub(3, 4), 16)
    local b = tonumber(s:sub(5, 6), 16)
    local a = tonumber(s:sub(7, 8), 16)
    return math.floor((4898*r + 9618*g + 1869*b) / 16384 + 0.5), a
end

local function uiWallpaperPath()
    local inst = ThemeSuite.instance
    if inst then
        local ok, mode = pcall(inst.effectivePageMode, inst)
        if ok and mode == "comic" and not comic_keep_bg then return nil end
    end
    return bg_image
end

local function invalidateUiBg()
    if ui_bg_bb then pcall(function() ui_bg_bb:free() end) end
    ui_bg_bb = nil
    ui_bg_src_path, ui_bg_src_gray, ui_bg_src_alpha, ui_bg_src_night = nil, nil, nil, nil
    ui_bg_src_w, ui_bg_src_h, ui_bg_src_trans = nil, nil, nil
end

local function invalidateUiBgBase()
    if ui_bg_base_bb then pcall(function() ui_bg_base_bb:free() end) end
    ui_bg_base_bb = nil
    ui_bg_base_path, ui_bg_base_w, ui_bg_base_h = nil, nil, nil
    invalidateUiBg()
end

-- One scratch BB8 reused by every uniform-alpha blend. Allocating a full-screen
-- buffer per slider tick is what made dragging feel sticky; refilling an
-- existing one is a single ffi.fill.
local scratch_mask_bb, scratch_mask_w, scratch_mask_h, scratch_mask_alpha

local function getScratchMask(w, h, alpha)
    if not scratch_mask_bb or scratch_mask_w ~= w or scratch_mask_h ~= h then
        if scratch_mask_bb then pcall(function() scratch_mask_bb:free() end) end
        scratch_mask_bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        if not scratch_mask_bb then
            scratch_mask_w, scratch_mask_h, scratch_mask_alpha = nil, nil, nil
            return nil
        end
        scratch_mask_w, scratch_mask_h, scratch_mask_alpha = w, h, nil
    end
    if scratch_mask_alpha ~= alpha then
        scratch_mask_bb:paintRect(0, 0, w, h, Blitbuffer.Color8(alpha))
        scratch_mask_alpha = alpha
    end
    return scratch_mask_bb
end

-- Layer the theme background colour ONCE over the wallpaper, via a uniform
-- alpha mask so colorblitFrom stays on the C path (no per-pixel Lua loop).
local function tintUiBg(bb, gray, alpha)
    if not gray or not alpha or alpha <= 0 then return end
    local w, h = bb:getWidth(), bb:getHeight()
    if alpha >= 255 then
        bb:paintRect(0, 0, w, h, Blitbuffer.Color8(gray))
        return
    end
    local m = getScratchMask(w, h, alpha)
    if not m then return end
    local ok = pcall(function()
        bb:colorblitFrom(m, 0, 0, 0, 0, w, h, Blitbuffer.Color8(gray))
    end)
    if not ok then logger.warn("theme-suite: background tint failed") end
end

-- 背景图透明度：把整张图朝白底方向淡出，用的就是上面同一条均匀 alpha
-- 蒙版路径（colorblitFrom，纯 C，不逐像素），所以 100 级也只是一次蒙版合成。
-- 顺序上它排在主题底色叠加之前：先让图变淡、再压主题底色，和用户直觉一致。
local function fadeUiBg(bb, transparency)
    local t = tonumber(transparency)
    if not t or t <= 0 then return end
    local alpha = math.floor(255 * t / 100 + 0.5)
    if alpha <= 0 then return end
    tintUiBg(bb, 255, alpha)
end

-- The dithered wallpaper WITHOUT fade and WITHOUT the theme tint. Fade and tint
-- both change far more often than the image does (every slider tick vs. once per
-- book/theme), so caching this lets a tick cost one memcpy + one mask blend
-- instead of decoding and dithering a full-screen PNG again.
local function ensureUiBgBase(path, w, h)
    if ui_bg_base_bb and ui_bg_base_path == path
            and ui_bg_base_w == w and ui_bg_base_h == h then
        return ui_bg_base_bb
    end
    invalidateUiBgBase()
    local scaled = nil
    if path and path ~= "" then
        local ok_attr, mode = pcall(lfs.attributes, path, "mode")
        if ok_attr and mode == "file" then scaled = scaledBackgroundPath(path) end
    end
    local ok, base = pcall(function()
        local out = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        if not out then return nil end
        -- A fresh BB8 is zero-filled (black); the reading surface must start
        -- white when neither wallpaper nor theme background colour is set.
        out:paintRect(0, 0, w, h, Blitbuffer.Color8(255))
        if scaled then
            local RenderImage = require("ui/renderimage")
            local src = RenderImage:renderImageFile(scaled, false, nil, nil)
            if src and src:getWidth() == w and src:getHeight() == h then
                out:ditherblitFrom(src, 0, 0, 0, 0, w, h)
            elseif src then
                -- 尺寸对不上就是不完整的缓存：ditherblitFrom 会按 w×h 从
                -- 源图读越界，这里直接丢掉重出一张，绝不带病铺图。
                logger.warn("theme-suite: wallpaper cache size mismatch, rebuilding:",
                    scaled, src:getWidth(), src:getHeight(), w, h)
                src:free()
                src = nil
                pcall(os.remove, scaled)
                local fresh = scaledBackgroundPath(path, true)
                if fresh and fresh ~= scaled then
                    src = RenderImage:renderImageFile(fresh, false, nil, nil)
                end
                if src and src:getWidth() == w and src:getHeight() == h then
                    out:ditherblitFrom(src, 0, 0, 0, 0, w, h)
                elseif src then
                    src:free()
                    src = nil
                end
            else
                logger.warn("theme-suite: cached wallpaper could not be decoded:", scaled)
                pcall(os.remove, scaled)
            end
            if src then pcall(function() src:free() end) end
        end
        return out
    end)
    if not ok or not base then
        logger.warn("theme-suite: UI wallpaper base build failed:", tostring(base))
        return nil
    end
    logger.info("theme-suite: wallpaper base rebuilt %dx%d image=%s", w, h, tostring(scaled))
    ui_bg_base_bb = base
    ui_bg_base_path, ui_bg_base_w, ui_bg_base_h = path, w, h
    return base
end

local function ensureUiBg()
    local w, h = Screen:getWidth(), Screen:getHeight()
    local path = uiWallpaperPath()
    local gray, alpha = cssColorParts(activeColorSet().bg)
    local night = Screen.night_mode and true or false
    if ui_bg_bb and ui_bg_src_path == path and ui_bg_src_w == w
            and ui_bg_src_h == h and ui_bg_src_gray == gray
            and ui_bg_src_alpha == alpha and ui_bg_src_night == night
            and ui_bg_src_trans == bg_image_transparency then
        return ui_bg_bb
    end
    local base = ensureUiBgBase(path, w, h)
    if not base then return nil end
    local ok, bb = pcall(function()
        local out = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        if not out then return nil end
        out:blitFrom(base, 0, 0, 0, 0, w, h)
        fadeUiBg(out, bg_image_transparency)
        tintUiBg(out, gray, alpha)
        return out
    end)
    if not ok or not bb then
        logger.warn("theme-suite: UI wallpaper build failed:", tostring(bb))
        return nil
    end
    if ui_bg_bb then pcall(function() ui_bg_bb:free() end) end
    ui_bg_bb = bb
    ui_bg_src_path, ui_bg_src_w, ui_bg_src_h = path, w, h
    ui_bg_src_gray, ui_bg_src_alpha, ui_bg_src_night = gray, alpha, night
    ui_bg_src_trans = bg_image_transparency
    return bb
end

-- Replaces ReaderView's own surround/background painting: those paths would
-- cover our wallpaper with outer_page_color / page_bgcolor.
local function paintUiBackground(bb, x, y)
    if not ui_bg_enabled then return false end
    if not bb or not bb.blitFrom then return false end
    if bb.getType then
        local t = bb:getType()
        if t ~= Blitbuffer.TYPE_BB8 and t ~= Blitbuffer.TYPE_BBRGB32 then
            return false
        end
    end
    local wall = ensureUiBg()
    if not wall then
        return false
    end
    local bw, bh = bb:getWidth(), bb:getHeight()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local dx, dy = x or 0, y or 0
    local sx, sy = 0, 0
    local w, h = sw, sh
    if dx < 0 then sx, w, dx = -dx, w + dx, 0 end
    if dy < 0 then sy, h, dy = -dy, h + dy, 0 end
    if dx + w > bw then w = bw - dx end
    if dy + h > bh then h = bh - dy end
    if sx + w > sw then w = sw - sx end
    if sy + h > sh then h = sh - sy end
    if w <= 0 or h <= 0 then return false end
    local ok, err = pcall(bb.blitFrom, bb, wall, dx, dy, sx, sy, w, h)
    if not ok then
        logger.warn("theme-suite: UI wallpaper blit failed:", err)
        return false
    end
    return true
end

local function currentTextColor()
    -- Night mode inverts the framebuffer; let KOReader's inversion turn black
    -- into white instead of double-inverting a light theme colour.
    if Screen.night_mode then return Blitbuffer.Color8(0) end
    local gray = cssColorParts(activeColorSet().fg)
    return Blitbuffer.Color8(gray or 0)
end

local function composeWallpaperRegion(view, bb, x, y)
    if not ui_bg_enabled then return false end
    if not bb or not bb.getType then return false end
    local t = bb:getType()
    if t ~= Blitbuffer.TYPE_BB8 and t ~= Blitbuffer.TYPE_BBRGB32 then
        return false
    end
    local wall = ensureUiBg()
    if not wall then
        return false
    end

    -- The engine page lands at (x + state.offset.x, y + state.offset.y) and
    -- spans visible_area.w x visible_area.h (see ReaderView:drawPageView).
    local ox, oy = x or 0, y or 0
    local rw, rh
    local va = view and view.visible_area
    if va and va.w and va.h and va.w > 0 and va.h > 0 then
        rw, rh = va.w, va.h
        local off = view.state and view.state.offset
        if off then ox, oy = ox + (off.x or 0), oy + (off.y or 0) end
    else
        rw, rh = Screen:getWidth(), Screen:getHeight()
    end
    local bw, bh = bb:getWidth(), bb:getHeight()
    if ox < 0 or oy < 0 then ox, oy, rw, rh = 0, 0, bw, bh end
    if ox + rw > bw then rw = bw - ox end
    if oy + rh > bh then rh = bh - oy end
    if rw <= 0 or rh <= 0 then return false end

    if not mask_bb or mask_w ~= rw or mask_h ~= rh then
        if mask_bb then pcall(function() mask_bb:free() end) end
        mask_bb = Blitbuffer.new(rw, rh, Blitbuffer.TYPE_BB8)
        mask_w, mask_h = rw, rh
    end
    local ok, err = pcall(mask_bb.blitFrom, mask_bb, bb, 0, 0, ox, oy, rw, rh)
    if not ok then
        logger.warn("theme-suite: ink mask capture failed:", err)
        return false
    end
    mask_bb:invertRect(0, 0, rw, rh)
    local ok2, err2 = pcall(bb.blitFrom, bb, wall, ox, oy, ox, oy, rw, rh)
    if not ok2 then
        logger.warn("theme-suite: wallpaper restore failed:", err2)
        return false
    end
    local ok3, err3 = pcall(bb.colorblitFrom, bb, mask_bb, ox, oy, 0, 0, rw, rh,
        currentTextColor())
    if not ok3 then
        logger.warn("theme-suite: ink composite failed:", err3)
        return false
    end
    return true
end

local paint_depth = 0
local function installReaderViewHooks()
    if ui_hooks_installed then return true end
    if type(ReaderView) ~= "table" or type(ReaderView.paintTo) ~= "function" then
        logger.warn("theme-suite: ReaderView class unavailable for UI hooks")
        return false
    end
    local ok, err = pcall(function()
        local original_paintTo = ReaderView.paintTo
        local original_surround = ReaderView.drawPageSurround
        local original_background = ReaderView.drawPageBackground
        -- Paint the whole-screen wallpaper BEFORE the engine draws. The engine
        -- will overwrite its own region with white; composeWallpaperRegion()
        -- restores it afterwards. The surrounding margin keeps this pass.
        ReaderView.drawPageSurround = function(self, bb, x, y)
            if paintUiBackground(bb, x, y) then return end
            if original_surround then return original_surround(self, bb, x, y) end
        end
        ReaderView.drawPageBackground = function(self, bb, x, y)
            if paintUiBackground(bb, x, y) then return end
            if original_background then return original_background(self, bb, x, y) end
        end
        ReaderView.paintTo = function(self, bb, x, y)
            if not ui_bg_enabled or paint_depth > 0 or not bb or not bb.getType then
                return original_paintTo(self, bb, x, y)
            end
            if self.ui and self.ui.paging then
                return original_paintTo(self, bb, x, y)
            end
            -- paintTo can recursively call itself (ReaderRolling's partial
            -- rerendering, readerview.lua:212): only the OUTERMOST call does
            -- the post-process, once, on the finished frame.
            paint_depth = paint_depth + 1
            local ok_paint, paint_err = pcall(original_paintTo, self, bb, x, y)
            paint_depth = paint_depth - 1
            if not ok_paint then
                logger.warn("theme-suite: paintTo failed:", paint_err)
                error(paint_err, 0)
            end
            local ok_post, post_err = pcall(composeWallpaperRegion, self, bb, x, y)
            if not ok_post then
                logger.warn("theme-suite: wallpaper post-process failed:", post_err)
            end
        end
    end)
    if not ok then
        logger.warn("theme-suite: ReaderView hook install failed:", err)
        return false
    end
    ui_hooks_installed = true
    return true
end

local function installUiLayerHooks(_)
    return installReaderViewHooks()
end

-- ----------------------------- fixed background (B&W and colour panels) --
-- Branch-only feature (v1.32 → v1.33 → here): "hold the wallpaper still".
-- On a page turn KOReader asks for a full-screen "partial" refresh and every
-- Nth partial is promoted to a flashing full refresh, so a decorative frame
-- around the text block ripples along with the glyphs. While this switch is
-- on, a full-screen page-turn request is narrowed to the engine text viewport
-- (inset by the real page margins) and its waveform downgraded to "ui", which
-- Kindle maps to a non-REAGL partial driving only the clipped rectangle.
--
-- Colour (Kaleido) panels: crengine sets dialog.dithered whenever there are
-- colour highlights or >=7.5% image coverage; UIManager:_repaint re-infects
-- every queued refresh from that hint, and framebuffer_mxcfb promotes a
-- dithered ui/partial update to GLRC16/GCC16 + CFA_PROCESSING_FLAG, which are
-- forced to UPDATE_MODE_FULL and ripple the whole screen. So dither is also
-- clamped at the last framebuffer entry point (refreshUIImp). Explicit full
-- refreshes stay untouched and keep painting the colour wallpaper.
--
-- Deliberately NOT done: catching the status bar / footer rectangles and
-- replaying them after _repaint (the v3.38 experiment). That extra pass drives
-- screen regions outside the page-turn path, and on device it is the build that
-- rebooted the whole Kindle. Only the page-turn path is touched here: a footer
-- that draws its own small rectangle goes through _refresh unclipped, so it
-- still updates on its own schedule; it just does not follow the page turn.
local fixed_bg_hooks_installed = false
-- Internal counters, exported through _G.ThemeSuiteFixedBgStatus for
-- troubleshooting only; deliberately not a menu entry.
local fixed_bg_clipped_count = 0
local fixed_bg_dither_suppress_count = 0

-- Colour panels are welcome here: page_mode == "text" is the only gate, so
-- 彩墨屏 + 文字书 works too. What changes on colour is the dither clamp below.
local function fixedBgActive()
    return fixed_bg_enabled and page_mode == "text" and type(UIManager) == "table"
end

-- Only narrow refreshes while the reader surface is the sole window on the
-- stack: a menu / dialog / keyboard on top needs its own full refresh.
local function fixedBgReaderOnly()
    local stack = type(UIManager) == "table" and UIManager._window_stack
    if type(stack) ~= "table" then return false end
    local inst = ThemeSuite.instance
    local dialog = inst and inst.ui and inst.ui.view and inst.ui.view.dialog
    for _i, entry in ipairs(stack) do
        local w = entry and entry.widget
        if w and w ~= dialog then return false end
    end
    return true
end

local function fixedBgTextRegion()
    local inst = ThemeSuite.instance
    local view = inst and inst.ui and inst.ui.view
    if type(view) ~= "table" or type(view.visible_area) ~= "table" then return nil end
    local va = view.visible_area
    local w, h = va.w, va.h
    if not w or not h or w <= 0 or h <= 0 then return nil end
    local dimen = view.dimen
    local off = view.state and view.state.offset
    local x = (dimen and dimen.x or 0) + (off and off.x or 0)
    local y = (dimen and dimen.y or 0) + (off and off.y or 0)
    -- visible_area is the FULL engine viewport, not the text block: inset by
    -- the page margins (scaled) so the wallpaper bands stay outside.
    local um = inst and inst.ui and inst.ui.typeset and inst.ui.typeset.unscaled_margins
    local mh = (type(um) == "table" and um[1]) or margin_h or 0
    local mt = (type(um) == "table" and um[2]) or margin_t or 0
    local mr = (type(um) == "table" and um[3]) or mh
    local mb = (type(um) == "table" and um[4]) or margin_b or 0
    local function px(v)
        if type(Screen) == "table" and type(Screen.scaleBySize) == "function" then
            return Screen:scaleBySize(v)
        end
        return v
    end
    local pad = 4
    local left, top, right, bottom = px(mh), px(mt), px(mr), px(mb)
    x, y = x + left - pad, y + top - pad
    w, h = w - left - right + 2 * pad, h - top - bottom + 2 * pad
    if x < 0 or y < 0 then
        w = w + math.min(x, 0)
        h = h + math.min(y, 0)
        x = math.max(x, 0)
        y = math.max(y, 0)
    end
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    if x + w > sw then w = sw - x end
    if y + h > sh then h = sh - y end
    if w <= 0 or h <= 0 then return nil end
    local ok, Geom = pcall(require, "ui/geometry")
    if not ok or type(Geom) ~= "table" then return nil end
    return Geom:new{ x = x, y = y, w = w, h = h }
end

-- Every refresh funnels through UIManager._refresh (setDirty, the deferred
-- _refresh_func_stack, the "nothing enqueued" fallback and the stack merge),
-- so clipping there catches all page-turn requests in one place.
local stock_refresh_ui_imp = type(Screen) == "table" and Screen.refreshUIImp

local function installFixedBgRefreshHook()
    if fixed_bg_hooks_installed then return true end
    if type(UIManager) ~= "table" or type(UIManager._refresh) ~= "function" then
        return false
    end
    local stock_refresh = UIManager._refresh
    UIManager._refresh = function(self, mode, region, dither)
        if not fixedBgActive() or not fixedBgReaderOnly() then
            return stock_refresh(self, mode, region, dither)
        end
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local fullscreen = not region
            or (region.w and region.h and region.w >= sw and region.h >= sh)
        if fullscreen
            and (mode == "partial" or mode == "ui"
                or mode == "flashui" or mode == "flashpartial") then
            local text_region = fixedBgTextRegion()
            if text_region then
                region, mode = text_region, "ui"
                fixed_bg_clipped_count = fixed_bg_clipped_count + 1
            end
        end
        if mode == "partial" then
            -- Keep every Nth partial from escalating into a flashing full
            -- refresh: that promotion is what made the frame flicker. The
            -- rate is restored even if the stock call errors out.
            local rate = self.FULL_REFRESH_COUNT
            self.FULL_REFRESH_COUNT = 0
            local ok, result = pcall(stock_refresh, self, mode, region, dither)
            self.FULL_REFRESH_COUNT = rate
            if not ok then error(result) end
            return result
        end
        return stock_refresh(self, mode, region, dither)
    end
    -- Kaleido (colour) panels: _repaint re-inherits dither from dialog.dithered,
    -- and a dithered "ui" refresh drives the colour CFA, which repaints the
    -- whole panel and cancels the clip. Clamp dither at the last entry point;
    -- explicit full refreshes bypass it and stay colourful.
    local ui_imp = stock_refresh_ui_imp
    if type(ui_imp) ~= "function" and type(Screen) == "table" then
        ui_imp = Screen.refreshUIImp
    end
    if type(ui_imp) == "function" then
        Screen.refreshUIImp = function(self, x, y, w, h, dither)
            if dither and color_eink_enabled and fixedBgActive()
                and fixedBgReaderOnly() then
                dither = false
                fixed_bg_dither_suppress_count = fixed_bg_dither_suppress_count + 1
            end
            return ui_imp(self, x, y, w, h, dither)
        end
    end
    fixed_bg_hooks_installed = true
    return true
end

function ThemeSuite:setFixedBg(value)
    value = value == true
    if value == fixed_bg_enabled then return end
    fixed_bg_enabled = value
    suite_settings:saveSetting(FIXED_BG_KEY, value)
    safeFlush(suite_settings, "fixed bg")
    installFixedBgRefreshHook()
    defer(function()
        -- One explicit full refresh pins the wallpaper and zeroes
        -- UIManager.refresh_count; the next page turns stay static.
        UIManager:setDirty("all", "full")
        if not value then
            notify(_("已关闭固定背景图：恢复整屏刷新。"), 4)
        elseif not fixedBgActive() then
            notify(_("固定背景图已勾选：仅在「文字书模式」下生效。"), 5)
        elseif color_eink_enabled then
            notify(_("固定背景图已开启（彩墨屏 · Kindle专用）：框外彩色背景保持静止，文字区按灰阶局部刷新；状态栏/页眉页脚不会随翻页刷新，请按需使用；积残影时手动全刷一次。"), 6)
        else
            notify(_("固定背景图已开启（Kindle专用）：翻页只刷新文字区，文字框外背景图保持静止；状态栏/页眉页脚不会随翻页刷新，请按需使用；积残影时手动全刷一次。"), 6)
        end
    end, "apply fixed bg switch")
end

-- Troubleshooting hook only (no menu entry).
_G.ThemeSuiteFixedBgStatus = function()
    return fixed_bg_enabled, fixed_bg_hooks_installed,
        fixed_bg_clipped_count, fixed_bg_dither_suppress_count
end

-- Exposed for the runtime stub test.
_G.ThemeSuiteInstallUiLayerHooks = installUiLayerHooks

-- crengine applies the background image PER DOCUMENT. Besides our own
-- re-application hook, mirror the path into KOReader's native global setting
-- `cre_background_image`: CreDocument:init() (credocument.lua:293-295) reads
-- it whenever a new document object is created, so the image survives opening
-- another book even if our CSS hook happens to run late.
local function nativeBgSetting(path)
    if type(G_reader_settings) ~= "table" then return end
    if G_reader_settings:readSetting("cre_background_image") == path then return end
    if path then
        G_reader_settings:saveSetting("cre_background_image", path)
    else
        G_reader_settings:delSetting("cre_background_image")
    end
    safeFlush(G_reader_settings, "native settings")
end

function ThemeSuite:applyBackgroundImage()
    if not self.ui or not self.ui.document then return end
    local doc = self.ui.document
    if type(doc.setBackgroundImage) ~= "function" then return end

    if ui_bg_enabled then
        doc:setBackgroundImage()
        nativeBgSetting(nil)
        if type(doc.setBackgroundColor) == "function" then
            pcall(doc.setBackgroundColor, doc, 0xFFFFFF)
        end
        -- 只作废缓存，不在开书这条路径上同步解码+抖动一整屏：开书时 crengine
        -- 正在解析排版，这时候再抢一块整屏内存最容易出问题。真正的重建放到
        -- 第一次绘制的 paint 里做一次。
        invalidateUiBg()
        return
    end

    -- `keep_native` is used when we only hide the image temporarily for the
    -- current (comic) document. Deleting the global native key there would
    -- remove the cross-document fallback for the next text book we open.
    local function clear(reason, keep_native)
        doc:setBackgroundImage()
        if not keep_native then nativeBgSetting(nil) end
        if reason then logger.warn("theme-suite:", reason) end
    end

    -- In comic mode the background image is deliberately NOT tiled: every
    -- area not covered by the page image would otherwise show the wallpaper.
    -- This is temporary and document-scoped, so keep the native fallback.
    if self:effectivePageMode() == "comic" and not comic_keep_bg then
        clear(nil, true)
        return
    end

    local path = bg_image
    if not path or path == "" then
        clear()
        return
    end
    if lfs.attributes(path, "mode") ~= "file" then
        clear("bg image not found: " .. tostring(path))
        return
    end
    local scaled
    if color_eink_enabled then
        scaled = scaledColorBackgroundPath(path) or path
    else
        scaled = scaledBackgroundPath(path) or path
    end
    if not scaled or lfs.attributes(scaled, "mode") ~= "file" then
        clear("bg image cache handoff failed")
        return
    end
    -- 交给引擎前再核对一遍：大小可疑的图宁可不铺，也不要让 crengine 拿一张
    -- 解不开的位图去铺满整页（那是原生层除零崩溃的源头）。
    if scaled ~= path and not cacheFileUsable(scaled) then
        pcall(os.remove, scaled)
        scaled = path
    end
    logger.info("theme-suite: apply background image %s (color=%s trans=%s)",
        tostring(scaled), tostring(color_eink_enabled), tostring(bg_image_transparency))
    local ok_apply, err_apply = pcall(doc.setBackgroundImage, doc, scaled)
    if not ok_apply then
        logger.warn("theme-suite: setBackgroundImage failed:", tostring(err_apply))
        clear("setBackgroundImage failed")
        return
    end
    nativeBgSetting(scaled)
end


-- Short delayed safety net: crengine can discard the engine-level background
-- image when a stylesheet change triggers a re-layout, and an e-ink repaint
-- while a menu/dialog is still on screen may not show the new image. Re-apply
-- once more after the UI settles. Deduped so rapid theme switching does not
-- schedule a storm of refreshes, and document-checked so a book switch never
-- touches a document that is being torn down.
function ThemeSuite:scheduleBgReapply(expected_doc)
    if self._bg_reapply_timer then
        UIManager:unschedule(self._bg_reapply_timer)
        self._bg_reapply_timer = nil
    end
    self._bg_reapply_timer = UIManager:scheduleIn(0.4, function()
        self._bg_reapply_timer = nil
        if not self.ui or not self.ui.document then return end
        if expected_doc and self.ui.document ~= expected_doc then return end
        local ok, err = pcall(function()
            if not ui_bg_enabled then
                self:applyBackgroundImage()
                UIManager:setDirty("all", "full")
            else
                UIManager:setDirty("all", "ui")
            end
        end)
        if not ok then logger.warn("theme-suite: bg reapply failed:", err) end
    end)
end

-- ---------------------------------------------------------------- margins --
-- SINGLE SOURCE OF TRUTH for margins: ReaderTypeset.unscaled_margins plus
-- document.configurable. KOReader's own margin menu reads/writes those two;
-- we no longer keep a parallel set of applied values. This is what makes the
-- plugin's margins and the built-in margins stop overriding each other.
local function nativeMargins(self)
    local typeset = self.ui and self.ui.typeset
    local um = typeset and typeset.unscaled_margins
    if type(um) == "table" and #um >= 4 then
        local h = normalizeMargin(math.floor(((um[1] or 0) + (um[3] or 0)) / 2))
        local t = normalizeMargin(um[2])
        local b = normalizeMargin(um[4])
        if h and t and b then return h, t, b end
    end
    local cfg = self.ui and self.ui.document and self.ui.document.configurable
    if not cfg then return nil end
    local hm = cfg.h_page_margins
    local h = type(hm) == "table" and math.floor(((hm[1] or 0) + (hm[2] or 0)) / 2) or nil
    local t, b = normalizeMargin(cfg.t_page_margin), normalizeMargin(cfg.b_page_margin)
    h = normalizeMargin(h)
    if h and t and b then return h, t, b end
    return nil
end

-- Read the document's current (unscaled) margins. Used once on first run so
-- installing the plugin never changes an existing layout.
local function adoptCurrentMargins(self)
    local h, t, b = nativeMargins(self)
    if not h or not t or not b then return false end
    margin_h, margin_t, margin_b = h, t, b
    suite_settings:saveSetting(MARGIN_H_KEY, margin_h)
    suite_settings:saveSetting(MARGIN_T_KEY, margin_t)
    suite_settings:saveSetting(MARGIN_B_KEY, margin_b)
    safeFlush(suite_settings, "suite settings")
    return true
end

local function isComicMode(inst)
    if not inst then return false end
    local ok, mode = pcall(inst.effectivePageMode, inst)
    return ok and mode == "comic"
end

-- Keep the three values in sync with the current theme. margin_h/t/b are the
-- TEXT-BOOK margins: the one value setPageMode() must restore when coming back
-- from comic. Only adopt KOReader's real margins while a text book is active.
local function syncMarginsToTheme(inst_override)
    if type(current) ~= "table" then return end
    -- inst_override is used by the native-margin event handler, which knows
    -- the exact ReaderUI the event belongs to (safer during a book switch).
    local inst = inst_override or ThemeSuite.instance
    if not isComicMode(inst) then
        local h, t, b = inst and nativeMargins(inst) or nil
        if h and t and b then margin_h, margin_t, margin_b = h, t, b end
    end
    current.margins = { h = margin_h, t = margin_t, b = margin_b }
    current.page_mode = page_mode
    current.bg_image = bg_image
    current.bg_image_night = bg_image_night
    current.bg_image_set = true   -- marks "this theme defines the bg image"
    suite_settings:saveSetting(CURRENT_THEME_KEY, current)
    safeFlush(suite_settings, "suite settings")
end

local last_margin_source = "-"
local margin_sync_depth = false
local function syncFromNativeMargins(self, margins)
    if margin_sync_depth then return end
    if not self or not self.ui then return end
    local doc = self.ui.document
    -- Comic mode applies runtime-only zero margins; that must NOT overwrite
    -- the saved text-book margins. Only keep the signature in step so a later
    -- applyMargins() is a no-op instead of a rollback.
    if self:effectivePageMode() == "comic" then
        self._last_margin_signature = "comic"
        self._last_margin_doc = doc
        return
    end
    local h, t, b
    if type(margins) == "table" and #margins >= 4 then
        h = normalizeMargin(math.floor(((margins[1] or 0) + (margins[3] or 0)) / 2))
        t, b = normalizeMargin(margins[2]), normalizeMargin(margins[4])
    end
    if not h or not t or not b then h, t, b = nativeMargins(self) end
    if not h or not t or not b then return end
    margin_sync_depth = true
    local ok, err = pcall(function()
        margin_h, margin_t, margin_b = h, t, b
        suite_settings:saveSetting(MARGIN_H_KEY, h)
        suite_settings:saveSetting(MARGIN_T_KEY, t)
        suite_settings:saveSetting(MARGIN_B_KEY, b)
        -- Signature now matches the layout REALLY on screen, so a delayed
        -- applyMargins() from any automatic entry point returns early.
        -- Exception: native left/right margins can differ (ConfigDialog's
        -- "more options" lets you set them independently), while our three
        -- values always keep them equal. In that asymmetric case use a
        -- signature no plugin value can match, so a later explicit plugin
        -- action still takes effect (otherwise "set 40" would be skipped
        -- because the averaged signature happens to be 40).
        local um = self.ui.typeset and self.ui.typeset.unscaled_margins
        local asym = type(um) == "table" and #um >= 4
            and normalizeMargin(um[1]) ~= normalizeMargin(um[3])
        self._last_margin_signature = asym
            and ("asym:" .. tostring(um[1]) .. ":" .. tostring(um[2])
                 .. ":" .. tostring(um[3]) .. ":" .. tostring(um[4]))
            or (h .. ":" .. t .. ":" .. b)
        self._last_margin_doc = doc
        syncMarginsToTheme(self)
    end)
    margin_sync_depth = false
    if not ok then logger.warn("theme-suite: native margin sync failed:", err) end
end

-- ReaderTypeset funnels every native margin change into ONE SetPageMargins
-- event, so a single handler covers the built-in menu, its -/+ fine tune,
-- the sync T/B toggle and our own applyMargins().
function ThemeSuite:onSetPageMargins(margins)
    last_margin_source = "native SetPageMargins"
    syncFromNativeMargins(self, margins)
end

local applying_margins = false
function ThemeSuite:applyMargins()
    if margin_mode == "off" then return end
    if applying_margins then return end
    if not self.ui or not self.ui.document then return end
    local comic_mode = self:effectivePageMode() == "comic"
    local h, t, b
    if comic_mode then
        -- Runtime-only zero margins: do NOT overwrite configurable, so the
        -- saved text-book margins survive switching back.
        h, t, b = 0, 0, 0
    else
        if not margin_h or not margin_t or not margin_b then
            adoptCurrentMargins(self)
        end
        if not margin_h or not margin_t or not margin_b then return end
        h, t, b = margin_h, margin_t, margin_b
    end
    -- Explicit user actions only (see scheduleDocumentApply). Skip redundant
    -- re-layouts, but never inside the stylesheet/render stack.
    local signature = comic_mode and "comic" or (h .. ":" .. t .. ":" .. b)
    local doc = self.ui.document
    if self._last_margin_signature == signature and self._last_margin_doc == doc then
        return
    end
    self._last_margin_signature, self._last_margin_doc = signature, doc
    last_margin_source = "plugin explicit action"
    applying_margins = true
    local ok, err = pcall(function()
        if comic_mode then
            -- Runtime-only zero margins: do NOT touch configurable or
            -- unscaled_margins, so the text-book layout survives switching back.
            local typeset = self.ui.typeset
            if typeset and typeset.onSetPageMargins then
                typeset:onSetPageMargins({ 0, 0, 0, 0 })
            else
                self.ui:handleEvent(Event:new("SetPageMargins", { 0, 0, 0, 0 }))
            end
            return
        end
        -- Write configurable so KOReader persists the values and its own menu
        -- displays exactly what we applied.
        local cfg = doc.configurable
        if cfg then
            cfg.h_page_margins = { h, h }
            cfg.t_page_margin = t
            cfg.b_page_margin = b
            cfg.sync_t_b_page_margins = 0  -- keep top and bottom independent
        end
        -- Go through KOReader's OWN margin path. ReaderTypeset keeps
        -- unscaled_margins; calling onSetPageMargins() directly (the old way)
        -- left it stale, so the built-in menu later wrote the OLD values back
        -- -> "plugin margins randomly stop working". Keep them in sync and
        -- fire one native SetPageMargins event (one re-layout only).
        local typeset = self.ui.typeset
        if typeset and type(typeset.unscaled_margins) == "table" then
            typeset.unscaled_margins = { h, t, h, b }
            typeset.sync_t_b_page_margins = false
            self.ui:handleEvent(Event:new("SetPageMargins", { h, t, h, b }))
        else
            self.ui:handleEvent(Event:new("SetPageHorizMargins", { h, h }))
            self.ui:handleEvent(Event:new("SetPageTopAndBottomMargin", { t, b }))
        end
    end)
    applying_margins = false
    if not ok then logger.warn("theme-suite: applyMargins failed:", err) end
end

-- -------------------------------------------------------------- underline --
-- KOReader's own frontend/userpatch.lua uses exactly this technique to reach
-- module-local functions through an exported function's upvalues.
local function getUpValue(func_obj, up_value_name)
    local idx = 1
    while true do
        local name, value = debug.getupvalue(func_obj, idx)
        if not name then return nil, nil end
        if name == up_value_name then return value, idx end
        idx = idx + 1
    end
end

local underline_patched = false

local underline_color_valid = false
local underline_color_obj = nil

local function invalidateUnderlineColor()
    underline_color_valid = false
    underline_color_obj = nil
end

local function installUnderlinePatch()
    if underline_patched then return true end
    -- package.path includes every enabled plugin's directory, so this resolves
    -- to pagegrid.lua (or its already-loaded cached table).
    local ok, PageGrid = pcall(require, "pagegrid")
    if not ok or type(PageGrid) ~= "table" or type(PageGrid.paint) ~= "function" then
        return false
    end
    local drawLines = getUpValue(PageGrid.paint, "drawLines")
    if type(drawLines) ~= "function" then return false end
    local original, idx = getUpValue(drawLines, "resolveLineColor")
    if type(original) ~= "function" or not idx then return false end
    debug.setupvalue(drawLines, idx, function(line_darkness)
        if underline_mode ~= "off" then
            if not underline_color_valid then
                local hex = currentUnderlineHex()
                if hex then
                    local ok_color, color = pcall(Blitbuffer.colorFromString, hex)
                    underline_color_obj = ok_color and color or nil
                else
                    underline_color_obj = nil
                end
                underline_color_valid = true
            end
            if underline_color_obj then return underline_color_obj end
        end
        return original(line_darkness) -- untouched legacy grayscale behavior
    end)
    underline_patched = true
    logger.info("theme-suite: underline color injection installed")
    return true
end

local function redrawUnderline(self)
    -- Plugins don't receive broadcastEvent. The pagegrid module
    -- already exposes requestReaderViewRedraw, which invalidates its cache and
    -- marks the ReaderView dirty on the next tick.
    local ftu = self.ui and self.ui.fulltext_underline
    if ftu and ftu.requestReaderViewRedraw then
        pcall(function() ftu:requestReaderViewRedraw("theme_suite_underline") end)
    end
end

local function applyUnderlineColor(self)
    installUnderlinePatch()
    redrawUnderline(self)
end


-- ------------------------------------------------------------------ apply --
local function refreshAll()
    -- Colors just changed (or might have): the underline resolver's cached
    -- ColorRGB32 object is stale. One invalidation per USER action, not per
    -- underline stroke. installUnderlinePatch() reads the same upvalues.
    invalidateUnderlineColor()
    UIManager:broadcastEvent(Event:new("RecomputeAllColors"))
    UIManager:broadcastEvent(Event:new("ApplyStyleSheet"))
    UIManager:broadcastEvent(Event:new("RedrawCurrentPage"))
    UIManager:setDirty("all", "full")
    local has_bg = (type(bg_image) == "string" and bg_image ~= "")
        or (type(bg_image_night) == "string" and bg_image_night ~= "")
    local inst = ThemeSuite.instance
    local expected = inst and inst.ui and inst.ui.document
    if inst and expected and has_bg then
        defer(function()
            if inst.ui and inst.ui.document == expected then
                if not ui_bg_enabled then
                    inst:applyBackgroundImage()
                    UIManager:setDirty("all", "full")
                else
                    UIManager:setDirty("all", "ui")
                end
            end
        end, "bg re-apply after stylesheet")
        if inst.scheduleBgReapply then inst:scheduleBgReapply(expected) end
    end
end

function ThemeSuite:setColorEink(value)
    value = value == true
    if value == color_eink_enabled then return end
    color_eink_enabled = value
    suite_settings:saveSetting(COLOR_EINK_KEY, value)
    ui_bg_enabled = deriveUiBgEnabled()
    suite_settings:saveSetting(UI_BG_KEY, ui_bg_enabled)
    safeFlush(suite_settings, "suite settings")
    invalidateUiBg()
    defer(function()
        local ok, err = pcall(function()
            self:applyBackgroundImage()
            refreshAll()   -- broadcasts ApplyStyleSheet: CSS hook re-emits
                           -- theme colours instead of the pure white/black mask
        end)
        if not ok then logger.warn("theme-suite: colour-eink switch failed:", err) end
        notify(value
            and _("彩墨屏：背景图与正文改为彩色原生绘制；想看到彩色背景图请把背景色设为「透明」。")
            or _("黑白屏：回到 16 级灰阶 + UI 层文字蒙版（无残影）。"), 5)
    end, "apply color eink switch")
end

-- Forward declaration: applyTheme (below) references the typeset table, but the
-- table itself is only built further down in this chunk. Without this line the
-- reference inside applyTheme resolves to a nil GLOBAL `typeset` and every
-- theme switch died with "attempt to index global 'typeset' (a nil value)"
-- -- after margins/background had already been applied, which is why only
-- font/font-size/line-spacing ever failed to restore on the real device.
local typeset

function ThemeSuite:applyTheme(theme, quiet)
    if not isValidTheme(theme) then
        notify(_("这套主题数据无效（没有配色信息），已忽略。"))
        return
    end
    local function validPath(v)
        return (type(v) == "string" and v ~= "") and v or nil
    end
    current = cloneTheme(theme)
    suite_settings:saveSetting(CURRENT_THEME_KEY, current)

    if theme.snapshot == 1 then
        text_color_mode = theme.text_color_mode == "custom" and "custom" or "theme"
        text_color_hex = normalizeCssHex(theme.text_color_hex)
        bg_color_mode = theme.bg_color_mode == "custom" and "custom" or "theme"
        bg_color_hex = normalizeCssHex(theme.bg_color_hex)
        local um = theme.underline_mode
        underline_mode = (um == "follow_font" or um == "theme" or um == "custom" or um == "off")
            and um or "follow_font"
        underline_hex = normalizeHex(theme.underline_hex)
        page_fit = theme.page_fit == "stretch" and "stretch" or "contain"
        margin_mode = theme.margin_mode == "off" and "off" or "theme"
        suite_settings:saveSetting(TEXT_COLOR_MODE_KEY, text_color_mode)
        suite_settings:saveSetting(TEXT_COLOR_HEX_KEY, text_color_hex)
        suite_settings:saveSetting(BG_COLOR_MODE_KEY, bg_color_mode)
        suite_settings:saveSetting(BG_COLOR_HEX_KEY, bg_color_hex)
        suite_settings:saveSetting(UNDERLINE_MODE_KEY, underline_mode)
        suite_settings:saveSetting(UNDERLINE_HEX_KEY, underline_hex)
        suite_settings:saveSetting(PAGE_FIT_KEY, page_fit)
        suite_settings:saveSetting(MARGIN_MODE_KEY, margin_mode)
    elseif not theme.user then
        text_color_mode = "theme"
        bg_color_mode = "theme"
        if underline_mode == "custom" or underline_mode == "off" then
            underline_mode = "theme"
        end
        suite_settings:saveSetting(TEXT_COLOR_MODE_KEY, text_color_mode)
        suite_settings:saveSetting(BG_COLOR_MODE_KEY, bg_color_mode)
        suite_settings:saveSetting(UNDERLINE_MODE_KEY, underline_mode)
    else
        -- 旧格式的「我的主题」：没记录过配色覆盖，就按主题自己的颜色来。
        -- 否则选图时自动置的那份「透明」会跟着一路甩过去，纸色主题也被穿成透明。
        bg_color_mode = "theme"
        suite_settings:saveSetting(BG_COLOR_MODE_KEY, bg_color_mode)
    end

    local pm = theme.page_mode
    if pm == "text" or pm == "comic" or pm == "auto" then
        page_mode = (pm == "comic") and "comic" or "text"
        suite_settings:saveSetting(PAGE_MODE_KEY, page_mode)
    end
    ui_bg_enabled = deriveUiBgEnabled()
    suite_settings:saveSetting(UI_BG_KEY, ui_bg_enabled)

    if theme.snapshot == 1 and theme.bg_image_set then
        bg_image = validPath(theme.bg_image)
        bg_image_night = nil
        suite_settings:saveSetting(BG_IMAGE_KEY, bg_image)
        suite_settings:saveSetting(BG_IMAGE_NIGHT_KEY, nil)
    elseif theme.bg_image_set and validPath(theme.bg_image) then
        bg_image = theme.bg_image
        bg_image_night = nil
        suite_settings:saveSetting(BG_IMAGE_KEY, bg_image)
        suite_settings:saveSetting(BG_IMAGE_NIGHT_KEY, nil)
    end

    -- 铺满方式 / 位置也进主题：主题记着就用自己的，没记（预设、旧格式）
    -- 就保持当前值，免得切个主题图忽然变形或换边裁。
    local fit_t = theme.bg_fit
    if fit_t == "fit" or fit_t == "crop" or fit_t == "stretch" then
        bg_fit = fit_t
        suite_settings:saveSetting(BG_FIT_KEY, fit_t)
    end
    local align_t = theme.bg_align
    if align_t == "center" or align_t == "left" or align_t == "right"
            or align_t == "top" or align_t == "bottom" then
        bg_align = align_t
        suite_settings:saveSetting(BG_ALIGN_KEY, align_t)
    end

    -- 图片透明度跟着主题走：主题记着多少就用多少；旧格式主题没这个字段，
    -- 一律回 0，免得照片主题的透明度被带到纸色主题上。
    local trans = normalizeTransparency(theme.bg_image_transparency)
    if trans == nil then trans = 0 end
    bg_image_transparency = trans
    suite_settings:saveSetting(BG_IMAGE_TRANSPARENCY_KEY, trans)
    invalidateUiBgBase()   -- 主题可能连图一起换，底图也跟着丢

    -- 「透明」只在有背景图时才有意义：主题里没有图却记着透明（当年选图时
    -- 插件自动置的那份），切过来就退回主题自己的纸色，不然纸色主题也被穿空。
    if bg_color_mode == "custom" and bg_color_hex == "transparent"
            and (type(bg_image) ~= "string" or bg_image == "") then
        bg_color_mode = "theme"
        suite_settings:saveSetting(BG_COLOR_MODE_KEY, bg_color_mode)
    end

    local m = theme.margins
    if type(m) == "table" then
        local h, t, b = normalizeMargin(m.h), normalizeMargin(m.t), normalizeMargin(m.b)
        if h and t and b then
            margin_h, margin_t, margin_b = h, t, b
            suite_settings:saveSetting(MARGIN_H_KEY, h)
            suite_settings:saveSetting(MARGIN_T_KEY, t)
            suite_settings:saveSetting(MARGIN_B_KEY, b)
        end
    end
    safeFlush(suite_settings, "suite settings")

    self:refreshEffectiveMode()
    self:applyPageMode()
    self._last_margin_signature = nil  -- force a fresh layout on theme switch
    self:applyBackgroundImage()
    self:applyMargins()
    -- 排版三项（字体/字号/行距/字距）放在边距之后、全刷之前：边距已经触发过
    -- 一次重排，这里改字号会再要一次 UpdatePos，合并到最后这一次全刷里落地。
    if type(theme.typeset) == "table" then
        local ok_ts, err_ts = pcall(typeset.apply, theme.typeset, self)
        if not ok_ts then logger.warn("theme-suite: theme typeset apply failed:", err_ts) end
    end
    applyUnderlineColor(self)
    refreshAll()
    if not quiet then
        local hint = (theme.user and theme.snapshot ~= 1)
            and _("（旧格式主题：字段不全，建议删掉后重新保存一次）") or ""
        notify(T(_("已应用主题：%1"), theme.label or theme.key or _("未命名")) .. hint)
    end
end

-- ------------------------------------------------------- night mode patch --
-- Plugin methods do NOT receive broadcastEvent. Patch the actual handler so
-- our colors (via getCssText) and background image re-apply on day/night flip.
local original_toggle_night = DeviceListener.onToggleNightMode
function DeviceListener:onToggleNightMode()
    if original_toggle_night then original_toggle_night(self) end
    local instance = ThemeSuite.instance
    if instance and instance.ui and instance.ui.document then
        local ok, err = pcall(function()
            instance:applyBackgroundImage()
            refreshAll()
        end)
        if not ok then logger.warn("theme-suite: night toggle failed:", err) end
    end
end

-- ---------------------------------------------------------------- save UI --
function ThemeSuite:saveCurrentAsTheme()
    local dialog
    dialog = InputDialog:new{
        title = _("保存当前配色/背景图/边距为新主题"),
        input = _("我的主题"),
        input_type = "string",
        buttons = { {
            { text = _("取消"), callback = function() UIManager:close(dialog) end },
            { text = _("保存"), is_enter_default = true, callback = function()
                -- Only read + close inside the Button callback stack. Writing
                -- settings or showing a message here hard-crashes KOReader on
                -- some devices (Button:onTapSelectButton still uses `self`
                -- after callback returns).
                local name = dialog:getInputText()
                UIManager:close(dialog)
                if type(name) ~= "string" or name == "" then return end
                defer(function() self:commitNewTheme(name) end, "save theme")
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- ------------------------------------------- 排版（字体 / 字号 / 行距 / 字距）--
-- 这些值不在插件自己的设置里，真正的值在 ReaderFont 的 configurable 表和
-- 当前文档的 doc_settings 里（KOReader 本身按「书」记字号与行距）。所以快照
-- 只读当前文档的真实值；还原时也直接落在这张 configurable 上，不动全局默认
-- 字体的其它设置，避免把手动调好的阅读器界面一起改掉。
--   font_size         = 未缩放的档位数字（KOReader 内部再 Screen:scaleBySize）
--   line_spacing      = 行距百分比，100 = 默认
--   word_spacing      = 「字距」的 {最小%, 最大%}
--   font_base_weight  = 字重（400 = 常规）
--   font_hinting      = 字形微调（0 关闭 / 1 微调 / 2 全高微调…）
--   font_kerning      = 字偶间距（0 快 / 1 细 / 2 最好）
--   font_gamma        = 字体加黑档位
--   cjk_width_scaling = 中文宽度百分比
--   word_expansion    = 两端对齐时字间拉伸百分比上限
--   image_scaling     = 图片平滑缩放（true/false）
-- 赋给 applyTheme 前面前置声明的那个 local；这里若写 `local typeset = {}`
-- 会造出第二个同名变量，applyTheme 手里仍是个 nil。
typeset = {}

-- 键 → ReaderFont 的方法（原生菜单走的同一条路，clamp/缩放/重排都由它负责）
-- → 文档 setter（只在 ReaderFont 缺这个方法时兜底）。
typeset.ITEMS = {
    { "font_face", "onSetFont", "setFontFace" },
    { "font_size", "onSetFontSize", "setFontSize" },
    { "line_spacing", "onSetLineSpace", "setInterlineSpacePercent" },
    { "font_base_weight", "onSetFontBaseWeight", "setFontBaseWeight" },
    { "font_hinting", "onSetFontHinting", "setFontHinting" },
    { "font_kerning", "onSetFontKerning", "setFontKerning" },
    { "font_gamma", "onSetFontGamma", "setGammaIndex" },
    { "cjk_width_scaling", "onSetCJKWidthScaling", "setCJKWidthScaling" },
    { "word_expansion", "onSetWordExpansion", "setWordExpansion" },
}

-- 快照：读当前文档的真实排版值。
function typeset.snapshot(inst)
    inst = inst or ThemeSuite.instance
    local ui = inst and inst.ui
    local font = ui and ui.font
    local doc = ui and ui.document
    local cfg = doc and doc.configurable
    if not ui or not cfg then return nil end
    local snap = {}
    if font and type(font.font_face) == "string" and font.font_face ~= "" then
        snap.font_face = font.font_face
    elseif doc and type(doc.getFontFace) == "function" then
        local ok_face, face = pcall(doc.getFontFace, doc)
        if ok_face and type(face) == "string" and face ~= "" then snap.font_face = face end
    end
    for _i, item in ipairs(typeset.ITEMS) do
        local key = item[1]
        if key ~= "font_face" then
            local n = tonumber(cfg[key])
            if n and n > 0 then snap[key] = math.floor(n + 0.5) end
        end
    end
    local ws = cfg.word_spacing
    if type(ws) == "table" then
        local wmin, wmax = tonumber(ws[1]), tonumber(ws[2])
        if wmin and wmax then
            snap.word_spacing = { math.floor(wmin + 0.5), math.floor(wmax + 0.5) }
        end
    end
    if cfg.smooth_scaling ~= nil then
        snap.image_scaling = (cfg.smooth_scaling == 1 or cfg.smooth_scaling == true)
    end
    local any = snap.font_face or snap.image_scaling ~= nil or snap.word_spacing ~= nil
    if not any then
        for _i, item in ipairs(typeset.ITEMS) do
            if snap[item[1]] ~= nil then any = true; break end
        end
    end
    if not any then return nil end
    return snap
end

-- 还原：一律走 ReaderFont 自己的 onSetXxx —— 原生菜单点「字体 / 字号 / 行距」
-- 走的就是这条，clamp 范围、Screen:scaleBySize、重排全都由它负责；之前直接改
-- configurable 再调文档 setter，真机上字体会被后续重排盖回去。应用期间把
-- ReaderFont 那几条「字号已设置…」提示临时静音，结束后原样还原。
-- 字体不在本机字体表里时 onSetFont 静默无效，最后用快照对比记一条日志。
function typeset.apply(snap, inst)
    inst = inst or ThemeSuite.instance
    local ui = inst and inst.ui
    local font = ui and ui.font
    local doc = ui and ui.document
    local cfg = doc and doc.configurable
    if not ui or not doc or not cfg or type(snap) ~= "table" then return false end
    local before = typeset.snapshot(inst) or {}
    local Notification = package.loaded["ui/widget/notification"]
    if not Notification then
        local ok_req, mod = pcall(require, "ui/widget/notification")
        Notification = ok_req and mod or nil
    end
    local orig_notify = Notification and Notification.notify
    if orig_notify then Notification.notify = function() return end end
    local ok_run, err_run = pcall(function()
        for _i, item in ipairs(typeset.ITEMS) do
            local key, method, fallback = item[1], item[2], item[3]
            local value = snap[key]
            if value ~= nil and tostring(before[key]) ~= tostring(value) then
                if key == "font_face" then
                    if type(value) == "string" and value ~= "" then
                        if font and type(font[method]) == "function" then
                            font[method](font, value)
                        else
                            pcall(doc.setFontFace, doc, value)
                        end
                    end
                elseif font and type(font[method]) == "function" then
                    font[method](font, value)
                elseif type(doc[fallback]) == "function" then
                    cfg[key] = value
                    -- 文档层的 setFontSize 收的是已缩放像素，其余 setter 收原值
                    pcall(doc[fallback], doc,
                        key == "font_size" and Screen:scaleBySize(value) or value)
                end
            end
        end
        local ws = snap.word_spacing
        if type(ws) == "table" and tonumber(ws[1]) and tonumber(ws[2]) then
            local vals = { math.floor(tonumber(ws[1]) + 0.5), math.floor(tonumber(ws[2]) + 0.5) }
            local old = type(before.word_spacing) == "table" and before.word_spacing or {}
            if tostring(old[1]) ~= tostring(vals[1]) or tostring(old[2]) ~= tostring(vals[2]) then
                if font and type(font.onSetWordSpacing) == "function" then
                    font:onSetWordSpacing(vals)
                else
                    cfg.word_spacing = { vals[1], vals[2] }
                    pcall(doc.setWordSpacing, doc, vals)
                end
            end
        end
        if snap.image_scaling ~= nil and type(doc.setImageScaling) == "function" then
            local on = snap.image_scaling and true or false
            local cur = (cfg.smooth_scaling == 1 or cfg.smooth_scaling == true)
            if cur ~= on then
                cfg.smooth_scaling = on and 1 or 0
                pcall(doc.setImageScaling, doc, on)
            end
        end
    end)
    if orig_notify then Notification.notify = orig_notify end
    if not ok_run then
        logger.warn("theme-suite: theme typeset apply error:", tostring(err_run))
    end
    local after = typeset.snapshot(inst) or before
    -- 字体是「全局默认 + 每书覆盖」两层：两层都写，否则这本切过去了、下一本
    -- 开出来又变回旧字体。
    if after.font_face and after.font_face ~= before.font_face then
        local ds = ui.doc_settings
        if type(ds) == "table" and type(ds.saveSetting) == "function" then
            pcall(ds.saveSetting, ds, "font_face", after.font_face)
        end
        if type(G_reader_settings) == "table" then
            pcall(function()
                G_reader_settings:saveSetting("cre_font", after.font_face)
                safeFlush(G_reader_settings, "theme font")
            end)
        end
    elseif type(snap.font_face) == "string" and snap.font_face ~= ""
            and after.font_face ~= snap.font_face then
        logger.warn("theme-suite: theme font not in this device's font list:",
            snap.font_face)
    end
    local changed = false
    for k, v in pairs(after) do
        if type(v) == "table" then
            local b = type(before[k]) == "table" and before[k] or {}
            if tostring(b[1]) ~= tostring(v[1]) or tostring(b[2]) ~= tostring(v[2]) then
                changed = true
            end
        elseif tostring(before[k]) ~= tostring(v) then
            changed = true
        end
    end
    logger.info("theme-suite: theme typeset applied face=%s size=%s line=%s word=%s changed=%s",
        tostring(after.font_face), tostring(after.font_size), tostring(after.line_spacing),
        tostring(after.word_spacing and after.word_spacing[1]), tostring(changed))
    return changed
end

-- Runs on the NEXT UI tick, after the InputDialog is fully closed. Builds a
-- brand-new list instead of appending to savedThemes() (which is the live
-- suite_settings.data.themes table the menu may still be iterating).
function ThemeSuite:commitNewTheme(name)
    if type(name) ~= "string" or name == "" then return end
    if not margin_h or not margin_t or not margin_b then
        adoptCurrentMargins(self)
    end
    local day_set, night_set = activeColorSet("day"), activeColorSet("night")
    local function ulForScene(scene)
        if underline_mode == "off" then return nil end
        if underline_mode == "custom" then return underline_hex end
        local set = activeColorSet(scene)
        if underline_mode == "theme" then return normalizeHex(set.ul) end
        return stripAlpha(set.fg)
    end
    local list = copySavedThemeList()
    -- os.time() alone collides when two themes are saved in the same second;
    -- append a monotonically increasing suffix.
    local serial = #list + 1
    local key
    repeat
        key = "user_" .. tostring(os.time()) .. "_" .. tostring(serial)
        local clash = false
        for _i, t in ipairs(list) do
            if t.key == key then clash = true; break end
        end
        if not clash then break end
        serial = serial + 1
    until false
    -- 没图的主题不该记「透明」：那通常是选图时插件自动置上的，存进快照会
    -- 让纸色主题以后一切过来就变透明。
    local snap_bg_mode, snap_bg_hex = bg_color_mode, bg_color_hex
    if snap_bg_mode == "custom" and snap_bg_hex == "transparent"
            and (type(bg_image) ~= "string" or bg_image == "") then
        snap_bg_mode, snap_bg_hex = "theme", nil
    end
    local theme = {
        key = key,
        label = name,
        user = true,
        snapshot = 1,   -- full snapshot; records without it are legacy
        day = {
            bg = day_set.bg or "#FFFFFFFF",
            fg = day_set.fg or "#000000FF",
            ul = ulForScene("day"),
        },
        night = {
            bg = night_set.bg or "#000000FF",
            fg = night_set.fg or "#FFFFFFFF",
            ul = ulForScene("night"),
        },
        -- Every global mode switch that used to be left out of a saved theme.
        -- Without these, applying a theme only restored 4 of ~14 settings and
        -- the result depended on whatever state happened to be active.
        text_color_mode = text_color_mode,
        text_color_hex = text_color_hex,
        bg_color_mode = snap_bg_mode,
        bg_color_hex = snap_bg_hex,
        underline_mode = underline_mode,
        underline_hex = underline_hex,
        ui_bg_enabled = ui_bg_enabled,
        page_mode = page_mode,
        page_fit = page_fit,
        margin_mode = margin_mode,
        margins = { h = margin_h, t = margin_t, b = margin_b },
        bg_image = bg_image,
        bg_image_night = nil,
        bg_image_set = true,
        -- 图片透明度也进快照：换主题时按主题自己记的值还原（旧主题没这个
        -- 字段就回 0，不会把照片主题的淡度甩到纸色主题上）。
        bg_image_transparency = bg_image_transparency,
        -- 铺满方式 / 位置一并记下，切主题时图不会被换一种裁法。
        bg_fit = bg_fit,
        bg_align = bg_align,
        -- 字体 / 字号 / 行距 / 字距：只读当前文档的真实值，没有就不写这个字段，
        -- 旧主题（没这字段）切过来时保持你手上现在的排版不动。
        typeset = typeset.snapshot(self),
    }
    local snap_ts = theme.typeset
    logger.info("theme-suite: saved theme typeset face=%s size=%s line=%s word=%s",
        tostring(snap_ts and snap_ts.font_face), tostring(snap_ts and snap_ts.font_size),
        tostring(snap_ts and snap_ts.line_spacing),
        tostring(snap_ts and snap_ts.word_spacing and snap_ts.word_spacing[1]))
    list[#list + 1] = theme
    writeSavedThemes(list)
    notify(T(_("已保存主题「%1」"), name))
end

-- Deleting must not mutate the table that KOReader's menu is currently
-- holding: `savedThemes()` returns the live settings.data table, and menu
-- closures may still reference items inside it. Build a fresh list instead,
-- and never let a failure here take down the app.
function ThemeSuite:deleteTheme(theme)
    if type(theme) ~= "table" then return end
    local label = theme.label or theme.key or _("未命名")
    local ok, err = pcall(function()
        local old = savedThemes()
        local new_list = {}
        local removed = false
        for _i, item in ipairs(old) do
            if not removed and type(item) == "table" and
                (rawequal(item, theme)
                 or (item.key == theme.key and item.label == theme.label)) then
                removed = true  -- skip exactly one matching entry
            else
                new_list[#new_list + 1] = item
            end
        end
        if not removed then
            logger.warn("theme-suite: deleteTheme, theme not found:", label)
            return
        end
        writeSavedThemes(new_list)
    end)
    if not ok then
        logger.warn("theme-suite: deleteTheme failed:", err)
        return
    end
    pcall(notify, T(_("已删除主题「%1」"), label))
end

-- Confirm first, then delete on the NEXT UI tick so the ConfirmBox has closed
-- and the menu is no longer dispatching a callback. Doing the write from
-- inside ok_callback (i.e. inside the button's callback stack) is what makes
-- this path fragile on e-ink devices.
function ThemeSuite:confirmDeleteTheme(theme)
    if type(theme) ~= "table" then return end
    UIManager:show(ConfirmBox:new{
        text = T(_("删除主题「%1」？"), theme.label or theme.key or _("未命名")),
        ok_text = _("删除"),
        ok_callback = function()
            defer(function() self:deleteTheme(theme) end, "delete theme")
        end,
    })
end

-- --------------------------------------------------- bg image transparency --
-- 0 = 图原样，100 = 图完全看不见。只在「UI 层铺图」下可见（文字书模式 + 黑白屏）；
-- 彩墨屏走引擎原生绘制、漫画模式不铺图，两种情况下调了也看不到变化。
-- 改值只重建壁纸并重画，不做重排 —— 弹框还开着要立刻看到图的变化。
function ThemeSuite:previewBgTransparency(value)
    local v = normalizeTransparency(value)
    if not v then return end
    if v == bg_image_transparency then return end
    bg_image_transparency = v
    if not ui_bg_enabled then
        -- 彩墨屏（引擎自己画彩色图）每改一格都要重出一张整屏 PNG，太慢；
        -- 漫画模式压根不铺图。两种情况都只记值，等「应用」再落盘重画。
        return
    end
    invalidateUiBg()
    -- Coalesce: a drag fires far more events than an e-ink panel can show.
    -- One scheduled repaint per ~120 ms is enough to feel live, and the value
    -- read at paint time is always the newest one.
    if bg_trans_preview_timer then return end
    bg_trans_preview_timer = UIManager:scheduleIn(0.12, function()
        bg_trans_preview_timer = nil
        UIManager:setDirty("all", "ui")
    end)
end

function ThemeSuite:commitBgTransparency(value)
    local v = normalizeTransparency(value)
    if not v then return end
    if bg_trans_preview_timer then
        UIManager:unschedule(bg_trans_preview_timer)
        bg_trans_preview_timer = nil
    end
    bg_image_transparency = v
    suite_settings:saveSetting(BG_IMAGE_TRANSPARENCY_KEY, v)
    safeFlush(suite_settings, "suite settings")
    invalidateUiBg()
    if ui_bg_enabled then
        -- 重建一次再整屏全刷：滑块上的「ui」波形在 Kindle 上换了这么大一片
        -- 像素容易只是闪一下就回头，落盘这一步给个干净的全刷。
        if not ensureUiBg() then
            notify(_("背景图透明度已记下，但壁纸重建失败（图太大或缓存读不了），换一张小一点的图试试。"), 8)
            return
        end
        UIManager:setDirty("all", "full")
    else
        -- 彩墨屏：图是 crengine 画的，换新缓存后必须让它重排一次才会换成
        -- 新的图，refreshAll 里的 RedrawCurrentPage + 延迟重挂才会生效。
        self:applyBackgroundImage()
        refreshAll()
    end
    if type(bg_image) ~= "string" or bg_image == "" then
        notify(T(_("背景图透明度已记下：%1%（还没选背景图，选了就按这个值铺）"),
            tostring(v)), 5)
    elseif self:effectivePageMode() == "comic" then
        notify(T(_("背景图透明度已记下：%1%——漫画模式下不铺背景图，所以看不到效果；切回文字书就有。"),
            tostring(v)), 6)
    elseif color_eink_enabled then
        notify(T(_("背景图透明度：%1%（彩墨屏走引擎原生铺图，已重出彩色缓存）。"),
            tostring(v)), 8)
    else
        notify(T(_("背景图透明度：%1%（黑白屏 UI 层，已重建壁纸并全刷）"), tostring(v)), 5)
    end
end

-- 铺满方式 / 位置：只重建壁纸缓存并重画，不做重排。
function ThemeSuite:setBgFit(mode)
    if mode ~= "fit" and mode ~= "stretch" and mode ~= "crop" then return end
    if bg_fit == mode then return end
    bg_fit = mode
    suite_settings:saveSetting(BG_FIT_KEY, mode)
    safeFlush(suite_settings, "suite settings")
    -- 铺满方式换了＝缓存 PNG 换了，底图必须一起丢掉，只丢合成层会留着旧构图。
    invalidateUiBgBase()
    if ui_bg_enabled then
        UIManager:setDirty("all", "ui")
    else
        -- 彩墨屏：图是 crengine 画的，缓存名带了铺满方式，重出新缓存后必须
        -- 重新交给引擎并让它重画一次，否则屏幕上还是旧的那张。
        self:applyBackgroundImage()
        refreshAll()
    end
end

function ThemeSuite:setBgAlign(align)
    if align ~= "center" and align ~= "left" and align ~= "right"
        and align ~= "top" and align ~= "bottom" then
        return
    end
    if bg_align == align then return end
    bg_align = align
    suite_settings:saveSetting(BG_ALIGN_KEY, align)
    safeFlush(suite_settings, "suite settings")
    invalidateUiBgBase()
    if ui_bg_enabled then
        UIManager:setDirty("all", "ui")
    else
        self:applyBackgroundImage()
        refreshAll()
    end
end

function ThemeSuite:showBgTransparencyBlocks()
    if not ok_alphablocks or type(AlphaBlocksWidget) ~= "table" then
        notify(_("方块透明度控件不可用（themesuite_alphablocks.lua 缺失或加载失败），请检查插件文件是否完整。"))
        return
    end
    local ok, widget = pcall(function()
        return AlphaBlocksWidget:new{
            value = bg_image_transparency,
            on_change = function(v) self:previewBgTransparency(v) end,
            on_apply = function(v)
                defer(function() self:commitBgTransparency(v) end,
                    "apply bg transparency")
            end,
            on_cancel = function(v)
                defer(function() self:previewBgTransparency(v) end,
                    "cancel bg transparency")
            end,
        }
    end)
    if not ok or not widget then
        notify(T(_("方块透明度控件初始化失败：%1"), tostring(widget)))
        return
    end
    UIManager:show(widget)
end

function ThemeSuite:chooseBackgroundImage()
    local key = BG_IMAGE_KEY
    local current_path = suite_settings:readSetting(key)
    local filter = function(filename)
        local ext = filename:match("%.(%w+)$")
        if not ext then return false end
        ext = ext:lower()
        return ext == "png" or ext == "jpg" or ext == "jpeg"
            or ext == "webp" or ext == "bmp" or ext == "gif"
    end
    filemanagerutil.showChooseDialog(
        _("选择背景图"),
        function(path)
            if not path then return end
            defer(function()
                -- 一律顺手把背景色改成「透明」：CSS 底色压在背景图上层，底色不透明
                -- 时图根本看不见，每次选完图还得再去配色里手动勾一遍。
                -- bg 的自定义色是日夜共用一份，所以夜里也一样透出来。
                local forced_transparent = not (bg_color_mode == "custom"
                    and bg_color_hex == "transparent")
                if forced_transparent then
                    bg_color_mode, bg_color_hex = "custom", "transparent"
                    suite_settings:saveSetting(BG_COLOR_MODE_KEY, "custom")
                    suite_settings:saveSetting(BG_COLOR_HEX_KEY, "transparent")
                end
                suite_settings:saveSetting(key, path)
                safeFlush(suite_settings, "suite settings")
                bg_image = path
                syncMarginsToTheme()  -- keep the current theme's bg image in sync
                self:applyBackgroundImage()
                refreshAll()
                local name = path:match("([^/]+)$") or path
                if self:effectivePageMode() == "comic" and not comic_keep_bg then
                    -- Don't leave the user staring at an apparently broken picker.
                    UIManager:show(InfoMessage:new{
                        text = _("已保存背景图，背景色已设为「透明」。但当前没勾「文字书模式」（漫画模式），漫画下不铺背景图，所以这本漫画上看不到它。勾选「文字书模式」即可显示（留白也会重新露出花纹）。"),
                        timeout = 12,
                    })
                elseif forced_transparent then
                    notify(T(_("已设置背景图：%1，背景色已设为「透明」"), name), 5)
                else
                    notify(T(_("已设置背景图：%1"), name))
                end
            end, "choose background image")
        end,
        current_path, nil, filter)
end

-- ------------------------------------------------------ color menu (fg/bg) --
local COLOR_ACCESS = {
    text = {
        get_mode = function() return text_color_mode end,
        set_mode = function(v) text_color_mode = v end,
        get_hex = function() return text_color_hex end,
        set_hex = function(v) text_color_hex = v end,
        mode_key = TEXT_COLOR_MODE_KEY, hex_key = TEXT_COLOR_HEX_KEY,
        title = _("字体颜色（#RRGGBB 或 #RRGGBBAA）"),
    },
    bg = {
        get_mode = function() return bg_color_mode end,
        set_mode = function(v) bg_color_mode = v end,
        get_hex = function() return bg_color_hex end,
        set_hex = function(v) bg_color_hex = v end,
        mode_key = BG_COLOR_MODE_KEY, hex_key = BG_COLOR_HEX_KEY,
        title = _("背景色（#RRGGBB 或 #RRGGBBAA）"),
    },
}

function ThemeSuite:setColorMode(kind, mode)
    local a = COLOR_ACCESS[kind]
    a.set_mode(mode)
    suite_settings:saveSetting(a.mode_key, mode)
    safeFlush(suite_settings, "suite settings")
    applyUnderlineColor(self) -- follow_font may need a new color
    refreshAll()
end

function ThemeSuite:setColorHex(kind, hex)
    local a = COLOR_ACCESS[kind]
    hex = normalizeCssHex(hex)
    if not hex then return end
    a.set_hex(hex)
    a.set_mode("custom")
    suite_settings:saveSetting(a.hex_key, hex)
    suite_settings:saveSetting(a.mode_key, "custom")
    safeFlush(suite_settings, "suite settings")
    applyUnderlineColor(self)
    refreshAll()
end

function ThemeSuite:showColorInput(kind, touchmenu_instance)
    local a = COLOR_ACCESS[kind]
    local dialog
    dialog = InputDialog:new{
        title = a.title,
        input = a.get_hex() or "#0066FF59",
        input_type = "string",
        buttons = { {
            { text = _("取消"), callback = function() UIManager:close(dialog) end },
            { text = _("保存"), is_enter_default = true, callback = function()
                local hex = normalizeCssHex(dialog:getInputText())
                if not hex then
                    defer(function()
                        notify(_("颜色无效，请用 #RRGGBB、#RRGGBBAA 或 transparent。"))
                    end, "invalid color notice")
                    return
                end
                UIManager:close(dialog)
                defer(function()
                    self:setColorHex(kind, hex)
                    refreshMenuItem(touchmenu_instance)
                end, "set color")
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function ThemeSuite:buildColorMenu(kind)
    local a = COLOR_ACCESS[kind]
    local items = {
        {
            text = _("使用主题预设色"), radio = true,
            checked_func = function() return a.get_mode() == "theme" end,
            check_callback_updates_menu = true,
            callback = function(touchmenu_instance)
                self:setColorMode(kind, "theme")
                refreshMenuItem(touchmenu_instance)
            end,
        },
        {
            text = _("自定义颜色"), radio = true,
            checked_func = function() return a.get_mode() == "custom" end,
            check_callback_updates_menu = true,
            callback = function(touchmenu_instance)
                self:setColorMode(kind, "custom")
                refreshMenuItem(touchmenu_instance)
            end,
        },
        {
            text_func = function()
                if a.get_mode() ~= "custom" then
                    return T(_("当前：%1"), _("（跟随主题）"))
                end
                return T(_("当前：%1"), a.get_hex() or _("（无）"))
            end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                self:showColorInput(kind, touchmenu_instance)
            end,
        },
        {
            text = _("预设色板（统一色卡组）"),
            sub_item_table_func = function()
                return paletteMenu(COLOR_PRESET_GROUPS, function(hex)
                    self:setColorHex(kind, hex)
                end, "set color from palette")
            end,
        },
    }
    if kind == "bg" then
        items[#items + 1] = {
            text = _("透明（只显示背景图）"),
            checked_func = function()
                return a.get_mode() == "custom" and a.get_hex() == "transparent"
            end,
            check_callback_updates_menu = true,
            callback = function(tm)
                self:setColorHex(kind, "transparent")
                refreshMenuItem(tm)
            end,
        }
    end
    return items
end

-- --------------------------------------------------------- margin menu --
local MARGIN_ACCESS = {
    h = { key = MARGIN_H_KEY, label = _("左右边距"),
          get = function() return margin_h end,
          set = function(v) margin_h = v end },
    t = { key = MARGIN_T_KEY, label = _("上边距"),
          get = function() return margin_t end,
          set = function(v) margin_t = v end },
    b = { key = MARGIN_B_KEY, label = _("下边距"),
          get = function() return margin_b end,
          set = function(v) margin_b = v end },
}

function ThemeSuite:setMargin(kind, value)
    local a = MARGIN_ACCESS[kind]
    if not a then return end
    local v = normalizeMargin(value)
    if not v then return end
    -- First use: make sure the other two values exist rather than nil.
    if not margin_h or not margin_t or not margin_b then adoptCurrentMargins(self) end
    a.set(v)
    suite_settings:saveSetting(a.key, v)
    self:applyMargins()      -- update KOReader's native values first
    syncMarginsToTheme()     -- then record the REAL values into the theme
    refreshAll()
end

function ThemeSuite:setAllMargins(value)
    local v = normalizeMargin(value)
    if not v then return end
    if not margin_h or not margin_t or not margin_b then adoptCurrentMargins(self) end
    margin_h, margin_t, margin_b = v, v, v
    suite_settings:saveSetting(MARGIN_H_KEY, v)
    suite_settings:saveSetting(MARGIN_T_KEY, v)
    suite_settings:saveSetting(MARGIN_B_KEY, v)
    self:applyMargins()
    syncMarginsToTheme()
    refreshAll()
end

function ThemeSuite:showMarginBlocks()
    if not ok_marginblocks or type(MarginBlocksWidget) ~= "table" then
        notify(_("方块边距控件不可用（themesuite_marginblocks.lua 缺失或加载失败），请检查插件文件是否完整。"))
        return
    end
    local h, t, b = nativeMargins(self)
    local initial = {
        h = h or margin_h or 0,
        t = t or margin_t or 0,
        b = b or margin_b or 0,
    }
    local ok, widget = pcall(function()
        return MarginBlocksWidget:new{
            values = initial,
            apply_callback = function(values)
                defer(function() self:setAllThreeMargins(values) end,
                    "apply margin blocks")
            end,
        }
    end)
    if not ok or not widget then
        notify(T(_("方块边距控件初始化失败：%1"), tostring(widget)))
        return
    end
    UIManager:show(widget)
end

function ThemeSuite:setAllThreeMargins(values)
    if type(values) ~= "table" then return end
    local h = normalizeMargin(values.h)
    local t = normalizeMargin(values.t)
    local b = normalizeMargin(values.b)
    if not h or not t or not b then return end
    margin_h, margin_t, margin_b = h, t, b
    suite_settings:saveSetting(MARGIN_H_KEY, h)
    suite_settings:saveSetting(MARGIN_T_KEY, t)
    suite_settings:saveSetting(MARGIN_B_KEY, b)
    safeFlush(suite_settings, "suite settings")
    self:applyMargins()
    syncMarginsToTheme()
    refreshAll()
    notify(T(_("边距已应用：左右 %1 / 上 %2 / 下 %3"), tostring(h), tostring(t), tostring(b)))
end

function ThemeSuite:setMarginMode(mode)
    margin_mode = (mode == "off") and "off" or "theme"
    suite_settings:saveSetting(MARGIN_MODE_KEY, margin_mode)
    safeFlush(suite_settings, "suite settings")
    if margin_mode == "theme" then
        self:applyMargins()
        refreshAll()
    end
end

-- Re-read KOReader's own margins (useful after changing them in its menu).
function ThemeSuite:adoptMargins(touchmenu_instance)
    if adoptCurrentMargins(self) then
        syncMarginsToTheme()
        self:applyMargins()
        refreshAll()
        notify(_("已读取 KOReader 当前边距"))
    else
        notify(_("当前没有打开可重排文档，无法读取边距"))
    end
    refreshMenuItem(touchmenu_instance)
end

function ThemeSuite:buildMarginMenu()
    return {
        {
            text = _("方块选择（0–400，每格 10，点数字精确输入）"),
            callback = function() self:showMarginBlocks() end,
        },
        {
            text = _("三项统一设为…"),
            callback = function(touchmenu_instance)
                local spin
                spin = SpinWidget:new{
                    title_text = T(_("三项统一设为（0–%1）"), MARGIN_MAX),
                    value = margin_h or 0,
                    value_min = MARGIN_MIN,
                    value_max = MARGIN_MAX,
                    value_step = MARGIN_STEP,
                    value_hold_step = MARGIN_HOLD_STEP,
                    callback = function(widget)
                        local value = widget.value
                        defer(function()
                            self:setAllMargins(value)
                            refreshMenuItem(touchmenu_instance)
                        end, "set all margins")
                    end,
                }
                UIManager:show(spin)
            end,
        },
        {
            text = _("读取 KOReader 当前边距"),
            callback = function(touchmenu_instance)
                self:adoptMargins(touchmenu_instance)
            end,
        },
        {
            text = _("不管理边距（交还原版）"),
            radio = true,
            checked_func = function() return margin_mode == "off" end,
            check_callback_updates_menu = true,
            callback = function(touchmenu_instance)
                self:setMarginMode(margin_mode == "off" and "theme" or "off")
                refreshMenuItem(touchmenu_instance)
            end,
        },
    }
end

-- ------------------------------------------------------- underline menu --
function ThemeSuite:setUnderlineMode(mode)
    underline_mode = mode
    suite_settings:saveSetting(UNDERLINE_MODE_KEY, mode)
    safeFlush(suite_settings, "suite settings")
    applyUnderlineColor(self)
    refreshAll()
end

function ThemeSuite:setUnderlineHex(hex)
    hex = normalizeHex(hex)
    if not hex then return end
    underline_hex = hex
    underline_mode = "custom"
    suite_settings:saveSetting(UNDERLINE_HEX_KEY, hex)
    suite_settings:saveSetting(UNDERLINE_MODE_KEY, underline_mode)
    safeFlush(suite_settings, "suite settings")
    applyUnderlineColor(self)
    refreshAll()
end

function ThemeSuite:showUnderlineHexInput(touchmenu_instance)
    local dialog
    dialog = InputDialog:new{
        title = _("下划线颜色（#RRGGBB）"),
        input = underline_hex or "#458891",
        input_type = "string",
        buttons = { {
            { text = _("取消"), callback = function() UIManager:close(dialog) end },
            { text = _("保存"), is_enter_default = true, callback = function()
                local hex = normalizeHex(dialog:getInputText())
                if not hex then
                    defer(function()
                        notify(_("颜色无效，请使用 #RRGGBB 格式。"))
                    end, "invalid underline color notice")
                    return
                end
                UIManager:close(dialog)
                defer(function()
                    self:setUnderlineHex(hex)
                    refreshMenuItem(touchmenu_instance)
                end, "set underline color")
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- ---------------------------------------------------------- page mode menu --
function ThemeSuite:setPageMode(mode)
    if mode ~= "text" and mode ~= "comic" then return end
    if mode == page_mode then return end
    page_mode = mode
    suite_settings:saveSetting(PAGE_MODE_KEY, mode)
    ui_bg_enabled = deriveUiBgEnabled()
    suite_settings:saveSetting(UI_BG_KEY, ui_bg_enabled)
    safeFlush(suite_settings, "suite settings")
    -- Pure state (no C call): truthful for any getCssText / sync happening
    -- between this callback and the deferred engine work.
    self:refreshEffectiveMode()
    defer(function()
        self:applyPageMode()
        -- Force a fresh layout: in "text" this restores margin_h/t/b after
        -- comic's runtime 0, in "comic" it applies the runtime 0 margins.
        self._last_margin_signature = nil
        self:applyMargins()
        -- Native margins now really match the mode. In comic,
        -- syncMarginsToTheme() deliberately skips adoption, so the text-book
        -- margins survive; in text, adoption simply confirms what we restored.
        syncMarginsToTheme()
        self:applyBackgroundImage()
        refreshAll()
    end, "set page mode")
end

-- ------------------------------------------------------------------- init --
function ThemeSuite:init()
    ThemeSuite.instance = self
    self.ui.menu:registerToMainMenu(self)
    pcall(sweepCacheDir)
    installUnderlinePatch()
    installUiLayerHooks()
    installFixedBgRefreshHook()
    -- Apply the saved background once the reader is ready.
    self:onReaderReady()
end

function ThemeSuite:onReaderReady()
    -- Idempotent: retry in case pagegrid wasn't on package.path during init.
    installUnderlinePatch()
    -- init() calls this while ReaderUI is still being built; touching
    -- per-document C APIs synchronously here is unsafe. Defer everything.
    defer(function()
        if not self.ui or not self.ui.document then return end
        installUiLayerHooks(self.ui.document)
        installFixedBgRefreshHook()
        self:refreshEffectiveMode()
        self:applyPageMode()
        self:applyBackgroundImage()
        if page_mode == "text" and margin_h and margin_t and margin_b
            and (margin_h > 0 or margin_t > 0 or margin_b > 0) then
            local nh, nt, nb = nativeMargins(self)
            if nh == 0 and nt == 0 and nb == 0 then
                self._last_margin_signature = nil
                self:applyMargins()
            end
        end
        syncFromNativeMargins(self)
    end, "reader ready apply")
end

local function inlineColorSupported()
    local ok, TextWidget = pcall(require, "ui/widget/textwidget")
    if not ok or type(TextWidget) ~= "table" then return false end
    local fn = rawget(TextWidget, "updateSize")
    if type(fn) ~= "function" then return false end
    local ok_dump, dump = pcall(string.dump, fn)
    return ok_dump and type(dump) == "string"
        and (dump:find("_color_segments", 1, true)
            or dump:find("_text_unstripped", 1, true)) ~= nil
end
local INLINE_COLOR = inlineColorSupported()

local function themeLabel(theme, index, preset)
    local label = theme.label
    if type(label) ~= "string" or label == "" then label = theme.key end
    if type(label) ~= "string" or label == "" then label = _("（未命名主题）") end
    local suffix = ""
    if theme.user then
        if theme.snapshot ~= 1 then
            suffix = _(" ·旧")
        elseif type(theme.typeset) ~= "table" then
            -- 存的时候没读到排版（旧版保存的主题）：切过来不动字体字号
            suffix = _(" ·无排版")
        end
    end
    if preset and not theme.user then
        local fg = theme.day and theme.day.fg
        if INLINE_COLOR and type(fg) == "string"
            and fg:match("^#%x%x%x%x%x%x$") then
            return T(_("%1. §%2 %3§r"), tostring(index), fg:lower(), label)
        end
        if theme.fg_note and theme.bg_note then
            return T(_("%1. %2（%3·%4）"), tostring(index), label,
                theme.fg_note, theme.bg_note)
        end
    end
    return T(_("%1. %2%3"), tostring(index), label, suffix)
end

local function themeHelpText(theme, deletable)
    local gesture = deletable and _("长按可删除此主题") or _("预设主题不可删除")
    local d, n = theme.day, theme.night
    if not deletable and type(d) == "table" and type(n) == "table" then
        return T(_("点击应用；%1\n白天：字色 %2 / 底色 %3\n夜间：字色 %4 / 底色 %5"),
            gesture, tostring(d.fg), tostring(d.bg), tostring(n.fg), tostring(n.bg))
    end
    -- 「我的主题」把排版一并记下了就一起报出来，方便分辨哪套是带字体/字号的。
    local ts = theme.typeset
    local extra = ""
    if type(ts) == "table" then
        local bits = {}
        if ts.font_face then bits[#bits + 1] = _("字体 ") .. tostring(ts.font_face) end
        if ts.font_base_weight then bits[#bits + 1] = _("字重 ") .. tostring(ts.font_base_weight) end
        if ts.font_size then bits[#bits + 1] = _("字号 ") .. tostring(ts.font_size) end
        if ts.line_spacing then bits[#bits + 1] = _("行距 ") .. tostring(ts.line_spacing) .. "%" end
        if type(ts.word_spacing) == "table" and ts.word_spacing[1] and ts.word_spacing[2] then
            bits[#bits + 1] = _("字距 ") .. tostring(ts.word_spacing[1])
                .. "–" .. tostring(ts.word_spacing[2]) .. "%"
        end
        if #bits > 0 then
            extra = "\n" .. _("排版：") .. table.concat(bits, " / ")
        end
    end
    return T(_("点击应用；%1"), gesture) .. extra
end

function ThemeSuite:buildThemeMenu(themes, deletable)
    local items = {}
    -- Filter out foreign / half-written records instead of showing them as
    -- "（未命名主题）" rows that do nothing when tapped.
    local valid, skipped = {}, 0
    for _i, theme in ipairs(themes) do
        if isValidTheme(theme) then
            valid[#valid + 1] = theme
        else
            skipped = skipped + 1
        end
    end
    local header
    if not deletable then
        header = INLINE_COLOR
            and T(_("共 %1 套预设 · 点选即应用（标题色即字体色预览）"), tostring(#valid))
            or T(_("共 %1 套预设 · 点选即应用（括号内为字色/底色）"), tostring(#valid))
    else
        header = T(_("共 %1 套主题 · 点击应用 / 长按删除主题"), tostring(#valid))
    end
    items[#items + 1] = { text = header, enabled = false }
    if skipped > 0 then
        items[#items + 1] = {
            text = T(_("已忽略 %1 项无效主题数据"), tostring(skipped)),
            enabled = false,
        }
    end
    for _i, theme in ipairs(valid) do
        local index = _i
        items[#items + 1] = {
            text_func = function() return themeLabel(theme, index, not deletable) end,
            keep_menu_open = true,
            radio = true,
            checked_func = function()
                return theme.key ~= nil and current.key == theme.key
            end,
            check_callback_updates_menu = true,
            callback = function(tm)
                defer(function()
                    self:applyTheme(theme)
                    refreshMenuItem(tm)
                end, "apply theme")
            end,
            hold_callback = deletable and function()
                self:confirmDeleteTheme(theme)
            end or nil,
            help_text = themeHelpText(theme, deletable),
        }
    end
    if #valid == 0 then
        items[#items + 1] = { text = _("（暂无）"), enabled = false }
    end
    return items
end

-- Wrap submenu builders so a Lua error shows a readable line instead of an
-- apparently empty menu (or an uncaught error exiting KOReader).
local function safeThemeMenu(builder, self, themes, deletable)
    local ok, res = pcall(builder, self, themes, deletable)
    if ok and type(res) == "table" and #res > 0 then return res end
    return { { text = T(_("主题列表生成失败：%1"), tostring(res)), enabled = false } }
end


-- Restore the look the plugin has on a fresh install: first built-in theme
-- (黑白·常规), no wallpaper, no custom colours, no underline override,
-- default page mode. Saved ("我的主题") themes are kept.
function ThemeSuite:confirmResetToDefaults()
    UIManager:show(ConfirmBox:new{
        text = _("重置为默认设置？\n\n当前主题回到「黑白·常规」，清除背景图（含图片透明度）、字体色/背景色自定义、下划线色自定义、页面模式与边距覆盖；页面模式回到「文字书」，彩墨屏开关一并清掉。同时删除插件写入 KOReader 原生设置的 cre_background_image，避免关插件后背景残留。\n\n⚠️ 关闭或禁用插件前请务必先执行一次本重置。「我的主题」里保存的主题不会删除。"),
        ok_text = _("重置"),
        ok_callback = function()
            defer(function() self:resetToDefaults() end, "reset to defaults")
        end,
    })
end

function ThemeSuite:resetToDefaults()
    -- If comic mode took over "Overlap status bar", put it back BEFORE
    -- clearing the key that remembers the original native value.
    pcall(self.applyStatusBarOverlap, self, false)
    for _i, key in ipairs(RESETTABLE_KEYS) do
        suite_settings:saveSetting(key, nil)
    end
    suite_settings:saveSetting(CURRENT_THEME_KEY, cloneTheme(presets[1]))
    safeFlush(suite_settings, "suite settings")
    loadState()
    -- Clear the native key we own too, otherwise the next opened book would
    -- re-tile the old wallpaper through CreDocument:init().
    nativeBgSetting(nil)
    self._last_margin_signature = nil
    self:refreshEffectiveMode()
    self:applyPageMode()
    self:applyBackgroundImage()
    self:applyMargins()
    applyUnderlineColor(self)
    refreshAll()
    notify(_("已重置为默认设置：黑白·常规；自定义配色、背景图、页面模式已清除，原生背景图设置也已回收（「我的主题」保留）。"), 6)
end

function ThemeSuite:addToMainMenu(menu_items)
    menu_items.theme_suite = {
        -- Display name only; the folder must stay theme-suite.koplugin because
        -- KOReader registers plugins by directory name.
        text = _("阅读背景"),
        -- "tools" is the short tab, so the entry stays easy to reach.
        sorting_hint = "tools",
        sub_item_table = {
            {
                -- First, because disabling the plugin does NOT revoke the state
                -- it mirrored into KOReader's own settings.
                text = _("重置为默认设置…（关插件前请重置）"),
                callback = function() self:confirmResetToDefaults() end,
                help_text = _("关闭或禁用插件前请先执行一次：把背景图、边距从 KOReader 原生设置里回收，并恢复「黑白·常规」。「我的主题」不会被删除。"),
            },
            {
                -- The everyday action, still one tap away. The version sits in
                -- the label so a bug report can say which build is installed.
                text = _("预设主题 v1.5.11-bg"),
                sub_item_table_func = function()
                    return safeThemeMenu(self.buildThemeMenu, self, presets, false)
                end,
            },
            {
                -- Tap a theme to apply it, long-press to delete it; saving the
                -- current look sits at the bottom of the same list.
                text = _("我的主题"),
                sub_item_table_func = function()
                    local items = safeThemeMenu(self.buildThemeMenu, self, savedThemes(), true)
                    items[#items + 1] = {
                        text = _("保存当前设置为新主题"),
                        separator = true,
                        help_text = _("整套外观一次存下，点哪套就整套套用（按最后一次点击生效，不做叠加）：\n· 排版：字体、字重、字号、行距、字距、中文宽度、字形微调 / 字偶间距、字体加黑、两端对齐拉伸上限、图片平滑缩放\n· 配色：字色 / 底色（含自定义与透明）、下划线颜色与模式\n· 背景图：图片、图片透明度、铺满方式、位置\n· 版式：上/下/左边距、页面模式（文字书 / 漫画）\n切回这套主题时按它自己记的值逐项还原；旧主题没记过的项（例如字体）会保持你当前设置不动。"),
                        callback = function() self:saveCurrentAsTheme() end,
                    }
                    return items
                end,
            },
            {
                text = _("配色"),
                sub_item_table = {
                    {
                        text = _("字体颜色"),
                        sub_item_table = self:buildColorMenu("text"),
                    },
                    {
                        -- The non-obvious dependency stays in the label.
                        text = _("背景色（选背景图时会自动置透明）"),
                        sub_item_table = self:buildColorMenu("bg"),
                    },
                    {
                        text = _("下划线颜色"),
                        sub_item_table = {
                            {
                                text = _("跟随字体颜色"),
                                radio = true,
                                checked_func = function()
                                    return underline_mode == "follow_font"
                                end,
                                check_callback_updates_menu = true,
                                callback = function(tm)
                                    self:setUnderlineMode("follow_font")
                                    refreshMenuItem(tm)
                                end,
                            },
                            {
                                text = _("使用主题预设色"),
                                radio = true,
                                checked_func = function()
                                    return underline_mode == "theme"
                                end,
                                check_callback_updates_menu = true,
                                callback = function(tm)
                                    self:setUnderlineMode("theme")
                                    refreshMenuItem(tm)
                                end,
                            },
                            {
                                text = _("自定义颜色"),
                                radio = true,
                                checked_func = function()
                                    return underline_mode == "custom"
                                end,
                                check_callback_updates_menu = true,
                                callback = function(tm)
                                    self:setUnderlineMode("custom")
                                    refreshMenuItem(tm)
                                end,
                            },
                            {
                                text = _("关闭下划线改色（回原版灰度）"),
                                radio = true,
                                checked_func = function()
                                    return underline_mode == "off"
                                end,
                                check_callback_updates_menu = true,
                                callback = function(tm)
                                    self:setUnderlineMode("off")
                                    refreshMenuItem(tm)
                                end,
                            },
                            {
                                text_func = function()
                                    return T(_("当前：%1"),
                                        currentUnderlineHex() or _("（原版灰度）"))
                                end,
                                keep_menu_open = true,
                                callback = function(touchmenu_instance)
                                    self:showUnderlineHexInput(touchmenu_instance)
                                end,
                            },
                            {
                                text = _("预设色板（统一色卡组）"),
                                sub_item_table_func = function()
                                    return paletteMenu(COLOR_PRESET_GROUPS,
                                        function(hex) self:setUnderlineHex(hex) end,
                                        "set underline from palette")
                                end,
                            },
                        },
                    },
                },
            },
            {
                -- Day and night share one image -> only two actions needed.
                text = _("背景图"),
                sub_item_table = {
                    {
                        text = _("选择背景图…"),
                        callback = function() self:chooseBackgroundImage() end,
                        help_text = _("选好图会自动把「配色 → 背景色」设成「透明（只显示背景图）」——底色压在图上，不透明就看不见图。之后想压一层淡色，再去配色里改（可填半透明 #RRGGBBAA）。白天夜间共用一张图。"),
                    },
                    {
                        text = _("清除背景图"),
                        callback = function()
                            defer(function()
                                suite_settings:saveSetting(BG_IMAGE_KEY, nil)
                                suite_settings:saveSetting(BG_IMAGE_NIGHT_KEY, nil)
                                bg_image = nil
                                bg_image_night = nil
                                safeFlush(suite_settings, "suite settings")
                                syncMarginsToTheme()
                                self:applyBackgroundImage()
                                refreshAll()
                                notify(_("已清除背景图"))
                            end, "clear bg image")
                        end,
                    },
                    {
                        text_func = function()
                            return T(_("图片透明度（%1%）"),
                                tostring(bg_image_transparency))
                        end,
                        callback = function() self:showBgTransparencyBlocks() end,
                        help_text = _("方块 0–100，每格 5，−/＋ 也是 5，点标题数字可精确输入。黑白屏：拖动时书页立刻跟着变（弹框可拖动，挪开就能看底下的图），只有点「应用」才保存。彩墨屏：图由引擎自己画，拖动时不预览，点「应用」后重出一张按透明度淡过的彩色缓存（可能要翻一页或全刷一次才看到）。漫画模式不铺背景图，调了也看不到。0% = 图原样，100% = 图完全看不见。"),
                    },
                    {
                        text = _("铺满方式"),
                        sub_item_table = {
                            {
                                text = _("裁剪铺满（保持比例填满，默认）"),
                                radio = true,
                                checked_func = function() return bg_fit == "crop" end,
                                check_callback_updates_menu = true,
                                callback = function(tm)
                                    self:setBgFit("crop")
                                    refreshMenuItem(tm)
                                end,
                            },
                            {
                                text = _("适应（整张可见，留白处是页底色）"),
                                radio = true,
                                checked_func = function() return bg_fit == "fit" end,
                                check_callback_updates_menu = true,
                                callback = function(tm)
                                    self:setBgFit("fit")
                                    refreshMenuItem(tm)
                                end,
                            },
                            {
                                text = _("拉伸铺满（会变形）"),
                                radio = true,
                                checked_func = function() return bg_fit == "stretch" end,
                                check_callback_updates_menu = true,
                                callback = function(tm)
                                    self:setBgFit("stretch")
                                    refreshMenuItem(tm)
                                end,
                            },
                        },
                        help_text = _("裁剪（默认）：等比放大到填满整屏，多出来的部分按「位置」裁掉，不留白、不变形。适应：等比缩到整张都看得见，空出来的地方黑白屏是页底色、不填任何颜色（彩墨屏下留白是白色）。拉伸：强行拉成整屏、比例会变。竖排/横排各按当前屏幕重新算，转机器后自动跟着文字方向重排。黑白屏走 UI 层铺图、彩墨屏把裁剪/摆位烘进彩色缓存再交给引擎，两条路都生效；漫画模式不铺图。"),
                    },
                    {
                        text = _("位置（适应/裁剪时看得见）"),
                        sub_item_table = {
                            {
                                text = _("居中（默认）"),
                                radio = true,
                                checked_func = function() return bg_align == "center" end,
                                check_callback_updates_menu = true,
                                callback = function(tm)
                                    self:setBgAlign("center")
                                    refreshMenuItem(tm)
                                end,
                            },
                            {
                                text = _("左"),
                                radio = true,
                                checked_func = function() return bg_align == "left" end,
                                check_callback_updates_menu = true,
                                callback = function(tm)
                                    self:setBgAlign("left")
                                    refreshMenuItem(tm)
                                end,
                            },
                            {
                                text = _("右"),
                                radio = true,
                                checked_func = function() return bg_align == "right" end,
                                check_callback_updates_menu = true,
                                callback = function(tm)
                                    self:setBgAlign("right")
                                    refreshMenuItem(tm)
                                end,
                            },
                            {
                                text = _("上"),
                                radio = true,
                                checked_func = function() return bg_align == "top" end,
                                check_callback_updates_menu = true,
                                callback = function(tm)
                                    self:setBgAlign("top")
                                    refreshMenuItem(tm)
                                end,
                            },
                            {
                                text = _("下"),
                                radio = true,
                                checked_func = function() return bg_align == "bottom" end,
                                check_callback_updates_menu = true,
                                callback = function(tm)
                                    self:setBgAlign("bottom")
                                    refreshMenuItem(tm)
                                end,
                            },
                        },
                        help_text = _("左/右 管横向，上/下 管纵向。适应时决定留白留哪边，裁剪时决定从哪边裁掉；拉伸铺满下没有作用。"),
                    },
                },
            },
            {
                text = _("边距（随主题保存）"),
                sub_item_table = self:buildMarginMenu(),
                help_text = _("边距交给 KOReader 原版排版，只是把数值记进主题快照：换主题/换书时按快照重设。"),
            },
            {
                text = _("文字书模式（看漫画勿勾）"),
                checked_func = function() return page_mode == "text" end,
                check_callback_updates_menu = true,
                callback = function(touchmenu_instance)
                    self:setPageMode(page_mode == "text" and "comic" or "text")
                    refreshMenuItem(touchmenu_instance)
                end,
            },
            {
                -- Branch-only, Kindle test build. Works on B&W and on 彩墨屏
                -- alike; on colour the text block is refreshed in grey only.
                text = _("固定背景图（仅文字区刷新 · Kindle专用）"),
                checked_func = function() return fixed_bg_enabled end,
                check_callback_updates_menu = true,
                help_text = _("⚠️ 测试版 · Kindle 专用，慎用：本分支相对不稳定，可能出现整机重启或 KOReader 崩溃。"
                    .. "锁住文字框外边框后，状态栏、页眉页脚、时间、页数、进度条等都不会随翻页刷新，请按需勾选使用。"
                    .. "黑白屏：翻页只重画文字区，框外背景静止、不闪。"
                    .. "彩墨屏：框外彩色静止 · 文字区灰阶局部刷新，插画与高亮要等整屏全刷才恢复彩色。"
                    .. "文字区残影变重时手动全刷一次。"
                    .. "\n\n⚠️ 只配「边框式」背景图（花纹/留白在文字区外，正文压在白底上）。"
                    .. "整页铺满的插画/照片背景请勿勾选：文字区走的是更轻的局部波形，"
                    .. "会在图上留下一圈亮度不同的矩形接缝，文字残影也直接堆在图上。"),
                callback = function(touchmenu_instance)
                    self:setFixedBg(not fixed_bg_enabled)
                    refreshMenuItem(touchmenu_instance)
                end,
            },
            {
                -- Colour e-ink panels only; B&W panels must leave it unchecked
                -- or they lose the no-ghosting pipeline.
                text = _("彩墨屏（黑白屏勿勾）"),
                checked_func = function() return color_eink_enabled end,
                check_callback_updates_menu = true,
                callback = function(touchmenu_instance)
                    self:setColorEink(not color_eink_enabled)
                    refreshMenuItem(touchmenu_instance)
                end,
            },
        },
    }
end

return ThemeSuite
