package mission

// Where the trains are this frame, for whoever walks and looks: update it once
// the trains moved (game.update does), and step_collides, the guards' eyes and
// their routes all go by it. A mission without trains has none of it, but for
// the planes that are parked in it, and their wrecks (planes.odin).

import "core:math"
import "core:math/linalg"

import "../gamemap"
import "../geom"
import "../rail"

// Faster than this a train kills whom it runs into.
DEADLY_SPEED :: f32(0.3)
// It reached him when its side is this near his middle. Whoever walks up to it
// is stopped a body's radius off, so standing beside a passing train is safe.
HIT_REACH :: f32(0.1)
BODY_HEIGHT :: f32(1.8)
TRAIN_HEIGHT :: f32(4) // for one that is not there yet

// How far ahead a guard on his round looks out for a train, in its seconds,
// and how near its middle line he does not go meanwhile.
LOOKOUT_TIME :: f32(5)
LOOKOUT_REACH :: f32(2.8)
// How loud a train is right beside it, as intensity (running steps are 1.5),
// from what speed on, and how far off nothing is left of it, metres.
DIN :: f32(1.6)
DIN_SPEED :: f32(6)
DIN_REACH :: f32(40)
// Routes stay this clear of a parked train's nose: it may leave any moment.
NOSE :: f32(3)

Car_Box :: struct {
    using box: rail.Footprint,
    speed: f32,
}

Traffic :: struct {
    cars: [dynamic]Car_Box,
    ahead: [dynamic][3]f32, // where a moving train is or will be within LOOKOUT_TIME
    parked: [dynamic]bool, // a train each: it stands
    still: [dynamic]rail.Footprint, // planes and wrecks
    closed: []bool, // the map's cells under parked trains and planes, for gamemap.Agent; empty: none
}

// true if a train came to a stand or left: routes planned before are off.
traffic_update :: proc(lvl: ^Mission, trains: []rail.Run) -> (changed: bool) {
    t := &lvl.traffic
    clear(&t.cars)
    clear(&t.ahead)
    changed = len(t.parked) != len(trains)
    resize(&t.parked, len(trains))
    for &r, i in trains {
        speed := abs(r.train.speed)
        for k in 0 ..< len(r.train.cars) do append(&t.cars, Car_Box{rail.car_footprint(&r.train, k), speed})
        if speed > 0 {
            far := speed * LOOKOUT_TIME
            if r.next < len(r.stops) do far = min(far, r.to_go)
            for d := -rail.train_length(&r.train); d < far + 1; d += 1 do append(&t.ahead, rail.track_at(r.train.track, r.train.front + d))
        }
        if t.parked[i] != (speed == 0) do t.parked[i], changed = speed == 0, true
    }
    if changed do close_cells(lvl, trains)
    return
}

traffic_destroy :: proc(t: ^Traffic) {
    delete(t.cars)
    delete(t.ahead)
    delete(t.parked)
    delete(t.still)
    delete(t.closed)
    t^ = {}
}

@(private)
close_cells :: proc(lvl: ^Mission, trains: []rail.Run) {
    t, m := &lvl.traffic, &lvl.game_map
    delete(t.closed)
    t.closed = nil
    // so far off that a body walking from cell to cell does not cut a corner
    clear_of := math.sqrt((MAP_BODY_RADIUS + 0.02) * (MAP_BODY_RADIUS + 0.02) + m.cell * m.cell / 2)
    close :: proc(t: ^Traffic, m: ^gamemap.Map, f: rail.Footprint, clear_of: f32) {
        if t.closed == nil do t.closed = make([]bool, m.w * m.h)
        reach := linalg.length(f.half) + clear_of + m.cell
        x0, y0 := int((f.centre.x - reach) / m.cell), int((f.centre.y - reach) / m.cell)
        x1, y1 := int((f.centre.x + reach) / m.cell), int((f.centre.y + reach) / m.cell)
        for y in max(y0, 0) ..= min(y1, m.h - 1) do for x in max(x0, 0) ..= min(x1, m.w - 1) {
            ground, _ := gamemap.height(m, {0, i32(x), i32(y)})
            if ground >= f.top || ground + BODY_HEIGHT <= f.floor do continue // on a bridge
            if rail.footprint_off(f, gamemap.cell_centre(m, x, y)) < clear_of do t.closed[y * m.w + x] = true
        }
    }
    for f in t.still do close(t, m, f, clear_of)
    for &r, i in trains do if t.parked[i] {
        for k in 0 ..< len(r.train.cars) {
            f := rail.car_footprint(&r.train, k)
            if k == 0 { // longer by the nose
                way := f.along * (-1 if r.train.cars[0].turned else 1)
                f.centre += way * NOSE / 2
                f.half.x += NOSE / 2
            }
            close(t, m, f, clear_of)
        }
    }
}

// Whether a body on the floor at height h can not step to a point for a train
// or a plane.
// From where it stands, if that is given: whoever is nearer to one than a body
// can walk up to it (it came to a stand there) may leave or go along it.
traffic_blocks :: proc(lvl: ^Mission, to: geom.Point, h: f32, from: Maybe(geom.Point) = nil) -> (blocked, moving: bool) {
    stops :: proc(f: rail.Footprint, to: geom.Point, h: f32, from: Maybe(geom.Point)) -> bool {
        if h >= f.top || h + BODY_HEIGHT <= f.floor do return false
        off := rail.footprint_off(f, {to.x, to.y})
        if off >= MAP_BODY_RADIUS do return false
        p, given := from.?
        return !given || rail.footprint_off(f, {p.x, p.y}) >= min(MAP_BODY_RADIUS, off + 1e-4)
    }
    for f in lvl.traffic.still do blocked |= stops(f, to, h, from)
    for c in lvl.traffic.cars do if stops(c, to, h, from) {
        blocked = true
        moving |= c.speed > 0
    }
    return
}

// Whether someone at a point on the floor at height h is under a moving train.
traffic_hits :: proc(lvl: ^Mission, p: geom.Point, h: f32) -> bool {
    for c in lvl.traffic.cars {
        if c.speed <= DEADLY_SPEED || h >= c.top || h + BODY_HEIGHT <= c.floor do continue
        if rail.footprint_off(c, {p.x, p.y}) < HIT_REACH do return true
    }
    return false
}

// Whether a car or a plane stands between two points.
traffic_hides :: proc(lvl: ^Mission, eye, target: [3]f32) -> bool {
    for c in lvl.traffic.cars do if rail.footprint_cuts(c, eye, target) do return true
    for f in lvl.traffic.still do if rail.footprint_cuts(f, eye, target) do return true
    return false
}

// Whether a point on the floor at height h is where a train passes, or is
// about to. Not one on a bridge over it, or under it.
train_coming :: proc(lvl: ^Mission, p: geom.Point, h: f32) -> bool {
    for a in lvl.traffic.ahead {
        if h + BODY_HEIGHT <= a.z || h >= a.z + TRAIN_HEIGHT do continue
        d := a.xy - {p.x, p.y}
        if linalg.dot(d, d) < LOOKOUT_REACH * LOOKOUT_REACH do return true
    }
    return false
}

// How loud the trains are at a point: what is not louder there goes unheard.
// A slow one is quieter, one that stands is silent.
traffic_din :: proc(lvl: ^Mission, p: geom.Point) -> (din: f32) {
    for c in lvl.traffic.cars {
        off := max(rail.footprint_off(c, {p.x, p.y}), 0)
        din = max(din, DIN * min(c.speed / DIN_SPEED, 1) * (1 - off / DIN_REACH))
    }
    return
}
