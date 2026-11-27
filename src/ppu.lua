local bit = require("bit")
local ffi = require("ffi")

local band, bor, bxor, bnot, lshift, rshift =
    bit.band, bit.bor, bit.bxor, bit.bnot, bit.lshift, bit.rshift

local PPU = {}
PPU.__index = PPU

local NES_RGB = {
    [0]  = {84,84,84},    [1]  = {0,30,116},    [2]  = {8,16,144},    [3]  = {48,0,136},
    [4]  = {68,0,100},    [5]  = {92,0,48},     [6]  = {84,4,0},      [7]  = {60,24,0},
    [8]  = {32,42,0},     [9]  = {8,58,0},      [10] = {0,64,0},      [11] = {0,60,0},
    [12] = {0,50,60},     [13] = {0,0,0},       [14] = {0,0,0},       [15] = {0,0,0},

    [16] = {152,150,152}, [17] = {8,76,196},    [18] = {48,50,236},   [19] = {92,30,228},
    [20] = {136,20,176},  [21] = {160,20,100},  [22] = {152,34,32},   [23] = {120,60,0},
    [24] = {84,90,0},     [25] = {40,114,0},    [26] = {8,124,0},     [27] = {0,118,40},
    [28] = {0,102,120},   [29] = {0,0,0},       [30] = {0,0,0},       [31] = {0,0,0},

    [32] = {236,238,236}, [33] = {76,154,236},  [34] = {120,124,236}, [35] = {176,98,236},
    [36] = {228,84,236},  [37] = {236,88,180},  [38] = {236,106,100}, [39] = {212,136,32},
    [40] = {160,170,0},   [41] = {116,196,0},   [42] = {76,208,32},   [43] = {56,204,108},
    [44] = {56,180,204},  [45] = {60,60,60},    [46] = {0,0,0},       [47] = {0,0,0},

    [48] = {236,238,236}, [49] = {168,204,236}, [50] = {188,188,236}, [51] = {212,178,236},
    [52] = {236,174,236}, [53] = {236,174,212}, [54] = {236,180,176}, [55] = {228,196,144},
    [56] = {204,210,120}, [57] = {180,222,120}, [58] = {168,226,144}, [59] = {152,226,180},
    [60] = {160,214,228}, [61] = {160,162,160}, [62] = {0,0,0},       [63] = {0,0,0},
}

local is_le = ffi.abi("le")
local PALETTE32 = ffi.new("uint32_t[64]")
for i = 0, 63 do
    local c = NES_RGB[i]
    if is_le then
        PALETTE32[i] = 255 * 16777216 + c[3] * 65536 + c[2] * 256 + c[1]
    else
        PALETTE32[i] = c[1] * 16777216 + c[2] * 65536 + c[3] * 256 + 255
    end
end
local BLACK32 = PALETTE32[15]

local MIRROR_TABLES = {
    horizontal  = { [0]=0x000, 0x000, 0x400, 0x400 },
    vertical    = { [0]=0x000, 0x400, 0x000, 0x400 },
    single_low  = { [0]=0x000, 0x000, 0x000, 0x000 },
    single_high = { [0]=0x400, 0x400, 0x400, 0x400 },
    four_screen = { [0]=0x000, 0x400, 0x800, 0xC00 },
}

function PPU.new(bus)
    local image_data = love.image.newImageData(256, 240)
    local image = love.graphics.newImage(image_data)
    image:setFilter("nearest", "nearest")

    local self = setmetatable({
        bus = bus,

        vram     = ffi.new("uint8_t[4096]"),
        palette  = ffi.new("uint8_t[32]"),
        pal32    = ffi.new("uint32_t[32]"),
        oam      = ffi.new("uint8_t[256]"),

        bg_pix   = ffi.new("uint8_t[256]"),
        spr_pix  = ffi.new("uint8_t[256]"),
        scan_spr = ffi.new("int8_t[8]"),

        image_data = image_data,
        image      = image,
        pixels     = ffi.cast("uint32_t*", image_data:getFFIPointer()),

        ctrl        = 0,
        mask        = 0,
        status      = 0,
        oam_addr    = 0,
        data_buffer = 0,
        open_bus    = 0,

        v = 0,
        t = 0,
        x = 0,
        w = 0,

        pal_dirty      = true,
        last_mirroring = nil,
        nt_base        = MIRROR_TABLES.horizontal,

        is_pal     = false,
        pre_sl     = 261,
        vblank_end = 260,

        scanline        = 0,
        dot             = 0,
        odd_frame       = false,
        frame_complete  = false,
        sprite0_hit_dot = nil,
    }, PPU)

    if bus then
        bus.ppu = self
    end

    self:reset()
    return self
end

function PPU:setPAL(enabled)
    self.is_pal = enabled and true or false
    self.pre_sl = self.is_pal and 311 or 261
    self.vblank_end = self.is_pal and 310 or 260
end

function PPU:reset()
    ffi.fill(self.vram, 4096, 0)
    ffi.fill(self.palette, 32, 0)
    ffi.fill(self.oam, 256, 0)

    for i = 0, 256 * 240 - 1 do
        self.pixels[i] = BLACK32
    end

    self.ctrl = 0
    self.mask = 0
    self.status = 0
    self.oam_addr = 0
    self.data_buffer = 0
    self.open_bus = 0

    self.v = 0
    self.t = 0
    self.x = 0
    self.w = 0

    self.pal_dirty = true
    self.last_mirroring = nil
    self.scanline = 0
    self.dot = 0
    self.odd_frame = false
    self.frame_complete = false
    self.sprite0_hit_dot = nil
end

function PPU:writeOAM(idx, val)
    self.oam[band(idx, 0xFF)] = band(val, 0xFF)
end

function PPU:updateTexture()
    self.image:replacePixels(self.image_data)
end

function PPU:updateMirrorTable()
    local m = self.bus.mapper.mirroring
    if m ~= self.last_mirroring then
        self.last_mirroring = m
        self.nt_base = MIRROR_TABLES[m] or MIRROR_TABLES.four_screen
    end
end

function PPU:rebuildPalette32()
    self.pal_dirty = false
    local mask = self.mask
    local gray_mask = (band(mask, 0x01) ~= 0) and 0x30 or 0x3F
    local emp = band(mask, 0xE0)
    local pal = self.palette
    local pal32 = self.pal32

    if emp == 0 then
        local univ = PALETTE32[band(pal[0], gray_mask)]
        pal32[0] = univ
        for i = 1, 31 do
            if band(i, 0x03) == 0 then
                pal32[i] = univ
            else
                pal32[i] = PALETTE32[band(pal[i], gray_mask)]
            end
        end
    else
        local r_mul = (band(emp, 0xC0) ~= 0 and band(emp, 0x20) == 0) and 0.80 or 1.0
        local g_mul = (band(emp, 0xA0) ~= 0 and band(emp, 0x40) == 0) and 0.80 or 1.0
        local b_mul = (band(emp, 0x60) ~= 0 and band(emp, 0x80) == 0) and 0.80 or 1.0
        if emp == 0xE0 then
            r_mul, g_mul, b_mul = 0.75, 0.75, 0.75
        end

        for i = 0, 31 do
            local idx = (band(i, 0x03) == 0) and band(pal[0], gray_mask) or band(pal[i], gray_mask)
            local rgb = NES_RGB[idx]
            local r = math.floor(rgb[1] * r_mul)
            local g = math.floor(rgb[2] * g_mul)
            local b = math.floor(rgb[3] * b_mul)
            if is_le then
                pal32[i] = 255 * 16777216 + b * 65536 + g * 256 + r
            else
                pal32[i] = r * 16777216 + g * 65536 + b * 256 + 255
            end
        end
    end
end

function PPU:mirrorNametable(addr)
    self:updateMirrorTable()
    local nt = band(rshift(addr, 10), 0x03)
    return self.nt_base[nt] + band(addr, 0x03FF)
end

function PPU:ppuRead(addr)
    addr = band(addr, 0x3FFF)
    if addr < 0x2000 then
        return self.bus.mapper:ppuRead(addr)
    elseif addr < 0x3F00 then
        return self.vram[self:mirrorNametable(addr)]
    else
        local p = band(addr, 0x1F)
        if band(p, 0x13) == 0x10 then
            p = band(p, 0x0F)
        end
        local val = self.palette[p]
        if band(self.mask, 0x01) ~= 0 then
            val = band(val, 0x30)
        end
        return val
    end
end

function PPU:ppuWrite(addr, val)
    addr = band(addr, 0x3FFF)
    val = band(val, 0xFF)
    if addr < 0x2000 then
        self.bus.mapper:ppuWrite(addr, val)
    elseif addr < 0x3F00 then
        self.vram[self:mirrorNametable(addr)] = val
    else
        local p = band(addr, 0x1F)
        if band(p, 0x13) == 0x10 then
            p = band(p, 0x0F)
        end
        self.palette[p] = band(val, 0x3F)
        self.pal_dirty = true
    end
end

function PPU:cpuRead(reg)
    if reg == 2 then
        local res = bor(band(self.status, 0xE0), band(self.open_bus, 0x1F))
        self.status = band(self.status, bnot(0x80))
        self.w = 0
        self.open_bus = res
        return res
    elseif reg == 4 then
        local res = self.oam[self.oam_addr]
        self.open_bus = res
        return res
    elseif reg == 7 then
        local addr = band(self.v, 0x3FFF)
        local res
        if addr >= 0x3F00 then
            res = self:ppuRead(addr)
            self.data_buffer = self:ppuRead(band(addr, 0x2FFF))
        else
            res = self.data_buffer
            self.data_buffer = self:ppuRead(addr)
        end
        local inc = (band(self.ctrl, 0x04) ~= 0) and 32 or 1
        self.v = band(self.v + inc, 0x7FFF)
        self.open_bus = res
        return res
    end
    return self.open_bus
end

function PPU:cpuWrite(reg, val)
    val = band(val, 0xFF)
    self.open_bus = val

    if reg == 0 then
        local prev_nmi = (band(self.ctrl, 0x80) ~= 0)
        self.ctrl = val
        self.t = bor(band(self.t, 0xF3FF), lshift(band(val, 0x03), 10))
        local now_nmi = (band(val, 0x80) ~= 0)
        if not prev_nmi and now_nmi and band(self.status, 0x80) ~= 0 then
            if self.bus.cpu then
                self.bus.cpu.nmi_pending = true
            end
        end
    elseif reg == 1 then
        if band(bxor(self.mask, val), 0xE1) ~= 0 then
            self.pal_dirty = true
        end
        self.mask = val
    elseif reg == 3 then
        self.oam_addr = val
    elseif reg == 4 then
        self.oam[self.oam_addr] = val
        self.oam_addr = band(self.oam_addr + 1, 0xFF)
    elseif reg == 5 then
        if self.w == 0 then
            self.t = bor(band(self.t, bnot(0x001F)), rshift(val, 3))
            self.x = band(val, 0x07)
            self.w = 1
        else
            local fine_y = band(val, 0x07)
            local coarse_y = rshift(val, 3)
            self.t = bor(band(self.t, bnot(0x73E0)), lshift(fine_y, 12), lshift(coarse_y, 5))
            self.w = 0
        end
    elseif reg == 6 then
        if self.w == 0 then
            self.t = bor(band(self.t, 0x00FF), lshift(band(val, 0x3F), 8))
            self.w = 1
        else
            self.t = bor(band(self.t, 0xFF00), val)
            self.v = self.t
            self.w = 0
        end
    elseif reg == 7 then
        self:ppuWrite(self.v, val)
        local inc = (band(self.ctrl, 0x04) ~= 0) and 32 or 1
        self.v = band(self.v + inc, 0x7FFF)
    end
end

function PPU:incrementY()
    local v = self.v
    if band(v, 0x7000) ~= 0x7000 then
        v = v + 0x1000
    else
        v = band(v, bnot(0x7000))
        local y = band(rshift(v, 5), 0x001F)
        if y == 29 then
            y = 0
            v = bxor(v, 0x0800)
        elseif y == 31 then
            y = 0
        else
            y = y + 1
        end
        v = bor(band(v, bnot(0x03E0)), lshift(y, 5))
    end
    self.v = v
end

function PPU:copyX()
    self.v = bor(band(self.v, bnot(0x041F)), band(self.t, 0x041F))
end

function PPU:copyY()
    self.v = bor(band(self.v, bnot(0x7BE0)), band(self.t, 0x7BE0))
end

-- === Быстрый 1-проходный рендер строки + точечный рендер спрайтов ===

function PPU:renderScanline(sy)
    if self.pal_dirty then
        self:rebuildPalette32()
    end

    local mask = self.mask
    local show_bg      = (band(mask, 0x08) ~= 0)
    local show_sprites = (band(mask, 0x10) ~= 0)
    local row_offset   = sy * 256
    local pixels       = self.pixels
    local pal32        = self.pal32
    local univ32       = pal32[0]

    -- Быстрый выход при отключённом рендере
    if not show_bg and not show_sprites then
        local off_addr = band(self.v, 0x3FFF)
        local col32
        if off_addr >= 0x3F00 then
            local gray_mask = (band(mask, 0x01) ~= 0) and 0x30 or 0x3F
            col32 = PALETTE32[band(self:ppuRead(off_addr), gray_mask)]
        else
            col32 = univ32
        end
        for px = 0, 255 do
            pixels[row_offset + px] = col32
        end
        return
    end

    local show_bg_left  = (band(mask, 0x02) ~= 0)
    local show_spr_left = (band(mask, 0x04) ~= 0)
    local mapper        = self.bus.mapper

    -- Предварительный поиск видимых спрайтов на строке (макс. 8)
    local spr_count = 0
    local spr_height = (band(self.ctrl, 0x20) ~= 0) and 16 or 8
    if show_sprites then
        local oam = self.oam
        local scan_spr = self.scan_spr
        for i = 0, 63 do
            local row = sy - (oam[i * 4] + 1)
            if row >= 0 and row < spr_height then
                if spr_count < 8 then
                    scan_spr[spr_count] = i
                    spr_count = spr_count + 1
                else
                    self.status = bor(self.status, 0x20)
                    break
                end
            end
        end
    end

    local has_sprites = (spr_count > 0)
    local bg_pix = self.bg_pix

    -- 1. Рендер фона сразу в pixels[] (и в bg_pix[] только если на строке есть спрайты)
    if show_bg then
        self:updateMirrorTable()
        local nt_base = self.nt_base
        local vram    = self.vram
        local lv      = self.v

        local cx       = band(lv, 0x001F)
        local cy       = band(rshift(lv, 5), 0x001F)
        local nt       = band(rshift(lv, 10), 0x0003)
        local fy       = band(rshift(lv, 12), 0x0007)
        local cy_row   = lshift(cy, 5)
        local attr_row = 0x3C0 + lshift(rshift(cy, 2), 3)
        local shift_y  = lshift(band(cy, 2), 1)
        local nt_off   = nt_base[nt]
        local pat_base = ((band(self.ctrl, 0x10) ~= 0) and 0x1000 or 0x0000) + fy

        local px = 0
        local start_col = self.x

        while px < 256 do
            local tile_id  = vram[nt_off + cy_row + cx]
            local pat_addr = pat_base + lshift(tile_id, 4)
            local plane_lo = mapper:ppuRead(pat_addr)
            local plane_hi = mapper:ppuRead(pat_addr + 8)

            local cols = 8 - start_col
            if px + cols > 256 then
                cols = 256 - px
            end

            if plane_lo == 0 and plane_hi == 0 then
                -- Пустой тайл: заливаем цветом фона без сдвигов и чтения атрибутов
                if has_sprites then
                    for k = 0, cols - 1 do
                        pixels[row_offset + px + k] = univ32
                        bg_pix[px + k] = 0
                    end
                else
                    for k = 0, cols - 1 do
                        pixels[row_offset + px + k] = univ32
                    end
                end
            else
                local attr_byte = vram[nt_off + attr_row + rshift(cx, 2)]
                local pal_base  = lshift(band(rshift(attr_byte, shift_y + band(cx, 2)), 3), 2)
                local bit_pos   = 7 - start_col

                if has_sprites then
                    for k = 0, cols - 1 do
                        local x = px + k
                        if x >= 8 or show_bg_left then
                            local c = bor(
                                band(rshift(plane_lo, bit_pos), 1),
                                lshift(band(rshift(plane_hi, bit_pos), 1), 1)
                            )
                            bg_pix[x] = c
                            pixels[row_offset + x] = (c == 0) and univ32 or pal32[pal_base + c]
                        else
                            bg_pix[x] = 0
                            pixels[row_offset + x] = univ32
                        end
                        bit_pos = bit_pos - 1
                    end
                else
                    for k = 0, cols - 1 do
                        local x = px + k
                        if x >= 8 or show_bg_left then
                            local c = bor(
                                band(rshift(plane_lo, bit_pos), 1),
                                lshift(band(rshift(plane_hi, bit_pos), 1), 1)
                            )
                            pixels[row_offset + x] = (c == 0) and univ32 or pal32[pal_base + c]
                        else
                            pixels[row_offset + x] = univ32
                        end
                        bit_pos = bit_pos - 1
                    end
                end
            end

            px = px + cols
            start_col = 0
            cx = cx + 1
            if cx == 32 then
                cx = 0
                nt = bxor(nt, 1)
                nt_off = nt_base[nt]
            end
        end
    else
        for px = 0, 255 do
            pixels[row_offset + px] = univ32
        end
        if has_sprites then
            ffi.fill(bg_pix, 256, 0)
        end
    end

    -- 2. Точечный рендер спрайтов (только если на строке реально есть спрайты)
    if has_sprites then
        local oam       = self.oam
        local spr_pix   = self.spr_pix
        local scan_spr  = self.scan_spr
        local spr_table = (band(self.ctrl, 0x08) ~= 0) and 0x1000 or 0x0000
        local check_s0  = show_bg and (not self.sprite0_hit_dot) and (band(self.status, 0x40) == 0)

        ffi.fill(spr_pix, 256, 0)

        for n = 0, spr_count - 1 do
            local i     = scan_spr[n]
            local base  = i * 4
            local row   = sy - (oam[base] + 1)
            local tile  = oam[base + 1]
            local attr  = oam[base + 2]
            local spr_x = oam[base + 3]

            local pal_base = 16 + lshift(band(attr, 0x03), 2)
            local behind   = (band(attr, 0x20) ~= 0)
            local flip_h   = (band(attr, 0x40) ~= 0)
            local flip_v   = (band(attr, 0x80) ~= 0)

            local r = flip_v and (spr_height - 1 - row) or row
            local pat_addr
            if spr_height == 8 then
                pat_addr = spr_table + lshift(tile, 4) + r
            else
                local tbl = (band(tile, 0x01) ~= 0) and 0x1000 or 0x0000
                local t_idx = band(tile, 0xFE)
                if r >= 8 then
                    t_idx = t_idx + 1
                    r = r - 8
                end
                pat_addr = tbl + lshift(t_idx, 4) + r
            end

            local lo = mapper:ppuRead(pat_addr)
            local hi = mapper:ppuRead(pat_addr + 8)

            if lo ~= 0 or hi ~= 0 then
                local max_col = (spr_x + 7 < 256) and 7 or (255 - spr_x)
                for col = 0, max_col do
                    local sx = spr_x + col
                    if sx >= 8 or show_spr_left then
                        local bit_idx = flip_h and col or (7 - col)
                        local c = bor(
                            band(rshift(lo, bit_idx), 1),
                            lshift(band(rshift(hi, bit_idx), 1), 1)
                        )
                        if c ~= 0 then
                            if check_s0 and i == 0 and sx < 255 and (sx >= 8 or show_bg_left) and bg_pix[sx] ~= 0 then
                                self.sprite0_hit_dot = sx + 1
                                check_s0 = false
                            end

                            if spr_pix[sx] == 0 then
                                spr_pix[sx] = 1
                                if not behind or bg_pix[sx] == 0 then
                                    pixels[row_offset + sx] = pal32[pal_base + c]
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end

function PPU:clock()
    local sl = self.scanline
    local d = self.dot

    if sl < 240 then
        if d == 1 then
            self:renderScanline(sl)
        end
        if self.sprite0_hit_dot and d == self.sprite0_hit_dot then
            self.status = bor(self.status, 0x40)
            self.sprite0_hit_dot = nil
        end
        if d == 256 and band(self.mask, 0x18) ~= 0 then
            self:incrementY()
        elseif d == 257 and band(self.mask, 0x18) ~= 0 then
            self:copyX()
        elseif d == 260 and band(self.mask, 0x18) ~= 0 then
            if self.bus.mapper.onScanline then
                self.bus.mapper:onScanline()
            end
        end

    elseif sl == 241 and d == 1 then
        self.status = bor(self.status, 0x80)
        self.frame_complete = true
        if band(self.ctrl, 0x80) ~= 0 and self.bus.cpu then
            self.bus.cpu.nmi_pending = true
        end

    elseif sl == self.pre_sl then
        if d == 1 then
            self.status = band(self.status, bnot(0xE0))
            self.sprite0_hit_dot = nil
        elseif d == 257 and band(self.mask, 0x18) ~= 0 then
            self:copyX()
        elseif d == 260 and band(self.mask, 0x18) ~= 0 then
            if self.bus.mapper.onScanline then
                self.bus.mapper:onScanline()
            end
        elseif d == 280 and band(self.mask, 0x18) ~= 0 then
            self:copyY()
        end
    end

    d = d + 1
    if d > 340 then
        d = 0
        sl = sl + 1
        if sl > self.pre_sl then
            sl = 0
            self.odd_frame = not self.odd_frame
            if not self.is_pal and self.odd_frame and band(self.mask, 0x18) ~= 0 then
                d = 1
            end
        end
    end

    self.dot = d
    self.scanline = sl
end

function PPU:clock3()
    local sl = self.scanline
    local d = self.dot

    if sl < 240 then
        if d >= 2 and d <= 252 and (not self.sprite0_hit_dot or d + 2 < self.sprite0_hit_dot) then
            self.dot = d + 3
            return
        end
    elseif sl == 240 or (sl >= 242 and sl <= self.vblank_end) then
        if d <= 337 then
            self.dot = d + 3
            return
        end
    elseif sl == 241 then
        if d >= 2 and d <= 337 then
            self.dot = d + 3
            return
        end
    elseif sl == self.pre_sl then
        if d >= 2 and d <= 253 then
            self.dot = d + 3
            return
        end
    end

    self:clock()
    self:clock()
    self:clock()
end

function PPU:step(dots)
    while dots > 0 do
        local sl = self.scanline
        local d = self.dot

        if sl < 240 then
            if d >= 2 and d < 256 then
                local limit = self.sprite0_hit_dot and math.min(256, self.sprite0_hit_dot) or 256
                local skip = limit - d
                if skip >= dots then
                    self.dot = d + dots
                    return
                elseif skip > 0 then
                    self.dot = limit
                    dots = dots - skip
                end
            end
        elseif sl == self.pre_sl and d >= 2 and d < 257 then
            local skip = 257 - d
            if skip >= dots then
                self.dot = d + dots
                return
            elseif skip > 0 then
                self.dot = 257
                dots = dots - skip
            end
        end

        self:clock()
        dots = dots - 1
    end
end

return PPU