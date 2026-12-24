package game

// The player in a wagon, on traffic_test's yard: cars 8 m long, their sides at
// 48.6 and 51.4, halting with the middle one's doorways at x = 50, then at 80.

import "core:math/linalg"
import "core:testing"

import "../actors"
import "../geom"
import "../mission"

DT :: f32(1.0 / 60)

@(private = "file")
station :: proc(t: ^testing.T, spawn: geom.Point, guards: []mission.Guard_Def = nil, wait := f32(8), buildings: [][4]f32 = nil) -> World {
    stops := make([]mission.Stop_Def, 2, context.temp_allocator)
    stops[0], stops[1] = {x = 62, y = 50, wait = wait}, {x = 92, y = 50, wait = 8}
    w := yard(t, spawn, guards, 58, 5, stops = stops, buildings = buildings)
    v := &w.level.railway.vehicles[0]
    delete(v.doorways)
    v.doorways = make([][3]f32, 2)
    v.doorways[0], v.doorways[1] = {1.4, 1.5, 0}, {-1.4, 1.5, 0}
    return w
}

// Until the doors are as good as open at that stop.
@(private = "file")
halt :: proc(w: ^World, stop: int) {
    for _ in 0 ..< 60 * 60 {
        r := &w.trains[0]
        if r.waiting && r.next == stop && r.train.doors > 0.9 || w.outcome != .PLAYING do return
        update(w, {}, DT)
    }
}

@(private = "file")
pass :: proc(w: ^World, input: Input, seconds: f32) {
    for _ in 0 ..< int(seconds / DT + 0.5) do update(w, input, DT)
}

@(private = "file")
tap :: proc(w: ^World, input := Input{}) {
    i := input
    i.interact = true
    update(w, i, DT)
}

@(test)
he_rides_from_stop_to_stop :: proc(t: ^testing.T) {
    for side in ([]f32{0, 1, -1}) { // nothing held, the side he came from, the other
        w := station(t, {50.4, 52.3})
        defer world_destroy(&w)
        halt(&w, 0)
        testing.expect_value(t, ride_hint(&w), "E: climb into the wagon")
        tap(&w)
        testing.expect_value(t, w.ride.state, Ride_State.Boarding)
        testing.expectf(t, w.player.position.y > 51.8, "he jumped: %v", w.player.position)
        pass(&w, {move = {1, 0}}, RIDE_CLIMB)
        testing.expect_value(t, w.ride.state, Ride_State.Aboard)
        p := w.player
        testing.expectf(t, abs(p.position.x - 50) < 0.01 && abs(p.position.y - 50) < 0.01 && p.h > 1, "inside: %v", p.position)

        // off it goes, and nobody jumps off
        for w.trains[0].waiting && w.outcome == .PLAYING do update(&w, {}, DT)
        pass(&w, {}, 2)
        tap(&w)
        testing.expect(t, w.ride.state == .Aboard && w.trains[0].train.speed > 0 && w.outcome == .PLAYING)
        testing.expectf(t, w.player.position.x > 50.5, "left behind: %v", w.player.position)

        halt(&w, 1)
        testing.expectf(t, abs(w.player.position.x - 80) < 0.05, "with the train: %v", w.player.position)
        tap(&w, {move = {0, side}})
        testing.expect_value(t, w.ride.state, Ride_State.Leaving)
        pass(&w, {}, RIDE_CLIMB)
        p = w.player
        testing.expect_value(t, w.ride.state, Ride_State.None)
        testing.expectf(t, abs(p.position.x - 80) < 0.05 && abs(p.position.y - (50 + (-1.9 if side < 0 else 1.9))) < 0.05 && p.h == 0, "out: %v", p.position)
        before := p.position
        pass(&w, {move = {0, -1 if side < 0 else 1}}, 1)
        testing.expect(t, abs(w.player.position.y - before.y) > 5, "and he walks")
    }
}

@(test)
only_through_an_open_door :: proc(t: ^testing.T) {
    w := station(t, {50, 52})
    defer world_destroy(&w)
    tap(&w)
    testing.expect(t, w.ride.state == .None && w.trains[0].train.speed > 0, "onto a moving train")
    for !w.trains[0].waiting do update(&w, {}, DT)
    tap(&w)
    testing.expect(t, w.ride.state == .None && ride_hint(&w) == "", "through shut doors")
    halt(&w, 0)
    for away in ([]geom.Point{{50, 53.2}, {52, 52}, {64, 50}}) { // too far, along the side, before the front
        w.player.position = away
        tap(&w)
        testing.expectf(t, w.ride.state == .None, "from %v", away)
    }
    w.player.position = {50, 52}
    w.player.h = 6 // on a bridge
    _, _, _, reach := ride_doorway(&w)
    testing.expect(t, !reach, "from a bridge")
    w.player.h = 0
    tap(&w)
    testing.expect_value(t, w.ride.state, Ride_State.Boarding)
    pass(&w, {}, 1)
    update(&w, {restart = true}, DT)
    testing.expect(t, w.ride.state == .None && w.player.position == {50, 52}, "a restart takes him out")
}

// On the last frame on which the doors let him in he is in before it leaves,
// whatever the frames' length.
@(test)
the_last_moment :: proc(t: ^testing.T) {
    for dt in ([]f32{DT, 0.1, 0.3}) {
        tried := station(t, {50, 52})
        defer world_destroy(&tried)
        last := 0
        for frame := 0; tried.trains[0].next == 0; frame += 1 {
            update(&tried, {}, dt)
            if _, _, _, ok := ride_doorway(&tried); ok do last = frame
        }
        testing.expect(t, last > 0)
        w := station(t, {50, 52})
        defer world_destroy(&w)
        for _ in 0 ..< last do update(&w, {}, dt)
        update(&w, {interact = true}, dt)
        for w.trains[0].next == 0 && w.outcome == .PLAYING do update(&w, {}, dt)
        testing.expectf(t, w.ride.state == .Aboard && w.outcome == .PLAYING, "%v at %v s a frame", w.ride.state, dt)
    }
}

// Seen climbing in, he is dragged out; unseen he is not, however near a guard
// walks by, and not once the doors are shut.
@(test)
guards_and_the_wagon :: proc(t: ^testing.T) {
    // one who looks straight at him, from 14 m off
    seen := station(t, {50, 52}, {{id = "g", speed = 3, facing = -90, patrol = {{50, 66}}}}, wait = 20)
    defer world_destroy(&seen)
    seen.player.position = {80, 90}
    halt(&seen, 0)
    seen.player.position = {50, 52}
    for _ in 0 ..< 60 * 5 do if seen.guards[0].awareness.state != .ALERTED do update(&seen, {}, DT)
    testing.expect(t, seen.outcome == .PLAYING && seen.guards[0].awareness.state == .ALERTED)
    tap(&seen)
    pass(&seen, {}, RIDE_CLIMB)
    testing.expect(t, seen.ride.state == .Aboard && seen.outcome == .PLAYING, "he got in")
    testing.expect(t, !seen.guards[0].player_visible, "through the wagon's side")
    pass(&seen, {}, 10)
    testing.expect(t, seen.outcome == .FAILED && !seen.run_over, "the guard should have looked inside")

    // the same guard at the same door, but calm
    calm := station(t, {50, 52}, {{id = "g", speed = 3, patrol = {{44, 52.4}, {56, 52.4}}}}, wait = 12)
    defer world_destroy(&calm)
    calm.guards[0].position = {90, 90}
    halt(&calm, 0)
    tap(&calm)
    pass(&calm, {}, RIDE_CLIMB)
    testing.expect_value(t, calm.ride.state, Ride_State.Aboard)
    calm.guards[0].position = {45, 52.4}
    calm.guards[0].awareness = {}
    actors.guards_replan(calm.guards)
    nearest := f32(100)
    for calm.trains[0].waiting && calm.outcome == .PLAYING {
        update(&calm, {}, DT)
        g := calm.guards[0].position
        if calm.trains[0].train.doors > 0.9 do nearest = min(nearest, linalg.length([2]f32{g.x - 50, g.y - 51.4}))
    }
    testing.expectf(t, nearest < FOUND_REACH - 0.1, "he never came by: %v", nearest)
    testing.expect(t, calm.outcome == .PLAYING && calm.guards[0].awareness.state == .UNAWARE)

    calm.guards[0].position = calm.player.position
    testing.expect(t, !world_player_caught(&calm), "on a bridge right over him")
    // alerted, at the door, and it is shut
    calm.guards[0].position = {calm.player.position.x, calm.player.position.y + 2}
    calm.guards[0].awareness.state = .ALERTED
    testing.expect(t, !world_player_caught(&calm), "through a shut door")
    calm.trains[0].train.speed, calm.trains[0].train.doors = 0, 1
    testing.expect(t, world_player_caught(&calm))
    calm.guards[0].h = 6
    testing.expect(t, !world_player_caught(&calm), "from a bridge")
}

// A wall at one side: out at the other. At both: he stays in.
@(test)
where_there_is_room :: proc(t: ^testing.T) {
    south, north := [4]f32{70, 52, 20, 5}, [4]f32{70, 43, 20, 5}
    for walls, k in ([][][4]f32{{south}, {south, north}}) {
        w := station(t, {50, 52}, buildings = walls)
        defer world_destroy(&w)
        halt(&w, 0)
        tap(&w)
        halt(&w, 1)
        testing.expect_value(t, w.ride.state, Ride_State.Aboard)
        tap(&w)
        pass(&w, {}, 1)
        if k == 0 do testing.expectf(t, w.ride.state == .None && w.player.position.y < 48.5, "%v", w.player.position)
        else do testing.expect_value(t, w.ride.state, Ride_State.Aboard)
    }
}

// E is for the documents first; and a wagon that runs through the way out
// takes him there.
@(test)
the_mission_and_the_wagon :: proc(t: ^testing.T) {
    w := station(t, {50, 52})
    defer world_destroy(&w)
    w.level.objective = {id = "documents", x = 50, y = 54}
    w.level.extraction = {x = 70, y = 50, radius = 3}
    w.objective_complete = false
    halt(&w, 0)
    tap(&w)
    testing.expect(t, w.objective_complete && w.ride.state == .None)
    tap(&w)
    testing.expect_value(t, w.ride.state, Ride_State.Boarding)
    for w.outcome == .PLAYING && !(w.trains[0].waiting && w.trains[0].next == 1) do update(&w, {}, DT)
    testing.expect_value(t, w.outcome, mission.Outcome.SUCCESS)

    // the E that gets him out is not the one that takes them
    late := station(t, {50, 52})
    defer world_destroy(&late)
    halt(&late, 0)
    tap(&late)
    late.level.objective = {id = "documents", x = 80, y = 53}
    late.objective_complete = false
    halt(&late, 1)
    tap(&late)
    pass(&late, {}, 1)
    testing.expect(t, late.ride.state == .None && !late.objective_complete)
    tap(&late)
    testing.expect(t, late.objective_complete)
}

// His feet are heard as he gets in and out, on tiptoe hardly, and in between
// nothing is.
@(test)
what_is_heard_of_him :: proc(t: ^testing.T) {
    heard :: proc(t: ^testing.T, input: Input) -> (in_, during: bool) {
        w := station(t, {50, 52}, {{id = "g", speed = 3, facing = 90, patrol = {{50, 62}}}}, wait = 20) // his back to it
        defer world_destroy(&w)
        halt(&w, 0)
        w.guards[0].awareness = {}
        tap(&w, input)
        pass(&w, input, 1)
        in_ = w.guards[0].awareness.last_known_source == .SOUND
        testing.expect_value(t, w.ride.state, Ride_State.Aboard)
        w.guards[0].awareness = {}
        pass(&w, {move = {1, 0}, run = true}, 5)
        return in_, w.guards[0].awareness.state != .UNAWARE
    }
    loud, later := heard(t, {})
    quiet, _ := heard(t, {sneak = true})
    testing.expect(t, loud && !quiet && !later)
}
