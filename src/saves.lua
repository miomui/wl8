local ffi = require("ffi")

local Saves = {}
Saves.__index = Saves

local SAVE_DIR  = "SAVES"
local MAGIC     = "WL8S"
local VERSION   = 1
local MAX_SLOTS = 5

local tmp_u32 = ffi.new("uint32_t[1]")
local tmp_f64 = ffi.new("double[1]")

-- === Быстрый бинарный сериализатор (без loadstring) ===

local function writeVal(out, v)
    local tv = type(v)
    if tv == "nil" then
        out[#out + 1] = "\0"
    elseif tv == "boolean" then
        out[#out + 1] = v and "\2" or "\1"
    elseif tv == "number" then
        tmp_f64[0] = v
        out[#out + 1] = "\3"
        out[#out + 1] = ffi.string(tmp_f64, 8)
    elseif tv == "string" then
        tmp_u32[0] = #v
        out[#out + 1] = "\4"
        out[#out + 1] = ffi.string(tmp_u32, 4)
        out[#out + 1] = v
    elseif tv == "table" then
        out[#out + 1] = "\5"
        for k, val in pairs(v) do
            if val ~= nil then
                writeVal(out, k)
                writeVal(out, val)
            end
        end
        out[#out + 1] = "\0"
    end
end

local function readVal(data, pos)
    local len = #data
    if pos > len then return nil, pos, "eof" end
    local tag = data:byte(pos)
    pos = pos + 1

    if tag == 0 then
        return nil, pos
    elseif tag == 1 then
        return false, pos
    elseif tag == 2 then
        return true, pos
    elseif tag == 3 then
        if pos + 7 > len then return nil, pos, "eof" end
        ffi.copy(tmp_f64, data:sub(pos, pos + 7), 8)
        return tonumber(tmp_f64[0]), pos + 8
    elseif tag == 4 then
        if pos + 3 > len then return nil, pos, "eof" end
        ffi.copy(tmp_u32, data:sub(pos, pos + 3), 4)
        local slen = tonumber(tmp_u32[0])
        if pos + 4 + slen - 1 > len then return nil, pos, "eof" end
        return data:sub(pos + 4, pos + 4 + slen - 1), pos + 4 + slen
    elseif tag == 5 then
        local t = {}
        while true do
            if pos > len then return nil, pos, "eof" end
            if data:byte(pos) == 0 then
                return t, pos + 1
            end
            local k, p1, e1 = readVal(data, pos)
            if e1 then return nil, p1, e1 end
            local v, p2, e2 = readVal(data, p1)
            if e2 then return nil, p2, e2 end
            t[k] = v
            pos = p2
        end
    end
    return nil, pos, "bad tag"
end

local function copyShallow(src)
    local dst = {}
    for k, v in pairs(src) do
        local tv = type(v)
        if tv == "number" or tv == "boolean" or tv == "string" then
            dst[k] = v
        end
    end
    return dst
end

local function applyShallow(dst, src)
    if not src then return end
    for k, v in pairs(src) do
        dst[k] = v
    end
end

local function romSlug(rom_name)
    local base = (rom_name or "rom"):match("([^/\\]+)$") or "rom"
    base = base:gsub("%.[nN][eE][sS]$", "")
    base = base:gsub('[<>:"/\\|%?%*]', "_")
    if base == "" then base = "rom" end
    return base
end

function Saves.new()
    love.filesystem.createDirectory(SAVE_DIR)
    return setmetatable({
        slot = 1,
    }, Saves)
end

function Saves:nextSlot()
    self.slot = (self.slot % MAX_SLOTS) + 1
    return self.slot
end

function Saves:getBatteryPath(nes)
    return SAVE_DIR .. "/" .. romSlug(nes.rom_name) .. ".sav"
end

function Saves:getStatePath(nes, slot)
    slot = slot or self.slot
    return string.format("%s/%s.s%d.state", SAVE_DIR, romSlug(nes.rom_name), slot)
end

-- === Батарейная память (.sav) ===

function Saves:loadBattery(nes)
    if not nes or not nes:isLoaded() then return false end
    local cart = nes.cart
    if not cart or not cart.has_battery or cart.prg_ram_size <= 0 then
        return false
    end

    local path = self:getBatteryPath(nes)
    if not love.filesystem.getInfo(path) then return false end

    local data = love.filesystem.read(path)
    if not data or #data == 0 then return false end

    local n = math.min(#data, cart.prg_ram_size)
    ffi.copy(cart.prg_ram, data, n)
    return true
end

function Saves:saveBattery(nes)
    if not nes or not nes:isLoaded() then return false end
    local cart = nes.cart
    if not cart or not cart.has_battery or cart.prg_ram_size <= 0 then
        return false
    end

    love.filesystem.createDirectory(SAVE_DIR)
    local raw = ffi.string(cart.prg_ram, cart.prg_ram_size)
    local ok = love.filesystem.write(self:getBatteryPath(nes), raw)
    return ok and true or false
end

-- === Быстрые сохранения (Save States) ===

function Saves:saveState(nes, slot)
    if not nes or not nes:isLoaded() then
        return false, "NO ROM"
    end
    slot = slot or self.slot

    local cart = nes.cart
    local bus  = nes.bus
    local cpu  = nes.cpu
    local ppu  = nes.ppu
    local apu  = nes.apu

    local state = {
        magic       = MAGIC,
        version     = VERSION,
        mapper_id   = cart.mapper_id,
        prg_size    = cart.prg_size,
        chr_size    = cart.chr_size,
        is_chr_ram  = cart.is_chr_ram,
        prg_ram_sz  = cart.prg_ram_size,

        is_pal      = nes.is_pal,
        ppu_pal_rem = nes.ppu_pal_rem,

        ram         = ffi.string(bus.ram, 2048),
        bus = {
            dma_cycles        = bus.dma_cycles,
            open_bus          = bus.open_bus,
            controller_strobe = bus.controller_strobe,
            shift1            = bus.controller_shift[1],
            shift2            = bus.controller_shift[2],
        },

        prg_ram     = (cart.prg_ram_size > 0) and ffi.string(cart.prg_ram, cart.prg_ram_size) or "",
        chr_ram     = cart.is_chr_ram and ffi.string(cart.chr, cart.chr_size) or "",
        mapper      = bus.mapper.saveState and bus.mapper:saveState() or {},

        cpu = {
            a            = cpu.a,
            x            = cpu.x,
            y            = cpu.y,
            sp           = cpu.sp,
            pc           = cpu.pc,
            status       = cpu.status,
            cycles       = cpu.cycles,
            total_cycles = cpu.total_cycles,
            nmi_pending  = cpu.nmi_pending,
            irq_pending  = cpu.irq_pending,
            dma_aligned  = cpu.dma_aligned,
        },

        ppu_vram    = ffi.string(ppu.vram, 4096),
        ppu_palette = ffi.string(ppu.palette, 32),
        ppu_oam     = ffi.string(ppu.oam, 256),
        ppu = {
            ctrl            = ppu.ctrl,
            mask            = ppu.mask,
            status          = ppu.status,
            oam_addr        = ppu.oam_addr,
            data_buffer     = ppu.data_buffer,
            open_bus        = ppu.open_bus,
            v               = ppu.v,
            t               = ppu.t,
            x               = ppu.x,
            w               = ppu.w,
            scanline        = ppu.scanline,
            dot             = ppu.dot,
            odd_frame       = ppu.odd_frame,
            frame_complete  = ppu.frame_complete,
            sprite0_hit_dot = ppu.sprite0_hit_dot or -1,
        },

        apu = {
            pulse1         = copyShallow(apu.pulse1),
            pulse2         = copyShallow(apu.pulse2),
            triangle       = copyShallow(apu.triangle),
            noise          = copyShallow(apu.noise),
            dmc            = copyShallow(apu.dmc),
            five_step      = apu.five_step,
            irq_inhibit    = apu.irq_inhibit,
            frame_irq      = apu.frame_irq,
            dmc_irq        = apu.dmc_irq,
            frame_seq      = apu.frame_seq,
            frame_step     = apu.frame_step,
            next_frame_seq = apu.next_frame_seq,
            cpu_cycle      = apu.cpu_cycle,
            cycle_accum    = apu.cycle_accum,
        },
    }

    local chunks = {}
    writeVal(chunks, state)
    local raw = table.concat(chunks)

    local ok_c, compressed = pcall(love.data.compress, "string", "zlib", raw)
    local payload = ok_c and ("Z" .. compressed) or ("R" .. raw)

    love.filesystem.createDirectory(SAVE_DIR)
    local ok, err = love.filesystem.write(self:getStatePath(nes, slot), payload)
    if not ok then
        return false, "WRITE ERR: " .. tostring(err)
    end
    return true
end

function Saves:loadState(nes, slot)
    if not nes or not nes:isLoaded() then
        return false, "NO ROM"
    end
    slot = slot or self.slot

    local path = self:getStatePath(nes, slot)
    if not love.filesystem.getInfo(path) then
        return false, "EMPTY"
    end

    local payload = love.filesystem.read(path)
    if not payload or #payload < 2 then
        return false, "BAD FILE"
    end

    local mode = payload:sub(1, 1)
    local body = payload:sub(2)
    local raw
    if mode == "Z" then
        local ok_d, dec = pcall(love.data.decompress, "string", "zlib", body)
        if not ok_d then return false, "CORRUPT" end
        raw = dec
    elseif mode == "R" then
        raw = body
    else
        return false, "BAD FMT"
    end

    local state, _, err = readVal(raw, 1)
    if err or type(state) ~= "table" or state.magic ~= MAGIC or state.version ~= VERSION then
        return false, "INVALID"
    end

    local cart = nes.cart
    if state.mapper_id ~= cart.mapper_id or state.prg_size ~= cart.prg_size or state.chr_size ~= cart.chr_size then
        return false, "WRONG ROM"
    end

    local bus = nes.bus
    local cpu = nes.cpu
    local ppu = nes.ppu
    local apu = nes.apu

    -- Регион
    nes:setRegion(state.is_pal and "PAL" or "NTSC")
    nes.ppu_pal_rem = state.ppu_pal_rem or 0

    -- Шина и RAM
    if #state.ram == 2048 then
        ffi.copy(bus.ram, state.ram, 2048)
    end
    bus.dma_cycles          = state.bus.dma_cycles or 0
    bus.open_bus            = state.bus.open_bus or 0
    bus.controller_strobe   = state.bus.controller_strobe and true or false
    bus.controller_shift[1] = state.bus.shift1 or 0
    bus.controller_shift[2] = state.bus.shift2 or 0

    -- Картридж (PRG-RAM + CHR-RAM) и Маппер
    if cart.prg_ram_size > 0 and #state.prg_ram == cart.prg_ram_size then
        ffi.copy(cart.prg_ram, state.prg_ram, cart.prg_ram_size)
    end
    if cart.is_chr_ram and #state.chr_ram == cart.chr_size then
        ffi.copy(cart.chr, state.chr_ram, cart.chr_size)
    end
    if bus.mapper.loadState and state.mapper then
        bus.mapper:loadState(state.mapper)
    end

    -- CPU
    applyShallow(cpu, state.cpu)

    -- PPU
    if #state.ppu_vram == 4096 then ffi.copy(ppu.vram, state.ppu_vram, 4096) end
    if #state.ppu_palette == 32 then ffi.copy(ppu.palette, state.ppu_palette, 32) end
    if #state.ppu_oam == 256 then ffi.copy(ppu.oam, state.ppu_oam, 256) end
    applyShallow(ppu, state.ppu)
    ppu.sprite0_hit_dot = (state.ppu.sprite0_hit_dot and state.ppu.sprite0_hit_dot >= 0) and state.ppu.sprite0_hit_dot or nil
    ppu.pal_dirty = true
    ppu.last_mirroring = nil

    -- APU
    apu.source:stop()
    applyShallow(apu.pulse1, state.apu.pulse1)
    applyShallow(apu.pulse2, state.apu.pulse2)
    applyShallow(apu.triangle, state.apu.triangle)
    applyShallow(apu.noise, state.apu.noise)
    applyShallow(apu.dmc, state.apu.dmc)
    apu.five_step      = state.apu.five_step and true or false
    apu.irq_inhibit    = state.apu.irq_inhibit and true or false
    apu.frame_irq      = state.apu.frame_irq and true or false
    apu.dmc_irq        = state.apu.dmc_irq and true or false
    apu.frame_seq      = state.apu.frame_seq or 0
    apu.frame_step     = state.apu.frame_step or 0
    apu.next_frame_seq = state.apu.next_frame_seq or 7457
    apu.cpu_cycle      = state.apu.cpu_cycle or 0
    apu.cycle_accum    = state.apu.cycle_accum or 0
    apu.sample_pos     = 0
    apu.prev_in        = 0
    apu.prev_hp        = 0
    apu.prev_lp        = 0
    apu:setTargetFPS(nes.target_fps)

    return true
end

return Saves