package mission

// The mission's trains. Everything stands where the mission says in map
// metres, as spawns and patrols do: the track through its points, a train and
// its stops at the track's nearest place to theirs.
//
//   "vehicles": [
//     { "id": "engine", "model": "../../../models/train/locomotive.glb", "mass": 90 },
//     { "id": "wagon", "model": "../../../models/train/freight_wagon_open.glb", "mass": 12 }
//   ],
//   "tracks": [
//     { "id": "main", "points": [ { "x": -80, "y": 30 }, { "x": 60, "y": 30 }, { "x": 200, "y": 45 } ] }
//   ],
//   "trains": [
//     { "id": "supply", "track": "main", "x": -20, "y": 30, "speed": 8,
//       "cars": [ { "vehicle": "engine" }, { "vehicle": "wagon" }, { "vehicle": "wagon", "turned": true } ],
//       "stops": [ { "x": 90, "y": 30, "wait": 20 } ] }
//   ]
//
// model      relative to the mission file. What a model has to be: rail/vehicle.odin
// points     a train runs from the first to the last; "closed": true joins the
//            last to the first. They may lie outside the map, for a train that
//            comes and goes. "h", the height of the rails' top, is the ground's
//            and RAIL_TOP if left out; outside the map the last one's before it.
//            Between two points the rails rise evenly: one where the ground bends
// x, y       where the train's front is at the start, and at a stop
// wait       seconds; below 0 the train stays

import "core:fmt"
import "core:path/filepath"

import "../rail"

// The rails' top over the ground: sleepers and rails show, the ballast is
// level with it.
RAIL_TOP :: f32(0.27)

// Farther from its track than this a train or a stop is taken for a mistake.
TRACK_REACH :: f32(5)

Vehicle_Def :: struct {
    id: string,
    model: string,
    mass: f32,
}

Track_Point :: struct {
    x: f32,
    y: f32,
    h: Maybe(f32),
}

Track_Def :: struct {
    id: string,
    points: []Track_Point,
    closed: bool,
}

Car_Def :: struct {
    vehicle: string,
    turned: bool,
}

Stop_Def :: struct {
    x: f32,
    y: f32,
    wait: f32,
}

Train_Def :: struct {
    id: string,
    track: string,
    x: f32,
    y: f32,
    speed: f32,
    cars: []Car_Def,
    stops: []Stop_Def,
}

// What the definitions came to: vehicles and tracks in their order, a train's
// stops in metres along its track.
Railway :: struct {
    vehicles: []rail.Vehicle,
    tracks: []rail.Track,
    stops: [][]rail.Stop,
}

// Loads the vehicles, lays the tracks and checks the trains. What is wrong, or
// ""; temp allocated.
railway_load :: proc(lvl: ^Mission, dir: string) -> (problem: string) {
    way := &lvl.railway
    way.vehicles = make([]rail.Vehicle, len(lvl.vehicles))
    for d, i in lvl.vehicles {
        path := d.model
        if !filepath.is_abs(path) do path, _ = filepath.join({dir, d.model}, context.temp_allocator)
        err: string
        way.vehicles[i], err = rail.vehicle_load(path, d.mass if d.mass > 0 else 10)
        if err != "" do return fmt.tprintf("vehicle %q: %s: %s", d.id, path, err)
    }

    way.tracks = make([]rail.Track, len(lvl.tracks))
    for d, i in lvl.tracks {
        if len(d.points) < (3 if d.closed else 2) do return fmt.tprintf("track %q has too few points", d.id)
        points := make([][3]f32, len(d.points), context.temp_allocator)
        // before the first on the map: as high as that one
        h := RAIL_TOP
        for p in d.points do if at, on := rails_at(lvl, p); on {
            h = at
            break
        }
        for p, k in d.points {
            if at, on := rails_at(lvl, p); on do h = at
            points[k] = {p.x, p.y, h}
        }
        way.tracks[i] = rail.track_make(points, d.closed)
    }

    way.stops = make([][]rail.Stop, len(lvl.trains))
    for d, i in lvl.trains {
        t := track_index(lvl, d.track)
        if t < 0 do return fmt.tprintf("train %q: no track %q", d.id, d.track)
        if len(d.cars) == 0 do return fmt.tprintf("train %q has no cars", d.id)
        if d.speed < 0 do return fmt.tprintf("train %q: a speed below 0; a track is run from its first point to its last", d.id)
        track := &way.tracks[t]
        for c, k in d.cars {
            v := vehicle_index(lvl, c.vehicle)
            if v < 0 do return fmt.tprintf("train %q: no vehicle %q", d.id, c.vehicle)
            if k == 0 do continue
            b := d.cars[k - 1]
            if !rail.can_couple({vehicle = &way.vehicles[vehicle_index(lvl, b.vehicle)], turned = b.turned}, {vehicle = &way.vehicles[v], turned = c.turned}) {
                return fmt.tprintf("train %q: car %d (%s) has no coupling to the one ahead (%s)", d.id, k + 1, c.vehicle, b.vehicle)
            }
        }
        train := train_make(lvl, d)
        defer rail.train_destroy(&train)
        length := rail.train_length(&train)
        if track.closed && length > track.length do return fmt.tprintf("train %q is %.0f m long, its track %.0f m", d.id, length, track.length)
        if !track.closed && train.front < length do return fmt.tprintf("train %q is %.0f m long but only %.0f m of track %q lie behind its front", d.id, length, train.front, d.track)
        if _, off := rail.track_nearest(track, {d.x, d.y}); off > TRACK_REACH do return fmt.tprintf("train %q starts %.0f m from track %q", d.id, off, d.track)

        way.stops[i] = make([]rail.Stop, len(d.stops))
        for s, k in d.stops {
            at, off := rail.track_nearest(track, {s.x, s.y})
            if off > TRACK_REACH do return fmt.tprintf("train %q: stop %d is %.0f m from track %q", d.id, k + 1, off, d.track)
            way.stops[i][k] = {at, s.wait}
        }
    }
    return ""
}

railway_destroy :: proc(way: ^Railway) {
    for &v in way.vehicles do rail.vehicle_destroy(&v)
    for &t in way.tracks do rail.track_destroy(&t)
    for s in way.stops do delete(s)
    delete(way.vehicles)
    delete(way.tracks)
    delete(way.stops)
    way^ = {}
}

// The trains as the mission starts them. They point into its railway.
trains_make :: proc(lvl: ^Mission) -> []rail.Run {
    if len(lvl.railway.tracks) == 0 do return nil
    out := make([]rail.Run, len(lvl.trains))
    for d, i in lvl.trains do out[i] = rail.run_make(train_make(lvl, d), d.speed, lvl.railway.stops[i])
    return out
}

trains_destroy :: proc(trains: []rail.Run) {
    for &t in trains do rail.run_destroy(&t)
    delete(trains)
}

@(private)
train_make :: proc(lvl: ^Mission, d: Train_Def) -> rail.Train {
    track := &lvl.railway.tracks[track_index(lvl, d.track)]
    cars := make([]rail.Car, len(d.cars), context.temp_allocator)
    for c, k in d.cars do cars[k] = {vehicle = &lvl.railway.vehicles[vehicle_index(lvl, c.vehicle)], turned = c.turned}
    front, _ := rail.track_nearest(track, {d.x, d.y})
    return rail.train_make(track, front, cars)
}

// The rails' top at a track's point: as given, or over the ground of the map.
@(private)
rails_at :: proc(lvl: ^Mission, p: Track_Point) -> (h: f32, ok: bool) {
    if given, has := p.h.?; has do return given, true
    b := bounds(lvl)
    if p.x < 0 || p.y < 0 || p.x > b.width || p.y > b.depth do return 0, false
    floor, on := floor_at(lvl, {min(p.x, b.width - 0.01), min(p.y, b.depth - 0.01)}) // its edge is the map's too
    return floor + RAIL_TOP, on
}

@(private)
track_index :: proc(lvl: ^Mission, id: string) -> int {
    for t, i in lvl.tracks do if t.id == id do return i
    return -1
}

@(private)
vehicle_index :: proc(lvl: ^Mission, id: string) -> int {
    for v, i in lvl.vehicles do if v.id == id do return i
    return -1
}
