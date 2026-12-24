package rail

// Trains: vehicles buffer to buffer on a track.
//
//   engine, _ := rail.vehicle_load("locomotive.glb", mass = 90)
//   wagon, _  := rail.vehicle_load("freight_wagon_open.glb", mass = 12)
//   train := rail.train_make(&track, 60, {{vehicle = &engine}, {vehicle = &wagon}, {vehicle = &wagon, turned = true}})
//
//   train.target = 8                       // metres a second; below 0 backwards
//   rail.train_update(&train, dt)
//   cut, _ := rail.train_uncouple(&train, 1)   // behind the second: the rest is a train of its own and rolls out
//   if rail.train_gap(&train, &cut) <= 0 do rail.train_couple(&train, &cut)
//
// A train is where its front is, how fast it goes and what is in it. Vehicles
// have no speed of their own: coupled is coupled.

import "core:math"
import "core:math/linalg"

PULL  :: f32(0.6) // metres a second gained a second
BRAKE :: f32(1.2) // and lost
DRAG  :: f32(0.15) // lost by wagons nothing pulls

Car :: struct {
    vehicle: ^Vehicle,
    turned:  bool, // its rear to the train's front
    rolled:  f32,  // metres it ran forwards, its own way: how its wheels stand
}

Train :: struct {
    track:  ^Track,
    front:  f32, // metres along the track of the first car's leading buffers
    speed:  f32,
    target: f32, // what the driver wants
    doors:  f32, // of those cars that have any: 0 shut to 1 open
    cars:   [dynamic]Car,
}

train_make :: proc(track: ^Track, front: f32, cars: []Car, allocator := context.allocator) -> (t: Train) {
    t.track, t.front = track, front
    t.cars = make([dynamic]Car, allocator)
    append(&t.cars, ..cars)
    return
}

train_destroy :: proc(t: ^Train) {
    delete(t.cars)
    t^ = {}
}

train_length :: proc(t: ^Train) -> (l: f32) {
    for c in t.cars do l += c.vehicle.length
    return
}

train_mass :: proc(t: ^Train) -> (m: f32) {
    for c in t.cars do m += c.vehicle.mass
    return
}

// Whether anything in it can pull.
train_driven :: proc(t: ^Train) -> bool {
    for c in t.cars do if c.vehicle.driver > 0 do return true
    return false
}

train_update :: proc(t: ^Train, dt: f32) {
    if dt <= 0 || len(t.cars) == 0 do return
    if train_driven(t) {
        faster := abs(t.target) > abs(t.speed) && t.target * t.speed >= 0
        t.speed = toward(t.speed, t.target, (PULL if faster else BRAKE) * dt)
    } else {
        t.speed = toward(t.speed, 0, DRAG * dt)
    }
    was := t.front
    t.front += t.speed * dt
    if !t.track.closed { // the buffer stops
        at := clamp(t.front, min(train_length(t), t.track.length), t.track.length)
        if at != t.front do t.front, t.speed = at, 0
    }
    ran := t.front - was
    for &c in t.cars do c.rolled += -ran if c.turned else ran
    t.front = track_wrap(t.track, t.front)
}

@(private)
toward :: proc(v, to, by: f32) -> f32 {
    return min(v + by, to) if v < to else max(v - by, to)
}

// Parts the train behind car i. The rest becomes a train of its own, as fast
// as it was. false, and nothing done: there is no coupling behind it.
train_uncouple :: proc(t: ^Train, i: int) -> (rest: Train, ok: bool) {
    if i < 0 || i >= len(t.cars) - 1 do return
    at := t.front
    for c in t.cars[:i + 1] do at -= c.vehicle.length
    rest = train_make(t.track, track_wrap(t.track, at), t.cars[i + 1:], t.cars.allocator)
    rest.speed, rest.doors = t.speed, t.doors
    resize(&t.cars, i + 1)
    return rest, true
}

// Metres from ahead's rear buffers back to behind's front ones; below 0 they
// are into each other. On a closed track the shorter way round.
train_gap :: proc(ahead, behind: ^Train) -> f32 {
    gap := ahead.front - train_length(ahead) - behind.front
    if ahead.track.closed do gap -= math.round(gap / ahead.track.length) * ahead.track.length
    return gap
}

// Hangs `behind` onto `ahead`, buffers together, and empties it. Both go on at
// the speed their masses share. false, and nothing done: another track, or no
// hook or no chain between the two.
train_couple :: proc(ahead, behind: ^Train) -> bool {
    if ahead.track != behind.track || len(ahead.cars) == 0 || len(behind.cars) == 0 do return false
    if !can_couple(ahead.cars[len(ahead.cars) - 1], behind.cars[0]) do return false
    a, b := train_mass(ahead), train_mass(behind)
    if a + b > 0 do ahead.speed = (ahead.speed * a + behind.speed * b) / (a + b)
    gap := train_gap(ahead, behind) // what they moved to touch, their wheels turned
    for c in behind.cars {
        append(&ahead.cars, c)
        last := &ahead.cars[len(ahead.cars) - 1]
        last.rolled += -gap if c.turned else gap
    }
    train_destroy(behind)
    return true
}

// The end of a car that looks to the train's front, or to its rear.
car_end :: proc(c: Car, facing: End) -> End {
    if !c.turned do return facing
    return .Rear if facing == .Front else .Front
}

// One of the two has a chain and the other a hook for it.
can_couple :: proc(ahead, behind: Car) -> bool {
    a, b := ahead.vehicle.coupling[car_end(ahead, .Rear)], behind.vehicle.coupling[car_end(behind, .Front)]
    return a.shackle >= 0 && b.has_hook || b.shackle >= 0 && a.has_hook
}

// A car's place in the world as it is drawn (map x, height, map y): its
// first and last axle on the track, as a stiff vehicle stands on a curve.
car_place :: proc(t: ^Train, i: int) -> Mat4 {
    lead := t.front // the car's leading buffers
    for c in t.cars[:i] do lead -= c.vehicle.length
    c := t.cars[i]
    v := c.vehicle
    way := f32(-1) if c.turned else f32(1) // the vehicle's +z along the track
    zero := lead - way * v.buffers[car_end(c, .Front)]

    drawn :: proc(p: [3]f32) -> [3]f32 {return {p.x, p.z, p.y}}
    front := drawn(track_at(t.track, zero + way * v.axles[.Front]))
    rear := drawn(track_at(t.track, zero + way * v.axles[.Rear]))
    z := linalg.normalize(front - rear)
    x := linalg.normalize(linalg.cross([3]f32{0, 1, 0}, z))
    y := linalg.cross(z, x)
    p := rear - z * v.axles[.Rear]
    return Mat4{
        x.x, y.x, z.x, p.x,
        x.y, y.y, z.y, p.y,
        x.z, y.z, z.z, p.z,
        0, 0, 0, 1,
    }
}

// Every node of car i in the world, for drawing: out[part.node] is a part's.
car_places :: proc(t: ^Train, i: int, out: []Mat4) {
    c := t.cars[i]
    world := car_place(t, i)
    hung: [End]Maybe([3]f32)
    // of two chains between two cars the one ahead's is used, if it can be
    if i + 1 < len(t.cars) {
        end, other := car_end(c, .Rear), car_end(t.cars[i + 1], .Front)
        if h := t.cars[i + 1].vehicle.coupling[other]; h.has_hook do hung[end] = through(world, car_place(t, i + 1), h.hook)
    }
    if i > 0 {
        ahead := t.cars[i - 1]
        end, other := car_end(c, .Front), car_end(ahead, .Rear)
        a, own := ahead.vehicle.coupling[other], c.vehicle.coupling[end]
        if a.has_hook && !(a.shackle >= 0 && own.has_hook) do hung[end] = through(world, car_place(t, i - 1), a.hook)
    }
    vehicle_places(c.vehicle, c.rolled, hung, out[:len(c.vehicle.model.nodes)], t.doors)
    for &m in out[:len(c.vehicle.model.nodes)] do m = world * m

    through :: proc(world, other: Mat4, p: [3]f32) -> [3]f32 {
        return (linalg.inverse(world) * other * [4]f32{p.x, p.y, p.z, 1}).xyz
    }
}

// The ground a car covers, for the simulation: who is run over, what hides
// whom. On the map: the middle, the way its +z points, half its length and width.
Footprint :: struct {
    centre, along: [2]f32,
    half:          [2]f32,
    floor, top:    f32, // the rails' height, and its highest point's
}

car_footprint :: proc(t: ^Train, i: int) -> Footprint {
    v, m := t.cars[i].vehicle, car_place(t, i)
    mid := (m * [4]f32{(v.lo.x + v.hi.x) / 2, 0, (v.buffers[.Front] + v.buffers[.Rear]) / 2, 1}).xyz
    return {{mid.x, mid.z}, linalg.normalize0([2]f32{m[2].x, m[2].z}), {v.length / 2, (v.hi.x - v.lo.x) / 2}, mid.y, mid.y + v.hi.y}
}

footprint_holds :: proc(f: Footprint, p: [2]f32, margin := f32(0)) -> bool {
    d := p - f.centre
    return abs(linalg.dot(d, f.along)) <= f.half.x + margin && abs(d.x * f.along.y - d.y * f.along.x) <= f.half.y + margin
}

// How far a point on the map is from a car's side; below 0 inside.
footprint_off :: proc(f: Footprint, p: [2]f32) -> f32 {
    d := p - f.centre
    q := [2]f32{abs(linalg.dot(d, f.along)), abs(d.x * f.along.y - d.y * f.along.x)} - f.half
    return linalg.length(linalg.max(q, 0)) + min(max(q.x, q.y), 0)
}

// Whether the straight line between two points of the map goes through a car,
// from the ground up to its highest point.
footprint_cuts :: proc(f: Footprint, a, b: [3]f32) -> bool {
    local :: proc(f: Footprint, p: [3]f32) -> [3]f32 {
        d := p.xy - f.centre
        return {linalg.dot(d, f.along), d.x * f.along.y - d.y * f.along.x, p.z}
    }
    from, way := local(f, a), local(f, b) - local(f, a)
    lo := [3]f32{-f.half.x, -f.half.y, f.floor - 1}
    hi := [3]f32{f.half.x, f.half.y, f.top}
    t0, t1 := f32(0), f32(1)
    for k in 0 ..< 3 {
        if abs(way[k]) < 1e-9 {
            if from[k] <= lo[k] || from[k] >= hi[k] do return false
            continue
        }
        u, v := (lo[k] - from[k]) / way[k], (hi[k] - from[k]) / way[k]
        t0, t1 = max(t0, min(u, v)), min(t1, max(u, v))
    }
    return t0 < t1
}
