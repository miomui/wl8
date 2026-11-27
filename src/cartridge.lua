local bit = require("bit")
local ffi = require("ffi")

local band, bor, rshift, lshift = bit.band, bit.bor, bit.rshift, bit.lshift

local Cartridge = {}
Cartridge.__index = Cartridge

--- Загружает ROM из сырой строки байтов (.nes)
function Cartridge.fromBytes(data)
    if type(data) ~= "string" or #data < 16 then
        return nil, "Файл слишком маленький или повреждён (меньше 16 байт)"
    end

    -- 1. Проверка сигнатуры "NES\x1A"
    local b1, b2, b3, b4 = data:byte(1, 4)
    if b1 ~= 0x4E or b2 ~= 0x45 or b3 ~= 0x53 or b4 ~= 0x1A then
        return nil, "Неверная сигнатура файла (ожидалось NES\\x1A)"
    end

    -- 2. Чтение заголовка (байты 5..16 в 1-индексации Lua)
    local prg_lsb = data:byte(5)
    local chr_lsb = data:byte(6)
    local flags6  = data:byte(7)
    local flags7  = data:byte(8)
    local flags8  = data:byte(9)
    local flags9  = data:byte(10)
    local flags10 = data:byte(11)
    local _, b13, b14, b15, b16 = data:byte(12, 16)

    -- Определение формата: NES 2.0 или iNES 1.0
    local is_nes2 = (band(flags7, 0x0C) == 0x08)

    -- В старых дампах байты 7..15 иногда содержат мусор (например "DiskDude!")
    local dirty_header = (not is_nes2) and (b13 ~= 0 or b14 ~= 0 or b15 ~= 0 or b16 ~= 0)

    -- 3. Номер маппера
    local mapper_id
    local submapper_id = 0
    if is_nes2 then
        mapper_id = bor(
            rshift(flags6, 4),
            band(flags7, 0xF0),
            lshift(band(flags8, 0x0F), 8)
        )
        submapper_id = rshift(flags8, 4)
    elseif dirty_header then
        mapper_id = rshift(flags6, 4)
    else
        mapper_id = bor(rshift(flags6, 4), band(flags7, 0xF0))
    end

    -- 4. Флаги картриджа
    local has_battery = (band(flags6, 0x02) ~= 0)
    local has_trainer = (band(flags6, 0x04) ~= 0)

    local mirroring
    if band(flags6, 0x08) ~= 0 then
        mirroring = "four_screen"
    elseif band(flags6, 0x01) ~= 0 then
        mirroring = "vertical"
    else
        mirroring = "horizontal"
    end

    -- 5. Размеры PRG ROM и CHR ROM
    local prg_banks = prg_lsb
    local chr_banks = chr_lsb

    if is_nes2 then
        local prg_msb = band(flags9, 0x0F)
        local chr_msb = rshift(flags9, 4)

        if prg_msb == 0x0F or chr_msb == 0x0F then
            return nil, "NES 2.0 exponent-multiplier размер ROM пока не поддерживается"
        end

        prg_banks = bor(prg_banks, lshift(prg_msb, 8))
        chr_banks = bor(chr_banks, lshift(chr_msb, 8))
    end

    local prg_size = prg_banks * 16384 -- блоки по 16 КБ
    local is_chr_ram = (chr_banks == 0)
    local chr_size = is_chr_ram and 8192 or (chr_banks * 8192) -- блоки по 8 КБ (или 8 КБ RAM)

    -- 6. Размер PRG RAM
    local prg_ram_size = 8192 -- по умолчанию 8 КБ для совместимости
    if is_nes2 then
        local shift = band(flags10, 0x0F)
        local nv_shift = rshift(flags10, 4)
        local vol = (shift > 0) and lshift(64, shift) or 0
        local nvol = (nv_shift > 0) and lshift(64, nv_shift) or 0
        if vol + nvol > 0 then
            prg_ram_size = vol + nvol
        end
    elseif not dirty_header and flags8 > 0 then
        prg_ram_size = flags8 * 8192
    end

    -- 7. Чтение секций файла (смещение в 1-индексации)
    local offset = 17

    -- Trainer (512 байт, если есть)
    local trainer = nil
    if has_trainer then
        if #data < offset - 1 + 512 then
            return nil, "Файл обрезан в секции Trainer"
        end
        trainer = ffi.new("uint8_t[512]")
        for i = 0, 511 do
            trainer[i] = data:byte(offset + i)
        end
        offset = offset + 512
    end

    -- PRG ROM (код игры)
    if #data < offset - 1 + prg_size then
        return nil, string.format(
            "Файл обрезан в секции PRG ROM (ожидалось %d байт, доступно %d)",
            prg_size, #data - (offset - 1)
        )
    end
    local prg = ffi.new("uint8_t[?]", prg_size)
    for i = 0, prg_size - 1 do
        prg[i] = data:byte(offset + i)
    end
    offset = offset + prg_size

    -- CHR ROM / CHR RAM (графика: тайлы и спрайты)
    local chr = ffi.new("uint8_t[?]", chr_size)
    if not is_chr_ram then
        if #data < offset - 1 + chr_size then
            return nil, string.format(
                "Файл обрезан в секции CHR ROM (ожидалось %d байт, доступно %d)",
                chr_size, #data - (offset - 1)
            )
        end
        for i = 0, chr_size - 1 do
            chr[i] = data:byte(offset + i)
        end
    end

    local prg_ram = ffi.new("uint8_t[?]", prg_ram_size)

    local self = setmetatable({
        format       = is_nes2 and "NES 2.0" or (dirty_header and "iNES (dirty header)" or "iNES 1.0"),
        mapper_id    = mapper_id,
        submapper_id = submapper_id,
        mirroring    = mirroring,
        has_battery  = has_battery,
        has_trainer  = has_trainer,
        is_chr_ram   = is_chr_ram,

        prg_banks    = prg_banks,
        chr_banks    = chr_banks,
        prg_size     = prg_size,
        chr_size     = chr_size,
        prg_ram_size = prg_ram_size,

        -- 0-индексированные FFI-массивы uint8_t
        trainer      = trainer,
        prg          = prg,
        chr          = chr,
        prg_ram      = prg_ram,
    }, Cartridge)

    return self
end

--- Загружает ROM из файла в папке проекта/сохранений LÖVE
function Cartridge.load(path)
    local data, err = love.filesystem.read(path)
    if not data then
        return nil, "Не удалось прочитать файл: " .. tostring(err)
    end
    return Cartridge.fromBytes(data)
end

--- Загружает ROM из DroppedFile (love.filedropped)
function Cartridge.fromLoveFile(file)
    local ok, err = file:open("r")
    if not ok then
        return nil, "Не удалось открыть файл: " .. tostring(err)
    end
    local data, size_or_err = file:read()
    file:close()
    if not data then
        return nil, "Ошибка чтения файла: " .. tostring(size_or_err)
    end
    return Cartridge.fromBytes(data)
end

--- Удобная отладочная строка с информацией о ROM
function Cartridge:info()
    return string.format(
        "Format: %s\nMapper: %d (sub: %d)\nPRG ROM: %d KB (%d x 16KB)\nCHR: %d KB (%s)\nPRG RAM: %d KB\nMirroring: %s\nBattery: %s | Trainer: %s",
        self.format,
        self.mapper_id,
        self.submapper_id,
        self.prg_size / 1024,
        self.prg_banks,
        self.chr_size / 1024,
        self.is_chr_ram and "RAM" or (self.chr_banks .. " x 8KB ROM"),
        self.prg_ram_size / 1024,
        self.mirroring,
        tostring(self.has_battery),
        tostring(self.has_trainer)
    )
end

return Cartridge