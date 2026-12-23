-- The flight along a route: how long it takes, how high it flies, how
-- it speeds up and slows down, and how fast it may turn. Pure numbers,
-- no ttymap calls, so the tests can check the rule.

local M = {}

-- Seconds for a route of `km`: 15 s and 25 s more for each tenfold of
-- length: 1 km 23 s, 6 km 36 s, 30 km 52 s, 350 km 79 s.
function M.seconds(km)
    return 15 + 25 * math.log(1 + km, 10)
end

-- The share of the flight spent speeding up, and again slowing down.
local RAMP = 0.12

--- Metres flown after `t` of `T` seconds along `total` metres: speeding
--- up evenly over the first RAMP of the time, steady, then slowing down
--- evenly to stop at the end.
function M.position(t, T, total)
    local u = math.max(0, math.min(1, t / T))
    local peak = 1 / (1 - RAMP)  -- speed, in total per T, while steady
    local s
    if u < RAMP then
        s = peak * u * u / (2 * RAMP)
    elseif u > 1 - RAMP then
        local r = 1 - u
        s = 1 - peak * r * r / (2 * RAMP)
    else
        s = peak * (u - RAMP / 2)
    end
    return total * s
end

--- The steady ground speed in m/s.
function M.speed(total, T)
    return total / T / (1 - RAMP)
end

--- The zoom at which `speed` m/s crosses `cells` cells a second at
--- latitude `lat`: a cell is 2 of the 256 * 2^zoom dots around the world.
--- Kept within `low`..`high`.
function M.zoom(speed, lat, cells, low, high)
    local mpc = speed / cells
    local z = math.log(40075016 * math.cos(math.rad(lat)) / (128 * mpc), 2)
    return math.max(low, math.min(high, z))
end

--- `from` turned toward `to` (degrees) by at most `rate` * `dt`, the short way.
function M.turn(from, to, rate, dt)
    local d = (to - from + 540) % 360 - 180
    local most = rate * dt
    d = math.max(-most, math.min(most, d))
    return (from + d) % 360
end

return M
