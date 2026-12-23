-- The side window's lines: the ends, the summary, one row per turn and
-- the keys, fitted to the rows the window gets. No drawing here.

local fmt = require "ttymap.fmt"
local osrm = require "plugin.directions.osrm"
local entry = require "plugin.directions.entry"

local M = {}

M.SHORT = 50      -- metres: on foot a nameless turn this close to the next joins it
M.JOIN = 3        -- turns in one row at most
M.MIN_TURNS = 3   -- turn rows kept before anything else gives way

local cut = entry.cut
local function span(text, style) return { text = text, style = style } end

--- Rows inside the window at the right, as ttymap lays it out
--- (compositor/layout.rs): the map's size and the rows of text at its
--- top right decide them.
function M.rows_for(map_w, map_h, top_right)
    local h, used = map_h, top_right + 1
    if map_w >= 50 and map_h >= 14 then h, used = map_h - 2, top_right end
    if h > 1 then h = h - 1 end
    local col = h
    if top_right > 0 and h >= used + 8 then col = h - used end
    return math.max(1, math.min(math.max(col * 6 // 10, 12), col) - 2)
end

--- A road's name without its numbers, or its numbers when it has no name.
function M.road(s)
    if s.name and s.name ~= "" then return (s.name:gsub("%s*;%s*", " / ")) end
    if s.ref and s.ref ~= "" then return (s.ref:gsub("%s*;%s*", "/")) end
    return ""
end

--- A word for what the arrow can't say, or nil.
function M.kind(s)
    if s.mode == "ferry" then return "ferry" end
    local t = s.type
    if t == "roundabout" or t == "rotary" then return s.exit and ("exit " .. s.exit) or "roundabout" end
    if t == "on ramp" then return "on ramp" end
    if t == "off ramp" then return "off ramp" end
    return nil
end

local function joins(s, nxt)
    return nxt and nxt.type ~= "arrive" and s.type ~= "depart" and s.type ~= "arrive"
        and not M.kind(s) and M.road(s) == "" and s.distance < M.SHORT
end

--- Rows of turns: `{ a, b, arrows, distance, kind, label }`, steps a..b.
--- On foot a nameless turn followed within SHORT metres by the next one
--- shares its row; every turn stays a step of its own.
function M.turn_rows(steps, dest, fold)
    local rows, i = {}, 1
    while i <= #steps do
        local a = i
        while fold and i - a < M.JOIN - 1 and joins(steps[i], steps[i + 1]) do i = i + 1 end
        local arrows, dist = {}, 0
        for k = a, i do
            arrows[#arrows + 1] = steps[k].arrow
            dist = dist + steps[k].distance
        end
        local last = steps[i]
        local label = M.road(last)
        if last.type == "arrive" then label = dest or "the destination"
        elseif last.type == "depart" and label == "" then label = "Start" end
        rows[#rows + 1] = { a = a, b = i, arrows = table.concat(arrows), distance = dist,
                            kind = M.kind(last), label = label }
        i = i + 1
    end
    return rows
end

local function row_of(rows, step)
    for i, r in ipairs(rows) do
        if step >= r.a and step <= r.b then return i end
    end
end

local function turn_line(r, width, aw, dw)
    local arrows = r.arrows .. string.rep(" ", aw - fmt.width(r.arrows))
    local d = r.distance > 0 and osrm.distance(r.distance) or ""
    local head = " " .. arrows .. " " .. string.rep(" ", dw - #d) .. d .. "   "
    local room = width - fmt.width(head)
    local spans = { span(head, "muted") }
    if r.kind then
        spans[#spans + 1] = span(cut(r.kind, room), "muted")
        room = room - fmt.width(r.kind) - 2
        if room > 2 and r.label ~= "" then spans[#spans + 1] = span("  ", "muted") end
    end
    if room > 2 and r.label ~= "" then spans[#spans + 1] = span(cut(r.label, room), "body") end
    return spans
end

local FOOT = { { "p", "fly" }, { "m", "mode" }, { "?", "keys" } }

local function foot_line()
    local spans = { span(" ", "muted") }
    for i, k in ipairs(FOOT) do
        spans[#spans + 1] = span((i > 1 and "   " or "") .. k[1] .. " " .. k[2], "muted")
    end
    return spans
end

local offsets = setmetatable({}, { __mode = "k" })

--- The window's items for `st` = `{ from, to, route, profile, step, status,
--- pending }` in `width` columns and `rows` rows, and the selected item.
--- While fewer than MIN_TURNS turns fit, blank lines give way first,
--- then the sentence of the selected turn, the keys and the ends.
function M.lines(st, width, rows)
    local blank = { span("", "muted") }
    local head, tail, turns = {}, {}, nil
    local function add(list, line, drop) list[#list + 1] = { line = line, drop = drop } end
    add(head, blank, 1)
    add(head, { span(" " .. cut(st.from and st.from.name or "—", width - 1), "body") }, 4)
    add(head, { span(" → ", "muted"), span(cut(st.to and st.to.name or "—", width - 3), "body") }, 4)
    add(head, blank, 1)
    local route = st.route
    if st.pending then
        add(head, { span(" Finding the way…", "muted") })
    elseif st.status then
        for _, l in ipairs(fmt.wrap(st.status, width - 1, 3)) do add(head, { span(" " .. l, "muted") }) end
    elseif route then
        add(head, { span(" " .. osrm.distance(route.distance), "accent"),
                    span("   " .. osrm.duration(route.duration), "accent"),
                    span("   " .. (st.profile_name or ""), "muted") })
        local s = route.steps[st.step or 0]
        turns = M.turn_rows(route.steps, st.to and st.to.name, st.profile == "foot")
        local sentence = ""
        if s then
            local r = turns[row_of(turns, st.step)]
            sentence = s.text
            if r and r.b > r.a then sentence = string.format("%s (%d of %d)", s.text, st.step - r.a + 1, r.b - r.a + 1) end
        end
        add(head, { span(" " .. cut(sentence, width - 1), "muted") }, 2)
    end
    add(tail, blank, 1)
    add(tail, foot_line(), 3)

    local function count(list, level)
        local n = 0
        for _, l in ipairs(list) do if not l.drop or l.drop > level then n = n + 1 end end
        return n
    end
    local nturns = turns and #turns or 0
    local level = 0
    local want = math.min(nturns, M.MIN_TURNS)
    while level < 4 and rows - count(head, level) - count(tail, level) < want do
        level = level + 1
    end

    local items, selected = {}, nil
    for _, l in ipairs(head) do
        if not l.drop or l.drop > level then items[#items + 1] = { l.line } end
    end
    if turns then
        local room = math.max(1, rows - #items - count(tail, level))
        local aw, dw = 1, 1
        for _, r in ipairs(turns) do
            aw = math.max(aw, (fmt.width(r.arrows)))
            dw = math.max(dw, #(r.distance > 0 and osrm.distance(r.distance) or ""))
        end
        local sel = st.step and st.step > 0 and row_of(turns, st.step) or nil
        local first = 1
        if #turns > room then
            first = offsets[route] or 1
            if sel then
                local margin = room >= 5 and 1 or 0
                if sel < first + margin then first = sel - margin end
                if sel > first + room - 1 - margin then first = sel - room + 1 + margin end
            end
            first = math.max(1, math.min(first, #turns - room + 1))
            offsets[route] = first
        end
        local last = math.min(#turns, first + room - 1)
        for i = first, last do
            local line = turn_line(turns[i], width, aw, dw)
            if room >= 5 and i == first and first > 1 and i ~= sel then
                line = { span(string.format(" ↑ %d more", first - 1), "muted") }
            elseif room >= 5 and i == last and last < #turns and i ~= sel then
                line = { span(string.format(" ↓ %d more", #turns - last), "muted") }
            end
            items[#items + 1] = { line }
            if i == sel then selected = #items end
        end
    end
    for _, l in ipairs(tail) do
        if not l.drop or l.drop > level then items[#items + 1] = { l.line } end
    end
    while #items > rows and #items > 1 do table.remove(items) end
    return items, selected, turns
end

return M
