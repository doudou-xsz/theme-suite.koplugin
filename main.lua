--[[
Theme Suite (阅读背景)  v1.5.3 — self-contained
===============================================
One tap applies a coordinated theme: book text color + page background color
+ a single user-chosen background image + underline color + page margins
+ page mode (text / comic / auto). Saved as a named theme and applied as
global defaults.

Implementation:
  * Text/background color -> hook ReaderStyleTweak:getCssText() and inject
    `body { color: ...; background-color: ... !important }`). Works on
    reflowable docs (EPUB/TXT/HTML/FB2).
  * Background image -> ONE user-picked image via file chooser; scaled to
    screen and applied with native document:setBackgroundImage().
  * Underline color -> runtime injection: replace the `resolveLineColor`
    upvalue of
    pagegrid's drawLines (same debug.getupvalue/setupvalue technique KOReader's
    own frontend/userpatch.lua uses). Original grayscale resolver is kept and
    called whenever no color applies, so no other underline feature changes.
  * Night mode -> monkey-patch DeviceListener:onToggleNightMode so colors and
    background re-apply when day/night flips.
  * Page margins -> three independent values (L/R, top, bottom) applied
    through KOReader's OWN path (v3.14): write document.configurable, keep
    ReaderTypeset.unscaled_margins in sync, then fire one SetPageMargins
    event. KOReader's own menu caps margins at 140 (creoptions.lua
    left_max/right_max); the engine has no such cap, so the theme suite allows
    up to 400. The old code called onSetPageMargins() directly, leaving
    unscaled_margins stale; the built-in menu then wrote its OLD values back,
    which is exactly the "two margin systems fighting / randomly failing"
    bug. applyMargins() is now called ONLY on explicit user actions (never
    from the getCssText stylesheet hook). v3.23: ThemeSuite:onSetPageMargins
    listens to KOReader's own margin event and adopts the REAL applied values,
    so the built-in menu and the plugin truly are "last one wins"; automatic
    entry points (onReaderReady) adopt instead of re-applying stale values.
    Margins are stored inside each saved theme so switching themes restores
    them.
  * A "front light"-style popup (themesuite_marginblocks.lua) shows three
    rows of equal-step blocks in ONE dialog: 0..400 in 40 intervals of 10
    (41 ticks incl. 0), L/R, top, bottom, with −/＋/最小/最大 (also ±10).
    v3.28 raised the cap back from 200 (20 intervals / 21 ticks) because
    extreme wallpapers need more than 200 of margin.
    The upper bound is printed in the title bar and every row label; tapping
    a row label opens a SpinWidget for exact integer input, so the separate
    "精确输入（数字）" menu entry was removed in v3.22. Values are read from
    native margins and applied through the same native path, so it cannot
    fight the built-in margin menu.
  * Page mode -> "text" (default) or "comic". v3.25 retired "auto", the
    comic_scope probe, the "keep bg in comic" switch and the status-bar
    overlap takeover: the probe reached getDocumentFileContent() (crengine C
    call, crashed on book switches), the other two were invisible or
    conflicting once the wallpaper moved to the UI layer. Choosing "comic"
    now ALWAYS means comic. In comic mode the suite: skips the background
    image (uncovered page area is plain theme color), forces margins to 0 at
    runtime, and injects full-page image CSS with a selectable fit mode.
  * Background image -> also mirrored into KOReader's native global setting
    `cre_background_image`, which CreDocument:init() applies to EVERY newly
    created document. This is the safety net for opening another book, where
    setBackgroundImage() is per-document. Theme records carry bg_image /
    bg_image_night / bg_image_set too. Hiding the image for comic mode is
    temporary and document-scoped: the native key is left intact so the next
    text book still gets its fallback.
  * Active themes are always copied (cloneTheme), never aliased to the shared
    presets table, so saving the current theme cannot mutate built-in presets.
  * Document-switch safety (crash fix): the getCssText hook resolves the plugin
    instance by `inst.ui == self.ui` (KOReader keeps two ReaderUI objects
    briefly while switching books), defers all per-document mutations to the
    next UI tick with pcall, and never fires SetDimensions from inside
    getCssText (that re-enters crengine's render pipeline). v3.25 removed the
    soft probe entirely, so no per-document C call remains on the automatic
    path (pagemode.lua / probeDocument() are kept as dead code for reference).
  * CRITICAL (v3.9, proven by crash.log): `_` is the gettext function. NEVER
    use it as a for-loop index variable, because inside that loop `_` is a
    NUMBER and any `_("...")` call raises
    "attempt to call upvalue '_' (a number value)", which KOReader does not
    catch and therefore exits. All loop indices are named `_i`. This single
    shadowing bug caused most of the reported "crashes" (opening a theme
    submenu, long-pressing a theme, tapping menu items).
  * Callback-stack safety (v3.8): every settings write / widget show / re-layout
    triggered from a Button, TouchMenu, InputDialog, ConfirmBox or SpinWidget
    callback goes through defer() (UIManager:nextTick + pcall); all flushes go
    through safeFlush(). Page-mode probing is cached by refreshEffectiveMode()
    and never called from getCssText or menu painting, so no crengine C call
    happens inside a render/style/callback stack.
  * Theme menu robustness (v3.11): menu text is always a non-empty numbered
    string (TextWidget's `_is_empty` draws nothing while the row stays
    tappable, which looks exactly like a "blank but clickable" menu). Theme
    submenus are wrapped in pcall so a builder error shows a readable line
    instead of an empty menu or an uncaught error; a read-only header line
    reports the theme count, useful to tell data issues from UI rendering
    issues (device colour/font patches).
  * Color palettes (v3.10): TEXT_PRESET_GROUPS (26 common font colors incl.
    pure black) and ACCENT_PRESET_GROUPS (23 underline/background colors incl.
    pure black and paper/eye-care backgrounds). Rendered as two-level dynamic
    submenus so an e-ink menu never pages through a flat list of 30 items.
  * Module-name isolation (v3.12): pluginloader.lua appends EVERY plugin dir
    to package.path, and Lua caches by bare module name. A foreign
    presets.lua could hijack require("presets"), so the built-in theme menu
    showed foreign records. Built-in
    themes are now inlined; only pcall-guarded require("pagemode") remains.
    isValidTheme() filters foreign/partial records out of menus, rejects
    applyTheme() on them, and repairs a polluted current_theme at load.
    "清理 N 项无效主题数据" lets the user purge stale records explicitly.
  * Defaults & reset (v3.13): 19 inlined built-in themes, the first being
    "黑白·常规" (pure white/black day, inverted night); presets[1] is also the
    fallback for a corrupt current_theme. "重置为默认设置…" clears every
    current-appearance key (RESETTABLE_KEYS), restores the native
    cre_background_image key and any footer takeover, then re-applies. Saved
    themes (SAVED_THEMES_KEY) are intentionally never touched.
  * Menu placement (v3.14): sorting_hint = "tools" (was "setting"); the
    settings tab is long and buried the entry at the bottom.
  * Performance (v3.15): resolveLineColor (per underline stroke, per page)
    caches the parsed FFI color object instead of re-parsing the hex on every
    stroke; invalidation happens once per refreshAll() (i.e. per user action).
    refreshAll() skips both background re-apply + full e-ink refresh passes
    when no background image is configured. There is NO polling loop, NO
    per-page handler and NO recurring timer: the only timer is a one-shot
    0.4 s background-image safety net which unschedules itself.
  * Wallpaper ghosting (v3.18 / v3.19): crengine re-draws the whole page
    INCLUDING the wallpaper on every page turn (drawPageBackground ->
    drawbuf.Draw), while a solid background color uses drawbuf.Clear().
    v3.16/v3.17 four-way refresh switch, v3.18 16-level 8x8 dither bake and
    v3.19 software ripple + per-page GC16 full refresh were all tried and
    removed: a PURE WHITE wallpaper still ghosts, because the culprit is the
    partial waveform (GLR16/REAGL on MTK Kindle) never resetting pixel
    history, not the image's grey-level complexity.
  * UI-layer wallpaper (v3.20): crengine is NEVER given the wallpaper. The
    engine renders a plain WHITE page with BLACK text (CSS hook below), and
    we compose that text onto wallpaper painted by our own UI-layer hooks:
      ReaderView:drawPageSurround / drawPageBackground -> paint the cached
      BB8 wallpaper (16-level dither + theme bg tint) over the whole screen;
      CreDocument:drawCurrentView is wrapped with a proxy target whose
      blitFrom() copies the engine's BB8 page, inverts it into an alpha mask
      (white text on black), and colorblitFrom()s the theme font colour onto
      the wallpaper. Every step is BB8->BB8, so all three calls take KOReader's
      C fast path (blitFrom / invertRect / colorblitFrom). The wallpaper is
      no longer part of crengine's redraw at all; only text pixels are ever
      written over it. A "UI 层背景" switch falls back to the old engine path.
  * UI-layer wallpaper, v3.21 (current): the v3.20/v3.20.1 CreDocument
    proxy never fires on the device (diagnostics showed "文字蒙版 0 次"
    while "已铺背景 40 次"). KOReader's cre call cache installs its OWN
    drawCurrentView closure on the document instance (credocument.lua:2063),
    whose light-draw branch blits straight to the real framebuffer and thus
    bypasses any proxy. The engine repaints its white page over our wallpaper
    on every repaint -> "no background image". So we dropped ALL document
    hooks and moved the composition to the one hook point proven to work:
    ReaderView:paintTo is wrapped; the surround hook still paints the
    full-screen wallpaper first, then after paintTo finishes we (1) copy the
    engine-owned region (visible_area + state.offset) into a BB8 mask,
    (2) invert it so pure white becomes alpha 0, (3) blit the matching
    wallpaper region back over the white page, (4) colorblitFrom the mask
    with the theme font colour to restore the ink. Recursive paintTo calls
    are depth-guarded so only the outermost pass post-processes. All BB8
    fast paths, no animation, no per-page full refresh.

  * v1.5.3 (current): the second preset drops the "/夜幕" suffix from its label --
    it is one set with a day parchment ground and a night counterpart, and the
    suffix only made the row longer. Colours unchanged.

  * v1.5.2 (previous): preset list trimmed to SEVEN at the user's request -- the
    two base themes (黑白·常规 / 文艺复兴·羊皮纸) plus five low-saturation paper
    colours. The five were renamed to plain colour names (薄荷绿 / 牛皮纸 /
    竹青 / 淡紫 / 浅蓝); no third-party reading app is named anywhere in the
    plugin, its labels or its keys.

  * v1.5.1 (previous): a built-in preset now TAKES OVER the three colour slots.
    Before this, applying a preset only swapped the current colour table: if
    the last mode was 自定义颜色 (or a saved theme carried a custom hex), the
    old colour kept painting and tapping a preset looked like nothing happened.
    Presets are colour presets, so they now force mode="theme"; saved user
    themes keep honouring their own snapshot. The background image is NOT
    touched by a preset -- clear it from 背景图 if you want to see the preset
    paper colour itself.

  * v1.5 (previous): the header/footer colour line is deleted, and the version
    number returns to the 1.x sequence (1.31 -> 1.32 -> 1.5). v4.2 -> v4.10
    tried to colour kindlelikebar's clock/page text from here; on this device
    (a colour panel) the text never actually came out coloured, one build
    crashed inside Blitbuffer's `__eq` (a colour cdata compared against nil)
    and rebooted the reader. All kbar_* keys, state, hooks, wrappers and the
    menu entry are gone: this plugin no longer touches kindlelikebar at all.
    The 4.x tags were an internal re-numbering nobody asked for; the changelog
    below keeps the old tags in brackets so old notes still line up.

  * v1.4 (previous, shipped as "4.3"/"4.4"): menu only. 每 N 页全刷 is gone
    (KOReader's own 屏幕 → 全刷频率 writes the same full_refresh_count, two UIs
    on one key just drift), and 重置为默认设置 moved to the FIRST slot -- it is
    the one entry you must find before disabling the plugin, so it now says
    "关插件前请重置". The 页面 group is flattened (文字书模式 / 彩墨屏 are
    top-level now, everything stays within two levels), and the first entry
    carries the version. Top level is 8 entries.

  * v1.3 (previous, shipped as "4.1"): five more colour presets were added
    (薄荷绿 / 牛皮纸 / 竹青 / 淡紫 / 浅蓝).

  * v1.5.2 (this build): those five gained plain colour names and the rest of
    the list was dropped, so there are six presets now.

  * v1.2 (previous, shipped as "4.0"): 精简版. The menu is down to SEVEN entries (预设背景色主题 /
    我的主题 / 字体与背景颜色 / 背景图 / 页边距 / 页面 / 重置为默认设置…);
    the "诊断（当前状态）", "诊断（闪烁侦测）" and one-screen "说明" walls are
    gone, and with them the UIManager/Screen refresh wrappers, the flash log
    file, and the TextViewer / DocumentRegistry requires. Also removed as dead
    code: buildDeleteThemeMenu + cleanInvalidThemes, showMarginInput,
    rebuildDitherCache, setPageFit, setUiBgEnabled, the paint/mask/post
    counters and the per-repaint error-string building (failures now go
    straight to logger.warn). The redundant presets.lua reference file is
    deleted: built-in themes are inlined in BUILTIN_PRESETS and were never
    loaded from that file. Behaviour is unchanged from v3.32.
    For the idle-flash analysis, see "放着不动也会闪" in README.md.

  * v3.32 (previous): performance + "放着不动会时不时闪一下".
    (a) NO idle timer was ever added and none exists: the only scheduled
        function is the one-shot 0.4 s background net, armed by user actions
        only. The idle flash therefore comes from outside (status bar clock,
        another plugin, or KOReader's "promote every Nth partial refresh to a
        flashing one" rule, FULL_REFRESH_COUNT default 6). v1.2 keeps the
        last finding visible in one place: 页面菜单里可直接把全刷频率改成 0.
    (b) One tap used to flash up to THREE times: refreshAll() issued
        setDirty("all","full"), then the deferred re-apply and the 0.4 s net
        each issued another "full". Only the first one is a flash now; the two
        follow-ups are "ui" repaints, and in UI-layer mode they no longer
        re-apply anything (the wallpaper buffer survives a re-layout).
    (c) applyBackgroundImage() no longer invalidates the wallpaper cache
        before ensureUiBg(): the cache is rebuilt only when an input really
        changed (path / size / tint / night), instead of re-decoding and
        re-dithering a full screen 2-3x per tap.
    (d) ensureUiBg() compares plain values instead of building a signature
        string on every repaint (it runs twice per page turn).
    (e) paintUiBackground() clips the wallpaper blit to the target buffer, so
        a sub-region paint (partial/hint repaint) can no longer write outside
        the refreshed rectangle.
    (f) The UI-layer mask composition is skipped for fixed-layout documents
        (PDF/DJVU/CBZ): inverting a finished page picture into a text mask
        destroyed it.

  * v3.31 (previous): display name is now 阅读背景 (folder unchanged).
    The preset list keeps 8 selected sets (deleted 太阳雨·蓝/雨夜 and
    文艺复兴·鎏金/烛光, all ★ markers dropped) and extends them with 10
    reader-friendly colour families 赤橙黄绿青蓝紫 黑白灰 = 18 presets.
    The three colour boards (font / background / underline) are unified into
    COLOR_PRESET_GROUPS: 7 legacy groups + 10 family groups, all hex unique.
    The background image is ONE shared picture for day and night (the old
    separate night path is purged on load/apply), so its submenu is down to
    "选择背景图…" / "清除背景图". 边距 moved above 字体颜色 in the menu.

  * v3.30 (previous): presets + menu hygiene. "内置主题" is now
    "预设背景色主题", trimmed from 19 to 10 curated colour sets borrowed
    from earlier curated themes (★ 太阳雨 / 文艺复兴 / 复古 ...).
    Presets are colour-only records with NO snapshot flag: they were being
    reported as "旧格式（字段不全）" on every tap and in diagnostics, so the
    legacy warning / ·旧 marker / snapshot readout are now restricted to USER
    themes. The preset menu previews each font colour: when inline-colour
    rendering is available the theme name is drawn in its
    own day fg (蓝色字 for 太阳雨, 黑字 for 黑白/复古); otherwise it falls back
    to a plain "（蓝字·米白底）" note plus exact hex values in help_text.
    "重置为默认设置…" is now the FIRST menu entry with an explicit
    "关闭插件前请先重置" warning, because native cre_background_image and
    margins are not revoked when the plugin is disabled. 我的主题 header now
    spells out long-press delete.

  * v3.29 (previous): a device-class switch ("彩墨屏（黑白屏不要勾选）").
    The whole v3.18/v3.21 pipeline is deliberately B&W: the wallpaper is
    baked into a TYPE_BB8 16-level ordered-dither cache, CSS colours are
    folded to a single grey by cssColorParts(), and the paintTo text mask
    composites ink through Color8(). On a colour e-ink panel (fb
    TYPE_BBRGB32) that strips ALL colour. When the switch is on,
    ui_bg_enabled is forced off (via deriveUiBgEnabled), so crengine draws
    the document natively with theme colours, no forced pure-white/black CSS
    and no text mask; applyBackgroundImage() hands it a COLOUR PNG cache
    from scaledColorBackgroundPath() (no BB8 conversion, no dithering).
    It is a global DEVICE setting, never part of a theme snapshot, and the
    default (off) leaves every B&W install on the no-ghosting pipeline.

  * v3.27 (previous): the page mode became ONE top-level checkbox
    ("文字书模式（看漫画时不要勾选）"). Checked = text book, unchecked =
    comic / full-page images. The UI-layer wallpaper is now DERIVED from
    page_mode (text -> on, comic -> off), so the standalone "UI 层背景"
    switch, the 页面模式 submenu, 图片铺满方式 (fixed to 不变形), the
    two 书页背景图 help/rebuild entries and the "删除我的主题…" menu are
    all gone. In 我的主题: tap applies, long-press confirms delete.
    BUG FIX: comic mode zeroes KOReader's NATIVE margins at runtime, and
    syncMarginsToTheme() used to adopt those zeroes into margin_h/t/b.
    Switching back to a text book (or applying an old-format theme) then
    restored 0 forever. syncMarginsToTheme() now skips adoption whenever
    the EFFECTIVE mode is comic, and setPageMode() forces a fresh
    applyMargins() with the preserved text-book values on the way back.

Settings live in settings/theme_suite.lua (current theme + saved themes).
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

-- CRITICAL (v3.12): NEVER require("presets") here. pluginloader.lua appends
-- EVERY plugin directory to package.path, and Lua caches modules by bare name
-- in package.loaded. A foreign presets.lua may occupy that bare name;
-- if it loads first, our require("presets") silently receives foreign
-- records -> "6 unnamed themes with no content". Built-in themes are
-- therefore inlined below.
-- v1.5.2: the preset list is trimmed to seven sets at the user's request -- the
-- two base themes (黑白·常规 / 文艺复兴·羊皮纸) plus five low-saturation paper
-- colours. The five are plain palette records: label and key name the colour
-- only, no third-party reading app is referenced anywhere.
-- All daytime combos are low-saturation light paper + dark ink; night scenes
-- invert to a dark ground with a light tint of the same hue. fg_note/bg_note
-- are the plain-text fallback for the font-colour preview when inline-colour
-- rendering is unavailable; display-only, never used by renderer.
local BUILTIN_PRESETS = {
    -- 最基础：黑白常规（第一套，也是残缺 current_theme 的回退主题）
    { key = "bw_classic", label = "黑白·常规", fg_note = "黑字", bg_note = "白底",
      day = { bg = "#FFFFFF", fg = "#000000", ul = "#000000" },
      night = { bg = "#000000", fg = "#FFFFFF", ul = "#FFFFFF" } },

    -- 文艺复兴（先前自制主题）
    { key = "ren_parchment", label = "文艺复兴·羊皮纸", fg_note = "深棕字", bg_note = "羊皮纸底",
      day = { bg = "#EFE3C8", fg = "#3B2818", ul = "#7B3A2E" },
      night = { bg = "#1C1610", fg = "#E8D8B0", ul = "#D4A858" } },

    -- 五套低饱和纸色（原列表第 19-23 项，v1.5.2 去掉第三方软件名）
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

-- Same collision class as above: guard the one remaining plugin-local module.
local ok_pagemode, PageMode = pcall(require, "pagemode")
if not ok_pagemode or type(PageMode) ~= "table" or type(PageMode.probe) ~= "function" then
    PageMode = { probe = function() return { comic = false, score = 0,
        reason = "页面探测模块不可用，按文字书处理" } end }
end
-- Unique module name (see the v3.12 collision note above), guarded anyway.
local ok_marginblocks, MarginBlocksWidget = pcall(require, "themesuite_marginblocks")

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

-- Stale key from the removed v3.16/v3.17 four-way refresh switch; kept only
-- so resetToDefaults can purge it from old installs.
local BG_REFRESH_KEY = "bg_refresh_mode"

-- v3.20: paint the wallpaper in the UI layer and never hand it to crengine.
-- Off -> fall back to the v3.18 native engine-level background image.
local UI_BG_KEY = "ui_bg_enabled"

-- v3.29: device-class switch for colour e-ink panels
-- (framebuffer TYPE_BBRGB32). On a colour panel the v3.21 BB8
-- grayscale pipeline (16-level ordered dither + inverted text mask) throws
-- away ALL colour, so this switch routes the wallpaper to crengine as a real
-- colour image instead. It is a DEVICE setting, not part of a theme snapshot.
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

-- Page mode: "text" (default) or "comic" (full-page image handling).
-- "auto" (soft metadata probe) was retired in v3.25. Stored globally AND in
-- each saved theme under theme.page_mode.
local PAGE_MODE_KEY = "page_mode"
local PAGE_FIT_KEY = "page_fit"                 -- "contain" | "stretch"
-- v3.25: keys of retired switches. Kept (and kept in RESETTABLE_KEYS) so
-- 重置为默认设置 can clean up legacy values; no menu writes them anymore.
local COMIC_KEEP_BG_KEY = "comic_keep_bg"
local COMIC_OVERLAP_KEY = "comic_overlap"
local PRE_COMIC_OVERLAP_KEY = "pre_comic_overlap" -- legacy native value to restore
local COMIC_SCOPE_KEY = "comic_scope"

-- Keys describing the CURRENT appearance. SAVED_THEMES_KEY is deliberately
-- NOT here: "重置为默认设置" must never delete themes the user saved.
local RESETTABLE_KEYS = {
    CURRENT_THEME_KEY, BG_IMAGE_KEY, BG_IMAGE_NIGHT_KEY, BG_REFRESH_KEY, UI_BG_KEY,
    COLOR_EINK_KEY,
    UNDERLINE_MODE_KEY, UNDERLINE_HEX_KEY,
    TEXT_COLOR_MODE_KEY, TEXT_COLOR_HEX_KEY,
    BG_COLOR_MODE_KEY, BG_COLOR_HEX_KEY,
    MARGIN_MODE_KEY, MARGIN_H_KEY, MARGIN_T_KEY, MARGIN_B_KEY,
    PAGE_MODE_KEY, PAGE_FIT_KEY,
    COMIC_KEEP_BG_KEY, COMIC_OVERLAP_KEY, PRE_COMIC_OVERLAP_KEY,
    COMIC_SCOPE_KEY,
}

-- ---------------------------------------------------------- color palettes --
-- `_` is the gettext function. NEVER use it as a loop index (v3.9 crash.log:
-- "attempt to call upvalue '_' (a number value)" kills KOReader). Every loop
-- in this file uses `_i` / `_j`.
--
-- v3.31: ONE unified board for 字体颜色 / 背景色 / 下划线颜色. Previously
-- TEXT_PRESET_GROUPS and ACCENT_PRESET_GROUPS served different menus, so a
-- colour available for the underline was missing from the font board (and
-- vice versa). Both names are now aliases of the same table.
-- Palettes are grouped so an e-ink menu never has to page through 100 flat
-- entries: 8 legacy groups (merged, hex deduplicated) + 10 colour-family
-- groups 赤橙黄绿青蓝紫 黑白灰, each running from paper tint to dark ink so
-- the SAME card works as a background, a font colour or an underline colour.
-- All hex values across all groups are unique (palette_test enforces this).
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

    -- ---------------- v3.31 色卡组：赤橙黄绿青蓝紫 黑白灰 ----------------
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

-- A real theme must carry day/night colour sets. This filters out foreign
-- data that can land in our lists (v3.12's require("presets") collision gave
-- us six AI-provider records) and half-written legacy theme records.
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

-- v3.24: TouchMenu normally repaints a checkmark right after the callback
-- returns (onMenuSelect -> updateItems). Items that opt into
-- the "callback updates menu" opt-in MUST do it themselves; centralise that
-- here so a nil instance or a failing repaint can never break the menu.
local function refreshMenuItem(touchmenu_instance)
    if not touchmenu_instance then return end
    local ok, err = pcall(touchmenu_instance.updateItems, touchmenu_instance)
    if not ok then
        logger.warn("theme-suite: menu refresh failed:", err)
    end
end

-- Group label is built once, outside any loop: no `_()` call inside a loop.
local GROUP_LABEL = _("%1（%2 色）")

-- Build a two-level "preset palette" submenu from grouped color tables.
-- Both levels are dynamic (sub_item_table_func), so the menu never goes stale
-- after a rebuild. `apply` receives one #RRGGBB string; the actual settings
-- write is deferred to the next UI tick (v3.8 callback-stack safety).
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
-- v3.20: the four-state bg_refresh_mode is gone. The wallpaper is painted by
-- the UI layer when ui_bg_enabled, otherwise handed to crengine (v3.18 path).
local ui_bg_enabled = true
-- v3.29: false = classic B&W e-ink: 16-level grayscale dither + UI
-- layer text mask, no ghosting. true = colour e-ink: hand a COLOUR
-- background image to crengine and let it draw colour content natively.
local color_eink_enabled = false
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
-- v3.25: retired switches, pinned to their safe values (no menu can flip
-- them); the internal paths below still read comic_keep_bg.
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

-- v3.29: single source of truth for the drawing layer. Colour e-ink panels
-- must NOT use the UI-layer grayscale mask (it would monochrome everything),
-- so they always take the engine-level path, even for text books.
local function deriveUiBgEnabled()
    return (page_mode == "text") and not color_eink_enabled
end

local function loadState()
    local saved = suite_settings:readSetting(CURRENT_THEME_KEY)
    -- A polluted/partial current_theme (see v3.12) must not poison the CSS
    -- hook; fall back to a real built-in preset immediately.
    current = isValidTheme(saved) and cloneTheme(saved) or cloneTheme(presets[1])
    bg_image = suite_settings:readSetting(BG_IMAGE_KEY)
    -- v3.31: day/night images merged into ONE shared image. Purge the old
    -- separate-night value so an install upgraded from <=v3.30 cannot keep
    -- showing a different picture at night.
    bg_image_night = nil
    suite_settings:saveSetting(BG_IMAGE_NIGHT_KEY, nil)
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
    -- v3.25: the "auto" / comic-scope probe is retired. It was the ONLY path
    -- reaching getDocumentFileContent() (a crengine C call) and the source of
    -- the book-switch crash. A saved "auto" now falls back to plain "text".
    page_mode = suite_settings:readSetting(PAGE_MODE_KEY) == "comic" and "comic" or "text"
    page_fit = suite_settings:readSetting(PAGE_FIT_KEY) == "stretch" and "stretch" or "contain"
    -- Retired menu switches are pinned to their safe defaults. The internal
    -- logic still reads them, but nothing can flip them anymore.
    comic_keep_bg = false       -- comic mode never tiles the wallpaper
    comic_overlap = false       -- never touch KOReader's native footer setting
    comic_scope = "all"         -- "comic" means comic, no probe can veto it
    -- v3.29: device class (colour e-ink vs B&W) is a global switch, never
    -- stored in a theme. Default false keeps every existing B&W install on
    -- the v3.21 no-ghosting pipeline.
    color_eink_enabled = suite_settings:readSetting(COLOR_EINK_KEY) == true
    -- v3.27: the UI-layer wallpaper is no longer an independent switch.
    -- Text books paint it in the UI layer (no ghosting) UNLESS this is a
    -- colour panel (v3.29), where crengine must draw colour natively.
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
-- KOReader has no "comic" flag for reflowable documents (getDocumentFormat()
-- says EPUB, getDocumentProps() carries only title/author/language). The soft
-- probe in pagemode.lua is consulted ONLY for the "auto" mode; the user can
-- always force "text" or "comic", and the choice is saved with the theme.
function ThemeSuite:probeDocument()
    local doc = self.ui and self.ui.document
    if not doc then
        return { comic = false, score = 0, reason = "未打开文档" }
    end
    -- getDocumentFileContent() is a crengine C call. pcall cannot protect
    -- against a segfault if we hit it before loadDocument() or after close(),
    -- which is possible during a book switch. Bail out early and don't cache.
    if doc._loaded == false or doc._document == nil or doc.is_closed then
        return { comic = false, score = 0, reason = "文档未就绪，按文字书处理" }
    end
    if self._probe_doc == doc and self._probe then return self._probe end
    local ok, res = pcall(PageMode.probe, doc)
    self._probe_doc = doc
    self._probe = (ok and type(res) == "table" and res)
        or { comic = false, score = 0, reason = "探测失败，按文字书处理" }
    return self._probe
end

-- Decide the page mode ONCE, outside the stylesheet/render stack, and cache it.
-- probeDocument() reaches getDocumentFileContent(), a crengine C call. Calling
-- it from getCssText (which runs whenever crengine regenerates a stylesheet,
-- i.e. on every book switch) is what crashed KOReader with "auto" enabled.
function ThemeSuite:refreshEffectiveMode()
    -- v3.25: no heuristic probe at all. Choosing "comic" ALWAYS means comic;
    -- previously comic_scope=auto ran probeDocument() and could silently veto
    -- the user's explicit choice (and reach a crengine C call on book switch).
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

-- "Overlap status bar" only removes the extra footer height from the bottom
-- margin (readertypeset.lua:546-550); it does NOT make content fill the screen.
-- Comic mode already zeroes every margin, so taking it over was invisible AND
-- it left KOReader's native footer setting modified. v3.25 retires the switch:
-- keep a ONE-SHOT migration that restores the value we saved before, then this
-- function is a pure no-op. (enable is kept for call-site compatibility.)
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
        -- Do NOT fire SetDimensions here (see the v3.14 crash note): the
        -- following applyMargins() already issues UpdatePos.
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
            inst:refreshEffectiveMode()   -- v3.25: pure state, no C call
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
    -- v3.20: the engine page is only a TEXT MASK for our UI-layer wallpaper.
    -- It must be pure white background + pure black text, otherwise the
    -- inverted mask would carry a non-zero alpha on the background and the
    -- whole page would be painted over with the font colour. Theme fg/bg are
    -- applied by our own buffer (ensureUiBg / currentTextColor) instead.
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

-- v3.18: bake the wallpaper into the e-ink palette ONCE, here in the cache.
-- The scaled image (always BBRGB32 from RenderImage) is converted to an 8-bit
-- grayscale BB8 through KOReader's own ditherblitFrom. Because the source and
-- target buffer types differ, that call routes through BB8:setPixelDither ->
-- dither_o8x8(), i.e. the SAME 8x8 ordered dither (16 evenly spaced levels:
-- 0,17,...,255) that crengine applies when sw_dithering is on — the exact
-- palette the e-ink partial-refresh waveform can drive in a single pass.
-- Result: no ghosting, no flash, no fade. Runtime cost is ZERO (only this
-- cache-build step dithers, and only when the image/size changes).
local function scaledBackgroundPath(source_path, force)
    if not source_path or source_path == "" then return nil end
    if lfs.attributes(source_path, "mode") ~= "file" then return nil end
    local w, h = Screen:getWidth(), Screen:getHeight()
    local cache = getCacheDir() .. string.format("%dx%d_%s_dither.png", w, h,
        hashString(source_path))
    if not force and lfs.attributes(cache, "mode") == "file" then return cache end
    local ok, result = pcall(function()
        local RenderImage = require("ui/renderimage")
        local src = RenderImage:renderImageFile(source_path, false, nil, nil)
        if not src then return nil end
        local final
        if src:getWidth() == w and src:getHeight() == h then
            final = src:copy()
        else
            final = RenderImage:scaleBlitBuffer(src, w, h, true)
        end
        src:free()
        if not final then return nil end
        -- BBRGB32 -> BB8 via the native ordered-dither path.
        local gray = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        gray:ditherblitFrom(final, 0, 0, 0, 0, w, h)
        final:free()
        gray:writeToFile(cache, "png")
        gray:free()
        return cache
    end)
    if ok and result then return result end
    return source_path
end

-- v3.29: colour-eink variant of scaledBackgroundPath(). Identical scaling,
-- but the cache stays BBRGB32 (a real colour PNG): NO TYPE_BB8 conversion and
-- NO ditherblitFrom, so crengine receives the wallpaper's original colours.
-- The "_color.png" suffix keeps it separate from the grayscale dither cache.
local function scaledColorBackgroundPath(source_path, force)
    if not source_path or source_path == "" then return nil end
    if lfs.attributes(source_path, "mode") ~= "file" then return nil end
    local w, h = Screen:getWidth(), Screen:getHeight()
    local cache = getCacheDir() .. string.format("%dx%d_%s_color.png", w, h,
        hashString(source_path))
    if not force and lfs.attributes(cache, "mode") == "file" then return cache end
    local ok, result = pcall(function()
        local RenderImage = require("ui/renderimage")
        local src = RenderImage:renderImageFile(source_path, false, nil, nil)
        if not src then return nil end
        local final
        if src:getWidth() == w and src:getHeight() == h then
            final = src:copy()
        else
            final = RenderImage:scaleBlitBuffer(src, w, h, true)
        end
        src:free()
        if not final then return nil end
        final:writeToFile(cache, "png")   -- BBRGB32 -> colour PNG, no dithering
        final:free()
        return cache
    end)
    if ok and result then return result end
    return source_path
end

-- ------------------------------------------- UI-layer wallpaper (v3.20) --
-- crengine NEVER sees the background image. We paint it ourselves in
-- ReaderView's surround/background pass, then compose the engine's text on
-- top via an inverted alpha mask. All buffers are BB8, so every blit takes
-- KOReader's C fast path (blitFrom / invertRect / colorblitFrom).
local ui_bg_bb = nil
-- v3.32: cheap change detection. The old code built a signature STRING (two
-- concatenations plus a table.concat) on EVERY repaint -- ensureUiBg() runs
-- twice per page turn plus once per every UI repaint, so this was a steady
-- stream of allocations on the slowest Lua runtime we support. These plain
-- fields do the same job without allocating anything.
local ui_bg_src_path, ui_bg_src_gray, ui_bg_src_alpha, ui_bg_src_night
local ui_bg_src_w, ui_bg_src_h
local mask_bb = nil
local mask_w, mask_h = 0, 0
-- v1.2: the ReaderView hooks are installed at most once per session.
local ui_hooks_installed = false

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
    -- v3.31: one shared image for day and night.
    return bg_image
end

local function invalidateUiBg()
    if ui_bg_bb then pcall(function() ui_bg_bb:free() end) end
    ui_bg_bb = nil
    ui_bg_src_path, ui_bg_src_gray, ui_bg_src_alpha, ui_bg_src_night = nil, nil, nil, nil
    ui_bg_src_w, ui_bg_src_h = nil, nil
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
    local ok = pcall(function()
        local m = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        m:paintRect(0, 0, w, h, Blitbuffer.Color8(alpha))
        bb:colorblitFrom(m, 0, 0, 0, 0, w, h, Blitbuffer.Color8(gray))
        m:free()
    end)
    if not ok then logger.warn("theme-suite: background tint failed") end
end

local function ensureUiBg()
    local w, h = Screen:getWidth(), Screen:getHeight()
    local path = uiWallpaperPath()
    local gray, alpha = cssColorParts(activeColorSet().bg)
    local night = Screen.night_mode and true or false
    -- v3.32: fast path on plain values, no string building (see the comment
    -- above ui_bg_src_path).
    if ui_bg_bb and ui_bg_src_path == path and ui_bg_src_w == w
            and ui_bg_src_h == h and ui_bg_src_gray == gray
            and ui_bg_src_alpha == alpha and ui_bg_src_night == night then
        return ui_bg_bb
    end
    local scaled = nil
    if path and path ~= "" then
        local ok_attr, mode = pcall(lfs.attributes, path, "mode")
        if ok_attr and mode == "file" then scaled = scaledBackgroundPath(path) end
    end
    invalidateUiBg()
    local ok, bb = pcall(function()
        local out = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        -- A fresh BB8 is zero-filled (black); the reading surface must start
        -- white when neither wallpaper nor theme background colour is set.
        out:paintRect(0, 0, w, h, Blitbuffer.Color8(255))
        if scaled then
            local RenderImage = require("ui/renderimage")
            local src = RenderImage:renderImageFile(scaled, false, nil, nil)
            if src then
                out:ditherblitFrom(src, 0, 0, 0, 0, w, h)
                src:free()
            else
                logger.warn("theme-suite: cached wallpaper could not be decoded:", scaled)
            end
        end
        tintUiBg(out, gray, alpha)
        return out
    end)
    if not ok or not bb then
        logger.warn("theme-suite: UI wallpaper build failed:", tostring(bb))
        return nil
    end
    ui_bg_bb = bb
    ui_bg_src_path, ui_bg_src_w, ui_bg_src_h = path, w, h
    ui_bg_src_gray, ui_bg_src_alpha, ui_bg_src_night = gray, alpha, night
    return bb
end

-- Replaces ReaderView's own surround/background painting: those paths would
-- cover our wallpaper with outer_page_color / page_bgcolor.
local function paintUiBackground(bb, x, y)
    if not ui_bg_enabled then return false end
    if not bb or not bb.blitFrom then return false end
    -- v3.20.1: accept any framebuffer type. On some Kindle firmwares the
    -- mmap'ed fb reports 32bpp (TYPE_BBRGB32), so a strict BB8 check made
    -- this function silently return false on exactly those devices, leaving
    -- the native surround paint (solid colour) in charge -> "no wallpaper".
    -- Blitbuffer's cross-type setPixel handles BB8 -> RGB32 fine.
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
    -- v3.32: clip the wallpaper blit to the target buffer. ReaderView:paintTo
    -- can be handed a SUB-region buffer (partial / hint repaints), while this
    -- code used to paste a full-screen wallpaper at (x, y) regardless: every
    -- pixel that fell outside the buffer was dropped, and the pixels it did
    -- write landed outside the rectangle the driver was about to refresh, so
    -- they stayed invisible until the next full repaint. That is exactly the
    -- "flickers / half-painted page for one frame" symptom.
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

-- v3.21: rebuild the wallpaper INSIDE the region crengine has just painted.
--
-- Why: v3.20/v3.20.1 tried to intercept the engine page by wrapping
-- CreDocument:drawCurrentView with a proxy target. Diagnostics proved that
-- hook never fires on this device ("文字蒙版 0 次" while "已铺背景 40 次"):
-- KOReader's cre call cache installs its OWN drawCurrentView closure on the
-- document instance (credocument.lua:2063) whose light-draw branch blits
-- straight to the real target, bypassing any proxy we install. The engine
-- therefore repaints its pure-white page over our wallpaper on every repaint.
--
-- ReaderView:paintTo IS reliably ours (the surround hook fired 40 times). So
-- instead of chasing the engine, let it draw normally and post-process the
-- finished frame in the ONE region the engine owns (visible_area + offset):
--   1. copy that region into a BB8 mask and invert it
--      (pure white -> 0 alpha, black ink -> 255 alpha)
--   2. blit the matching wallpaper region back over the white page
--   3. colorblitFrom the mask with the theme font colour to restore the ink
-- Everything outside the engine region keeps the wallpaper painted by the
-- surround/background hook. All BB8->BB8 calls take KOReader's C fast path.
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

-- v3.21: ONE hook point, ReaderView, which diagnostics already proved works
-- on the device (the surround hook painted the wallpaper 40 times). No more
-- require("document/credocument"), no more CreDocument proxy: KOReader's cre
-- call cache owns the document instance's drawCurrentView (credocument.lua
-- :2063) and bypasses any proxy we install. We simply post-process paintTo.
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
            -- v3.32: fixed-layout documents (PDF / DJVU / CBZ) are not
            -- reflowed text pages: the engine hands over a finished picture,
            -- and the invert-into-mask step below would replace that picture
            -- with a monochrome silhouette in the theme font colour. Skip the
            -- mask composition for them (the wallpaper is still painted
            -- behind by the surround hook, which is what the README promises:
            -- colours/margins only apply to reflowable documents).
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

-- v3.21: `doc` is kept in the signature for the existing call sites
-- (init / onReaderReady) but is unused: no document-level monkey patching,
-- so cre call cache cannot bypass us.
local function installUiLayerHooks(_)
    return installReaderViewHooks()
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

    -- v3.20 UI-layer path: crengine is never given the wallpaper. Make sure
    -- neither the per-document image nor the native global key survives from
    -- an earlier engine-level install, then force a clean white engine page
    -- (the CSS hook does the same) and rebuild our own BB8 wallpaper buffer.
    if ui_bg_enabled then
        doc:setBackgroundImage()
        nativeBgSetting(nil)
        if type(doc.setBackgroundColor) == "function" then
            pcall(doc.setBackgroundColor, doc, 0xFFFFFF)
        end
        -- v3.32: NO forced invalidateUiBg() here. ensureUiBg() compares the
        -- real inputs (image path, screen size, background tint, night mode)
        -- and rebuilds only when one of them changed. The old
        -- invalidate-then-build threw the cached wallpaper away and re-decoded
        -- + re-dithered the entire screen on EVERY apply, and refreshAll()
        -- calls this twice per theme tap -> 2 full-screen rebuilds per tap on
        -- a Kindle CPU, for an image that did not change at all.
        ensureUiBg()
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
    -- v3.29: on a colour panel hand crengine the COLOUR cache. The 16-level
    -- grayscale dither cache is only for the B&W UI-layer pipeline.
    local scaled
    if color_eink_enabled then
        scaled = scaledColorBackgroundPath(path) or path
    else
        scaled = scaledBackgroundPath(path) or path
    end
    doc:setBackgroundImage(scaled)
    nativeBgSetting(scaled)
end

-- v3.18: the v3.16/v3.17 per-page hooks (paintTo / drawPageSurround /
-- drawPageBackground) are GONE. There is no page-turn handler at all now:
-- the anti-ghosting is baked into the cached wallpaper once, at build time.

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
            -- v3.32: in UI-layer mode the wallpaper lives in our own BB8
            -- buffer and survives a crengine re-layout untouched, so there is
            -- nothing to re-apply; only the engine-level path (colour panel /
            -- comic) needs the image handed back to the document.
            -- The refresh is "ui" (repaint, NO flash): the single flash of a
            -- theme change is issued once by refreshAll(), not three times by
            -- the follow-up passes. "放着不动也闪" was never this timer (it is
            -- one-shot and only armed by a user action), but the old "full"
            -- here made one tap flash three times.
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

-- v3.27: a comic document drives KOReader's NATIVE margins to 0 at runtime
-- (see applyMargins). If syncMarginsToTheme() adopted those zeroes into
-- margin_h/t/b, switching back to a text book -- or applying a theme that has
-- no own margins -- would restore 0 for good. That was the "switch from comic
-- to text -> all spacing 0, applying a theme cannot fix it" bug. Detection
-- must use the EFFECTIVE mode (cached pure state, no C call), not page_mode,
-- so a half-finished switch cannot adopt comic zeroes either.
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
    -- v3.26: NEVER write back into the saved-theme list here. This function
    -- runs on EVERY native SetPageMargins event and on every reader-ready, so
    -- the old loop silently rewrote the active user theme's margins / page
    -- mode / background image to whatever happened to be on screen. A saved
    -- theme is a SNAPSHOT, not a live view: only commitNewTheme() may create
    -- or replace one. (current_theme itself stays live for diagnostics.)
    safeFlush(suite_settings, "suite settings")
end

-- v3.23: make "last one wins" real between KOReader's own margin menu and
-- ours. ConfigDialog -> ReaderTypeset:onSetPage*Margins -> self.ui:handleEvent
-- (Event:new("SetPageMargins", ...)) on EVERY native margin change, and plugins
-- registered by ReaderUI:registerModule() receive handleEvent. Previously our
-- margin_h/t/b stayed at the last value the PLUGIN applied, so any later
-- automatic entry point (onReaderReady / ReaderReady, page-mode switch, theme
-- switch, ...) re-applied that stale value and undid the user's native change.
-- That is the "two margin systems fighting" reported from the device.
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

-- PERFORMANCE (v3.15): resolveLineColor is called for EVERY underline stroke
-- on EVERY page. Rebuilding the policy hex and parsing it through FFI
-- (Blitbuffer.colorFromString + pcall) per stroke is pure overhead: the color
-- only changes when a theme/setting/night-mode changes, and every one of
-- those paths already calls refreshAll(). Cache the resolved color object and
-- invalidate it once per refreshAll() instead of once per stroke.
-- "off" is handled before the cache: the legacy grayscale resolver must run
-- untouched and must never be held onto (it may allocate per darkness).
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
    -- ApplyStyleSheet re-lays out the document and can DISCARD the
    -- engine-level background image we set earlier (reflow can overwrite
    -- it). That is exactly
    -- why "pick a theme, then tap something else" was needed to make the
    -- background show up. Re-apply AFTER the re-layout, on the next UI tick,
    -- plus a short delayed safety net for the first repaint after the menu
    -- closes. Both are document-checked to be safe during a book switch.
    -- PERFORMANCE (v3.15): both re-applies end with a full e-ink refresh,
    -- which is slow and power-hungry. If no background image is configured,
    -- there is nothing to re-apply: skip both (the setDirty("all","full")
    -- above already repaints the color change). Clearing an image goes
    -- through applyBackgroundImage() in its own menu callback, so it is not
    -- affected by this guard.
    local has_bg = (type(bg_image) == "string" and bg_image ~= "")
        or (type(bg_image_night) == "string" and bg_image_night ~= "")
    local inst = ThemeSuite.instance
    local expected = inst and inst.ui and inst.ui.document
    if inst and expected and has_bg then
        defer(function()
            if inst.ui and inst.ui.document == expected then
                -- v3.32: same split as scheduleBgReapply(). UI-layer mode does
                -- not need the engine re-apply at all, and the follow-up
                -- repaint is "ui", not "full", so a theme tap flashes ONCE
                -- (the setDirty above) instead of three times.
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

-- v3.29: device-class switch (colour e-ink vs classic B&W). On colour panels the
-- framebuffer is TYPE_BBRGB32; the v3.21 pipeline would still quantize the
-- wallpaper to a 16-level BB8 grayscale dither cache and composite the text
-- through an inverted BB8 mask, stripping ALL colour. On a colour panel we
-- therefore hand crengine a real COLOUR background image and let it render
-- the document natively (no forced pure-white/black CSS, no text mask).
-- On B&W panels nothing changes: v3.21 no-ghosting pipeline stays intact.
function ThemeSuite:setColorEink(value)
    value = value == true
    if value == color_eink_enabled then return end
    -- v3.24-style: state + persistence are synchronous so the checkbox
    -- repaints on the same tap; defer only the stylesheet/engine work.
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

    -- v3.26: a snapshot theme restores the COMPLETE look. Before this, only
    -- 4 of the ~14 appearance settings were restored; everything else stayed
    -- at whatever global state happened to be active, which is why applying
    -- a saved theme "sometimes worked and sometimes did nothing". Legacy
    -- records (no snapshot flag) keep the old partial behaviour for safety.
    if theme.snapshot == 1 then
        text_color_mode = theme.text_color_mode == "custom" and "custom" or "theme"        text_color_hex = normalizeCssHex(theme.text_color_hex)
        bg_color_mode = theme.bg_color_mode == "custom" and "custom" or "theme"
        bg_color_hex = normalizeCssHex(theme.bg_color_hex)
        local um = theme.underline_mode
        underline_mode = (um == "follow_font" or um == "theme" or um == "custom" or um == "off")
            and um or "follow_font"
        underline_hex = normalizeHex(theme.underline_hex)
        -- v3.27: ui_bg_enabled is NOT restored from the snapshot; it is
        -- derived from page_mode below. page_fit is kept for compatibility
        -- with old snapshots but has no menu entry anymore (always contain).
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
        -- v1.5: a built-in preset is a COLOUR preset and carries no snapshot
        -- flag. Without this branch the three colour slots stayed on whatever
        -- mode was last used, so after picking 自定义颜色 (or applying a theme
        -- that was saved with a custom colour) tapping any preset changed
        -- nothing on screen: the old custom hex kept painting the text.
        -- A preset therefore always takes the colour slots over.
        text_color_mode = "theme"
        bg_color_mode = "theme"
        if underline_mode == "custom" or underline_mode == "off" then
            underline_mode = "theme"
        end
        suite_settings:saveSetting(TEXT_COLOR_MODE_KEY, text_color_mode)
        suite_settings:saveSetting(BG_COLOR_MODE_KEY, bg_color_mode)
        suite_settings:saveSetting(UNDERLINE_MODE_KEY, underline_mode)
    end

    -- Page mode is carried by both legacy and snapshot themes. "auto" was
    -- retired in v3.25, so normalise it to plain text instead of restoring a
    -- mode that no longer exists.
    local pm = theme.page_mode
    if pm == "text" or pm == "comic" or pm == "auto" then
        page_mode = (pm == "comic") and "comic" or "text"
        suite_settings:saveSetting(PAGE_MODE_KEY, page_mode)
    end
    -- v3.29: whatever else the snapshot says, the UI layer follows the mode
    -- AND the device class. Themes never carry the colour-eink switch.
    ui_bg_enabled = deriveUiBgEnabled()
    suite_settings:saveSetting(UI_BG_KEY, ui_bg_enabled)

    -- Background image: a snapshot restores the ONE shared path exactly,
    -- including "no image" (which legacy themes could not express -- applying
    -- one never cleared the current wallpaper). Legacy records only overwrite
    -- when they really carry a path, so old partial themes cannot wipe it.
    -- v3.31: 不再有独立夜间图；旧主题里的 bg_image_night 一律忽略并清空。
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
    applyUnderlineColor(self)
    refreshAll()
    if not quiet then
        -- v3.30: the "字段不全" warning belongs to LEGACY USER themes only.
        -- Built-in presets intentionally carry no snapshot flag (they are
        -- colour presets, not full-state snapshots), and used to trigger the
        -- misleading warning on every single tap.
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

-- Runs on the NEXT UI tick, after the InputDialog is fully closed. Builds a
-- brand-new list instead of appending to savedThemes() (which is the live
-- suite_settings.data.themes table the menu may still be iterating).
function ThemeSuite:commitNewTheme(name)
    if type(name) ~= "string" or name == "" then return end
    if not margin_h or not margin_t or not margin_b then
        adoptCurrentMargins(self)
    end
    -- v3.26: record what the user ACTUALLY sees, not the underlying preset.
    -- Before this, a theme saved after setting 字体颜色/背景色 to a custom
    -- colour stored the built-in preset's colours (current.day/night), so
    -- applying it later looked like "the theme did nothing".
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
    local theme = {
        key = key,
        label = name,
        user = true,
        snapshot = 1,   -- v3.26 full snapshot; records without it are legacy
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
        bg_color_mode = bg_color_mode,
        bg_color_hex = bg_color_hex,
        underline_mode = underline_mode,
        underline_hex = underline_hex,
        ui_bg_enabled = ui_bg_enabled,
        page_mode = page_mode,
        page_fit = page_fit,
        margin_mode = margin_mode,
        margins = { h = margin_h, t = margin_t, b = margin_b },
        bg_image = bg_image,
        -- v3.31: single shared image; the night field is kept only so old
        -- readers of this snapshot do not see a missing key.
        bg_image_night = nil,
        bg_image_set = true,
    }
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

-- Pick a single image via KOReader's standard file chooser.
-- v3.31: one shared image for BOTH day and night (no is_night argument).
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
                suite_settings:saveSetting(key, path)
                safeFlush(suite_settings, "suite settings")
                bg_image = path
                syncMarginsToTheme()  -- keep the current theme's bg image in sync
                self:applyBackgroundImage()
                refreshAll()
                if self:effectivePageMode() == "comic" and not comic_keep_bg then
                    -- Don't leave the user staring at an apparently broken picker.
                    UIManager:show(InfoMessage:new{
                        text = _("已保存背景图，但当前没勾「文字书模式」（漫画模式），漫画下不铺背景图，所以这本漫画上看不到它。勾选「文字书模式」即可显示（留白也会重新露出花纹）。"),
                        timeout = 12,
                    })
                else
                    notify(T(_("已设置背景图：%1"), path:match("([^/]+)$") or path))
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

-- Translucent blue tints for layering a solid color OVER the background image.
local BLUE_TINTS = {
    { _("淡蓝 20%"), "#0066FF33" },
    { _("中蓝 35%"), "#0066FF59" },
    { _("浓蓝 50%"), "#0066FF80" },
    { _("深蓝 65%"), "#0033CCA6" },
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
            -- v3.31: 字体色 / 背景色 / 下划线色 共用同一套统一色卡组.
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
            -- v3.24: make it a real checkable item so the state is visible
            -- instead of being a blind one-shot action.
            checked_func = function()
                return a.get_mode() == "custom" and a.get_hex() == "transparent"
            end,
            check_callback_updates_menu = true,
            callback = function(tm)
                self:setColorHex(kind, "transparent")
                refreshMenuItem(tm)
            end,
        }
        local tints = {}
        for _i, tint in ipairs(BLUE_TINTS) do
            tints[#tints + 1] = {
                text = tint[1] .. "  " .. tint[2],
                callback = function() self:setColorHex(kind, tint[2]) end,
            }
        end
        items[#items + 1] = {
            text = _("蓝色蒙版（叠加背景图）"),
            sub_item_table = tints,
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

-- The "front light"-style popup: three rows of equal-step blocks in ONE
-- dialog, v3.28 = 0..400 in 40 intervals of 10 (41 ticks), ± also 10,
-- tap the row label for exact numeric input. Values are read from KOReader's
-- own margins and written back through its native margin events
-- (applyMargins), so this never fights the built-in margin menu.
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
    -- v3.22: exact numeric input now lives INSIDE the block dialog (tap the
    -- row label / value). No separate "精确输入（数字）" submenu anymore;
    -- only the "three at once" helper stays in this menu.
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
    -- v3.25: "auto" retired together with the heuristic probe.
    if mode ~= "text" and mode ~= "comic" then return end
    if mode == page_mode then return end
    -- v3.24: state + persistence are synchronous so the checkmark repaints
    -- on the same tap; defer only the layout/background work.
    page_mode = mode
    suite_settings:saveSetting(PAGE_MODE_KEY, mode)
    -- v3.29: derived from BOTH page mode and device class. A colour panel
    -- keeps the engine-level path even in text mode.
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
    installUnderlinePatch()
    installUiLayerHooks()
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
        -- v3.20.1: retry the hooks now that a real document exists. The
        -- CreDocument class can be derived from the instance's metatable even
        -- if require("document/credocument") failed during plugin init.
        installUiLayerHooks(self.ui.document)
        self:refreshEffectiveMode()
        self:applyPageMode()
        self:applyBackgroundImage()
        -- v3.27: if the previous session ended in comic mode, KOReader can
        -- restore native 0 margins while page_mode is already "text". That
        -- is the same "all spacing became 0" bug across a restart. Only in
        -- that exact case (native all-zero + we hold real text margins) do
        -- we restore our preserved values before adopting anything.
        if page_mode == "text" and margin_h and margin_t and margin_b
            and (margin_h > 0 or margin_t > 0 or margin_b > 0) then
            local nh, nt, nb = nativeMargins(self)
            if nh == 0 and nt == 0 and nb == 0 then
                self._last_margin_signature = nil
                self:applyMargins()
            end
        end
        -- v3.23: automatic entry point must NEVER impose the plugin's stored
        -- margins. KOReader restores the last used margins by itself; just
        -- adopt whatever it applied (so our theme/state stays truthful).
        syncFromNativeMargins(self)
    end, "reader ready apply")
end

-- Menu text MUST be a non-empty string: TouchMenuItem renders it with
-- TextWidget, whose `_is_empty` path draws nothing at all while the row stays
-- tappable. That is exactly the "blank but clickable first row" symptom.
-- Numbering also makes every row identifiable even if a theme has no label.
-- v3.30: inline "§<hex> … §r" colour syntax in TextWidget. When available,
-- TouchMenu
-- rows are rendered through the very same TextWidget, so the preset name can
-- be drawn in its OWN font colour -- "太阳雨标题就是蓝色字 / 复古就是黑字".
-- Detect it instead of depending on it: string.dump of updateSize contains
-- the private "_color_segments" cache marker.
-- Without the patch we must NOT emit § markers (they would show as garbage),
-- so fall back to a plain "（蓝字·米白底）" description.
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
    -- v3.26: old user themes are partial records (and may have been rewritten
    -- by the pre-v3.26 auto-sync). Mark them so "sometimes it works" is
    -- explainable on screen; deleting + saving again creates a full snapshot.
    local suffix = (theme.user and theme.snapshot ~= 1) and _(" ·旧") or ""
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

-- v3.30: exact colour values are one long-press away, so the preview can be
-- verified even on a B&W panel where the inline tint is invisible.
local function themeHelpText(theme, deletable)
    local gesture = deletable and _("长按可删除此主题") or _("预设主题不可删除")
    local d, n = theme.day, theme.night
    if not deletable and type(d) == "table" and type(n) == "table" then
        return T(_("点击应用；%1\n白天：字色 %2 / 底色 %3\n夜间：字色 %4 / 底色 %5"),
            gesture, tostring(d.fg), tostring(d.bg), tostring(n.fg), tostring(n.bg))
    end
    return T(_("点击应用；%1"), gesture)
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
    -- A read-only header: if even this line is blank, the problem is UI
    -- rendering (font/colour patches), not the theme data.
    -- v3.30: 我的主题 spells out the long-press gesture; the preset menu
    -- spells out how the font-colour preview is shown.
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
            -- v3.26: show WHICH theme is actually active, so "did applying it
            -- do anything?" is answerable at a glance. The state flip happens
            -- in nextTick, so opt out of TouchMenu's immediate repaint and
            -- refresh explicitly once applyTheme() has finished (v3.24 rule).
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

-- v1.4: setFullRefreshRate() removed together with its menu entry. KOReader
-- already ships the same knob (屏幕 → 全刷频率 = full_refresh_count), and two
-- UIs writing one setting is exactly how they drift apart.

-- Restore the look the plugin has on a fresh install: first built-in theme
-- (黑白·常规), no wallpaper, no custom colours, no underline override,
-- default page mode. Saved ("我的主题") themes are kept.
function ThemeSuite:confirmResetToDefaults()
    UIManager:show(ConfirmBox:new{
        text = _("重置为默认设置？\n\n当前主题回到「黑白·常规」，清除背景图、字体色/背景色自定义、下划线色自定义、页面模式与边距覆盖；页面模式回到「文字书」，彩墨屏开关一并清掉。同时删除插件写入 KOReader 原生设置的 cre_background_image，避免关插件后背景残留。\n\n⚠️ 关闭或禁用插件前请务必先执行一次本重置。「我的主题」里保存的主题不会删除。"),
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
    -- v1.2: grouped entries instead of fourteen flat ones. Gone for good: the
    -- two 诊断 entries (state dump + flash watcher) and the one-screen 说明
    -- wall -- their content lives in README.md instead.
    -- v1.4: the 每 N 页全刷 switch is gone too (KOReader's own 屏幕 → 全刷频率
    -- does the same job), and 重置 moved to the FIRST slot: it is the one entry
    -- you must find before disabling the plugin, so it should not be buried.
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
                text = _("预设主题 v1.5.3"),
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
                        text = _("背景色（显示背景图需勾「透明」）"),
                        sub_item_table = self:buildColorMenu("bg"),
                    },
                    {
                        text = _("下划线颜色（联动 fulltextunderline）"),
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
                },
            },
            {
                text = _("边距（随主题保存）"),
                sub_item_table = self:buildMarginMenu(),
                help_text = _("边距交给 KOReader 原版排版，只是把数值记进主题快照：换主题/换书时按快照重设。"),
            },
            {
                -- v1.4: the old 页面 group is flattened into the top level --
                -- three taps to reach 全刷频率 was one level too deep.
                -- Checked = text book (UI-layer wallpaper on, saved margins
                -- restored); unchecked = comic / full-page images (UI layer
                -- off, runtime margins zero).
                text = _("文字书模式（看漫画勿勾）"),
                checked_func = function() return page_mode == "text" end,
                check_callback_updates_menu = true,
                callback = function(touchmenu_instance)
                    self:setPageMode(page_mode == "text" and "comic" or "text")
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
