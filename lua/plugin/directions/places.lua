-- Places for From and To: the world search (`ttymap.place_search`), and
-- for a query that names a station also Photon's railway stations, so
-- 東京駅 offers the station and not its passages. The station's own
-- name in OpenStreetMap is 東京, which Nominatim never matches to 東京駅.

local place_search = require "ttymap.place_search"
local geo = require "ttymap.geo"

local M = {}

local PHOTON_URL = "https://photon.komoot.io/api/"
local PHOTON_LANGUAGES = { de = true, en = true, fr = true }
-- Words that make a query a station's, folded to lower case.
local STATION_WORDS = {
    "station",
    "stn",
    "bahnhof",
    "hauptbahnhof",
    "hbf",
    "gare",
    "centraal",
    "terminal",
    "estación",
    "estacion",
    "stazione",
    "stacja",
    "nádraží",
    "railway",
}
-- Words left out of the query sent for the station: its OSM name lacks them.
local DROP = { station = true, stn = true, railway = true }
-- Same-named stations this close are one place (lines of one station).
local GROUP_METRES = 1500

local function lower(s)
    return (s:gsub("[A-Z]", function(c) return string.char(c:byte() + 32) end))
end

--- Whether `q` names a station: 駅 in it, or a word for one.
function M.station_like(q)
    if q:find("駅", 1, true) then return true end
    local l = lower(q)
    for w in l:gmatch("[^%s,]+") do
        for _, s in ipairs(STATION_WORDS) do
            if w == s then return true end
        end
    end
    return false
end

--- `q` as sent for its station: without 駅 and the words its name lacks.
function M.station_query(q)
    local out = q:gsub("駅", " ")
    local words = {}
    for w in out:gmatch("%S+") do
        if not DROP[lower(w)] then words[#words + 1] = w end
    end
    local s = table.concat(words, " ")
    return s ~= "" and s or q
end

function M.station_url(q, language)
    local url = string.format(
        "%s?q=%s&limit=10&osm_tag=railway:station",
        PHOTON_URL,
        ttymap.http.url_encode(M.station_query(q))
    )
    local base = language and language:match("^%a+")
    if base and PHOTON_LANGUAGES[base:lower()] then url = url .. "&lang=" .. base:lower() end
    return url
end

local function str(v) return type(v) == "string" and v ~= "" and v or nil end

-- Whether `s` ends in a CJK character, so its station is "…駅".
local function cjk_end(s)
    local last
    for _, c in utf8.codes(s) do
        last = c
    end
    return last and last >= 0x3040 and last <= 0x9FFF
end

--- A station's name as a person says it: "Tōkyō Station", "東京駅";
--- unchanged when it already names itself a station.
function M.station_name(name)
    if M.station_like(name) then return name end
    if cjk_end(name) then return name .. "駅" end
    return name .. " Station"
end

--- Photon's station hits as places `{ name, short, lon, lat, kind = "station" }`.
function M.parse_stations(payload)
    local out = {}
    if type(payload) ~= "table" or type(payload.features) ~= "table" then return out end
    for _, f in ipairs(payload.features) do
        local p = type(f) == "table" and f.properties
        local xy = type(f) == "table" and type(f.geometry) == "table" and f.geometry.coordinates
        if type(p) == "table" and str(p.name) and type(xy) == "table" and tonumber(xy[1]) and tonumber(xy[2]) then
            local short = M.station_name(p.name)
            local parts = { short }
            for _, k in ipairs({ "locality", "district", "city", "county", "state", "country" }) do
                if str(p[k]) and p[k] ~= parts[#parts] then parts[#parts + 1] = p[k] end
            end
            out[#out + 1] = {
                name = table.concat(parts, ", "),
                short = short,
                lon = tonumber(xy[1]),
                lat = tonumber(xy[2]),
                kind = "station",
                country = str(p.countrycode),
            }
        end
    end
    return out
end

-- Kinds the world search gives a station.
local STATION_KINDS = { station = true, ["train station"] = true, halt = true }

-- Long vowels of romanized Japanese, which Photon writes both ways (Tōkyō, Tokyo).
local PLAIN = {
    ["ā"] = "a",
    ["ī"] = "i",
    ["ū"] = "u",
    ["ē"] = "e",
    ["ō"] = "o",
    ["Ā"] = "a",
    ["Ī"] = "i",
    ["Ū"] = "u",
    ["Ē"] = "e",
    ["Ō"] = "o",
}

local function base_name(h)
    local n = (h.short or h.name):match("^([^,;]+)") or h.name
    n = n:gsub("[\196\197][\128-\191]", function(c) return PLAIN[c] end)
    n = lower(n):gsub("駅$", ""):gsub("%s+station$", "")
    return n
end

--- The rows for a station query: one row per station (same-named hits
--- within GROUP_METRES folded into the first, `more` counting them),
--- the stations Photon found first, then place_search's other hits in
--- their order. For a query with 駅, a Japanese word, Japan's stations
--- go first: 仙台駅 is Sendai's, not a namesake 仙台 in China. `all`
--- is every hit, for "show all".
function M.rank(stations, found, query)
    local groups, rest = {}, {}
    local function join(h)
        for _, g in ipairs(groups) do
            if base_name(g) == base_name(h) and geo.distance(g, h) <= GROUP_METRES then
                g.more = (g.more or 0) + 1
                return
            end
        end
        groups[#groups + 1] = {
            name = h.name,
            short = h.short,
            lon = h.lon,
            lat = h.lat,
            kind = "station",
            country = h.country,
            src = h,
        }
    end
    for _, h in ipairs(stations) do
        join(h)
    end
    for _, h in ipairs(found) do
        if STATION_KINDS[h.kind] then
            join(h)
        else
            rest[#rest + 1] = h
        end
    end
    if query and query:find("駅", 1, true) then
        local jp, other = {}, {}
        for _, g in ipairs(groups) do
            if g.country == nil or g.country == "JP" then
                jp[#jp + 1] = g
            else
                other[#other + 1] = g
            end
        end
        groups = jp
        for _, g in ipairs(other) do
            groups[#groups + 1] = g
        end
    end
    local rows = {}
    for _, g in ipairs(groups) do
        rows[#rows + 1] = g
    end
    for _, h in ipairs(rest) do
        rows[#rows + 1] = h
    end
    local all = {}
    for _, h in ipairs(stations) do
        all[#all + 1] = h
    end
    for _, h in ipairs(found) do
        all[#all + 1] = h
    end
    return rows, all
end

local function from_search(c) return { name = c.name, lon = c.lon, lat = c.lat, kind = c.type } end

--- Start a search for `q` near `view`. The job's `try_take()` is nil
--- while it runs, then `rows, all` (all nil for a plain query, where the
--- rows are every hit), or nil and an error.
function M.start(q, view)
    local search = place_search.start(q, view)
    local station = M.station_like(q)
        and ttymap.http.fetch(M.station_url(q, place_search.language and place_search.language()))
    local found, stations
    return {
        try_take = function()
            if not found then
                local hits, err = search:try_take()
                if err then
                    if not station then return nil, err end
                    found = {}
                elseif not hits then
                    return nil
                else
                    found = {}
                    for _, c in ipairs(hits) do
                        found[#found + 1] = from_search(c)
                    end
                end
            end
            if not station then return found end
            if not stations then
                local body, err = station:try_take()
                if not body and not err then return nil end
                stations = body and M.parse_stations(ttymap.json.parse(body)) or {}
            end
            return M.rank(stations, found, q)
        end,
        cancel = function()
            if station then station:cancel() end
        end,
    }
end

return M
