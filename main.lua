local bit      = require("bit")
local bor      = bit.bor

local NES      = require("src.nes")
local Input    = require("src.input")
local Gamepad  = require("src.gamepad")
local Saves    = require("src.saves")
local Logger   = require("src.logger")
local Warmup   = require("src.warmup")
local Graphics = require("src.graphics")
local UI       = require("src.UI.ui")

local nes      = NES.new()
local input    = Input.new()
local gamepad  = Gamepad.new()
local saves    = Saves.new()
local logger   = Logger.new()
local warmup   = Warmup.new({ frames = 36, budget_ms = 12 })
local graphics = Graphics.new()
local ui       = UI.new()

local accum = 0
local skip_next_dt = false
local copy_after_breakdown = false
local volume_pct = 80

local function applyVolume()
    if nes.apu then
        nes.apu.volume = (volume_pct / 100) * 0.90
    end
end

local function beginWarmup()
    applyVolume()
    saves:loadBattery(nes)
    logger:reset()
    ui:setError("")
    accum = 0
    skip_next_dt = true
    warmup:start(nes, logger)
end

local actions = {
    loadFromRomsDir = function(filename)
        saves:saveBattery(nes)
        warmup:cancel()
        local data, rerr = love.filesystem.read("ROMS/" .. filename)
        if not data then
            ui:setError("Read error: " .. tostring(rerr))
            return
        end
        local ok, err = nes:loadFromBytes(data, filename)
        if ok then
            beginWarmup()
        else
            ui:setError(tostring(err))
        end
    end,
    reset = function()
        if nes:isLoaded() then
            saves:saveBattery(nes)
            nes:reset()
            applyVolume()
            logger:reset()
            accum = 0
            skip_next_dt = true
        end
    end,
    toggleRegion = function()
        nes:toggleRegion()
        accum = 0
    end,
    toggleMute = function()
        if nes.apu then
            nes:setMuted(not nes.apu.muted)
            ui:notify(nes.apu.muted and "SOUND OFF" or "SOUND ON")
        end
    end,
    unload = function()
        saves:saveBattery(nes)
        warmup:cancel()
        nes:unload()
        logger:reset()
        accum = 0
    end,
    saveState = function()
        if not nes:isLoaded() then return end
        local ok, err = saves:saveState(nes)
        ui:notify(ok and ("SAVED S" .. saves.slot) or ("SAVE ERR: " .. tostring(err)))
    end,
    loadState = function()
        if not nes:isLoaded() then return end
        local ok, err = saves:loadState(nes)
        if ok then
            applyVolume()
            accum = 0
            skip_next_dt = true
            ui:notify("LOADED S" .. saves.slot)
        else
            ui:notify("S" .. saves.slot .. ": " .. tostring(err))
        end
    end,
    nextSlot = function()
        if not nes:isLoaded() then return end
        local s = saves:nextSlot()
        ui:notify("SLOT " .. s)
    end,
}

local function handleSaveAction(act)
    if act == "SAVE_STATE" then
        actions.saveState()
        return true
    elseif act == "LOAD_STATE" then
        actions.loadState()
        return true
    elseif act == "NEXT_SLOT" then
        actions.nextSlot()
        return true
    end
    return false
end

function love.load(args)
    love.window.setTitle(UI.TITLE)
    if args and args[1] and args[1]:lower():match("%.nes$") then
        local ok, err = nes:loadFromPath(args[1])
        if ok then
            beginWarmup()
        else
            ui:setError(tostring(err))
        end
    end
end

function love.quit()
    saves:saveBattery(nes)
end

function love.filedropped(file)
    saves:saveBattery(nes)
    warmup:cancel()
    ui:close()
    local ok, err = nes:loadFromLoveFile(file)
    if ok then
        beginWarmup()
    else
        ui:setError(tostring(err))
    end
end

function love.joystickadded(joy)
    gamepad:onAdded(joy)
end

function love.joystickremoved(joy)
    gamepad:onRemoved(joy)
end

function love.gamepadpressed(joy, btn)
    if warmup:isActive() then return end
    if ui:gamepadpressed(btn, gamepad) then return end
    if not ui:isOpen() then
        if handleSaveAction(gamepad:getAction(btn)) then return end
        gamepad:onGamepadPressed(joy, btn)
    end
end

function love.joystickpressed(joy, btn_idx)
    if warmup:isActive() or joy:isGamepad() then return end
    local code = "btn" .. tostring(btn_idx)
    if ui:gamepadpressed(code, gamepad) then return end
    if not ui:isOpen() then
        if handleSaveAction(gamepad:getAction(code)) then return end
        gamepad:onJoystickPressed(joy, btn_idx)
    end
end

function love.wheelmoved(_, y)
    ui:wheelmoved(y)
end

function love.mousepressed(x, y, button)
    if warmup:isActive() then return end
    ui:mousepressed(x, y, button, nes, input, gamepad, graphics, actions)
end

function love.keypressed(key)
    -- Полноэкранный режим: F11 или Alt+Enter
    if key == "f11" or (key == "return" and (love.keyboard.isDown("lalt") or love.keyboard.isDown("ralt"))) then
        love.window.setFullscreen(not love.window.getFullscreen(), "desktop")
        return
    end

    if warmup:isActive() then return end

    if key == "f1" then
        ui.bar_visible = not ui.bar_visible
        return
    elseif key == "f2" then
        ui:openTab("controls")
        if ui:isOpen() and nes.apu then nes.apu:stop() end
        return
    elseif key == "f3" then
        logger.show_overlay = not logger.show_overlay
        return
    elseif key == "f4" and nes:isLoaded() and not ui:isOpen() then
        logger:requestBreakdown()
        copy_after_breakdown = true
        return
    end

    if ui:isOpen() then
        ui:keypressed(key, input, gamepad, graphics, actions)
        return
    end

    if handleSaveAction(input:getAction(key)) then
        return
    end

    input:keypressed(key)

    if key == "p" and nes:isLoaded() then
        nes:setPaused(not nes.paused)
    elseif key == "tab" and nes:isLoaded() then
        actions.toggleRegion()
    elseif key == "m" and nes.apu then
        actions.toggleMute()
    elseif (key == "-" or key == "kp-") and nes.apu then
        volume_pct = math.max(0, volume_pct - 10)
        applyVolume()
        ui:notify("VOL " .. volume_pct .. "%")
    elseif (key == "=" or key == "kp+") and nes.apu then
        volume_pct = math.min(100, volume_pct + 10)
        applyVolume()
        ui:notify("VOL " .. volume_pct .. "%")
    elseif key == "r" and nes:isLoaded() then
        actions.reset()
    end
end

function love.update(dt)
    ui:update(dt)

    if warmup:isActive() then
        if warmup:update() then
            accum = 0
            skip_next_dt = true
        end
        return
    end

    if not nes:isLoaded() or nes.paused or ui:isOpen() then return end

    if skip_next_dt then
        skip_next_dt = false
        return
    end

    logger:update(dt)

    local frame_dt = 1 / nes.target_fps
    if math.abs(dt - frame_dt) < 0.002 then
        dt = frame_dt
    end

    accum = accum + math.min(dt, 0.1)
    local ran_frame = false
    local emu_ms = 0
    local mem_before = collectgarbage("count")

    while accum >= frame_dt do
        accum = accum - frame_dt

        nes.bus.controller_state[1] = bor(input:getMask(), gamepad:getMask(1))
        nes.bus.controller_state[2] = gamepad:getMask(2)

        local t0 = love.timer.getTime()
        if logger.pending_breakdown then
            logger:runBreakdownFrame(nes)
            if copy_after_breakdown then
                copy_after_breakdown = false
                logger:exportReport(nes)
            end
        else
            nes:stepFrame()
        end
        emu_ms = (love.timer.getTime() - t0) * 1000
        ran_frame = true
    end

    if ran_frame then
        local t_tex0 = love.timer.getTime()
        nes:present()
        local tex_ms = (love.timer.getTime() - t_tex0) * 1000
        local mem_after = collectgarbage("count")
        logger:recordFrame(emu_ms, tex_ms, mem_before, mem_after)
    end
end

function love.draw()
    if warmup:isActive() then
        warmup:draw()
        return
    end

    local img = nes:getImage()
    if img then
        local t0 = love.timer.getTime()
        local top = ui.bar_visible and UI.BAR_H or 0
        local dx, dy, dw, dh = graphics:draw(img, top)

        if nes.paused and not ui:isOpen() then
            local px = dx + math.floor(dw / 2) - 48
            local py = dy + math.floor(dh / 2) - 14
            love.graphics.setColor(0, 0, 0, 0.85)
            love.graphics.rectangle("fill", px, py, 96, 28)
            love.graphics.setColor(0xFC / 255, 0xFC / 255, 0xFC / 255, 1)
            love.graphics.rectangle("line", px, py, 96, 28)
            love.graphics.printf("PAUSED", px, py + 10, 96, "center")
            love.graphics.setColor(1, 1, 1, 1)
        end

        if not ui:isOpen() then
            logger:drawOverlay(nes)
        end

        ui:draw(nes, input, gamepad, graphics)
        logger:recordDraw((love.timer.getTime() - t0) * 1000)
    else
        ui:draw(nes, input, gamepad, graphics)
    end
end
