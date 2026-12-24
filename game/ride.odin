package game

// The player in a wagon: in through an open doorway while the train stands,
// unseen and unheard as long as he is inside, out at a stop on either side.
//
// Climbing in and out he can be seen and touched like anywhere else. Inside,
// only a guard who is alerted finds him, and only by getting to a doorway
// while the doors are open: whoever saw him climb in goes there.

import "core:math/linalg"

import "../actors"
import "../geom"
import "../mission"
import "../rail"

RIDE_CLIMB :: f32(0.6) // seconds in, and out
// The doors have to be this far open. They take rail.DOORS from open to shut,
// so whoever still gets in is in before it leaves.
RIDE_OPEN :: f32(0.5)
RIDE_REACH :: f32(1.5) // from him to the doorway, metres
RIDE_FLOOR :: f32(1.2) // a wagon's, above the rails
FOUND_REACH :: f32(1.8) // from a guard to the doorway: beside the wagon, and an arm's length
// How far below the rails and above them the ground may lie to climb from or to
RIDE_DOWN :: f32(1)
RIDE_UP :: f32(1.5)

Ride_State :: enum {
    None,
    Boarding,
    Aboard,
    Leaving,
}

Ride :: struct {
    state:      Ride_State,
    train, car: int,
    door:       int, // of the vehicle's doorways: the one he came in by
    from, to:   [3]f32, // while he climbs; in the car, so that it may move
    spent:      f32,
    land:       geom.Point, // where he gets off, and the floor there
    land_h:     f32,
}

// The open doorway within his reach; ok is false without one.
ride_doorway :: proc(world: ^World) -> (train, car, door: int, ok: bool) {
    best := RIDE_REACH
    p := world.player
    if world.ride.state != .None || p.climb.active do return
    for &r, i in world.trains {
        if !doors_open(&r.train) do continue
        for c, k in r.train.cars do for d, n in c.vehicle.doorways {
            at := on_map(&r.train, k, d)
            f := rail.car_footprint(&r.train, k)
            if p.h < f.floor - RIDE_DOWN || p.h > f.floor + RIDE_UP do continue
            if off := linalg.length(at.xy - {p.position.x, p.position.y}); off < best do train, car, door, ok, best = i, k, n, true, off
        }
    }
    return
}

// What there is to say about it, for the overlay; "" for nothing.
ride_hint :: proc(world: ^World) -> string {
    switch world.ride.state {
    case .None:
        if _, _, _, ok := ride_doorway(world); ok do return "E: climb into the wagon"
    case .Boarding, .Leaving:
    case .Aboard:
        return "E: get out, WASD held: on that side" if ride_may_leave(world) else "HIDDEN IN THE WAGON - its doors open at the next stop"
    }
    return ""
}

// Starts climbing in, if there is a doorway.
ride_board :: proc(world: ^World) -> bool {
    train, car, door, ok := ride_doorway(world)
    if !ok do return false
    p, t := &world.player, &world.trains[train].train
    world.ride = {
        state = .Boarding, train = train, car = car, door = door,
        from = in_car(t, car, {p.position.x, p.position.y, p.h}),
        to = inside(t, car, door),
    }
    p.velocity = {}
    p.footstep_timer = 0
    return true
}

// Whether he can get out now, wherever to.
ride_may_leave :: proc(world: ^World) -> bool {
    return world.ride.state == .Aboard && doors_open(&world.trains[world.ride.train].train)
}

// Moves him with the car. true when he makes a noise: his feet on the wagon's
// floor or the ground, quieter if he sneaks.
ride_update :: proc(world: ^World, input: Input, dt: f32) -> (noise: bool) {
    r, p := &world.ride, &world.player
    t := &world.trains[r.train].train
    p.crouched = false
    if r.state == .Aboard && input.interact && ride_may_leave(world) do ride_leave(world, input)

    at := inside(t, r.car, r.door)
    if r.state != .Aboard {
        r.spent += dt
        done := r.spent >= RIDE_CLIMB
        at = linalg.lerp(r.from, r.to, min(r.spent / RIDE_CLIMB, 1))
        if done {
            noise = true
            p.footstep_noise_radius = actors.PLAYER_SNEAK_NOISE_RADIUS if input.sneak else actors.PLAYER_WALK_NOISE_RADIUS
            p.footstep_noise_intensity = actors.PLAYER_SNEAK_NOISE_INTENSITY if input.sneak else actors.PLAYER_WALK_NOISE_INTENSITY
            if r.state == .Leaving {
                p.position, p.h = r.land, r.land_h
                r^ = {}
                return
            }
            r.state = .Aboard
        }
    }
    m := on_map(t, r.car, at)
    p.position, p.h = {m.x, m.y}, m.z
    return
}

// Starts climbing out: on the side the input points to, else where he came in,
// else on the other. Nothing happens if there is no room on either.
@(private = "file")
ride_leave :: proc(world: ^World, input: Input) {
    r := &world.ride
    t := &world.trains[r.train].train
    v := t.cars[r.car].vehicle
    f := rail.car_footprint(t, r.car)
    out :: proc(t: ^rail.Train, car: int, d: [3]f32) -> [2]f32 { // the way out of a doorway
        return linalg.normalize0(on_map(t, car, {d.x, d.y, d.z}).xy - on_map(t, car, {0, d.y, d.z}).xy)
    }
    wish := [2]f32{input.move.x, input.move.y}
    first, best := r.door, f32(0.1)
    for d, n in v.doorways do if s := linalg.dot(out(t, r.car, d), wish); s > best do first, best = n, s
    for turn in 0 ..< len(v.doorways) {
        n := (first + turn) % len(v.doorways)
        d := v.doorways[n]
        way := out(t, r.car, d)
        beside := on_map(t, r.car, {0, d.y, d.z}).xy + way * (f.half.y + mission.MAP_BODY_RADIUS + 0.1)
        for along in ([]f32{0, 0.5, -0.5, 1, -1}) {
            q := beside + f.along * along
            h, ground := mission.floor_at(&world.level, {q.x, q.y}, f.floor)
            if !ground || h < f.floor - RIDE_DOWN || h > f.floor + RIDE_UP do continue
            if blocked, _ := mission.step_collides(&world.level, {q.x, q.y}, world.player.radius, h); blocked do continue
            r.state, r.spent, r.door = .Leaving, 0, n
            r.from, r.to = inside(t, r.car, n), in_car(t, r.car, {q.x, q.y, h})
            r.land, r.land_h = {q.x, q.y}, h
            world.player.facing = {way.x, way.y}
            return
        }
    }
}

// Whether a guard who is after him looks into the open wagon.
ride_found :: proc(world: ^World) -> bool {
    r := &world.ride
    t := &world.trains[r.train].train
    if !doors_open(t) do return false
    floor := rail.car_footprint(t, r.car).floor
    for g in world.guards {
        if g.dead || g.awareness.state != .ALERTED || g.h < floor - RIDE_DOWN || g.h > floor + RIDE_UP do continue
        for d in t.cars[r.car].vehicle.doorways {
            if linalg.length(on_map(t, r.car, d).xy - {g.position.x, g.position.y}) < FOUND_REACH do return true
        }
    }
    return false
}

@(private = "file")
doors_open :: proc(t: ^rail.Train) -> bool {
    return t.speed == 0 && t.doors >= RIDE_OPEN
}

// Where he sits, in the car.
@(private = "file")
inside :: proc(t: ^rail.Train, car, door: int) -> [3]f32 {
    return {0, RIDE_FLOOR, t.cars[car].vehicle.doorways[door].z}
}

// A place in a car on the map, x, y and height, and back.
@(private = "file")
on_map :: proc(t: ^rail.Train, car: int, p: [3]f32) -> [3]f32 {
    return (rail.car_place(t, car) * [4]f32{p.x, p.y, p.z, 1}).xzy
}

@(private = "file")
in_car :: proc(t: ^rail.Train, car: int, p: [3]f32) -> [3]f32 {
    return (linalg.inverse(rail.car_place(t, car)) * [4]f32{p.x, p.z, p.y, 1}).xyz
}
