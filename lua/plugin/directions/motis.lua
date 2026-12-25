-- MOTIS 2 (Transitous) journey requests and answers: the URL, and the
-- journey out of the JSON as legs in each place's local time. No network
-- here.

local osrm = require "plugin.directions.osrm"
local zone = require "plugin.directions.zone"
local geo = require "ttymap.geo"

local M = {}

M.DEFAULT_URL = "https://api.transitous.org/api/v6/plan"

M.SHORT_WALK = 20  -- metres: a walk shorter than this is no leg of its own

--- The request for a journey leaving now, or at `time` (ISO with its offset).
function M.url(base, from, to, time)
    local url = string.format("%s?fromPlace=%.6f,%.6f&toPlace=%.6f,%.6f", base, from.lat, from.lon, to.lat, to.lon)
    if time then url = url .. "&time=" .. time:gsub("%+", "%%2B") end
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

-- The earliest arrival, then the fewest changes.
local function best(list)
    local pick, pick_end
    for _, it in ipairs(list) do
        local e = type(it) == "table" and zone.epoch(it.endTime or "")
        if e and (not pick or e < pick_end or (e == pick_end and (it.transfers or 0) < (pick.transfers or 0))) then
            pick, pick_end = it, e
        end
    end
    return pick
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

local function sentence(l, dest)
    if l.mode == "WALK" then
        return string.format("Walk %s, %s, to %s", osrm.distance(l.distance), osrm.duration(l.duration),
            l.last and (dest or "the destination") or l.to)
    end
    local way = l.toward ~= "" and (l.name .. " → " .. l.toward) or l.name
    return way .. ", off at " .. l.to
end

--- The journey arriving first: `{ duration, transfers, distance, line,
--- legs, steps, leaves, utc }`, each leg `{ mode, name, named, long,
--- operator, toward, color, from, to, dep, arr, dep_day, arr_day, stops,
--- distance, duration, line, last, lon, lat }` with times as "hh:mm" in
--- the place's zone (UTC when `utc`: no zone files) and days counted from
--- the departure's; or nil and a short reason.
function M.parse(answer, dest)
    if type(answer) ~= "table" then return nil, "unreadable answer" end
    local it = best(type(answer.itineraries) == "table" and answer.itineraries or {})
        or best(type(answer.direct) == "table" and answer.direct or {})
    if not it or type(it.legs) ~= "table" then return nil, "no train or bus journey found" end
    local suffix = common_suffix(it.legs)
    local function stop(p)
        local name = type(p) == "table" and p.name or ""
        if suffix and name:sub(-#suffix) == suffix then name = name:sub(1, -#suffix - 1) end
        return name
    end
    local route = { duration = tonumber(it.duration) or 0, transfers = tonumber(it.transfers) or 0,
                    distance = 0, line = {}, legs = {}, steps = {}, leaves = zone.epoch(it.startTime or "") }
    local day0
    local function clock(iso, p)
        local t = zone.epoch(iso or "")
        if not t then return "", 0 end
        local off = zone.offset(type(p) == "table" and p.tz, t)
        if not off then route.utc, off = true, 0 end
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
                mode = l.mode, name = name or l.agencyName or "", named = name ~= nil,
                long = l.routeLongName or "", operator = l.agencyName or "",
                toward = stop({ name = l.headsign }), color = l.routeColor and ("#" .. l.routeColor) or nil,
                from = stop(l.from), to = stop(l.to), stops = {},
                distance = dist, duration = tonumber(l.duration) or 0, line = pts, last = i == #legs,
                lon = l.from and l.from.lon, lat = l.from and l.from.lat,
            }
            leg.dep, leg.dep_day = clock(l.startTime, l.from)
            leg.arr, leg.arr_day = clock(l.endTime, l.to)
            for _, s in ipairs(type(l.intermediateStops) == "table" and l.intermediateStops or {}) do
                if s.lon and s.lat then leg.stops[#leg.stops + 1] = { s.lon, s.lat } end
            end
            route.legs[#route.legs + 1] = leg
            route.distance = route.distance + dist
            route.steps[#route.steps + 1] = {
                text = sentence(leg, dest), arrow = walk and "·" or "■",
                distance = dist, duration = leg.duration, lon = leg.lon, lat = leg.lat,
                type = "leg", mode = leg.mode, name = leg.name, ref = "",
            }
        end
        for k, p in ipairs(pts) do
            if k > 1 or #route.line == 0 then route.line[#route.line + 1] = p end
        end
    end
    if #route.line < 2 or #route.legs == 0 then return nil, "no train or bus journey found" end
    return route
end

return M
