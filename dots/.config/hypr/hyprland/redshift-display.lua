-- Bridge between the shared backend and the loaded Hyprland Lua configuration.
local display = { api = 1 }
local register_monitor = hl.monitor
local selectors = {}
local saved_rules = {}

local function entries()
    return hl.get_monitors({ all = true })
end

local function base_rule(mon)
    for index = #selectors, 1, -1 do
        local selector = selectors[index]
        local desc = selector:match("^desc:(.+)$")
        if selector == mon.name or (desc and
            (mon.description:sub(1, #desc) == desc or (mon.full_description or ""):sub(1, #desc) == desc)) then
            return saved_rules[selector]
        end
    end
    return saved_rules[""] or {}
end

-- Capture rules while the normal files load, including custom and nwg-displays
-- rules. Retain inherited color, VRR, reserved areas and ICC fields.
function display.capture()
    hl.monitor = function(rule)
        register_monitor(rule)
        if type(rule) ~= "table" or type(rule.output) ~= "string" then return end
        local selector = rule.output
        local known = saved_rules[selector] or {}
        for key, value in pairs(rule) do
            known[key] = value
        end
        saved_rules[selector] = known
        for index = #selectors, 1, -1 do
            if selectors[index] == selector then
                table.remove(selectors, index)
                break
            end
        end
        if selector ~= "" then table.insert(selectors, selector) end
    end
end

function display.apply(rules)
    local connected = {}
    for _, mon in ipairs(entries()) do
        connected[mon.name] = mon
    end
    for _, rule in ipairs(rules) do
        if connected[rule.output] then
            local fields = {}
            for key, value in pairs(base_rule(connected[rule.output])) do
                fields[key] = value
            end
            for key, value in pairs(rule) do
                fields[key] = value
            end
            register_monitor(fields)
        end
    end
end

function display.positions()
    local lines = {}
    for _, mon in ipairs(entries()) do
        local position = base_rule(mon).position
        if type(position) == "string" and position:match("^-?%d+x-?%d+$") then
            table.insert(lines, mon.name .. " " .. position:gsub("x", " "))
        end
    end
    return table.concat(lines, "\n")
end

local function connector(value)
    return value and #value <= 64 and value:match("^[A-Za-z0-9][A-Za-z0-9_.%-]*$")
end

local function range(value, minimum, maximum)
    local number = tonumber(value)
    return number and number >= minimum and number <= maximum
end

local function overlay_rules(path)
    -- The private runtime file may be corrupt. On Linux, opening a FIFO
    -- read/write does not wait for a peer, and seeking rejects it before reading.
    local file = io.open(path, "r+")
    if not file then return end
    local size = file:seek("end")
    if not size or size < 2 or size > 32768 or not file:seek("set", 0) then
        file:close()
        return
    end
    local raw = file:read(size)
    file:close()
    if not raw or #raw > 32768 or raw:sub(1, 2) ~= "1\n" then return end
    local connected, parsed, rules = {}, {}, {}
    for _, mon in ipairs(entries()) do connected[mon.name] = mon end
    local usable = false
    for line in raw:sub(3):gmatch("[^\n]+") do
        local name, on, mirror, width, height, hz, scale, transform, x, y = line:match(
            "^(%S+) ([01]) (%S+) (%d+) (%d+) (%d+%.%d+) (%d+%.%d+) (%d+) (-?%d+) (-?%d+)$")
        if not name then
            name = line:match("^(%S+) 0 %- 0 0 0 0 0 0 0$")
            if not name then return end
            on, mirror = "0", "-"
        end
        if not connector(name) or parsed[name] then return end
        local mon = connected[name]
        local disabled = on == "0"
        -- Only replay already-active geometry during a reload. Any physical
        -- change goes through the backend's staged, verified recovery.
        if not mon or mon.enabled == disabled then return end
        local rule = { output = name, disabled = disabled, mirror = "" }
        if not disabled then
            if not (range(width, 1, 32768) and range(height, 1, 32768) and range(hz, 1, 2000)
                and range(scale, 0.25, 16) and range(transform, 0, 7)
                and range(x, -262144, 262144) and range(y, -262144, 262144)) then return end
            if mon.size.width ~= tonumber(width) or mon.size.height ~= tonumber(height)
                or mon.transform ~= tonumber(transform) or math.abs(mon.scale - tonumber(scale)) > 0.001
                or math.abs(mon.refresh_rate - tonumber(hz)) > 0.1 or mon.is_mirror ~= (mirror ~= "-") then return end
            if mirror ~= "-" then
                if not connector(mirror) or mirror == name then return end
                local source = connected[mirror]
                if not source or not source.enabled or source.is_mirror then return end
                local matches = false
                for _, sink in ipairs(source.mirrors) do
                    if sink.name == name then matches = true end
                end
                if not matches then return end
                rule.mirror = mirror
            else
                if mon.x ~= tonumber(x) or mon.y ~= tonumber(y) then return end
                usable = true
            end
            rule.mode = width .. "x" .. height .. "@" .. hz
            rule.scale = tonumber(scale)
            rule.transform = tonumber(transform)
            rule.position = x .. "x" .. y
        end
        parsed[name] = true
        table.insert(rules, rule)
    end
    if usable then return rules end
end

local command = [["${XDG_BIN_HOME:-$HOME/.local/bin}/redshift-display"]]

function display.cycle()
    -- A Super chord must not also toggle end-4's search when Super is released.
    hl.dispatch(hl.dsp.global("quickshell:searchToggleReleaseInterrupt"))
    hl.exec_cmd(command .. " --cycle")
end

function display.safe()
    hl.exec_cmd(command .. " --safe")
end

local debounce, deadline_timer, runtime_dir
local reload_queued = false

local function schedule(reload)
    reload_queued = reload_queued or reload
    if debounce then
        debounce:set_timeout(180)
        return
    end
    debounce = hl.timer(function()
        debounce = nil
        local event = reload_queued and "reload" or "hotplug"
        reload_queued = false
        hl.exec_cmd(command .. " --event " .. event)
    end, { timeout = 180, type = "oneshot" })
end

function display.arm(timeout)
    if deadline_timer then
        deadline_timer:set_timeout(timeout)
        return
    end
    deadline_timer = hl.timer(function()
        deadline_timer = nil
        hl.exec_cmd(command .. " --event deadline")
    end, { timeout = timeout, type = "oneshot" })
end

function display.setup()
    hl.monitor = register_monitor
    _G.RedshiftDisplay = display

    local runtime = os.getenv("XDG_RUNTIME_DIR")
    local instance = os.getenv("HYPRLAND_INSTANCE_SIGNATURE")
    if runtime and runtime:sub(1, 1) == "/" and instance and #instance <= 116
        and instance:match("^[A-Za-z0-9][A-Za-z0-9_.%-]*$") then
        runtime_dir = runtime .. "/redshift-display/" .. instance
        local rules = overlay_rules(runtime_dir .. "/rules.tsv")
        if rules then display.apply(rules) end
    end

    hl.on("monitor.added", function() schedule(false) end)
    hl.on("monitor.removed", function() schedule(false) end)
    hl.on("monitor.layout_changed", function() schedule(false) end)
    hl.on("config.reloaded", function() schedule(true) end)
    hl.on("hyprland.start", function() schedule(true) end)
end

return display
