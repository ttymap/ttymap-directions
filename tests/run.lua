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

-- Stations: a query that names one also asks Photon for railway stations,
-- and the station itself comes first. Saved answers in fixtures/search.
local places = require "plugin.directions.places"
check("station word ja", places.station_like("東京駅"))
check("station word en", places.station_like("Nagoya Station") and places.station_like("Berlin Hbf"))
check("not a station", not places.station_like("Tokyo Skytree") and not places.station_like("Kamakura"))
check("station query", places.station_query("東京駅") == "東京" and places.station_query("Tokyo Station") == "Tokyo",
    places.station_query("Tokyo Station"))
check("station name", places.station_name("東京") == "東京駅" and places.station_name("Tōkyō") == "Tōkyō Station"
    and places.station_name("Gare du Nord") == "Gare du Nord"
    and places.station_name("Amsterdam Centraal") == "Amsterdam Centraal")

local function rows(slug)
    local t = load("search/" .. slug .. ".json")
    local found = {}
    for _, c in ipairs(t.found or {}) do found[#found + 1] = { name = c.name, lon = c.lon, lat = c.lat, kind = c.type } end
    if type(t.stations) ~= "string" or t.stations == "" then return found, found end
    local out, all = places.rank(places.parse_stations(ttymap.json.parse(t.stations)), found, t.query)
    return out, found, all
end

-- Where each station is, within 600 m of its first row.
local STATIONS = {
    ["tokyo-ja"] = { 139.7671, 35.6812 }, ["tokyo-en"] = { 139.7671, 35.6812 },
    ["nagoya-ja"] = { 136.8816, 35.1709 }, ["nagoya-en"] = { 136.8816, 35.1709 },
    ["shinjuku-ja"] = { 139.7006, 35.6896 }, ["osaka-ja"] = { 135.4959, 34.7025 },
    ["kyoto-ja"] = { 135.7588, 34.9858 }, ["hakata-ja"] = { 130.4207, 33.5897 },
    ["sapporo-ja"] = { 141.3508, 43.0686 }, ["sendai-ja"] = { 140.8824, 38.2601 },
    ["berlin"] = { 13.3695, 52.5251 }, ["gare-du-nord"] = { 2.3553, 48.8809 },
    ["grand-central"] = { -73.9772, 40.7527 }, ["kings-cross"] = { -0.1238, 51.5320 },
    ["amsterdam"] = { 4.9003, 52.3789 },
}
for slug, at in pairs(STATIONS) do
    local out, found, all = rows(slug)
    local first = out[1]
    local d = first and geo.distance(first, { lon = at[1], lat = at[2] })
    check("station first: " .. slug, first and first.kind == "station" and d < 600,
        first and (first.name .. " " .. tostring(first.kind) .. " " .. math.floor(d or -1) .. " m"))
    -- Nothing the world search found is lost: every hit is a row or folded into one.
    local n = 0
    for _, r in ipairs(out) do n = n + 1 + (r.more or 0) end
    check("every hit kept: " .. slug, all == nil or n == #all, n .. " of " .. (all and #all or 0))
end

-- Ordinary places: the rows are the world search's, in its order.
for _, slug in ipairs({ "skytree-en", "skytree-ja", "museum-ja", "museum-en", "town", "address-ja", "address-en" }) do
    local out, found = rows(slug)
    local same = #out == #found
    for i = 1, #out do same = same and out[i].name == found[i].name end
    check("ordinary unchanged: " .. slug, same and #out > 0, #out)
end

-- The flight: longer routes take longer but not many minutes; it starts
-- and ends at rest; the camera turns no faster than its rate.
local flight = require "plugin.directions.flight"
local T1, T6, T30, T350 = flight.seconds(1), flight.seconds(6), flight.seconds(30), flight.seconds(350)
check("flight seconds", T1 > 20 and T1 < 25 and T6 < 40 and T30 < 55 and T350 < 90
    and T1 < T6 and T6 < T30 and T30 < T350, string.format("%.1f %.1f %.1f %.1f", T1, T6, T30, T350))
check("flight ends", flight.position(0, 30, 1000) == 0 and math.abs(flight.position(30, 30, 1000) - 1000) < 1e-9
    and flight.position(40, 30, 1000) == 1000)
local last, steady = -1, true
for i = 0, 300 do
    local p = flight.position(i / 10, 30, 1000)
    steady = steady and p >= last
    last = p
end
check("flight never goes back", steady)
check("flight slow at ends", flight.position(0.3, 30, 1000) < 2 and 1000 - flight.position(29.7, 30, 1000) < 2)
check("turn limited", flight.turn(350, 20, 45, 0.1) == (350 + 4.5) % 360 and flight.turn(10, 12, 45, 0.1) == 12)
check("zoom by speed", math.abs(flight.zoom(40, 35, 15, 8, 17) - flight.zoom(400, 35, 15, 8, 17) - math.log(10, 2)) < 1e-9)


-- The search box: rows use its width, and a station query splits into
-- stations and one row for everything else.
local entry = require "plugin.directions.entry"
local fmt = require "ttymap.fmt"
check("box cols 240", entry.label_cols(240) == 139, entry.label_cols(240))
check("box cols 80", entry.label_cols(80) == 32, entry.label_cols(80))
local long = "東京駅(改札外), Marunouchi 1, Marunouchi, Chiyoda, Tokyo, 100-0005, Japan"
local l32 = entry.label(long, 32)
check("label fits", fmt.width(l32) <= 32, l32)
check("label keeps address", l32:find("Marunouchi 1", 1, true) ~= nil, l32)
check("label drops postcode", not entry.label(long, 200):find("100-0005", 1, true), entry.label(long, 200))
check("label whole when room", entry.label(long, 200) == "東京駅(改札外), Marunouchi 1, Marunouchi, Chiyoda, Tokyo, Japan",
    entry.label(long, 200))
local it = entry.item({ name = long, lon = 139.767, lat = 35.681, kind = "footway" }, 80, { lon = 139.767, lat = 35.681 })
check("row fits with kind", fmt.width(it.label) + 2 + fmt.width(it.kind) <= 32 and it.kind == "footway", it.label)
check("narrow", #entry.narrow({ { name = "Yurakucho" }, { name = "Tokyo" } }, "YURA") == 1)

do
    local out, found, all = rows("tokyo-ja")
    local stations, rest = entry.split(out, all, { { name = "東京駅", kind = "entrance" } })
    check("split stations only", #stations > 0 and (function()
        for _, c in ipairs(stations) do if c.kind ~= "station" then return false end end
        return true end)(), #stations)
    local seen = {}
    for _, c in ipairs(rest) do seen[c] = true end
    local missing = 0
    for _, c in ipairs(all) do
        local shown = false
        for _, s in ipairs(stations) do if s.src == c then shown = true end end
        if not shown and not seen[c] then missing = missing + 1 end
    end
    check("split loses nothing", missing == 0, missing)
    check("split first is the station", stations[1].short == "Tōkyō Station", stations[1].short)
end
do
    local out = rows("museum-en")
    check("no split without a station", entry.split(out, nil, {}) == nil)
end


-- The box's "Map center" row is the center as it is now, typed in or
-- not; "Choose on the map" is offered beside it and where a search
-- finds nothing or fails, and gives the box it was chosen in.
do
    local cam, names = { lon = 139.7671, lat = 35.6812 }, { "Map center, Marunouchi" }
    local chose
    local ctx = {
        label = "From",
        quick = function()
            return { { name = names[1], short = "Map center", lon = cam.lon, lat = cam.lat, kind = "center" } }
        end,
        screen = function() return {} end,
        cols = function() return 80 end,
        center = function() return cam end,
        pick = function(c) return { picked = c } end,
        back = function() return nil end,
        choose = function(spec) chose = spec; return { close = true } end,
    }
    local function labels(b)
        local t = {}
        for i, it in ipairs(b.items()) do t[i] = it.label end
        return t
    end
    local box = entry.typing(ctx)
    box.filter("")
    labels(box)
    cam, names[1] = { lon = 139.7745, lat = 35.6987 }, "Map center, Akihabara"
    local now = labels(box)
    check("center row follows the map", now[1] == "Map center, Akihabara", now[1])
    local got = box.execute(1).picked
    check("Enter takes the center as it is now", got.lon == 139.7745 and got.lat == 35.6987, got.lon)
    check("choose row beside the center", now[2] == "Choose on the map", now[2])
    chose = nil
    local action = box.execute(2)
    check("choose row gives its box", chose == box and action.close, tostring(chose))

    box.filter("map")
    labels(box)
    cam, names[1] = { lon = 139.7006, lat = 35.6896 }, "Map center, Shinjuku"
    now = labels(box)
    check("typed: center row follows the map", now[2] == "Map center, Shinjuku", now[2])
    got = box.execute(2).picked
    check("typed: Enter takes the center as it is now", got.lon == 139.7006, got.lon)
    check("typed: choose row kept", now[3] == "Choose on the map", now[3])

    local start = places.start
    for _, answer in ipairs({ { {}, {} }, { nil, "timeout" } }) do
        places.start = function()
            return { try_take = function() return answer[1], answer[2] end }
        end
        local results = box.execute(1).switch
        local rows = labels(results)
        check("no result: choose row offered", #rows == 2 and rows[2] == "Choose on the map", rows[1])
        chose = nil
        results.execute(2)
        check("no result: choose row gives its box", chose == results)
    end
    places.start = start
end

-- Choosing on the map: the box goes away, Enter and Esc become the
-- plugin's until one is pressed, Enter takes the center, Esc opens the
-- box again with From kept. `f` and `t` lead there too.
do
    local d = require "plugin.directions"
    d.setup({})
    local real = { open = ttymap.palette.open, bind = ttymap.register_keybind,
        camera = ttymap.map.camera, fetch = ttymap.http.fetch, on_tick = ttymap.on_tick }
    local tick
    ttymap.on_tick = function(fn) tick = fn; return { remove = function() end } end
    local opened, keys, live, fetched = nil, {}, 0, {}
    local cam = { lon = 139.7671, lat = 35.6812, zoom = 15 }
    ttymap.palette.open = function(spec) opened = spec end
    ttymap.register_keybind = function(spec)
        local h = real.bind(spec)
        keys[spec.key] = spec.invoke
        live = live + 1
        return { remove = function() keys[spec.key] = nil; live = live - 1; h:remove() end }
    end
    ttymap.map.camera = function() return cam end
    ttymap.http.fetch = function(url)
        fetched[#fetched + 1] = url
        return { try_take = function() return nil end, cancel = function() end }
    end
    -- A frame of 80x24 that records what is drawn; the center is at 40, 12.
    local drawn
    local frame = {
        area_width = function() return 80 end, area_height = function() return 24 end,
        labels = function() return {} end, camera = function() return cam end,
        place = function() return nil end, text_anchored = function() end,
        project = function(_, lon, lat)
            if lon == cam.lon and lat == cam.lat then return 40, 12 end
        end,
        text_at = function(_, c, r, t, _, o) drawn[#drawn + 1] = { c = c, r = r, t = t, solid = o and o.reverse } end,
    }
    local function cross()
        drawn = {}
        tick(frame, 0)
        local cells = {}
        for _, d in ipairs(drawn) do
            if d.solid and d.t:match("^ +$") then cells[#cells + 1] = d end
        end
        return cells
    end
    -- Arms two cells wide and one row high that touch the center cell, which alone stays open.
    local function on_center(cells)
        local want = { ["38,12"] = true, ["39,12"] = true, ["41,12"] = true, ["42,12"] = true,
            ["40,11"] = true, ["40,13"] = true }
        local n = 0
        for _, d in ipairs(cells) do
            for i = 0, #d.t - 1 do
                if not want[(d.c + i) .. "," .. d.r] then return false end
                n = n + 1
            end
        end
        return n == 6
    end
    local function row(spec, label)
        for i, it in ipairs(spec.items()) do
            if it.label:find(label, 1, true) then return i end
        end
    end

    d.open()
    local from_box = opened
    from_box.filter("")
    check("box: From offers choosing", row(from_box, "Choose on the map") == 2)
    local action = from_box.execute(2)
    check("choosing From: box closes", action.close and d.state().choosing == "From" and not d.state().boxing)
    check("choosing: Enter and Esc taken", keys.Enter and keys.Esc and live == 2, live)
    check("choosing: the cross is on the center", on_center(cross()), #cross())
    local fits = true
    for _, l in ipairs(drawn) do
        if not l.solid and (l.c < 0 or l.c + fmt.width(l.t) > 80 - 16) then fits = false end
    end
    check("choosing: the box fits 80 columns beside the compass", #drawn > #entry.CROSS and fits)
    keys.Esc()
    check("Esc: back to the From box", opened == from_box and d.state().choosing == nil and live == 0)
    check("Esc: the cross is gone", #cross() == 0)

    local to_box = from_box.execute(1).switch
    check("From from the center", to_box and to_box.prompt == "To: ", to_box and to_box.prompt)
    to_box.filter("")
    to_box.execute(row(to_box, "Choose on the map"))
    check("choosing To", d.state().choosing == "To")
    keys.Esc()
    check("Esc: back to the To box", opened == to_box and d.state().ends.from == nil)
    to_box.execute(row(to_box, "Choose on the map"))
    cam = { lon = 139.8107, lat = 35.7101, zoom = 15 }
    keys.Enter()
    local st = d.state()
    check("Enter: To is the center now, From kept", st.ends.to and st.ends.to.lon == 139.8107
        and st.ends.from and st.ends.from.lon == 139.7671 and live == 0 and st.choosing == nil)
    check("Enter: the cross is gone", #cross() == 0)
    check("Enter: the route is asked for once", #fetched == 1
        and fetched[1]:find("139.7671", 1, true) and fetched[1]:find("139.8107", 1, true), fetched[1])

    for _, k in ipairs({ "f", "t" }) do
        opened = nil
        d.handle_key({ code = "Char", char = k })
        opened.filter("")
        opened.execute(row(opened, "Choose on the map"))
        check("window " .. k .. " leads to choosing", d.state().choosing == (k == "f" and "From" or "To"))
        keys.Esc()
        opened.cancel()
    end

    d.clear()
    ttymap.palette.open, ttymap.register_keybind = real.open, real.bind
    ttymap.map.camera, ttymap.http.fetch, ttymap.on_tick = real.camera, real.fetch, real.on_tick
end

-- The side window: one line per turn,
-- short nameless turns on foot sharing a row, and what gives way.
local panel = require "plugin.directions.panel"
check("road name without numbers", panel.road({ name = "日比谷通り", ref = "1; 20" }) == "日比谷通り")
check("road number alone", panel.road({ name = "", ref = "19; 22" }) == "19/22")
check("roundabout word", panel.kind({ type = "roundabout", exit = 2 }) == "exit 2")
check("ferry word", panel.kind({ type = "notification", mode = "ferry" }) == "ferry")
check("ramp word", panel.kind({ type = "off ramp" }) == "off ramp")

local function covers(rows, n)
    local next_step = 1
    for _, row in ipairs(rows) do
        if row.a ~= next_step or row.b < row.a then return false end
        next_step = row.b + 1
    end
    return next_step == n + 1
end
local walk = assert(osrm.parse(load("foot-tokyo-skytree.json"), "Tokyo Skytree"))
local walk_rows = panel.turn_rows(walk.steps, "Tokyo Skytree", true)
check("walk folds 45 turns into 26 rows", #walk_rows == 26, #walk_rows)
check("walk rows cover every turn once", covers(walk_rows, #walk.steps))
check("walk ends at the destination", walk_rows[#walk_rows].label == "Tokyo Skytree")
local nagoya = assert(osrm.parse(load("car-tokyo-nagoya.json"), "Nagoya"))
local car_rows = panel.turn_rows(nagoya.steps, "Nagoya", false)
check("car rows not folded", #car_rows == #nagoya.steps, #car_rows)

local function text(item)
    local t = {}
    for _, sp in ipairs(item[1]) do t[#t + 1] = sp.text end
    return table.concat(t)
end
local fmt = require "ttymap.fmt"
local function fits(items, width, rows)
    if #items > rows then return false, #items end
    for _, it in ipairs(items) do
        if #it ~= 1 or fmt.width(text(it)) > width then return false, text(it) end
    end
    return true
end
local ends_ = { from = { name = "Tōkyō Station" }, to = { name = "Nagoya Station" } }
for _, size in ipairs({ { 38, 7 }, { 38, 31 }, { 60, 50 } }) do
    local w, h = size[1], size[2]
    local all_ok, seen = true, true
    for step = 0, #nagoya.steps do
        local items, sel = panel.lines({ from = ends_.from, to = ends_.to, route = nagoya, step = step,
            profile = "car", profile_name = "car" }, w, h)
        local ok, why = fits(items, w, h)
        if not ok then all_ok = false; check("fits " .. w .. "x" .. h .. " step " .. step, false, why) break end
        if step > 0 and not sel then seen = false end
    end
    check(string.format("lines fit %dx%d", w, h), all_ok)
    check(string.format("selected turn shown %dx%d", w, h), seen)
end
do
    local items = panel.lines({ from = ends_.from, to = ends_.to, route = nagoya, step = 0,
        profile = "car", profile_name = "car" }, 38, 7)
    local all = {}
    for _, it in ipairs(items) do all[#all + 1] = text(it) end
    local joined = table.concat(all, "\n")
    check("80x24 keeps the ends", joined:find("Tōkyō Station", 1, true) and joined:find("Nagoya Station", 1, true), joined)
    check("80x24 keeps the keys", all[#all]:find("? keys", 1, true) ~= nil, all[#all])
    check("80x24 drops blank lines", not joined:find("\n%s*\n"), joined)
    check("80x24 three turns", #items == 7, #items)
end
do
    local items = panel.lines({ from = ends_.from, to = ends_.to, route = nagoya, step = 14,
        profile = "car", profile_name = "car" }, 38, 31)
    check("sentence of the selected turn", text(items[6]):find("Merge right onto", 1, true) ~= nil, text(items[6]))
    check("room to breathe", text(items[1]) == "" and text(items[4]) == "", text(items[1]))
end


print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
