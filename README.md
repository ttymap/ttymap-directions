# ttymap-directions

Directions for [ttymap](https://github.com/Kohei-Wada/ttymap): the way from
one place to another by car, bicycle, on foot or by train and bus, as a line
on the map, flat and 3D, with its distance, its time and every turn or
change. `p` flies along it in 3D.

Press `D`, or run **Directions** from the palette (`:`). ttymap's search box
asks where from: type a name or an address and Enter on *Search the world*,
or take a place it already offers: the map's center, your saved location,
places used this session, names on screen. Then the same box asks where to,
and the route comes. Esc in *To* goes back to *From*; Esc in *From* leaves
everything as it was.

*Map center* is always where the map is now, also after a mouse drag with
the box open. To move the map first, take *Choose on the map*, also offered
when a search finds nothing or fails: the box goes away and the map takes
all its usual keys and the mouse, and a cross marks its center. Enter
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

Where the router finds more than one way, the top line says which of how
many (`2 of 3   n next`): `n` goes to the next, the first again after the
last, without asking again, and the window and `p` follow it. The others
are drawn thin under it, in the route's color dimmed toward the map. Where it finds one, nothing changes.
How many there are depends on the place: across Rome two on foot, one by
car.

![Tokyo Station to Tokyo Skytree in 3D](assets/directions.png)

## Trains and buses

`m` or ← → reaches *train & bus*, then *train* and *bus*, as the other
modes: a journey leaving now, from [Transitous](https://transitous.org/).
*train* rides rails only: trains, the subway, trams, monorails and
funiculars (Transitous's `RAIL`, `TRAM`, `FUNICULAR` and `OTHER`, where it
puts monorails); *bus* rides buses and coaches only; both walk where they
must. Ferries, planes and aerial lifts come only with *train & bus*. The
window's top line names the mode. Where *train* or *bus* finds nothing, the
window says so, and that *train & bus* has a journey when its answer is
already kept, or to try it. Of the
journeys it answers, the one chosen arrives first when each change counts
as five minutes more, and a later one wins a tie. A bullet train or a
train with a fare of its own (Transitous's `HIGHSPEED_RAIL` and
`LONG_DISTANCE`, a name with 有料 or "Toll", a train's own name and
number such as りょうもう 17号) counts as fifteen minutes more, so it is
chosen only when it saves more than that or nothing else goes. A fare the
answer does not show cannot be told, and such a train counts as any other.
`n` goes through the other journeys of the same answer, best first (`2 of
8` at the top), without asking again; journeys riding the same lines
between the same stops as a better one, only later, are left out, except
the later trains of the best one. The window shows when it leaves and
arrives, how long it takes and how many changes, then each leg: a ride
boards (time and stop), names its line and where it goes (`S3 → S
Charlottenburg Bhf`), and leaves (time, stop and how many stops); a walk
says how far and how long. A journey past midnight marks the next day. All
times are the place's own, summer time included, read from your system's
zone files (`/usr/share/zoneinfo`, `$TZDIR`, …); where there are none,
as on Windows, they are UTC and the window says so.

Where a feed names a line only by a trip's number (Japan Rail's, for
most of Japan outside Tokyo), the window shows the operator instead:
`JR → 大阪`, `Osaka Metro → 住之江公園`. A real number, such as bus `309`
or subway `2`, stays.

On the map each ride is drawn in its line's color, made lighter on the
dark style or darker on the bright one where it would not stand out; in
3D a dark edge (light on the bright style) outlines it, so it shows over
water and buildings. Walks are thinner, dashed on the flat map. Every stop
is a dot, a larger one where a line is boarded, so the map keeps its own
station names. `j` and `k` move through the legs, and the map shows each
whole; `p` flies along the journey.

When Transitous finds no journey, is slow (more than 3 s), cannot be
reached or refuses, the window says which. ttymap gives up on an answer
after 5 seconds.

How well it works depends on the timetables Transitous has
([its sources](https://transitous.org/sources/)). Tried in December 2026:
Tokyo (lines, colors and stations in Japanese and English), Berlin and New
York are complete; London lacks TfL's line colors; elsewhere in Japan the
journeys are right but lines are named by their operator only, and most
large bus companies of Japan's cities are missing. Timetables reach about
three months ahead.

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
| `m`, ← → | car, bicycle, foot, train & bus, train or bus (asks again) |
| `s` | swap From and To |
| `j` `k`, ↑ ↓ | move through the turns or legs; the map goes to each |
| Enter on a turn or leg | go close to it |
| `n` | the next route or journey of the answer, the first again after the last |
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
        transit_url = "https://api.transitous.org/api/v6/plan",  -- MOTIS 2
        color = "#ff5fff",    -- "#af00af" in the bright style
        bold = true,          -- the line three dots wide, flat and 3D
        width_3d = 1.2,       -- in 3D, dots between the line and each of its side lines
        cache_secs = 0,       -- > 0 keeps routes (not journeys) on disk that long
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
| [OSRM by FOSSGIS](https://routing.openstreetmap.de/) | each route: once both ends are set, and when the mode changes; at most one request a second | the two ends' coordinates, the mode, and that up to two other routes are welcome |
| ttymap's place search (Nominatim, Photon, GSI) | Enter on From or To | as for ttymap's own search: the query, the area in view, the label language |
| [Photon](https://photon.komoot.io/) | the same, when the query names a station | the query without 駅 or Station, and the label language |
| [Transitous](https://transitous.org/) | each journey by train and bus, train or bus: once both ends are set in that mode, and when it is chosen; never while typing or moving the map | the two ends' coordinates, and for *train* or *bus* the kinds of vehicle |

Each request carries ttymap's User-Agent,
`ttymap/<version> (https://github.com/Kohei-Wada/ttymap)`, or for Transitous
`ttymap-directions/0.1 (https://github.com/ttymap/ttymap-directions)`, and
nothing about you: no name, no address, no location beyond the places you
asked for.

Journeys come from Transitous, a free, community-run service, under its
[rules for API use](https://transitous.org/api/): open source,
non-commercial use, light on its servers, a User-Agent that names the
application, its version and a contact, and its credit with a link to its
sources, which shows at the bottom of the map while a journey is on it.
The plugin asks once a journey and keeps the answer for the session: it
asks again only for other ends, or once the journey kept has left.
Transitous [keeps](https://transitous.org/privacy/) the address, the
request (with both ends) and the User-Agent of each request for two days.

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
- Journeys at a chosen time, or arriving by one (Transitous can, the
  plugin asks for now only).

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
