-- Tests for the parts that need no network or map, on saved OSRM
-- answers: run with
--   DIRECTIONS_ROOT=<repo> ttymap --headless -c 'dofile(os.getenv("DIRECTIONS_ROOT") .. "/tests/run.lua")'
-- It exits 0 when all pass.

---@diagnostic disable: duplicate-set-field -- the tests stand in for functions of ttymap and of the plugin
local root = assert(os.getenv("DIRECTIONS_ROOT"), "set DIRECTIONS_ROOT to the repository")
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
local osrm = require "plugin.directions.osrm"
local line = require "plugin.directions.line"
local geo = require "ttymap.geo"

local failed, passed = 0, 0
local function check(name, ok, detail)
    if ok then
        passed = passed + 1
    else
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

local foot = assert(osrm.parse(load("foot-tokyo-skytree.json"), "Tokyo Skytree"))
check("foot distance", math.floor(foot.distance + 0.5) == 5672, foot.distance)
check("foot steps", #foot.steps == 45, #foot.steps)
check("foot depart", foot.steps[1].text:find("^Head off") ~= nil, foot.steps[1].text)
check("foot arrive", foot.steps[#foot.steps].text == "Arrive at Tokyo Skytree", foot.steps[#foot.steps].text)
check(
    "foot line starts at depart",
    math.abs(foot.line[1][1] - foot.steps[1].lon) < 1e-5 and math.abs(foot.line[1][2] - foot.steps[1].lat) < 1e-5
)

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
local segments = 0
for _, c in ipairs(runs) do
    segments = segments + #c.pts - 1
end
check("chunks cover the line", segments == #long.line - 1, segments)

local car = assert(osrm.parse(load("car-tokyo-skytree.json"), "Tokyo Skytree"))
check("ref separator", car.steps[2].text:find("1/20", 1, true) ~= nil, car.steps[2].text)

local bike = assert(osrm.parse(load("bike-amsterdam.json"), "Vondelpark"))
check(
    "bike Damrak",
    (function()
        for _, s in ipairs(bike.steps) do
            if s.text == "Turn left onto Damrak" then return true end
        end
    end)()
)

local none, no_route = osrm.parse(load("no-route.json"))
check("no route", none == nil and no_route == "no route between these places", no_route)

check(
    "distance format",
    osrm.distance(5672) == "5.7 km" and osrm.distance(346620) == "347 km" and osrm.distance(44) == "40 m",
    osrm.distance(44)
)
check(
    "duration format",
    osrm.duration(4537) == "1 h 16 min" and osrm.duration(491) == "8 min" and osrm.duration(20) == "<1 min",
    osrm.duration(4537)
)

local fit = line.fit(line.box(long.line), 200, 67, 0.85)
check("fit zoom", fit.zoom > 6 and fit.zoom < 8.5, fit.zoom)
-- Plain Lua 5.4 has no math.sinh; ttymap's build happens to.
local sinh = rawget(math, "sinh")
rawset(math, "sinh", nil)
local plain_ok, plain = pcall(line.fit, line.box(long.line), 200, 67, 0.85)
rawset(math, "sinh", sinh)
check("fit without math.sinh", plain_ok and math.abs(plain.lat - fit.lat) < 1e-9, plain)

-- Stations: a query that names one also asks Photon for railway stations,
-- and the station itself comes first. Saved answers in fixtures/search.
local places = require "plugin.directions.places"
check("station word ja", places.station_like("東京駅"))
check("station word en", places.station_like("Nagoya Station") and places.station_like("Berlin Hbf"))
check("not a station", not places.station_like("Tokyo Skytree") and not places.station_like("Kamakura"))
check(
    "station query",
    places.station_query("東京駅") == "東京" and places.station_query("Tokyo Station") == "Tokyo",
    places.station_query("Tokyo Station")
)
check(
    "station name",
    places.station_name("東京") == "東京駅"
        and places.station_name("Tōkyō") == "Tōkyō Station"
        and places.station_name("Gare du Nord") == "Gare du Nord"
        and places.station_name("Amsterdam Centraal") == "Amsterdam Centraal"
)

local function search(slug)
    local t = load("search/" .. slug .. ".json")
    local found = {}
    for _, c in ipairs(t.found or {}) do
        found[#found + 1] = { name = c.name, lon = c.lon, lat = c.lat, kind = c.type }
    end
    if type(t.stations) ~= "string" or t.stations == "" then return found, found end
    local out, all = places.rank(places.parse_stations(ttymap.json.parse(t.stations)), found, t.query)
    return out, found, all
end

-- Where each station is, within 600 m of its first row.
local STATIONS = {
    ["tokyo-ja"] = { 139.7671, 35.6812 },
    ["tokyo-en"] = { 139.7671, 35.6812 },
    ["nagoya-ja"] = { 136.8816, 35.1709 },
    ["nagoya-en"] = { 136.8816, 35.1709 },
    ["shinjuku-ja"] = { 139.7006, 35.6896 },
    ["osaka-ja"] = { 135.4959, 34.7025 },
    ["kyoto-ja"] = { 135.7588, 34.9858 },
    ["hakata-ja"] = { 130.4207, 33.5897 },
    ["sapporo-ja"] = { 141.3508, 43.0686 },
    ["sendai-ja"] = { 140.8824, 38.2601 },
    ["berlin"] = { 13.3695, 52.5251 },
    ["gare-du-nord"] = { 2.3553, 48.8809 },
    ["grand-central"] = { -73.9772, 40.7527 },
    ["kings-cross"] = { -0.1238, 51.5320 },
    ["amsterdam"] = { 4.9003, 52.3789 },
}
for slug, at in pairs(STATIONS) do
    local out, _, all = search(slug)
    local first = out[1]
    local d = first and geo.distance(first, { lon = at[1], lat = at[2] })
    check(
        "station first: " .. slug,
        first and first.kind == "station" and d < 600,
        first and (first.name .. " " .. tostring(first.kind) .. " " .. math.floor(d or -1) .. " m")
    )
    -- Nothing the world search found is lost: every hit is a row or folded into one.
    local n = 0
    for _, r in ipairs(out) do
        n = n + 1 + (r.more or 0)
    end
    check("every hit kept: " .. slug, all == nil or n == #all, n .. " of " .. (all and #all or 0))
end

-- Ordinary places: the rows are the world search's, in its order.
for _, slug in ipairs({ "skytree-en", "skytree-ja", "museum-ja", "museum-en", "town", "address-ja", "address-en" }) do
    local out, found = search(slug)
    local same = #out == #found
    for i = 1, #out do
        same = same and out[i].name == found[i].name
    end
    check("ordinary unchanged: " .. slug, same and #out > 0, #out)
end

-- The flight: longer routes take longer but not many minutes; it starts
-- and ends at rest; the camera turns no faster than its rate.
local flight = require "plugin.directions.flight"
local T1, T6, T30, T350 = flight.seconds(1), flight.seconds(6), flight.seconds(30), flight.seconds(350)
check(
    "flight seconds",
    T1 > 20 and T1 < 25 and T6 < 40 and T30 < 55 and T350 < 90 and T1 < T6 and T6 < T30 and T30 < T350,
    string.format("%.1f %.1f %.1f %.1f", T1, T6, T30, T350)
)
check(
    "flight ends",
    flight.position(0, 30, 1000) == 0
        and math.abs(flight.position(30, 30, 1000) - 1000) < 1e-9
        and flight.position(40, 30, 1000) == 1000
)
local last, steady = -1, true
for i = 0, 300 do
    local p = flight.position(i / 10, 30, 1000)
    steady = steady and p >= last
    last = p
end
check("flight never goes back", steady)
check("flight slow at ends", flight.position(0.3, 30, 1000) < 2 and 1000 - flight.position(29.7, 30, 1000) < 2)
check("turn limited", flight.turn(350, 20, 45, 0.1) == (350 + 4.5) % 360 and flight.turn(10, 12, 45, 0.1) == 12)
check(
    "zoom by speed",
    math.abs(flight.zoom(40, 35, 15, 8, 17) - flight.zoom(400, 35, 15, 8, 17) - math.log(10, 2)) < 1e-9
)

-- The search box: rows use its width, and a station query splits into
-- stations and one row for everything else.
local entry = require "plugin.directions.entry"
local fmt = require "ttymap.fmt"
check("box cols 240", entry.label_cols(240) == 139, entry.label_cols(240))
check("box cols 80", entry.label_cols(80) == 32, entry.label_cols(80))
local address = "東京駅(改札外), Marunouchi 1, Marunouchi, Chiyoda, Tokyo, 100-0005, Japan"
local l32 = entry.label(address, 32)
check("label fits", fmt.width(l32) <= 32, l32)
check("label keeps address", l32:find("Marunouchi 1", 1, true) ~= nil, l32)
check("label drops postcode", not entry.label(address, 200):find("100-0005", 1, true), entry.label(address, 200))
check(
    "label whole when room",
    entry.label(address, 200) == "東京駅(改札外), Marunouchi 1, Marunouchi, Chiyoda, Tokyo, Japan",
    entry.label(address, 200)
)
local footway = entry.item(
    { name = address, lon = 139.767, lat = 35.681, kind = "footway" },
    80,
    { lon = 139.767, lat = 35.681 }
)
check(
    "row fits with kind",
    fmt.width(footway.label) + 2 + fmt.width(footway.kind) <= 32 and footway.kind == "footway",
    footway.label
)
check("narrow", #entry.narrow({ { name = "Yurakucho" }, { name = "Tokyo" } }, "YURA") == 1)

do
    local out, _, all = search("tokyo-ja")
    local stations, rest = entry.split(out, all, { { name = "東京駅", kind = "entrance" } })
    assert(stations and rest and all)
    check("split stations only", #stations > 0 and (function()
        for _, c in ipairs(stations) do
            if c.kind ~= "station" then return false end
        end
        return true
    end)(), #stations)
    local seen = {}
    for _, c in ipairs(rest) do
        seen[c] = true
    end
    local missing = 0
    for _, c in ipairs(all) do
        local shown = false
        for _, s in ipairs(stations) do
            if s.src == c then shown = true end
        end
        if not shown and not seen[c] then missing = missing + 1 end
    end
    check("split loses nothing", missing == 0, missing)
    check("split first is the station", stations[1].short == "Tōkyō Station", stations[1].short)
end
do
    local out = search("museum-en")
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
        choose = function(spec)
            chose = spec
            return { close = true }
        end,
    }
    local function labels(b)
        local t = {}
        for i, it in ipairs(b.items()) do
            t[i] = it.label
        end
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
    local real = {
        open = ttymap.palette.open,
        bind = ttymap.register_keybind,
        camera = ttymap.map.camera,
        fetch = ttymap.http.fetch,
        on_tick = ttymap.on_tick,
    }
    local tick
    ttymap.on_tick = function(fn)
        tick = fn
        return { remove = function() end }
    end
    local opened ---@type table? the spec the palette was last opened with
    local keys, live, fetched = {}, 0, {}
    local cam = { lon = 139.7671, lat = 35.6812, zoom = 15 }
    ttymap.palette.open = function(spec) opened = spec end
    ttymap.register_keybind = function(spec)
        local h = real.bind(spec)
        keys[spec.key] = spec.invoke
        live = live + 1
        return {
            remove = function()
                keys[spec.key] = nil
                live = live - 1
                h:remove()
            end,
        }
    end
    ttymap.map.camera = function() return cam end
    ttymap.http.fetch = function(url)
        fetched[#fetched + 1] = url
        return { try_take = function() return nil end, cancel = function() end }
    end
    -- A frame of 80x24 that records what is drawn; the center is at 40, 12.
    local drawn
    local frame = {
        area_width = function() return 80 end,
        area_height = function() return 24 end,
        labels = function() return {} end,
        camera = function() return cam end,
        place = function() return nil end,
        text_anchored = function() end,
        project = function(_, lon, lat)
            if lon == cam.lon and lat == cam.lat then return 40, 12 end
        end,
        text_at = function(_, c, r, t, _, o) drawn[#drawn + 1] = { c = c, r = r, t = t, solid = o and o.reverse } end,
    }
    local function cross()
        drawn = {}
        tick(frame, 0)
        local cells = {}
        for _, cell in ipairs(drawn) do
            if cell.solid and cell.t:match("^ +$") then cells[#cells + 1] = cell end
        end
        return cells
    end
    -- Arms two cells wide and one row high that touch the center cell, which alone stays open.
    local function on_center(cells)
        local want = {
            ["38,12"] = true,
            ["39,12"] = true,
            ["41,12"] = true,
            ["42,12"] = true,
            ["40,11"] = true,
            ["40,13"] = true,
        }
        local n = 0
        for _, cell in ipairs(cells) do
            for i = 0, #cell.t - 1 do
                if not want[(cell.c + i) .. "," .. cell.r] then return false end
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
    local from_box = assert(opened)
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
    check(
        "Enter: To is the center now, From kept",
        st.ends.to
            and st.ends.to.lon == 139.8107
            and st.ends.from
            and st.ends.from.lon == 139.7671
            and live == 0
            and st.choosing == nil
    )
    check("Enter: the cross is gone", #cross() == 0)
    check(
        "Enter: the route is asked for once",
        #fetched == 1 and fetched[1]:find("139.7671", 1, true) and fetched[1]:find("139.8107", 1, true),
        fetched[1]
    )

    for _, k in ipairs({ "f", "t" }) do
        opened = nil
        d.handle_key({ code = "Char", char = k })
        assert(opened)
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
    for _, sp in ipairs(item[1]) do
        t[#t + 1] = sp.text
    end
    return table.concat(t)
end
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
        local items, sel = panel.lines(
            { from = ends_.from, to = ends_.to, route = nagoya, step = step, profile = "car", profile_name = "car" },
            w,
            h
        )
        local ok, why = fits(items, w, h)
        if not ok then
            all_ok = false
            check("fits " .. w .. "x" .. h .. " step " .. step, false, why)
            break
        end
        if step > 0 and not sel then seen = false end
    end
    check(string.format("lines fit %dx%d", w, h), all_ok)
    check(string.format("selected turn shown %dx%d", w, h), seen)
end
do
    local items = panel.lines(
        { from = ends_.from, to = ends_.to, route = nagoya, step = 0, profile = "car", profile_name = "car" },
        38,
        7
    )
    local all = {}
    for _, it in ipairs(items) do
        all[#all + 1] = text(it)
    end
    local joined = table.concat(all, "\n")
    check(
        "80x24 keeps the ends",
        joined:find("Tōkyō Station", 1, true) and joined:find("Nagoya Station", 1, true),
        joined
    )
    check("80x24 keeps the keys", all[#all]:find("? keys", 1, true) ~= nil, all[#all])
    check("80x24 drops blank lines", not joined:find("\n%s*\n"), joined)
    check("80x24 three turns", #items == 7, #items)
end
do
    local items = panel.lines(
        { from = ends_.from, to = ends_.to, route = nagoya, step = 14, profile = "car", profile_name = "car" },
        38,
        31
    )
    check("sentence of the selected turn", text(items[6]):find("Merge right onto", 1, true) ~= nil, text(items[6]))
    check("room to breathe", text(items[1]) == "" and text(items[4]) == "", text(items[1]))
end

-- Alternative routes: OSRM is asked for up to two besides the best, and
-- the window says which of how many while there is more than one.
check(
    "osrm asks for alternatives",
    osrm.url("https://x/routed-{profile}/route/v1/driving/", "foot", { lon = 1, lat = 2 }, { lon = 3, lat = 4 })
        :find("&alternatives=2", 1, true) ~= nil
)
do
    local all = assert(osrm.parse_all(load("car-tokyo-yokohama.json"), "Yokohama"))
    check("two routes by car", #all == 2 and all[1].count == 2 and all[2].index == 2 and all[1].list == all, #all)
    check(
        "the best first",
        math.floor(all[1].distance) == 31206 and math.floor(all[2].distance) == 33953,
        all[1].distance
    )
    check("each its own line and turns", #all[2].line > 10 and all[2].line ~= all[1].line and #all[2].steps > 0)
    check("parse gives the best", math.floor(assert(osrm.parse(load("car-tokyo-yokohama.json"))).distance) == 31206)
    check("one route alone", assert(osrm.parse(load("car-tokyo-skytree.json"))).count == 1)
    local rome = assert(osrm.parse_all(load("foot-rome.json"), "San Pietro"))
    check("two routes on foot", #rome == 2, #rome)
    local function head(r)
        local items = panel.lines({
            from = { name = "Tōkyō" },
            to = { name = "Yokohama" },
            route = r,
            step = 0,
            profile = "car",
            profile_name = "car",
        }, 38, 31)
        return text(items[1]), text(items[5])
    end
    local first, sum = head(all[2])
    check("which of how many", first == " 2 of 2   n next", first)
    check("its own distance and time", sum:find("34.0 km", 1, true) and sum:find("37 min", 1, true), sum)
    check("one route: no count", (head(assert(osrm.parse(load("car-tokyo-skytree.json"))))) == "")
end

-- Local times: the rule closing a zone file, and the instants the
-- clock changes at.
local zone = require "plugin.directions.zone"
zone.DIRS = { root .. "/tests/fixtures/zoneinfo" }
local function at(iso, tz)
    local t = zone.epoch(iso)
    local off = zone.offset(tz, t)
    if not off then return nil end
    return os.date("!%Y-%m-%d %H:%M", t + off)
end
check(
    "epoch",
    zone.epoch("1970-01-02T00:00:00Z") == 86400 and zone.epoch("2027-01-07T14:55:00Z") == 1799333700,
    zone.epoch("2027-01-07T14:55:00Z")
)
check(
    "footer of a zone file",
    zone.rule_of("Europe/Berlin") == "CET-1CEST,M3.5.0,M10.5.0/3",
    zone.rule_of("Europe/Berlin")
)
check("no zone file", zone.offset("Mars/Olympus", 0) == nil)
check("no climbing out of the zone files", zone.rule_of("../../run.lua") == nil)
check("berlin winter", at("2027-01-07T08:05:00Z", "Europe/Berlin") == "2027-01-07 09:05")
check(
    "berlin before spring forward",
    at("2027-03-28T00:59:00Z", "Europe/Berlin") == "2027-03-28 01:59",
    at("2027-03-28T00:59:00Z", "Europe/Berlin")
)
check(
    "berlin spring forward",
    at("2027-03-28T01:00:00Z", "Europe/Berlin") == "2027-03-28 03:00",
    at("2027-03-28T01:00:00Z", "Europe/Berlin")
)
check(
    "berlin before fall back",
    at("2027-10-31T00:59:00Z", "Europe/Berlin") == "2027-10-31 02:59",
    at("2027-10-31T00:59:00Z", "Europe/Berlin")
)
check(
    "berlin fall back",
    at("2027-10-31T01:00:00Z", "Europe/Berlin") == "2027-10-31 02:00",
    at("2027-10-31T01:00:00Z", "Europe/Berlin")
)
check(
    "new york before spring forward",
    at("2027-03-14T06:59:00Z", "America/New_York") == "2027-03-14 01:59",
    at("2027-03-14T06:59:00Z", "America/New_York")
)
check(
    "new york spring forward",
    at("2027-03-14T07:00:00Z", "America/New_York") == "2027-03-14 03:00",
    at("2027-03-14T07:00:00Z", "America/New_York")
)
check(
    "new york before fall back",
    at("2027-11-07T05:59:00Z", "America/New_York") == "2027-11-07 01:59",
    at("2027-11-07T05:59:00Z", "America/New_York")
)
check(
    "new york fall back",
    at("2027-11-07T06:00:00Z", "America/New_York") == "2027-11-07 01:00",
    at("2027-11-07T06:00:00Z", "America/New_York")
)
check(
    "tokyo has no summer time",
    at("2027-07-01T15:30:00Z", "Asia/Tokyo") == "2027-07-02 00:30",
    at("2027-07-01T15:30:00Z", "Asia/Tokyo")
)
check(
    "southern summer",
    zone.offset_by("AEST-10AEDT,M10.1.0,M4.1.0/3", zone.epoch("2027-01-07T00:00:00Z")) == 11 * 3600
)
check(
    "southern winter",
    zone.offset_by("AEST-10AEDT,M10.1.0,M4.1.0/3", zone.epoch("2027-07-07T00:00:00Z")) == 10 * 3600
)
check(
    "quoted names, hours past 24",
    zone.offset_by("<-04>4<-03>,M9.1.6/24,M4.1.6/24", zone.epoch("2027-01-07T00:00:00Z")) == -3 * 3600
)

-- Trains and buses: MOTIS answers from Transitous.
local motis = require "plugin.directions.motis"
check(
    "motis url",
    motis.url(
        "https://api.transitous.org/api/v6/plan",
        { lon = 13.4132, lat = 52.5219 },
        { lon = 13.2957, lat = 52.5209 },
        "2027-01-07T09:00:00+01:00"
    )
        == "https://api.transitous.org/api/v6/plan?fromPlace=52.521900,13.413200&toPlace=52.520900,13.295700&time=2027-01-07T09:00:00%2B01:00",
    "url"
)
check(
    "motis url now",
    motis.url("https://x/plan", { lon = 1, lat = 2 }, { lon = 3, lat = 4 })
        == "https://x/plan?fromPlace=2.000000,1.000000&toPlace=4.000000,3.000000"
)
-- The journey of `answer` that rides `name`, whichever is chosen.
local function riding(answer, dest, name)
    for _, r in ipairs(assert(motis.parse_all(answer, dest))) do
        for _, l in ipairs(r.legs) do
            if l.name == name then return r end
        end
    end
end
local function ride_names(r)
    local out = {}
    for _, l in ipairs(r.legs) do
        if l.mode ~= "WALK" then out[#out + 1] = l.name end
    end
    return table.concat(out, ",")
end
local ber = assert(riding(load("motis-berlin.json"), "Schloss Charlottenburg", "S3"))
check("berlin legs, short walks left out", #ber.legs == 7, #ber.legs)
check("berlin first ride", ber.legs[2].name == "S3" and ber.legs[2].color == "#0066ad", ber.legs[2].name)
check("berlin toward", ber.legs[2].toward == "S Charlottenburg Bhf", ber.legs[2].toward)
check("berlin local time", ber.legs[2].dep == "09:05" and ber.legs[2].arr == "09:18", ber.legs[2].dep)
check("berlin common suffix dropped", ber.legs[2].from == "S+U Alexanderplatz Bhf", ber.legs[2].from)
check("berlin bus number stays", ber.legs[6].name == "309", ber.legs[6].name)
check("berlin walk", ber.legs[1].mode == "WALK" and math.floor(ber.legs[1].distance + 0.5) == 240, ber.legs[1].distance)
check("berlin one step a leg", #ber.steps == #ber.legs, #ber.steps)
check("berlin line joins legs", #ber.line > 10 and ber.line[1][2] > 52.5, #ber.line)
check("berlin stops", #ber.legs[2].stops == 5, #ber.legs[2].stops)
check(
    "berlin step sentence",
    ber.steps[2].text == "S3 → S Charlottenburg Bhf, off at S+U Zoologischer Garten Bhf",
    ber.steps[2].text
)
local tyo = assert(riding(load("motis-tokyo.json"), "Tokyo Skytree", "JK"))
check("tokyo short walk left out, local time", tyo.legs[1].dep == "09:01", tyo.legs[1].dep)
check(
    "tokyo line name",
    tyo.legs[1].name == "JK" and tyo.legs[1].long:find("京浜東北", 1, true) ~= nil,
    tyo.legs[1].long
)
local osa = assert(riding(load("motis-osaka.json"), "Namba", "サンダーバード4号"))
local metro
for _, l in ipairs(osa.legs) do
    if l.operator == "Osaka Metro" then metro = l end
end
check(
    "osaka trip number becomes the operator",
    metro and metro.name == "Osaka Metro" and not metro.named,
    metro and metro.name
)
check("osaka toward", metro and metro.toward == "住之江公園", metro and metro.toward)
check(
    "osaka named train stays",
    osa.legs[2].name == "サンダーバード4号" or osa.legs[2].mode == "WALK",
    osa.legs[2].name
)
local late = assert(motis.parse(load("motis-tokyo-late.json"), "Hachiōji"))
check("late leaves before midnight", late.legs[1].dep == "23:56" and late.legs[1].dep_day == 0, late.legs[1].dep)
check(
    "late arrives after midnight",
    late.legs[#late.legs].arr == "01:10" and late.legs[#late.legs].arr_day == 1,
    late.legs[#late.legs].arr
)
check("late ends", late.leaves == zone.epoch("2027-01-07T14:55:00Z"), late.leaves)
local gujo = assert(motis.parse(load("motis-gujo-obuse.json"), "Obuse"))
local rides, names = 0, {}
for _, l in ipairs(gujo.legs) do
    if l.mode ~= "WALK" then
        rides = rides + 1
        names[#names + 1] = l.name
    end
end
check("five changes", gujo.transfers == 5 and rides == 6, gujo.transfers)
check(
    "country names",
    table.concat(names, ",") == "郡上八幡白鳥線,長良川鉄道,JR,しなの25号,長野電鉄,長野電鉄",
    table.concat(names, ",")
)
check("night at Suzaka", gujo.legs[#gujo.legs].arr_day == 1, gujo.legs[#gujo.legs].arr_day)
check("no itinerary", motis.parse(load("motis-nothing.json")) == nil)
check("no itinerary says so", select(2, motis.parse(load("motis-nothing.json"))) == "no train or bus journey found")
do
    -- The Berlin answer moved to the night the clocks go forward.
    local a = load("motis-berlin.json")
    local shift = zone.epoch("2027-03-28T00:50:00Z") - zone.epoch("2027-01-07T08:01:00Z")
    for _, it in ipairs(a.itineraries) do
        for _, l in ipairs(it.legs) do
            for _, k in ipairs({ "startTime", "endTime" }) do
                l[k] = os.date("!%Y-%m-%dT%H:%M:%SZ", zone.epoch(l[k]) + shift)
            end
        end
    end
    local r = assert(riding(a, "Schloss Charlottenburg", "S3"))
    check(
        "spring forward mid-journey",
        r.legs[2].dep == "01:54" and r.legs[#r.legs].arr == "03:24",
        r.legs[2].dep .. " " .. r.legs[#r.legs].arr
    )
end
do
    local saved = zone.DIRS
    zone.DIRS = {}
    local r = assert(riding(load("motis-berlin.json"), "Schloss Charlottenburg", "S3"))
    check("no zone files: UTC, said so", r.utc and r.legs[2].dep == "08:05", r.legs[2].dep)
    zone.DIRS = saved
end

-- Which journey: arrival plus 5 minutes a change, trains with a fare of
-- their own only when they gain more than the margin.
do
    local function chosen(file, dest) return assert(motis.parse(load(file), dest)) end
    local t9 = chosen("motis-tokyo.json", "Tokyo Skytree")
    check(
        "one change and four minutes more over two changes",
        ride_names(t9) == "JO,Z" and t9.transfers == 1,
        ride_names(t9)
    )
    local sky = chosen("motis-tokyo-skytree.json", "Tokyo Skytree")
    check("skytree: no limited express, no bullet train", ride_names(sky) == "JO,Z", ride_names(sky))
    local ueno = chosen("motis-tokyo-ueno.json", "Ueno")
    check("ueno: not the Yamabiko", ride_names(ueno) == "JR" and ueno.legs[#ueno.legs].arr == "13:58", ride_names(ueno))
    local osaka = chosen("motis-tokyo-osaka.json", "Ōsaka")
    check("osaka: the Nozomi, nothing else goes", ride_names(osaka):find("^のぞみ73号") ~= nil, ride_names(osaka))
    local b = chosen("motis-berlin.json", "Schloss Charlottenburg")
    check("berlin: one change", ride_names(b) == "S5,M45", ride_names(b))
    local a = load("motis-tokyo-skytree.json").itineraries
    check("toll limited express has a fare", motis.paid(a[1]))
    check("bullet train has a fare", motis.paid(a[2]))
    check("Hanzomon express has none", not motis.paid(a[3]))
    check(
        "a named train has a fare",
        motis.paid({ legs = { { mode = "REGIONAL_RAIL", routeShortName = "サンダーバード4号" } } })
    )
    local night = load("motis-tokyo-late.json").itineraries[1]
    check("Keio's limited express has none", not motis.paid(night))
    local order = motis.order({
        {
            startTime = "2027-01-07T00:00:00Z",
            endTime = "2027-01-07T00:30:00Z",
            transfers = 0,
            legs = {},
            id = "early",
        },
        { startTime = "2027-01-07T00:05:00Z", endTime = "2027-01-07T00:30:00Z", transfers = 0, legs = {}, id = "late" },
        {
            startTime = "2027-01-07T00:00:00Z",
            endTime = "2027-01-07T00:26:00Z",
            transfers = 1,
            legs = {},
            id = "change",
        },
    })
    check(
        "same score: later departure",
        order[1].id == "late" and order[2].id == "early" and order[3].id == "change",
        order[1].id .. order[2].id .. order[3].id
    )
    local all = assert(motis.parse_all(load("motis-tokyo-skytree.json"), "Tokyo Skytree"))
    check("journeys counted", all[1].index == 1 and all[2].index == 2 and all[1].count == #all, #all)
    local seen, double = {}, nil
    for i, r in ipairs(all) do
        local k = ride_names(r) .. "|" .. r.legs[1].from .. "|" .. r.legs[#r.legs].to
        if
            i > 1
            and seen[k]
            and k ~= (ride_names(all[1]) .. "|" .. all[1].legs[1].from .. "|" .. all[1].legs[#all[1].legs].to)
        then
            double = k
        end
        seen[k] = true
    end
    check("no doubles", double == nil, double)
    check("doubles left out", #all < #load("motis-tokyo-skytree.json").itineraries, #all)
    local nine = assert(motis.parse_all(load("motis-tokyo.json"), "Tokyo Skytree"))
    local best, later = ride_names(nine[1]), 0
    for i = 2, #nine do
        if ride_names(nine[i]) == best then later = later + 1 end
    end
    check("later trains of the best line kept", later >= 1, later)
end

local function lines_of(items)
    local out = {}
    for _, it in ipairs(items) do
        for _, l in ipairs(it) do
            local t = {}
            for _, sp in ipairs(l) do
                t[#t + 1] = sp.text
            end
            out[#out + 1] = table.concat(t)
        end
    end
    return out
end
local function fit_all(out, width, rows)
    if #out > rows then return false, #out .. " lines" end
    for _, l in ipairs(out) do
        if fmt.width(l) > width then return false, l end
    end
    return true
end
local function window(route, from, to, step, w, h, extra)
    local st = { from = { name = from }, to = { name = to }, route = route, step = step }
    for k, v in pairs(extra or {}) do
        st[k] = v
    end
    local items, sel = panel.transit_lines(st, w, h)
    return lines_of(items), sel, items
end
do
    local out = window(ber, "Alexanderplatz", "Schloss Charlottenburg", 0, 38, 40)
    local joined = table.concat(out, "\n")
    check("transit window fits", fit_all(out, 38, 40), joined)
    check("transit window boards S3", joined:find("09:05 S+U Alexanderplatz Bhf", 1, true) ~= nil, joined)
    check("transit window line and way", joined:find("S3 → S Charlottenburg Bhf", 1, true) ~= nil, joined)
    check("transit summary", joined:find("09:01–09:35   34 min   2 changes", 1, true) ~= nil, joined)
    check("which of how many", out[1]:find(ber.index .. " of " .. ber.count, 1, true) ~= nil, out[1])
    check("next journey key", joined:find("n next", 1, true) ~= nil, joined)
end
for _, size in ipairs({ { 38, 40 }, { 38, 26 }, { 38, 12 }, { 38, 7 } }) do
    local w, h = size[1], size[2]
    local ok_all, seen = true, true
    for step = 0, #gujo.steps do
        local out, sel, items =
            window(gujo, "郡上八幡 城下町プラザ前の長い名前のある停留所", "小布施", step, w, h)
        local ok, why = fit_all(out, w, h)
        if not ok then
            ok_all = false
            check(string.format("gujo fits %dx%d step %d", w, h, step), false, why)
            break
        end
        if step > 0 and h >= 12 and not sel then seen = false end
        if sel and step > 0 and h >= 12 then
            local t = table.concat(lines_of({ items[sel] }), "\n")
            local l = gujo.legs[step]
            if not t:find(l.mode == "WALK" and "walk" or l.dep, 1, true) then
                seen = false
                check("gujo selected item " .. step, false, t)
            end
        end
    end
    check(string.format("gujo fits %dx%d", w, h), ok_all)
    check(string.format("gujo selected leg shown %dx%d", w, h), seen)
end
do
    local out = window(gujo, "郡上八幡", "小布施", 0, 38, 40)
    local joined = table.concat(out, "\n")
    check("gujo next day marked", joined:find("next day", 1, true) ~= nil, joined)
    check("gujo summary next day", joined:find("17:09–05:46 +1", 1, true) ~= nil, joined)
    check("gujo operator and way", joined:find("長良川鉄道 → 美濃太田", 1, true) ~= nil, joined)
    check("gujo no trip numbers", not joined:find("%d%d%d%d%d%d"), joined)
end
do
    local out = window(nil, "A", "B", 0, 38, 20, { status = "No train or bus journey found between these places." })
    check("transit status shown", table.concat(out, " "):find("No train or bus journey found", 1, true) ~= nil)
    out = window(nil, "A", "B", 0, 38, 20, { pending = true, slow = true })
    check("transit slow shown", table.concat(out, " "):find("slow", 1, true) ~= nil, table.concat(out, "|"))
end

-- Train only and bus only: Transitous is asked for those modes alone,
-- and its answers ride nothing else.
check(
    "motis url train",
    motis.url("https://x/plan", { lon = 1, lat = 2 }, { lon = 3, lat = 4 }, nil, "train")
        == "https://x/plan?fromPlace=2.000000,1.000000&toPlace=4.000000,3.000000&transitModes=RAIL,TRAM,FUNICULAR,OTHER"
)
check(
    "motis url bus",
    motis.url("https://x/plan", { lon = 1, lat = 2 }, { lon = 3, lat = 4 }, nil, "bus")
        == "https://x/plan?fromPlace=2.000000,1.000000&toPlace=4.000000,3.000000&transitModes=BUS,COACH"
)
do
    local TRAIN = {
        SUBWAY = true,
        SUBURBAN = true,
        REGIONAL_RAIL = true,
        HIGHSPEED_RAIL = true,
        LONG_DISTANCE = true,
        NIGHT_RAIL = true,
        TRAM = true,
        FUNICULAR = true,
        OTHER = true,
    }
    local BUS = { BUS = true, COACH = true }
    local function only(file, set)
        local bad, n = nil, 0
        for _, r in ipairs(assert(motis.parse_all(load(file), "Schloss Charlottenburg"))) do
            for _, l in ipairs(r.legs) do
                if l.mode ~= "WALK" then
                    n = n + 1
                    if not set[l.mode] then bad = l.mode .. " " .. l.name end
                end
            end
        end
        return n > 0 and bad == nil, bad or n
    end
    check("train only rides no bus", only("motis-berlin-train.json", TRAIN))
    check("bus only rides no train", only("motis-berlin-bus.json", BUS))
    local both = assert(motis.parse(load("motis-berlin-both.json"), "Schloss Charlottenburg"))
    check("both: train and bus", ride_names(both) == "S5,M45", ride_names(both))
    local mono = false
    for _, r in ipairs(assert(motis.parse_all(load("motis-haneda-train.json"), "Haneda"))) do
        for _, l in ipairs(r.legs) do
            if l.operator:find("Tokyo Monorail", 1, true) and l.mode == "OTHER" then mono = true end
        end
    end
    check("the monorail is a train (OTHER)", mono)
    check("no bus to Nagano", motis.parse(load("motis-obuse-bus.json")) == nil)
end
do
    local r = assert(motis.parse(load("motis-berlin-bus.json"), "Schloss Charlottenburg"))
    local out = window(r, "Alexanderplatz", "Schloss Charlottenburg", 0, 38, 40, { profile_name = "bus" })
    check("the mode at the top", out[1] == " bus   1 of " .. r.count .. "   n next", out[1])
    out = window(nil, "A", "B", 0, 38, 20, { pending = true, profile_name = "train" })
    check("the mode while asking", out[1] == " train", out[1])
end

-- Line colors readable on the map's style.
check("dark blue lightened on dark", line.readable("#0066ad", false) ~= "#0066ad", line.readable("#0066ad", false))
check("dark blue kept on bright", line.readable("#0066ad", true) == "#0066ad", line.readable("#0066ad", true))
check("yellow darkened on bright", line.readable("#ffdd3a", true) ~= "#ffdd3a", line.readable("#ffdd3a", true))
check("yellow kept on dark", line.readable("#ffdd3a", false) == "#ffdd3a")
check("readable keeps names", line.readable("muted", false) == "muted")
do
    -- The route's hue, dimmed toward each style's background to a lower contrast.
    local function contrast(hex, bright)
        local function ch(c)
            c = c / 255
            return c <= 0.03928 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4
        end
        local r, g, b = hex:match("^#(%x%x)(%x%x)(%x%x)$")
        local l = 0.2126 * ch(tonumber(r, 16)) + 0.7152 * ch(tonumber(g, 16)) + 0.0722 * ch(tonumber(b, 16))
        local back = bright and 1 or 0.01096
        return (math.max(l, back) + 0.05) / (math.min(l, back) + 0.05)
    end
    for _, case in ipairs({ { "#ff5fff", false }, { "#af00af", true } }) do
        local d = assert(line.dim(case[1], case[2], line.DIM))
        local c = contrast(d, case[2])
        local r, g, b = tonumber(d:sub(2, 3), 16), tonumber(d:sub(4, 5), 16), tonumber(d:sub(6, 7), 16)
        local name = case[2] and "bright" or "dark"
        check("dim on " .. name .. ": less contrast", c <= line.DIM and c > line.DIM - 0.6, d .. " " .. c)
        check("dim on " .. name .. ": still magenta", r > g + 30 and b > g + 30 and math.abs(r - b) < 20, d)
    end
    check("dim of a name: none", line.dim("magenta", false, line.DIM) == nil)
end
do
    -- 0.001 degrees of latitude is 110.54 m: dashes of 10 m, gaps of 10 m.
    local d = line.dashes({ { 0, 0 }, { 0, 0.0005 }, { 0, 0.001 } }, 10)
    check("dashes", #d == 6, #d)
    local first = d[1]
    check("dash length", math.abs((first[#first][2] - first[1][2]) * 110540 - 10) < 1e-6)
end

-- The plugin: m and ← → go through six modes; each journey asks with its
-- modes once; a mode that finds nothing says so and names the one with
-- both; n steps through a road's alternatives without asking again.
do
    local d = require "plugin.directions"
    local real = {
        fetch = ttymap.http.fetch,
        cached = ttymap.http.fetch_cached,
        on_tick = ttymap.on_tick,
        now = ttymap.now,
        time = os.time,
        fly = ttymap.map.fly,
    }
    local clock, tick, fetched = 1000, nil, {}
    ttymap.now = function() return clock end
    os.time = function() return clock end -- luacheck: ignore 122
    ttymap.map.fly = function() end
    ttymap.on_tick = function(fn)
        tick = fn
        return { remove = function() end }
    end
    local answers = {
        { "transitModes=BUS", "motis-obuse-bus.json" },
        { "transitModes=RAIL", "motis-berlin-train.json" },
        { "api/v6/plan", "motis-berlin-both.json" },
        { "routed-car", "car-tokyo-yokohama.json" },
    }
    ttymap.http.fetch = function(url)
        fetched[#fetched + 1] = url
        local body
        for _, a in ipairs(answers) do
            if not body and url:find(a[1], 1, true) then
                local f = assert(io.open(root .. "/tests/fixtures/" .. a[2]))
                body = f:read("a")
                f:close()
            end
        end
        return { try_take = function() return body end, cancel = function() end }
    end
    ttymap.http.fetch_cached = ttymap.http.fetch
    local cam = { lon = 13.35, lat = 52.52, zoom = 12, mode = "2d" }
    local drawn = {}
    local frame = setmetatable({
        polyline = function(_, _, color) drawn[color] = (drawn[color] or 0) + 1 end,
        area_width = function() return 120 end,
        area_height = function() return 40 end,
        camera = function() return cam end,
        meters_per_cell = function() return 20 end,
        eye = function() return nil end,
    }, {
        __index = function()
            return function() end
        end,
    })
    local function run()
        clock = clock + 2
        for _ = 1, 3 do
            if tick then tick(frame, 0.1) end
        end
    end
    -- After the requests of the tests above, as the rate limit counts.
    clock = real.time() + 10
    local a, b = { name = "A", lon = 13.4132, lat = 52.5219 }, { name = "B", lon = 13.2957, lat = 52.5209 }
    d.route(a, b, "car")
    run()
    local profiles = {}
    for _ = 1, 6 do
        d.handle_key({ code = "Right" })
        run()
        profiles[#profiles + 1] = d.state().profile
    end
    check(
        "m goes through six",
        table.concat(profiles, ",") == "bike,foot,transit,train,bus,car",
        table.concat(profiles, ",")
    )
    d.handle_key({ code = "Left" })
    check("← from car is bus", d.state().profile == "bus", d.state().profile)
    run()
    local st = d.state()
    check(
        "bus finds nothing, train & bus does",
        st.status == "No bus journey found between these places, but by train & bus there is one.",
        st.status
    )
    d.handle_key({ code = "Left" })
    run()
    local modes = {}
    for _, l in ipairs(d.state().route.legs) do
        if l.mode ~= "WALK" then modes[#modes + 1] = l.mode end
    end
    check(
        "train only",
        d.state().profile == "train" and not table.concat(modes, ","):find("BUS"),
        table.concat(modes, ",")
    )
    local tm = {}
    for _, u in ipairs(fetched) do
        if u:find("api/v6/plan", 1, true) then tm[#tm + 1] = u:match("transitModes=([%u,]+)") or "-" end
    end
    check(
        "one request each, with its modes",
        table.concat(tm, " ", 1, 3) == "- RAIL,TRAM,FUNICULAR,OTHER BUS,COACH",
        table.concat(tm, " ")
    )
    d.clear()
    d.route(a, { name = "C", lon = 13.3, lat = 52.52 }, "bus")
    run()
    check(
        "bus alone: try train & bus",
        d.state().status == "No bus journey found between these places; try train & bus.",
        d.state().status
    )
    d.clear()
    d.route(a, b, "car")
    run()
    local n = #fetched
    check("car: the first of two", d.state().route.index == 1 and d.state().route.count == 2)
    d.handle_key({ code = "Char", char = "n" })
    run()
    check("n: the second", d.state().route.index == 2 and d.state().step == 0, d.state().route.index)
    d.handle_key({ code = "Char", char = "n" })
    check("n: the first again", d.state().route.index == 1)
    drawn = {}
    run()
    local dim = line.dim(
        ttymap.opt.render.style == "bright" and "#af00af" or "#ff5fff",
        ttymap.opt.render.style == "bright",
        line.DIM
    )
    check("the other route in the route's hue, dimmed", (drawn[dim] or 0) > 0 and not drawn.muted, dim)
    check("n asks nothing", #fetched == n, #fetched - n)
    d.clear()
    ttymap.http.fetch, ttymap.on_tick, ttymap.now, ttymap.map.fly = real.fetch, real.on_tick, real.now, real.fly
    os.time = real.time -- luacheck: ignore 122
    ttymap.http.fetch_cached = real.cached
end

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
