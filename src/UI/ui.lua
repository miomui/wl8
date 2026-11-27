local UI = {}
UI.__index = UI

UI.TITLE = "wl8"
UI.BAR_H = 26

local FONT_PATH = "src/UI/font/PressStart2P-Regular.ttf"

-- Строгая 4-цветная 8-битная палитра
local C_BLACK = { 0x00 / 255, 0x00 / 255, 0x00 / 255, 1.0 } -- #000000
local C_DARK  = { 0x7C / 255, 0x7C / 255, 0x7C / 255, 1.0 } -- #7C7C7C
local C_LIGHT = { 0xBC / 255, 0xBC / 255, 0xBC / 255, 1.0 } -- #BCBCBC
local C_WHITE = { 0xFC / 255, 0xFC / 255, 0xFC / 255, 1.0 } -- #FCFCFC
local C_DIM   = { 0, 0, 0, 0.65 }

local TABS = {
    { id = "graphics", label = "GRAPHICS" },
    { id = "controls", label = "CONTROLS" },
    { id = "rom",      label = "ROM"      },
}

local GFX_ORDER = { "UPSCALE", "SHADER", "FILTER", "SCALE", "OVERSCAN", "BRIGHTNESS", "CONTRAST" }

local CTRL_ORDER = {
    { id = "UP",         label = "UP"         },
    { id = "DOWN",       label = "DOWN"       },
    { id = "LEFT",       label = "LEFT"       },
    { id = "RIGHT",      label = "RIGHT"      },
    { id = "B",          label = "B"          },
    { id = "A",          label = "A"          },
    { id = "TURBO_B",    label = "TURBO B"    },
    { id = "TURBO_A",    label = "TURBO A"    },
    { id = "SELECT",     label = "SELECT"     },
    { id = "START",      label = "START"      },
    { id = "SAVE_STATE", label = "SAVE STATE" },
    { id = "LOAD_STATE", label = "LOAD STATE" },
    { id = "NEXT_SLOT",  label = "SAVE SLOT"  },
}

local MAX_ROM_ROWS = 8

local function setColor(c)
    love.graphics.setColor(c[1], c[2], c[3], c[4])
end

local function inRect(px, py, r)
    return r and px >= r.x and px <= r.x + r.w and py >= r.y and py <= r.y + r.h
end

local function drawBox(x, y, w, h, border_col)
    love.graphics.setLineStyle("rough")
    setColor(C_BLACK)
    love.graphics.rectangle("fill", x, y, w, h)
    love.graphics.setLineWidth(2)
    setColor(border_col or C_WHITE)
    love.graphics.rectangle("line", x + 1, y + 1, w - 2, h - 2)
    love.graphics.setLineWidth(1)
end

local function drawButton(r, label, mx, my, active, fh, disabled)
    if disabled then
        setColor(C_BLACK)
        love.graphics.rectangle("fill", r.x, r.y, r.w, r.h)
        setColor(C_DARK)
        love.graphics.rectangle("line", r.x + 0.5, r.y + 0.5, r.w - 1, r.h - 1)
        love.graphics.printf(label, r.x, r.y + math.floor((r.h - fh) / 2), r.w, "center")
        return
    end

    local hov = inRect(mx, my, r)
    if active or hov then
        setColor(C_WHITE)
        love.graphics.rectangle("fill", r.x, r.y, r.w, r.h)
        setColor(C_BLACK)
    else
        setColor(C_BLACK)
        love.graphics.rectangle("fill", r.x, r.y, r.w, r.h)
        setColor(C_LIGHT)
        love.graphics.rectangle("line", r.x + 0.5, r.y + 0.5, r.w - 1, r.h - 1)
        setColor(C_LIGHT)
    end
    love.graphics.printf(label, r.x, r.y + math.floor((r.h - fh) / 2), r.w, "center")
end

local function truncate(str, max_chars)
    if #str > max_chars then
        return str:sub(1, max_chars - 3) .. "..."
    end
    return str
end

function UI.new()
    local font
    local ok8, f8 = pcall(love.graphics.newFont, FONT_PATH, 8)
    if ok8 and f8 then
        f8:setFilter("nearest", "nearest")
        font = f8
        love.graphics.setFont(font)
    else
        font = love.graphics.getFont()
    end

    local ok_icon, icon_data = pcall(love.image.newImageData, "src/UI/icon.png")
    if ok_icon and icon_data then
        pcall(love.window.setIcon, icon_data)
    end

    -- 8x8 логотип для самого UI
    local logo = nil
    local ok_logo, logo_data = pcall(love.image.newImageData, "src/UI/wl8.png")
    if ok_logo and logo_data then
        if not ok_icon then
            pcall(love.window.setIcon, logo_data)
        end
        logo = love.graphics.newImage(logo_data)
        logo:setFilter("nearest", "nearest")
    end

    local tab_rects = {}
    for i = 1, #TABS do
        tab_rects[i] = { id = TABS[i].id, label = TABS[i].label, x = 0, y = 0, w = 0, h = 0 }
    end

    local gfx_rects = {}
    for i = 1, #GFX_ORDER do
        gfx_rects[i] = { x = 0, y = 0, w = 0, h = 0 }
    end

    local ctrl_rects = {}
    for i = 1, #CTRL_ORDER do
        ctrl_rects[i] = { x = 0, y = 0, w = 0, h = 0 }
    end

    local rom_row_rects = {}
    for i = 1, MAX_ROM_ROWS do
        rom_row_rects[i] = { x = 0, y = 0, w = 0, h = 0 }
    end

    local self = setmetatable({
        font        = font,
        fh          = font:getHeight(),
        logo        = logo,
        bar_visible = true,
        active_tab  = nil,
        tab_rects   = tab_rects,
        panel_rect  = { x = 0, y = 0, w = 0, h = 0 },

        -- Graphics
        gfx_idx        = 1,
        gfx_col_split  = 148,
        gfx_rects      = gfx_rects,
        gfx_reset_rect = { x = 0, y = 0, w = 0, h = 0 },

        -- Controls (keyboard / gamepad)
        ctrl_mode       = "keyboard",
        ctrl_idx        = 1,
        waiting_key     = false,
        ctrl_rects      = ctrl_rects,
        ctrl_kb_rect    = { x = 0, y = 0, w = 0, h = 0 },
        ctrl_gp_rect    = { x = 0, y = 0, w = 0, h = 0 },
        ctrl_reset_rect = { x = 0, y = 0, w = 0, h = 0 },

        -- ROM
        roms          = {},
        rom_idx       = 1,
        rom_scroll    = 0,
        rom_scan_t    = 0,
        rom_row_rects = rom_row_rects,
        btn_open_rect = { x = 0, y = 0, w = 0, h = 0 },
        btn_load_rect = { x = 0, y = 0, w = 0, h = 0 },

        error_msg  = "",
        notice     = "",
        notice_t   = 0,
        fps_timer  = 0,
        fps_cached = 0,
    }, UI)

    self:scanRoms()
    return self
end

function UI:isOpen()
    return self.active_tab ~= nil
end

function UI:close()
    self.active_tab = nil
    self.waiting_key = false
end

function UI:openTab(tab_id)
    if self.active_tab == tab_id then
        self:close()
    else
        self.active_tab = tab_id
        self.waiting_key = false
        if tab_id == "rom" then
            self:scanRoms()
            self.rom_scan_t = 0
        end
    end
end

function UI:setError(msg)
    self.error_msg = msg or ""
end

function UI:notify(msg, duration)
    self.notice = tostring(msg)
    self.notice_t = duration or 1.5
end

function UI:update(dt)
    if self.notice_t > 0 then
        self.notice_t = math.max(0, self.notice_t - dt)
    end

    self.fps_timer = self.fps_timer + dt
    if self.fps_timer >= 0.25 then
        self.fps_timer = 0
        self.fps_cached = love.timer.getFPS()
    end

    if self.active_tab == "rom" then
        self.rom_scan_t = self.rom_scan_t + dt
        if self.rom_scan_t >= 0.5 then
            self.rom_scan_t = 0
            self:scanRoms()
        end
    end
end

function UI:scanRoms()
    local list = {}
    if love.filesystem.getInfo("ROMS", "directory") then
        local items = love.filesystem.getDirectoryItems("ROMS")
        for i = 1, #items do
            local name = items[i]
            if name:lower():match("%.nes$") then
                table.insert(list, name)
            end
        end
        table.sort(list)
    end
    self.roms = list
    if #list == 0 then
        self.rom_idx = 0
        self.rom_scroll = 0
    else
        if self.rom_idx < 1 or self.rom_idx > #list then
            self.rom_idx = 1
        end
        self.rom_scroll = math.max(0, math.min(self.rom_scroll, math.max(0, #list - MAX_ROM_ROWS)))
    end
end

function UI:openRomsFolder()
    if love.filesystem.createDirectory("ROMS") then
        pcall(love.system.openURL, "file://" .. love.filesystem.getSaveDirectory() .. "/ROMS")
        self:scanRoms()
    end
end

-- === Верхняя панель ===

function UI:drawTopBar(nes)
    if not self.bar_visible then return end

    love.graphics.setFont(self.font)
    local fh = self.fh
    local ww = love.graphics.getWidth()
    local mx, my = love.mouse.getPosition()

    setColor(C_BLACK)
    love.graphics.rectangle("fill", 0, 0, ww, UI.BAR_H)
    setColor(C_DARK)
    love.graphics.rectangle("fill", 0, UI.BAR_H - 2, ww, 2)

    local x = 6
    if self.logo then
        setColor(C_WHITE)
        love.graphics.draw(self.logo, x, 4, 0, 2, 2)
        x = x + 22
    end

    for i = 1, #TABS do
        local r = self.tab_rects[i]
        local tw = self.font:getWidth(r.label)
        r.x = x
        r.y = 3
        r.w = tw + 16
        r.h = 18

        local is_active = (self.active_tab == r.id)
        local is_hov = inRect(mx, my, r)

        if is_active then
            setColor(C_WHITE)
            love.graphics.rectangle("fill", r.x, r.y, r.w, r.h)
            setColor(C_BLACK)
        elseif is_hov then
            setColor(C_BLACK)
            love.graphics.rectangle("fill", r.x, r.y, r.w, r.h)
            setColor(C_WHITE)
            love.graphics.rectangle("line", r.x + 0.5, r.y + 0.5, r.w - 1, r.h - 1)
            setColor(C_WHITE)
        else
            setColor(C_BLACK)
            love.graphics.rectangle("fill", r.x, r.y, r.w, r.h)
            setColor(C_DARK)
            love.graphics.rectangle("line", r.x + 0.5, r.y + 0.5, r.w - 1, r.h - 1)
            setColor(C_LIGHT)
        end

        love.graphics.printf(r.label, r.x, r.y + math.floor((r.h - fh) / 2), r.w, "center")
        x = x + r.w + 4
    end

    if self.notice_t > 0 and self.notice ~= "" then
        local iw = self.font:getWidth(self.notice)
        if ww - iw - 8 > x + 8 then
            setColor(C_WHITE)
            love.graphics.print(self.notice, ww - iw - 8, math.floor((UI.BAR_H - 2 - fh) / 2))
        end
    elseif nes:isLoaded() then
        local info = string.format("%s %dHZ | %dFPS", nes.region, nes.target_fps, self.fps_cached)
        local iw = self.font:getWidth(info)
        if ww - iw - 8 > x + 8 then
            setColor(C_DARK)
            love.graphics.print(info, ww - iw - 8, math.floor((UI.BAR_H - 2 - fh) / 2))
        end
    end

    setColor(C_WHITE)
end

-- === Пустой экран ===

function UI:drawEmptyCanvas()
    local ww, wh = love.graphics.getDimensions()
    local top = self.bar_visible and UI.BAR_H or 0
    local cx = math.floor(ww / 2)
    local cy = top + math.floor((wh - top) / 2)

    setColor(C_BLACK)
    love.graphics.rectangle("fill", 0, top, ww, wh - top)

    if self.logo then
        setColor(C_WHITE)
        love.graphics.draw(self.logo, cx - 24, cy - 36, 0, 6, 6)
    end

    love.graphics.setFont(self.font)
    setColor(C_DARK)
    love.graphics.printf("DRAG YOUR ROM HERE", 0, cy + 24, ww, "center")

    if self.error_msg ~= "" then
        setColor(C_WHITE)
        love.graphics.printf("ERR: " .. self.error_msg, 16, cy + 46, ww - 32, "center")
    end

    setColor(C_WHITE)
end

-- === Вкладка GRAPHICS ===

function UI:drawGraphicsPanel(gfx)
    love.graphics.setFont(self.font)
    local fh = self.fh
    local mx, my = love.mouse.getPosition()
    local px, py, pw, ph = 8, UI.BAR_H + 4, 336, 224
    self.panel_rect.x, self.panel_rect.y, self.panel_rect.w, self.panel_rect.h = px, py, pw, ph

    drawBox(px, py, pw, ph, C_WHITE)

    local col_split = px + 140
    self.gfx_col_split = col_split
    local val_w = pw - 140 - 4

    local hy = py + math.floor((26 - fh) / 2)
    setColor(C_WHITE)
    love.graphics.print("OPTION", px + 12, hy)
    love.graphics.printf("VALUE", col_split + 2, hy, val_w, "center")
    setColor(C_LIGHT)
    love.graphics.rectangle("fill", px + 2, py + 26, pw - 4, 2)

    local values = {
        gfx:getUpscaleName(),
        gfx:getShaderName(),
        gfx:getFilterName(),
        gfx:getScaleName(),
        gfx:getOverscanName(),
        gfx:getBrightnessText(),
        gfx:getContrastText(),
    }

    local row_h = 22
    local table_y = py + 28
    local table_h = #GFX_ORDER * row_h
    local ty_off = math.floor((row_h - fh) / 2)

    for i = 1, #GFX_ORDER do
        local ry = table_y + (i - 1) * row_h
        local r = self.gfx_rects[i]
        r.x, r.y, r.w, r.h = px + 2, ry, pw - 4, row_h

        local hov = inRect(mx, my, r)
        local sel = (i == self.gfx_idx)

        if hov or sel then
            setColor(C_DARK)
            love.graphics.rectangle("fill", r.x, r.y, r.w, r.h)
            setColor(C_WHITE)
            love.graphics.print(GFX_ORDER[i], px + 12, ry + ty_off)
            love.graphics.print("<", col_split + 10, ry + ty_off)
            love.graphics.printf(values[i], col_split + 22, ry + ty_off, val_w - 44, "center")
            love.graphics.print(">", px + pw - 18, ry + ty_off)
        else
            setColor(C_LIGHT)
            love.graphics.print(GFX_ORDER[i], px + 12, ry + ty_off)
            setColor(C_WHITE)
            love.graphics.printf(values[i], col_split + 2, ry + ty_off, val_w, "center")
        end

        setColor(C_DARK)
        love.graphics.rectangle("fill", px + 2, ry + row_h - 1, pw - 4, 1)
    end

    setColor(C_DARK)
    love.graphics.rectangle("fill", col_split, py + 2, 1, 26 + table_h)

    local foot_y = table_y + table_h + 10
    local rr = self.gfx_reset_rect
    rr.x, rr.y, rr.w, rr.h = px + 10, foot_y, pw - 20, 22
    drawButton(rr, "RESET DEFAULTS", mx, my, false, fh, false)
    setColor(C_WHITE)
end

-- === Вкладка CONTROLS (KEYBOARD | GAMEPAD + SAVE BINDS) ===

function UI:drawControlsPanel(input, gamepad)
    love.graphics.setFont(self.font)
    local fh = self.fh
    local mx, my = love.mouse.getPosition()
    local is_gp = (self.ctrl_mode == "gamepad")
    local row_h = 22
    local table_h = #CTRL_ORDER * row_h

    local px, py, pw = 8, UI.BAR_H + 4, 376
    local status_h = is_gp and 20 or 0
    local ph = 34 + status_h + 28 + table_h + 42
    self.panel_rect.x, self.panel_rect.y, self.panel_rect.w, self.panel_rect.h = px, py, pw, ph

    drawBox(px, py, pw, ph, C_WHITE)

    local half_w = math.floor((pw - 26) / 2)
    local kb_r = self.ctrl_kb_rect
    kb_r.x, kb_r.y, kb_r.w, kb_r.h = px + 10, py + 8, half_w, 20
    drawButton(kb_r, "KEYBOARD", mx, my, not is_gp, fh, false)

    local gp_r = self.ctrl_gp_rect
    gp_r.x, gp_r.y, gp_r.w, gp_r.h = px + 16 + half_w, py + 8, pw - 26 - half_w, 20
    drawButton(gp_r, "GAMEPAD", mx, my, is_gp, fh, false)

    local head_y = py + 34
    if is_gp then
        setColor(C_DARK)
        love.graphics.printf(gamepad:getStatusText(), px + 10, head_y + 4, pw - 20, "center")
        head_y = head_y + status_h
    end

    setColor(C_DARK)
    love.graphics.rectangle("fill", px + 2, head_y, pw - 4, 2)

    local col_split = px + 140
    local hy = head_y + math.floor((26 - fh) / 2)
    setColor(C_WHITE)
    love.graphics.print("ACTION", px + 12, hy)
    love.graphics.print(is_gp and "BUTTON" or "KEY", col_split + 12, hy)
    setColor(C_LIGHT)
    love.graphics.rectangle("fill", px + 2, head_y + 26, pw - 4, 2)

    local table_y = head_y + 28
    local ty_off = math.floor((row_h - fh) / 2)

    for i = 1, #CTRL_ORDER do
        local item = CTRL_ORDER[i]
        local ry = table_y + (i - 1) * row_h
        local r = self.ctrl_rects[i]
        r.x, r.y, r.w, r.h = px + 2, ry, pw - 4, row_h

        local hov = inRect(mx, my, r)
        local sel = (i == self.ctrl_idx)
        local waiting = (sel and self.waiting_key)

        local val_str
        if is_gp then
            local code = gamepad.bindings[item.id]
            val_str = (code and code ~= "") and code:upper() or "-"
        else
            local keys = input.bindings[item.id]
            val_str = keys and truncate(table.concat(keys, ", "):upper(), 24) or "-"
        end

        if waiting then
            setColor(C_WHITE)
            love.graphics.rectangle("fill", r.x, r.y, r.w, r.h)
            setColor(C_BLACK)
            love.graphics.print(item.label, px + 12, ry + ty_off)
            love.graphics.print("...", col_split + 12, ry + ty_off)
        elseif hov or sel then
            setColor(C_DARK)
            love.graphics.rectangle("fill", r.x, r.y, r.w, r.h)
            setColor(C_WHITE)
            love.graphics.print(item.label, px + 12, ry + ty_off)
            love.graphics.print(val_str, col_split + 12, ry + ty_off)
        else
            setColor(C_LIGHT)
            love.graphics.print(item.label, px + 12, ry + ty_off)
            setColor(C_WHITE)
            love.graphics.print(val_str, col_split + 12, ry + ty_off)
        end

        -- Более чёткий разделитель между кнопками NES и биндами сейвов
        if i == 10 then
            setColor(C_LIGHT)
            love.graphics.rectangle("fill", px + 2, ry + row_h - 2, pw - 4, 2)
        else
            setColor(C_DARK)
            love.graphics.rectangle("fill", px + 2, ry + row_h - 1, pw - 4, 1)
        end
    end

    setColor(C_DARK)
    love.graphics.rectangle("fill", col_split, head_y + 2, 1, 26 + table_h)

    local foot_y = table_y + table_h + 10
    local rr = self.ctrl_reset_rect
    rr.x, rr.y, rr.w, rr.h = px + 10, foot_y, pw - 20, 22
    drawButton(rr, "RESET DEFAULTS", mx, my, false, fh, false)
    setColor(C_WHITE)
end

-- === Вкладка ROM ===

function UI:drawRomPanel()
    love.graphics.setFont(self.font)
    local fh = self.fh
    local mx, my = love.mouse.getPosition()

    local has_roms = (#self.roms > 0)
    local visible = math.min(#self.roms, MAX_ROM_ROWS)
    local row_h = 22
    local px, py, pw = 8, UI.BAR_H + 4, 420
    local ph = has_roms and (48 + visible * row_h + 8) or 44
    self.panel_rect.x, self.panel_rect.y, self.panel_rect.w, self.panel_rect.h = px, py, pw, ph

    drawBox(px, py, pw, ph, C_WHITE)

    local bo = self.btn_open_rect
    bo.x, bo.y, bo.w, bo.h = px + 10, py + 10, 198, 24
    drawButton(bo, "OPEN FOLDER 'ROMS' ", mx, my, false, fh, false)

    local bl = self.btn_load_rect
    bl.x, bl.y, bl.w, bl.h = px + 216, py + 10, 194, 24
    drawButton(bl, "LOAD ROM", mx, my, false, fh, not has_roms)

    if has_roms then
        setColor(C_DARK)
        love.graphics.rectangle("fill", px + 2, py + 42, pw - 4, 2)

        local list_y = py + 48
        local list_h = visible * row_h
        local ty_off = math.floor((row_h - fh) / 2)

        for slot = 1, visible do
            local idx = self.rom_scroll + slot
            local r = self.rom_row_rects[slot]
            r.x, r.y, r.w, r.h = px + 6, list_y + (slot - 1) * row_h, pw - 16, row_h

            local name = truncate(self.roms[idx], 44)
            local hov = inRect(mx, my, r)
            local sel = (idx == self.rom_idx)

            if hov or sel then
                setColor(C_WHITE)
                love.graphics.rectangle("fill", r.x, r.y, r.w, r.h - 1)
                setColor(C_BLACK)
                love.graphics.print("> " .. name, r.x + 6, r.y + ty_off)
            else
                setColor(C_LIGHT)
                love.graphics.print("  " .. name, r.x + 6, r.y + ty_off)
            end
        end

        if #self.roms > MAX_ROM_ROWS then
            local sb_x = px + pw - 8
            local ratio = MAX_ROM_ROWS / #self.roms
            local thumb_h = math.max(16, math.floor(list_h * ratio))
            local max_scroll = #self.roms - MAX_ROM_ROWS
            local thumb_y = list_y + math.floor((self.rom_scroll / max_scroll) * (list_h - thumb_h))
            setColor(C_DARK)
            love.graphics.rectangle("fill", sb_x, list_y, 4, list_h)
            setColor(C_WHITE)
            love.graphics.rectangle("fill", sb_x, thumb_y, 4, thumb_h)
        end
    end

    setColor(C_WHITE)
end

-- === Главная отрисовка UI ===

function UI:draw(nes, input, gamepad, gfx)
    love.graphics.setFont(self.font)

    if not nes:isLoaded() then
        self:drawEmptyCanvas()
    end

    if self.active_tab then
        if nes:isLoaded() and self.active_tab ~= "graphics" then
            local ww, wh = love.graphics.getDimensions()
            local top = self.bar_visible and UI.BAR_H or 0
            setColor(C_DIM)
            love.graphics.rectangle("fill", 0, top, ww, wh - top)
        end

        if self.active_tab == "graphics" then
            self:drawGraphicsPanel(gfx)
        elseif self.active_tab == "controls" then
            self:drawControlsPanel(input, gamepad)
        elseif self.active_tab == "rom" then
            self:drawRomPanel()
        end
    end

    self:drawTopBar(nes)
end

-- === События мыши, геймпада и клавиатуры ===

function UI:wheelmoved(dy)
    if self.active_tab == "rom" and #self.roms > MAX_ROM_ROWS then
        local max_scroll = #self.roms - MAX_ROM_ROWS
        self.rom_scroll = math.max(0, math.min(max_scroll, self.rom_scroll - dy))
    end
end

function UI:gamepadpressed(btn_code, gamepad)
    if self.active_tab == "controls" and self.ctrl_mode == "gamepad" and self.waiting_key then
        local id = CTRL_ORDER[self.ctrl_idx].id
        gamepad:rebind(id, btn_code)
        self.waiting_key = false
        return true
    end
    return false
end

function UI:mousepressed(x, y, button, nes, input, gamepad, gfx, actions)
    if button ~= 1 and button ~= 2 then return false end

    if self.bar_visible and y <= UI.BAR_H then
        if button == 1 then
            for i = 1, #self.tab_rects do
                if inRect(x, y, self.tab_rects[i]) then
                    self:openTab(self.tab_rects[i].id)
                    if self:isOpen() and nes.apu then
                        nes.apu:stop()
                    end
                    return true
                end
            end
        end
        return true
    end

    if not self.active_tab then
        return false
    end

    if not inRect(x, y, self.panel_rect) then
        self:close()
        return true
    end

    if self.active_tab == "graphics" then
        local val_mid = self.gfx_col_split + math.floor((self.panel_rect.x + self.panel_rect.w - self.gfx_col_split) / 2)
        for i = 1, #self.gfx_rects do
            if inRect(x, y, self.gfx_rects[i]) then
                self.gfx_idx = i
                local dir
                if button == 2 then
                    dir = -1
                elseif x >= self.gfx_col_split and x < val_mid then
                    dir = -1
                else
                    dir = 1
                end
                gfx:cycle(GFX_ORDER[i], dir)
                return true
            end
        end
        if button == 1 and inRect(x, y, self.gfx_reset_rect) then
            gfx:resetDefaults()
            return true
        end
        return true
    end

    if button ~= 1 then return true end

    if self.active_tab == "controls" then
        if inRect(x, y, self.ctrl_kb_rect) then
            self.ctrl_mode = "keyboard"
            self.waiting_key = false
            return true
        elseif inRect(x, y, self.ctrl_gp_rect) then
            self.ctrl_mode = "gamepad"
            self.waiting_key = false
            return true
        end

        for i = 1, #self.ctrl_rects do
            if inRect(x, y, self.ctrl_rects[i]) then
                self.ctrl_idx = i
                self.waiting_key = true
                return true
            end
        end
        if inRect(x, y, self.ctrl_reset_rect) then
            if self.ctrl_mode == "gamepad" then
                gamepad:resetDefaults()
            else
                input:resetDefaults()
            end
            self.waiting_key = false
            return true
        end
        return true
    end

    if self.active_tab == "rom" then
        if inRect(x, y, self.btn_open_rect) then
            self:openRomsFolder()
            return true
        end
        if #self.roms > 0 and inRect(x, y, self.btn_load_rect) then
            if self.rom_idx >= 1 and self.rom_idx <= #self.roms then
                actions.loadFromRomsDir(self.roms[self.rom_idx])
                self:close()
            end
            return true
        end

        local visible = math.min(#self.roms, MAX_ROM_ROWS)
        for slot = 1, visible do
            local idx = self.rom_scroll + slot
            if inRect(x, y, self.rom_row_rects[slot]) then
                self.rom_idx = idx
                actions.loadFromRomsDir(self.roms[idx])
                self:close()
                return true
            end
        end
        return true
    end

    return true
end

function UI:keypressed(key, input, gamepad, gfx, actions)
    if not self.active_tab then return false end

    if self.active_tab == "graphics" then
        if key == "up" or key == "w" then
            self.gfx_idx = ((self.gfx_idx - 2) % #GFX_ORDER) + 1
            return true
        elseif key == "down" or key == "s" then
            self.gfx_idx = (self.gfx_idx % #GFX_ORDER) + 1
            return true
        elseif key == "right" or key == "d" or key == "return" or key == "space" then
            gfx:cycle(GFX_ORDER[self.gfx_idx], 1)
            return true
        elseif key == "left" or key == "a" then
            gfx:cycle(GFX_ORDER[self.gfx_idx], -1)
            return true
        elseif key == "backspace" then
            gfx:resetDefaults()
            return true
        elseif key == "escape" then
            self:close()
            return true
        end
        return true
    end

    if self.active_tab == "controls" then
        if self.waiting_key then
            local id = CTRL_ORDER[self.ctrl_idx].id
            if self.ctrl_mode == "keyboard" then
                if key ~= "escape" and key ~= "f1" and key ~= "f2" and key ~= "f3" and key ~= "f4" then
                    input.bindings[id] = { key }
                    input:rebuildLookup()
                    input:saveConfig()
                end
                self.waiting_key = false
            else
                if key == "delete" or key == "backspace" then
                    gamepad:rebind(id, "")
                    self.waiting_key = false
                elseif key == "escape" then
                    self.waiting_key = false
                end
            end
            return true
        end

        if key == "left" or key == "a" then
            self.ctrl_mode = "keyboard"
            return true
        elseif key == "right" or key == "d" then
            self.ctrl_mode = "gamepad"
            return true
        elseif key == "up" or key == "w" then
            self.ctrl_idx = ((self.ctrl_idx - 2) % #CTRL_ORDER) + 1
            return true
        elseif key == "down" or key == "s" then
            self.ctrl_idx = (self.ctrl_idx % #CTRL_ORDER) + 1
            return true
        elseif key == "return" or key == "space" then
            self.waiting_key = true
            return true
        elseif key == "backspace" then
            if self.ctrl_mode == "gamepad" then
                gamepad:resetDefaults()
            else
                input:resetDefaults()
            end
            return true
        elseif key == "escape" then
            self:close()
            return true
        end
        return true
    end

    if self.active_tab == "rom" then
        if key == "escape" then
            self:close()
            return true
        elseif #self.roms > 0 then
            if key == "up" or key == "w" then
                self.rom_idx = ((self.rom_idx - 2) % #self.roms) + 1
                if self.rom_idx <= self.rom_scroll then
                    self.rom_scroll = self.rom_idx - 1
                elseif self.rom_idx > self.rom_scroll + MAX_ROM_ROWS then
                    self.rom_scroll = self.rom_idx - MAX_ROM_ROWS
                end
                return true
            elseif key == "down" or key == "s" then
                self.rom_idx = (self.rom_idx % #self.roms) + 1
                if self.rom_idx > self.rom_scroll + MAX_ROM_ROWS then
                    self.rom_scroll = self.rom_idx - MAX_ROM_ROWS
                elseif self.rom_idx <= self.rom_scroll then
                    self.rom_scroll = self.rom_idx - 1
                end
                return true
            elseif key == "return" then
                actions.loadFromRomsDir(self.roms[self.rom_idx])
                self:close()
                return true
            end
        end
        return true
    end

    if key == "escape" then
        self:close()
        return true
    end
    return true
end

return UI
