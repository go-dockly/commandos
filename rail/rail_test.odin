package rail

// On vehicles made here, so the tests need no model files.

import "core:math"
import "core:math/linalg"
import "core:strings"
import "core:testing"

import "../../owgpu/glb"

@(private = "file")
near :: proc(a, b: $T, by := f32(1e-3)) -> bool {
    when T == f32 do return abs(a - b) <= by
    else do return linalg.length(a - b) <= by
}

@(private = "file")
at :: proc(m: Mat4, p: [3]f32 = 0) -> [3]f32 {return (m * [4]f32{p.x, p.y, p.z, 1}).xyz}

// 8 m over buffers, axles 4 m apart, wheels of 0.5 m, a chain of 0.36 + 0.40 m
// at each end; driven: the axles are drivers, and a rod goes round with them.
@(private = "file")
vehicle :: proc(mass := f32(10), driven := false, doors := false, clip := "doors") -> Vehicle {
    nodes := make([dynamic]glb.Node)
    add :: proc(nodes: ^[dynamic]glb.Node, name: string, p: [3]f32, parent := -1) -> int {
        append(nodes, glb.Node{strings.clone(name), parent, {p, 1, 1}})
        return len(nodes) - 1
    }
    add(&nodes, "body", 0)
    add(&nodes, "driver_1" if driven else "wheel_1", {0, 0.5, 2})
    add(&nodes, "driver_2" if driven else "wheel_2", {0, 0.5, -2})
    add(&nodes, "buffer_front", {0, 1, 4})
    add(&nodes, "buffer_rear", {0, 1, -4})
    for z, k in ([2]f32{1, -1}) {
        end := "front" if k == 0 else "rear"
        name :: proc(what, end: string) -> string {return strings.concatenate({what, "_", end}, context.temp_allocator)}
        add(&nodes, name("hook", end), {0, 1.1, z * 3.67})
        s := add(&nodes, name("shackle", end), {0, 1.1, z * 3.62})
        l := add(&nodes, name("link", end), {0, -0.36, 0}, s)
        add(&nodes, name("link_end", end), {0, -0.40, 0}, l)
    }
    m := glb.Model{lo = {-1.4, 0, -4}, hi = {1.4, 2.5, 4}}
    if driven { // a rod's pin 0.3 m from the axle, a quarter turn a key
        rod := add(&nodes, "side_rod_l", {1, 0.8, 2})
        track := glb.Track{node = rod, channel = .Translation, times = make([]f32, 5), values = make([][4]f32, 5)}
        for k in 0 ..< 5 {
            s, c := math.sincos(f32(k) * math.TAU / 4)
            track.times[k], track.values[k] = f32(k) / 4, {1, 0.5 + 0.3 * c, 2 + 0.3 * s, 0}
        }
        tracks := make([]glb.Track, 1)
        tracks[0] = track
        m.clips = make([]glb.Clip, 1)
        m.clips[0] = {strings.clone("drive"), 1, tracks}
    }
    if doors { // one, sliding 1.2 m to the front
        door := glb.Track{node = add(&nodes, "door_1", {1, 1.5, 0}), channel = .Translation, times = make([]f32, 2), values = make([][4]f32, 2)}
        door.times[1] = 2
        door.values[0], door.values[1] = {1, 1.5, 0, 0}, {1, 1.5, 1.2, 0}
        tracks := make([]glb.Track, 1)
        tracks[0] = door
        m.clips = make([]glb.Clip, 1)
        m.clips[0] = {strings.clone(clip), 2, tracks}
    }
    m.nodes = nodes[:]
    v, err := vehicle_make(m, mass)
    assert(err == "", err)
    return v
}

@(private = "file")
straight :: proc() -> Track {return track_make({{0, 10, 0}, {200, 10, 0}})}

@(private = "file")
circle :: proc(radius: f32) -> Track {
    points: [24][3]f32
    for &p, i in points {
        s, c := math.sincos(f32(i) * math.TAU / 24)
        p = {radius * c, radius * s, 0}
    }
    return track_make(points[:], closed = true)
}

@(test)
a_track_is_measured_in_metres :: proc(t: ^testing.T) {
    line := straight()
    defer track_destroy(&line)
    testing.expect(t, near(line.length, 200))
    testing.expect(t, near(track_at(&line, 50), [3]f32{50, 10, 0}))
    testing.expect(t, near(track_at(&line, -5), [3]f32{-5, 10, 0}), "straight on before the start")

    ring := circle(100)
    defer track_destroy(&ring)
    testing.expect(t, near(ring.length, math.TAU * 100, 0.5))
    testing.expect(t, near(track_at(&ring, 12), track_at(&ring, 12 + ring.length), 0.01))
    for s := f32(0); s < ring.length; s += 7 do testing.expect(t, near(linalg.length(track_at(&ring, s)), 100, 0.1))
}

@(test)
a_model_without_axles_or_buffers_is_no_vehicle :: proc(t: ^testing.T) {
    nodes := []glb.Node{{"body", -1, {0, 1, 1}}, {"wheel_1", -1, {{0, 0.5, 1}, 1, 1}}}
    _, err := vehicle_make({nodes = nodes})
    testing.expect(t, strings.contains(err, "axles"), err)
}

// Where a wheel touches the rail it stands still: rolling, not sliding.
@(test)
wheels_roll :: proc(t: ^testing.T) {
    line := straight()
    defer track_destroy(&line)
    v := vehicle()
    defer vehicle_destroy(&v)
    for turned in ([]bool{false, true}) {
        train := train_make(&line, 100, {{vehicle = &v, turned = turned}})
        defer train_destroy(&train)
        out: [32]Mat4
        car_places(&train, 0, out[:])
        w := v.wheels[0].node
        foot := (linalg.inverse(out[w]) * [4]f32{at(out[w]).x, 0, at(out[w]).z, 1}).xyz // the rim's lowest point, in the wheel
        before := at(out[w], foot)
        train.speed = 1
        train_update(&train, 0.01)
        car_places(&train, 0, out[:])
        testing.expect(t, near(at(out[w], foot), before, 2e-4), "the rim slid")
        testing.expect(t, train.front > 100)
    }
}

// The rods' clip and the drivers' turning meet at every phase, both ways.
@(test)
rods_keep_with_the_drivers :: proc(t: ^testing.T) {
    v := vehicle(driven = true)
    defer vehicle_destroy(&v)
    out: [32]Mat4
    for k in -4 ..= 9 {
        rolled := f32(k) / 4 * math.TAU * v.driver
        vehicle_places(&v, rolled, {}, out[:len(v.model.nodes)])
        pin := at(out[v.wheels[0].node], {1, 0.3, 0})
        testing.expectf(t, near(at(out[glb.find(v.model, "side_rod_l")]), pin, 2e-3), "quarter %d", k)
    }
}

@(test)
a_train_stands_buffer_to_buffer_on_a_curve :: proc(t: ^testing.T) {
    ring := circle(120)
    defer track_destroy(&ring)
    v := vehicle()
    defer vehicle_destroy(&v)
    train := train_make(&ring, 3, {{vehicle = &v}, {vehicle = &v, turned = true}, {vehicle = &v}}) // across the closing
    defer train_destroy(&train)
    for i in 0 ..< 3 {
        m := car_place(&train, i)
        for z in v.axles do testing.expect(t, near(linalg.length(at(m, {0, 0, z}).xz), 120, 0.15), "an axle left the track")
        if i == 0 do continue
        before := train.cars[i - 1]
        a := at(car_place(&train, i - 1), {0, 0, v.buffers[car_end(before, .Rear)]})
        b := at(m, {0, 0, v.buffers[car_end(train.cars[i], .Front)]})
        testing.expectf(t, near(a, b, 0.1), "%v from %v", a, b)
    }
}

// The one ahead's chain ends on the next one's hook; the next one's own hangs.
@(test)
the_chain_reaches_the_hook :: proc(t: ^testing.T) {
    ring := circle(120)
    defer track_destroy(&ring)
    v := vehicle()
    defer vehicle_destroy(&v)
    for turned in ([]bool{false, true}) {
        train := train_make(&ring, 50, {{vehicle = &v}, {vehicle = &v, turned = turned}})
        defer train_destroy(&train)
        a, b: [32]Mat4
        car_places(&train, 0, a[:])
        car_places(&train, 1, b[:])
        end := car_end(train.cars[1], .Front)
        c := v.coupling[.Rear]
        hook := at(car_place(&train, 1), v.coupling[end].hook)
        tip := at(a[c.link], c.second)
        testing.expectf(t, near(tip, hook, 0.02), "%v from %v", tip, hook)
        testing.expect(t, near(at(a[c.shackle], c.first), at(a[c.link]), 1e-3), "the halves came apart")
        own := v.coupling[end]
        testing.expect(t, at(b[own.link], own.second).y < 0.4, "the other chain should hang")
    }
}

@(test)
uncoupled_wagons_roll_out_and_couple_again :: proc(t: ^testing.T) {
    line := straight()
    defer track_destroy(&line)
    engine, wagon := vehicle(90, driven = true), vehicle(10)
    defer vehicle_destroy(&engine)
    defer vehicle_destroy(&wagon)
    train := train_make(&line, 60, {{vehicle = &engine}, {vehicle = &wagon}, {vehicle = &wagon}})
    defer train_destroy(&train)
    train.speed, train.target = 3, 3

    _, no := train_uncouple(&train, 2)
    testing.expect(t, !no, "nothing hangs behind the last")
    cut, ok := train_uncouple(&train, 0)
    testing.expect(t, ok && len(train.cars) == 1 && len(cut.cars) == 2)
    testing.expect(t, near(train_gap(&train, &cut), 0) && cut.speed == 3)

    for _ in 0 ..< 60 * 30 {
        train_update(&train, 1.0 / 60)
        train_update(&cut, 1.0 / 60)
    }
    testing.expect(t, cut.speed == 0 && train_gap(&train, &cut) > 40)

    train.target = -2 // back onto them
    for _ in 0 ..< 60 * 60 {
        train_update(&train, 1.0 / 60)
        if train_gap(&train, &cut) <= 0 do break
    }
    testing.expect(t, train_couple(&train, &cut))
    testing.expect(t, len(train.cars) == 3 && len(cut.cars) == 0)
    testing.expect(t, near(train.speed, -2 * 90.0 / 110)) // the wagons' weight taken along
}

@(test)
an_open_track_ends_at_the_buffer_stops :: proc(t: ^testing.T) {
    line := straight()
    defer track_destroy(&line)
    v := vehicle(driven = true)
    defer vehicle_destroy(&v)
    train := train_make(&line, 190, {{vehicle = &v}})
    defer train_destroy(&train)
    train.target = 10
    for _ in 0 ..< 600 do train_update(&train, 1.0 / 60)
    testing.expect(t, near(train.front, 200) && train.speed == 0)
    rolled := train.cars[0].rolled
    train_update(&train, 1)
    testing.expect(t, train.cars[0].rolled == rolled, "the wheels turned at the stops")
}

@(test)
a_footprint_is_the_car_on_the_map :: proc(t: ^testing.T) {
    line := straight()
    defer track_destroy(&line)
    v := vehicle()
    defer vehicle_destroy(&v)
    train := train_make(&line, 50, {{vehicle = &v}}) // from 42 to 50 along x, at y = 10
    defer train_destroy(&train)
    f := car_footprint(&train, 0)
    testing.expect(t, near(f.centre, [2]f32{46, 10}))
    testing.expect(t, footprint_holds(f, {42.1, 11.3}) && !footprint_holds(f, {41.9, 10}) && !footprint_holds(f, {46, 11.5}))
    testing.expect(t, footprint_holds(f, {46, 11.7}, margin = 0.4))

    slope := track_make({{0, 0, 0}, {100, 100, 0}}) // and across it, when neither x nor y is
    defer track_destroy(&slope)
    skew := train_make(&slope, 50, {{vehicle = &v}})
    defer train_destroy(&skew)
    g := car_footprint(&skew, 0)
    testing.expect(t, footprint_holds(g, g.centre + {0.9, -0.9}) && !footprint_holds(g, g.centre + {1.1, -1.1}))
    testing.expect(t, footprint_holds(g, g.centre + {2.7, 2.7}))
}

// Two trains with the ring's closing between them are as far apart as they look.
@(test)
a_gap_goes_the_short_way_round :: proc(t: ^testing.T) {
    ring := circle(120)
    defer track_destroy(&ring)
    v := vehicle()
    defer vehicle_destroy(&v)
    ahead := train_make(&ring, 3, {{vehicle = &v}})
    defer train_destroy(&ahead)
    behind := train_make(&ring, ring.length - 10, {{vehicle = &v}})
    defer train_destroy(&behind)
    testing.expect(t, near(train_gap(&ahead, &behind), 5, 0.01))
    testing.expect(t, train_couple(&ahead, &behind) && len(ahead.cars) == 2)
}

// Runs until it has halted so many times or the seconds are over; where.
@(private = "file")
halts :: proc(r: ^Run, seconds: f32, dt := f32(1.0 / 60)) -> [dynamic]f32 {
    out := make([dynamic]f32, context.temp_allocator)
    for _ in 0 ..< int(seconds / dt) {
        was := r.waiting
        run_update(r, dt)
        if r.waiting && !was do append(&out, r.train.front)
    }
    return out
}

@(test)
a_train_halts_at_its_stops_and_goes_on :: proc(t: ^testing.T) {
    line := straight()
    defer track_destroy(&line)
    v := vehicle(driven = true)
    defer vehicle_destroy(&v)
    for dt in ([]f32{1.0 / 60, 0.1, 0.7}) { // and when frames are long
        // the first lies behind it, the last keeps it
        r := run_make(train_make(&line, 20, {{vehicle = &v}}), 8, {{at = 10, wait = 1}, {at = 80, wait = 3}, {at = 150, wait = -1}})
        defer run_destroy(&r)
        for r.train.front < 30 {
            run_update(&r, dt)
            if r.waiting do break
        }
        testing.expect(t, !r.waiting, "it halted for the stop behind it")
        for dt < 0.05 && !r.waiting { // brakes, and no harder than they do
            was := r.train.speed
            run_update(&r, dt)
            testing.expectf(t, r.train.speed > was - 1.1 * BRAKE * dt || was < 0.3, "from %v to %v at once", was, r.train.speed)
        }
        if r.waiting do testing.expect(t, near(r.train.front, 80, 0.03))
        else do for !r.waiting do run_update(&r, dt)
        at := make([dynamic]f32, context.temp_allocator)
        append(&at, r.train.front)
        for a in halts(&r, 120, dt) do append(&at, a)
        testing.expect_value(t, len(at), 2)
        if len(at) == 2 do testing.expectf(t, near(at[0], 80, 0.03) && near(at[1], 150, 0.03), "%v", at)
        testing.expect(t, r.train.speed == 0 && r.waiting, "it should have stayed")
    }
}

@(test)
a_stop_on_a_ring_comes_round_again :: proc(t: ^testing.T) {
    ring := circle(20)
    defer track_destroy(&ring)
    v := vehicle(driven = true)
    defer vehicle_destroy(&v)
    r := run_make(train_make(&ring, 100, {{vehicle = &v}}), 6, {{at = 30, wait = 2}}) // the closing comes before it
    defer run_destroy(&r)
    at := halts(&r, 100)
    testing.expectf(t, len(at) >= 3, "%v", at)
    for a in at do testing.expectf(t, near(a, 30, 0.03), "%v", at)
    testing.expect(t, near(r.train.cars[0].rolled, 0, 0.1) == false && r.train.cars[0].rolled > 2 * ring.length)
}

@(test)
the_nearest_place_of_a_track :: proc(t: ^testing.T) {
    ring := circle(100)
    defer track_destroy(&ring)
    for s := f32(3); s < ring.length; s += 41 {
        p := track_at(&ring, s).xy
        at, off := track_nearest(&ring, p * 1.04) // 4 m outside
        testing.expectf(t, near(at, s, 0.1) && near(off, 4, 0.1), "%v from %v, %v off", at, s, off)
    }
}

// Level up to the foot of a rise and from its top on.
@(test)
rails_rise_without_dipping :: proc(t: ^testing.T) {
    line := track_make({{0, 0, 1}, {40, 0, 1}, {60, 20, 3}, {60, 80, 3}})
    defer track_destroy(&line)
    last := f32(1)
    for s := f32(0); s <= line.length; s += 0.5 {
        z := track_at(&line, s).z
        testing.expectf(t, z >= last - 1e-4 && z <= 3 + 1e-4, "%v after %v, at %v m", z, last, s)
        last = z
    }
    testing.expect(t, near(track_at(&line, 39).z, 1) && near(last, 3, 0.01))
}

// One halt a lap, on the spot, however many steps a lap takes.
@(test)
long_laps_do_not_wear_a_stop_away :: proc(t: ^testing.T) {
    ring := circle(160)
    defer track_destroy(&ring)
    v := vehicle(driven = true)
    defer vehicle_destroy(&v)
    for dt in ([]f32{1.0 / 30, 1.0 / 60, 1.0 / 144}) do for speed in ([]f32{7, 9, 13}) {
        r := run_make(train_make(&ring, 40, {{vehicle = &v}}), speed, {{at = 138, wait = 5}})
        defer run_destroy(&r)
        at := halts(&r, 1000, dt)
        laps := (1000 + 40 - 138 / speed) / (ring.length / speed + 5 + 13) // a halt costs it so much more
        testing.expectf(t, abs(f32(len(at)) - laps) < 1.5, "%v s a frame, %v m/s: %d halts in %v laps", dt, speed, len(at), laps)
        for a in at do testing.expectf(t, near(a, 138, 0.03), "%v s a frame, %v m/s: %v", dt, speed, at)
    }
}

@(test)
a_footprint_hides_what_is_behind_it :: proc(t: ^testing.T) {
    slope := track_make({{0, 0, 0}, {100, 100, 0}})
    defer track_destroy(&slope)
    v := vehicle() // 8 x 2.8 m, 2.5 m high
    defer vehicle_destroy(&v)
    train := train_make(&slope, 50, {{vehicle = &v}})
    defer train_destroy(&train)
    f := car_footprint(&train, 0)
    c, across := f.centre, [2]f32{f.along.y, -f.along.x}
    at :: proc(p: [2]f32, h: f32) -> [3]f32 {return {p.x, p.y, h}}
    testing.expect(t, near(footprint_off(f, c + across * 3), 1.6) && near(footprint_off(f, c + f.along * 3.9), -0.1))
    testing.expect(t, near(footprint_off(f, c + across * 1.7 + f.along * 4.4), 0.5), "from a corner")
    testing.expect(t, footprint_cuts(f, at(c + across * 5, 1.7), at(c - across * 5, 1)), "through it")
    testing.expect(t, !footprint_cuts(f, at(c + across * 5, 1.7), at(c + across * 2, 1)), "this side of it")
    testing.expect(t, !footprint_cuts(f, at(c + across * 5 + f.along * 5, 1.7), at(c - across * 5 + f.along * 5, 1)), "past its end")
    testing.expect(t, !footprint_cuts(f, at(c + across * 5, 6), at(c - across * 9, 1)), "over it, from a tower")
    testing.expect(t, footprint_cuts(f, at(c + across * 5, 6), at(c - across * 2.5, 1)), "but not right behind it")
}

// Doors slide open while it stands, stay so, and are shut when it goes; also
// where it hardly has the time, and with every length of frame.
@(test)
doors_open_at_a_stop :: proc(t: ^testing.T) {
    line := track_make({{0, 0, 0}, {300, 0, 0}})
    defer track_destroy(&line)
    engine, wagon := vehicle(driven = true), vehicle(doors = true)
    defer vehicle_destroy(&engine)
    defer vehicle_destroy(&wagon)
    testing.expect(t, engine.doors == -1 && wagon.doors == 0)
    testing.expect(t, len(engine.doorways) == 0 && len(wagon.doorways) == 1 && near(wagon.doorways[0], {1, 1.5, 0}))
    painted := vehicle(doors = true, clip = "something") // they do not open
    defer vehicle_destroy(&painted)
    testing.expect(t, painted.doors == -1 && len(painted.doorways) == 0)
    door := glb.find(wagon.model, "door_1")
    out: [32]Mat4
    for dt in ([]f32{1.0 / 60, 0.1, 0.7}) {
        r := run_make(train_make(&line, 20, {{vehicle = &engine}, {vehicle = &wagon}}), 6, {{at = 60, wait = 12}, {at = 120, wait = 2}, {at = 200, wait = -1}})
        defer run_destroy(&r)
        most: [3]f32
        for _ in 0 ..< int(120 / dt) {
            run_update(&r, dt)
            if r.train.speed > 0 do testing.expect(t, r.train.doors == 0, "it runs with its doors open")
            if r.waiting do most[r.next] = max(most[r.next], r.train.doors)
        }
        testing.expectf(t, most[0] == 1 && most[1] > 0.1 && most[1] < 0.5 && most[2] == 1, "%v", most)
        testing.expect(t, r.waiting && r.train.doors == 1, "it stays, and they stay open")
        // 1.2 m along the wagon, which stands turned nowhere
        car_places(&r.train, 1, out[:])
        open := at(out[door])
        r.train.doors = 0
        car_places(&r.train, 1, out[:])
        testing.expect(t, near(open - at(out[door]), {1.2, 0, 0}, 1e-3))
        car_places(&r.train, 0, out[:]) // one without any
        r.train.doors = 1
        rest, _ := train_uncouple(&r.train, 0)
        defer train_destroy(&rest)
        testing.expect(t, rest.doors == 1, "uncoupled, and they slammed")
    }
}
