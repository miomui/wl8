local Graphics = {}
Graphics.__index = Graphics

local CFG_FILE = "graphics.cfg"

Graphics.UPSCALES = { "OFF", "XBR 2X", "XBR 3X", "XBR 4X", "XBR FULL" }
Graphics.SHADERS  = { "NONE", "SCANLINES", "CRT", "GRID", "MONO" }
Graphics.FILTERS  = { "NEAREST", "LINEAR" }
Graphics.SCALES   = { "FIT", "4:3", "INTEGER", "STRETCH" }
Graphics.OVERSCAN = { "OFF", "ON" }

local XBR_FACTORS = {
    ["OFF"]      = 0,
    ["XBR 2X"]   = 2,
    ["XBR 3X"]   = 3,
    ["XBR 4X"]   = 4,
    ["XBR FULL"] = 0,
}

-- === GLSL шейдеры для LÖVE 11.5 ===

local SHADER_SRC = {
    COLOR = [[
        extern float u_bright;
        extern float u_contrast;
        vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc) {
            vec3 col = Texel(tex, uv).rgb;
            col = clamp((col - 0.5) * u_contrast + 0.5 + u_bright, 0.0, 1.0);
            return vec4(col, 1.0) * color;
        }
    ]],

    XBR = [[
        extern vec2 tex_size;
        extern float xbr_scale;
        extern float u_bright;
        extern float u_contrast;

        float df(vec3 a, vec3 b) {
            vec3 diff = a - b;
            float y = abs(dot(diff, vec3( 0.299,  0.587,  0.114))) * 48.0;
            float u = abs(dot(diff, vec3(-0.169, -0.331,  0.500))) * 7.0;
            float v = abs(dot(diff, vec3( 0.500, -0.419, -0.081))) * 6.0;
            return y + u + v;
        }

        vec4 evalCorner(vec3 E, vec3 F, vec3 H, vec3 I, vec3 B, vec3 D, vec3 C, vec3 G,
                        vec3 F4, vec3 I4, vec3 H5, vec3 I5, float fx, float fy) {
            float dEF = df(E, F);
            float dEH = df(E, H);
            if (dEF < 0.01 || dEH < 0.01) {
                return vec4(0.0);
            }

            float e = df(E, C) + df(E, G) + df(I, H5) + df(I, F4) + 4.0 * df(H, F);
            float i = df(H, D) + df(H, I5) + df(F, I4) + df(F, B)  + 4.0 * df(E, I);

            if (e >= i) {
                return vec4(0.0);
            }

            float ke = df(F, G);
            float ki = df(H, C);
            bool edr_left = (2.0 * ke <= ki) && (df(E, G) > 0.01) && (df(D, G) > 0.01);
            bool edr_up   = (ke >= 2.0 * ki) && (df(E, C) > 0.01) && (df(B, C) > 0.01);

            float dist;
            if (edr_left && !edr_up) {
                dist = (fx + 2.0 * fy) - 2.0;
            } else if (edr_up && !edr_left) {
                dist = (2.0 * fx + fy) - 2.0;
            } else {
                dist = (fx + fy) - 1.5;
            }

            float w = (xbr_scale > 0.5)
                ? step(-0.001, dist)
                : smoothstep(-0.06, 0.06, dist);

            vec3 col = (dEF <= dEH) ? F : H;
            return vec4(col, w);
        }

        vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc) {
            vec2 pos = uv * tex_size;
            vec2 fp  = fract(pos);
            if (xbr_scale > 0.5) {
                fp = (floor(fp * xbr_scale) + 0.5) / xbr_scale;
            }

            vec2 inv  = 1.0 / tex_size;
            vec2 base = (floor(pos) + 0.5) * inv;

            vec3 A1 = Texel(tex, base + vec2(-1.0, -2.0) * inv).rgb;
            vec3 B1 = Texel(tex, base + vec2( 0.0, -2.0) * inv).rgb;
            vec3 C1 = Texel(tex, base + vec2( 1.0, -2.0) * inv).rgb;

            vec3 A0 = Texel(tex, base + vec2(-2.0, -1.0) * inv).rgb;
            vec3 A  = Texel(tex, base + vec2(-1.0, -1.0) * inv).rgb;
            vec3 B  = Texel(tex, base + vec2( 0.0, -1.0) * inv).rgb;
            vec3 C  = Texel(tex, base + vec2( 1.0, -1.0) * inv).rgb;
            vec3 C4 = Texel(tex, base + vec2( 2.0, -1.0) * inv).rgb;

            vec3 D0 = Texel(tex, base + vec2(-2.0,  0.0) * inv).rgb;
            vec3 D  = Texel(tex, base + vec2(-1.0,  0.0) * inv).rgb;
            vec3 E  = Texel(tex, base).rgb;
            vec3 F  = Texel(tex, base + vec2( 1.0,  0.0) * inv).rgb;
            vec3 F4 = Texel(tex, base + vec2( 2.0,  0.0) * inv).rgb;

            vec3 G0 = Texel(tex, base + vec2(-2.0,  1.0) * inv).rgb;
            vec3 G  = Texel(tex, base + vec2(-1.0,  1.0) * inv).rgb;
            vec3 H  = Texel(tex, base + vec2( 0.0,  1.0) * inv).rgb;
            vec3 I  = Texel(tex, base + vec2( 1.0,  1.0) * inv).rgb;
            vec3 I4 = Texel(tex, base + vec2( 2.0,  1.0) * inv).rgb;

            vec3 G5 = Texel(tex, base + vec2(-1.0,  2.0) * inv).rgb;
            vec3 H5 = Texel(tex, base + vec2( 0.0,  2.0) * inv).rgb;
            vec3 I5 = Texel(tex, base + vec2( 1.0,  2.0) * inv).rgb;

            vec4 c0 = evalCorner(E, F, H, I, B, D, C, G, F4, I4, H5, I5, fp.x,       fp.y);
            vec4 c1 = evalCorner(E, D, H, G, B, F, A, I, D0, G0, H5, G5, 1.0 - fp.x, fp.y);
            vec4 c2 = evalCorner(E, F, B, C, H, D, I, A, F4, C4, B1, C1, fp.x,       1.0 - fp.y);
            vec4 c3 = evalCorner(E, D, B, A, H, F, G, C, D0, A0, B1, A1, 1.0 - fp.x, 1.0 - fp.y);

            vec4 best = c0;
            if (c1.a > best.a) best = c1;
            if (c2.a > best.a) best = c2;
            if (c3.a > best.a) best = c3;

            vec3 res = mix(E, best.rgb, best.a);
            res = clamp((res - 0.5) * u_contrast + 0.5 + u_bright, 0.0, 1.0);
            return vec4(res, 1.0) * color;
        }
    ]],

    SCANLINES = [[
        extern vec2 tex_size;
        extern float u_bright;
        extern float u_contrast;
        vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc) {
            vec3 col = Texel(tex, uv).rgb;
            float line = sin(uv.y * tex_size.y * 6.2831853);
            float scan = mix(0.74, 1.06, 0.5 + 0.5 * line);
            col = clamp((col * scan - 0.5) * u_contrast + 0.5 + u_bright, 0.0, 1.0);
            return vec4(col, 1.0) * color;
        }
    ]],

    CRT = [[
        extern vec2 tex_size;
        extern vec4 uv_rect;
        extern float u_bright;
        extern float u_contrast;
        vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc) {
            vec2 nuv = (uv - uv_rect.xy) / uv_rect.zw;
            vec2 p = nuv * 2.0 - 1.0;
            vec2 offset = p.yx * 0.20;
            p = p + p * offset * offset;
            vec2 cnuv = p * 0.5 + 0.5;

            if (cnuv.x < 0.0 || cnuv.x > 1.0 || cnuv.y < 0.0 || cnuv.y > 1.0) {
                return vec4(0.0, 0.0, 0.0, 1.0);
            }

            vec2 cuv = uv_rect.xy + cnuv * uv_rect.zw;

            float ca = 0.0012;
            float r = Texel(tex, vec2(cuv.x + ca, cuv.y)).r;
            float g = Texel(tex, cuv).g;
            float b = Texel(tex, vec2(cuv.x - ca, cuv.y)).b;
            vec3 col = vec3(r, g, b);

            float scan = 0.82 + 0.22 * sin(cuv.y * tex_size.y * 6.2831853);
            float mask = 0.93 + 0.07 * sin(sc.x * 3.14159265);
            col *= scan * mask;

            float vig = 1.0 - dot(p, p) * 0.15;
            col *= clamp(vig, 0.65, 1.08);

            col = clamp((col - 0.5) * u_contrast + 0.5 + u_bright, 0.0, 1.0);
            return vec4(col, 1.0) * color;
        }
    ]],

    GRID = [[
        extern vec2 tex_size;
        extern float u_bright;
        extern float u_contrast;
        vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc) {
            vec3 col = Texel(tex, uv).rgb;
            vec2 f = fract(uv * tex_size);
            float gx = smoothstep(0.0, 0.12, f.x) * smoothstep(1.0, 0.88, f.x);
            float gy = smoothstep(0.0, 0.12, f.y) * smoothstep(1.0, 0.88, f.y);
            float grid = mix(0.76, 1.04, gx * gy);
            col = clamp((col * grid - 0.5) * u_contrast + 0.5 + u_bright, 0.0, 1.0);
            return vec4(col, 1.0) * color;
        }
    ]],

    MONO = [[
        extern float u_bright;
        extern float u_contrast;
        vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc) {
            vec3 col = Texel(tex, uv).rgb;
            col = clamp((col - 0.5) * u_contrast + 0.5 + u_bright, 0.0, 1.0);
            float lum = dot(col, vec3(0.299, 0.587, 0.114));
            float q;
            if (lum < 0.20) {
                q = 0.0;
            } else if (lum < 0.50) {
                q = 0.4863;
            } else if (lum < 0.78) {
                q = 0.7373;
            } else {
                q = 0.9882;
            }
            return vec4(q, q, q, 1.0) * color;
        }
    ]],
}

local function indexOf(list, val)
    for i = 1, #list do
        if list[i] == val then return i end
    end
    return 1
end

local function formatSigned(n)
    if n > 0 then return "+" .. tostring(n) end
    return tostring(n)
end

function Graphics.new()
    local compiled = {}
    for name, src in pairs(SHADER_SRC) do
        local ok, sh = pcall(love.graphics.newShader, src)
        if ok and sh then
            compiled[name] = sh
            if sh:hasUniform("tex_size") then
                sh:send("tex_size", { 256, 240 })
            end
        else
            print("Shader compile failed:", name, sh)
        end
    end

    local self = setmetatable({
        shaders = compiled,

        upscale_idx  = 1, -- OFF
        shader_idx   = 1, -- NONE
        filter_idx   = 1, -- NEAREST
        scale_idx    = 1, -- FIT
        overscan_idx = 1, -- OFF
        brightness   = 0, -- -10 .. +10 (0 = нейтрально)
        contrast     = 0, -- -10 .. +10 (0 = нейтрально)

        quad_full = love.graphics.newQuad(0, 0, 256, 240, 256, 240),
        quad_crop = love.graphics.newQuad(8, 8, 240, 224, 256, 240),
        uv_full   = { 0, 0, 1, 1 },
        uv_crop   = { 8 / 256, 8 / 240, 240 / 256, 224 / 240 },

        up_canvas      = nil,
        up_canvas_mult = 0,
        up_quad_full   = nil,
        up_quad_crop   = nil,

        last_img    = nil,
        last_filter = nil,
    }, Graphics)

    self:loadConfig()
    self:syncUniforms()
    return self
end

function Graphics:getUpscaleName()    return Graphics.UPSCALES[self.upscale_idx] end
function Graphics:getShaderName()     return Graphics.SHADERS[self.shader_idx] end
function Graphics:getFilterName()     return Graphics.FILTERS[self.filter_idx] end
function Graphics:getScaleName()      return Graphics.SCALES[self.scale_idx] end
function Graphics:getOverscanName()   return Graphics.OVERSCAN[self.overscan_idx] end
function Graphics:getBrightnessText() return formatSigned(self.brightness) end
function Graphics:getContrastText()   return formatSigned(self.contrast) end

function Graphics:ensureCanvas(mult)
    if self.up_canvas and self.up_canvas_mult == mult then
        return self.up_canvas
    end
    local cw, ch = 256 * mult, 240 * mult
    self.up_canvas = love.graphics.newCanvas(cw, ch)
    self.up_canvas_mult = mult
    self.up_quad_full = love.graphics.newQuad(0, 0, cw, ch, cw, ch)
    self.up_quad_crop = love.graphics.newQuad(8 * mult, 8 * mult, 240 * mult, 224 * mult, cw, ch)
    self.last_filter = nil
    return self.up_canvas
end

function Graphics:syncUniforms()
    local b = self.brightness * 0.05
    local c = 1.0 + self.contrast * 0.05
    local two_pass = (self.upscale_idx > 1) and (self.shader_idx > 1)

    for name, sh in pairs(self.shaders) do
        if sh:hasUniform("u_bright") then
            -- В двухпроходном режиме (XBR + пост-шейдер) цвет крутим только на 2-м проходе
            if name == "XBR" and two_pass then
                sh:send("u_bright", 0.0)
                sh:send("u_contrast", 1.0)
            else
                sh:send("u_bright", b)
                sh:send("u_contrast", c)
            end
        end
    end

    local crt = self.shaders.CRT
    if crt and crt:hasUniform("uv_rect") then
        local uv = (self.overscan_idx == 2) and self.uv_crop or self.uv_full
        crt:send("uv_rect", uv)
    end

    local xbr = self.shaders.XBR
    if xbr and xbr:hasUniform("xbr_scale") then
        xbr:send("xbr_scale", XBR_FACTORS[self:getUpscaleName()] or 0)
    end
end

function Graphics:cycle(option, dir)
    dir = dir or 1
    if option == "UPSCALE" then
        self.upscale_idx = ((self.upscale_idx - 1 + dir) % #Graphics.UPSCALES) + 1
        self:syncUniforms()
    elseif option == "SHADER" then
        self.shader_idx = ((self.shader_idx - 1 + dir) % #Graphics.SHADERS) + 1
        self:syncUniforms()
    elseif option == "FILTER" then
        self.filter_idx = ((self.filter_idx - 1 + dir) % #Graphics.FILTERS) + 1
        self.last_filter = nil
    elseif option == "SCALE" then
        self.scale_idx = ((self.scale_idx - 1 + dir) % #Graphics.SCALES) + 1
    elseif option == "OVERSCAN" then
        self.overscan_idx = ((self.overscan_idx - 1 + dir) % #Graphics.OVERSCAN) + 1
        self:syncUniforms()
    elseif option == "BRIGHTNESS" then
        self.brightness = math.max(-10, math.min(10, self.brightness + dir))
        self:syncUniforms()
    elseif option == "CONTRAST" then
        self.contrast = math.max(-10, math.min(10, self.contrast + dir))
        self:syncUniforms()
    end
    self:saveConfig()
end

function Graphics:resetDefaults()
    self.upscale_idx  = 1
    self.shader_idx   = 1
    self.filter_idx   = 1
    self.scale_idx    = 1
    self.overscan_idx = 1
    self.brightness   = 0
    self.contrast     = 0
    self.last_filter  = nil
    self:syncUniforms()
    self:saveConfig()
end

function Graphics:loadConfig()
    if not love.filesystem.getInfo(CFG_FILE) then return end
    local content = love.filesystem.read(CFG_FILE)
    if not content then return end

    for line in content:gmatch("[^\r\n]+") do
        local k, v = line:match("^([A-Z]+)=(.+)$")
        if k == "UPSCALE" then
            self.upscale_idx = indexOf(Graphics.UPSCALES, v)
        elseif k == "SHADER" then
            self.shader_idx = indexOf(Graphics.SHADERS, v)
        elseif k == "FILTER" then
            self.filter_idx = indexOf(Graphics.FILTERS, v)
        elseif k == "SCALE" then
            self.scale_idx = indexOf(Graphics.SCALES, v)
        elseif k == "OVERSCAN" then
            self.overscan_idx = indexOf(Graphics.OVERSCAN, v)
        elseif k == "BRIGHTNESS" then
            local n = tonumber(v)
            if n then self.brightness = math.max(-10, math.min(10, math.floor(n))) end
        elseif k == "CONTRAST" then
            local n = tonumber(v)
            if n then self.contrast = math.max(-10, math.min(10, math.floor(n))) end
        end
    end
end

function Graphics:saveConfig()
    local text = table.concat({
        "UPSCALE="    .. self:getUpscaleName(),
        "SHADER="     .. self:getShaderName(),
        "FILTER="     .. self:getFilterName(),
        "SCALE="      .. self:getScaleName(),
        "OVERSCAN="   .. self:getOverscanName(),
        "BRIGHTNESS=" .. tostring(self.brightness),
        "CONTRAST="   .. tostring(self.contrast),
    }, "\n") .. "\n"
    pcall(love.filesystem.write, CFG_FILE, text)
end

function Graphics:draw(img, top_offset)
    local ww, wh = love.graphics.getDimensions()
    local top = top_offset or 0
    local avail_h = math.max(1, wh - top)

    local up_name = self:getUpscaleName()
    local sh_name = self:getShaderName()
    local use_xbr = (up_name ~= "OFF" and self.shaders.XBR ~= nil)
    local post_sh = (sh_name ~= "NONE") and self.shaders[sh_name] or nil
    local need_color = (self.brightness ~= 0 or self.contrast ~= 0)

    local crop = (self.overscan_idx == 2)
    local base_w = crop and 240 or 256
    local base_h = crop and 224 or 240

    local scale_mode = self:getScaleName()
    local draw_w, draw_h
    if scale_mode == "FIT" then
        local s = math.min(ww / base_w, avail_h / base_h)
        draw_w, draw_h = base_w * s, base_h * s
    elseif scale_mode == "4:3" then
        draw_w = avail_h * (4 / 3)
        draw_h = avail_h
        if draw_w > ww then
            draw_w = ww
            draw_h = ww * (3 / 4)
        end
    elseif scale_mode == "INTEGER" then
        local s = math.max(1, math.floor(math.min(ww / base_w, avail_h / base_h)))
        draw_w, draw_h = base_w * s, base_h * s
    else -- STRETCH
        draw_w, draw_h = ww, avail_h
    end

    local dx = math.floor((ww - draw_w) / 2)
    local dy = top + math.floor((avail_h - draw_h) / 2)
    local filter = (self.filter_idx == 2) and "linear" or "nearest"

    -- 2 прохода: XBR -> Canvas -> Пост-шейдер (с яркостью/контрастом)
    if use_xbr and post_sh then
        local mult = XBR_FACTORS[up_name]
        if mult == 0 then mult = 4 end
        local canvas = self:ensureCanvas(mult)

 img:setFilter("nearest", "nearest")
        self.last_img = img
        self.last_filter = "nearest"
        love.graphics.setCanvas(canvas)
        love.graphics.clear(0, 0, 0, 1)
        love.graphics.setShader(self.shaders.XBR)
        love.graphics.setColor(1, 1, 1, 1)
        love.graphics.draw(img, 0, 0, 0, mult, mult)
        love.graphics.setShader()
        love.graphics.setCanvas()

        canvas:setFilter(filter, filter)
        local quad = crop and self.up_quad_crop or self.up_quad_full
        local sx = draw_w / (base_w * mult)
        local sy = draw_h / (base_h * mult)

        love.graphics.setShader(post_sh)
        love.graphics.setColor(1, 1, 1, 1)
        love.graphics.draw(canvas, quad, dx, dy, 0, sx, sy)
        love.graphics.setShader()
        return dx, dy, draw_w, draw_h
    end

    -- 1 проход
    if self.last_img ~= img or self.last_filter ~= filter then
        img:setFilter(filter, filter)
        self.last_img = img
        self.last_filter = filter
    end

    local active_sh = use_xbr and self.shaders.XBR
        or post_sh
        or (need_color and self.shaders.COLOR or nil)

    local quad = crop and self.quad_crop or self.quad_full
    local sx = draw_w / base_w
    local sy = draw_h / base_h

    if active_sh then
        love.graphics.setShader(active_sh)
    end
    love.graphics.setColor(1, 1, 1, 1)
    love.graphics.draw(img, quad, dx, dy, 0, sx, sy)
    if active_sh then
        love.graphics.setShader()
    end

    return dx, dy, draw_w, draw_h
end

return Graphics