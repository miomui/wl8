local ffi = require("ffi")

local Warmup = {}
Warmup.__index = Warmup

local getTime = love.timer.getTime

local C_BLACK = { 0x00 / 255, 0x00 / 255, 0x00 / 255, 1.0 }
local C_DARK  = { 0x7C / 255, 0x7C / 255, 0x7C / 255, 1.0 }
local C_LIGHT = { 0xBC / 255, 0xBC / 255, 0xBC / 255, 1.0 }
local C_WHITE = { 0xFC / 255, 0xFC / 255, 0xFC / 255, 1.0 }

function Warmup.new(opts)
    opts = opts or {}
    return setmetatable({
        total          = opts.frames or 36,
        budget_ms      = opts.budget_ms or 12,

        active         = false,
        done           = 0,
        elapsed_ms     = 0,
        nes            = nil,
        logger         = nil,
        was_muted      = false,
        prg_ram_backup = nil,
        rom_label      = "",
    }, Warmup)
end

function Warmup:isActive()
    return self.active
end

function Warmup:cancel()
    if not self.active then return end
    if self.nes and self.nes.apu then
        self.nes.apu.source:setVolume(1)
        self.nes:setMuted(self.was_muted)
    end
    self.active = false
    self.prg_ram_backup = nil
    self.nes = nil
    self.logger = nil
end

function Warmup:start(nes, logger)
    self:cancel()
    if not nes or not nes:isLoaded() then return end

    self.nes        = nes
    self.logger     = logger
    self.done       = 0
    self.elapsed_ms = 0
    self.active     = true

    local raw_name = nes.rom_name or "ROM"
    local short = raw_name:match("([^/\\]+)$") or raw_name
    if #short > 36 then short = short:sub(1, 33) .. "..." end
    self.rom_label = short:upper()

    local cart = nes.cart
    if cart and cart.prg_ram_size > 0 then
        self.prg_ram_backup = ffi.new("uint8_t[?]", cart.prg_ram_size)
        ffi.copy(self.prg_ram_backup, cart.prg_ram, cart.prg_ram_size)
    else
        self.prg_ram_backup = nil
    end

    self.was_muted = nes.apu.muted
    nes.apu.muted = false
    nes.apu.source:setVolume(0)
end

function Warmup:update()
    if not self.active then return false end

    local nes = self.nes
    local t0 = getTime()

    while self.done < self.total do
        if self.done == self.total - 1 and self.logger then
            self.logger:runBreakdownFrame(nes)
        else
            nes:stepFrame()
        end

        self.done = self.done + 1

        if self.done == 1 or self.done == self.total then
            nes:present()
        end

        if (getTime() - t0) * 1000 >= self.budget_ms then
            break
        end
    end

    self.elapsed_ms = self.elapsed_ms + (getTime() - t0) * 1000

    if self.done >= self.total then
        local cart = nes.cart
        if cart then
            if self.prg_ram_backup and cart.prg_ram_size > 0 then
                ffi.copy(cart.prg_ram, self.prg_ram_backup, cart.prg_ram_size)
            end
            if cart.is_chr_ram then
                ffi.fill(cart.chr, cart.chr_size, 0)
            end
        end

        nes:reset()
        nes:present()
        nes.apu.source:setVolume(1)
        nes:setMuted(self.was_muted)

        self.prg_ram_backup = nil
        self.active = false
        self.nes = nil
        self.logger = nil

        collectgarbage("collect")
        return true
    end

    return false
end

function Warmup:draw()
    if not self.active then return end

    local ww, wh = love.graphics.getDimensions()
    local progress = self.done / self.total

    love.graphics.setLineStyle("rough")
    love.graphics.setColor(C_BLACK)
    love.graphics.rectangle("fill", 0, 0, ww, wh)

    local bw, bh = 300, 14
    local bx = math.floor((ww - bw) / 2)
    local by = math.floor(wh / 2)

    love.graphics.setColor(C_WHITE)
    love.graphics.printf("LOADING", 0, by - 40, ww, "center")

    love.graphics.setColor(C_LIGHT)
    love.graphics.printf(self.rom_label, 0, by - 22, ww, "center")

    -- Чёткая 8-битная рамка полосы прогресса
    love.graphics.setLineWidth(2)
    love.graphics.setColor(C_WHITE)
    love.graphics.rectangle("line", bx, by, bw, bh)
    love.graphics.setLineWidth(1)

    local inner_w = math.floor((bw - 6) * progress)
    if inner_w > 0 then
        love.graphics.setColor(C_WHITE)
        love.graphics.rectangle("fill", bx + 3, by + 3, inner_w, bh - 6)
    end

    love.graphics.setColor(C_DARK)
    love.graphics.printf(string.format("%d%%", math.floor(progress * 100)), 0, by + 22, ww, "center")
    love.graphics.setColor(1, 1, 1, 1)
end

return Warmup