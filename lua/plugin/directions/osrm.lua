-- OSRM v5 route requests and answers: the URL, the route out of the
-- JSON, and a sentence for each step. No network here.

local M = {}

-- FOSSGIS serves one OSRM per profile, under its own path; the
-- profile segment after /v1/ is ignored there.
M.DEFAULT_URL = "https://routing.openstreetmap.de/routed-{profile}/route/v1/driving/"

M.PROFILES = { "car", "bike", "foot" }

local function coord(p) return string.format("%.6f,%.6f", p.lon, p.lat) end

function M.url(base, profile, from, to)
    local url = base:gsub("{profile}", profile)
    return url .. coord(from) .. ";" .. coord(to) .. "?overview=full&geometries=polyline6&steps=true&alternatives=2"
end

--- Google's encoded polyline with `precision` decimals, as `{ lon, lat }` pairs.
function M.decode(s, precision)
    local factor = 10 ^ (precision or 6)
    local out, i, lat, lon = {}, 1, 0, 0
    local n = #s
    local function next_value()
        local result, shift = 0, 0
        while true do
            local b = s:byte(i) - 63
            i = i + 1
            result = result | ((b & 0x1f) << shift)
            shift = shift + 5
            if b < 0x20 then break end
        end
        if result & 1 ~= 0 then return ~(result >> 1) end
        return result >> 1
    end
    while i <= n do
        lat = lat + next_value()
        lon = lon + next_value()
        out[#out + 1] = { lon / factor, lat / factor }
    end
    return out
end

local TURN = {
    uturn = "Make a U-turn",
    ["sharp right"] = "Turn sharp right",
    right = "Turn right",
    ["slight right"] = "Bear right",
    straight = "Go straight",
    ["slight left"] = "Bear left",
    left = "Turn left",
    ["sharp left"] = "Turn sharp left",
}

local ARROW = {
    uturn = "↶",
    ["sharp right"] = "↱",
    right = "→",
    ["slight right"] = "↗",
    straight = "↑",
    ["slight left"] = "↖",
    left = "←",
    ["sharp left"] = "↰",
}

local function road(step)
    local name = step.name ~= "" and step.name or nil
    local ref = step.ref ~= "" and step.ref:gsub(";%s*", "/") or nil
    if name and ref then return name .. " (" .. ref .. ")" end
    return name or ref
end

local function onto(text, step)
    local r = road(step)
    return r and (text .. " onto " .. r) or text
end

local function side(m)
    if not m then return "" end
    if m:find("left") then return " left" end
    if m:find("right") then return " right" end
    return ""
end

--- A sentence for an OSRM step, after OSRM's own text instructions,
--- shortened; `last` is the destination's name for the arrive step.
function M.sentence(step, dest)
    local man = step.maneuver
    local t, m = man.type, man.modifier
    if t == "depart" then
        local r = road(step)
        return r and ("Head off on " .. r) or "Head off"
    elseif t == "arrive" then
        return "Arrive at " .. (dest or "the destination")
    elseif t == "roundabout" or t == "rotary" or t == "roundabout turn" then
        local exit = man.exit and string.format("take exit %d", man.exit) or "go through"
        return onto("At the roundabout, " .. exit, step)
    elseif t == "exit roundabout" or t == "exit rotary" then
        return onto("Leave the roundabout", step)
    elseif t == "merge" then
        return onto("Merge" .. side(m), step)
    elseif t == "on ramp" then
        return onto("Take the ramp" .. side(m), step)
    elseif t == "off ramp" then
        return onto("Take the exit" .. side(m), step)
    elseif t == "fork" then
        return onto("Keep" .. (side(m) ~= "" and side(m) or " straight") .. " at the fork", step)
    elseif t == "end of road" then
        return onto("At the end of the road, turn" .. side(m), step)
    elseif t == "continue" or t == "new name" or t == "notification" then
        if m and m ~= "straight" and TURN[m] then return onto(TURN[m], step) end
        return onto("Continue", step)
    end
    return onto(TURN[m] or "Continue", step)
end

function M.arrow(step)
    local t = step.maneuver.type
    if t == "depart" then return "●" end
    if t == "arrive" then return "◆" end
    if t:find("round") or t:find("rotary") then return "↻" end
    return ARROW[step.maneuver.modifier] or "↑"
end

-- One route of the answer: `{ distance, duration, line = { {lon, lat}, ... },
-- steps = { { text, arrow, distance, duration, lon, lat, type, exit, mode, name, ref }, ... } }`.
local function build(r, dest)
    local route = {
        distance = tonumber(r.distance) or 0,
        duration = tonumber(r.duration) or 0,
        line = M.decode(r.geometry, 6),
        steps = {},
    }
    for _, leg in ipairs(r.legs or {}) do
        for _, s in ipairs(leg.steps or {}) do
            local loc = s.maneuver and s.maneuver.location
            if type(loc) == "table" then
                s.name = s.name or ""
                s.ref = s.ref or ""
                route.steps[#route.steps + 1] = {
                    text = M.sentence(s, dest),
                    arrow = M.arrow(s),
                    distance = tonumber(s.distance) or 0,
                    duration = tonumber(s.duration) or 0,
                    lon = loc[1],
                    lat = loc[2],
                    type = s.maneuver.type,
                    exit = s.maneuver.exit,
                    mode = s.mode,
                    name = s.name,
                    ref = s.ref,
                }
            end
        end
    end
    return route
end

--- Every route of an OSRM answer as `build` makes it, the best first, each
--- with its `index`, the `count` and the `list`; or nil and a short reason.
function M.parse_all(answer, dest)
    if type(answer) ~= "table" then return nil, "unreadable answer" end
    if answer.code ~= "Ok" then
        if answer.code == "NoRoute" then return nil, "no route between these places" end
        if answer.code == "NoSegment" then return nil, "no road near one of the places" end
        return nil, tostring(answer.message or answer.code or "unknown error")
    end
    local out = {}
    for _, r in ipairs(type(answer.routes) == "table" and answer.routes or {}) do
        if type(r) == "table" and type(r.geometry) == "string" then out[#out + 1] = build(r, dest) end
    end
    if #out == 0 then return nil, "no route between these places" end
    for i, r in ipairs(out) do
        r.index, r.count, r.list = i, #out, out
    end
    return out
end

--- The best route of the answer (`parse_all`'s first), or nil and why.
function M.parse(answer, dest)
    local all, why = M.parse_all(answer, dest)
    return all and all[1], why
end

function M.distance(m)
    if m < 950 then return string.format("%d m", math.floor(m / 10 + 0.5) * 10) end
    if m < 99500 then return string.format("%.1f km", m / 1000) end
    return string.format("%d km", math.floor(m / 1000 + 0.5))
end

function M.duration(s)
    local min = math.floor(s / 60 + 0.5)
    if min < 1 then return "<1 min" end
    if min < 60 then return min .. " min" end
    return string.format("%d h %02d min", min // 60, min % 60)
end

return M
