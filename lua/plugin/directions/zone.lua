-- Local time in a zone named as MOTIS names it ("Europe/Berlin"). The
-- rule comes from the line that closes the system's zone file (TZif 2+),
-- the POSIX TZ string the zone follows from now on, so summer time is
-- right without a table of our own. Without zone files, no offset.

local M = {}

M.DIRS = {}
for _, d in ipairs({
    os.getenv("TZDIR") or false,
    "/usr/share/zoneinfo",
    "/usr/lib/zoneinfo",
    "/usr/share/lib/zoneinfo",
    "/etc/zoneinfo",
}) do
    if d then M.DIRS[#M.DIRS + 1] = d end
end

local function days(y, m, d)
    if m <= 2 then y = y - 1 end
    local era = y // 400
    local yoe = y - era * 400
    local doy = (153 * (m > 2 and m - 3 or m + 9) + 2) // 5 + d - 1
    return era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468
end

local function year_of(day)
    local z = day + 719468
    local era = z // 146097
    local doe = z - era * 146097
    local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
    local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
    local mp = (5 * doy + 2) // 153
    return yoe + era * 400 + (mp >= 10 and 1 or 0)
end

--- Seconds since 1970 of "2027-01-07T14:55:00Z" (or with "+09:00").
function M.epoch(iso)
    local y, mo, d, h, mi, s, rest = iso:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):?(%d*)(.*)$")
    if not y then return nil end
    local t = days(tonumber(y), tonumber(mo), tonumber(d)) * 86400
        + tonumber(h) * 3600
        + tonumber(mi) * 60
        + (tonumber(s) or 0)
    local sign, oh, om = rest:match("^%.?%d*([+-])(%d%d):?(%d%d)")
    if sign then
        local off = tonumber(oh) * 3600 + tonumber(om) * 60
        t = sign == "+" and t - off or t + off
    end
    return t
end

-- "[+-]hh[:mm[:ss]]" at i: seconds as written and the index after.
local function hms(s, i)
    local sign, h, j = s:match("^([+-]?)(%d+)()", i)
    if not h then return nil end
    local secs = tonumber(h) * 3600
    local m, k = s:match("^:(%d+)()", j)
    if m then
        secs, j = secs + tonumber(m) * 60, k
        local sec, l = s:match("^:(%d+)()", j)
        if sec then
            secs, j = secs + tonumber(sec), l
        end
    end
    return sign == "-" and -secs or secs, j
end

local function abbr(s, i)
    if s:sub(i, i) == "<" then
        local j = s:find(">", i, true)
        return j and j + 1
    end
    return s:match("^%a%a%a+()", i)
end

local function change(s, i)
    local m, w, d, j = s:match("^,M(%d+)%.(%d)%.(%d)()", i)
    if not m then return nil end
    local t = 7200 ---@type number?
    if s:sub(j, j) == "/" then
        t, j = hms(s, j + 1)
        if not t then return nil end
    end
    return { m = tonumber(m), w = tonumber(w), d = tonumber(d), t = t }, j
end

--- A POSIX TZ string as `{ std, dst, start, stop }`, offsets east of UTC
--- in seconds; nil for forms it does not read (Jn, n).
function M.parse_rule(s)
    local i = abbr(s, 1)
    if not i then return nil end
    local off
    off, i = hms(s, i)
    if not off then return nil end
    local r = { std = -off }
    if i > #s then return r end
    i = abbr(s, i)
    if not i then return nil end
    local doff, j = hms(s, i)
    if doff then
        r.dst, i = -doff, j
    else
        r.dst = r.std + 3600
    end
    r.start, i = change(s, i)
    if not r.start then return nil end
    r.stop, i = change(s, i)
    if not r.stop or i <= #s then return nil end
    return r
end

-- The instant, as local seconds of the year's calendar, a change falls on.
local function moment(y, c)
    local first = days(y, c.m, 1)
    local day = first + (c.d - (first + 4) % 7) % 7 + (c.w - 1) * 7
    if c.w == 5 then
        local last = (c.m == 12 and days(y + 1, 1, 1) or days(y, c.m + 1, 1)) - 1
        while day > last do
            day = day - 7
        end
    end
    return day * 86400 + c.t
end

--- Seconds east of UTC at instant `t` under the POSIX TZ string `s`.
function M.offset_by(s, t)
    local r = M.parse_rule(s)
    if not r then return nil end
    if not r.dst then return r.std end
    local y = year_of((t + r.std) // 86400)
    local a, b = moment(y, r.start) - r.std, moment(y, r.stop) - r.dst
    if a < b then return (t >= a and t < b) and r.dst or r.std end
    return (t >= b and t < a) and r.std or r.dst
end

local rules = {}

--- The POSIX TZ string closing the zone file of `tz`, or nil.
function M.rule_of(tz)
    if type(tz) ~= "string" or not tz:match("^[%w_+-]+[%w_+/-]*$") then return nil end
    local key = table.concat(M.DIRS, ":") .. "|" .. tz
    if rules[key] == nil then
        rules[key] = false
        for _, dir in ipairs(M.DIRS) do
            local f = io.open(dir .. "/" .. tz, "rb")
            if f then
                local data = f:read("a")
                f:close()
                local footer = data:sub(1, 4) == "TZif" and data:match("\n([^\n]+)\n$")
                if footer then
                    rules[key] = footer
                    break
                end
            end
        end
    end
    return rules[key] or nil
end

--- Seconds east of UTC in zone `tz` at instant `t`, or nil when unknown.
function M.offset(tz, t)
    local s = M.rule_of(tz)
    return s and M.offset_by(s, t)
end

return M
