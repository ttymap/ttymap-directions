-- MOTIS 2 (Transitous) journey requests and answers: the URL, and the
-- journey out of the JSON as legs in each place's local time. No network
-- here.

local osrm = require "plugin.directions.osrm"
local zone = require "plugin.directions.zone"
local geo = require "ttymap.geo"

local M = {}

M.DEFAULT_URL = "https://api.transitous.org/api/v6/plan"

M.SHORT_WALK = 20 -- metres: a walk shorter than this is no leg of its own
M.CHANGE = 5 * 60 -- seconds a change weighs, as if it arrived that much later
-- Seconds a journey on a train with a fare of its own must gain to be
-- chosen: the Yamabiko to Ueno gains 11 minutes, the Nozomi to Osaka
-- has nothing beside it.
M.PAID_MARGIN = 15 * 60

-- What MOTIS rides for train only and bus only. RAIL is every train up to
-- the subway; monorails are OTHER there, and trams and funiculars are
-- called trains too. Ferries, planes and aerial lifts only with both.
M.MODES = { train = "RAIL,TRAM,FUNICULAR,OTHER", bus = "BUS,COACH" }

--- The request for a journey leaving now, or at `time` (ISO with its
--- offset), by `kind` ("train" or "bus", nil for both).
function M.url(base, from, to, time, kind)
    local url = string.format("%s?fromPlace=%.6f,%.6f&toPlace=%.6f,%.6f", base, from.lat, from.lon, to.lat, to.lon)
    if time then url = url .. "&time=" .. time:gsub("%+", "%%2B") end
    if M.MODES[kind] then url = url .. "&transitModes=" .. M.MODES[kind] end
    return url
end

-- A name that is only the trip's own number (Japan Rail's feed gives one
-- route per trip, named by its id) says nothing about the line.
local function trip_number(l, n)
    if n == (l.tripShortName or "") then return true end
    local id = l.tripId or ""
    return #id > #n and id:sub(-#n - 1) == "_" .. n
end

local function line_name(l)
    for _, n in ipairs({ l.routeShortName or "", l.routeLongName or "", l.displayName or "" }) do
        if n ~= "" then
            if trip_number(l, n) then return nil end
            return n
        end
    end
end

local function points(l)
    if type(l.legGeometry) ~= "table" or type(l.legGeometry.points) ~= "string" then return {} end
    return osrm.decode(l.legGeometry.points, l.legGeometry.precision or 6)
end

local function length(pts)
    local d = 0
    for k = 2, #pts do
        local a, b = pts[k - 1], pts[k]
        d = d + geo.distance({ lon = a[1], lat = a[2] }, { lon = b[1], lat = b[2] })
    end
    return d
end

local FARE_MODES = { HIGHSPEED_RAIL = true, LONG_DISTANCE = true, NIGHT_RAIL = true }

-- A leg on a train with a fare of its own, as far as the answer tells:
-- its mode, a fare in its name (the Tokyo feed's 有料特急, "Toll"), or a
-- train's own name and number (りょうもう 17号, サンダーバード4号). A
-- plain 特急 is not one: Keio's and Keisei's are free.
local function paid_leg(l)
    if l.mode == "WALK" then return false end
    if FARE_MODES[l.mode] then return true end
    for _, k in ipairs({ "routeShortName", "routeLongName", "tripShortName", "displayName", "headsign" }) do
        local v = l[k]
        if type(v) == "string" and (v:find("有料", 1, true) or v:find("Toll", 1, true) or v:find("%d号")) then
            return true
        end
    end
    return false
end

--- Whether a journey rides a train with a fare of its own.
function M.paid(it)
    for _, l in ipairs(type(it.legs) == "table" and it.legs or {}) do
        if type(l) == "table" and paid_leg(l) then return true end
    end
    return false
end

local function score(it)
    local e = zone.epoch(it.endTime or "")
    if not e then return nil end
    return e + M.CHANGE * (tonumber(it.transfers) or 0) + (M.paid(it) and M.PAID_MARGIN or 0)
end

--- The journeys of `list` with an arrival, best first: the smallest
--- arrival + CHANGE a change (+ PAID_MARGIN for a fare of its own); at
--- the same score the later departure.
function M.order(list)
    local out = {}
    for i, it in ipairs(list) do
        local sc = type(it) == "table" and score(it)
        if sc then out[#out + 1] = { it = it, score = sc, dep = zone.epoch(it.startTime or "") or 0, i = i } end
    end
    table.sort(out, function(a, b)
        if a.score ~= b.score then return a.score < b.score end
        if a.dep ~= b.dep then return a.dep > b.dep end
        return a.i < b.i
    end)
    for i, o in ipairs(out) do
        out[i] = o.it
    end
    return out
end

-- " (Berlin)" when every stop of the journey ends with it.
local function common_suffix(legs)
    local suffix
    for _, l in ipairs(legs) do
        for _, p in ipairs({ l.from, l.to }) do
            local name = type(p) == "table" and p.name
            if name and name ~= "START" and name ~= "END" then
                local s = name:match("( %([^()]+%))$")
                if not s or (suffix and s ~= suffix) then return nil end
                suffix = s
            end
        end
    end
    return suffix
end

-- The lines a journey rides and where each boards and leaves.
local function rides_key(it)
    local out = {}
    for _, l in ipairs(it.legs) do
        if type(l) == "table" and l.mode ~= "WALK" then
            out[#out + 1] = table.concat(
                { line_name(l) or l.agencyName or "", l.from and l.from.name or "", l.to and l.to.name or "" },
                ">"
            )
        end
    end
    return table.concat(out, "|")
end

local function sentence(l, dest)
    if l.mode == "WALK" then
        return string.format(
            "Walk %s, %s, to %s",
            osrm.distance(l.distance),
            osrm.duration(l.duration),
            l.last and (dest or "the destination") or l.to
        )
    end
    local way = l.toward ~= "" and (l.name .. " → " .. l.toward) or l.name
    return way .. ", off at " .. l.to
end

-- One journey as `{ duration, transfers, distance, line, legs, steps,
-- leaves, utc }`, each leg `{ mode, name, named, long, operator, toward,
-- color, from, to, dep, arr, dep_day, arr_day, stops, distance, duration,
-- line, last, lon, lat }` with times as "hh:mm" in the place's zone (UTC
-- when `utc`: no zone files) and days counted from the departure's; nil
-- when it has no line to draw.
local function build(it, dest)
    local suffix = common_suffix(it.legs)
    local function stop(p)
        local name = type(p) == "table" and p.name or ""
        if suffix and name:sub(-#suffix) == suffix then name = name:sub(1, -#suffix - 1) end
        return name
    end
    local route = {
        duration = tonumber(it.duration) or 0,
        transfers = tonumber(it.transfers) or 0,
        distance = 0,
        line = {},
        legs = {},
        steps = {},
        leaves = zone.epoch(it.startTime or ""),
    }
    local day0
    local function clock(iso, p)
        local t = zone.epoch(iso or "")
        if not t then return "", 0 end
        local off = zone.offset(type(p) == "table" and p.tz, t)
        if not off then
            route.utc, off = true, 0
        end
        local day = (t + off) // 86400
        day0 = day0 or day
        return os.date("!%H:%M", t + off), day - day0
    end
    local legs = it.legs
    for i, l in ipairs(legs) do
        local pts = points(l)
        local dist = tonumber(l.distance) or length(pts)
        local walk = l.mode == "WALK"
        if not walk or dist >= M.SHORT_WALK or #legs == 1 then
            local name = not walk and line_name(l)
            local leg = {
                mode = l.mode,
                name = name or l.agencyName or "",
                named = name ~= nil,
                long = l.routeLongName or "",
                operator = l.agencyName or "",
                toward = stop({ name = l.headsign }),
                color = l.routeColor and ("#" .. l.routeColor) or nil,
                from = stop(l.from),
                to = stop(l.to),
                stops = {},
                distance = dist,
                duration = tonumber(l.duration) or 0,
                line = pts,
                last = i == #legs,
                lon = l.from and l.from.lon,
                lat = l.from and l.from.lat,
            }
            leg.dep, leg.dep_day = clock(l.startTime, l.from)
            leg.arr, leg.arr_day = clock(l.endTime, l.to)
            for _, s in ipairs(type(l.intermediateStops) == "table" and l.intermediateStops or {}) do
                if s.lon and s.lat then leg.stops[#leg.stops + 1] = { s.lon, s.lat } end
            end
            route.legs[#route.legs + 1] = leg
            route.distance = route.distance + dist
            route.steps[#route.steps + 1] = {
                text = sentence(leg, dest),
                arrow = walk and "·" or "■",
                distance = dist,
                duration = leg.duration,
                lon = leg.lon,
                lat = leg.lat,
                type = "leg",
                mode = leg.mode,
                name = leg.name,
                ref = "",
            }
        end
        for k, p in ipairs(pts) do
            if k > 1 or #route.line == 0 then route.line[#route.line + 1] = p end
        end
    end
    if #route.line < 2 or #route.legs == 0 then return nil end
    return route
end

--- Every journey of the answer as `build` makes it, best first (`order`),
--- each with its `index` and the `count`: a journey riding the same lines
--- between the same stops as a better one, only later, is left out, but
--- not those of the best one, so its later trains stay a key away. A
--- walk alone when there is no ride. Or nil and a short reason.
function M.parse_all(answer, dest)
    if type(answer) ~= "table" then return nil, "unreadable answer" end
    local list = M.order(type(answer.itineraries) == "table" and answer.itineraries or {})
    if #list == 0 then list = M.order(type(answer.direct) == "table" and answer.direct or {}) end
    local out, seen, first = {}, {}, nil
    for _, it in ipairs(list) do
        if type(it.legs) == "table" then
            local key = rides_key(it)
            if not seen[key] or key == first then
                local r = build(it, dest)
                if r then
                    seen[key] = true
                    first = first or key
                    out[#out + 1] = r
                end
            end
        end
    end
    if #out == 0 then return nil, "no train or bus journey found" end
    for i, r in ipairs(out) do
        r.index, r.count, r.list = i, #out, out
    end
    return out
end

--- The best journey of the answer (`parse_all`'s first), or nil and why.
function M.parse(answer, dest)
    local all, why = M.parse_all(answer, dest)
    return all and all[1], why
end

return M
