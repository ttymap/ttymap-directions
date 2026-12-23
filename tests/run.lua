-- Tests for the parts that need no network or map, on saved OSRM
-- answers: run with
--   DIRECTIONS_ROOT=<repo> ttymap --headless -c 'dofile(os.getenv("DIRECTIONS_ROOT") .. "/tests/run.lua")'
-- It exits 0 when all pass.

local root = assert(os.getenv("DIRECTIONS_ROOT"), "set DIRECTIONS_ROOT to the repository")
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
local osrm = require "plugin.directions.osrm"
local line = require "plugin.directions.line"
local geo = require "ttymap.geo"

local failed, passed = 0, 0
local function check(name, ok, detail)
    if ok then passed = passed + 1 else
        failed = failed + 1
        io.stderr:write("FAIL " .. name .. (detail and (": " .. tostring(detail)) or "") .. "\n")
    end
end

local function load(name)
    local f = assert(io.open(root .. "/tests/fixtures/" .. name))
    local s = f:read("a")
    f:close()
    return assert(ttymap.json.parse(s))
end

-- Polyline decoding, from Google's documented example (precision 5).
local pts = osrm.decode("_p~iF~ps|U_ulLnnqC_mqNvxq`@", 5)
check("decode count", #pts == 3, #pts)
check("decode first", math.abs(pts[1][1] + 120.2) < 1e-9 and math.abs(pts[1][2] - 38.5) < 1e-9)
check("decode last", math.abs(pts[3][1] + 126.453) < 1e-9 and math.abs(pts[3][2] - 43.252) < 1e-9)

local r = assert(osrm.parse(load("foot-tokyo-skytree.json"), "Tokyo Skytree"))
check("foot distance", math.floor(r.distance + 0.5) == 5672, r.distance)
check("foot steps", #r.steps == 45, #r.steps)
check("foot depart", r.steps[1].text:find("^Head off") ~= nil, r.steps[1].text)
check("foot arrive", r.steps[#r.steps].text == "Arrive at Tokyo Skytree", r.steps[#r.steps].text)
check("foot line starts at depart",
    math.abs(r.line[1][1] - r.steps[1].lon) < 1e-5 and math.abs(r.line[1][2] - r.steps[1].lat) < 1e-5)

local long = assert(osrm.parse(load("car-tokyo-nagoya.json"), "Nagoya"))
check("long distance", math.floor(long.distance + 0.5) == 346620, long.distance)
check("long points", #long.line == 4395, #long.line)
local cum = line.cumulative(long.line, geo.distance)
check("long length within 1% of OSRM's", math.abs(cum[#cum] - long.distance) / long.distance < 0.01, cum[#cum])
local lod = line.levels(long.line)
local coarse = lod:get(line.level_for(1200))
check("long simplified at zoom 7", #coarse < 400 and #coarse > 20, #coarse)
check("simplified keeps ends", coarse[1] == long.line[1] and coarse[#coarse] == long.line[#long.line])
local runs = line.chunks(long.line, 64)
local n = 0
for _, c in ipairs(runs) do n = n + #c.pts - 1 end
check("chunks cover the line", n == #long.line - 1, n)

local car = assert(osrm.parse(load("car-tokyo-skytree.json"), "Tokyo Skytree"))
check("ref separator", car.steps[2].text:find("1/20", 1, true) ~= nil, car.steps[2].text)

local bike = assert(osrm.parse(load("bike-amsterdam.json"), "Vondelpark"))
check("bike Damrak", (function()
    for _, s in ipairs(bike.steps) do if s.text == "Turn left onto Damrak" then return true end end
end)())

local none, why = osrm.parse(load("no-route.json"))
check("no route", none == nil and why == "no route between these places", why)

check("distance format", osrm.distance(5672) == "5.7 km" and osrm.distance(346620) == "347 km"
    and osrm.distance(44) == "40 m", osrm.distance(44))
check("duration format", osrm.duration(4537) == "1 h 16 min" and osrm.duration(491) == "8 min"
    and osrm.duration(20) == "<1 min", osrm.duration(4537))

local fit = line.fit(line.box(long.line), 200, 67, 0.85)
check("fit zoom", fit.zoom > 6 and fit.zoom < 8.5, fit.zoom)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
