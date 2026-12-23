--[[
MarginBlocksWidget — 仿 KOReader「前光」弹框的方块式边距选择器。

一个独立浮层里同时放 3 组方块（左右边距 / 上边距 / 下边距），每组：
    可点标题（当前值/上限） / 一排等份方块 / − ＋ 最小 最大
点方块（或 − ＋ / 最小 / 最大）只改内存与显示，点「应用」一次性把 3 个值
交给调用方，由调用方通过 KOReader 原生事件落盘，避免墨水屏每点一次就重排。

v3.22 档位（按实机反馈重做），v3.28 只放宽上限：
  * 上限 400 明写在标题栏和每行标题里（「左右边距：40 / 400」）；
  * 步长 10，0..400 等分 40 份间隔 -> 41 个刻度方块（含 0），每块 10；
    （v3.22 曾把上限压到 200 = 20 份 / 21 格，实机反馈极限背景图不够用）
  * − / ＋ 每次只加减 10，方便微调（旧版一块 40、± 也是 40）；
  * 点标题上的数字弹出 SpinWidget 可精确输入任意整数（步长 1、长按 10），
    因此不再需要菜单里独立的「精确输入（数字）」入口。
注意：本文件被 main.lua 用 pcall(require) 守卫加载，模块名特意加了
"themesuite_" 前缀 —— pluginloader.lua 会把所有插件目录塞进 package.path，
裸模块名（如 "presets"）会和别的插件撞 package.loaded 缓存（v3.12 的坑）。

`gettext` 的 `_` 是翻译函数，循环变量一律用 _i / _j（v3.9 crash.log 实证）。
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonProgressWidget = require("ui/widget/buttonprogresswidget")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local SpinWidget = require("ui/widget/spinwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local MarginBlocksWidget = InputContainer:extend{
    is_always_active = true,
    step = 10,
    max_value = 400,
    num_blocks = nil,      -- computed in init(): max_value/step + 1
    values = nil,          -- { h, t, b } in unscaled units
    apply_callback = nil,
    close_callback = nil,
}

local SPECS = {
    { key = "h", label = _("左右边距") },
    { key = "t", label = _("上边距") },
    { key = "b", label = _("下边距") },
}

function MarginBlocksWidget:init()
    self.screen_width = Screen:getWidth()
    self.screen_height = Screen:getHeight()
    self.width = math.floor(self.screen_width * 0.9)
    self.inner_width = self.width - 2 * Size.padding.large
    self.button_width = math.floor(self.inner_width / 4)
    self.header_width = self.inner_width - 2 * self.button_width
    self.medium_font_face = Font:getFace("ffont")
    self.num_blocks = math.floor(self.max_value / self.step) + 1
    local v = self.values or {}
    self.values = {
        self:clamp(v.h or 0), self:clamp(v.t or 0), self:clamp(v.b or 0),
    }
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    self:build()
end

-- v3.22: no rounding to `step` anymore. The number button allows exact
-- integer input (e.g. 7); the square bar simply shows the nearest tick.
function MarginBlocksWidget:clamp(value)
    if type(value) ~= "number" then return 0 end
    value = math.floor(value)
    if value < 0 then return 0 end
    if value > self.max_value then return self.max_value end
    return value
end

function MarginBlocksWidget:valueToPos(value)
    local pos = math.floor(value / self.step + 0.5) + 1
    if pos < 1 then return 1 end
    if pos > self.num_blocks then return self.num_blocks end
    return pos
end

-- The upper bound is part of EVERY row's label: "左右边距：40 / 400".
function MarginBlocksWidget:headText(idx)
    return T(_("%1：%2 / %3"), SPECS[idx].label,
        tostring(self.values[idx]), tostring(self.max_value))
end

-- Tap the value/label to type an exact number. No document re-layout here:
-- only the in-dialog value changes until "应用".
function MarginBlocksWidget:showInput(idx)
    local spin = SpinWidget:new{
        title_text = T(_("%1（0–%2）"), SPECS[idx].label, self.max_value),
        value = self.values[idx],
        value_min = 0,
        value_max = self.max_value,
        value_step = 1,
        value_hold_step = self.step,
        callback = function(spin_widget)
            self:setValue(idx, spin_widget.value)
        end,
    }
    UIManager:show(spin)
end

-- Only the value/label changes; no document re-layout until "应用".
-- Header/bar are looked up from self.rows instead of being passed through
-- closures: `local bar = Widget:new{ callback = function() bar:update() end }`
-- would capture a *global* nil (the local isn't in scope on the right-hand
-- side yet). That was the v3.14 crash (crash (1).log, line 95, "attempt to
-- index local 'bar' (a nil value)").
function MarginBlocksWidget:setValue(idx, value)
    self.values[idx] = self:clamp(value)
    local row = self.rows and self.rows[idx]
    local header = row and row.header
    local bar = row and row.bar
    if header then
        -- Button:setText(text, width): pass the CURRENT width to keep the
        -- frame intact instead of rebuilding the whole button.
        header:setText(self:headText(idx), self.header_width)
    end
    if bar then
        bar.position = self:valueToPos(self.values[idx])
        bar:update()
    end
    UIManager:setDirty(self, "ui")
end

function MarginBlocksWidget:build()
    self.rows = {}
    local vgroup = VerticalGroup:new{ align = "center" }
    table.insert(vgroup, TitleBar:new{
        title = T(_("边距（0–%1，每格 %2 · 点数字精确输入）"),
            self.max_value, self.step),
        width = self.width,
        align = "left",
        with_bottom_line = true,
        title_shrink_font_to_fit = true,
        close_callback = function() self:onClose() end,
        show_parent = self,
    })

    local span = VerticalSpan:new{ width = Size.span.vertical_default }
    for _i, spec in ipairs(SPECS) do
        local idx = _i
        -- v3.22: the header IS a button. Tapping it opens exact numeric input,
        -- so the separate "精确输入（数字）" menu entry is no longer needed.
        local header = Button:new{
            text = self:headText(idx),
            width = self.header_width,
            show_parent = self,
            callback = function() self:showInput(idx) end,
        }
        local bar = ButtonProgressWidget:new{
            width = self.inner_width,
            font_size = 20,
            padding = 0,
            thin_grey_style = false,
            num_buttons = self.num_blocks,
            position = self:valueToPos(self.values[idx]),
            callback = function(i)
                self:setValue(idx, (i - 1) * self.step)
            end,
            show_parent = self,
            enabled = true,
        }
        self.rows[idx] = { header = header, bar = bar }
        local minus = Button:new{
            text = "−", width = self.button_width, show_parent = self,
            callback = function()
                self:setValue(idx, self.values[idx] - self.step)
            end,
        }
        local plus = Button:new{
            text = "＋", width = self.button_width, show_parent = self,
            callback = function()
                self:setValue(idx, self.values[idx] + self.step)
            end,
        }
        local min_btn = Button:new{
            text = _("最小"), width = self.button_width, show_parent = self,
            callback = function() self:setValue(idx, 0) end,
        }
        local max_btn = Button:new{
            text = _("最大"), width = self.button_width, show_parent = self,
            callback = function()
                self:setValue(idx, self.max_value)
            end,
        }
        local spacer = HorizontalSpan:new{
            width = math.floor((self.inner_width - 4 * self.button_width) / 3),
        }
        local above = HorizontalGroup:new{ align = "center", minus, header, plus }
        local below = HorizontalGroup:new{
            align = "center", min_btn, spacer, spacer, max_btn,
        }
        table.insert(vgroup, span)
        table.insert(vgroup, above)
        table.insert(vgroup, span)
        table.insert(vgroup, bar)
        table.insert(vgroup, span)
        table.insert(vgroup, below)
        table.insert(vgroup, VerticalSpan:new{ width = Size.span.vertical_large })
    end

    local buttons = ButtonTable:new{
        width = self.width - 2 * Size.padding.default,
        buttons = { {
            { text = _("应用"), callback = function() self:onApply() end },
            { text = _("取消"), callback = function() self:onClose() end },
        } },
        zero_sep = true,
        show_parent = self,
    }
    table.insert(vgroup, buttons)

    local frame = FrameContainer:new{
        radius = Size.radius.window,
        padding = 0,
        margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        vgroup,
    }
    self[1] = CenterContainer:new{
        dimen = Geom:new{ w = self.screen_width, h = self.screen_height },
        frame,
    }
end

function MarginBlocksWidget:onApply()
    local out = { h = self.values[1], t = self.values[2], b = self.values[3] }
    self:onClose()
    if self.apply_callback then self.apply_callback(out) end
end

function MarginBlocksWidget:onClose()
    UIManager:close(self)
    if self.close_callback then self.close_callback() end
end

return MarginBlocksWidget
