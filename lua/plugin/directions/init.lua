-- directions — the way from one place to another: the route as a line
-- on the map, flat and 3D, its distance and time, and the list of
-- turns. One window: From, To, By, then the turns. Routes come from
-- OSRM (FOSSGIS by default), one request per route asked for.

local options = require "ttymap.options"
local places = require "plugin.directions.places"
local location = require "ttymap.location"
local attribution = require "ttymap.attribution"
local geo = require "ttymap.geo"
local fmt = require "ttymap.fmt"
local window = require "ttymap.window"
local osrm = require "plugin.directions.osrm"
local line = require "plugin.directions.line"
local flight = require "plugin.directions.flight"

local M = {}

local PROFILE_WORD = { car = "by car", bike = "by bicycle", foot = "on foot" }
local CREDIT = "Directions: OSRM by FOSSGIS, © OpenStreetMap contributors"
local FIX = "Wrong? openstreetmap.org/fixthemap"
local FROM, TO, BY = 1, 2, 3

local settings
local win, tick, marks, credit, follower
local fields = { { label = "From" }, { label = "To" } }
local profile = 1
local sel = FROM
local cand = nil          -- { field, list, sel, job, query }
local route = nil         -- osrm.parse's, with lod, cum, box, profile
local job = nil           -- { job, url, dest } while a route is fetched
local status = nil        -- a quiet line: why there is no route
local labels = {}         -- the last frame's names, for searching the view
local win_width = 40      -- the window's width inside, as items() last got it
local want_fit = false
local last_request = { now = -math.huge, os = 0 }
local waiting = nil       -- a request held back by the rate limit
local memo, memo_order = {}, {}

------------------------------------------------------------
-- The tick: only while the window is open, a request is in flight,
-- or a route is shown.
------------------------------------------------------------
local on_tick

local function needed()
    return win ~= nil or job ~= nil or waiting ~= nil or (cand and cand.job) or route ~= nil
end

local function update_tick()
    if needed() and not tick then
        tick = ttymap.on_tick(on_tick)
    elseif not needed() and tick then
        tick:remove()
        tick = nil
    end
end

------------------------------------------------------------
-- Places
------------------------------------------------------------
local function quick_choices()
    local out = {}
    local cam = ttymap.map.camera()
    out[#out + 1] = { name = "Map center", lon = cam.lon, lat = cam.lat, kind = "here", quick = true }
    local saved = location.cached()
    if saved then
        out[#out + 1] = { name = "Saved location", lon = saved.lon, lat = saved.lat, kind = "saved", quick = true }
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
            out[#out + 1] = { name = l.text, lon = l.lon, lat = l.lat, kind = "in view" }
        end
    end
    return out
end

local function search(field)
    local q = (fields[field].text or ""):match("^%s*(.-)%s*$")
    if q == "" then
        cand = { field = field, list = quick_choices(), sel = 1 }
    else
        cand = { field = field, list = on_screen(q), sel = 1, query = q,
                 job = places.start(q, ttymap.map.camera()) }
    end
    update_tick()
end

local function drain_search()
    if not (cand and cand.job) then return end
    local found, all = cand.job:try_take()
    if not found and not all then return end
    cand.job = nil
    if not found then
        cand.err = "search failed: " .. tostring(all)
    else
        local on = cand.list
        if places.station_like(cand.query) then
            -- The stations found first; what the map shows by that name may be an exit.
            local list, k = {}, 1
            while found[k] and found[k].kind == "station" do list[#list + 1] = found[k]; k = k + 1 end
            for _, c in ipairs(on) do list[#list + 1] = c end
            for j = k, #found do list[#list + 1] = found[j] end
            cand.list = list
        else
            for _, c in ipairs(found) do cand.list[#cand.list + 1] = c end
        end
        -- Folded stations stay reachable: the last row lists every hit.
        if type(all) == "table" and #all > #found then
            local list = {}
            for _, c in ipairs(on) do list[#list + 1] = c end
            for _, c in ipairs(all) do list[#list + 1] = c end
            cand.list[#cand.list + 1] = { name = string.format("Show all %d places", #list),
                all = list, kind = "" }
        end
        if #cand.list == 0 then cand.err = "nothing found for " .. cand.query end
    end
end

------------------------------------------------------------
-- Routes
------------------------------------------------------------
local function profile_name() return osrm.PROFILES[profile] end

local stop_flight  -- defined with the flight below

local function clear_route()
    route, status = nil, nil
    if job then job.job:cancel(); job = nil end
    waiting = nil
    if marks then marks:remove(); marks = nil end
    if credit then credit:remove(); credit = nil end
    if stop_flight then stop_flight() end
end

local function show(r, dest_name)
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
    if not credit then credit = attribution.add(CREDIT) end
    want_fit = true
end

local function remember(url, value)
    if not memo[url] then memo_order[#memo_order + 1] = url end
    memo[url] = value
    while #memo_order > 8 do memo[table.remove(memo_order, 1)] = nil end
end

local function send(url, dest)
    last_request.now, last_request.os = ttymap.now(), os.time()
    local j
    if settings.cache_secs > 0 then
        j = ttymap.http.fetch_cached(url, settings.cache_secs)
    else
        j = ttymap.http.fetch(url)
    end
    job = { job = j, url = url, dest = dest }
end

-- FOSSGIS asks for at most one request a second.
local function may_send()
    return ttymap.now() - last_request.now >= 1 and os.time() > last_request.os
end

local function request()
    local a, b = fields[FROM].place, fields[TO].place
    clear_route()
    if not (a and b) then update_tick(); return end
    local url = osrm.url(settings.url, profile_name(), a, b)
    local hit = memo[url]
    if hit then
        if hit.route then show(hit.route, b.name) else status = hit.err end
    elseif may_send() then
        send(url, b.name)
    else
        waiting = { url = url, dest = b.name }
    end
    update_tick()
end

local function drain_route()
    if waiting and not job and may_send() then
        send(waiting.url, waiting.dest)
        waiting = nil
    end
    if not job then return end
    local body, err = job.job:try_take()
    if not body and not err then return end
    local url, dest = job.url, job.dest
    job = nil
    if err then
        -- OSRM answers NoRoute and NoSegment with HTTP 400, and the
        -- fetch drops the body that says which.
        if err:match("^http 400") then
            status = "No route between these places."
            remember(url, { err = status })
        elseif err:match("^http") then
            status = "The routing service refused: " .. err .. "."
        else
            status = "No answer from the routing service (" .. err .. ")."
        end
        return
    end
    local answer, perr = ttymap.json.parse(body)
    local r, why = nil, perr
    if answer then r, why = osrm.parse(answer, dest) end
    if r then
        remember(url, { route = r })
        show(r, dest)
    else
        status = "No route: " .. tostring(why) .. "."
        remember(url, { err = status })
    end
end

------------------------------------------------------------
-- The map
------------------------------------------------------------
local function go_to_step(i)
    local s = route and route.steps[i]
    if not s then return end
    local cam = ttymap.map.camera()
    ttymap.map.fly({ lon = s.lon, lat = s.lat, zoom = math.max(cam.zoom, 16) }, { duration = 0.4 })
end

local function fit(frame)
    local cols, rows = frame:area_width(), frame:area_height()
    -- The window covers the right of the map: fit the route beside it.
    local open = win and math.max(20, cols - win_width - 4) or cols
    local cam = line.fit(route.box, open, rows, 0.85)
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

-- Unit normals of the line of level `k`, in metres east and north: the
-- way to move each point to draw the line beside itself.
local function normals(k)
    route.normals = route.normals or {}
    if not route.normals[k] then
        local pts = route.lod:get(k)
        local out, n = {}, #pts
        for i = 1, n do
            local a, b = pts[math.max(1, i - 1)], pts[math.min(n, i + 1)]
            local c = math.cos(math.rad(pts[i][2]))
            local dx, dy = (b[1] - a[1]) * c, b[2] - a[2]
            local len = math.sqrt(dx * dx + dy * dy)
            out[i] = len > 0 and { -dy / len, dx / len } or { 0, 0 }
        end
        route.normals[k] = out
    end
    return route.normals[k]
end

-- In 3D a dot covers more ground the farther it is, so the line is drawn
-- again on each side by a dot's width at that point's distance from the
-- eye: three dots thick near and far.
local function draw_3d(frame, k)
    local eye = frame:eye()
    local pts = route.lod:get(k)
    if not eye then frame:polyline(pts, settings.color); return end
    local nor = normals(k)
    local per_metre = 2 * math.tan(math.rad(eye.fov / 2)) / frame:area_width() / 2 * settings.width_3d
    local left, right = {}, {}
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
    end
    frame:polyline(pts, settings.color)
    frame:polyline(left, settings.color)
    frame:polyline(right, settings.color)
end

local function draw(frame)
    local cam = frame:camera()
    local mpc = frame:meters_per_cell() or (40075016 * math.cos(math.rad(cam.lat)) / (2 ^ cam.zoom * 128))
    local k = line.level_for(mpc)
    if cam.mode == "3d" then
        -- The ground near the camera is finer than at its pivot.
        local k3 = math.max(0, k - 2)
        if settings.bold then draw_3d(frame, k3) else frame:polyline(route.lod:get(k3), settings.color) end
    else
        local box = view_box(frame, cam, mpc)
        local sets = runs(k)
        for n = 1, settings.bold and 3 or 1 do
            for _, run in ipairs(sets[n]) do
                if line.overlaps(run.box, box) then frame:polyline(run.pts, settings.color) end
            end
        end
    end
    local i = sel - BY
    local s = win and route.steps[i]
    if s then frame:point(s.lon, s.lat, "◉", "accent") end
end

function on_tick(frame)
    if win then labels = frame:labels() end
    drain_search()
    drain_route()
    if route then
        if want_fit then want_fit = false; fit(frame) end
        draw(frame)
    end
    update_tick()
end

------------------------------------------------------------
-- Flying along the route
------------------------------------------------------------
local open_window  -- defined with the window below
local flying = nil  -- { stop_key, reopen } while a flight runs

-- After the flight, or once the user takes the camera: the window comes
-- back as it was, the same turn selected.
local function landed()
    if not flying then return end
    if flying.stop_key then flying.stop_key:remove() end
    local reopen = flying.reopen
    flying = nil
    if reopen and not win then open_window() end
end

function stop_flight()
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
    f = ttymap.map.follow({ on_cancel = function()
        if follower == f then follower = nil end
        landed()
    end })
    follower = f
    flying = { reopen = win ~= nil }
    if win then win:close(); win = nil; cand = nil end
    local ok, key = pcall(ttymap.register_keybind, { id = "directions_stop", key = "Esc",
        label = "Stop flying the route", invoke = stop_flight })
    if ok then flying.stop_key = key end
    local handle
    handle = ttymap.on_tick(function(frame, dt)
        if follower ~= f or not route then handle:remove(); return end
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
        frame:text_anchored("bottom", 1, " Flying the route · Esc stops · any map key takes over ",
            "muted", { front = true })
        if t >= T then
            handle:remove()
            if follower == f then follower = nil end
            f:stop()
            landed()
        end
    end)
end

------------------------------------------------------------
-- The window
------------------------------------------------------------
local function span(text, style) return { text = text, style = style } end

local function field_line(i)
    local f = fields[i]
    local editing = sel == i
    local text = f.text or ""
    local shown = text ~= "" and text or (editing and "" or "—")
    local spans = { span(string.format("%-5s ", f.label), "muted"),
                    span(shown, f.place and "accent" or "body") }
    if editing then spans[#spans + 1] = span("▏", "accent") end
    return { spans }
end

local function by_line()
    local spans = { span("By    ", "muted") }
    for i, p in ipairs(osrm.PROFILES) do
        local name = ({ car = "car", bike = "bicycle", foot = "foot" })[p]
        spans[#spans + 1] = span(i == profile and ("[" .. name .. "]") or (" " .. name .. " "),
            i == profile and "accent" or "muted")
    end
    return { spans }
end

-- `s` cut to `cols` display columns, with "…" when cut.
local function cut(s, cols)
    if fmt.width(s) <= cols then return s end
    local out = ""
    for _, c in utf8.codes(s) do
        local ch = utf8.char(c)
        if fmt.width(out .. ch) > cols - 1 then break end
        out = out .. ch
    end
    return out .. "…"
end

local function candidate_items(items, width)
    if cand.err and #cand.list == 0 then
        items[#items + 1] = { { span("  " .. cand.err, "muted") } }
    end
    for i, c in ipairs(cand.list) do
        local mark = i == cand.sel and "› " or "  "
        local kind = c.kind and ("  " .. c.kind .. (c.more and (" +" .. c.more) or "")) or ""
        local name = cut(c.name, math.max(8, width - 2 - fmt.width(kind)))
        items[#items + 1] = { { span(mark .. name, i == cand.sel and "highlight" or "body"),
                                span(kind, "muted") } }
    end
    if cand.job then items[#items + 1] = { { span("  searching…", "muted") } } end
    if not cand.job and #cand.list > 0 then
        items[#items + 1] = { { span("  Enter take it   Esc back", "muted") } }
    end
end

local function route_items(items, width)
    if job or waiting then
        items[#items + 1] = { { span("Finding the way…", "muted") } }
        return
    end
    if status then
        items[#items + 1] = { { span(status, "muted") } }
        return
    end
    if not route then
        local hint = fields[FROM].place and fields[TO].place and "" or "Type a place and press Enter."
        if hint ~= "" then items[#items + 1] = { { span(hint, "muted") } } end
        return
    end
    items[#items + 1] = { { span(osrm.distance(route.distance), "accent"),
                            span("  " .. osrm.duration(route.duration), "accent"),
                            span("  " .. PROFILE_WORD[route.profile], "muted") } }
    local avail = math.max(10, width - 11)
    for _, s in ipairs(route.steps) do
        local dist = s.distance > 0 and osrm.distance(s.distance) or ""
        local lines = fmt.wrap(s.text, avail, 3)
        local item = { { span(s.arrow, "accent"), span(string.format(" %7s  ", dist), "muted"),
                         span(lines[1] or "", "body") } }
        for j = 2, #lines do item[j] = { span(string.rep(" ", 11) .. lines[j], "body") } end
        items[#items + 1] = item
    end
    items[#items + 1] = { { span(FIX, "muted") } }
end

-- Rows: From, To, By, then the candidates or the summary and the turns.
local cache = { key = nil, items = nil }

local function build_items(width)
    local c = cand
    local key = table.concat({ width, sel, profile, tostring(route), tostring(status),
        tostring(job), tostring(waiting), fields[FROM].text or "", fields[TO].text or "",
        tostring(fields[FROM].place), tostring(fields[TO].place), tostring(c),
        c and c.sel or 0, c and #c.list or 0, tostring(c and c.job), tostring(c and c.err) }, "|")
    if cache.key == key then return cache.items end
    local items = { field_line(FROM), field_line(TO), by_line() }
    if cand then candidate_items(items, width) else route_items(items, width) end
    cache.key, cache.items = key, items
    return items
end

local function selected_row()
    if cand then return BY + cand.sel end
    if sel > BY and route then return BY + 1 + (sel - BY) end
    return sel
end

local function edit(i, text)
    fields[i].text, fields[i].place = text, nil
    cand = nil
    if route or status or job then clear_route() end
end

-- "Tokyo Skytree, 2, Oshiage 1, ..." is "Tokyo Skytree".
local function short(name)
    return name:match("^([^,;]+)") or name
end

local function pick(c)
    if c.all then
        cand.list, cand.sel = c.all, 1
        return
    end
    local i = cand.field
    local name = c.short or short(c.name)
    fields[i].text, fields[i].place = name, { lon = c.lon, lat = c.lat, name = name }
    cand = nil
    if fields[FROM].place and fields[TO].place then
        sel = BY
        request()
    else
        sel = fields[FROM].place and TO or FROM
    end
end

local function move(dir)
    local last = BY + (route and #route.steps or 0)
    sel = math.max(FROM, math.min(last, sel + dir))
    if sel > BY then go_to_step(sel - BY) end
end

local function set_profile(dir)
    profile = (profile - 1 + dir) % #osrm.PROFILES + 1
    if fields[FROM].place and fields[TO].place then request() end
end

local function close_window()
    if win then win:close() end
    win, cand = nil, nil
    labels = {}
    update_tick()
end

local function clear_all()
    clear_route()
    fields[FROM].text, fields[FROM].place = nil, nil
    fields[TO].text, fields[TO].place = nil, nil
    cand, sel = nil, FROM
    update_tick()
end

local function handle_key(key)
    local char = key.code == "Char" and not key.ctrl and not key.alt and key.char
    if key.ctrl and key.char == "x" then clear_all(); return end
    if key.code == "Left" then set_profile(-1); return end
    if key.code == "Right" then set_profile(1); return end
    if cand then
        if window.up_pressed(key) then cand.sel = window.cycle(cand.sel, #cand.list, -1)
        elseif window.down_pressed(key) then cand.sel = window.cycle(cand.sel, #cand.list, 1)
        elseif key.code == "Enter" then if cand.list[cand.sel] then pick(cand.list[cand.sel]) end
        elseif key.code == "Esc" then cand = nil
        elseif sel <= TO and (char or key.code == "Backspace") then cand = nil; return handle_key(key)
        end
        return
    end
    if key.code == "Tab" then sel = sel == FROM and TO or FROM; return end
    if key.code == "BackTab" then sel = sel == TO and FROM or TO; return end
    if window.up_pressed(key) then move(-1); return end
    if window.down_pressed(key) then move(1); return end
    if sel <= TO then
        local text = fields[sel].text or ""
        if key.code == "Enter" then search(sel)
        elseif key.code == "Esc" then close_window()
        elseif key.code == "Backspace" then
            local at = utf8.offset(text, -1)
            if at then edit(sel, text:sub(1, at - 1)) end
        elseif key.ctrl and key.char == "u" then edit(sel, "")
        elseif char then
            edit(sel, (fields[sel].place and "" or text) .. char)
        else
            return { ignore = true }
        end
        return
    end
    if key.code == "Enter" and sel > BY then
        local s = route and route.steps[sel - BY]
        if s then ttymap.map.fly({ lon = s.lon, lat = s.lat, zoom = 17 }, { duration = 0.5 }) end
    elseif char == "j" then move(1)
    elseif char == "k" then move(-1)
    elseif char == "p" then fly_along()
    elseif char == "f" or char == "t" then sel = char == "f" and FROM or TO
    elseif window.is_close_key(key) then close_window()
    else
        return { ignore = true }
    end
end

local function open()
    if flying then
        local had = flying.reopen
        stop_flight()
        if had then return end
    end
    if win then
        if not win:show() then close_window() end
        return
    end
    win = ttymap.window.open({
        name = "directions",
        place = "right",
        keys = {
            { key = "Enter", label = "search the field / take a place / go to the turn" },
            { key = "Tab", label = "From / To" },
            { key = "← →", label = "car, bicycle or foot" },
            { key = "C-n/C-p j/k", label = "move through the turns" },
            { key = "p", label = "fly along the route (3D)" },
            { key = "C-x", label = "clear the route" },
            { key = "q / Esc", label = "close (the route stays)" },
        },
        items = function(width) win_width = width; return build_items(width) end,
        selected = function() return selected_row() end,
        handle_key = handle_key,
    })
    update_tick()
end

--- Set both ends and the profile at once and ask for the route, for
--- scripts: `place` is `{ name, lon, lat }`.
function M.route(from, to, by)
    for i, p in ipairs({ from, to }) do
        fields[i].text, fields[i].place = p.name, { lon = p.lon, lat = p.lat, name = p.name }
    end
    for i, p in ipairs(osrm.PROFILES) do
        if p == by then profile = i end
    end
    cand, sel = nil, BY
    request()
end

open_window = open
M.open, M.clear, M.fly_along, M.stop_flight = open, clear_all, fly_along, stop_flight
--- What the window holds, for tests and scripts.
function M.state()
    return { fields = fields, profile = profile_name(), route = route, status = status,
             pending = job ~= nil or waiting ~= nil, tick = tick ~= nil, sel = sel, cand = cand }
end
--- For pictures and tests: put text in a field and select it.
function M.type(i, text) sel = i; edit(i, text) end
M.search, M.handle_key, M.select = search, handle_key, function(i) sel = BY + i; go_to_step(i) end

function M.setup(opts)
    settings = options.merge({
        key = "D",
        url = osrm.DEFAULT_URL,
        color = (ttymap.opt.render.style == "bright") and "#af00af" or "#ff5fff",
        cache_secs = 0,
        fly_secs = false,   -- false: by the route's length (flight.seconds)
        cross_secs = 16,    -- the ground crosses the screen in this many seconds
        turn_rate = 45,     -- degrees a second the camera turns at most
        width_3d = 1.2,     -- dots between the 3D line and each of its side lines
        bold = true,
    }, opts)
    ttymap.register_palette_command({ id = "directions", key = settings.key,
        label = "Directions", invoke = open })
    ttymap.register_palette_command({ id = "directions_clear", label = "Clear directions",
        invoke = function() clear_all(); close_window() end })
end

return M
