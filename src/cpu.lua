local bit = require("bit")
local ffi = require("ffi")

local band, bor, bxor, bnot, lshift, rshift =
    bit.band, bit.bor, bit.bxor, bit.bnot, bit.lshift, bit.rshift

local CPU = {}
CPU.__index = CPU

CPU.FLAG = {
    C = 0x01,
    Z = 0x02,
    I = 0x04,
    D = 0x08,
    B = 0x10,
    U = 0x20,
    V = 0x40,
    N = 0x80,
}

local FLAG = CPU.FLAG

-- Таблица предрасчитанных флагов Z (0x02) и N (0x80) для любого байта 0..255
local ZN_TABLE = ffi.new("uint8_t[256]")
ZN_TABLE[0] = 0x02
for i = 1, 255 do
    ZN_TABLE[i] = (i >= 0x80) and 0x80 or 0x00
end

function CPU.new(bus)
    local self = setmetatable({
        bus    = bus,
        ram    = bus and bus.ram or nil,
        mapper = bus and bus.mapper or nil,

        a      = 0,
        x      = 0,
        y      = 0,
        sp     = 0xFD,
        pc     = 0x0000,
        status = bor(FLAG.U, FLAG.I),

        cycles       = 0,
        total_cycles = 0,
        nmi_pending  = false,
        irq_pending  = false,
        dma_aligned  = false,
    }, CPU)

    if bus then
        bus.cpu = self
    end

    return self
end

function CPU:reset()
    self.a = 0
    self.x = 0
    self.y = 0
    self.sp = 0xFD
    self.status = bor(FLAG.U, FLAG.I)
    self.pc = self.bus:read16(0xFFFC)

    self.cycles = 7
    self.total_cycles = 0
    self.nmi_pending = false
    self.irq_pending = false
    self.dma_aligned = false
end

-- === Статические local-хелперы (полностью инлайнятся LuaJIT) ===

local function read(bus, ram, mapper, addr)
    if addr < 0x2000 then
        return ram[band(addr, 0x07FF)]
    elseif addr >= 0x8000 then
        return mapper:cpuRead(addr)
    else
        return bus:read(addr)
    end
end

local function write(bus, ram, addr, val)
    if addr < 0x2000 then
        ram[band(addr, 0x07FF)] = val
    else
        bus:write(addr, val)
    end
end

local function fetch(self, bus, ram, mapper)
    local pc = self.pc
    self.pc = band(pc + 1, 0xFFFF)
    if pc >= 0x8000 then
        return mapper:cpuRead(pc)
    elseif pc < 0x2000 then
        return ram[band(pc, 0x07FF)]
    else
        return bus:read(pc)
    end
end

local function fetch16(self, bus, ram, mapper)
    local pc = self.pc
    if pc >= 0x8000 and pc < 0xFFFF then
        local lo = mapper:cpuRead(pc)
        local hi = mapper:cpuRead(pc + 1)
        self.pc = band(pc + 2, 0xFFFF)
        bus.open_bus = hi
        return bor(lo, lshift(hi, 8))
    end
    local lo = fetch(self, bus, ram, mapper)
    local hi = fetch(self, bus, ram, mapper)
    bus.open_bus = hi
    return bor(lo, lshift(hi, 8))
end

local function push(self, ram, val)
    local sp = self.sp
    ram[0x0100 + sp] = val
    self.sp = band(sp - 1, 0xFF)
end

local function pop(self, ram)
    local sp = band(self.sp + 1, 0xFF)
    self.sp = sp
    return ram[0x0100 + sp]
end

local function push16(self, ram, val)
    push(self, ram, rshift(val, 8))
    push(self, ram, band(val, 0xFF))
end

local function pop16(self, ram)
    local lo = pop(self, ram)
    local hi = pop(self, ram)
    return bor(lo, lshift(hi, 8))
end

-- Режимы адресации
local function am_izx(self, bus, ram, mapper)
    local p = band(fetch(self, bus, ram, mapper) + self.x, 0xFF)
    return bor(ram[p], lshift(ram[band(p + 1, 0xFF)], 8))
end

local function am_izy(self, bus, ram, mapper)
    local p = fetch(self, bus, ram, mapper)
    local base = bor(ram[p], lshift(ram[band(p + 1, 0xFF)], 8))
    local addr = band(base + self.y, 0xFFFF)
    return addr, (band(base, 0xFF00) ~= band(addr, 0xFF00))
end

local function am_abx(self, bus, ram, mapper)
    local base = fetch16(self, bus, ram, mapper)
    local addr = band(base + self.x, 0xFFFF)
    return addr, (band(base, 0xFF00) ~= band(addr, 0xFF00))
end

local function am_aby(self, bus, ram, mapper)
    local base = fetch16(self, bus, ram, mapper)
    local addr = band(base + self.y, 0xFFFF)
    return addr, (band(base, 0xFF00) ~= band(addr, 0xFF00))
end

local function am_ind(self, bus, ram, mapper)
    local ptr = fetch16(self, bus, ram, mapper)
    local lo = read(bus, ram, mapper, ptr)
    local hi_addr = (band(ptr, 0x00FF) == 0x00FF) and band(ptr, 0xFF00) or band(ptr + 1, 0xFFFF)
    local hi = read(bus, ram, mapper, hi_addr)
    return bor(lo, lshift(hi, 8))
end

-- Арифметика, сравнения, сдвиги и переходы
local function do_adc(self, m)
    local a = self.a
    local s = self.status
    local sum = a + m + band(s, 0x01)
    local res = band(sum, 0xFF)
    local ovf = band(bnot(bxor(a, m)), bxor(a, res), 0x80) ~= 0
    self.a = res
    s = band(s, 0x3C)
    if sum > 0xFF then s = bor(s, 0x01) end
    if ovf then s = bor(s, 0x40) end
    self.status = bor(s, ZN_TABLE[res])
end

local function do_cmp(self, reg, m)
    local diff = band(reg - m, 0xFF)
    local s = band(self.status, 0x7C)
    if reg >= m then s = bor(s, 0x01) end
    self.status = bor(s, ZN_TABLE[diff])
end

local function do_bit(self, m)
    local s = band(self.status, 0x3D)
    if band(self.a, m) == 0 then s = bor(s, 0x02) end
    self.status = bor(s, band(m, 0xC0))
end

local function do_asl(self, v)
    local s = band(self.status, 0x7C)
    if band(v, 0x80) ~= 0 then s = bor(s, 0x01) end
    v = band(lshift(v, 1), 0xFF)
    self.status = bor(s, ZN_TABLE[v])
    return v
end

local function do_lsr(self, v)
    local s = band(self.status, 0x7C)
    if band(v, 0x01) ~= 0 then s = bor(s, 0x01) end
    v = rshift(v, 1)
    self.status = bor(s, ZN_TABLE[v])
    return v
end

local function do_rol(self, v)
    local s = self.status
    local old_c = band(s, 0x01)
    s = band(s, 0x7C)
    if band(v, 0x80) ~= 0 then s = bor(s, 0x01) end
    v = band(bor(lshift(v, 1), old_c), 0xFF)
    self.status = bor(s, ZN_TABLE[v])
    return v
end

local function do_ror(self, v)
    local s = self.status
    local old_c = band(s, 0x01)
    s = band(s, 0x7C)
    if band(v, 0x01) ~= 0 then s = bor(s, 0x01) end
    v = bor(rshift(v, 1), (old_c ~= 0) and 0x80 or 0)
    self.status = bor(s, ZN_TABLE[v])
    return v
end

local function do_branch(self, bus, ram, mapper, cond)
    local off = fetch(self, bus, ram, mapper)
    if not cond then return 2 end
    if off >= 0x80 then off = off - 256 end
    local old_pc = self.pc
    local target = band(old_pc + off, 0xFFFF)
    self.pc = target
    return (band(old_pc, 0xFF00) ~= band(target, 0xFF00)) and 4 or 3
end

-- === Аппаратные прерывания ===

function CPU:nmi()
    local ram = self.ram
    push16(self, ram, self.pc)
    push(self, ram, bor(band(self.status, 0xEF), 0x20))
    self.status = bor(self.status, FLAG.I)
    self.pc = self.bus:read16(0xFFFA)
    return 7
end

function CPU:irq()
    if band(self.status, FLAG.I) ~= 0 then
        return 0
    end
    local ram = self.ram
    push16(self, ram, self.pc)
    push(self, ram, bor(band(self.status, 0xEF), 0x20))
    self.status = bor(self.status, FLAG.I)
    self.pc = self.bus:read16(0xFFFE)
    return 7
end

-- === Плоский диспетчер 6502 (без таблиц замыканий) ===

function CPU:step()
    local bus    = self.bus
    local ram    = self.ram
    local mapper = self.mapper
    local op     = fetch(self, bus, ram, mapper)

    if op < 0x80 then
        if op < 0x40 then
            if op < 0x20 then
                if op < 0x10 then
                    -- 0x00..0x0F
                    if op == 0x09 then
                        local a = bor(self.a, fetch(self, bus, ram, mapper))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 2
                    elseif op == 0x05 then
                        local a = bor(self.a, ram[fetch(self, bus, ram, mapper)])
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 3
                    elseif op == 0x0A then
                        self.a = do_asl(self, self.a); return 2
                    elseif op == 0x06 then
                        local z = fetch(self, bus, ram, mapper); ram[z] = do_asl(self, ram[z]); return 5
                    elseif op == 0x0D then
                        local a = bor(self.a, read(bus, ram, mapper, fetch16(self, bus, ram, mapper)))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 4
                    elseif op == 0x0E then
                        local ad = fetch16(self, bus, ram, mapper); write(bus, ram, ad, do_asl(self, read(bus, ram, mapper, ad))); return 6
                    elseif op == 0x08 then
                        push(self, ram, bor(self.status, 0x30)); return 3
                    elseif op == 0x01 then
                        local a = bor(self.a, read(bus, ram, mapper, am_izx(self, bus, ram, mapper)))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 6
                    elseif op == 0x00 then
                        self.pc = band(self.pc + 1, 0xFFFF)
                        push16(self, ram, self.pc)
                        push(self, ram, bor(self.status, 0x30))
                        self.status = bor(self.status, FLAG.I)
                        self.pc = bus:read16(0xFFFE)
                        return 7
                    elseif op == 0x04 then fetch(self, bus, ram, mapper); return 3
                    elseif op == 0x0C then fetch16(self, bus, ram, mapper); return 4
                    end
                else
                    -- 0x10..0x1F
                    if op == 0x10 then return do_branch(self, bus, ram, mapper, band(self.status, 0x80) == 0)
                    elseif op == 0x18 then self.status = band(self.status, 0xFE); return 2
                    elseif op == 0x15 then
                        local a = bor(self.a, ram[band(fetch(self, bus, ram, mapper) + self.x, 0xFF)])
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 4
                    elseif op == 0x11 then
                        local ad, pc = am_izy(self, bus, ram, mapper)
                        local a = bor(self.a, read(bus, ram, mapper, ad))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return pc and 6 or 5
                    elseif op == 0x19 then
                        local ad, pc = am_aby(self, bus, ram, mapper)
                        local a = bor(self.a, read(bus, ram, mapper, ad))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return pc and 5 or 4
                    elseif op == 0x1D then
                        local ad, pc = am_abx(self, bus, ram, mapper)
                        local a = bor(self.a, read(bus, ram, mapper, ad))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return pc and 5 or 4
                    elseif op == 0x16 then
                        local z = band(fetch(self, bus, ram, mapper) + self.x, 0xFF); ram[z] = do_asl(self, ram[z]); return 6
                    elseif op == 0x1E then
                        local ad = am_abx(self, bus, ram, mapper); write(bus, ram, ad, do_asl(self, read(bus, ram, mapper, ad))); return 7
                    elseif op == 0x14 then fetch(self, bus, ram, mapper); return 4
                    elseif op == 0x1A then return 2
                    elseif op == 0x1C then local _, pc = am_abx(self, bus, ram, mapper); return pc and 5 or 4
                    end
                end
            else
                if op < 0x30 then
                    -- 0x20..0x2F
                    if op == 0x20 then
                        local target = fetch16(self, bus, ram, mapper)
                        push16(self, ram, band(self.pc - 1, 0xFFFF))
                        self.pc = target
                        return 6
                    elseif op == 0x29 then
                        local a = band(self.a, fetch(self, bus, ram, mapper))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 2
                    elseif op == 0x25 then
                        local a = band(self.a, ram[fetch(self, bus, ram, mapper)])
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 3
                    elseif op == 0x2C then do_bit(self, read(bus, ram, mapper, fetch16(self, bus, ram, mapper))); return 4
                    elseif op == 0x24 then do_bit(self, ram[fetch(self, bus, ram, mapper)]); return 3
                    elseif op == 0x2A then self.a = do_rol(self, self.a); return 2
                    elseif op == 0x26 then local z = fetch(self, bus, ram, mapper); ram[z] = do_rol(self, ram[z]); return 5
                    elseif op == 0x2D then
                        local a = band(self.a, read(bus, ram, mapper, fetch16(self, bus, ram, mapper)))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 4
                    elseif op == 0x2E then
                        local ad = fetch16(self, bus, ram, mapper); write(bus, ram, ad, do_rol(self, read(bus, ram, mapper, ad))); return 6
                    elseif op == 0x28 then self.status = bor(band(pop(self, ram), 0xEF), 0x20); return 4
                    elseif op == 0x21 then
                        local a = band(self.a, read(bus, ram, mapper, am_izx(self, bus, ram, mapper)))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 6
                    end
                else
                    -- 0x30..0x3F
                    if op == 0x30 then return do_branch(self, bus, ram, mapper, band(self.status, 0x80) ~= 0)
                    elseif op == 0x38 then self.status = bor(self.status, 0x01); return 2
                    elseif op == 0x35 then
                        local a = band(self.a, ram[band(fetch(self, bus, ram, mapper) + self.x, 0xFF)])
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 4
                    elseif op == 0x31 then
                        local ad, pc = am_izy(self, bus, ram, mapper)
                        local a = band(self.a, read(bus, ram, mapper, ad))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return pc and 6 or 5
                    elseif op == 0x39 then
                        local ad, pc = am_aby(self, bus, ram, mapper)
                        local a = band(self.a, read(bus, ram, mapper, ad))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return pc and 5 or 4
                    elseif op == 0x3D then
                        local ad, pc = am_abx(self, bus, ram, mapper)
                        local a = band(self.a, read(bus, ram, mapper, ad))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return pc and 5 or 4
                    elseif op == 0x36 then
                        local z = band(fetch(self, bus, ram, mapper) + self.x, 0xFF); ram[z] = do_rol(self, ram[z]); return 6
                    elseif op == 0x3E then
                        local ad = am_abx(self, bus, ram, mapper); write(bus, ram, ad, do_rol(self, read(bus, ram, mapper, ad))); return 7
                    elseif op == 0x34 then fetch(self, bus, ram, mapper); return 4
                    elseif op == 0x3A then return 2
                    elseif op == 0x3C then local _, pc = am_abx(self, bus, ram, mapper); return pc and 5 or 4
                    end
                end
            end
        else
            if op < 0x60 then
                if op < 0x50 then
                    -- 0x40..0x4F
                    if op == 0x4C then self.pc = fetch16(self, bus, ram, mapper); return 3
                    elseif op == 0x48 then push(self, ram, self.a); return 3
                    elseif op == 0x4A then self.a = do_lsr(self, self.a); return 2
                    elseif op == 0x49 then
                        local a = bxor(self.a, fetch(self, bus, ram, mapper))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 2
                    elseif op == 0x45 then
                        local a = bxor(self.a, ram[fetch(self, bus, ram, mapper)])
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 3
                    elseif op == 0x46 then local z = fetch(self, bus, ram, mapper); ram[z] = do_lsr(self, ram[z]); return 5
                    elseif op == 0x4D then
                        local a = bxor(self.a, read(bus, ram, mapper, fetch16(self, bus, ram, mapper)))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 4
                    elseif op == 0x4E then
                        local ad = fetch16(self, bus, ram, mapper); write(bus, ram, ad, do_lsr(self, read(bus, ram, mapper, ad))); return 6
                    elseif op == 0x40 then
                        self.status = bor(band(pop(self, ram), 0xEF), 0x20)
                        self.pc = pop16(self, ram)
                        return 6
                    elseif op == 0x41 then
                        local a = bxor(self.a, read(bus, ram, mapper, am_izx(self, bus, ram, mapper)))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 6
                    elseif op == 0x44 then fetch(self, bus, ram, mapper); return 3
                    end
                else
                    -- 0x50..0x5F
                    if op == 0x50 then return do_branch(self, bus, ram, mapper, band(self.status, 0x40) == 0)
                    elseif op == 0x58 then self.status = band(self.status, 0xFB); return 2
                    elseif op == 0x55 then
                        local a = bxor(self.a, ram[band(fetch(self, bus, ram, mapper) + self.x, 0xFF)])
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 4
                    elseif op == 0x51 then
                        local ad, pc = am_izy(self, bus, ram, mapper)
                        local a = bxor(self.a, read(bus, ram, mapper, ad))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return pc and 6 or 5
                    elseif op == 0x59 then
                        local ad, pc = am_aby(self, bus, ram, mapper)
                        local a = bxor(self.a, read(bus, ram, mapper, ad))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return pc and 5 or 4
                    elseif op == 0x5D then
                        local ad, pc = am_abx(self, bus, ram, mapper)
                        local a = bxor(self.a, read(bus, ram, mapper, ad))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return pc and 5 or 4
                    elseif op == 0x56 then
                        local z = band(fetch(self, bus, ram, mapper) + self.x, 0xFF); ram[z] = do_lsr(self, ram[z]); return 6
                    elseif op == 0x5E then
                        local ad = am_abx(self, bus, ram, mapper); write(bus, ram, ad, do_lsr(self, read(bus, ram, mapper, ad))); return 7
                    elseif op == 0x54 then fetch(self, bus, ram, mapper); return 4
                    elseif op == 0x5A then return 2
                    elseif op == 0x5C then local _, pc = am_abx(self, bus, ram, mapper); return pc and 5 or 4
                    end
                end
            else
                if op < 0x70 then
                    -- 0x60..0x6F
                    if op == 0x60 then self.pc = band(pop16(self, ram) + 1, 0xFFFF); return 6
                    elseif op == 0x68 then
                        local a = pop(self, ram)
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 4
                    elseif op == 0x69 then do_adc(self, fetch(self, bus, ram, mapper)); return 2
                    elseif op == 0x65 then do_adc(self, ram[fetch(self, bus, ram, mapper)]); return 3
                    elseif op == 0x6A then self.a = do_ror(self, self.a); return 2
                    elseif op == 0x6D then do_adc(self, read(bus, ram, mapper, fetch16(self, bus, ram, mapper))); return 4
                    elseif op == 0x66 then local z = fetch(self, bus, ram, mapper); ram[z] = do_ror(self, ram[z]); return 5
                    elseif op == 0x6C then self.pc = am_ind(self, bus, ram, mapper); return 5
                    elseif op == 0x6E then
                        local ad = fetch16(self, bus, ram, mapper); write(bus, ram, ad, do_ror(self, read(bus, ram, mapper, ad))); return 6
                    elseif op == 0x61 then do_adc(self, read(bus, ram, mapper, am_izx(self, bus, ram, mapper))); return 6
                    elseif op == 0x64 then fetch(self, bus, ram, mapper); return 3
                    end
                else
                    -- 0x70..0x7F
                    if op == 0x70 then return do_branch(self, bus, ram, mapper, band(self.status, 0x40) ~= 0)
                    elseif op == 0x78 then self.status = bor(self.status, 0x04); return 2
                    elseif op == 0x75 then do_adc(self, ram[band(fetch(self, bus, ram, mapper) + self.x, 0xFF)]); return 4
                    elseif op == 0x71 then
                        local ad, pc = am_izy(self, bus, ram, mapper); do_adc(self, read(bus, ram, mapper, ad)); return pc and 6 or 5
                    elseif op == 0x79 then
                        local ad, pc = am_aby(self, bus, ram, mapper); do_adc(self, read(bus, ram, mapper, ad)); return pc and 5 or 4
                    elseif op == 0x7D then
                        local ad, pc = am_abx(self, bus, ram, mapper); do_adc(self, read(bus, ram, mapper, ad)); return pc and 5 or 4
                    elseif op == 0x76 then
                        local z = band(fetch(self, bus, ram, mapper) + self.x, 0xFF); ram[z] = do_ror(self, ram[z]); return 6
                    elseif op == 0x7E then
                        local ad = am_abx(self, bus, ram, mapper); write(bus, ram, ad, do_ror(self, read(bus, ram, mapper, ad))); return 7
                    elseif op == 0x74 then fetch(self, bus, ram, mapper); return 4
                    elseif op == 0x7A then return 2
                    elseif op == 0x7C then local _, pc = am_abx(self, bus, ram, mapper); return pc and 5 or 4
                    end
                end
            end
        end
    else
        if op < 0xC0 then
            if op < 0xA0 then
                if op < 0x90 then
                    -- 0x80..0x8F
                    if op == 0x85 then ram[fetch(self, bus, ram, mapper)] = self.a; return 3
                    elseif op == 0x8D then write(bus, ram, fetch16(self, bus, ram, mapper), self.a); return 4
                    elseif op == 0x88 then
                        local y = band(self.y - 1, 0xFF)
                        self.y = y; self.status = bor(band(self.status, 0x7D), ZN_TABLE[y]); return 2
                    elseif op == 0x8A then
                        local a = self.x
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 2
                    elseif op == 0x86 then ram[fetch(self, bus, ram, mapper)] = self.x; return 3
                    elseif op == 0x84 then ram[fetch(self, bus, ram, mapper)] = self.y; return 3
                    elseif op == 0x8E then write(bus, ram, fetch16(self, bus, ram, mapper), self.x); return 4
                    elseif op == 0x8C then write(bus, ram, fetch16(self, bus, ram, mapper), self.y); return 4
                    elseif op == 0x81 then write(bus, ram, am_izx(self, bus, ram, mapper), self.a); return 6
                    elseif op == 0x80 or op == 0x82 or op == 0x89 then fetch(self, bus, ram, mapper); return 2
                    end
                else
                    -- 0x90..0x9F
                    if op == 0x90 then return do_branch(self, bus, ram, mapper, band(self.status, 0x01) == 0)
                    elseif op == 0x95 then ram[band(fetch(self, bus, ram, mapper) + self.x, 0xFF)] = self.a; return 4
                    elseif op == 0x9D then write(bus, ram, am_abx(self, bus, ram, mapper), self.a); return 5
                    elseif op == 0x99 then write(bus, ram, am_aby(self, bus, ram, mapper), self.a); return 5
                    elseif op == 0x91 then write(bus, ram, am_izy(self, bus, ram, mapper), self.a); return 6
                    elseif op == 0x98 then
                        local a = self.y
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 2
                    elseif op == 0x9A then self.sp = self.x; return 2
                    elseif op == 0x94 then ram[band(fetch(self, bus, ram, mapper) + self.x, 0xFF)] = self.y; return 4
                    elseif op == 0x96 then ram[band(fetch(self, bus, ram, mapper) + self.y, 0xFF)] = self.x; return 4
                    end
                end
            else
                if op < 0xB0 then
                    -- 0xA0..0xAF
                    if op == 0xA9 then
                        local a = fetch(self, bus, ram, mapper)
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 2
                    elseif op == 0xA5 then
                        local a = ram[fetch(self, bus, ram, mapper)]
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 3
                    elseif op == 0xAD then
                        local a = read(bus, ram, mapper, fetch16(self, bus, ram, mapper))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 4
                    elseif op == 0xA2 then
                        local x = fetch(self, bus, ram, mapper)
                        self.x = x; self.status = bor(band(self.status, 0x7D), ZN_TABLE[x]); return 2
                    elseif op == 0xA0 then
                        local y = fetch(self, bus, ram, mapper)
                        self.y = y; self.status = bor(band(self.status, 0x7D), ZN_TABLE[y]); return 2
                    elseif op == 0xA6 then
                        local x = ram[fetch(self, bus, ram, mapper)]
                        self.x = x; self.status = bor(band(self.status, 0x7D), ZN_TABLE[x]); return 3
                    elseif op == 0xA4 then
                        local y = ram[fetch(self, bus, ram, mapper)]
                        self.y = y; self.status = bor(band(self.status, 0x7D), ZN_TABLE[y]); return 3
                    elseif op == 0xAA then
                        local x = self.a
                        self.x = x; self.status = bor(band(self.status, 0x7D), ZN_TABLE[x]); return 2
                    elseif op == 0xA8 then
                        local y = self.a
                        self.y = y; self.status = bor(band(self.status, 0x7D), ZN_TABLE[y]); return 2
                    elseif op == 0xAE then
                        local x = read(bus, ram, mapper, fetch16(self, bus, ram, mapper))
                        self.x = x; self.status = bor(band(self.status, 0x7D), ZN_TABLE[x]); return 4
                    elseif op == 0xAC then
                        local y = read(bus, ram, mapper, fetch16(self, bus, ram, mapper))
                        self.y = y; self.status = bor(band(self.status, 0x7D), ZN_TABLE[y]); return 4
                    elseif op == 0xA1 then
                        local a = read(bus, ram, mapper, am_izx(self, bus, ram, mapper))
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 6
                    end
                else
                    -- 0xB0..0xBF
                    if op == 0xB0 then return do_branch(self, bus, ram, mapper, band(self.status, 0x01) ~= 0)
                    elseif op == 0xBD then
                        local ad, pc = am_abx(self, bus, ram, mapper)
                        local a = read(bus, ram, mapper, ad)
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return pc and 5 or 4
                    elseif op == 0xB9 then
                        local ad, pc = am_aby(self, bus, ram, mapper)
                        local a = read(bus, ram, mapper, ad)
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return pc and 5 or 4
                    elseif op == 0xB1 then
                        local ad, pc = am_izy(self, bus, ram, mapper)
                        local a = read(bus, ram, mapper, ad)
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return pc and 6 or 5
                    elseif op == 0xB5 then
                        local a = ram[band(fetch(self, bus, ram, mapper) + self.x, 0xFF)]
                        self.a = a; self.status = bor(band(self.status, 0x7D), ZN_TABLE[a]); return 4
                    elseif op == 0xB4 then
                        local y = ram[band(fetch(self, bus, ram, mapper) + self.x, 0xFF)]
                        self.y = y; self.status = bor(band(self.status, 0x7D), ZN_TABLE[y]); return 4
                    elseif op == 0xB6 then
                        local x = ram[band(fetch(self, bus, ram, mapper) + self.y, 0xFF)]
                        self.x = x; self.status = bor(band(self.status, 0x7D), ZN_TABLE[x]); return 4
                    elseif op == 0xBC then
                        local ad, pc = am_abx(self, bus, ram, mapper)
                        local y = read(bus, ram, mapper, ad)
                        self.y = y; self.status = bor(band(self.status, 0x7D), ZN_TABLE[y]); return pc and 5 or 4
                    elseif op == 0xBE then
                        local ad, pc = am_aby(self, bus, ram, mapper)
                        local x = read(bus, ram, mapper, ad)
                        self.x = x; self.status = bor(band(self.status, 0x7D), ZN_TABLE[x]); return pc and 5 or 4
                    elseif op == 0xBA then
                        local x = self.sp
                        self.x = x; self.status = bor(band(self.status, 0x7D), ZN_TABLE[x]); return 2
                    elseif op == 0xB8 then self.status = band(self.status, 0xBF); return 2
                    end
                end
            end
        else
            if op < 0xE0 then
                if op < 0xD0 then
                    -- 0xC0..0xCF
                    if op == 0xC9 then do_cmp(self, self.a, fetch(self, bus, ram, mapper)); return 2
                    elseif op == 0xC8 then
                        local y = band(self.y + 1, 0xFF)
                        self.y = y; self.status = bor(band(self.status, 0x7D), ZN_TABLE[y]); return 2
                    elseif op == 0xCA then
                        local x = band(self.x - 1, 0xFF)
                        self.x = x; self.status = bor(band(self.status, 0x7D), ZN_TABLE[x]); return 2
                    elseif op == 0xC5 then do_cmp(self, self.a, ram[fetch(self, bus, ram, mapper)]); return 3
                    elseif op == 0xC6 then
                        local z = fetch(self, bus, ram, mapper)
                        local v = band(ram[z] - 1, 0xFF); ram[z] = v
                        self.status = bor(band(self.status, 0x7D), ZN_TABLE[v]); return 5
                    elseif op == 0xC0 then do_cmp(self, self.y, fetch(self, bus, ram, mapper)); return 2
                    elseif op == 0xCD then do_cmp(self, self.a, read(bus, ram, mapper, fetch16(self, bus, ram, mapper))); return 4
                    elseif op == 0xCE then
                        local ad = fetch16(self, bus, ram, mapper)
                        local v = band(read(bus, ram, mapper, ad) - 1, 0xFF); write(bus, ram, ad, v)
                        self.status = bor(band(self.status, 0x7D), ZN_TABLE[v]); return 6
                    elseif op == 0xC4 then do_cmp(self, self.y, ram[fetch(self, bus, ram, mapper)]); return 3
                    elseif op == 0xCC then do_cmp(self, self.y, read(bus, ram, mapper, fetch16(self, bus, ram, mapper))); return 4
                    elseif op == 0xC1 then do_cmp(self, self.a, read(bus, ram, mapper, am_izx(self, bus, ram, mapper))); return 6
                    elseif op == 0xC2 then fetch(self, bus, ram, mapper); return 2
                    end
                else
                    -- 0xD0..0xDF
                    if op == 0xD0 then return do_branch(self, bus, ram, mapper, band(self.status, 0x02) == 0)
                    elseif op == 0xD5 then do_cmp(self, self.a, ram[band(fetch(self, bus, ram, mapper) + self.x, 0xFF)]); return 4
                    elseif op == 0xDD then
                        local ad, pc = am_abx(self, bus, ram, mapper); do_cmp(self, self.a, read(bus, ram, mapper, ad)); return pc and 5 or 4
                    elseif op == 0xD9 then
                        local ad, pc = am_aby(self, bus, ram, mapper); do_cmp(self, self.a, read(bus, ram, mapper, ad)); return pc and 5 or 4
                    elseif op == 0xD1 then
                        local ad, pc = am_izy(self, bus, ram, mapper); do_cmp(self, self.a, read(bus, ram, mapper, ad)); return pc and 6 or 5
                    elseif op == 0xD6 then
                        local z = band(fetch(self, bus, ram, mapper) + self.x, 0xFF)
                        local v = band(ram[z] - 1, 0xFF); ram[z] = v
                        self.status = bor(band(self.status, 0x7D), ZN_TABLE[v]); return 6
                    elseif op == 0xDE then
                        local ad = am_abx(self, bus, ram, mapper)
                        local v = band(read(bus, ram, mapper, ad) - 1, 0xFF); write(bus, ram, ad, v)
                        self.status = bor(band(self.status, 0x7D), ZN_TABLE[v]); return 7
                    elseif op == 0xD8 then self.status = band(self.status, 0xF7); return 2
                    elseif op == 0xD4 then fetch(self, bus, ram, mapper); return 4
                    elseif op == 0xDA then return 2
                    elseif op == 0xDC then local _, pc = am_abx(self, bus, ram, mapper); return pc and 5 or 4
                    end
                end
            else
                if op < 0xF0 then
                    -- 0xE0..0xEF
                    if op == 0xE8 then
                        local x = band(self.x + 1, 0xFF)
                        self.x = x; self.status = bor(band(self.status, 0x7D), ZN_TABLE[x]); return 2
                    elseif op == 0xE6 then
                        local z = fetch(self, bus, ram, mapper)
                        local v = band(ram[z] + 1, 0xFF); ram[z] = v
                        self.status = bor(band(self.status, 0x7D), ZN_TABLE[v]); return 5
                    elseif op == 0xE0 then do_cmp(self, self.x, fetch(self, bus, ram, mapper)); return 2
                    elseif op == 0xE9 or op == 0xEB then do_adc(self, bxor(fetch(self, bus, ram, mapper), 0xFF)); return 2
                    elseif op == 0xE5 then do_adc(self, bxor(ram[fetch(self, bus, ram, mapper)], 0xFF)); return 3
                    elseif op == 0xEA then return 2
                    elseif op == 0xEE then
                        local ad = fetch16(self, bus, ram, mapper)
                        local v = band(read(bus, ram, mapper, ad) + 1, 0xFF); write(bus, ram, ad, v)
                        self.status = bor(band(self.status, 0x7D), ZN_TABLE[v]); return 6
                    elseif op == 0xED then do_adc(self, bxor(read(bus, ram, mapper, fetch16(self, bus, ram, mapper)), 0xFF)); return 4
                    elseif op == 0xE4 then do_cmp(self, self.x, ram[fetch(self, bus, ram, mapper)]); return 3
                    elseif op == 0xEC then do_cmp(self, self.x, read(bus, ram, mapper, fetch16(self, bus, ram, mapper))); return 4
                    elseif op == 0xE1 then do_adc(self, bxor(read(bus, ram, mapper, am_izx(self, bus, ram, mapper)), 0xFF)); return 6
                    elseif op == 0xE2 then fetch(self, bus, ram, mapper); return 2
                    end
                else
                    -- 0xF0..0xFF
                    if op == 0xF0 then return do_branch(self, bus, ram, mapper, band(self.status, 0x02) ~= 0)
                    elseif op == 0xF5 then do_adc(self, bxor(ram[band(fetch(self, bus, ram, mapper) + self.x, 0xFF)], 0xFF)); return 4
                    elseif op == 0xFD then
                        local ad, pc = am_abx(self, bus, ram, mapper); do_adc(self, bxor(read(bus, ram, mapper, ad), 0xFF)); return pc and 5 or 4
                    elseif op == 0xF9 then
                        local ad, pc = am_aby(self, bus, ram, mapper); do_adc(self, bxor(read(bus, ram, mapper, ad), 0xFF)); return pc and 5 or 4
                    elseif op == 0xF1 then
                        local ad, pc = am_izy(self, bus, ram, mapper); do_adc(self, bxor(read(bus, ram, mapper, ad), 0xFF)); return pc and 6 or 5
                    elseif op == 0xF6 then
                        local z = band(fetch(self, bus, ram, mapper) + self.x, 0xFF)
                        local v = band(ram[z] + 1, 0xFF); ram[z] = v
                        self.status = bor(band(self.status, 0x7D), ZN_TABLE[v]); return 6
                    elseif op == 0xFE then
                        local ad = am_abx(self, bus, ram, mapper)
                        local v = band(read(bus, ram, mapper, ad) + 1, 0xFF); write(bus, ram, ad, v)
                        self.status = bor(band(self.status, 0x7D), ZN_TABLE[v]); return 7
                    elseif op == 0xF8 then self.status = bor(self.status, 0x08); return 2
                    elseif op == 0xF4 then fetch(self, bus, ram, mapper); return 4
                    elseif op == 0xFA then return 2
                    elseif op == 0xFC then local _, pc = am_abx(self, bus, ram, mapper); return pc and 5 or 4
                    end
                end
            end
        end
    end

    -- Неизвестный / нелегальный опкод: безопасный NOP
    return 2
end

function CPU:clock()
    self.total_cycles = self.total_cycles + 1

    if self.bus.dma_cycles > 0 then
        if not self.dma_aligned then
            self.dma_aligned = true
            if self.total_cycles % 2 == 1 then
                self.bus.dma_cycles = self.bus.dma_cycles + 1
            end
        end
        self.bus.dma_cycles = self.bus.dma_cycles - 1
        if self.bus.dma_cycles == 0 then
            self.dma_aligned = false
        end
        return
    end

    if self.cycles > 0 then
        self.cycles = self.cycles - 1
        return
    end

    if self.nmi_pending then
        self.nmi_pending = false
        self.cycles = self:nmi() - 1
        return
    elseif self.irq_pending and band(self.status, FLAG.I) == 0 then
        self.irq_pending = false
        self.cycles = self:irq() - 1
        return
    end

    self.cycles = self:step() - 1
end

function CPU:debugState()
    local op = read(self.bus, self.ram, self.mapper, self.pc)
    return string.format(
        "PC:$%04X [%02X]  A:$%02X X:$%02X Y:$%02X SP:$%02X P:$%02X",
        self.pc, op, self.a, self.x, self.y, self.sp, self.status
    )
end

return CPU