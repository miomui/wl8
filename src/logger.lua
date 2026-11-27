local Logger = {}
Logger.__index = Logger

local getTime = love.timer.getTime
local HISTORY_LEN = 60

local C_BLACK = { 0x00 / 255, 0x00 / 255, 0x00 / 255, 0.88 }
local C_DARK  = { 0x7C / 255, 0x7C / 255, 0x7C / 255, 1.0 }
local C_LIGHT = { 0xBC / 255, 0xBC / 255, 0xBC / 255, 1.0 }
local C_WHITE = { 0xFC / 255, 0xFC / 255, 0xFC / 255, 1.0 }

function Logger.new()
    local hist = {}
    for i = 1, HISTORY_LEN do hist[i] = 0 end

    return setmetatable({
        show_overlay = false, -- включается по F3

        last_emu_ms   = 0,
        avg_emu_ms    = 0,
        window_max_ms = 0,
        last_max_ms   = 0,
        last_tex_ms   = 0,
        last_draw_ms  = 0,

        cpu_ms        = 0,
        apu_ms        = 0,
        ppu_ms        = 0,
        cycles_count  = 0,
        has_breakdown     = false,
        pending_breakdown = false,

        frame_count  = 0,
        total_frames = 0,
        emu_sum      = 0,
        dt_min_ms    = 999,
        dt_max_ms    = 0,
        last_dt_min  = 0,
        last_dt_max  = 0,

        mem_kb       = 0,
        alloc_kb     = 0,

        history      = hist,
        hist_idx     = 1,

        overlay_text  = "",
        overlay_timer = 0,

        spikes      = {},
        toast_msg   = "",
        toast_timer = 0,
    }, Logger)
end

function Logger:reset()
    self.last_emu_ms   = 0
    self.avg_emu_ms    = 0
    self.window_max_ms = 0
    self.last_max_ms   = 0
    self.last_tex_ms   = 0
    self.last_draw_ms  = 0

    self.cpu_ms        = 0
    self.apu_ms        = 0
    self.ppu_ms        = 0
    self.cycles_count  = 0
    self.has_breakdown     = false
    self.pending_breakdown = false

    self.frame_count  = 0
    self.total_frames = 0
    self.emu_sum      = 0
    self.dt_min_ms    = 999
    self.dt_max_ms    = 0
    self.last_dt_min  = 0
    self.last_dt_max  = 0

    for i = 1, HISTORY_LEN do self.history[i] = 0 end
    self.hist_idx = 1
    self.overlay_text = ""
    self.overlay_timer = 0
    self.spikes = {}
end

function Logger:update(dt)
    local dt_ms = dt * 1000
    if dt_ms < self.dt_min_ms then self.dt_min_ms = dt_ms end
    if dt_ms > self.dt_max_ms then self.dt_max_ms = dt_ms end

    if self.toast_timer > 0 then
        self.toast_timer = math.max(0, self.toast_timer - dt)
    end
    self.overlay_timer = self.overlay_timer + dt
end

function Logger:recordFrame(emu_ms, tex_ms, mem_before, mem_after)
    self.last_emu_ms = emu_ms
    self.last_tex_ms = tex_ms
    self.emu_sum = self.emu_sum + emu_ms

    self.history[self.hist_idx] = emu_ms
    self.hist_idx = (self.hist_idx % HISTORY_LEN) + 1

    if emu_ms > self.window_max_ms then
        self.window_max_ms = emu_ms
    end

    self.mem_kb = mem_after
    local diff = mem_after - mem_before
    if diff >= 0 then
        self.alloc_kb = self.alloc_kb * 0.9 + diff * 0.1
    end

    self.frame_count = self.frame_count + 1
    self.total_frames = self.total_frames + 1

    if emu_ms > 5.55 then
        table.insert(self.spikes, 1, string.format("f#%d: %.2fms", self.total_frames, emu_ms))
        if #self.spikes > 6 then
            table.remove(self.spikes)
        end
    end

    if self.frame_count >= 60 then
        self.avg_emu_ms  = self.emu_sum / self.frame_count
        self.last_max_ms = self.window_max_ms
        self.last_dt_min = self.dt_min_ms
        self.last_dt_max = self.dt_max_ms

        self.frame_count   = 0
        self.emu_sum       = 0
        self.window_max_ms = 0
        self.dt_min_ms     = 999
        self.dt_max_ms     = 0
    end
end

function Logger:recordDraw(draw_ms)
    self.last_draw_ms = draw_ms
end

function Logger:requestBreakdown()
    self.pending_breakdown = true
end

function Logger:runBreakdownFrame(nes)
    self.pending_breakdown = false

    local cal0 = getTime()
    local dummy = 0
    for _ = 1, 10000 do
        dummy = dummy + getTime()
    end
    local cal_per_call = (getTime() - cal0) / 10000
    if dummy < 0 then return end

    local cpu_t, apu_t, ppu_t = 0, 0, 0
    local steps = 0
    local cycles = 0

    nes.ppu.frame_complete = false
    while not nes.ppu.frame_complete and cycles < 150000 do
        local t0 = getTime()
        local cyc = nes:stepCPU()
        local t1 = getTime()
        nes.apu:step(cyc)
        local t2 = getTime()
        nes:stepPPU(cyc)
        local t3 = getTime()

        cpu_t = cpu_t + (t1 - t0)
        apu_t = apu_t + (t2 - t1)
        ppu_t = ppu_t + (t3 - t2)

        cycles = cycles + cyc
        steps = steps + 1
    end

    local overhead = cal_per_call * steps
    self.cpu_ms = math.max(0, (cpu_t - overhead) * 1000)
    self.apu_ms = math.max(0, (apu_t - overhead) * 1000)
    self.ppu_ms = math.max(0, (ppu_t - overhead) * 1000)
    self.cycles_count = cycles
    self.has_breakdown = true
end

local function getAudioStats(apu)
    if not apu then return 0, 5, 0 end
    local max_bufs = apu.buffers and #apu.buffers or 5
    local buf_samples = (apu.buffers and apu.buffers[1]) and apu.buffers[1]:getSampleCount() or 512
    local free = apu.source:getFreeBufferCount()
    local queued = math.max(0, max_bufs - free)
    local latency_ms = (queued * buf_samples / 44100) * 1000
    return queued, max_bufs, latency_ms
end

function Logger:buildReport(nes)
    local v_maj, v_min, v_rev = love.getVersion()
    local jit_on = jit and jit.status()
    local renderer = love.graphics.getRendererInfo and select(1, love.graphics.getRendererInfo()) or "?"
    local apu = nes.apu
    local queued, max_bufs, lat_ms = getAudioStats(apu)
    local sound_state = apu and (apu.muted and "MUTED" or "ON") or "NONE"

    local short_name = (nes.rom_name or "unknown"):match("([^/\\]+)$") or (nes.rom_name or "unknown")
    local mapper_id  = nes.cart and nes.cart.mapper_id or -1
    local mirroring  = (nes.bus and nes.bus.mapper) and nes.bus.mapper.mirroring or "?"

    local mem_before_gc = collectgarbage("count")
    collectgarbage("collect")
    local mem_live_gc = collectgarbage("count")

    local lines = {
        "=== WL8 Perf Report ===",
        string.format("ROM: %s | Mapper: %d | Mirror: %s", short_name, mapper_id, mirroring),
        string.format("LOVE: %d.%d.%d | LuaJIT: %s | Renderer: %s",
            v_maj, v_min, v_rev, jit_on and "ON" or "OFF", renderer),
        string.format("Monitor FPS: %d | Emu: %s %dHz | Sound: %s (%d/%d bufs, ~%.0fms)",
            love.timer.getFPS(), nes.region, nes.target_fps, sound_state, queued, max_bufs, lat_ms),
        string.format("dt range: %.2f .. %.2f ms", self.last_dt_min, self.last_dt_max),
        string.format("Emu Frame: avg %.2f ms | max %.2f ms | tex %.2f ms | draw %.2f ms",
            self.avg_emu_ms, self.last_max_ms, self.last_tex_ms, self.last_draw_ms),
    }

    if self.has_breakdown then
        local sum = self.cpu_ms + self.apu_ms + self.ppu_ms
        local inv = (sum > 0) and (100 / sum) or 0
        table.insert(lines, string.format(
            "Breakdown (%d cyc): CPU %.2fms (%.0f%%) | APU %.2fms (%.0f%%) | PPU %.2fms (%.0f%%)",
            self.cycles_count,
            self.cpu_ms, self.cpu_ms * inv,
            self.apu_ms, self.apu_ms * inv,
            self.ppu_ms, self.ppu_ms * inv
        ))
    end

    table.insert(lines, string.format(
        "Lua Mem: %.1f KB -> live: %.1f KB (~%.2f KB/frame alloc)",
        mem_before_gc, mem_live_gc, self.alloc_kb
    ))

    if #self.spikes > 0 then
        table.insert(lines, "Recent >5.55ms spikes: " .. table.concat(self.spikes, ", "))
    end

    return table.concat(lines, "\n")
end

function Logger:exportReport(nes)
    local report = self:buildReport(nes)
    pcall(love.filesystem.write, "perf.log", report .. "\n")
    pcall(love.system.setClipboardText, report)
    print(report)

    self.toast_msg = "REPORT COPIED"
    self.toast_timer = 2.0
    return report
end

function Logger:drawOverlay(nes)
    if not self.show_overlay then return end

    if self.overlay_timer >= 0.25 or self.overlay_text == "" then
        self.overlay_timer = 0
        local queued, max_bufs, lat_ms = getAudioStats(nes.apu)
        self.overlay_text = string.format(
            "EMU %.2fMS (MAX %.2f)  TEX %.2f\nCPU %.2f  APU %.2f  PPU %.2f MS\nMEM %.0fKB (+%.2f)  AUD %d/%d ~%.0fMS",
            self.avg_emu_ms, self.last_max_ms, self.last_tex_ms,
            self.cpu_ms, self.apu_ms, self.ppu_ms,
            self.mem_kb, self.alloc_kb,
            queued, max_bufs, lat_ms
        )
    end

    local x, y = 8, 30
    local w, h = 328, 80

    love.graphics.setLineStyle("rough")
    love.graphics.setColor(C_BLACK)
    love.graphics.rectangle("fill", x, y, w, h)
    love.graphics.setLineWidth(2)
    love.graphics.setColor(C_WHITE)
    love.graphics.rectangle("line", x + 1, y + 1, w - 2, h - 2)
    love.graphics.setLineWidth(1)

    love.graphics.setColor(C_LIGHT)
    love.graphics.print(self.overlay_text, x + 8, y + 7)

    local gx, gy, gw, gh = x + 8, y + 48, HISTORY_LEN * 3, 24
    love.graphics.setColor(C_DARK)
    love.graphics.rectangle("line", gx - 0.5, gy - 0.5, gw + 1, gh + 1)

    local line_y = gy + gh - (5.55 / 16.6) * gh
    love.graphics.setColor(C_DARK)
    love.graphics.line(gx, line_y, gx + gw, line_y)

    for i = 0, HISTORY_LEN - 1 do
        local idx = ((self.hist_idx + i - 1) % HISTORY_LEN) + 1
        local ms = self.history[idx]
        if ms > 0 then
            local bar_h = math.min(gh, (ms / 16.6) * gh)
            if ms <= 5.55 then
                love.graphics.setColor(C_LIGHT)
            else
                love.graphics.setColor(C_WHITE)
            end
            love.graphics.rectangle("fill", gx + i * 3, gy + gh - bar_h, 2, bar_h)
        end
    end

    if self.toast_timer > 0 then
        love.graphics.setColor(C_WHITE)
        love.graphics.print(self.toast_msg, x + 4, y + h + 6)
    end
    love.graphics.setColor(1, 1, 1, 1)
end

return Logger