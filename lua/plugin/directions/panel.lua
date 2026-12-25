-- The side window's lines: the ends, the summary, one row per turn and
-- the keys, fitted to the rows the window gets. No drawing here.

local fmt = require "ttymap.fmt"
local osrm = require "plugin.directions.osrm"
local entry = require "plugin.directions.entry"

local M = {}

M.SHORT = 50 -- metres: on foot a nameless turn this close to the next joins it
M.JOIN = 3 -- turns in one row at most
M.MIN_TURNS = 3 -- turn rows kept before anything else gives way

local cut = entry.cut
local function span(text, style) return { text = text, style = style } end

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
    return nxt
        and nxt.type ~= "arrive"
        and s.type ~= "depart"
        and s.type ~= "arrive"
        and not M.kind(s)
        and M.road(s) == ""
        and s.distance < M.SHORT
end

--- Rows of turns: `{ a, b, arrows, distance, kind, label }`, steps a..b.
--- On foot a nameless turn followed within SHORT metres by the next one
--- shares its row; every turn stays a step of its own.
function M.turn_rows(steps, dest, fold)
    local rows, i = {}, 1
    while i <= #steps do
        local a = i
        while fold and i - a < M.JOIN - 1 and joins(steps[i], steps[i + 1]) do
            i = i + 1
        end
        local arrows, dist = {}, 0
        for k = a, i do
            arrows[#arrows + 1] = steps[k].arrow
            dist = dist + steps[k].distance
        end
        local last = steps[i]
        local label = M.road(last)
        if last.type == "arrive" then
            label = dest or "the destination"
        elseif last.type == "depart" and label == "" then
            label = "Start"
        end
        rows[#rows + 1] = {
            a = a,
            b = i,
            arrows = table.concat(arrows),
            distance = dist,
            kind = M.kind(last),
            label = label,
        }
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
    local route = st.route
    if route and (route.count or 1) > 1 and not st.pending and not st.status then
        add(head, { span(cut(" " .. route.index .. " of " .. route.count .. "   n next", width), "muted") }, 4)
    else
        add(head, blank, 1)
    end
    add(head, { span(" " .. cut(st.from and st.from.name or "—", width - 1), "body") }, 4)
    add(head, { span(" → ", "muted"), span(cut(st.to and st.to.name or "—", width - 3), "body") }, 4)
    add(head, blank, 1)
    if st.pending then
        add(head, { span(" Finding the way…", "muted") })
    elseif st.status then
        for _, l in ipairs(fmt.wrap(st.status, width - 1, 3)) do
            add(head, { span(" " .. l, "muted") })
        end
    elseif route then
        add(head, {
            span(" " .. osrm.distance(route.distance), "accent"),
            span("   " .. osrm.duration(route.duration), "accent"),
            span("   " .. (st.profile_name or ""), "muted"),
        })
        local s = route.steps[st.step or 0]
        turns = M.turn_rows(route.steps, st.to and st.to.name, st.profile == "foot")
        local sentence = ""
        if s then
            local r = turns[row_of(turns, st.step)]
            sentence = s.text
            if r and r.b > r.a then
                sentence = string.format("%s (%d of %d)", s.text, st.step - r.a + 1, r.b - r.a + 1)
            end
        end
        add(head, { span(" " .. cut(sentence, width - 1), "muted") }, 2)
    end
    add(tail, blank, 1)
    add(tail, foot_line(), 3)

    local function count(list, level)
        local n = 0
        for _, l in ipairs(list) do
            if not l.drop or l.drop > level then n = n + 1 end
        end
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
    while #items > rows and #items > 1 do
        table.remove(items)
    end
    return items, selected, turns
end

local function plural(n, word) return string.format("%d %s%s", n, word, n == 1 and "" or "s") end

-- The summary of a journey in `room` columns: times, length, changes,
-- closer together and then without the changes when it does not fit.
local function summary(route, room)
    local first, last = route.legs[1], route.legs[#route.legs]
    local times = first.dep
        .. "–"
        .. last.arr
        .. (last.arr_day > 0 and (" +" .. last.arr_day) or "")
        .. (route.utc and " UTC" or "")
    local dur, changes = osrm.duration(route.duration), plural(route.transfers, "change")
    for _, sep in ipairs({ "   ", "  " }) do
        if fmt.width(times .. sep .. dur .. sep .. changes) <= room then
            return { span(" " .. times, "accent"), span(sep .. dur, "accent"), span(sep .. changes, "muted") }
        end
    end
    return { span(" " .. cut(times .. "  " .. dur, room), "accent") }
end

-- A leg's lines: a ride boards, names its line and where it goes, and
-- leaves; a walk is one line. A line marks the next day before a time
-- that falls on it.
local function leg_lines(l, width, day)
    local out = {}
    local function at(time, d, text, style, after)
        if d > day.shown then
            day.shown = d
            out[#out + 1] = {
                span("       " .. (d == 1 and "── next day ──" or ("── day +" .. d .. " ──")), "muted"),
            }
        end
        after = after or ""
        local name = cut(text, width - 7 - fmt.width(after))
        out[#out + 1] = { span(" " .. time .. " ", style), span(name, style), span(after, "muted") }
    end
    if l.mode == "WALK" then
        out[1] = {
            span(
                cut("       · walk " .. osrm.distance(l.distance) .. ", " .. osrm.duration(l.duration), width),
                "muted"
            ),
        }
        return out
    end
    at(l.dep, l.dep_day, l.from, "body")
    local name = cut(l.name, width - 7)
    local line = { span("       ", "muted"), span(name, "accent") }
    local room = width - 7 - fmt.width(name)
    if l.toward ~= "" and room > 4 then line[3] = span(cut(" → " .. l.toward, room), "muted") end
    out[#out + 1] = line
    local n = #l.stops + 1
    at(l.arr, l.arr_day, l.to, "muted", "  · " .. plural(n, "stop"))
    return out
end

--- The window for a journey by train and bus: the ends, the times, then
--- one item per leg, fitted to `rows` as `lines` fits turns: blank lines,
--- the sentence, the keys and the ends give way first, then the legs
--- scroll to keep the selected one whole; and the selected item.
function M.transit_lines(st, width, rows)
    local blank = { span("", "muted") }
    local head, tail = {}, {}
    local function add(list, line, drop) list[#list + 1] = { line = line, drop = drop } end
    local route = st.route
    local title = st.profile_name and (" " .. st.profile_name) or ""
    if route and (route.count or 1) > 1 and not st.pending and not st.status then
        title = title .. (title ~= "" and "   " or " ") .. route.index .. " of " .. route.count .. "   n next"
    end
    if title ~= "" then
        add(head, { span(cut(title, width), "muted") }, 4)
    else
        add(head, blank, 1)
    end
    add(head, { span(" " .. cut(st.from and st.from.name or "—", width - 1), "body") }, 4)
    add(head, { span(" → ", "muted"), span(cut(st.to and st.to.name or "—", width - 3), "body") }, 4)
    add(head, blank, 1)
    local flat = {} -- { line, leg } each
    if st.pending then
        add(head, { span(st.slow and " Transitous is slow to answer…" or " Asking Transitous…", "muted") })
    elseif st.status then
        for _, l in ipairs(fmt.wrap(st.status, width - 1, 3)) do
            add(head, { span(" " .. l, "muted") })
        end
    elseif route then
        add(head, summary(route, width - 1))
        local s = route.steps[st.step or 0]
        add(head, { span(" " .. cut(s and s.text or "", width - 1), "muted") }, 2)
        add(head, blank, 1)
        local day = { shown = 0 }
        for i, l in ipairs(route.legs) do
            for _, line in ipairs(leg_lines(l, width, day)) do
                flat[#flat + 1] = { line = line, leg = i }
            end
        end
    end
    add(tail, blank, 1)
    add(tail, foot_line(), 3)

    local function count(list, level)
        local n = 0
        for _, l in ipairs(list) do
            if not l.drop or l.drop > level then n = n + 1 end
        end
        return n
    end
    local level = 0
    while level < 4 and rows - count(head, level) - count(tail, level) < math.min(#flat, 6) do
        level = level + 1
    end
    local items, selected = {}, nil
    for _, l in ipairs(head) do
        if not l.drop or l.drop > level then items[#items + 1] = { l.line } end
    end
    local room = math.max(1, rows - #items - count(tail, level))
    local sel = st.step and st.step > 0 and st.step or nil
    local a, b
    for i, f in ipairs(flat) do
        if f.leg == sel then
            a, b = a or i, i
        end
    end
    local top, marks = 1, room >= 5
    if #flat > room then
        top = offsets[route] or 1
        if a then
            local m = marks and 1 or 0
            if b > top + room - 1 - m then top = b - room + 1 + m end
            if a < top + m then top = a - m end
        end
        top = math.max(1, math.min(top, #flat - room + 1))
        offsets[route] = top
    end
    local last = math.min(#flat, top + room - 1)
    local function hidden(from, to)
        local seen, n = {}, 0
        for i = from, to do
            if not seen[flat[i].leg] then
                seen[flat[i].leg] = true
                n = n + 1
            end
        end
        return n
    end
    local group
    for i = top, last do
        local f = flat[i]
        if marks and i == top and top > 1 and f.leg ~= sel then
            items[#items + 1] = { { span(string.format(" ↑ %d more", hidden(1, top)), "muted") } }
            group = nil
        elseif marks and i == last and last < #flat and f.leg ~= sel then
            items[#items + 1] = { { span(string.format(" ↓ %d more", hidden(last, #flat)), "muted") } }
            group = nil
        else
            if not group or group.leg ~= f.leg then
                group = { leg = f.leg }
                items[#items + 1] = group
                if f.leg == sel then selected = #items end
            end
            group[#group + 1] = f.line
        end
    end
    for _, it in ipairs(items) do
        it.leg = nil
    end
    for _, l in ipairs(tail) do
        if not l.drop or l.drop > level then items[#items + 1] = { l.line } end
    end
    local lines = 0
    for i, it in ipairs(items) do
        lines = lines + #it
        if lines > rows then
            for k = #items, i, -1 do
                items[k] = nil
            end
            if selected and selected >= i then selected = nil end
            break
        end
    end
    return items, selected
end

return M
