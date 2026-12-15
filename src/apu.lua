local bit = require("bit")
local band, bor, bxor, lshift, rshift =
    bit.band, bit.bor, bit.bxor, bit.lshift, bit.rshift

local APU = {}
APU.__index = APU

local SAMPLE_RATE     = 44100
local BUFFER_SAMPLES  = 512 -- ~11.6 мс на буфер
local BUFFER_COUNT    = 8   -- запас ~93 мс от дропов при скачках dt
local TARGET_MIN_BUF  = 3   -- ~35 мс целевой минимум очереди
local TARGET_MID_BUF  = 4   -- ~46 мс целевая середина
local TARGET_MAX_BUF  = 5   -- ~58 мс целевой максимум
local CPU_FREQ_NTSC   = 1789773
local CPU_FREQ_PAL    = 1662607

local LENGTH_TABLE = {
    [0]  = 10,  [1]  = 254, [2]  = 20,  [3]  = 2,
    [4]  = 40,  [5]  = 4,   [6]  = 80,  [7]  = 6,
    [8]  = 160, [9]  = 8,   [10] = 60,  [11] = 10,
    [12] = 14,  [13] = 12,  [14] = 26,  [15] = 14,
    [16] = 12,  [17] = 16,  [18] = 24,  [19] = 18,
    [20] = 48,  [21] = 20,  [22] = 96,  [23] = 22,
    [24] = 192, [25] = 24,  [26] = 72,  [27] = 26,
    [28] = 16,  [29] = 28,  [30] = 32,  [31] = 30,
}

local DUTY_TABLE = {
    [0] = { [0]=0, 1, 0, 0, 0, 0, 0, 0 },
    [1] = { [0]=0, 1, 1, 0, 0, 0, 0, 0 },
    [2] = { [0]=0, 1, 1, 1, 1, 0, 0, 0 },
    [3] = { [0]=1, 0, 0, 1, 1, 1, 1, 1 },
}

local TRIANGLE_SEQ = {
    [0]=15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0,
         0,  1,  2,  3,  4,  5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
}

local NOISE_PERIOD = {
    [0]=4, 8, 16, 32, 64, 96, 128, 160, 202, 254, 380, 508, 762, 1016, 2034, 4068
}

local DMC_RATE = {
    [0]=428, 380, 340, 320, 286, 254, 226, 214, 190, 160, 142, 128, 106, 84, 72, 54
}

local function newPulse()
    return {
        enabled        = false,
        duty           = 0,
        length_halt    = false,
        constant_vol   = false,
        volume         = 0,

        env_start      = false,
        env_divider    = 0,
        env_decay      = 0,

        sweep_enable   = false,
        sweep_period   = 0,
        sweep_negate   = false,
        sweep_shift    = 0,
        sweep_reload   = false,
        sweep_divider  = 0,
        sweep_target   = 0,
        sweep_muted    = true,

        timer_period   = 0,
        timer          = 0,
        seq_pos        = 0,
        length_counter = 0,
    }
end

local function newTriangle()
    return {
        enabled            = false,
        control_flag       = false,
        linear_reload_val  = 0,
        linear_reload_flag = false,
        linear_counter     = 0,

        timer_period       = 0,
        timer              = 0,
        seq_pos            = 0,
        length_counter     = 0,
    }
end

local function newNoise()
    return {
        enabled        = false,
        length_halt    = false,
        constant_vol   = false,
        volume         = 0,

        env_start      = false,
        env_divider    = 0,
        env_decay      = 0,

        mode           = false,
        timer_period   = NOISE_PERIOD[0],
        timer          = 0,
        lfsr           = 1,
        length_counter = 0,
    }
end

local function newDMC()
    return {
        enabled             = false,
        irq_enable          = false,
        loop                = false,
        timer_period        = DMC_RATE[0],
        timer               = 0,

        output_level        = 0,
        sample_addr         = 0xC000,
        sample_len          = 1,
        current_addr        = 0xC000,
        bytes_remaining     = 0,

        sample_buffer       = 0,
        sample_buffer_empty = true,
        shift_reg           = 0,
        bits_remaining      = 8,
        silence             = true,
    }
end

local function updatePulseMute(ch, is_p1)
    local change = rshift(ch.timer_period, ch.sweep_shift)
    local target
    if ch.sweep_negate then
        target = ch.timer_period - change - (is_p1 and 1 or 0)
        if target < 0 then target = 0 end
    else
        target = ch.timer_period + change
    end
    ch.sweep_target = target
    ch.sweep_muted = (ch.timer_period < 8) or (not ch.sweep_negate and target > 0x7FF)
end

function APU.new(bus)
    local source = love.audio.newQueueableSource(SAMPLE_RATE, 16, 1, BUFFER_COUNT)
    local buffers = {}
    for i = 1, BUFFER_COUNT do
        buffers[i] = love.sound.newSoundData(BUFFER_SAMPLES, SAMPLE_RATE, 16, 1)
    end

    local base_cps = CPU_FREQ_NTSC / SAMPLE_RATE
    local self = setmetatable({
        bus     = bus,
        source  = source,
        buffers = buffers,
        buf_idx = 1,
        cur_buf = buffers[1],
        sample_pos = 0,

        pulse1   = newPulse(),
        pulse2   = newPulse(),
        triangle = newTriangle(),
        noise    = newNoise(),
        dmc      = newDMC(),

        five_step      = false,
        irq_inhibit    = false,
        frame_irq      = false,
        dmc_irq        = false,
        frame_seq      = 0,
        frame_step     = 0,
        next_frame_seq = 7457,
        cpu_cycle      = 0,

        base_cycles_per_sample = base_cps,
        cycles_per_sample      = base_cps,
        cycle_accum            = 0,
        started                = false,

        prev_in = 0,
        prev_hp = 0,
        prev_lp = 0,

        volume = 0.75,
        muted  = false,
    }, APU)

    if bus then
        bus.apu = self
    end

    return self
end

function APU:reset()
    self.source:stop()
    self.pulse1   = newPulse()
    self.pulse2   = newPulse()
    self.triangle = newTriangle()
    self.noise    = newNoise()
    self.dmc      = newDMC()

    self.five_step      = false
    self.irq_inhibit    = false
    self.frame_irq      = false
    self.dmc_irq        = false
    self.frame_seq      = 0
    self.frame_step     = 0
    self.next_frame_seq = 7457
    self.cpu_cycle      = 0

    self.buf_idx = 1
    self.cur_buf = self.buffers[1]
    self.cycles_per_sample = self.base_cycles_per_sample
    self.sample_pos  = 0
    self.cycle_accum = 0
    self.started     = false

    self.prev_in = 0
    self.prev_hp = 0
    self.prev_lp = 0
end

function APU:stop()
    self.source:stop()
    self.started = false
    self.sample_pos = 0
end

function APU:setMuted(muted)
    self.muted = muted
    if muted then
        self.source:stop()
        self.started = false
        self.sample_pos = 0
    end
end

function APU:setTargetFPS(fps)
    if fps == 50 then
        self.base_cycles_per_sample = CPU_FREQ_PAL / SAMPLE_RATE
    else
        self.base_cycles_per_sample = CPU_FREQ_NTSC / SAMPLE_RATE
    end
    self.cycles_per_sample = self.base_cycles_per_sample
end

-- === Огибающие, sweep и счётчики длительности ===

local function clockEnvelope(ch)
    if ch.env_start then
        ch.env_start = false
        ch.env_decay = 15
        ch.env_divider = ch.volume
    else
        if ch.env_divider == 0 then
            ch.env_divider = ch.volume
            if ch.env_decay > 0 then
                ch.env_decay = ch.env_decay - 1
            elseif ch.length_halt then
                ch.env_decay = 15
            end
        else
            ch.env_divider = ch.env_divider - 1
        end
    end
end

local function clockSweep(ch, is_p1)
    if ch.sweep_divider == 0 and ch.sweep_enable and ch.sweep_shift > 0 and not ch.sweep_muted then
        ch.timer_period = ch.sweep_target
        updatePulseMute(ch, is_p1)
    end
    if ch.sweep_divider == 0 or ch.sweep_reload then
        ch.sweep_divider = ch.sweep_period
        ch.sweep_reload = false
    else
        ch.sweep_divider = ch.sweep_divider - 1
    end
end

local function clockLinearCounter(tri)
    if tri.linear_reload_flag then
        tri.linear_counter = tri.linear_reload_val
    elseif tri.linear_counter > 0 then
        tri.linear_counter = tri.linear_counter - 1
    end
    if not tri.control_flag then
        tri.linear_reload_flag = false
    end
end

local function clockLength(ch, halt)
    if not halt and ch.length_counter > 0 then
        ch.length_counter = ch.length_counter - 1
    end
end

function APU:clockQuarter()
    clockEnvelope(self.pulse1)
    clockEnvelope(self.pulse2)
    clockEnvelope(self.noise)
    clockLinearCounter(self.triangle)
end

function APU:clockHalf()
    clockLength(self.pulse1, self.pulse1.length_halt)
    clockLength(self.pulse2, self.pulse2.length_halt)
    clockLength(self.triangle, self.triangle.control_flag)
    clockLength(self.noise, self.noise.length_halt)

    clockSweep(self.pulse1, true)
    clockSweep(self.pulse2, false)
end

-- === Регистры CPU ($4000-$4017) ===

function APU:cpuRead(addr)
    if addr == 0x4015 then
        local res = 0
        if self.pulse1.length_counter > 0 then res = bor(res, 0x01) end
        if self.pulse2.length_counter > 0 then res = bor(res, 0x02) end
        if self.triangle.length_counter > 0 then res = bor(res, 0x04) end
        if self.noise.length_counter > 0 then res = bor(res, 0x08) end
        if self.dmc.bytes_remaining > 0 then res = bor(res, 0x10) end
        if self.frame_irq then res = bor(res, 0x40) end
        if self.dmc_irq then res = bor(res, 0x80) end

        self.frame_irq = false
        return res
    end
    return 0
end

local function writePulse(ch, reg, val, is_p1)
    if reg == 0 then
        ch.duty         = rshift(val, 6)
        ch.length_halt  = (band(val, 0x20) ~= 0)
        ch.constant_vol = (band(val, 0x10) ~= 0)
        ch.volume       = band(val, 0x0F)
    elseif reg == 1 then
        ch.sweep_enable = (band(val, 0x80) ~= 0)
        ch.sweep_period = band(rshift(val, 4), 0x07)
        ch.sweep_negate = (band(val, 0x08) ~= 0)
        ch.sweep_shift  = band(val, 0x07)
        ch.sweep_reload = true
        updatePulseMute(ch, is_p1)
    elseif reg == 2 then
        ch.timer_period = bor(band(ch.timer_period, 0x0700), val)
        updatePulseMute(ch, is_p1)
    elseif reg == 3 then
        ch.timer_period = bor(band(ch.timer_period, 0x00FF), lshift(band(val, 0x07), 8))
        if ch.enabled then
            ch.length_counter = LENGTH_TABLE[rshift(val, 3)]
        end
        ch.seq_pos = 0
        ch.env_start = true
        ch.timer = (ch.timer_period + 1) * 2
        updatePulseMute(ch, is_p1)
    end
end

function APU:cpuWrite(addr, val)
    if addr >= 0x4000 and addr <= 0x4003 then
        writePulse(self.pulse1, addr - 0x4000, val, true)

    elseif addr >= 0x4004 and addr <= 0x4007 then
        writePulse(self.pulse2, addr - 0x4004, val, false)

    elseif addr == 0x4008 then
        self.triangle.control_flag      = (band(val, 0x80) ~= 0)
        self.triangle.linear_reload_val = band(val, 0x7F)

    elseif addr == 0x400A then
        self.triangle.timer_period = bor(band(self.triangle.timer_period, 0x0700), val)

    elseif addr == 0x400B then
        self.triangle.timer_period = bor(band(self.triangle.timer_period, 0x00FF), lshift(band(val, 0x07), 8))
        if self.triangle.enabled then
            self.triangle.length_counter = LENGTH_TABLE[rshift(val, 3)]
        end
        self.triangle.linear_reload_flag = true

    elseif addr == 0x400C then
        self.noise.length_halt  = (band(val, 0x20) ~= 0)
        self.noise.constant_vol = (band(val, 0x10) ~= 0)
        self.noise.volume       = band(val, 0x0F)

    elseif addr == 0x400E then
        self.noise.mode         = (band(val, 0x80) ~= 0)
        self.noise.timer_period = NOISE_PERIOD[band(val, 0x0F)]

    elseif addr == 0x400F then
        if self.noise.enabled then
            self.noise.length_counter = LENGTH_TABLE[rshift(val, 3)]
        end
        self.noise.env_start = true

    elseif addr == 0x4010 then
        self.dmc.irq_enable   = (band(val, 0x80) ~= 0)
        self.dmc.loop         = (band(val, 0x40) ~= 0)
        self.dmc.timer_period = DMC_RATE[band(val, 0x0F)]
        if not self.dmc.irq_enable then
            self.dmc_irq = false
        end

    elseif addr == 0x4011 then
        self.dmc.output_level = band(val, 0x7F)

    elseif addr == 0x4012 then
        self.dmc.sample_addr = 0xC000 + val * 64

    elseif addr == 0x4013 then
        self.dmc.sample_len = val * 16 + 1

    elseif addr == 0x4015 then
        self.dmc_irq = false

        self.pulse1.enabled   = (band(val, 0x01) ~= 0)
        self.pulse2.enabled   = (band(val, 0x02) ~= 0)
        self.triangle.enabled = (band(val, 0x04) ~= 0)
        self.noise.enabled    = (band(val, 0x08) ~= 0)
        self.dmc.enabled      = (band(val, 0x10) ~= 0)

        if not self.pulse1.enabled   then self.pulse1.length_counter   = 0 end
        if not self.pulse2.enabled   then self.pulse2.length_counter   = 0 end
        if not self.triangle.enabled then self.triangle.length_counter = 0 end
        if not self.noise.enabled    then self.noise.length_counter    = 0 end

        if not self.dmc.enabled then
            self.dmc.bytes_remaining = 0
        elseif self.dmc.bytes_remaining == 0 then
            self.dmc.current_addr = self.dmc.sample_addr
            self.dmc.bytes_remaining = self.dmc.sample_len
        end

    elseif addr == 0x4017 then
        self.five_step   = (band(val, 0x80) ~= 0)
        self.irq_inhibit = (band(val, 0x40) ~= 0)
        if self.irq_inhibit then
            self.frame_irq = false
        end
        self.frame_seq = 0
        self.frame_step = 0
        self.next_frame_seq = 7457
        if self.five_step then
            self:clockQuarter()
            self:clockHalf()
        end
    end
end

-- === Пакетное интегрирование каналов на 1 выходной сэмпл (44.1 кГц) ===

local function samplePulse(ch, dt)
    if not ch.enabled or ch.length_counter == 0 or ch.sweep_muted then
        return 0
    end
    local vol = ch.constant_vol and ch.volume or ch.env_decay
    local duty = DUTY_TABLE[ch.duty]
    local t = ch.timer

    if t >= dt then
        ch.timer = t - dt
        return (duty[ch.seq_pos] == 1) and vol or 0
    end

    local p = (ch.timer_period + 1) * 2 -- >= 18 тактов (sweep_muted == false)
    local rem = dt
    local on_time = 0
    local pos = ch.seq_pos

    while rem > 0 do
        if t <= 0 then
            t = p
            pos = band(pos + 1, 0x07)
        end
        local step = (t < rem) and t or rem
        if duty[pos] == 1 then
            on_time = on_time + step
        end
        rem = rem - step
        t = t - step
    end

    ch.timer = t
    ch.seq_pos = pos
    return vol * (on_time / dt)
end

local function sampleTriangle(tri, dt)
    if tri.length_counter == 0 or tri.linear_counter == 0 or tri.timer_period < 2 then
        return TRIANGLE_SEQ[tri.seq_pos]
    end
    local t = tri.timer

    if t >= dt then
        tri.timer = t - dt
        return TRIANGLE_SEQ[tri.seq_pos]
    end

    local p = tri.timer_period + 1 -- >= 3 тактов
    local rem = dt
    local acc = 0
    local pos = tri.seq_pos

    while rem > 0 do
        if t <= 0 then
            t = p
            pos = band(pos + 1, 0x1F)
        end
        local step = (t < rem) and t or rem
        acc = acc + TRIANGLE_SEQ[pos] * step
        rem = rem - step
        t = t - step
    end

    tri.timer = t
    tri.seq_pos = pos
    return acc / dt
end

local function sampleNoise(n, dt)
    if not n.enabled or n.length_counter == 0 then
        return 0
    end
    local vol = n.constant_vol and n.volume or n.env_decay
    local t = n.timer

    if t >= dt then
        n.timer = t - dt
        return (band(n.lfsr, 1) == 0) and vol or 0
    end

    local p = n.timer_period -- >= 4 тактов
    local rem = dt
    local on_time = 0
    local lfsr = n.lfsr
    local tap = n.mode and 6 or 1

    while rem > 0 do
        if t <= 0 then
            t = p
            local fb = bxor(band(lfsr, 1), band(rshift(lfsr, tap), 1))
            lfsr = bor(rshift(lfsr, 1), lshift(fb, 14))
        end
        local step = (t < rem) and t or rem
        if band(lfsr, 1) == 0 then
            on_time = on_time + step
        end
        rem = rem - step
        t = t - step
    end

    n.timer = t
    n.lfsr = lfsr
    return vol * (on_time / dt)
end

function APU:stepDMC(cycles)
    local d = self.dmc
    if d.bytes_remaining == 0 and d.silence then
        return
    end

    local t = d.timer - cycles
    while t <= 0 do
        t = t + d.timer_period

        if d.sample_buffer_empty and d.bytes_remaining > 0 then
            d.sample_buffer = self.bus:read(d.current_addr)
            d.sample_buffer_empty = false
            d.current_addr = (d.current_addr == 0xFFFF) and 0x8000 or (d.current_addr + 1)
            d.bytes_remaining = d.bytes_remaining - 1
            if d.bytes_remaining == 0 then
                if d.loop then
                    d.current_addr = d.sample_addr
                    d.bytes_remaining = d.sample_len
                elseif d.irq_enable then
                    self.dmc_irq = true
                    if self.bus.cpu then
                        self.bus.cpu.irq_pending = true
                    end
                end
            end
        end

        if not d.silence then
            if band(d.shift_reg, 1) ~= 0 then
                if d.output_level <= 125 then
                    d.output_level = d.output_level + 2
                end
            else
                if d.output_level >= 2 then
                    d.output_level = d.output_level - 2
                end
            end
        end

        d.shift_reg = rshift(d.shift_reg, 1)
        d.bits_remaining = d.bits_remaining - 1
        if d.bits_remaining <= 0 then
            d.bits_remaining = 8
            if d.sample_buffer_empty then
                d.silence = true
            else
                d.silence = false
                d.shift_reg = d.sample_buffer
                d.sample_buffer_empty = true
            end
        end
    end
    d.timer = t
end

--- Быстрый пакетный шаг APU на cycles тактов CPU
function APU:step(cycles)
    if cycles <= 0 then return end
    self.cpu_cycle = self.cpu_cycle + cycles

    -- 1. Секвенсор огибающих и длительности (срабатывает 4 раза за ~15 000 тактов)
    local fs = self.frame_seq + cycles
    while fs >= self.next_frame_seq do
        local st = self.frame_step
        if st == 0 then
            self:clockQuarter()
            self.frame_step = 1
            self.next_frame_seq = 14913
        elseif st == 1 then
            self:clockQuarter()
            self:clockHalf()
            self.frame_step = 2
            self.next_frame_seq = 22371
        elseif st == 2 then
            self:clockQuarter()
            self.frame_step = 3
            self.next_frame_seq = self.five_step and 37281 or 29829
        else
            self:clockQuarter()
            self:clockHalf()
            if not self.five_step then
                if not self.irq_inhibit then
                    self.frame_irq = true
                    if self.bus.cpu then
                        self.bus.cpu.irq_pending = true
                    end
                end
                fs = fs - 29830
            else
                fs = fs - 37282
            end
            self.frame_step = 0
            self.next_frame_seq = 7457
        end
    end
    self.frame_seq = fs

    -- 2. DMC (почти бесплатно, когда сэмпл не играет)
    self:stepDMC(cycles)

    if self.muted then return end

    -- 3. Генерация сэмплов строго на частоте 44.1 кГц (~880 шагов в кадр)
    local acc = self.cycle_accum + cycles
    local cps = self.cycles_per_sample

    while acc >= cps do
        acc = acc - cps

        local p1  = samplePulse(self.pulse1, cps)
        local p2  = samplePulse(self.pulse2, cps)
        local tri = sampleTriangle(self.triangle, cps)
        local n   = sampleNoise(self.noise, cps)
        local dmc = self.dmc.output_level

        local p_sum = p1 + p2
        local pulse_out = (p_sum == 0) and 0 or (95.88 / ((8128 / p_sum) + 100))
        local tnd_sum = tri / 8227 + n / 12241 + dmc / 22638
        local tnd_out = (tnd_sum == 0) and 0 or (159.79 / ((1 / tnd_sum) + 100))
        local avg = pulse_out + tnd_out

        local hp = avg - self.prev_in + 0.996 * self.prev_hp
        self.prev_in = avg
        self.prev_hp = hp

        local lp = self.prev_lp + 0.65 * (hp - self.prev_lp)
        self.prev_lp = lp

        local out = lp * self.volume
        if out > 1 then out = 1 elseif out < -1 then out = -1 end

        self.cur_buf:setSample(self.sample_pos, out)
        self.sample_pos = self.sample_pos + 1

        if self.sample_pos >= BUFFER_SAMPLES then
            self.sample_pos = 0
            local free = self.source:getFreeBufferCount()
            if free > 0 then
                self.source:queue(self.cur_buf)
                self.buf_idx = (self.buf_idx % BUFFER_COUNT) + 1
                self.cur_buf = self.buffers[self.buf_idx]
                free = free - 1
            end

            local queued = BUFFER_COUNT - free
            if not self.source:isPlaying() then
                if not self.started then
                    if queued >= TARGET_MIN_BUF then
                        self.source:play()
                        self.started = true
                    end
                elseif queued >= 1 then
                    -- Мгновенный рестарт при случайном underrun без ожидания второго буфера
                    self.source:play()
                end
            end

            -- Плавная пропорциональная подстройка частоты под реальный темп воспроизведения
            local base = self.base_cycles_per_sample
            local err = queued - TARGET_MID_BUF
            if queued < TARGET_MIN_BUF or queued > TARGET_MAX_BUF then
                local adj = err * 0.004
                if adj < -0.015 then adj = -0.015 elseif adj > 0.015 then adj = 0.015 end
                cps = base * (1 + adj)
            else
                cps = base * (1 + err * 0.0015)
            end
            self.cycles_per_sample = cps
        end
    end

    self.cycle_accum = acc
end

function APU:clock()
    self:step(1)
end

return APU
