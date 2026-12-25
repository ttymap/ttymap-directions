-- Places entered in ttymap's own search box (`ttymap.palette.open`):
-- a box to type in, a box of results, and for a station's name a box of
-- everything that is not a station. The boxes switch into each other in
-- place; the caller decides what a chosen place and Esc lead to.

local fmt = require "ttymap.fmt"
local geo = require "ttymap.geo"
local places = require "plugin.directions.places"

local M = {}

-- The box's layout (ttymap-tui palette/panel.rs): two thirds of the map,
-- 40 at least, inside a border; "> " before a row and a 16-column hint
-- after it, one column apart.
local HINT, HIGHLIGHT, BORDER, GAP = 16, 2, 2, 1

--- Columns a row's label and kind share in a box over a map `cols` wide.
function M.label_cols(cols)
    local box = math.min(math.max(40, cols * 2 // 3), cols - 2)
    return math.max(10, box - BORDER - HIGHLIGHT - GAP - HINT)
end

local function fold(s)
    return (s:gsub("[A-Z]", function(c) return string.char(c:byte() + 32) end))
end

--- `s` cut to `cols` display columns, with "…" when cut.
function M.cut(s, cols)
    if fmt.width(s) <= cols then return s end
    local out, w = {}, 0
    for _, c in utf8.codes(s) do
        local ch = utf8.char(c)
        local cw = fmt.width(ch)
        if w + cw > cols - 1 then break end
        out[#out + 1] = ch
        w = w + cw
    end
    return table.concat(out) .. "…"
end

--- A place's name and as much of its address as `cols` columns hold:
--- "東京駅(改札外), Marunouchi 1, Chiyoda, Tokyo, …". Repeated parts and
--- postcodes are left out.
function M.label(name, cols)
    local parts, seen = {}, {}
    for p in (name .. ","):gmatch("%s*([^,;]-)%s*[,;]") do
        if p ~= "" and not seen[p] and not p:match("^%d[%d%-]*$") then
            seen[p] = true
            parts[#parts + 1] = p
        end
    end
    if #parts == 0 then return M.cut(name, cols) end
    local out = parts[1]
    for i = 2, #parts do
        local next = out .. ", " .. parts[i]
        if fmt.width(next) > cols then
            if fmt.width(out) + 3 <= cols then out = out .. ", …" end
            return M.cut(out, cols)
        end
        out = next
    end
    return M.cut(out, cols)
end

local function merc(lat) return math.log(math.tan(math.pi / 4 + math.rad(math.max(-85, math.min(85, lat))) / 2)) end

--- How far and which way `c` is from `from`, as ttymap's search shows it.
function M.hint(from, c)
    local d = geo.distance(from, c)
    local dx = math.rad(geo.wrap_lon(c.lon - from.lon))
    local dir = geo.compass(math.deg(math.atan(dx, merc(c.lat) - merc(from.lat))))
    if d < 1000 then return string.format("%d m %s", math.floor(d / 10 + 0.5) * 10, dir) end
    if d < 100000 then return string.format("%.1f km %s", d / 1000, dir) end
    return string.format("%d km %s", math.floor(d / 1000 + 0.5), dir)
end

--- A place as a row of the box over a map `cols` wide.
function M.item(c, cols, from)
    local kind = c.kind or ""
    if c.more then kind = kind .. " +" .. c.more end
    local room = M.label_cols(cols)
    local label_room = kind ~= "" and room - 2 - fmt.width(kind) or room
    if label_room < 12 then
        kind, label_room = "", room
    end
    return {
        label = c.lon and M.label(c.name, label_room) or M.cut(c.name, label_room),
        kind = kind,
        hint = (c.lon and from) and M.hint(from, c) or "",
        color = c.color,
    }
end

--- The rows of a station query's results: the stations, then one row
--- that opens everything else (on-screen names, other hits, the hits a
--- station row folds in). Nil when the answer holds no station.
function M.split(rows, all, screen)
    local stations, shown = {}, {}
    for _, r in ipairs(rows) do
        if r.kind == "station" then
            stations[#stations + 1] = r
            if r.src then shown[r.src] = true end
        end
    end
    if #stations == 0 then return nil end
    local rest = {}
    for _, c in ipairs(screen) do
        rest[#rest + 1] = c
    end
    for _, c in ipairs(all or rows) do
        if not shown[c] and not c.src then rest[#rest + 1] = c end
    end
    return stations, rest
end

--- Rows of `list` whose name contains `q`, case folded.
function M.narrow(list, q)
    if q == "" then return list end
    local out, fq = {}, fold(q)
    for _, c in ipairs(list) do
        if fold(c.name):find(fq, 1, true) then out[#out + 1] = c end
    end
    return out
end

--[[
`ctx`:
  label        "From" or "To"
  quick()      places for an empty box, the map's center first
  screen(q)    names on screen that contain q
  cols()       the map's width
  center()     the map's center, for distances
  pick(place)  a place was chosen: returns the box's next action
  back()       Esc in the typing box: returns the box's next action
  choose(box)  "Choose on the map": returns the box's next action; Esc
               while choosing comes back to `box`
]]

local CHOOSE = { name = "Choose on the map", choose = true }

--- What Enter and Esc do while `label` is chosen on the map.
function M.choosing_text(label) return label .. ": Enter takes the center · Esc back to the box" end

--- `text` in a box of three lines.
function M.box_lines(text)
    local bar = string.rep("─", fmt.width(text) + 2)
    return { "╭" .. bar .. "╮", "│ " .. text .. " │", "╰" .. bar .. "╯" }
end

--- The cross on the map's center, as { col, row, cells } from its cell:
--- solid arms that touch it, so that only the cell Enter takes is open.
M.CROSS = { { -2, 0, "  " }, { 1, 0, "  " }, { 0, -1, " " }, { 0, 1, " " } }

local results_spec

--- The box to type a place in.
function M.typing(ctx)
    local rows, q = {}, ""
    -- Filled again for each look, so the center row is where the map is.
    local function fill()
        rows = {}
        local quick = ctx.quick()
        table.insert(quick, math.min(2, #quick + 1), CHOOSE)
        if q == "" then
            rows = quick
            return
        end
        rows[1] = { name = "Search the world for “" .. q .. "”", search = q, kind = "Enter" }
        for _, c in ipairs(M.narrow(quick, q)) do
            rows[#rows + 1] = c
        end
        for _, c in ipairs(ctx.screen(q)) do
            rows[#rows + 1] = c
        end
    end
    local self
    self = {
        prompt = ctx.label .. ": ",
        submit_mode = "on_each_key",
        filter = function(s) q = s:match("^%s*(.-)%s*$") or "" end,
        items = function()
            fill()
            local cols, from, out = ctx.cols(), ctx.center(), {}
            for i, c in ipairs(rows) do
                out[i] = M.item(c, cols, from)
            end
            return out
        end,
        execute = function(i)
            fill()
            local c = rows[i]
            if not c then return { switch = M.typing(ctx) } end
            if c.search then return { switch = results_spec(ctx, c.search) } end
            if c.choose then return ctx.choose(self) end
            return ctx.pick(c)
        end,
        cancel = function() return ctx.back() end,
    }
    return self
end

-- A list of places to choose from, narrowed by typing; Esc runs `back`.
local function list_spec(ctx, prompt, get, back, extra)
    local q, spec = "", nil
    local function rows()
        local list = M.narrow(get(), q)
        if extra and extra() then
            list = { table.unpack(list) }
            list[#list + 1] = extra()
        end
        return list
    end
    spec = {
        prompt = prompt,
        submit_mode = "on_each_key",
        filter = function(s) q = s:match("^%s*(.-)%s*$") or "" end,
        items = function()
            local cols, from, out = ctx.cols(), ctx.center(), {}
            for i, c in ipairs(rows()) do
                out[i] = M.item(c, cols, from)
            end
            return out
        end,
        execute = function(i)
            local c = rows()[i]
            if not c then return { switch = back() } end
            if c.open then return { switch = c.open() } end
            if c.back then return { switch = back() } end
            if c.choose then return ctx.choose(spec) end
            return ctx.pick(c)
        end,
        cancel = function() return { switch = back() } end,
    }
    return spec
end

--- The box of results for `q`: the search runs while it is open.
function results_spec(ctx, q)
    local job = places.start(q, ctx.center())
    local screen = ctx.screen(q)
    local shown, rest, note = {}, nil, nil
    local function drain()
        if not job then return end
        local found, all = job:try_take()
        if not found and not all then return end
        job = nil
        if not found then
            note = { name = "Search failed: " .. tostring(all) .. " (Enter: back)", back = true }
            return
        end
        local stations, others = nil, nil
        if places.station_like(q) then
            stations, others = M.split(found, all, screen)
        end
        if stations then
            shown, rest = stations, others
        else
            shown = {}
            for _, c in ipairs(screen) do
                shown[#shown + 1] = c
            end
            for _, c in ipairs(found) do
                shown[#shown + 1] = c
            end
        end
        if #shown == 0 then note = { name = "Nothing found for “" .. q .. "” (Enter: back)", back = true } end
    end
    local function back() return M.typing(ctx) end
    local self
    local function get()
        drain()
        if note then return { note, CHOOSE } end
        return shown
    end
    local function extra()
        if not rest or #rest == 0 then return nil end
        return {
            name = string.format("Everything else: %d more", #rest),
            kind = "",
            open = function()
                return list_spec(
                    ctx,
                    ctx.label .. ": " .. q .. " › other: ",
                    function() return rest end,
                    function() return self end
                )
            end,
        }
    end
    self = list_spec(ctx, ctx.label .. ": " .. q .. " › ", get, back, extra)
    self.is_loading = function()
        drain()
        return job ~= nil
    end
    return self
end

return M
