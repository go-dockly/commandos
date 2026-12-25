package wreck

// A train and the bridge under it, from the moment the charge goes off. Until
// then a train is one number along its track (rail/); from then on each car, each
// span and each block of a pier is a stiff box of its own.
//
//   w := wreck.make_wreck(&train, ground)
//   wreck.bridge_add(&w, bridge)
//   wreck.blow(&w, pier = 2)
//   wreck.update(&w, dt)            // any dt: it goes in steps of its own
//
//   body.odin     the boxes
//   wreck.odin    a step: falling, touching, coupled, on the rails
//   bridge.odin   spans on piers, and a pier cut
//
// No window, no clock, no randomness: the same blast at the same moment is the
// same wreck, whatever the frames' length. As drawn: x, height, map y; tonnes,
// metres, seconds, so forces are kN.
//
//   odin test wreck

import "core:math"
import "core:math/linalg"
import "core:strings"

import "../rail"

import "../../owgpu/glb"

STEP :: f32(1.0 / 600)
GRAVITY :: f32(9.81)

// The coupling holds this much, kN: two wagons that hang from it, no engine.
COUPLING :: f32(650)
SLACK :: f32(0.04) // metres a chain gives before it pulls: it is screwed tight
YIELD :: f32(2e-4) // and metres a kN once it does: the hooks are sprung, a hand's breadth and more
// A wheel this far off its rail, up or aside, has left it.
FLANGE :: f32(0.12)
GAUGE :: f32(1.5) // between the middles of the rails
// The driver has seen it after so many seconds. The brakes also go on by
// themselves in every car once a coupling parts: that opens the brake pipe.
NOTICES :: f32(1)

// What is in one another is eased apart no faster than this, metres a second:
// put right at once, a hand's breadth in a step would be a gun.
EASE :: f32(1)
GRIP :: f32(0.5) // iron on earth, on stone, on iron
BOUNCE :: f32(0.08)
RESTS :: f32(1.5) // seconds without getting anywhere, and it is over
LONGEST :: f32(45) // and in any case
HARD :: f32(2.5) // a blow of so many metres a second is worth telling of
LOSES_PARTS :: f32(7) // and of so many a car's wheels and doors come off

// The ground's height at a place, x and map y.
Ground :: struct {
    height: proc(data: rawptr, at: [2]f32) -> f32,
    data:   rawptr,
}

// One wheelset of a car. It holds on to the rails from above and from the side
// and rolls along them freely.
Axle :: struct {
    body:  int,
    at:    Vec3, // on the rail's top between its wheels, in the body
    on:    bool,
    along: f32, // the track, metres
    bed:   int, // whose rails: of beds
}

// A stretch of the track and what carries it: it goes where that goes.
Bed :: struct {
    from, to: f32,
    body:     int, // -1: the earth
    pos:      Vec3, // the body's, as it was when the rails were laid
    rot:      Quat,
}

Link :: struct {
    a, b:   int, // bodies, a ahead
    at, to: Vec3, // in each
    pull:   f32, // kN, over the last moments
    taut:   bool,
    parted: bool,
}

// A body's point held in place: a span on its pier.
Pin :: struct {
    body: int,
    at:   Vec3, // in it
    to:   Vec3, // in the world
    pier: int,
    loose: bool, // its span has lost the other end: it slides
}

// Something hit something.
Hit :: struct {
    time:  f32,
    body:  int,
    at:    Vec3,
    speed: f32,
    mass:  f32,
}

Wreck :: struct {
    track:   ^rail.Track,
    ground:  Ground,
    bodies:  [dynamic]Body, // the train's cars first, in its order
    cars:    [dynamic]rail.Car,
    middles: [dynamic]Vec3, // a car's centre of mass, in its vehicle
    axles:   [dynamic]Axle,
    beds:    [dynamic]Bed,
    links:   [dynamic]Link,
    pins:    [dynamic]Pin,
    hits:    [dynamic]Hit,
    contacts: [dynamic]Contact, // a step's; kept for the memory
    time:    f32, // since the blast
    left:    f32, // of a frame, less than a step
    brakes:  bool,
    calm:    f32, // seconds since that was last looked at
    over:    bool, // it all lies still: nothing is reckoned any more
}

@(private)
Contact :: struct {
    a, b:   int, // b -1: the ground
    pa, pb: Vec3, // in each; the ground's in the world
    n:      Vec3, // out of b
    force:  f32, // the impulse times the step
    came:   f32, // how fast a came at b, below 0
}

// The train as it is this moment, on its track, coupled. It keeps the track and
// the vehicles, which stay the caller's; the train itself it does not touch.
make_wreck :: proc(t: ^rail.Train, ground: Ground) -> (w: Wreck) {
    w.track, w.ground = t.track, ground
    append(&w.beds, Bed{-max(f32), max(f32), -1, 0, 1})
    lead := t.front
    for c, i in t.cars {
        v := c.vehicle
        m := rail.car_place(t, i)
        rot := linalg.quaternion_from_matrix4_f32(m)
        // the weight is low down: frames, wheels, the load on the floor
        middle := Vec3{0, 0.38 * v.hi.y, (v.buffers[.Front] + v.buffers[.Rear]) / 2}
        lo := Vec3{v.lo.x, 0.3, v.buffers[.Rear] + 0.15} - middle // the buffers give a little
        hi := Vec3{v.hi.x, v.hi.y, v.buffers[.Front] - 0.15} - middle
        b := body_make(.Car, i, (m * [4]f32{middle.x, middle.y, middle.z, 1}).xyz, rot, lo, hi, max(v.mass, 1))
        way := f32(-1) if c.turned else f32(1)
        b.vel = m[2].xyz * way * t.speed
        append(&w.bodies, b)
        append(&w.cars, c)
        append(&w.middles, middle)

        zero := lead - way * v.buffers[rail.car_end(c, .Front)]
        at := axles_of(v, context.temp_allocator)
        for z in at do append(&w.axles, Axle{body = i, at = Vec3{0, 0, z} - middle, on = true, along = zero + way * z})
        if i > 0 {
            ahead := t.cars[i - 1]
            e, f := rail.car_end(ahead, .Rear), rail.car_end(c, .Front)
            append(&w.links, Link{a = i - 1, b = i, at = Vec3{0, 1.05, ahead.vehicle.buffers[e]} - w.middles[i - 1], to = Vec3{0, 1.05, v.buffers[f]} - middle})
        }
        lead -= v.length
    }
    return
}

destroy :: proc(w: ^Wreck) {
    for &b in w.bodies do body_destroy(&b)
    delete(w.bodies)
    delete(w.cars)
    delete(w.middles)
    delete(w.axles)
    delete(w.beds)
    delete(w.links)
    delete(w.pins)
    delete(w.hits)
    delete(w.contacts)
    w^ = {}
}

// z of a vehicle's wheels.
@(private)
axles_of :: proc(v: ^rail.Vehicle, allocator := context.allocator) -> []f32 {
    out := make([dynamic]f32, allocator)
    at := glb.rest(v.model, context.temp_allocator)
    for wheel in v.wheels do append(&out, at[wheel.node][3].z)
    return out[:]
}

// A car as rail draws it: the place of its vehicle's origin.
car_matrix :: proc(w: ^Wreck, i: int) -> Mat4 {
    return body_matrix(&w.bodies[i]) * linalg.matrix4_translate_f32(-w.middles[i])
}

// Lets it run. In steps of its own, so that a wreck does not depend on frames.
update :: proc(w: ^Wreck, dt: f32) {
    if w.over do return
    w.left += dt
    for w.left >= STEP && !w.over {
        w.left -= STEP
        step(w, STEP)
    }
}

@(private)
step :: proc(w: ^Wreck, h: f32) {
    w.time += h
    if w.time > NOTICES do w.brakes = true

    for &b in w.bodies {
        b.was, b.turned = b.pos, b.rot
        if b.inv_mass == 0 do continue
        b.vel.y -= GRAVITY * h
        b.moved = b.vel * h
        b.pos += b.moved
        b.rot = rotate(b.rot, b.spin * h)
    }

    touch(w)
    for &a in w.axles do if a.on do on_rails(w, &a)
    for &l in w.links do if !l.parted do coupled(w, &l, h)
    #reverse for p, i in w.pins {
        b := &w.bodies[p.body]
        if b.inv_mass == 0 do continue
        at := to_world(b, p.at)
        d := p.to - at
        if p.loose { // it slides on its bearing, and then off it
            along := linalg.quaternion_mul_vector3(b.rot, Vec3{0, 0, 1})
            slid := linalg.dot(d, along)
            if abs(slid) > SEAT || abs(along.y) > TIPS {
                unordered_remove(&w.pins, i)
                continue
            }
            d -= along * slid
            d.y = max(d.y, 0) // it carries from below, and holds nothing down
        }
        if far := linalg.length(d); far > 1e-7 do put_right(b, nil, at, 0, d / far, eased(far, -linalg.dot(speed_at(b, at), d / far)))
    }
    for &c in w.contacts do press(w, &c)

    for &b in w.bodies {
        if b.inv_mass == 0 do continue
        b.vel = b.moved / h
        q := b.rot * conj(b.turned)
        b.spin = Vec3{q.x, q.y, q.z} * (2 / h if q.w >= 0 else -2 / h)
    }
    for &c in w.contacts do if c.force > 0 do rub(w, &c, h)
    for &l in w.links do if l.taut && !l.parted do calm_down(w, &l, h)
    brake(w, h)

    parts_off(w)
    rest(w, h)
}

// It is over once nothing got anywhere in a while. Heaps tremble a little, so
// speeds would not tell.
@(private)
rest :: proc(w: ^Wreck, h: f32) {
    w.calm += h
    if w.calm < RESTS do return
    w.calm = 0
    still := true
    for &b in w.bodies do if b.inv_mass > 0 {
        q := b.rot * conj(b.facing)
        if linalg.length(b.pos - b.rested) > 0.05 || abs(q.w) < 0.9998 do still = false // 2 degrees
        b.rested, b.facing = b.pos, b.rot
    }
    if !still && w.time < LONGEST do return
    w.over = true
    for &b in w.bodies do b.vel, b.spin = 0, 0
}

// How much of an error to put right in a step: what came in it, and a little of
// the rest. came: how fast it grows.
@(private)
eased :: proc(far, came: f32) -> f32 {
    return min(far, (max(came, 0) + EASE) * STEP)
}

@(private)
against :: proc(a, b: ^Body, p: Vec3) -> Vec3 {return speed_at(a, p) - (speed_at(b, p) if b != nil else 0)}

// ---------------------------------------------------------------------------
// On the rails, and coupled
// ---------------------------------------------------------------------------

@(private)
drawn :: proc(p: Vec3) -> Vec3 {return p.xzy} // of the map: x, height, y

// The track's own axes at a place: along it, to its side, and up from it.
@(private)
rail_axes :: proc(t: ^rail.Track, along: f32) -> (way, side, up: Vec3) {
    way = linalg.normalize(drawn(rail.track_at(t, along + 0.3)) - drawn(rail.track_at(t, along - 0.3)))
    side = linalg.normalize(linalg.cross(Vec3{0, 1, 0}, way))
    return way, side, linalg.cross(way, side)
}

// Keeps an axle on its rails, or lets it go: past their end, lifted off, or
// where the next stretch is not where it was laid.
@(private)
on_rails :: proc(w: ^Wreck, a: ^Axle) {
    b := &w.bodies[a.body]
    p := to_world(b, a.at)
    way, side, up, e: Vec3
    for try := 0; ; try += 1 {
        bed := w.beds[a.bed]
        // where that would be had the rails not moved
        q := p
        if bed.body >= 0 do q = bed.pos + linalg.quaternion_mul_vector3(bed.rot, to_body(&w.bodies[bed.body], p))
        way, side, up = rail_axes(w.track, a.along)
        a.along = rail.track_wrap(w.track, a.along + linalg.dot(q - drawn(rail.track_at(w.track, a.along)), way))
        e = q - drawn(rail.track_at(w.track, a.along))
        if a.along >= bed.from && a.along <= bed.to && !(bed.body >= 0 && w.bodies[bed.body].gone) do break
        a.on = false
        if try > 0 do return
        for next, i in w.beds do if a.along >= next.from && a.along <= next.to && i != a.bed do a.bed, a.on = i, true
        if !a.on do return
    }
    high, off := linalg.dot(e, up), linalg.dot(e, side)
    if high > FLANGE || high < -2 * FLANGE || abs(off) > FLANGE {
        a.on = false
        return
    }
    bed := w.beds[a.bed]
    c: ^Body
    if bed.body >= 0 {
        c = &w.bodies[bed.body]
        turn := c.rot * conj(bed.rot)
        side, up = linalg.quaternion_mul_vector3(turn, side), linalg.quaternion_mul_vector3(turn, up)
    }
    // each of its two wheels stands on its own rail
    for half in ([2]f32{-GAUGE / 2, GAUGE / 2}) {
        wheel := to_world(b, a.at + {half, 0, 0})
        if low := high + linalg.dot(wheel - p, up); low < 0 do put_right(b, c, wheel, wheel, up, eased(-low, -linalg.dot(against(b, c, wheel), up)))
    }
    if off < 0 do side = -side
    if off != 0 do put_right(b, c, p, p, -side, eased(abs(off), linalg.dot(against(b, c, p), side)))
}

@(private)
coupled :: proc(w: ^Wreck, l: ^Link, h: f32) {
    a, b := &w.bodies[l.a], &w.bodies[l.b]
    pa, pb := to_world(a, l.at), to_world(b, l.to)
    d := pb - pa
    far := linalg.length(d)
    force := f32(0)
    l.taut = far > SLACK
    if l.taut do force = put_right(a, b, pa, pb, d / far, far - SLACK, YIELD / (h * h)) / (h * h)
    l.pull += (force - l.pull) * min(h / 0.03, 1)
    if l.pull > COUPLING do l.parted, w.brakes = true, true
}

// The springs in the draw gear rub: a car that hangs in its chain does not
// bounce on for long.
@(private)
calm_down :: proc(w: ^Wreck, l: ^Link, h: f32) {
    RUBS :: f32(8) // of its speed, a second
    a, b := &w.bodies[l.a], &w.bodies[l.b]
    pa, pb := to_world(a, l.at), to_world(b, l.to)
    n := linalg.normalize0(pb - pa)
    v := linalg.dot(speed_at(b, pb) - speed_at(a, pa), n) * RUBS * h
    ease := give(a, pa - a.pos, n) + give(b, pb - b.pos, n)
    if ease <= 0 do return
    kick(a, pa - a.pos, n * (v / ease))
    kick(b, pb - b.pos, -n * (v / ease))
}

// The brakes of the cars that still have wheels on rails, against what those lie on.
@(private)
brake :: proc(w: ^Wreck, h: f32) {
    first := 0
    for &c, i in w.cars {
        on, all := 0, 0
        bed := -1
        for a in w.axles[first:] {
            if a.body != i do break
            all += 1
            if a.on do on, bed = on + 1, w.beds[a.bed].body
        }
        first += all
        if on == 0 do continue
        b := &w.bodies[i]
        way := linalg.quaternion_mul_vector3(b.rot, Vec3{0, 0, 1})
        v := linalg.dot(b.vel, way)
        c.rolled += v * h
        if !w.brakes do continue
        if bed >= 0 do v -= linalg.dot(w.bodies[bed].vel, way)
        b.vel -= way * math.sign(v) * min(abs(v), rail.BRAKE * f32(on) / f32(all) * h)
    }
}

// ---------------------------------------------------------------------------
// Touching
// ---------------------------------------------------------------------------

@(private)
touch :: proc(w: ^Wreck) {
    clear(&w.contacts)
    for &a, i in w.bodies {
        if a.gone do continue
        if a.inv_mass > 0 do for p in a.points {
            q := to_world(&a, p)
            deep := w.ground.height(w.ground.data, q.xz) - q.y
            if deep <= 0 do continue
            n := slope(w, q.xz)
            append(&w.contacts, Contact{a = i, b = -1, pa = p, pb = q + n * (deep * n.y), n = n, came = linalg.dot(speed_at(&a, q), n)})
        }
        for j in i + 1 ..< len(w.bodies) {
            b := &w.bodies[j]
            if b.gone || a.inv_mass == 0 && b.inv_mass == 0 || linalg.length(a.pos - b.pos) > a.reach + b.reach do continue
            had := len(w.contacts)
            points_in(w, i, j)
            points_in(w, j, i)
            if b.kind == .Part && b.of == i && b.inside { // it is only coming out of there
                b.inside = len(w.contacts) > had
                resize(&w.contacts, had)
            }
        }
    }
}

// The points of body i that are in j, out by the shortest way.
@(private)
points_in :: proc(w: ^Wreck, i, j: int) {
    a, b := &w.bodies[i], &w.bodies[j]
    for p in a.points {
        q := to_world(a, p)
        if linalg.length(q - b.pos) > b.reach do continue
        l := to_body(b, q)
        least, axis, sign := max(f32), 0, f32(1)
        for k in 0 ..< 3 {
            if d := b.hi[k] - l[k]; d < least do least, axis, sign = d, k, 1
            if d := l[k] - b.lo[k]; d < least do least, axis, sign = d, k, -1
        }
        if least <= 0 do continue
        out, face: Vec3
        out[axis] = sign
        face = l
        face[axis] = b.hi[axis] if sign > 0 else b.lo[axis]
        n := linalg.quaternion_mul_vector3(b.rot, out)
        append(&w.contacts, Contact{a = i, b = j, pa = p, pb = face, n = n, came = linalg.dot(speed_at(a, q) - speed_at(b, q), n)})
    }
}

@(private)
slope :: proc(w: ^Wreck, at: [2]f32) -> Vec3 {
    E :: f32(0.25)
    g := w.ground
    return linalg.normalize(Vec3{
        g.height(g.data, at - {E, 0}) - g.height(g.data, at + {E, 0}), 2 * E,
        g.height(g.data, at - {0, E}) - g.height(g.data, at + {0, E}),
    })
}

@(private)
press :: proc(w: ^Wreck, c: ^Contact) {
    a := &w.bodies[c.a]
    b := &w.bodies[c.b] if c.b >= 0 else nil
    pa := to_world(a, c.pa)
    pb := to_world(b, c.pb) if b != nil else c.pb
    deep := linalg.dot(pb - pa, c.n)
    if deep <= 0 do return
    c.force = put_right(a, b, pa, pb, c.n, eased(deep, -c.came))

    // it sticks, as long as the grip is good for that
    pa = to_world(a, c.pa)
    moved := pa - (a.was + linalg.quaternion_mul_vector3(a.turned, c.pa))
    if b != nil do moved -= to_world(b, c.pb) - (b.was + linalg.quaternion_mul_vector3(b.turned, c.pb))
    moved -= c.n * linalg.dot(moved, c.n)
    far := linalg.length(moved)
    if far < 1e-7 do return
    n := -moved / far
    ease := give(a, pa - a.pos, n)
    if b != nil do ease += give(b, pa - b.pos, n)
    if far < GRIP * c.force * ease do put_right(a, b, pa, pa, n, far)
}

@(private)
rub :: proc(w: ^Wreck, c: ^Contact, h: f32) {
    a := &w.bodies[c.a]
    b := &w.bodies[c.b] if c.b >= 0 else nil
    p := to_world(a, c.pa)
    v := against(a, b, p)
    v -= c.n * linalg.dot(v, c.n)
    if s := linalg.length(v); s > 1e-5 {
        n := v / s
        ease := give(a, p - a.pos, n)
        if b != nil do ease += give(b, p - b.pos, n)
        put_speed(a, b, p, -n * min(s, GRIP * c.force / h * ease))
    }
    back := -BOUNCE * c.came if c.came < -1 else 0
    put_speed(a, b, p, c.n * (back - linalg.dot(against(a, b, p), c.n)))

    if -c.came > HARD do for i in ([2]int{c.a, c.b}) {
        if i < 0 || w.bodies[i].inv_mass == 0 do continue
        o := &w.bodies[i]
        o.hit = max(o.hit, -c.came)
        if o.last_hit >= 0 && w.time - o.last_hit < 0.25 do continue
        o.last_hit = w.time
        append(&w.hits, Hit{w.time, i, p, -c.came, 1 / o.inv_mass})
    }
}

// ---------------------------------------------------------------------------
// Wheels and doors come off
// ---------------------------------------------------------------------------

@(private)
parts_off :: proc(w: ^Wreck) {
    for i in 0 ..< len(w.cars) {
        if w.bodies[i].shed || w.bodies[i].hit < LOSES_PARTS do continue
        w.bodies[i].shed = true
        v := w.cars[i].vehicle
        places := make([]Mat4, len(v.model.nodes), context.temp_allocator)
        rail.vehicle_places(v, w.cars[i].rolled, {}, places)
        car := car_matrix(w, i)
        for n, k in v.model.nodes {
            wheel, door := strings.has_prefix(n.name, "wheel_"), strings.has_prefix(n.name, "door_")
            if !wheel && !door do continue
            lo, hi := Vec3(max(f32)), Vec3(min(f32))
            for p in v.model.parts do if p.node == k do for x in p.vertices do lo, hi = linalg.min(lo, x.pos), linalg.max(hi, x.pos)
            if lo.x > hi.x do continue
            middle := (lo + hi) / 2
            m := car * places[k]
            b := body_make(.Part, i, (m * [4]f32{middle.x, middle.y, middle.z, 1}).xyz, linalg.quaternion_from_matrix4_f32(m), lo - middle, hi - middle, 1.2 if wheel else 0.3)
            b.node, b.middle, b.inside = k, middle, true
            // thrown off, away from the car's middle
            car := &w.bodies[i]
            away := linalg.normalize0(b.pos - car.pos)
            b.vel = speed_at(car, b.pos) + away * car.hit * 0.35 + Vec3{0, car.hit * 0.2, 0}
            b.spin = car.spin + linalg.cross(away, Vec3{0, 1, 0}) * 3
            append(&w.bodies, b)
        }
    }
}

// Where the nodes of car i are now, for drawing: the car's own, and those that
// came off where they lie. out: one a node of its model.
car_places :: proc(w: ^Wreck, i: int, out: []Mat4) {
    v := w.cars[i].vehicle
    rail.vehicle_places(v, w.cars[i].rolled, {}, out)
    car := car_matrix(w, i)
    for &m in out[:len(v.model.nodes)] do m = car * m
    for &b in w.bodies[len(w.cars):] do if b.kind == .Part && b.of == i do out[b.node] = body_matrix(&b) * linalg.matrix4_translate_f32(-b.middle)
}
