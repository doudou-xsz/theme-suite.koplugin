--[[
AlphaBlocksWidget — 背景图「透明度」方块选择器（0–100，每格 5）。

和 themesuite_marginblocks 的边距弹框同款外观，但交互按用户要求改了三处：
    1) 框体可拖动（按住框内任意空白处拖），方便把框挪开、露出底下的背景图；
    2) 每次改值（点方块 / − ＋ / 最小 / 最大 / 精确输入）都立刻回调调用方，
       由调用方重铺背景图 —— 实时看到图片效果，不点「应用」不落盘；
    3) 只有「应用」（或「取消」/ ✕）才关掉弹框；「取消」把值还原成打开时的值。

0..100 等分 20 份 → 21 个刻度方块（含 0），步长与 − ＋ 都是 5。

模块名带 "themesuite_" 前缀，避免裸模块名撞车；循环变量不用 `_`
（`gettext` 的翻译函数），一律用 _i / _j。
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
local MovableContainer = require("ui/widget/container/movablecontainer")
local Size = require("ui/size")
local SpinWidget = require("ui/widget/spinwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local AlphaBlocksWidget = InputContainer:extend{
    is_always_active = true,
    step = 5,
    max_value = 100,
    num_blocks = nil,       -- computed in init(): max_value/step + 1
    value = 0,              -- 0 = 完全显示图片，100 = 图片完全看不见
    original_value = nil,   -- value on open, restored by 「取消」
    on_change = nil,        -- live preview: called on EVERY value change
    on_apply = nil,         -- called with the value when 「应用」 is tapped
    on_cancel = nil,        -- called with original_value when leaving without applying
}

function AlphaBlocksWidget:init()
    self.screen_width = Screen:getWidth()
    self.screen_height = Screen:getHeight()
    self.width = math.floor(self.screen_width * 0.9)
    self.inner_width = self.width - 2 * Size.padding.large
    self.button_width = math.floor(self.inner_width / 4)
    self.header_width = self.inner_width - 2 * self.button_width
    self.medium_font_face = Font:getFace("ffont")
    self.num_blocks = math.floor(self.max_value / self.step) + 1
    self.value = self:clamp(self.value)
    self.original_value = self.value
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    self:build()
end

-- Snap to the nearest tick: every accepted value is a multiple of `step`,
-- so the block bar and the number always agree.
function AlphaBlocksWidget:clamp(value)
    if type(value) ~= "number" then return 0 end
    value = math.floor(value / self.step + 0.5) * self.step
    if value < 0 then return 0 end
    if value > self.max_value then return self.max_value end
    return value
end

function AlphaBlocksWidget:valueToPos(value)
    local pos = math.floor(value / self.step + 0.5) + 1
    if pos < 1 then return 1 end
    if pos > self.num_blocks then return self.num_blocks end
    return pos
end

function AlphaBlocksWidget:headText()
    return T(_("背景图透明度：%1% / %2%"), tostring(self.value),
        tostring(self.max_value))
end

-- Tap the title to type an exact number (still snapped to `step`).
-- The dialog stays open; only the wallpaper is previewed until 「应用」.
function AlphaBlocksWidget:showInput()
    local spin = SpinWidget:new{
        title_text = T(_("背景图透明度（0–%1，每格 %2）"), self.max_value, self.step),
        value = self.value,
        value_min = 0,
        value_max = self.max_value,
        value_step = self.step,
        value_hold_step = self.step * 5,
        callback = function(spin_widget)
            self:setValue(spin_widget.value)
        end,
    }
    UIManager:show(spin)
end

-- Value change = immediate live preview through on_change; widgets are looked
-- up from self instead of closures so nothing can capture a nil upvalue.
function AlphaBlocksWidget:setValue(value)
    local v = self:clamp(value)
    if v == self.value then
        -- Still refresh once: the caller may have rebuilt the wallpaper.
        UIManager:setDirty(self, "ui")
        return
    end
    self.value = v
    if self.header then
        -- Button:setText(text, width): pass the CURRENT width to keep the
        -- frame intact instead of rebuilding the whole button.
        self.header:setText(self:headText(), self.header_width)
    end
    if self.bar then
        self.bar.position = self:valueToPos(v)
        self.bar:update()
    end
    UIManager:setDirty(self, "ui")
    if self.on_change then self.on_change(v) end
end

function AlphaBlocksWidget:build()
    local vgroup = VerticalGroup:new{ align = "center" }
    table.insert(vgroup, TitleBar:new{
        title = T(_("背景图透明度（0–%1，每格 %2 · 按住框体可拖动）"),
            self.max_value, self.step),
        width = self.width,
        align = "left",
        with_bottom_line = true,
        title_shrink_font_to_fit = true,
        close_callback = function() self:onCancel() end,
        show_parent = self,
    })

    local span = VerticalSpan:new{ width = Size.span.vertical_default }
    -- The header is a button; tapping it opens exact numeric input.
    self.header = Button:new{
        text = self:headText(),
        width = self.header_width,
        show_parent = self,
        callback = function() self:showInput() end,
    }
    self.bar = ButtonProgressWidget:new{
        width = self.inner_width,
        font_size = 20,
        padding = 0,
        thin_grey_style = false,
        num_buttons = self.num_blocks,
        position = self:valueToPos(self.value),
        callback = function(i)
            self:setValue((i - 1) * self.step)
        end,
        show_parent = self,
        enabled = true,
    }

    local minus = Button:new{
        text = "−", width = self.button_width, show_parent = self,
        callback = function() self:setValue(self.value - self.step) end,
    }
    local plus = Button:new{
        text = "＋", width = self.button_width, show_parent = self,
        callback = function() self:setValue(self.value + self.step) end,
    }
    local min_btn = Button:new{
        text = _("最小"), width = self.button_width, show_parent = self,
        callback = function() self:setValue(0) end,
    }
    local max_btn = Button:new{
        text = _("最大"), width = self.button_width, show_parent = self,
        callback = function() self:setValue(self.max_value) end,
    }
    local spacer = HorizontalSpan:new{
        width = math.floor((self.inner_width - 4 * self.button_width) / 3),
    }
    local above = HorizontalGroup:new{ align = "center", minus, self.header, plus }
    local below = HorizontalGroup:new{
        align = "center", min_btn, spacer, spacer, max_btn,
    }
    table.insert(vgroup, span)
    table.insert(vgroup, above)
    table.insert(vgroup, span)
    table.insert(vgroup, self.bar)
    table.insert(vgroup, span)
    table.insert(vgroup, below)
    table.insert(vgroup, VerticalSpan:new{ width = Size.span.vertical_large })

    local buttons = ButtonTable:new{
        width = self.width - 2 * Size.padding.default,
        buttons = { {
            { text = _("应用"), callback = function() self:onApply() end },
            { text = _("取消"), callback = function() self:onCancel() end },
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
    -- MovableContainer: hold + drag the frame out of the way while the
    -- wallpaper is being previewed underneath. Centred by the outer
    -- CenterContainer, exactly like KOReader's own dialogs.
    self.movable = MovableContainer:new{
        frame,
    }
    self[1] = CenterContainer:new{
        dimen = Geom:new{ w = self.screen_width, h = self.screen_height },
        self.movable,
    }
end

function AlphaBlocksWidget:onApply()
    local value = self.value
    UIManager:close(self)
    if self.on_apply then self.on_apply(value) end
end

function AlphaBlocksWidget:onCancel()
    local restored = self.original_value
    UIManager:close(self)
    if self.on_cancel then self.on_cancel(restored) end
end

return AlphaBlocksWidget
