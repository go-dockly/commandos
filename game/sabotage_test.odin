package game

// Planes blown up among people. A plane (testmap/plane.gltf) stands at 50, 50 of
// a flat 100 x 100 m map, its nose to +x: 10 m long, 2 m wide, so its sides are
// at 49 and 51. Its charges go at 50, 48.5 ("left" of its tests: one burst, and a
// larger half a second later) and under the nose, at 55.5, 50.

import "core:testing"

import "../geom"
import "../mission"
import "../rail"

PLANE :: #directory + "../testmap/plane.gltf"

field :: proc(t: ^testing.T, spawn: geom.Point, guards: []mission.Guard_Def = nil, planes := 1, apart := f32(30), objective := mission.Objective{}, buildings: [][4]f32 = nil) -> World {
    list := make([]mission.Plane_Def, planes, context.temp_allocator)
    for &p, i in list do p = {id = "a" if i == 0 else "b", model = PLANE, x = 50, y = 50 + apart * f32(i)}
    lvl := on_flat(mission.Mission{player_spawn = spawn, guards = guards, planes = list, objective = objective, extraction = {x = 10, y = 10, radius = 3}}, ..buildings)
    problem := mission.hangar_load(&lvl, ".")
    testing.expect(t, problem == "", problem)
    return world_init(lvl)
}

@(private = "file")
run :: proc(w: ^World, input: Input, seconds: f32) {
    for _ in 0 ..< int(seconds * 60 + 0.5) do update(w, input, 1.0 / 60)
}

@(private = "file")
post :: proc(x, y: f32) -> mission.Guard_Def { // looks away
    points := make([]geom.Point, 1, context.temp_allocator)
    points[0] = {x, y}
    return {speed = 3, patrol = points, facing = 270}
}

@(test)
nobody_walks_through_a_plane :: proc(t: ^testing.T) {
    w := field(t, {50, 60})
    defer world_destroy(&w)
    run(&w, {move = {0, -1}}, 3)
    testing.expectf(t, abs(w.player.position.y - 51.4) < 0.25, "stopped at its side: %v", w.player.position)
    testing.expect(t, mission.traffic_hides(&w.level, {50, 60, 1.7}, {50, 40, 1.7}), "and sees nothing behind it")
    testing.expect(t, !mission.traffic_hides(&w.level, {40, 60, 1.7}, {40, 40, 1.7}))
}

@(test)
guards_walk_round_a_plane :: proc(t: ^testing.T) {
    points := []geom.Point{{50, 40}, {50, 60}}
    w := field(t, {5, 5}, {{speed = 4, patrol = points}})
    defer world_destroy(&w)
    there := false
    for _ in 0 ..< 60 * 20 {
        update(&w, {}, 1.0 / 60)
        g := w.guards[0].position
        testing.expectf(t, rail.footprint_off(w.level.traffic.still[0], {g.x, g.y}) > 0.3, "in it: %v", g)
        there |= g.y > 59
    }
    testing.expect(t, there, "and gets to the other side")
}

@(test)
a_charge_is_laid_beside_it_once :: proc(t: ^testing.T) {
    w := field(t, {50, 60})
    defer world_destroy(&w)
    testing.expect(t, sabotage_hint(&w) == "")
    update(&w, {interact = true}, 1.0 / 60)
    testing.expect(t, !w.planes[0].armed, "too far")

    w.player.position = {50, 47}
    testing.expect(t, sabotage_hint(&w) != "")
    update(&w, {interact = true}, 1.0 / 60)
    testing.expect(t, w.planes[0].armed && w.level.hangar.of[0].spots[w.planes[0].spot].name == "left")
    testing.expect(t, sabotage_hint(&w) == "")
    run(&w, {}, 2)
    left := w.planes[0].time
    update(&w, {interact = true}, 1.0 / 60)
    testing.expect(t, w.planes[0].time < left, "the fuse goes on, whoever presses what")
}

@(test)
it_goes_off_when_the_fuse_is_down :: proc(t: ^testing.T) {
    w := field(t, {50, 47}, {post(50, 14)})
    defer world_destroy(&w)
    update(&w, {interact = true}, 1.0 / 60)
    w.player.position = {5, 95}
    run(&w, {}, FUSE - 0.2)
    testing.expect(t, !w.planes[0].blown && w.guards[0].awareness.state == .UNAWARE)
    run(&w, {}, 0.4)
    testing.expect(t, w.planes[0].blown && w.outcome == .PLAYING)
    testing.expect(t, w.guards[0].awareness.state != .UNAWARE, "heard 34 m off")

    // the wreck is in the way where it lies, and no longer where it stood
    testing.expect_value(t, len(w.level.traffic.still), 2)
    blocked, _ := mission.traffic_blocks(&w.level, {50, 50}, 0)
    testing.expect(t, !blocked)
    blocked, _ = mission.traffic_blocks(&w.level, {44, 50}, 0)
    testing.expect(t, blocked)
    n := &w.level.game_map
    testing.expect(t, w.level.traffic.closed[50 * n.w + 44] && !w.level.traffic.closed[50 * n.w + 51])
}

// The first burst reaches 7.5 m, the second, half a second later, 12.
@(test)
it_kills_who_is_near :: proc(t: ^testing.T) {
    w := field(t, {50, 47}, {post(50, 43), post(50, 39), post(50, 30)})
    defer world_destroy(&w)
    update(&w, {interact = true}, 1.0 / 60)
    w.player.position = {5, 95}
    run(&w, {}, FUSE + 0.1)
    testing.expect(t, w.guards[0].dead && !w.guards[1].dead)
    w.guards[1].position = {50, 39} // whatever he ran for
    run(&w, {}, 0.6)
    testing.expect(t, w.guards[1].dead && !w.guards[2].dead)
}

@(test)
a_wall_shelters :: proc(t: ^testing.T) {
    wall := [][4]f32{{44, 44, 12, 1}}
    w := field(t, {50, 47}, {post(50, 42)}, buildings = wall)
    defer world_destroy(&w)
    update(&w, {interact = true}, 1.0 / 60)
    w.player.position = {52, 42}
    for &g in w.guards do g.dead = true // so that he does not catch him
    w.guards[0].dead = false
    w.guards[0].position = {46, 42}
    for _ in 0 ..< int(60 * (FUSE + 1)) {
        w.guards[0].position = {46, 42}
        update(&w, {}, 1.0 / 60)
    }
    testing.expect(t, w.planes[0].blown && !w.guards[0].dead && !w.blown_up)
}

@(test)
whoever_stays_goes_with_it :: proc(t: ^testing.T) {
    w := field(t, {50, 47})
    defer world_destroy(&w)
    update(&w, {interact = true}, 1.0 / 60)
    run(&w, {}, FUSE + 0.1)
    testing.expect(t, w.outcome == .FAILED && w.blown_up)

    update(&w, {restart = true}, 1.0 / 60)
    testing.expect(t, w.outcome == .PLAYING && !w.blown_up && !w.planes[0].armed && !w.planes[0].blown)
    testing.expect_value(t, len(w.level.traffic.still), 1)
    blocked, _ := mission.traffic_blocks(&w.level, {50, 50}, 0)
    testing.expect(t, blocked, "it stands there again")
}

@(test)
destroying_is_an_objective :: proc(t: ^testing.T) {
    one := mission.Objective{id = "sabotage", kind = mission.DESTROY, plane = "b", x = 50, y = 47}
    w := field(t, {50, 47}, planes = 2, objective = one)
    defer world_destroy(&w)
    update(&w, {interact = true}, 1.0 / 60)
    testing.expect(t, !w.objective_complete && w.planes[0].armed, "E is for the charge, not for the marker's place")
    w.player.position = {5, 95}
    run(&w, {}, FUSE + 0.1)
    testing.expect(t, w.planes[0].blown && !w.objective_complete, "the wrong one")
    w.player.position = {50, 77}
    update(&w, {interact = true}, 1.0 / 60)
    w.player.position = {10, 10}
    run(&w, {}, FUSE - 0.1)
    testing.expect(t, w.outcome == .PLAYING, "the way out is shut")
    run(&w, {}, 0.3)
    testing.expect(t, w.objective_complete && w.outcome == .SUCCESS)
}

@(test)
without_a_name_all_have_to_go :: proc(t: ^testing.T) {
    w := field(t, {50, 47}, planes = 2, objective = {id = "sabotage", kind = mission.DESTROY})
    defer world_destroy(&w)
    for y in ([]f32{47, 77}) {
        testing.expect(t, !w.objective_complete)
        w.player.position = {50, y}
        update(&w, {interact = true}, 1.0 / 60)
        w.player.position = {5, 95}
        run(&w, {}, FUSE + 0.1)
    }
    testing.expect(t, w.objective_complete)
}

@(test)
wrong_planes_are_refused :: proc(t: ^testing.T) {
    refused :: proc(t: ^testing.T, m: mission.Mission, what: string) {
        lvl := on_flat(m)
        defer mission.destroy(&lvl)
        testing.expect(t, mission.hangar_load(&lvl, ".") != "", what)
    }
    refused(t, {planes = {{id = "a", model = PLANE, x = 500, y = 50}}}, "off the map")
    refused(t, {planes = {{id = "a", model = "nowhere.gltf", x = 50, y = 50}}}, "no model")
    refused(t, {planes = {{id = "a", model = VEHICLE, x = 50, y = 50}}}, "a wagon")
    refused(t, {planes = {{id = "a", model = PLANE, x = 50, y = 50}}, objective = {id = "o", kind = mission.DESTROY, plane = "b"}}, "no such plane")
    refused(t, {objective = {id = "o", kind = mission.DESTROY}}, "nothing to destroy")
}

// Their sides are `apart` less 2 m from each other; the larger burst, of 1.6, is
// in the first one's middle.
@(test)
fire_spreads_to_the_plane_beside_it :: proc(t: ^testing.T) {
    w := field(t, {50, 47}, planes = 2, apart = 9, objective = {id = "sabotage", kind = mission.DESTROY})
    defer world_destroy(&w)
    update(&w, {interact = true}, 1.0 / 60)
    w.player.position = {5, 95}
    run(&w, {}, FUSE + 0.7)
    b := w.planes[1]
    testing.expect(t, w.planes[0].blown && !b.blown && b.lit > 0, "it burns first")
    testing.expect(t, b.time > 1 && b.time < SPREAD_LATEST)
    _, laid := sabotage_fuse(&w)
    testing.expect(t, !laid && !w.objective_complete, "no charge of his")
    w.player.position = {50, 62}
    testing.expect(t, sabotage_hint(&w) == "", "nor a place for one")
    w.player.position = {5, 95}
    run(&w, {}, SPREAD_LATEST)
    testing.expect(t, w.planes[1].blown && w.objective_complete)

    update(&w, {restart = true}, 1.0 / 60)
    testing.expect(t, w.planes[1].lit == 0 && !w.planes[1].armed)
}

@(test)
fire_does_not_reach_far :: proc(t: ^testing.T) {
    w := field(t, {50, 47}, planes = 2, apart = 16)
    defer world_destroy(&w)
    update(&w, {interact = true}, 1.0 / 60)
    w.player.position = {5, 95}
    run(&w, {}, FUSE + SPREAD_LATEST + 1)
    testing.expect(t, w.planes[0].blown && !w.planes[1].armed && !w.planes[1].blown)
}

// The same planes, but the second one's wing reaches out to 5.5 m, overhead.
@(test)
fire_takes_hold_of_a_wing :: proc(t: ^testing.T) {
    w := field(t, {50, 47}, planes = 2, apart = 16)
    defer world_destroy(&w)
    over := make([]rail.Footprint, 1)
    over[0] = {along = {0, 1}, half = {2, 5.5}, floor = 2, top = 3}
    w.level.hangar.models[0].over = over
    blocked, _ := mission.traffic_blocks(&w.level, {50, 62}, 0)
    testing.expect(t, !blocked, "who walks under it is in nobody's way")
    update(&w, {interact = true}, 1.0 / 60)
    w.player.position = {5, 95}
    run(&w, {}, FUSE + SPREAD_LATEST + 1)
    testing.expect(t, w.planes[0].blown && w.planes[1].blown)
}

@(test)
a_wall_keeps_the_fire_off :: proc(t: ^testing.T) {
    w := field(t, {50, 47}, planes = 2, apart = 9, buildings = {{35, 54, 30, 1}})
    defer world_destroy(&w)
    update(&w, {interact = true}, 1.0 / 60)
    w.player.position = {5, 95}
    run(&w, {}, FUSE + SPREAD_LATEST + 1)
    testing.expect(t, w.planes[0].blown && !w.planes[1].armed && !w.planes[1].blown)
}
