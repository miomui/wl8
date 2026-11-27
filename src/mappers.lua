local bit = require("bit")
local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift

local Mappers = {}

-- === Mapper 0: NROM ===
local function createMapper0(cart)
    local prg_mask = (cart.prg_size <= 16384) and 0x3FFF or 0x7FFF

    return {
        mirroring = cart.mirroring,

        reset = function(self)
            self.mirroring = cart.mirroring
        end,

        saveState = function(self)
            return { mirroring = self.mirroring }
        end,

        loadState = function(self, s)
            self.mirroring = s.mirroring or cart.mirroring
        end,

        cpuRead = function(_, addr)
            if addr >= 0x8000 then
                return cart.prg[band(addr, prg_mask)]
            elseif addr >= 0x6000 and cart.prg_ram_size > 0 then
                return cart.prg_ram[(addr - 0x6000) % cart.prg_ram_size]
            end
            return nil
        end,

        cpuWrite = function(_, addr, val)
            if addr >= 0x6000 and addr < 0x8000 and cart.prg_ram_size > 0 then
                cart.prg_ram[(addr - 0x6000) % cart.prg_ram_size] = val
            end
        end,

        ppuRead = function(_, addr)
            return cart.chr[band(addr, 0x1FFF)]
        end,

        ppuWrite = function(_, addr, val)
            if cart.is_chr_ram then
                cart.chr[band(addr, 0x1FFF)] = val
            end
        end,
    }
end

-- === Mapper 1: MMC1 (SxROM) ===
local function createMapper1(cart)
    local prg_16k_count = math.max(1, math.floor(cart.prg_size / 16384))
    local chr_4k_count  = math.max(1, math.floor(cart.chr_size / 4096))

    local shift_reg   = 0x10
    local control     = 0x0C
    local chr_bank0   = 0
    local chr_bank1   = 0
    local prg_bank    = 0
    local prg_ram_dis = false

    local prg_off0, prg_off1 = 0, 0
    local chr_off0, chr_off1 = 0, 0

    local mapper = { mirroring = cart.mirroring }

    local function updateBanks()
        local mir = band(control, 0x03)
        if mir == 0 then
            mapper.mirroring = "single_low"
        elseif mir == 1 then
            mapper.mirroring = "single_high"
        elseif mir == 2 then
            mapper.mirroring = "vertical"
        else
            mapper.mirroring = "horizontal"
        end

        local prg_mode = band(rshift(control, 2), 0x03)
        local outer = (prg_16k_count > 16) and band(chr_bank0, 0x10) or 0
        local pb = bor(band(prg_bank, 0x0F), outer)

        if prg_mode == 0 or prg_mode == 1 then
            local b = band(pb, 0xFE)
            prg_off0 = (b % prg_16k_count) * 16384
            prg_off1 = ((b + 1) % prg_16k_count) * 16384
        elseif prg_mode == 2 then
            prg_off0 = (outer % prg_16k_count) * 16384
            prg_off1 = (pb % prg_16k_count) * 16384
        else
            local last = (prg_16k_count > 16) and bor(outer, 0x0F) or (prg_16k_count - 1)
            prg_off0 = (pb % prg_16k_count) * 16384
            prg_off1 = (last % prg_16k_count) * 16384
        end

        if band(control, 0x10) == 0 then
            local c0 = band(chr_bank0, 0x1E)
            chr_off0 = (c0 % chr_4k_count) * 4096
            chr_off1 = ((c0 + 1) % chr_4k_count) * 4096
        else
            chr_off0 = (chr_bank0 % chr_4k_count) * 4096
            chr_off1 = (chr_bank1 % chr_4k_count) * 4096
        end
    end

    function mapper:reset()
        shift_reg   = 0x10
        control     = 0x0C
        chr_bank0   = 0
        chr_bank1   = 0
        prg_bank    = 0
        prg_ram_dis = false
        updateBanks()
    end

    function mapper:saveState()
        return {
            shift_reg   = shift_reg,
            control     = control,
            chr_bank0   = chr_bank0,
            chr_bank1   = chr_bank1,
            prg_bank    = prg_bank,
            prg_ram_dis = prg_ram_dis,
        }
    end

    function mapper:loadState(s)
        shift_reg   = s.shift_reg or 0x10
        control     = s.control or 0x0C
        chr_bank0   = s.chr_bank0 or 0
        chr_bank1   = s.chr_bank1 or 0
        prg_bank    = s.prg_bank or 0
        prg_ram_dis = s.prg_ram_dis and true or false
        updateBanks()
    end

    function mapper:cpuRead(addr)
        if addr >= 0xC000 then
            return cart.prg[prg_off1 + band(addr, 0x3FFF)]
        elseif addr >= 0x8000 then
            return cart.prg[prg_off0 + band(addr, 0x3FFF)]
        elseif addr >= 0x6000 and not prg_ram_dis and cart.prg_ram_size > 0 then
            return cart.prg_ram[(addr - 0x6000) % cart.prg_ram_size]
        end
        return nil
    end

    function mapper:cpuWrite(addr, val)
        if addr >= 0x6000 and addr < 0x8000 then
            if not prg_ram_dis and cart.prg_ram_size > 0 then
                cart.prg_ram[(addr - 0x6000) % cart.prg_ram_size] = val
            end
            return
        end

        if addr < 0x8000 then return end

        if band(val, 0x80) ~= 0 then
            shift_reg = 0x10
            control = bor(control, 0x0C)
            updateBanks()
        else
            local complete = (band(shift_reg, 0x01) ~= 0)
            shift_reg = bor(rshift(shift_reg, 1), lshift(band(val, 0x01), 4))
            if complete then
                local reg = band(rshift(addr, 13), 0x03)
                if reg == 0 then
                    control = shift_reg
                elseif reg == 1 then
                    chr_bank0 = shift_reg
                elseif reg == 2 then
                    chr_bank1 = shift_reg
                elseif reg == 3 then
                    prg_bank = band(shift_reg, 0x0F)
                    prg_ram_dis = (band(shift_reg, 0x10) ~= 0)
                end
                shift_reg = 0x10
                updateBanks()
            end
        end
    end

    function mapper:ppuRead(addr)
        addr = band(addr, 0x1FFF)
        if addr < 0x1000 then
            return cart.chr[chr_off0 + addr]
        else
            return cart.chr[chr_off1 + (addr - 0x1000)]
        end
    end

    function mapper:ppuWrite(addr, val)
        if not cart.is_chr_ram then return end
        addr = band(addr, 0x1FFF)
        if addr < 0x1000 then
            cart.chr[chr_off0 + addr] = val
        else
            cart.chr[chr_off1 + (addr - 0x1000)] = val
        end
    end

    mapper:reset()
    return mapper
end

-- === Mapper 2: UxROM ===
local function createMapper2(cart)
    local prg_16k_count = math.max(1, math.floor(cart.prg_size / 16384))
    local prg_off0 = 0
    local prg_off1 = (prg_16k_count - 1) * 16384

    return {
        mirroring = cart.mirroring,

        reset = function(self)
            self.mirroring = cart.mirroring
            prg_off0 = 0
        end,

        saveState = function()
            return { prg_off0 = prg_off0 }
        end,

        loadState = function(_, s)
            prg_off0 = s.prg_off0 or 0
        end,

        cpuRead = function(_, addr)
            if addr >= 0xC000 then
                return cart.prg[prg_off1 + band(addr, 0x3FFF)]
            elseif addr >= 0x8000 then
                return cart.prg[prg_off0 + band(addr, 0x3FFF)]
            elseif addr >= 0x6000 and cart.prg_ram_size > 0 then
                return cart.prg_ram[(addr - 0x6000) % cart.prg_ram_size]
            end
            return nil
        end,

        cpuWrite = function(_, addr, val)
            if addr >= 0x8000 then
                prg_off0 = (val % prg_16k_count) * 16384
            elseif addr >= 0x6000 and cart.prg_ram_size > 0 then
                cart.prg_ram[(addr - 0x6000) % cart.prg_ram_size] = val
            end
        end,

        ppuRead = function(_, addr)
            return cart.chr[band(addr, 0x1FFF)]
        end,

        ppuWrite = function(_, addr, val)
            if cart.is_chr_ram then
                cart.chr[band(addr, 0x1FFF)] = val
            end
        end,
    }
end

-- === Mapper 3: CNROM ===
local function createMapper3(cart)
    local prg_mask = (cart.prg_size <= 16384) and 0x3FFF or 0x7FFF
    local chr_8k_count = math.max(1, math.floor(cart.chr_size / 8192))
    local chr_off = 0

    return {
        mirroring = cart.mirroring,

        reset = function(self)
            self.mirroring = cart.mirroring
            chr_off = 0
        end,

        saveState = function()
            return { chr_off = chr_off }
        end,

        loadState = function(_, s)
            chr_off = s.chr_off or 0
        end,

        cpuRead = function(_, addr)
            if addr >= 0x8000 then
                return cart.prg[band(addr, prg_mask)]
            elseif addr >= 0x6000 and cart.prg_ram_size > 0 then
                return cart.prg_ram[(addr - 0x6000) % cart.prg_ram_size]
            end
            return nil
        end,

        cpuWrite = function(_, addr, val)
            if addr >= 0x8000 then
                chr_off = (val % chr_8k_count) * 8192
            elseif addr >= 0x6000 and cart.prg_ram_size > 0 then
                cart.prg_ram[(addr - 0x6000) % cart.prg_ram_size] = val
            end
        end,

        ppuRead = function(_, addr)
            return cart.chr[chr_off + band(addr, 0x1FFF)]
        end,

        ppuWrite = function(_, addr, val)
            if cart.is_chr_ram then
                cart.chr[chr_off + band(addr, 0x1FFF)] = val
            end
        end,
    }
end

-- === Mapper 4: MMC3 (TxROM) ===
local function createMapper4(cart)
    local prg_8k_count = math.max(2, math.floor(cart.prg_size / 8192))
    local chr_1k_count = math.max(8, math.floor(cart.chr_size / 1024))

    local regs = { [0]=0, 0, 0, 0, 0, 0, 0, 0 }
    local bank_select = 0
    local prg_mode    = 0
    local chr_inv     = 0

    local prg_ram_enable = true
    local prg_ram_ro     = false

    local irq_latch   = 0
    local irq_counter = 0
    local irq_reload  = false
    local irq_enabled = false

    local prg_off = { [0]=0, 0, 0, 0 }
    local chr_off = { [0]=0, 0, 0, 0, 0, 0, 0, 0 }

    local mapper = {
        mirroring = cart.mirroring,
        bus       = nil,
    }

    local function updateBanks()
        local last1 = prg_8k_count - 1
        local last2 = prg_8k_count - 2
        local r6 = band(regs[6], 0x3F) % prg_8k_count
        local r7 = band(regs[7], 0x3F) % prg_8k_count

        if prg_mode == 0 then
            prg_off[0] = r6 * 8192
            prg_off[1] = r7 * 8192
            prg_off[2] = last2 * 8192
            prg_off[3] = last1 * 8192
        else
            prg_off[0] = last2 * 8192
            prg_off[1] = r7 * 8192
            prg_off[2] = r6 * 8192
            prg_off[3] = last1 * 8192
        end

        local r0 = band(regs[0], 0xFE)
        local r1 = band(regs[1], 0xFE)

        if chr_inv == 0 then
            chr_off[0] = (r0 % chr_1k_count) * 1024
            chr_off[1] = ((r0 + 1) % chr_1k_count) * 1024
            chr_off[2] = (r1 % chr_1k_count) * 1024
            chr_off[3] = ((r1 + 1) % chr_1k_count) * 1024
            chr_off[4] = (regs[2] % chr_1k_count) * 1024
            chr_off[5] = (regs[3] % chr_1k_count) * 1024
            chr_off[6] = (regs[4] % chr_1k_count) * 1024
            chr_off[7] = (regs[5] % chr_1k_count) * 1024
        else
            chr_off[0] = (regs[2] % chr_1k_count) * 1024
            chr_off[1] = (regs[3] % chr_1k_count) * 1024
            chr_off[2] = (regs[4] % chr_1k_count) * 1024
            chr_off[3] = (regs[5] % chr_1k_count) * 1024
            chr_off[4] = (r0 % chr_1k_count) * 1024
            chr_off[5] = ((r0 + 1) % chr_1k_count) * 1024
            chr_off[6] = (r1 % chr_1k_count) * 1024
            chr_off[7] = ((r1 + 1) % chr_1k_count) * 1024
        end
    end

    function mapper:reset()
        for i = 0, 7 do regs[i] = 0 end
        bank_select = 0
        prg_mode = 0
        chr_inv = 0
        prg_ram_enable = true
        prg_ram_ro = false
        irq_latch = 0
        irq_counter = 0
        irq_reload = false
        irq_enabled = false
        self.mirroring = cart.mirroring
        updateBanks()
    end

    function mapper:saveState()
        return {
            r0 = regs[0], r1 = regs[1], r2 = regs[2], r3 = regs[3],
            r4 = regs[4], r5 = regs[5], r6 = regs[6], r7 = regs[7],
            bank_select    = bank_select,
            prg_mode       = prg_mode,
            chr_inv        = chr_inv,
            prg_ram_enable = prg_ram_enable,
            prg_ram_ro     = prg_ram_ro,
            irq_latch      = irq_latch,
            irq_counter    = irq_counter,
            irq_reload     = irq_reload,
            irq_enabled    = irq_enabled,
            mirroring      = self.mirroring,
        }
    end

    function mapper:loadState(s)
        regs[0] = s.r0 or 0; regs[1] = s.r1 or 0; regs[2] = s.r2 or 0; regs[3] = s.r3 or 0
        regs[4] = s.r4 or 0; regs[5] = s.r5 or 0; regs[6] = s.r6 or 0; regs[7] = s.r7 or 0
        bank_select    = s.bank_select or 0
        prg_mode       = s.prg_mode or 0
        chr_inv        = s.chr_inv or 0
        prg_ram_enable = (s.prg_ram_enable ~= false)
        prg_ram_ro     = s.prg_ram_ro and true or false
        irq_latch      = s.irq_latch or 0
        irq_counter    = s.irq_counter or 0
        irq_reload     = s.irq_reload and true or false
        irq_enabled    = s.irq_enabled and true or false
        self.mirroring = s.mirroring or cart.mirroring
        updateBanks()
    end

    function mapper:cpuRead(addr)
        if addr >= 0x8000 then
            local slot = rshift(addr - 0x8000, 13)
            return cart.prg[prg_off[slot] + band(addr, 0x1FFF)]
        elseif addr >= 0x6000 and prg_ram_enable and cart.prg_ram_size > 0 then
            return cart.prg_ram[(addr - 0x6000) % cart.prg_ram_size]
        end
        return nil
    end

    function mapper:cpuWrite(addr, val)
        if addr >= 0x6000 and addr < 0x8000 then
            if prg_ram_enable and not prg_ram_ro and cart.prg_ram_size > 0 then
                cart.prg_ram[(addr - 0x6000) % cart.prg_ram_size] = val
            end
            return
        end

        if addr < 0x8000 then return end

        local is_even = (band(addr, 1) == 0)
        if addr < 0xA000 then
            if is_even then
                bank_select = band(val, 0x07)
                prg_mode = (band(val, 0x40) ~= 0) and 1 or 0
                chr_inv  = (band(val, 0x80) ~= 0) and 1 or 0
                updateBanks()
            else
                regs[bank_select] = val
                updateBanks()
            end
        elseif addr < 0xC000 then
            if is_even then
                if cart.mirroring ~= "four_screen" then
                    self.mirroring = (band(val, 0x01) ~= 0) and "horizontal" or "vertical"
                end
            else
                prg_ram_enable = (band(val, 0x80) ~= 0)
                prg_ram_ro     = (band(val, 0x40) ~= 0)
            end
        elseif addr < 0xE000 then
            if is_even then
                irq_latch = val
            else
                irq_counter = 0
                irq_reload = true
            end
        else
            if is_even then
                irq_enabled = false
                if self.bus and self.bus.cpu then
                    self.bus.cpu.irq_pending = false
                end
            else
                irq_enabled = true
            end
        end
    end

    function mapper:ppuRead(addr)
        addr = band(addr, 0x1FFF)
        local slot = rshift(addr, 10)
        return cart.chr[chr_off[slot] + band(addr, 0x03FF)]
    end

    function mapper:ppuWrite(addr, val)
        if not cart.is_chr_ram then return end
        addr = band(addr, 0x1FFF)
        local slot = rshift(addr, 10)
        cart.chr[chr_off[slot] + band(addr, 0x03FF)] = val
    end

    function mapper:onScanline()
        if irq_counter == 0 or irq_reload then
            irq_counter = irq_latch
            irq_reload = false
        else
            irq_counter = irq_counter - 1
        end

        if irq_counter == 0 and irq_enabled then
            if self.bus and self.bus.cpu then
                self.bus.cpu.irq_pending = true
            end
        end
    end

    mapper:reset()
    return mapper
end

-- === Mapper 7: AxROM ===
local function createMapper7(cart)
    local prg_32k_count = math.max(1, math.floor(cart.prg_size / 32768))
    local prg_off = 0

    return {
        mirroring = "single_low",

        reset = function(self)
            prg_off = 0
            self.mirroring = "single_low"
        end,

        saveState = function(self)
            return { prg_off = prg_off, mirroring = self.mirroring }
        end,

        loadState = function(self, s)
            prg_off = s.prg_off or 0
            self.mirroring = s.mirroring or "single_low"
        end,

        cpuRead = function(_, addr)
            if addr >= 0x8000 then
                return cart.prg[prg_off + band(addr, 0x7FFF)]
            end
            return nil
        end,

        cpuWrite = function(self, addr, val)
            if addr >= 0x8000 then
                prg_off = (band(val, 0x07) % prg_32k_count) * 32768
                self.mirroring = (band(val, 0x10) ~= 0) and "single_high" or "single_low"
            end
        end,

        ppuRead = function(_, addr)
            return cart.chr[band(addr, 0x1FFF)]
        end,

        ppuWrite = function(_, addr, val)
            if cart.is_chr_ram then
                cart.chr[band(addr, 0x1FFF)] = val
            end
        end,
    }
end

-- === Mapper 66: GxROM ===
local function createMapper66(cart)
    local prg_32k_count = math.max(1, math.floor(cart.prg_size / 32768))
    local chr_8k_count  = math.max(1, math.floor(cart.chr_size / 8192))
    local prg_off = 0
    local chr_off = 0

    return {
        mirroring = cart.mirroring,

        reset = function(self)
            self.mirroring = cart.mirroring
            prg_off = 0
            chr_off = 0
        end,

        saveState = function()
            return { prg_off = prg_off, chr_off = chr_off }
        end,

        loadState = function(_, s)
            prg_off = s.prg_off or 0
            chr_off = s.chr_off or 0
        end,

        cpuRead = function(_, addr)
            if addr >= 0x8000 then
                return cart.prg[prg_off + band(addr, 0x7FFF)]
            end
            return nil
        end,

        cpuWrite = function(_, addr, val)
            if addr >= 0x8000 then
                prg_off = (band(rshift(val, 4), 0x03) % prg_32k_count) * 32768
                chr_off = (band(val, 0x03) % chr_8k_count) * 8192
            end
        end,

        ppuRead = function(_, addr)
            return cart.chr[chr_off + band(addr, 0x1FFF)]
        end,

        ppuWrite = function(_, addr, val)
            if cart.is_chr_ram then
                cart.chr[chr_off + band(addr, 0x1FFF)] = val
            end
        end,
    }
end

local FACTORIES = {
    [0]  = createMapper0,
    [1]  = createMapper1,
    [2]  = createMapper2,
    [3]  = createMapper3,
    [4]  = createMapper4,
    [7]  = createMapper7,
    [66] = createMapper66,
}

function Mappers.create(cart)
    local factory = FACTORIES[cart.mapper_id]
    if not factory then
        return nil, string.format(
            "Mapper %d is not supported yet (supported: 0, 1, 2, 3, 4, 7, 66)",
            cart.mapper_id
        )
    end
    return factory(cart)
end

return Mappers