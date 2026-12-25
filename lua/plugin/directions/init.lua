-- directions — the way from one place to another: the route as a line
-- on the map, flat and 3D, its distance and time, and the list of
-- turns. The ends are entered in ttymap's own search box; a window at
-- the side shows the route once there is one. Routes come from OSRM
-- (FOSSGIS by default), journeys by train and bus from MOTIS
-- (Transitous), one request per route asked for.

local options = require "ttymap.options"
local location = require "ttymap.location"
local attribution = require "ttymap.attribution"
local geo = require "ttymap.geo"
local window = require "ttymap.window"
local osrm = require "plugin.directions.osrm"
local motis = require "plugin.directions.motis"
local line = require "plugin.directions.line"
local flight = require "plugin.directions.flight"
local entry = require "plugin.directions.entry"
local panel = require "plugin.directions.panel"
local fmt = require "ttymap.fmt"

local M = {}

local PROFILES = { "car", "bike", "foot", "transit", "train", "bus" }
local PROFILE_NAME =
    { car = "car", bike = "bicycle", foot = "foot", transit = "train & bus", train = "train", bus = "bus" }
-- The journeys by Transitous, with what MOTIS is asked to ride (nil: all).
local JOURNEY = { transit = true, train = "train", bus = "bus" }
local CREDIT = "Directions: OSRM by FOSSGIS, © OpenStreetMap contributors"
local TRANSIT_CREDIT = "Journeys: Transitous (transitous.org/sources), © OpenStreetMap contributors"
-- Transitous asks every client to name itself, its version and a contact.
local USER_AGENT = "ttymap-directions/0.1 (https://github.com/ttymap/ttymap-directions)"
local SLOW = 3 -- seconds: a journey still not here is slow
local RECENT = 8

local settings
local win, tick, marks, credit, follower
local ends = { from = nil, to = nil } -- { name, lon, lat } each
local profile = 1
local step = 0 -- the selected turn in the window, 0 for none
local boxing = false -- the search box is open
---@class directions.Choosing
---@field label string
---@field keys table
---@field reopen boolean
---@type directions.Choosing?
local choosing = nil -- { label, keys, reopen } while an end is chosen on the map
local recent = {} -- places chosen this session, newest first
---@class directions.Route
---@field line number[][]
---@field steps table[]
---@field legs? table[] a journey's, from motis
---@field list? directions.Route[]
---@field index? integer
---@field count? integer
---@field leaves? number
---@field lod table
---@field box number[]
---@field cum number[]
---@field profile string
---@field runs? table
---@field normals? table
---@type directions.Route?
local route = nil -- osrm.parse's, with lod, cum, box, profile
local job = nil -- { job, url, dest } while a route is fetched
local status = nil -- a quiet line: why there is no route
local labels = {} -- the last frame's names, for searching the view
local map_cols = 80 -- the map's width, as the last frame had it
local center_name = nil -- the place at the map's center, from the tiles
local win_width = 40 -- the window's width inside, as items() last got it
-- Rows inside the window, as items() last got them; a ttymap that does
-- not say gets the fewest rows a side window has.
local GUESS_ROWS = 10
local win_rows = GUESS_ROWS
-- The window may grow past a side column's usual 60 % to show more turns.
local SIZE = { height = 40 }
local want_fit = false ---@type boolean|number[] true: the route's box
local last_request = { now = -math.huge, os = 0 }
local waiting = nil -- a request held back by the rate limit
local memo, memo_order = {}, {}
local journeys = {} -- Transitous answers by URL, for the session
local open_window, stop_flight

------------------------------------------------------------
-- The tick: only while the box or the window is open, a request is
-- in flight, or a route is shown.
------------------------------------------------------------
local on_tick

local function needed() return win ~= nil or boxing or choosing ~= nil or job ~= nil or waiting ~= nil or route ~= nil end

local function update_tick()
    if needed() and not tick then
        tick = ttymap.on_tick(on_tick)
    elseif not needed() and tick then
        tick:remove()
        tick = nil
    end
end

------------------------------------------------------------
-- Routes
------------------------------------------------------------
local function profile_name() return PROFILES[profile] end

local function clear_route()
    route, status = nil, nil
    if job then
        job.job:cancel()
        job = nil
    end
    waiting = nil
    if marks then
        marks:remove()
        marks = nil
    end
    if credit then
        credit:remove()
        credit = nil
    end
    if stop_flight then stop_flight() end
end

local function show(r)
    route = r
    route.lod = line.levels(r.line)
    route.box = line.box(r.line)
    route.cum = line.cumulative(r.line, geo.distance)
    route.profile = profile_name()
    status = nil
    local a, b = r.line[1], r.line[#r.line]
    if marks then marks:remove() end
    marks = ttymap.map.add_marks({
        { lon = a[1], lat = a[2], glyph = "●", color = settings.color },
        { lon = b[1], lat = b[2], glyph = "◆", color = settings.color },
    })
    if credit then credit:remove() end
    credit = attribution.add(r.legs and TRANSIT_CREDIT or CREDIT)
    want_fit = true
    step = 0
    if not follower and not win then open_window() end
end

-- Why there is no route: in the window when it is open, else a notice.
local function fail(why)
    status = why
    if not win then ttymap.notify(why, { level = "warn" }) end
end

local function remember(url, value)
    if not memo[url] then memo_order[#memo_order + 1] = url end
    memo[url] = value
    while #memo_order > 8 do
        memo[table.remove(memo_order, 1)] = nil
    end
end

local function transit(url) return url:find(settings.transit_url, 1, true) == 1 end

local function send(url, dest, kind)
    last_request.now, last_request.os = ttymap.now(), os.time()
    local j
    if transit(url) then
        j = ttymap.http.fetch(url, { headers = { ["User-Agent"] = USER_AGENT } })
    elseif settings.cache_secs > 0 then
        j = ttymap.http.fetch_cached(url, settings.cache_secs)
    else
        j = ttymap.http.fetch(url)
    end
    job = { job = j, url = url, dest = dest, kind = kind, sent = ttymap.now() }
end

-- FOSSGIS asks for at most one request a second.
local function may_send() return ttymap.now() - last_request.now >= 1 and os.time() > last_request.os end

local function request()
    local a, b = ends.from, ends.to
    clear_route()
    if not (a and b) then
        update_tick()
        return
    end
    local kind = JOURNEY[profile_name()]
    local url = kind and motis.url(settings.transit_url, a, b, nil, kind ~= true and kind or nil)
        or osrm.url(settings.url, profile_name(), a, b)
    local hit = memo[url]
    local j = journeys[url]
    -- A journey "now" is good until it leaves; then it is asked again.
    if j and (j.err or (j.route.leaves or 0) > os.time()) then
        hit = j
    elseif j then
        journeys[url] = nil
    end
    if hit then
        if hit.route then
            show(hit.route)
        else
            fail(hit.err)
        end
    elseif may_send() then
        send(url, b.name, profile_name())
    else
        waiting = { url = url, dest = b.name, kind = profile_name() }
    end
    update_tick()
end

-- No journey by `kind`: train only and bus only name the mode with both,
-- and say whether it found one when its answer is kept.
local function nothing_found(kind)
    if kind ~= "train" and kind ~= "bus" then return "No train or bus journey found between these places." end
    local text = "No " .. kind .. " journey found between these places"
    local both = journeys[motis.url(settings.transit_url, ends.from, ends.to)]
    if not both then return text .. "; try train & bus." end
    if both.route then return text .. ", but by train & bus there is one." end
    return text .. "."
end

local function drain_route()
    if waiting and not job and may_send() then
        send(waiting.url, waiting.dest, waiting.kind)
        waiting = nil
    end
    if not job then return end
    local body, err = job.job:try_take()
    if not body and not err then return end
    local url, dest, kind = job.url, job.dest, job.kind
    job = nil
    if err and transit(url) then
        if err:match("^http 429") then
            fail("Transitous asks to slow down (" .. err .. "); try again in a while.")
        elseif err:match("^http") then
            fail("Transitous refused the journey (" .. err .. ").")
        elseif err:lower():find("timeout") or err:lower():find("timed out") then
            fail("Transitous did not answer in time; try again later.")
        else
            fail("No answer from Transitous (" .. err .. ").")
        end
        return
    end
    if err then
        -- OSRM answers NoRoute and NoSegment with HTTP 400, and the
        -- fetch drops the body that says which.
        if err:match("^http 400") then
            remember(url, { err = "No route between these places." })
            fail("No route between these places.")
        elseif err:match("^http") then
            fail("The routing service refused: " .. err .. ".")
        else
            fail("No answer from the routing service (" .. err .. ").")
        end
        return
    end
    local answer, perr = ttymap.json.parse(body)
    local r, why = nil, perr
    if answer then
        r, why = (transit(url) and motis or osrm).parse(answer, dest)
    end
    local keep = transit(url) and function(u, v) journeys[u] = v end or remember
    if r then
        keep(url, { route = r })
        show(r)
    elseif transit(url) and why == "no train or bus journey found" then
        local text = nothing_found(kind)
        keep(url, { err = text })
        fail(text)
    else
        keep(url, { err = "No route: " .. tostring(why) .. "." })
        fail("No route: " .. tostring(why) .. ".")
    end
end

------------------------------------------------------------
-- The map
------------------------------------------------------------
local function go_to_step(i)
    if not route then return end
    local s = route.steps[i]
    if not s then return end
    local leg = route.legs and route.legs[i]
    if leg and #leg.line >= 2 then
        leg.box = leg.box or line.box(leg.line)
        want_fit = leg.box
        return
    end
    local cam = ttymap.map.camera()
    ttymap.map.fly({ lon = s.lon, lat = s.lat, zoom = math.max(cam.zoom, 16) }, { duration = 0.4 })
end

local function fit(frame, box)
    local cols, rows = frame:area_width(), frame:area_height()
    -- The window covers the right of the map: fit the route beside it.
    local open = win and math.max(20, cols - win_width - 4) or cols
    local cam = line.fit(box, open, rows, 0.85)
    -- A short leg is not worth more than a street's view.
    cam.zoom = math.min(cam.zoom, 17)
    if win then
        local dots = 256 * 2 ^ cam.zoom
        cam.lon = cam.lon + (cols - open) / 2 * 2 / dots * 360
    end
    ttymap.map.fly({ lon = cam.lon, lat = cam.lat, zoom = cam.zoom })
end

-- The line of level `k` in runs of 64 points with their boxes, and
-- the same moved a dot east and a dot north for a bold line: level k
-- serves views of 4 * 2^k to 8 * 2^k metres a cell, and a dot is half
-- a cell's width.
local function runs(k)
    ---@cast route -nil
    route.runs = route.runs or {}
    if not route.runs[k] then
        local pts = route.lod:get(k)
        local dot = 3 * 2 ^ k
        local lat = (route.box[2] + route.box[4]) / 2
        local dlon, dlat = dot / (111320 * math.cos(math.rad(lat))), dot / 110540
        local east, north = {}, {}
        for i, p in ipairs(pts) do
            east[i] = { p[1] + dlon, p[2] }
            north[i] = { p[1], p[2] + dlat }
        end
        route.runs[k] = { line.chunks(pts, 64), line.chunks(east, 64), line.chunks(north, 64) }
    end
    return route.runs[k]
end

-- The ground in view on a flat map, with half a screen around it; nil
-- in 3D, where the whole line is sent.
local function view_box(frame, cam, mpc)
    if cam.mode ~= "2d" then return nil end
    local half = math.max(frame:area_width(), frame:area_height() * 2) * mpc
    local dlat = half / 110540
    local dlon = half / (111320 * math.max(0.05, math.cos(math.rad(cam.lat))))
    return { cam.lon - dlon, cam.lat - dlat, cam.lon + dlon, cam.lat + dlat }
end

-- Unit normals of `pts`, in metres east and north: the way to move each
-- point to draw the line beside itself.
local function normals_of(pts)
    local out, n = {}, #pts
    for i = 1, n do
        local a, b = pts[math.max(1, i - 1)], pts[math.min(n, i + 1)]
        local c = math.cos(math.rad(pts[i][2]))
        local dx, dy = (b[1] - a[1]) * c, b[2] - a[2]
        local len = math.sqrt(dx * dx + dy * dy)
        out[i] = len > 0 and { -dy / len, dx / len } or { 0, 0 }
    end
    return out
end

local function normals(k)
    ---@cast route -nil
    route.normals = route.normals or {}
    if not route.normals[k] then route.normals[k] = normals_of(route.lod:get(k)) end
    return route.normals[k]
end

-- In 3D a dot covers more ground the farther it is, so the line is drawn
-- again on each side by a dot's width at that point's distance from the
-- eye: three dots thick near and far.
-- With `edge`, one more line on each side in that color outlines it.
local function draw_3d(frame, pts, nor, color, edge)
    local eye = frame:eye()
    if not eye then
        frame:polyline(pts, color)
        return
    end
    local per_metre = 2 * math.tan(math.rad(eye.fov / 2)) / frame:area_width() / 2 * settings.width_3d
    local left, right, outer_l, outer_r = {}, {}, {}, {}
    local ex, ey = eye.lon, eye.lat
    local cos_e = math.cos(math.rad(ey))
    for i, p in ipairs(pts) do
        local gx, gy = (p[1] - ex) * 111320 * cos_e, (p[2] - ey) * 110540
        local d = math.sqrt(gx * gx + gy * gy + eye.alt * eye.alt)
        local off = d * per_metre
        local c = math.cos(math.rad(p[2]))
        local dlon, dlat = nor[i][1] * off / (111320 * c), nor[i][2] * off / 110540
        left[i] = { p[1] + dlon, p[2] + dlat }
        right[i] = { p[1] - dlon, p[2] - dlat }
        outer_l[i] = { p[1] + 2 * dlon, p[2] + 2 * dlat }
        outer_r[i] = { p[1] - 2 * dlon, p[2] - 2 * dlat }
    end
    if edge then
        frame:polyline(outer_l, edge)
        frame:polyline(outer_r, edge)
    end
    frame:polyline(pts, color)
    frame:polyline(left, color)
    frame:polyline(right, color)
end

local function mpc_of(frame, cam)
    return frame:meters_per_cell() or (40075016 * math.cos(math.rad(cam.lat)) / (2 ^ cam.zoom * 128))
end

-- A journey. Rides three dots wide in their line's color, toned to stand
-- 3:1 on the style; in 3D, where nothing clears the map round a line,
-- a line of the style's background on each side outlines them, as the
-- flat map's band does, so they show over water and buildings too. Walks one dot, dashed on the flat map. Every stop a dot,
-- the boarding one with the line's name; the selected leg on top.
local function draw_legs(frame)
    ---@cast route -nil
    local cam = frame:camera()
    local mpc = mpc_of(frame, cam)
    local k = line.level_for(mpc)
    local three = cam.mode == "3d"
    local bright = ttymap.opt.render.style == "bright"
    local order = {}
    for i in ipairs(route.legs) do
        if i ~= step then order[#order + 1] = i end
    end
    if route.legs[step] then order[#order + 1] = step end
    for _, i in ipairs(order) do
        local l = route.legs[i]
        if #l.line >= 2 then
            l.lod = l.lod or line.levels(l.line)
            local kk = three and math.max(0, k - 2) or k
            local pts = l.lod:get(kk)
            if l.mode == "WALK" then
                if three then
                    frame:polyline(pts, "muted")
                else
                    for _, d in ipairs(line.dashes(pts, mpc)) do
                        frame:polyline(d, "muted")
                    end
                end
            else
                local tone = line.readable(l.color or settings.color, bright)
                if three then
                    l.normals = l.normals or {}
                    l.normals[kk] = l.normals[kk] or normals_of(pts)
                    draw_3d(frame, pts, l.normals[kk], tone, bright and "#ffffff" or "#151a2c")
                else
                    local dot = mpc / 2
                    local dlon = dot / (111320 * math.cos(math.rad(pts[1][2])))
                    local dlat = dot / 110540
                    local east, north = {}, {}
                    for n, p in ipairs(pts) do
                        east[n] = { p[1] + dlon, p[2] }
                        north[n] = { p[1], p[2] + dlat }
                    end
                    frame:polyline(pts, tone)
                    if settings.bold then
                        frame:polyline(east, tone)
                        frame:polyline(north, tone)
                    end
                end
                for _, st in ipairs(l.stops) do
                    frame:point(st[1], st[2], "•", tone)
                end
                if l.lon then frame:point(l.lon, l.lat, "●", tone) end
            end
        end
    end
end

local function draw(frame)
    ---@cast route -nil
    if route.legs then
        draw_legs(frame)
        local s = win and route.steps[step]
        if s then frame:point(s.lon, s.lat, "◉", "accent") end
        return
    end
    local cam = frame:camera()
    local mpc = mpc_of(frame, cam)
    local k = line.level_for(mpc)
    -- The router's other routes, thin and in the route's color dimmed, under the chosen one.
    local other = line.dim(settings.color, ttymap.opt.render.style == "bright", line.DIM) or "muted"
    for _, o in ipairs(route.list or {}) do
        if o ~= route then
            o.lod = o.lod or line.levels(o.line)
            frame:polyline(o.lod:get(cam.mode == "3d" and math.max(0, k - 2) or k), other)
        end
    end
    if cam.mode == "3d" then
        -- The ground near the camera is finer than at its pivot.
        local k3 = math.max(0, k - 2)
        if settings.bold then
            draw_3d(frame, route.lod:get(k3), normals(k3), settings.color)
        else
            frame:polyline(route.lod:get(k3), settings.color)
        end
    else
        local box = view_box(frame, cam, mpc)
        local sets = runs(k)
        for n = 1, settings.bold and 3 or 1 do
            for _, run in ipairs(sets[n]) do
                if line.overlaps(run.box, box) then frame:polyline(run.pts, settings.color) end
            end
        end
    end
    local s = win and route.steps[step]
    if s then frame:point(s.lon, s.lat, "◉", "accent") end
end

-- While an end is chosen: a cross on the point Enter takes, open in the
-- middle, and a box above the bottom row saying what Enter and Esc do.
local function draw_choosing(frame)
    ---@cast choosing -nil
    local text = entry.choosing_text(choosing.label)
    if not frame.text_at then -- ttymap before 0.14
        frame:text_anchored("bottom", 1, text, "muted", { front = true })
        return
    end
    local cam = frame:camera()
    local c, r = frame:project(cam.lon, cam.lat)
    if c then
        for _, arm in ipairs(entry.CROSS) do
            frame:text_at(c + arm[1], r + arm[2], arm[3], settings.color, { reverse = true })
        end
    end
    -- Centred, but clear of the compass at the bottom right; light text
    -- on the route's color where the map is light.
    local box = entry.box_lines(text)
    local w, cols = fmt.width(box[1]), frame:area_width()
    local col = math.max(0, math.min((cols - w) // 2, cols - w - 16))
    local top = frame:area_height() - #box - 1
    local solid = ttymap.opt.render.style == "bright"
    for i, l in ipairs(box) do
        frame:text_at(col, top + i - 1, l, (i == 2 and not solid) and "body" or settings.color, { reverse = solid })
    end
end

function on_tick(frame)
    map_cols = frame:area_width()
    if boxing or choosing then
        labels = frame:labels()
        local cam = frame:camera()
        center_name = frame:place(cam.lon, cam.lat)
    end
    if choosing then draw_choosing(frame) end
    drain_route()
    if route then
        if want_fit then
            local box = want_fit == true and route.box or want_fit
            want_fit = false
            fit(frame, box)
        end
        draw(frame)
    end
    update_tick()
end

------------------------------------------------------------
-- Flying along the route
------------------------------------------------------------
local flying = nil -- { stop_key, reopen } while a flight runs

-- After the flight, or once the user takes the camera: the window comes
-- back as it was, the same turn selected.
local function landed()
    if not flying then return end
    if flying.stop_key then flying.stop_key:remove() end
    local reopen = flying.reopen
    flying = nil
    if reopen and not win then open_window() end
end

stop_flight = function()
    if follower then
        local f = follower
        follower = nil
        f:stop()
    end
    landed()
end

local function fly_along()
    if not route then return end
    stop_flight()
    local total = route.cum[#route.cum]
    local T = settings.fly_secs or flight.seconds(total / 1000)
    local speed = flight.speed(total, T)
    local t, heading = 0, nil
    local f
    f = ttymap.map.follow({
        on_cancel = function()
            if follower == f then follower = nil end
            landed()
        end,
    })
    follower = f
    flying = { reopen = win ~= nil }
    if win then
        win:close()
        win = nil
    end
    local ok, key = pcall(
        ttymap.register_keybind,
        { id = "directions_stop", key = "Esc", label = "Stop flying the route", invoke = stop_flight }
    )
    if ok then flying.stop_key = key end
    local handle
    handle = ttymap.on_tick(function(frame, dt)
        if follower ~= f or not route then
            handle:remove()
            return
        end
        t = t + dt
        local d = flight.position(t, T, total)
        local lon, lat = line.along(route.line, route.cum, d)
        -- Face a point some seconds ahead, and turn toward it no faster
        -- than settings.turn_rate, so a corner does not whip the camera.
        local alon, alat = line.along(route.line, route.cum, d + math.max(speed * 5, 200))
        local want = geo.bearing({ lon = lon, lat = lat }, { lon = alon, lat = alat })
        heading = heading or want or ttymap.map.camera().heading
        if want then heading = flight.turn(heading, want, settings.turn_rate, dt) end
        local zoom = flight.zoom(speed, lat, frame:area_width() / settings.cross_secs, 8, 17)
        f:set({ lon = lon, lat = lat, heading = heading, pitch = 60, mode = "3d", zoom = zoom })
        frame:text_anchored(
            "bottom",
            1,
            " Flying the route · Esc stops · any map key takes over ",
            "muted",
            { front = true }
        )
        if t >= T then
            handle:remove()
            if follower == f then follower = nil end
            f:stop()
            landed()
        end
    end)
end

------------------------------------------------------------
-- The ends, in ttymap's search box
------------------------------------------------------------
local function same(a, b)
    return a and b and a.name == b.name and math.abs(a.lon - b.lon) < 1e-6 and math.abs(a.lat - b.lat) < 1e-6
end

local function remember_place(p)
    for i = #recent, 1, -1 do
        if same(recent[i], p) then table.remove(recent, i) end
    end
    table.insert(recent, 1, { name = p.name, lon = p.lon, lat = p.lat, kind = "recent" })
    while #recent > RECENT do
        table.remove(recent)
    end
end

local function center_row()
    local cam = ttymap.map.camera()
    return {
        name = center_name and ("Map center, " .. center_name) or "Map center",
        short = "Map center",
        lon = cam.lon,
        lat = cam.lat,
        kind = "center",
    }
end

local function quick()
    local out = { center_row() }
    local saved = location.cached()
    if saved then out[#out + 1] = { name = "Saved location", lon = saved.lon, lat = saved.lat, kind = "saved" } end
    for _, p in ipairs(recent) do
        out[#out + 1] = p
    end
    return out
end

local function fold(s)
    return (s:gsub("[A-Z]", function(c) return string.char(c:byte() + 32) end))
end

-- The names on screen that contain `q`, as `/` finds them.
local function on_screen(q)
    local out, seen, fq = {}, {}, fold(q)
    for _, l in ipairs(labels) do
        if fold(l.text):find(fq, 1, true) and not seen[l.text] then
            seen[l.text] = true
            out[#out + 1] = { name = l.text, lon = l.lon, lat = l.lat, kind = l.kind or "in view" }
        end
    end
    return out
end

-- "Tokyo Skytree, 2, Oshiage 1, ..." is "Tokyo Skytree".
local function short(c)
    local n = c.short or c.name
    return n:match("^([^,;]+)") or n
end

local function place_of(c) return { name = short(c), lon = c.lon, lat = c.lat } end

local function request_route()
    step = 0
    M.request()
end

local function closed()
    boxing = false
    update_tick()
end

local open_box

-- What a box's callback asked for, once the box is no longer open.
local function follow(action)
    if action and action.switch then
        open_box(action.switch)
    else
        closed()
    end
end

local function stop_choosing()
    local c = choosing
    if not c then return end
    choosing = nil
    for _, k in ipairs(c.keys) do
        k:remove()
    end
    if c.reopen then open_window() end
    update_tick()
end

-- The box goes away and the map takes every key but Enter, which takes
-- the center, and Esc, which opens `from_box` again.
local function choose(label, from_box, pick)
    choosing = { label = label, keys = {}, reopen = win ~= nil }
    if win then
        win:close()
        win = nil
    end
    choosing.keys[1] = ttymap.register_keybind({
        id = "directions_take",
        key = "Enter",
        label = "Take the map center",
        invoke = function()
            stop_choosing()
            follow(pick(place_of(center_row())))
        end,
    })
    choosing.keys[2] = ttymap.register_keybind({
        id = "directions_back",
        key = "Esc",
        label = "Back to the box",
        invoke = function()
            stop_choosing()
            open_box(from_box)
        end,
    })
    boxing = false
    update_tick()
    return { close = true }
end

-- The box for `label`: `pick(place)` and `back()` give its next action.
local function box(label, pick, back)
    return entry.typing({
        label = label,
        quick = quick,
        screen = on_screen,
        cols = function() return map_cols end,
        center = function() return ttymap.map.camera() end,
        pick = function(c) return pick(place_of(c)) end,
        back = back,
        choose = function(from_box) return choose(label, from_box, pick) end,
    })
end

-- The box goes away with Enter or Esc on any path: `done` marks it so.
local function finish(action)
    if action == nil or action.close then closed() end
    return action
end

-- From, then To, then the route. Esc in To goes back to From; Esc in
-- From leaves everything as it was.
local function ask_both()
    local from
    local ask_from
    local function ask_to()
        return box("To", function(p)
            ends.from, ends.to = from, p
            remember_place(from)
            remember_place(p)
            request_route()
            return finish(nil)
        end, function() return { switch = ask_from() } end)
    end
    ask_from = function()
        return box("From", function(p)
            from = p
            return { switch = ask_to() }
        end, function() return finish(nil) end)
    end
    return ask_from()
end

-- One end only, from the window.
local function ask_one(which)
    return box(which == "from" and "From" or "To", function(p)
        ends[which] = p
        remember_place(p)
        if ends.from and ends.to then request_route() end
        return finish(nil)
    end, function() return finish(nil) end)
end

open_box = function(spec)
    stop_choosing()
    boxing = true
    update_tick()
    ttymap.palette.open(spec)
end

------------------------------------------------------------
-- The window: only with a route
------------------------------------------------------------
-- What the window shows, fitted to its rows; `cache.selected` is the
-- selected turn's item.
local cache = { key = nil, items = nil, selected = nil }

local function build_items(width)
    local slow = job ~= nil and ttymap.now() - job.sent > SLOW
    local key = table.concat({
        width,
        win_rows,
        step,
        profile,
        tostring(route),
        tostring(status),
        tostring(job),
        tostring(waiting),
        tostring(ends.from),
        tostring(ends.to),
        tostring(slow),
    }, "|")
    if cache.key == key then return cache.items end
    local journey = (route and route.legs) or (not route and JOURNEY[profile_name()])
    local lines = journey and panel.transit_lines or panel.lines
    local items, selected = lines({
        from = ends.from,
        to = ends.to,
        route = route,
        step = step,
        status = status,
        pending = job ~= nil or waiting ~= nil,
        slow = slow,
        profile = route and route.profile,
        profile_name = PROFILE_NAME[route and route.profile or profile_name()],
    }, width, win_rows)
    cache.key, cache.items, cache.selected = key, items, selected
    return items
end

local function move(dir)
    if not route then return end
    step = math.max(1, math.min(#route.steps, step + dir))
    go_to_step(step)
end

-- The next of the answer's journeys or routes, the first again after the last.
local function next_journey()
    if not (route and route.list and #route.list > 1) then return end
    show(route.list[route.index % #route.list + 1])
end

local function set_profile(dir)
    profile = (profile - 1 + dir) % #PROFILES + 1
    if ends.from and ends.to then request_route() end
end

local function swap()
    ends.from, ends.to = ends.to, ends.from
    if ends.from and ends.to then request_route() end
end

local function close_window()
    if win then win:close() end
    win = nil
    update_tick()
end

local function clear_all()
    clear_route()
    ends.from, ends.to = nil, nil
    step = 0
    close_window()
end

local function handle_key(key)
    local char = key.code == "Char" and not key.ctrl and not key.alt and key.char
    if key.ctrl and key.char == "x" then
        clear_all()
        return
    end
    if key.code == "Left" then
        set_profile(-1)
        return
    end
    if key.code == "Right" or char == "m" then
        set_profile(1)
        return
    end
    if window.up_pressed(key) or char == "k" then
        move(-1)
        return
    end
    if window.down_pressed(key) or char == "j" then
        move(1)
        return
    end
    if key.code == "Enter" then
        local s = route and route.steps[step]
        if s then ttymap.map.fly({ lon = s.lon, lat = s.lat, zoom = 17 }, { duration = 0.5 }) end
    elseif char == "f" then
        open_box(ask_one("from"))
    elseif char == "t" then
        open_box(ask_one("to"))
    elseif char == "s" then
        swap()
    elseif char == "p" then
        fly_along()
    elseif char == "n" then
        next_journey()
    elseif window.is_close_key(key) then
        close_window()
    else
        return { ignore = true }
    end
end

open_window = function()
    if win then return end
    local spec = {
        name = "directions",
        place = "right",
        keys = {
            { key = "f / t", label = "change From / To" },
            { key = "m, ← →", label = "car, bicycle, foot, train & bus, train, bus" },
            { key = "s", label = "swap From and To" },
            { key = "j/k, ↑ ↓", label = "move through the turns or legs" },
            { key = "n", label = "the next route or journey" },
            { key = "Enter", label = "go close to the turn or stop" },
            { key = "p", label = "fly along the route (3D)" },
            { key = "C-x", label = "clear the route" },
            { key = "q / Esc", label = "close (the route stays)" },
            { key = "Wrong road?", label = "openstreetmap.org/fixthemap" },
        },
        items = function(width, _, _, height)
            win_width, win_rows = width, height or GUESS_ROWS
            return build_items(width)
        end,
        selected = function()
            build_items(win_width)
            return cache.selected
        end,
        handle_key = handle_key,
    }
    local sized = { width = SIZE.width, height = SIZE.height } ---@type table<string, any>
    for k, v in pairs(spec) do
        sized[k] = v
    end
    local ok, w = pcall(ttymap.window.open, sized)
    -- A ttymap before window sizes knows no `width` or `height`.
    local err = not ok and tostring(w) or ""
    if err:find('unknown field "height"', 1, true) or err:find('unknown field "width"', 1, true) then
        w = ttymap.window.open(spec)
    elseif not ok then
        error(w, 0)
    end
    win = w
    update_tick()
end

-- `D`: the box for From, then To. During a flight it only stops it.
local function directions()
    if flying then
        stop_flight()
        return
    end
    open_box(ask_both())
end

-- "Show the route": the window again after it was closed.
local function show_route()
    if route or status then
        open_window()
    else
        directions()
    end
end

--- Set both ends and the profile at once and ask for the route, for
--- scripts: `place` is `{ name, lon, lat }`.
function M.route(from, to, by)
    ends.from = { name = from.name, lon = from.lon, lat = from.lat }
    ends.to = { name = to.name, lon = to.lon, lat = to.lat }
    for i, p in ipairs(PROFILES) do
        if p == by then profile = i end
    end
    remember_place(ends.from)
    remember_place(ends.to)
    request_route()
end

M.request = request
M.open, M.clear, M.fly_along, M.stop_flight = directions, clear_all, fly_along, stop_flight
M.show = show_route
--- What the plugin holds, for tests and scripts.
function M.state()
    return {
        ends = ends,
        profile = PROFILES[profile],
        route = route,
        status = status,
        pending = job ~= nil or waiting ~= nil,
        tick = tick ~= nil,
        step = step,
        boxing = boxing,
        choosing = choosing and choosing.label,
        recent = recent,
        window = win ~= nil,
        rows = win_rows,
    }
end
M.handle_key = handle_key
M.select = function(i)
    step = i
    go_to_step(i)
end

function M.setup(opts)
    settings = options.merge({
        key = "D",
        url = osrm.DEFAULT_URL,
        transit_url = motis.DEFAULT_URL,
        color = (ttymap.opt.render.style == "bright") and "#af00af" or "#ff5fff",
        cache_secs = 0,
        fly_secs = false, -- false: by the route's length (flight.seconds)
        cross_secs = 16, -- the ground crosses the screen in this many seconds
        turn_rate = 45, -- degrees a second the camera turns at most
        width_3d = 1.2, -- dots between the 3D line and each of its side lines
        bold = true,
    }, opts)
    ttymap.register_palette_command({
        id = "directions",
        key = settings.key,
        label = "Directions",
        invoke = directions,
    })
    ttymap.register_palette_command({ id = "directions_show", label = "Show the route", invoke = show_route })
    ttymap.register_palette_command({ id = "directions_clear", label = "Clear directions", invoke = clear_all })
end

return M
