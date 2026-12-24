package game

// Trains among people. A vehicle is 8 m long, 2.8 m wide and 2.5 m high; the
// track runs along y = 50 of a flat 100 x 100 m map, so a car's sides are at
// 48.6 and 51.4.

import "core:testing"

import "../actors"
import "../geom"
import "../mission"
import "../nav"
import "../rail"

yard :: proc(t: ^testing.T, spawn: geom.Point, guards: []mission.Guard_Def, front, speed: f32, cars := 3, stops: []mission.Stop_Def = nil, h := f32(0.27), buildings: [][4]f32 = nil) -> World {
    vehicles := make([]mission.Vehicle_Def, 1, context.temp_allocator)
    vehicles[0] = {id = "v", model = VEHICLE}
    points := make([]mission.Track_Point, 2, context.temp_allocator)
    points[0], points[1] = {x = -200, y = 50, h = h}, {x = 300, y = 50, h = h}
    tracks := make([]mission.Track_Def, 1, context.temp_allocator)
    tracks[0] = {id = "main", points = points}
    list := make([]mission.Car_Def, cars, context.temp_allocator)
    for &c in list do c.vehicle = "v"
    trains := make([]mission.Train_Def, 1, context.temp_allocator)
    trains[0] = {id = "a", track = "main", x = front, y = 50, speed = speed, cars = list, stops = stops}
    lvl := on_flat(mission.Mission{player_spawn = spawn, guards = guards, vehicles = vehicles, tracks = tracks, trains = trains}, ..buildings)
    problem := mission.railway_load(&lvl, ".")
    testing.expect(t, problem == "", problem)
    w := world_init(lvl)
    w.trains[0].train.speed = speed // already on its way
    return w
}

@(private = "file")
run :: proc(w: ^World, input: Input, seconds: f32) {
    for _ in 0 ..< int(seconds * 60 + 0.5) do update(w, input, 1.0 / 60)
}

@(private = "file")
front_x :: proc(w: ^World) -> f32 {return rail.track_at(w.trains[0].train.track, w.trains[0].train.front).x}

@(test)
nobody_walks_through_a_train :: proc(t: ^testing.T) {
    w := yard(t, {50, 60}, nil, 62, 0)
    defer world_destroy(&w)
    run(&w, {move = {0, -1}}, 3)
    testing.expectf(t, abs(w.player.position.y - 51.8) < 0.25, "stopped at its side: %v", w.player.position)
    run(&w, {move = {-1, -1}}, 4) // along it and round its end, at 62 - 24
    testing.expectf(t, w.player.position.x < 38 && w.player.position.y < 45, "round its end: %v", w.player.position)
    testing.expect(t, w.outcome == .PLAYING)
}

// It comes to a stand right by him: he can get away, not into it.
@(test)
whoever_a_train_stops_beside_can_leave :: proc(t: ^testing.T) {
    w := yard(t, {50, 60}, nil, 62, 0)
    defer world_destroy(&w)
    w.player.position = {50, 51.45} // nearer than he could walk up to it
    run(&w, {move = {0, -1}}, 1)
    testing.expectf(t, w.player.position.y > 51.44, "into it: %v", w.player.position)
    run(&w, {move = {1, 0}}, 0.3)
    testing.expectf(t, w.player.position.x > 51, "along it: %v", w.player.position)
    run(&w, {move = {0, 1}}, 0.5)
    testing.expectf(t, w.player.position.y > 53, "away: %v", w.player.position)
}

@(test)
a_train_kills_whom_it_runs_into :: proc(t: ^testing.T) {
    w := yard(t, {50, 50}, nil, 10, 9)
    defer world_destroy(&w)
    run(&w, {}, 4)
    testing.expect(t, w.outcome == .PLAYING, "it is not there yet")
    run(&w, {}, 1)
    testing.expect(t, w.outcome == .FAILED && w.run_over)
    update(&w, {restart = true}, 1.0 / 60)
    testing.expect(t, w.outcome == .PLAYING && !w.run_over)

    // beside it, as near as he can walk up to it, he lives
    beside := yard(t, {50, 51.81}, nil, 10, 9)
    defer world_destroy(&beside)
    for front_x(&beside) < 51 do update(&beside, {}, 1.0 / 60)
    for front_x(&beside) < 73 do update(&beside, {move = {0, -1}}, 1.0 / 60) // and pushes against it as it passes
    testing.expectf(t, beside.player.position.y > 51.79, "into it: %v", beside.player.position)
    testing.expect(t, beside.outcome == .PLAYING, "a passing train is safe to stand by")
}

@(test)
a_train_hides_who_is_behind_it :: proc(t: ^testing.T) {
    w := yard(t, {50, 58}, {{id = "g", patrol = {{50, 42}}}}, 62, 0)
    defer world_destroy(&w)
    sees :: proc(w: ^World, h: f32 = 0) -> bool {
        g := w.guards[0]
        return actors.guard_can_see(g.position, {0, 1}, w.player.position, &w.level, actors.VISION_DEFAULT, observer_h = h)
    }
    testing.expect(t, !sees(&w), "through the train")
    testing.expect(t, sees(&w, 6), "from a tower, over it")
    w.trains[0].train.front += 60
    _ = mission.traffic_update(&w.level, w.trains)
    testing.expect(t, sees(&w), "once it is gone")
}

// On his round he lets it pass, and then goes on.
@(test)
a_calm_guard_waits_for_a_train :: proc(t: ^testing.T) {
    w := yard(t, {5, 5}, {{id = "g", speed = 3, patrol = {{50.5, 40.5}, {50.5, 60.5}}}}, 10, 9)
    defer world_destroy(&w)
    waited := f32(100)
    for front_x(&w) < 74 { // its end is at 50
        update(&w, {}, 1.0 / 60)
        if front_x(&w) > 40 do waited = min(waited, 50 - w.guards[0].position.y)
    }
    testing.expectf(t, waited > 2.7 && waited < 4, "he stood %v m off while it passed", waited)
    across := false
    for _ in 0 ..< 60 * 8 {
        update(&w, {}, 1.0 / 60)
        across |= w.guards[0].position.y > 60
    }
    testing.expect(t, across && !w.guards[0].dead, "he should have gone on")
}

// After a noise he does not look.
@(test)
a_guard_can_be_lured_before_a_train :: proc(t: ^testing.T) {
    w := yard(t, {5, 5}, {{id = "g", speed = 3, patrol = {{50.5, 40.5}}}}, 18, 9)
    defer world_destroy(&w)
    noise := actors.Noise_Event{position = {50.5, 60.5}, radius = 40, intensity = 2}
    actors.guard_hear_noise(&w.guards[0], noise)
    for _ in 0 ..< 60 * 8 do update(&w, {}, 1.0 / 60)
    g := &w.guards[0]
    testing.expectf(t, g.dead, "he lives, at %v", g.position)
    if !g.dead do return
    testing.expect(t, abs(g.position.y - 50) < 1.6)

    // and is no danger any more: neither ears nor eyes nor hands
    at := g.position
    actors.guard_hear_noise(g, noise)
    w.player.position = {at.x, at.y + 0.5}
    run(&w, {}, 2)
    testing.expect(t, g.position == at && !g.player_visible)
    testing.expect(t, w.outcome == .PLAYING)
    update(&w, {restart = true}, 1.0 / 60)
    testing.expect(t, !w.guards[0].dead)
}

// A parked train is walked round, wherever it is parked; also to someone last
// seen right beside it.
@(test)
guards_walk_round_a_parked_train :: proc(t: ^testing.T) {
    w := yard(t, {5, 5}, {{id = "g", speed = 4, patrol = {{50.5, 45.5}, {50.5, 55.5}}}}, 62, 0)
    defer world_destroy(&w)
    across, back := false, false
    for _ in 0 ..< 60 * 60 {
        update(&w, {}, 1.0 / 60)
        p := w.guards[0].position
        across |= p.y > 55
        back |= across && p.y < 46
        for c in w.level.traffic.cars do testing.expect(t, rail.footprint_off(c, {p.x, p.y}) > 0.39)
    }
    testing.expect(t, across && back, "he should have gone round it, and back")

    actors.guard_hear_noise(&w.guards[0], {position = {50.5, 51.9}, radius = 90, intensity = 3})
    near := false
    for _ in 0 ..< 60 * 25 {
        update(&w, {}, 1.0 / 60)
        near |= w.guards[0].search.active && abs(w.guards[0].position.x - 50.5) < 3 && w.guards[0].position.y > 51
    }
    testing.expectf(t, near, "he never looked beside it: %v", w.guards[0].position)
}

// Whoever hunts stops before a train that is passing, with his route in hand.
@(test)
a_hunting_guard_does_not_run_into_its_side :: proc(t: ^testing.T) {
    w := yard(t, {5, 5}, {{id = "g", speed = 3, patrol = {{50.5, 46.5}}}}, 53, 4)
    defer world_destroy(&w)
    actors.guard_hear_noise(&w.guards[0], {position = {50.5, 60.5}, radius = 40, intensity = 2})
    g := &w.guards[0]
    stood := 0
    for front_x(&w) < 72 {
        update(&w, {}, 1.0 / 60)
        if g.position.y > 48 {
            stood += 1
            testing.expect(t, len(g.investigation.path) > 0, "he forgot where to")
        }
    }
    testing.expectf(t, stood > 60 && !g.dead && g.position.y < 48.21, "%v frames, at %v", stood, g.position)
}

@(test)
routes_follow_the_trains :: proc(t: ^testing.T) {
    w := yard(t, {5, 5}, {{id = "g", speed = 4, patrol = {{50.5, 45.5}, {50.5, 55.5}}}}, 62, 0)
    defer world_destroy(&w)
    // one stopped right beside him: he can still get away
    route := nav.find_path(&w.level, {50.5, 51.5}, {50.5, 58.5}, guard = true)
    testing.expect(t, len(route.points) > 0, "stuck beside it")
    nav.path_destroy(&route)

    // it leaves while he is on his way round it: he turns and goes straight
    run(&w, {}, 1)
    testing.expectf(t, abs(w.guards[0].position.x - 50.5) > 1, "on his way round: %v", w.guards[0].position)
    w.trains[0].train.front += 100
    w.trains[0].train.speed = 8
    across := false
    for _ in 0 ..< 60 * 3 {
        update(&w, {}, 1.0 / 60)
        across |= w.guards[0].position.y > 54
    }
    testing.expectf(t, across, "he still goes round nothing: %v", w.guards[0].position)
}

// Where one stood before a restart the ground is open again, and a stop that
// ends opens it too.
@(test)
the_ground_opens_when_a_train_leaves :: proc(t: ^testing.T) {
    w := yard(t, {5, 5}, nil, 20, 8, stops = {{x = 70, y = 50, wait = 3}})
    defer world_destroy(&w)
    closed :: proc(w: ^World, x: int) -> bool {
        c := w.level.traffic.closed
        return len(c) > 0 && c[50 * 100 + x]
    }
    testing.expect(t, closed(&w, 10) && !closed(&w, 60), "at its start")
    for !w.trains[0].waiting do update(&w, {}, 1.0 / 60)
    run(&w, {}, 0.1)
    testing.expect(t, closed(&w, 60) && closed(&w, 72) && !closed(&w, 10), "at its stop, and before its nose")
    update(&w, {restart = true}, 1.0 / 60)
    testing.expect(t, closed(&w, 10) && !closed(&w, 60), "at its start again")
    w.trains[0].train.speed = 8
    for !w.trains[0].waiting do update(&w, {}, 1.0 / 60)
    run(&w, {}, 5)
    testing.expect(t, !closed(&w, 60) && !closed(&w, 10), "gone")
}

// Under a bridge nobody minds the train on it, nor on a bridge the one below.
@(test)
a_train_overhead_is_in_nobodys_way :: proc(t: ^testing.T) {
    guard := []mission.Guard_Def{{id = "g", speed = 4, patrol = {{50.5, 45.5}, {50.5, 55.5}}}}
    for speed in ([]f32{0, 9}) {
        w := yard(t, {30, 53}, nil, 62, speed, cars = 12, h = 6)
        defer world_destroy(&w)
        run(&w, {move = {0, -1}}, 2)
        testing.expectf(t, w.outcome == .PLAYING && w.player.position.y < 48, "at %v m/s: %v", speed, w.player.position)

        g := yard(t, {5, 5}, guard, 62, speed, cars = 12, h = 6)
        defer world_destroy(&g)
        across := false
        for _ in 0 ..< 60 * 3 {
            update(&g, {}, 1.0 / 60)
            across |= g.guards[0].position.y > 54.5
        }
        testing.expectf(t, across && !g.guards[0].dead, "at %v m/s, the guard: %v", speed, g.guards[0].position)
    }
    w := yard(t, {5, 5}, nil, 62, 9)
    defer world_destroy(&w)
    run(&w, {}, 0.1)
    at, on_bridge := geom.Point{50, 50}, f32(6)
    blocked, _ := mission.traffic_blocks(&w.level, at, on_bridge)
    testing.expect(t, !blocked && !mission.traffic_hits(&w.level, at, on_bridge) && !mission.train_coming(&w.level, at, on_bridge))
    blocked, _ = mission.traffic_blocks(&w.level, at, 0)
    testing.expect(t, blocked && mission.traffic_hits(&w.level, at, 0) && mission.train_coming(&w.level, at, 0))
}

// Running past behind a guard while the train goes by; and how far that carries.
@(test)
a_passing_train_drowns_footsteps :: proc(t: ^testing.T) {
    heard :: proc(t: ^testing.T, speed: f32, y: f32) -> bool {
        w := yard(t, {30, y}, {{id = "g", patrol = {{50.5, y}}}}, 70, speed)
        defer world_destroy(&w)
        run(&w, {move = {1, 0}, run = true}, 0.6) // he looks the other way
        return w.guards[0].awareness.state != .UNAWARE
    }
    testing.expect(t, heard(t, 0, 54.5), "beside one that stands")
    testing.expect(t, !heard(t, 9, 54.5), "beside one that passes")
    testing.expect(t, heard(t, 1, 54.5), "beside one that creeps")
    testing.expect(t, heard(t, 9, 85.5), "far from it")

    w := yard(t, {5, 95}, {{id = "g", patrol = {{50.5, 54.5}}}}, 70, 9)
    defer world_destroy(&w)
    run(&w, {}, 0.1)
    make_noise(&w, {position = {45, 54.5}, radius = 60, intensity = 3})
    testing.expect(t, w.guards[0].awareness.state == .SUSPICIOUS, "a shot he would hear")
}

// Under the train nobody sees whom it killed. Once it is past they do, and
// while it is there a shout is as lost as a footstep.
@(test)
a_body_shows_when_the_train_is_past :: proc(t: ^testing.T) {
    w := yard(t, {5, 5}, {{id = "dead", patrol = {{50.5, 50.5}}}, {id = "g", patrol = {{40.5, 54.5}}}}, 40, 9)
    defer world_destroy(&w)
    for !w.guards[0].dead do update(&w, {}, 1.0 / 60)
    for front_x(&w) < 73 {
        update(&w, {}, 1.0 / 60)
        testing.expect(t, !w.guards[0].found, "seen through the train")
    }
    run(&w, {}, 1.5)
    testing.expect(t, w.guards[0].found && w.guards[1].awareness.state == .ALERTED)
    update(&w, {restart = true}, 1.0 / 60)
    testing.expect(t, !w.guards[0].dead && !w.guards[0].found && len(w.guards[1].bodies_seen) == 0)
}
