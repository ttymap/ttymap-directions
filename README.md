# ttymap-directions (prototype)

The way from one place to another in [ttymap](https://github.com/Kohei-Wada/ttymap):
the route as a line on the map, flat and 3D, its distance and time, and the turns.
Routes come from OSRM run by FOSSGIS (routing.openstreetmap.de), one request per
route asked for.

## Use

`D` (or *Directions* in the `:` palette) opens the window.

| Key | What it does |
| --- | --- |
| typing, Backspace, `C-u` | edit From or To |
| Enter on From / To | search it: names on screen, then the world search; empty offers the map center and the saved location |
| Enter on a place | take it; with both ends set, the route is asked for |
| Tab | From / To |
| ← → | car, bicycle or foot (asks again) |
| C-n / C-p, ↑ ↓, j / k | move through the turns; the map follows |
| Enter on a turn | go close to it |
| p | fly along the route in 3D |
| C-x | clear the route and both ends |
| q / Esc | close; the route stays on the map until cleared |

*Clear directions* in the palette clears and closes.

## Options

```lua
{ "you/ttymap-directions", opts = {
    key = "D",
    url = "https://routing.openstreetmap.de/routed-{profile}/route/v1/driving/",
    color = "#ff5fff",   -- "#af00af" in the bright style
    bold = true,         -- three dots thick on the flat map
    cache_secs = 0,      -- > 0 keeps answers on disk that long (fetch_cached)
    fly_secs = 40, fly_zoom = 16,
} }
```

## Tests

```sh
DIRECTIONS_ROOT=$PWD ttymap --headless -c 'dofile(os.getenv("DIRECTIONS_ROOT") .. "/tests/run.lua")'
```

They read saved OSRM answers in `tests/fixtures/` and make no request.
