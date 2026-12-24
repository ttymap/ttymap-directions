# ttymap-directions

Directions for [ttymap](https://github.com/Kohei-Wada/ttymap): the way from
one place to another by car, bicycle or on foot, as a line on the map, flat
and 3D, with its distance, its time and every turn. `p` flies along it in 3D.

Press `D`, or run **Directions** from the palette (`:`). ttymap's search box
asks where from: type a name or an address and Enter on *Search the world*,
or take a place it already offers: the map's center, your saved location,
places used this session, names on screen. Then the same box asks where to,
and the route comes. Esc in *To* goes back to *From*; Esc in *From* leaves
everything as it was.

*Map center* is always where the map is now, also after a mouse drag with
the box open. To move the map first, take *Choose on the map*, also offered
when a search finds nothing or fails: the box goes away and the map takes
all its usual keys and the mouse (`c` shows ttymap's crosshair). Enter
takes the center; Esc goes back to the box, with *From* kept.

A name with 駅, or a word such as Station, Bahnhof or Gare, lists only
stations, the station itself first; the last row, *Everything else*, lists
the rest (exits, passages, bus stops). Each row shows as much of the
address as the box's width holds, and how far and which way the place is.

The window at the side appears once there is a route: From and To, then
distance, time and mode, then one line per turn: an arrow, how far to the
next one, and the road's name (its number when it has no name). Roundabouts,
ramps and ferries say so in a word: `exit 2`, `on ramp`, `off ramp`,
`ferry`. The selected turn's whole sentence sits above the list. On foot,
a nameless turn followed within 50 m by the next one shares its row (`←→
250 m`); `j` and `k` still stop at each, and the line above says which one
(`Turn right (2 of 3)`). The window takes no typing. Where ttymap lets a
window ask for its height, it grows to 40 rows for a long route; ttymap
says how many rows it got, and on a small screen the blank lines give way
first, then the sentence, the keys and the ends, and the turns last. An
older ttymap does not say, and the window then fits its lines to 10 rows.

![Tokyo Station to Tokyo Skytree in 3D](assets/directions.png)

## Keys

In the box:

| Key | What it does |
| --- | --- |
| typing | narrows what is offered; *Search the world* sends it |
| ↑ ↓, Enter | choose a row |
| Esc | back one step: results → typing → (To → From) → closed |

Choosing on the map:

| Key | What it does |
| --- | --- |
| the map's keys, the mouse | move the map |
| Enter | take the map's center |
| Esc | back to the box |

In the window:

| Key | What it does |
| --- | --- |
| `f`, `t` | change From or To in the box, or choose it on the map |
| `m`, ← → | car, bicycle or foot (asks again) |
| `s` | swap From and To |
| `j` `k`, ↑ ↓ | move through the turns; the map goes to each |
| Enter on a turn | go close to it |
| `p` | fly along the route in 3D: the window hides until the flight ends, Esc or any map key stops it, and the window comes back on the same turn |
| `C-x` | clear the route and both ends |
| `q`, Esc | close; the route stays on the map until cleared |
| `?` | ttymap's help, with these keys first; `?` or Esc goes back |

In the palette (`:`): **Show the route** opens the window again, **Clear
directions** clears.

## Options

```lua
require("ttymap.pack").setup({
    { "ttymap/ttymap-directions", opts = {
        key = "D",
        url = "https://routing.openstreetmap.de/routed-{profile}/route/v1/driving/",
        color = "#ff5fff",    -- "#af00af" in the bright style
        bold = true,          -- the line three dots wide, flat and 3D
        width_3d = 1.2,       -- in 3D, dots between the line and each of its side lines
        cache_secs = 0,       -- > 0 keeps routes on disk that long
        fly_secs = false,     -- a number fixes the flight's length; false: by the route's
        cross_secs = 16,      -- while flying, the ground crosses the screen in this many seconds
        turn_rate = 45,       -- degrees a second the flying camera turns at most
    } },
})
```

`{profile}` in `url` becomes `car`, `bike` or `foot`. Point `url` at your own
OSRM to stop using the public one.

A flight takes `15 + 25 × log10(1 + km)` seconds: 23 s for 1 km, 36 s for
6 km, 52 s for 30 km, 79 s for 350 km. It speeds up over the first 12 % and
slows down over the last, and flies higher the faster it goes.

## Services and what they get

| Service | When | What is sent |
| --- | --- | --- |
| [OSRM by FOSSGIS](https://routing.openstreetmap.de/) | each route: once both ends are set, and when the mode changes; at most one request a second | the two ends' coordinates and the mode |
| ttymap's place search (Nominatim, Photon, GSI) | Enter on From or To | as for ttymap's own search: the query, the area in view, the label language |
| [Photon](https://photon.komoot.io/) | the same, when the query names a station | the query without 駅 or Station, and the label language |

Each request carries ttymap's User-Agent,
`ttymap/<version> (https://github.com/Kohei-Wada/ttymap)`, and nothing about
you: no name, no address, no location beyond the places you asked for.

Routes come from FOSSGIS's public OSRM server, under its
[terms of use](https://www.fossgis.de/arbeitsgruppen/osm-server/nutzungsbedingungen/)
([summary](https://routing.openstreetmap.de/about.html)): no heavy use, at
most one request a second, a User-Agent that names the application, the
attribution and a link to fix the map, and an email address of the
operator. The credit shows at the bottom of the map while a route is on it,
and the window's `?` help points to
[openstreetmap.org/fixthemap](https://www.openstreetmap.org/fixthemap) for a
wrong road: if a route looks wrong, the map can be fixed there.

Operator contact: [program3152019@gmail.com](mailto:program3152019@gmail.com)

Route data © OpenStreetMap contributors,
[ODbL](https://www.openstreetmap.org/copyright).

## Install

Add it to your `init.lua`; ttymap fetches it on the next start. It needs
ttymap 0.11.1 or later (`ttymap-version`).

```lua
require("ttymap.pack").setup({
    { "ttymap/ttymap-directions" },
})
```

## Not yet

- Turn text in Japanese (it is English only).
- Public transport.

## Tests

```sh
DIRECTIONS_ROOT=$PWD ttymap --headless -c 'dofile(os.getenv("DIRECTIONS_ROOT") .. "/tests/run.lua")'
```

They read saved answers in `tests/fixtures/` and make no request. CI runs
them on ttymap 0.13.0, the first release with `--headless`, and on the
latest release.

## License

Dual-licensed under either of

- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE) or <http://www.apache.org/licenses/LICENSE-2.0>)
- MIT license ([LICENSE-MIT](LICENSE-MIT) or <https://opensource.org/licenses/MIT>)

at your option.
