local bit = require("bit")
local bor = bit.bor

local Bus = require("src.bus")
local B = Bus.BUTTON

local Input = {}
Input.__index = Input

local ORDER = {
    "UP", "DOWN", "LEFT", "RIGHT",
    "B", "A", "TURBO_B", "TURBO_A",
    "SELECT", "START",
    "SAVE_STATE", "LOAD_STATE", "NEXT_SLOT",
}

local DEFAULT_BINDINGS = {
    UP         = { "up", "w" },
    DOWN       = { "down", "s" },
    LEFT       = { "left", "a" },
    RIGHT      = { "right", "d" },
    B          = { "z", "j" },
    A          = { "x", "k" },
    TURBO_B    = { "c", "u" },
    TURBO_A    = { "v", "i" },
    SELECT     = { "rshift", "space" },
    START      = { "return" },
    SAVE_STATE = { "f5" },
    LOAD_STATE = { "f9" },
    NEXT_SLOT  = { "f6" },
}

local CFG_FILE = "controls.cfg"

local function copyDefaults()
    local t = {}
    for _, name in ipairs(ORDER) do
        t[name] = {}
        for i, k in ipairs(DEFAULT_BINDINGS[name]) do
            t[name][i] = k
        end
    end
    return t
end

function Input.new()
    local self = setmetatable({
        bindings   = copyDefaults(),
        key_to_btn = {},
        turbo_tick = 0,

        last_h     = "RIGHT",
        last_v     = "DOWN",
        latched    = {
            UP = false, DOWN = false, LEFT = false, RIGHT = false,
            B = false, A = false, SELECT = false, START = false,
        },
    }, Input)

    self:loadConfig()
    self:rebuildLookup()
    return self
end

function Input:rebuildLookup()
    local map = {}
    for _, name in ipairs(ORDER) do
        local keys = self.bindings[name]
        for i = 1, #keys do
            map[keys[i]] = name
        end
    end
    self.key_to_btn = map
end

function Input:getAction(key)
    return self.key_to_btn[key]
end

function Input:clearLatch()
    local l = self.latched
    l.UP, l.DOWN, l.LEFT, l.RIGHT = false, false, false, false
    l.B, l.A, l.SELECT, l.START = false, false, false, false
end

function Input:loadConfig()
    if not love.filesystem.getInfo(CFG_FILE) then return end
    local content = love.filesystem.read(CFG_FILE)
    if not content then return end

    for line in content:gmatch("[^\r\n]+") do
        local btn, keys_str = line:match("^([A-Z_]+)=(.*)$")
        if btn and self.bindings[btn] then
            local list = {}
            for k in keys_str:gmatch("[^,]+") do
                table.insert(list, k)
            end
            if #list > 0 then
                self.bindings[btn] = list
            end
        end
    end
end

function Input:saveConfig()
    local lines = {}
    for _, name in ipairs(ORDER) do
        table.insert(lines, name .. "=" .. table.concat(self.bindings[name], ","))
    end
    pcall(love.filesystem.write, CFG_FILE, table.concat(lines, "\n") .. "\n")
end

function Input:resetDefaults()
    self.bindings = copyDefaults()
    self:rebuildLookup()
    self:saveConfig()
end

function Input:isBoundDown(name)
    local keys = self.bindings[name]
    local isDown = love.keyboard.isDown
    for i = 1, #keys do
        if isDown(keys[i]) then
            return true
        end
    end
    return false
end

function Input:keypressed(key)
    local btn = self.key_to_btn[key]
    if not btn then return end
    if btn == "SAVE_STATE" or btn == "LOAD_STATE" or btn == "NEXT_SLOT" then
        return
    end

    if btn == "LEFT" or btn == "RIGHT" then
        self.last_h = btn
        self.latched[btn] = true
    elseif btn == "UP" or btn == "DOWN" then
        self.last_v = btn
        self.latched[btn] = true
    elseif btn == "TURBO_A" then
        self.latched.A = true
    elseif btn == "TURBO_B" then
        self.latched.B = true
    else
        self.latched[btn] = true
    end
end

function Input:getMask()
    self.turbo_tick = (self.turbo_tick + 1) % 6
    local turbo_on = (self.turbo_tick < 3)
    local l = self.latched

    local up     = self:isBoundDown("UP")     or l.UP
    local down   = self:isBoundDown("DOWN")   or l.DOWN
    local left   = self:isBoundDown("LEFT")   or l.LEFT
    local right  = self:isBoundDown("RIGHT")  or l.RIGHT
    local b_btn  = self:isBoundDown("B")      or l.B or (turbo_on and self:isBoundDown("TURBO_B"))
    local a_btn  = self:isBoundDown("A")      or l.A or (turbo_on and self:isBoundDown("TURBO_A"))
    local select = self:isBoundDown("SELECT") or l.SELECT
    local start  = self:isBoundDown("START")  or l.START

    self:clearLatch()

    if left and right then
        if self.last_h == "LEFT" then right = false else left = false end
    end
    if up and down then
        if self.last_v == "UP" then down = false else up = false end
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

return Input