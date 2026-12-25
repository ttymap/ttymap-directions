-- The route's line at the detail a view needs, its box, and the zoom
-- that shows it whole.

local M = {}

local R = 6378137

local function merc(p)
    local lat = math.max(-85.05, math.min(85.05, p[2]))
    return R * math.rad(p[1]), R * math.log(math.tan(math.pi / 4 + math.rad(lat) / 2))
end

-- Douglas-Peucker over Web Mercator metres, iterative; keeps the ends.
local function simplify(xs, ys, tol)
    local n = #xs
    if n <= 2 then
        local all = {}
        for i = 1, n do
            all[i] = i
        end
        return all
    end
    local keep = { [1] = true, [n] = true }
    local stack = { 1, n }
    local tol2 = tol * tol
    while #stack > 0 do
        local b = table.remove(stack)
        local a = table.remove(stack)
        local ax, ay, bx, by = xs[a], ys[a], xs[b], ys[b]
        local dx, dy = bx - ax, by - ay
        local len2 = dx * dx + dy * dy
        local worst, at = -1, nil
        for i = a + 1, b - 1 do
            local px, py = xs[i] - ax, ys[i] - ay
            local d2
            if len2 == 0 then
                d2 = px * px + py * py
            else
                local t = math.max(0, math.min(1, (px * dx + py * dy) / len2))
                local qx, qy = px - t * dx, py - t * dy
                d2 = qx * qx + qy * qy
            end
            if d2 > worst then
                worst, at = d2, i
            end
        end
        if at and worst > tol2 then
            keep[at] = true
            stack[#stack + 1] = a
            stack[#stack + 1] = at
            stack[#stack + 1] = at
            stack[#stack + 1] = b
        end
    end
    local out = {}
    for i = 1, n do
        if keep[i] then out[#out + 1] = i end
    end
    return out
end

--- Levels of detail for `points` ({ lon, lat } pairs): `lod:get(k)` is
--- the line kept to within 2^k metres (Mercator), k = 0..17, as
--- `{ { lon, lat }, ... }` ready for `frame:polyline`, worked out the
--- first time it is asked for.
function M.levels(points)
    local xs, ys = {}, {}
    for i, p in ipairs(points) do
        xs[i], ys[i] = merc(p)
    end
    local cache = {}
    return {
        get = function(_, k)
            if not cache[k] then
                local line = {}
                for j, i in ipairs(simplify(xs, ys, 2 ^ k)) do
                    line[j] = points[i]
                end
                cache[k] = line
            end
            return cache[k]
        end,
    }
end

--- `pts` cut into runs of `size` points, each `{ pts = {...}, box = { w, s, e, n } }`;
--- consecutive runs share their end point so the line stays whole.
function M.chunks(pts, size)
    local out = {}
    local i, n = 1, #pts
    while i < n do
        local last = math.min(n, i + size)
        local run = {}
        local w, s, e, nn = math.huge, math.huge, -math.huge, -math.huge
        for j = i, last do
            local p = pts[j]
            run[#run + 1] = p
            w, e = math.min(w, p[1]), math.max(e, p[1])
            s, nn = math.min(s, p[2]), math.max(nn, p[2])
        end
        out[#out + 1] = { pts = run, box = { w, s, e, nn } }
        i = last
    end
    return out
end

--- Whether boxes `a` and `b` ({ w, s, e, n }) overlap.
function M.overlaps(a, b) return a[1] <= b[3] and b[1] <= a[3] and a[2] <= b[4] and b[2] <= a[4] end

--- The level for a view `mpc` metres a cell: a cell is 2 dots across,
--- so half a dot of error is mpc / 4.
function M.level_for(mpc)
    if not mpc or mpc <= 0 then return 0 end
    local k = math.floor(math.log(mpc / 4, 2))
    return math.max(0, math.min(17, k))
end

--- `{ west, south, east, north }` of the points.
function M.box(points)
    local w, s, e, n = math.huge, math.huge, -math.huge, -math.huge
    for _, p in ipairs(points) do
        w, e = math.min(w, p[1]), math.max(e, p[1])
        s, n = math.min(s, p[2]), math.max(n, p[2])
    end
    return { w, s, e, n }
end

local function merc_y(lat)
    local r = math.rad(math.max(-85.05, math.min(85.05, lat)))
    return (1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2
end

--- The camera that shows `box` whole on a map `cols` x `rows` cells,
--- filling `share` of it: a cell is 2 x 4 dots, the world 256 * 2^zoom dots wide.
function M.fit(box, cols, rows, share)
    local w = (box[3] - box[1]) / 360
    local y1, y2 = merc_y(box[2]), merc_y(box[4])
    local h = math.abs(y1 - y2)
    local z = 17
    if w > 0 then z = math.min(z, math.log(share * 2 * cols / (256 * w), 2)) end
    if h > 0 then z = math.min(z, math.log(share * 4 * rows / (256 * h), 2)) end
    local cy = (y1 + y2) / 2
    local x = math.pi * (1 - 2 * cy)
    -- Plain Lua 5.4 has no math.sinh.
    local lat = math.deg(math.atan((math.exp(x) - math.exp(-x)) / 2))
    return { lon = (box[1] + box[3]) / 2, lat = lat, zoom = z }
end

--- The point `d` metres along `points` from the start, and the bearing there.
function M.along(points, cum, d)
    local n = #points
    if d <= 0 then return points[1][1], points[1][2], 1 end
    if d >= cum[n] then return points[n][1], points[n][2], n - 1 end
    local lo, hi = 1, n
    while hi - lo > 1 do
        local mid = (lo + hi) // 2
        if cum[mid] <= d then
            lo = mid
        else
            hi = mid
        end
    end
    local seg = cum[hi] - cum[lo]
    local t = seg > 0 and (d - cum[lo]) / seg or 0
    local a, b = points[lo], points[hi]
    return a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, lo
end

--- Cumulative great-circle metres along `points`.
function M.cumulative(points, distance)
    local cum = { 0 }
    for i = 2, #points do
        local a, b = points[i - 1], points[i]
        cum[i] = cum[i - 1] + distance({ lon = a[1], lat = a[2] }, { lon = b[1], lat = b[2] })
    end
    return cum
end

--- `pts` cut into dashes `len` metres long, with gaps as long between.
function M.dashes(pts, len)
    local out, cur, on, left = {}, { pts[1] }, true, len
    for i = 2, #pts do
        local a, b = pts[i - 1], pts[i]
        local c = math.cos(math.rad((a[2] + b[2]) / 2))
        local dx, dy = (b[1] - a[1]) * 111320 * c, (b[2] - a[2]) * 110540
        local seg, pos = math.sqrt(dx * dx + dy * dy), 0
        while seg - pos > left do
            pos = pos + left
            local f = pos / seg
            local p = { a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f }
            if on then
                cur[#cur + 1] = p
                out[#out + 1] = cur
            else
                cur = { p }
            end
            on, left = not on, len
        end
        left = left - (seg - pos)
        if on then cur[#cur + 1] = b end
    end
    if on and #cur >= 2 then out[#out + 1] = cur end
    return out
end

local function luminance(r, g, b)
    local function ch(c)
        c = c / 255
        return c <= 0.03928 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4
    end
    return 0.2126 * ch(r) + 0.7152 * ch(g) + 0.0722 * ch(b)
end

-- The styles' backgrounds: dark #151a2c, bright white.
local BACK = { [false] = luminance(0x15, 0x1a, 0x2c), [true] = 1 }

--- `hex` ("#rrggbb") mixed toward white on the dark style, toward black
--- on the bright one, until it stands 3:1 against the background; a
--- color name stays as it is.
function M.readable(hex, bright)
    local rx, gx, bx = hex:match("^#(%x%x)(%x%x)(%x%x)$")
    if not rx then return hex end
    local r, g, b = tonumber(rx, 16), tonumber(gx, 16), tonumber(bx, 16)
    local to, back = bright and 0 or 255, BACK[bright == true]
    for i = 0, 10 do
        local f = i / 10
        local c = { r + (to - r) * f, g + (to - g) * f, b + (to - b) * f }
        local l = luminance(c[1], c[2], c[3])
        if (math.max(l, back) + 0.05) / (math.min(l, back) + 0.05) >= 3 then
            if i == 0 then return hex end
            return string.format(
                "#%02x%02x%02x",
                math.floor(c[1] + 0.5),
                math.floor(c[2] + 0.5),
                math.floor(c[3] + 0.5)
            )
        end
    end
    return bright and "#000000" or "#ffffff"
end

M.DIM = 3 -- contrast of a route not chosen, against the style's background

--- `hex` mixed toward the style's background until it stands no more than
--- `ratio`:1 against it, so it keeps its hue but recedes; nil for a name.
function M.dim(hex, bright, ratio)
    local rx, gx, bx = hex:match("^#(%x%x)(%x%x)(%x%x)$")
    if not rx then return nil end
    local r, g, b = tonumber(rx, 16), tonumber(gx, 16), tonumber(bx, 16)
    local back = BACK[bright == true]
    local bg = bright and { 255, 255, 255 } or { 0x15, 0x1a, 0x2c }
    local c = { r, g, b }
    for i = 0, 20 do
        local f = i / 20
        c = { r + (bg[1] - r) * f, g + (bg[2] - g) * f, b + (bg[3] - b) * f }
        local l = luminance(c[1], c[2], c[3])
        if (math.max(l, back) + 0.05) / (math.min(l, back) + 0.05) <= ratio then break end
    end
    return string.format("#%02x%02x%02x", math.floor(c[1] + 0.5), math.floor(c[2] + 0.5), math.floor(c[3] + 0.5))
end

return M
