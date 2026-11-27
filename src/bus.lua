local bit = require("bit")
local ffi = require("ffi")
local Mappers = require("src.mappers")

local band, bor, bnot, rshift, lshift = bit.band, bit.bor, bit.bnot, bit.rshift, bit.lshift

local Bus = {}
Bus.__index = Bus

Bus.BUTTON = {
    A      = 0x01,
    B      = 0x02,
    SELECT = 0x04,
    START  = 0x08,
    UP     = 0x10,
    DOWN   = 0x20,
    LEFT   = 0x40,
    RIGHT  = 0x80,
}

function Bus.new(cart)
    if not cart then
        return nil, "Картридж не передан"
    end

    local mapper, err = Mappers.create(cart)
    if not mapper then
        return nil, err
    end

    if cart.has_trainer and cart.trainer and cart.prg_ram_size >= 8192 then
        for i = 0, 511 do
            cart.prg_ram[0x1000 + i] = cart.trainer[i]
        end
    end

    local self = setmetatable({
        cart   = cart,
        mapper = mapper,
        ram    = ffi.new("uint8_t[2048]"),

        cpu    = nil,
        ppu    = nil,
        apu    = nil,

        controller_state  = { 0, 0 },
        controller_shift  = { 0, 0 },
        controller_strobe = false,

        dma_cycles = 0,
        open_bus   = 0,
    }, Bus)

    mapper.bus = self
    return self
end

function Bus:reset()
    ffi.fill(self.ram, 2048, 0)
    self.controller_shift[1] = 0
    self.controller_shift[2] = 0
    self.controller_strobe = false
    self.dma_cycles = 0
    self.open_bus = 0
    if self.mapper.reset then
        self.mapper:reset()
    end
end

function Bus:read(addr)
    addr = band(addr, 0xFFFF)
    local data = self.open_bus

    if addr < 0x2000 then
        data = self.ram[band(addr, 0x07FF)]
    elseif addr < 0x4000 then
        if self.ppu then
            data = self.ppu:cpuRead(band(addr, 0x0007))
        end
    elseif addr == 0x4015 then
        if self.apu then
            data = self.apu:cpuRead(addr)
        end
    elseif addr == 0x4016 or addr == 0x4017 then
        local port = (addr == 0x4016) and 1 or 2
        local bit0
        if self.controller_strobe then
            bit0 = band(self.controller_state[port], 0x01)
        else
            bit0 = band(self.controller_shift[port], 0x01)
            self.controller_shift[port] = bor(rshift(self.controller_shift[port], 1), 0x80)
        end
        data = bor(bit0, band(self.open_bus, 0xE0))
    elseif addr >= 0x4020 then
        local mapped = self.mapper:cpuRead(addr)
        if mapped ~= nil then
            data = mapped
        end
    end

    self.open_bus = data
    return data
end

function Bus:write(addr, val)
    addr = band(addr, 0xFFFF)
    val = band(val, 0xFF)
    self.open_bus = val

    if addr < 0x2000 then
        self.ram[band(addr, 0x07FF)] = val
    elseif addr < 0x4000 then
        if self.ppu then
            self.ppu:cpuWrite(band(addr, 0x0007), val)
        end
    elseif addr == 0x4014 then
        if self.ppu then
            local base = lshift(val, 8)
            for i = 0, 255 do
                self.ppu:writeOAM(i, self:read(base + i))
            end
        end
        self.dma_cycles = self.dma_cycles + 513
    elseif addr == 0x4016 then
        local new_strobe = (band(val, 0x01) ~= 0)
        if new_strobe or self.controller_strobe then
            self.controller_shift[1] = self.controller_state[1]
            self.controller_shift[2] = self.controller_state[2]
        end
        self.controller_strobe = new_strobe
    elseif addr >= 0x4000 and addr <= 0x4017 then
        if self.apu then
            self.apu:cpuWrite(addr, val)
        end
    elseif addr >= 0x4020 then
        self.mapper:cpuWrite(addr, val)
    end
end

function Bus:read16(addr)
    local lo = self:read(addr)
    local hi = self:read(band(addr + 1, 0xFFFF))
    return bor(lo, lshift(hi, 8))
end

function Bus:setButton(port, button_mask, pressed)
    if port ~= 1 and port ~= 2 then return end
    if pressed then
        self.controller_state[port] = bor(self.controller_state[port], button_mask)
    else
        self.controller_state[port] = band(self.controller_state[port], bnot(button_mask))
    end
end

return Bus