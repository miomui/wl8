local bit = require("bit")
local band = bit.band

local Cartridge = require("src.cartridge")
local Bus       = require("src.bus")
local CPU       = require("src.cpu")
local PPU       = require("src.ppu")
local APU       = require("src.apu")

local NES = {}
NES.__index = NES

function NES.new()
    return setmetatable({
        cart = nil,
        bus  = nil,
        cpu  = nil,
        ppu  = nil,
        apu  = nil,

        rom_name    = "",
        region      = "NTSC",
        is_pal      = false,
        target_fps  = 60,
        ppu_pal_rem = 0,
        paused      = false,
    }, NES)
end

function NES:isLoaded()
    return self.cpu ~= nil
end

function NES:setRegion(region)
    self.is_pal = (region == "PAL")
    self.region = self.is_pal and "PAL" or "NTSC"
    self.target_fps = self.is_pal and 50 or 60

    if self.ppu then self.ppu:setPAL(self.is_pal) end
    if self.apu then self.apu:setTargetFPS(self.target_fps) end
end

function NES:toggleRegion()
    self:setRegion(self.is_pal and "NTSC" or "PAL")
end

function NES:setPaused(paused)
    self.paused = paused and true or false
    if self.paused and self.apu then
        self.apu:stop()
    end
end

function NES:setMuted(muted)
    if self.apu then
        self.apu:setMuted(muted)
    end
end

function NES:loadCartridge(cart, filename)
    local new_bus, err = Bus.new(cart)
    if not new_bus then
        return false, err
    end

    if self.apu then
        self.apu:stop()
    end

    local fn = (filename or ""):lower()
    local auto_pal = (
        fn:match("%(e%)")
        or fn:match("%(europe%)")
        or fn:match("%(pal%)")
        or fn:match("%(uk%)")
    ) ~= nil

    self.cart     = cart
    self.bus      = new_bus
    self.ppu      = PPU.new(new_bus)
    self.apu      = APU.new(new_bus)
    self.cpu      = CPU.new(new_bus)
    self.rom_name = filename or "ROM"

    self:setRegion(auto_pal and "PAL" or "NTSC")
    self:reset()
    return true
end

function NES:loadFromBytes(data, filename)
    local cart, err = Cartridge.fromBytes(data)
    if not cart then
        return false, err
    end
    return self:loadCartridge(cart, filename)
end

function NES:loadFromLoveFile(file)
    local cart, err = Cartridge.fromLoveFile(file)
    if not cart then
        return false, err
    end
    return self:loadCartridge(cart, file:getFilename())
end

function NES:loadFromPath(path)
    local f, err = io.open(path, "rb")
    if not f then
        return false, "Cannot open file: " .. tostring(err)
    end
    local data = f:read("*a")
    f:close()
    return self:loadFromBytes(data, path)
end

function NES:unload()
    if self.apu then
        self.apu:stop()
    end
    self.cart     = nil
    self.bus      = nil
    self.cpu      = nil
    self.ppu      = nil
    self.apu      = nil
    self.rom_name = ""
    self.paused   = false
end

function NES:reset()
    if not self.bus then return end
    self.bus:reset()
    self.ppu:reset()
    self.apu:reset()
    self.cpu:reset()
    self.ppu_pal_rem = 0
    self.paused = false
    self:setRegion(self.region)
end

function NES:stepCPU()
    local cyc
    local bus = self.bus
    local cpu = self.cpu

    if bus.dma_cycles > 0 then
        cyc = bus.dma_cycles
        if (cpu.total_cycles % 2) == 1 then
            cyc = cyc + 1
        end
        bus.dma_cycles = 0
    elseif cpu.nmi_pending then
        cpu.nmi_pending = false
        cyc = cpu:nmi()
    elseif cpu.irq_pending and band(cpu.status, CPU.FLAG.I) == 0 then
        cpu.irq_pending = false
        cyc = cpu:irq()
    else
        cyc = cpu:step()
    end

    cpu.total_cycles = cpu.total_cycles + cyc
    return cyc
end

function NES:stepPPU(cpu_cycles)
    if self.is_pal then
        local total_num = cpu_cycles * 16 + self.ppu_pal_rem
        local dots = math.floor(total_num / 5)
        self.ppu_pal_rem = total_num % 5
        self.ppu:step(dots)
    else
        self.ppu:step(cpu_cycles * 3)
    end
end

function NES:stepFrame()
    self.ppu.frame_complete = false
    local cycles = 0
    while not self.ppu.frame_complete and cycles < 150000 do
        local cyc = self:stepCPU()
        self.apu:step(cyc)
        self:stepPPU(cyc)
        cycles = cycles + cyc
    end
end

function NES:present()
    if self.ppu then
        self.ppu:updateTexture()
    end
end

function NES:getImage()
    return self.ppu and self.ppu.image or nil
end

return NES