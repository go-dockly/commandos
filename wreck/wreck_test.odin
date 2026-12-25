package wreck

// odin test wreck, from the repository's folder: on testmap's vehicle, 8 m over
// buffers, and one made of it that drives.

import "core:math"
import "core:math/linalg"
import "core:strings"
import "core:testing"

import "../rail"

import "../../owgpu/glb"

@(private = "file")
FRAME :: f32(1.0 / 60)

// A valley from x = 100 to 180, `deep` below the rails.
@(private = "file")
Valley :: struct {
    deep: f32,
}

@(private = "file")
valley :: proc(data: rawptr, at: [2]f32) -> f32 {
    v := cast(^Valley)data
    return -0.6 if at.x < 100 || at.x > 180 else -v.deep
}

@(private = "file")
Yard :: struct {
    car:   rail.Vehicle,
    track: rail.Track,
    land:  Valley,
    train: rail.Train,
    w:     Wreck,
}

// `cars` cars, the first one's front at `front`; the bridge has 4 spans of 20 m.
@(private = "file")
lay :: proc(t: ^testing.T, y: ^Yard, cars: int, front, speed: f32, deep := f32(20), points: [][3]f32 = nil, mass := f32(20)) {
    err: string
    y.car, err = rail.vehicle_load("testmap/vehicle.gltf", mass)
    testing.expect_value(t, err, "")
    line := points
    if line == nil do line = {{0, 0, 0}, {100, 0, 0}, {180, 0, 0}, {400, 0, 0}}
    y.track = rail.track_make(line)
    y.land = {deep}
    y.train = rail.train_make(&y.track, front, {})
    for k in 0 ..< cars do append(&y.train.cars, rail.Car{vehicle = &y.car, turned = k % 2 == 1})
    y.train.speed, y.train.target = speed, speed
    y.w = make_wreck(&y.train, {valley, &y.land})
    bridge_add(&y.w, {from = 100, to = 180, spans = 4, width = 3.6, depth = 2, pier = {2, 4}})
}

@(private = "file")
clear_up :: proc(y: ^Yard) {
    destroy(&y.w)
    rail.train_destroy(&y.train)
    rail.track_destroy(&y.track)
    rail.vehicle_destroy(&y.car)
}

@(private = "file")
run :: proc(w: ^Wreck, seconds: f32, dt := FRAME) {
    for _ in 0 ..< int(math.round(seconds / dt)) do update(w, dt)
}

// With nothing blown up it is the train it was: on its rails, over the whole
// bridge and round a bend, no faster or slower until the brakes go on.
@(test)
whole_it_just_runs :: proc(t: ^testing.T) {
    bend := [][3]f32{{0, 0, 0}, {60, 0, 0}, {100, 6, 0}, {140, 20, 1}, {175, 45, 2}, {200, 80, 2}, {210, 130, 2}, {210, 200, 2}}
    for points in ([][][3]f32{nil, bend}) {
        y: Yard
        lay(t, &y, 4, 90, 10, points = points)
        defer clear_up(&y)
        run(&y.w, NOTICES - 0.02)
        for i in 0 ..< 4 do testing.expectf(t, abs(linalg.length(y.w.bodies[i].vel) - 10) < 0.15, "car %d at %v m/s", i, linalg.length(y.w.bodies[i].vel))
        rail.train_update(&y.train, y.w.time)
        for i in 0 ..< 4 {
            here, there := car_matrix(&y.w, i)[3].xyz, rail.car_place(&y.train, i)[3].xyz
            testing.expectf(t, linalg.length(here - there) < 0.15, "car %d is at %v, not %v", i, here, there)
        }
        run(&y.w, 20)
        for a in y.w.axles do testing.expect(t, a.on, "off its rails")
        for l in y.w.links do testing.expect(t, !l.parted)
        testing.expect(t, y.w.over && len(y.w.hits) == 0)
        if points != nil do continue // uphill it takes less
        // 10 m/s, a second's fright, and rail.BRAKE
        ran := y.w.axles[0].along - (90 - 4 + (y.w.axles[0].at.z + y.w.middles[0].z))
        testing.expectf(t, abs(ran - (10 * NOTICES + 50 / rail.BRAKE)) < 1.5, "stopped after %v m", ran)
    }
}

// The two spans at the pier come down, the others do not stir; and they fall as
// things fall.
@(test)
a_pier_cut :: proc(t: ^testing.T) {
    y: Yard
    lay(t, &y, 1, 30, 0)
    defer clear_up(&y)
    before := make([]Vec3, len(y.w.bodies), context.temp_allocator)
    for b, i in y.w.bodies do before[i] = b.pos
    at, ok := charge_at(&y.w, 2)
    testing.expect(t, ok && abs(at.x - 140) < 0.01 && at.y < -15)
    blow(&y.w, 2)
    fastest := f32(0)
    for !y.w.over {
        update(&y.w, FRAME)
        for b in y.w.bodies do fastest = max(fastest, linalg.length(b.vel))
        testing.expect(t, y.w.time < LONGEST + 1)
    }
    for &b, i in y.w.bodies {
        cut := b.kind == .Span && (b.of == 1 || b.of == 2) || b.kind == .Pier && b.of == 2
        if !cut {
            testing.expectf(t, linalg.length(b.pos - before[i]) < 0.01, "%v %d moved", b.kind, b.of)
            continue
        }
        if b.gone do continue
        testing.expectf(t, b.pos.y < before[i].y - 1 && b.pos.y > -20, "%v %d is at %v", b.kind, b.of, b.pos)
        // one block shorter it would be 4.5 m lower, standing
        if b.kind == .Pier && before[i].y > -5 do testing.expectf(t, b.pos.y < before[i].y - 7, "the pier still stands: %v", b.pos)
    }
    // from 20 m, and a little for the kick
    testing.expectf(t, fastest > 10 && fastest < math.sqrt(2 * GRAVITY * 20) + 5, "%v m/s", fastest)
}

// Lifted, or pushed aside, a car has lost its rails and is not drawn back; and
// a chain that parts puts the brakes on before the driver does.
@(test)
off_the_rails :: proc(t: ^testing.T) {
    for push in ([]Vec3{{0, 0.5, 0}, {0, 0, 0.3}}) {
        y: Yard
        lay(t, &y, 2, 60, 5)
        defer clear_up(&y)
        run(&y.w, 0.2)
        testing.expect(t, !y.w.brakes)
        y.w.bodies[0].pos += push
        y.w.links[0].pull = 2 * COUPLING / (1 - STEP / 0.03)
        update(&y.w, STEP * 1.5)
        testing.expect(t, y.w.links[0].parted && y.w.brakes)
        for a in y.w.axles do testing.expect(t, a.on == (a.body == 1))
        run(&y.w, 1)
        testing.expectf(t, abs(y.w.bodies[0].pos.z - push.z) < 0.1, "drawn back to %v", y.w.bodies[0].pos)
        testing.expect(t, y.w.bodies[0].pos.y < y.w.middles[0].y - 0.2, "it lies on the ballast")
    }
}

// What never comes to rest is let go in the end.
@(test)
not_for_ever :: proc(t: ^testing.T) {
    land := Valley{1e6}
    w := Wreck{ground = {valley, &land}}
    defer destroy(&w)
    append(&w.bodies, body_make(.Part, 0, {140, 0, 0}, 1, -1, 1, 2))
    run(&w, LONGEST - 1)
    testing.expect(t, !w.over)
    run(&w, 4)
    testing.expect(t, w.over && w.bodies[0].vel == 0)
}

// Freely it falls by the book.
@(test)
falling :: proc(t: ^testing.T) {
    land := Valley{40}
    w := Wreck{ground = {valley, &land}}
    defer destroy(&w)
    append(&w.bodies, body_make(.Part, 0, {140, 0, 0}, 1, {-1, -1, -1}, {1, 1, 1}, 2))
    run(&w, 2)
    testing.expectf(t, abs(w.bodies[0].pos.y + GRAVITY * 2) < 0.1, "after 2 s at %v", w.bodies[0].pos.y)
    run(&w, 10)
    testing.expectf(t, abs(w.bodies[0].pos.y + 39) < 0.05 && w.over, "it lies at %v", w.bodies[0].pos.y)
    testing.expect(t, len(w.hits) >= 1 && abs(w.hits[0].speed - math.sqrt(2 * GRAVITY * 39)) < 0.5 && w.hits[0].mass == 2)
}

// Over the edge: who was on the spans falls, who came behind brakes. No one is
// thrown up, nothing sinks in, and it comes to rest.
@(test)
the_train_goes_down :: proc(t: ^testing.T) {
    y: Yard
    lay(t, &y, 5, 127, 3)
    defer clear_up(&y)
    blow(&y.w, 2)
    for !y.w.over {
        update(&y.w, FRAME)
        for b in y.w.bodies do if b.kind == .Car {
            testing.expectf(t, b.pos.y < 4, "thrown up to %v", b.pos.y)
            testing.expect(t, linalg.length(b.vel) < 26)
        }
    }
    testing.expect(t, y.w.bodies[0].pos.y < -10)
    testing.expectf(t, y.w.bodies[4].pos.y > 0, "the last one too: %v", y.w.bodies[4].pos)
    parted := false
    for l in y.w.links do parted |= l.parted
    testing.expect(t, parted)
    for &b in y.w.bodies do if b.inv_mass > 0 && !b.gone do for p in b.points {
        q := to_world(&b, p)
        testing.expectf(t, q.y > valley(&y.land, q.xz) - 0.3, "%v is in the ground at %v", b.kind, q)
    }
}

// The same blast is the same wreck to the last bit, whatever the frames.
@(test)
always_the_same :: proc(t: ^testing.T) {
    ends: [3][5]Vec3
    for dt, k in ([]f32{FRAME, 0.1, 1.0 / 144}) {
        y: Yard
        lay(t, &y, 5, 142, 9)
        defer clear_up(&y)
        blow(&y.w, 2)
        for !y.w.over do update(&y.w, dt)
        for &p, i in ends[k] do p = y.w.bodies[i].pos
    }
    testing.expectf(t, ends[0] == ends[1] && ends[0] == ends[2], "%v", ends)
}

// A chain holds a wagon that hangs from it, and parts under too many.
@(test)
what_a_coupling_holds :: proc(t: ^testing.T) {
    for mass in ([]f32{20, 90}) {
        car, err := rail.vehicle_load("testmap/vehicle.gltf", mass)
        testing.expect_value(t, err, "")
        defer rail.vehicle_destroy(&car)
        track := rail.track_make({{0, 0, 0}, {100, 0, 0}})
        defer rail.track_destroy(&track)
        train := rail.train_make(&track, 50, {{vehicle = &car}, {vehicle = &car}})
        defer rail.train_destroy(&train)
        land := Valley{200}
        w := make_wreck(&train, {valley, &land})
        defer destroy(&w)
        for &a in w.axles do a.on = false
        // the first is nailed up, the second hangs down from it
        w.bodies[0].pos += {90, 100, 0}
        weigh(&w.bodies[0], 0)
        w.bodies[0].gone = true // its end is not to be in the way
        w.bodies[1].rot = linalg.quaternion_angle_axis_f32(math.PI / 2, {0, 0, 1}) * w.bodies[1].rot
        w.bodies[1].pos += to_world(&w.bodies[0], w.links[0].at) - to_world(&w.bodies[1], w.links[0].to)
        run(&w, 3)
        weight := mass * GRAVITY
        if mass == 20 do testing.expectf(t, !w.links[0].parted && abs(w.links[0].pull - weight) < 0.15 * weight, "it pulls %v kN, not %v", w.links[0].pull, weight)
        else do testing.expect(t, w.links[0].parted, "88 kN too many")
    }
}

// Whoever has gone by is out of it, and one that stands well before it too.
@(test)
in_time_and_too_late :: proc(t: ^testing.T) {
    for front in ([]f32{250, 95}) {
        y: Yard
        lay(t, &y, 3, front, 6 if front > 180 else 3)
        defer clear_up(&y)
        blow(&y.w, 2)
        for !y.w.over do update(&y.w, FRAME)
        for i in 0 ..< 3 do testing.expectf(t, abs(y.w.bodies[i].pos.y - y.w.middles[i].y) < 0.3 && y.w.bodies[i].hit == 0, "car %d, from %v: %v", i, front, y.w.bodies[i].pos)
    }
}

// Hard enough a blow, and its wheels come off: each a body, drawn where it is.
@(test)
wheels_come_off :: proc(t: ^testing.T) {
    y: Yard
    lay(t, &y, 1, 142, 0)
    defer clear_up(&y)
    // its axles have no meshes, and are drivers, which stay in their frame
    m := &y.car.model
    parts := make([]glb.Part, len(m.parts) + 2)
    copy(parts, m.parts)
    for &p, k in parts[len(m.parts):] {
        p.node = glb.find(m^, "driver_1" if k == 0 else "driver_2")
        delete(m.nodes[p.node].name)
        m.nodes[p.node].name = strings.clone("wheel_1" if k == 0 else "wheel_2")
        p.vertices = make([]glb.Vertex, 2)
        p.vertices[0].pos, p.vertices[1].pos = {-0.8, -0.5, -0.5}, {0.8, 0.5, 0.5}
    }
    delete(m.parts)
    m.parts = parts
    blow(&y.w, 2)
    for !y.w.over do update(&y.w, FRAME)
    places := make([]Mat4, len(y.car.model.nodes), context.temp_allocator)
    car_places(&y.w, 0, places)
    wheels := 0
    for &b in y.w.bodies do if b.kind == .Part {
        wheels += 1
        m := places[b.node]
        testing.expect(t, linalg.length((m * [4]f32{b.middle.x, b.middle.y, b.middle.z, 1}).xyz - b.pos) < 0.01)
        testing.expect(t, b.pos.y > -21 && !b.inside)
    }
    testing.expectf(t, wheels == len(y.car.wheels) && y.w.bodies[0].shed, "%d of %d wheels, after a blow of %v m/s", wheels, len(y.car.wheels), y.w.bodies[0].hit)
}
