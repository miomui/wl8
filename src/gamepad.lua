local bit = require("bit")
local bor = bit.bor

local Bus = require("src.bus")
local B = Bus.BUTTON

local Gamepad = {}
Gamepad.__index = Gamepad

local CFG_FILE = "gamepad.cfg"
local DEADZONE = 0.40

local ORDER = {
    "UP", "DOWN", "LEFT", "RIGHT",
    "B", "A", "TURBO_B", "TURBO_A",
    "SELECT", "START",
    "SAVE_STATE", "LOAD_STATE", "NEXT_SLOT",
}

local DEFAULT_BINDINGS = {
    UP         = "dpup",
    DOWN       = "dpdown",
    LEFT       = "dpleft",
    RIGHT      = "dpright",
    B          = "x",
    A          = "a",
    TURBO_B    = "y",
    TURBO_A    = "b",
    SELECT     = "back",
    START      = "start",
    SAVE_STATE = "",
    LOAD_STATE = "",
    NEXT_SLOT  = "",
}

local function copyDefaults()
    local t = {}
    for i = 1, #ORDER do
        local k = ORDER[i]
        t[k] = DEFAULT_BINDINGS[k]
    end
    return t
end

local function newPortState()
    return {
        last_h     = "RIGHT",
        last_v     = "DOWN",
        turbo_tick = 0,
        latched    = {
            UP = false, DOWN = false, LEFT = false, RIGHT = false,
            B = false, A = false, SELECT = false, START = false,
        },
    }
end

function Gamepad.new()
    local self = setmetatable({
        pads       = { nil, nil },
        states     = { newPortState(), newPortState() },
        bindings   = copyDefaults(),
        btn_to_act = {},
    }, Gamepad)

    if love.joystick then
        local list = love.joystick.getJoysticks()
        for i = 1, math.min(2, #list) do
            self.pads[i] = list[i]
        end
    end

    self:loadConfig()
    self:rebuildLookup()
    return self
end

function Gamepad:rebuildLookup()
    local map = {}
    for i = 1, #ORDER do
        local act = ORDER[i]
        local code = self.bindings[act]
        if code and code ~= "" then
            map[code] = act
        end
    end
    self.btn_to_act = map
end

function Gamepad:getAction(code)
    return self.btn_to_act[code]
end

function Gamepad:loadConfig()
    if not love.filesystem.getInfo(CFG_FILE) then return end
    local content = love.filesystem.read(CFG_FILE)
    if not content then return end

    for line in content:gmatch("[^\r\n]+") do
        local act, code = line:match("^([A-Z_]+)=(.*)$")
        if act and self.bindings[act] ~= nil then
            self.bindings[act] = code
        end
    end
end

function Gamepad:saveConfig()
    local lines = {}
    for i = 1, #ORDER do
        local act = ORDER[i]
        table.insert(lines, act .. "=" .. tostring(self.bindings[act] or ""))
    end
    pcall(love.filesystem.write, CFG_FILE, table.concat(lines, "\n") .. "\n")
end

function Gamepad:rebind(action_id, code)
    if self.bindings[action_id] == nil then return end
    self.bindings[action_id] = tostring(code or "")
    self:rebuildLookup()
    self:saveConfig()
end

function Gamepad:resetDefaults()
    self.bindings = copyDefaults()
    self:rebuildLookup()
    self:saveConfig()
end

function Gamepad:clearLatch(port)
    if port then
        local l = self.states[port].latched
        l.UP, l.DOWN, l.LEFT, l.RIGHT = false, false, false, false
        l.B, l.A, l.SELECT, l.START = false, false, false, false
    else
        self:clearLatch(1)
        self:clearLatch(2)
    end
end

function Gamepad:findPort(joy)
    if self.pads[1] == joy then return 1 end
    if self.pads[2] == joy then return 2 end
    return nil
end

function Gamepad:onAdded(joy)
    if self:findPort(joy) then return end
    if not self.pads[1] then
        self.pads[1] = joy
    elseif not self.pads[2] then
        self.pads[2] = joy
    end
end

function Gamepad:onRemoved(joy)
    if self.pads[1] == joy then
        self.pads[1] = self.pads[2]
        self.pads[2] = nil
        self:clearLatch()
    elseif self.pads[2] == joy then
        self.pads[2] = nil
        self:clearLatch(2)
    end
end

function Gamepad:getStatusText()
    local p1 = self.pads[1] and self.pads[1]:isConnected() and self.pads[1]:getName() or nil
    local p2 = self.pads[2] and self.pads[2]:isConnected() and self.pads[2]:getName() or nil

    if not p1 and not p2 then
        return "NO GAMEPAD"
    elseif p1 and p2 then
        return "P1+P2 CONNECTED"
    else
        local name = (p1 or p2):upper()
        if #name > 26 then name = name:sub(1, 23) .. "..." end
        return "P1: " .. name
    end
end

local function latchAction(st, act)
    if not act or act == "SAVE_STATE" or act == "LOAD_STATE" or act == "NEXT_SLOT" then
        return
    end
    if act == "LEFT" or act == "RIGHT" then
        st.last_h = act
        st.latched[act] = true
    elseif act == "UP" or act == "DOWN" then
        st.last_v = act
        st.latched[act] = true
    elseif act == "TURBO_A" then
        st.latched.A = true
    elseif act == "TURBO_B" then
        st.latched.B = true
    else
        st.latched[act] = true
    end
end

function Gamepad:onGamepadPressed(joy, btn)
    local port = self:findPort(joy)
    if not port then return end
    latchAction(self.states[port], self.btn_to_act[btn])
end

function Gamepad:onJoystickPressed(joy, btn_idx)
    local port = self:findPort(joy)
    if not port then return end
    latchAction(self.states[port], self.btn_to_act["btn" .. tostring(btn_idx)])
end

local function isCodeDown(joy, is_sdl, code)
    if not code or code == "" then return false end
    if code:sub(1, 3) == "btn" then
        local idx = tonumber(code:sub(4))
        return idx ~= nil and joy:isDown(idx)
    elseif is_sdl then
        return joy:isGamepadDown(code)
    end
    return false
end

function Gamepad:getMask(port)
    local joy = self.pads[port]
    if not joy or not joy:isConnected() then
        return 0
    end

    local st = self.states[port]
    local l = st.latched
    local b = self.bindings
    local is_sdl = joy:isGamepad()

    st.turbo_tick = (st.turbo_tick + 1) % 6
    local turbo_on = (st.turbo_tick < 3)

    local up     = isCodeDown(joy, is_sdl, b.UP)     or l.UP
    local down   = isCodeDown(joy, is_sdl, b.DOWN)   or l.DOWN
    local left   = isCodeDown(joy, is_sdl, b.LEFT)   or l.LEFT
    local right  = isCodeDown(joy, is_sdl, b.RIGHT)  or l.RIGHT
    local b_btn  = isCodeDown(joy, is_sdl, b.B)      or l.B or (turbo_on and isCodeDown(joy, is_sdl, b.TURBO_B))
    local a_btn  = isCodeDown(joy, is_sdl, b.A)      or l.A or (turbo_on and isCodeDown(joy, is_sdl, b.TURBO_A))
    local select = isCodeDown(joy, is_sdl, b.SELECT) or l.SELECT
    local start  = isCodeDown(joy, is_sdl, b.START)  or l.START

    if is_sdl then
        local lx = joy:getGamepadAxis("leftx")
        local ly = joy:getGamepadAxis("lefty")
        if lx < -DEADZONE then left  = true elseif lx > DEADZONE then right = true end
        if ly < -DEADZONE then up    = true elseif ly > DEADZONE then down  = true end
    else
        if joy:getHatCount() >= 1 then
            local hat = joy:getHat(1)
            if hat:find("u", 1, true) then up    = true end
            if hat:find("d", 1, true) then down  = true end
            if hat:find("l", 1, true) then left  = true end
            if hat:find("r", 1, true) then right = true end
        end
        if joy:getAxisCount() >= 2 then
            local ax = joy:getAxis(1)
            local ay = joy:getAxis(2)
            if ax < -DEADZONE then left  = true elseif ax > DEADZONE then right = true end
            if ay < -DEADZONE then up    = true elseif ay > DEADZONE then down  = true end
        end
    end

    self:clearLatch(port)

    if left and right then
        if st.last_h == "LEFT" then right = false else left = false end
    end
    if up and down then
        if st.last_v == "UP" then down = false else up = false end
    end

    local mask = 0
    if a_btn  then mask = bor(mask, B.A)      end
    if b_btn  then mask = bor(mask, B.B)      end
    if select then mask = bor(mask, B.SELECT) end
    if start  then mask = bor(mask, B.START)  end
    if up     then mask = bor(mask, B.UP)     end
    if down   then mask = bor(mask, B.DOWN)   end
    if left   then mask = bor(mask, B.LEFT)   end
    if right  then mask = bor(mask, B.RIGHT)  end
    return mask
end

return Gamepad