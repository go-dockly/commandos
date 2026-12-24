package game

// A dead guard and those who find him, and who hears what beside a train.
// Guards look east (+x) to begin with, 24 m far.

import "core:math/linalg"
import "core:testing"

import "../actors"
import "../gamemap"
import "../geom"
import "../mission"
import "../testmap"

// Guards, the first of them dead where he stands.
@(private = "file")
with_a_body :: proc(guards: []mission.Guard_Def, buildings: ..[4]f32) -> World {
    w := world_init(on_flat(mission.Mission{player_spawn = {5, 95}, guards = guards}, ..buildings))
    w.guards[0].dead = true
    return w
}

@(private = "file")
distance :: proc(a, b: geom.Point) -> f32 {
    return linalg.length([2]f32{a.x - b.x, a.y - b.y})
}

@(test)
a_guard_finds_a_body :: proc(t: ^testing.T) {
    w := with_a_body({
        {id = "dead", patrol = {{40.5, 50.5}}},
        {id = "finder", speed = 3, patrol = {{20.5, 50.5}, {20.5, 60.5}}},
        {id = "near", speed = 3, patrol = {{30.5, 72.5}}}, // hears the shout, sees nothing from there
        {id = "far", speed = 3, patrol = {{20.5, 86.5}}}, // 36 m from it
    })
    defer world_destroy(&w)
    update(&w, {}, 1.0 / 60)
    finder, near, far := &w.guards[1], &w.guards[2], &w.guards[3]
    testing.expect(t, finder.awareness.state == .ALERTED && w.guards[0].found)
    testing.expect(t, near.awareness.state == .SUSPICIOUS && near.awareness.last_known_position == {20.5, 50.5}, "he comes to who shouted")
    testing.expect(t, far.awareness.state == .UNAWARE && !far.player_visible)

    // he goes there, looks around, and goes back to his round
    there, looked := false, false
    for _ in 0 ..< 60 * 30 {
        update(&w, {}, 1.0 / 60)
        there |= distance(finder.position, w.guards[0].position) < 1
        looked |= there && finder.search.active
    }
    testing.expect(t, there && looked, "he should have gone there and looked around")
    testing.expectf(t, abs(finder.position.x - 20.5) < 0.6 && finder.awareness.state == .UNAWARE, "back on his round: %v, %v", finder.position, finder.awareness)
    testing.expect(t, w.outcome == .PLAYING)

    // he has seen it: passing by again he stays calm
    alert := false
    finder.facing = {1, 0}
    for _ in 0 ..< 60 * 20 {
        update(&w, {}, 1.0 / 60)
        finder.facing = {1, 0}
        alert |= finder.awareness.state != .UNAWARE
    }
    testing.expect(t, !alert, "once is enough")
}

// It takes eyes: not through a wall nor behind his back; and nobody shouts twice.
@(test)
a_body_has_to_be_seen :: proc(t: ^testing.T) {
    hidden := with_a_body({{id = "dead", patrol = {{40.5, 50.5}}}, {id = "g", patrol = {{25.5, 50.5}}}}, {30, 45, 2, 12})
    defer world_destroy(&hidden)
    behind := with_a_body({{id = "dead", patrol = {{20.5, 50.5}}}, {id = "g", patrol = {{35.5, 50.5}}}})
    defer world_destroy(&behind)
    for w in ([]^World{&hidden, &behind}) {
        for _ in 0 ..< 60 do update(w, {}, 1.0 / 60)
        testing.expect(t, w.guards[1].awareness.state == .UNAWARE && !w.guards[0].found)
    }

    // he lies: a crate hides him that would not hide a man standing
    m := testmap.flat(100, 100)
    testmap.crate(&m, 38, 49, 1, 3, height = 1)
    lvl := testmap.level(&m, {5, 95}, {{id = "dead", patrol = {{40.5, 50.5}}}, {id = "g", patrol = {{25.5, 50.5}}}})
    low := world_init(lvl)
    defer world_destroy(&low)
    low.guards[0].dead = true
    update(&low, {}, 1.0 / 60)
    testing.expect(t, !low.guards[0].found, "behind a crate")

    // a second one who finds him goes there, but calls nobody
    known := with_a_body({{id = "dead", patrol = {{40.5, 50.5}}}, {id = "g", patrol = {{25.5, 50.5}}}, {id = "other", patrol = {{25.5, 70.5}}}})
    defer world_destroy(&known)
    known.guards[0].found = true
    update(&known, {}, 1.0 / 60)
    testing.expect(t, known.guards[1].awareness.state == .ALERTED)
    testing.expect(t, known.guards[2].awareness.state == .UNAWARE)
}

@(test)
the_player_comes_before_a_body :: proc(t: ^testing.T) {
    w := with_a_body({{id = "dead", patrol = {{40.5, 50.5}}}, {id = "g", patrol = {{25.5, 50.5}}}})
    defer world_destroy(&w)
    w.player.position = {42, 60}
    update(&w, {}, 1.0 / 60)
    g := &w.guards[1]
    testing.expect(t, g.player_visible && g.awareness.state == .SUSPICIOUS && len(g.bodies_seen) == 0)
    // hunting where he last saw him he passes it by too
    g.awareness = {state = .ALERTED, suspicion = 1, last_known_position = {42, 60}, last_known_source = .SIGHT}
    w.player.position = {5, 95}
    update(&w, {}, 1.0 / 60)
    testing.expect(t, !g.player_visible && g.awareness.last_known_position == {42, 60} && len(g.bodies_seen) == 0)
}

// It stops a search after a noise, but nobody halfway up a ladder.
@(test)
a_body_comes_before_a_noise :: proc(t: ^testing.T) {
    w := with_a_body({{id = "dead", patrol = {{40.5, 50.5}}}, {id = "g", speed = 4, patrol = {{25.5, 50.5}}}})
    defer world_destroy(&w)
    g := &w.guards[1]
    g.awareness = {state = .SUSPICIOUS, last_known_position = g.position, last_known_source = .SOUND}
    g.search = {active = true, base_facing = {1, 0}, direction = -1}
    g.patrol.route.link_spent = 0.5
    _, shouted := actors.guard_finds_body(w.guards, 1, &w.level, actors.VISION_DEFAULT)
    testing.expect(t, !shouted && len(g.bodies_seen) == 0, "on a ladder")
    g.patrol.route.link_spent = 0
    for _ in 0 ..< 60 do update(&w, {}, 1.0 / 60)
    testing.expectf(t, g.awareness.state == .ALERTED && !g.search.active && g.position.x > 28, "on his way there: %v", g.position)
}

// From a roof with no way down he shouts, and stays.
@(test)
a_guard_who_can_not_get_there_shouts :: proc(t: ^testing.T) {
    m := testmap.flat(60, 60)
    ring := make([][2]f32, 4, context.temp_allocator)
    ring[0], ring[1], ring[2], ring[3] = {10, 20}, {16, 20}, {16, 26}, {10, 26}
    rings := make([][][2]f32, 1, context.temp_allocator)
    rings[0] = ring
    append(&m.features, gamemap.Feature{id = "tower", kind = .Building, footprint = rings, height = 6})
    problems := gamemap.apply_edits(&m, {{id = "e1", kind = .Building, target = "tower", walkable_roof = true}}, context.temp_allocator)
    testing.expect(t, len(problems) == 0)
    guards := []mission.Guard_Def{
        {id = "dead", patrol = {{30.5, 26.5}}}, {id = "tower", height = 6, patrol = {{15.5, 23.5}}}, {id = "ground", patrol = {{15.5, 45.5}}},
    }
    w := world_init(mission.Mission{player_spawn = {55, 55}, guards = guards, game_map = m})
    defer world_destroy(&w)
    w.guards[0].dead = true
    tower := &w.guards[1]
    testing.expect(t, tower.h == 6)
    update(&w, {}, 1.0 / 60)
    testing.expect(t, w.guards[0].found && tower.awareness.state == .UNAWARE && tower.facing.y > 0.1, "he looks there")
    testing.expect(t, w.guards[2].awareness.state == .SUSPICIOUS, "and is heard below")
}

// Whoever has a post goes back to it, from a noise as from a body.
@(test)
a_guard_returns_to_his_post :: proc(t: ^testing.T) {
    south :: proc(g: ^actors.Guard) -> bool {return g.facing.y > 0.999}
    for body in ([]bool{false, true}) {
        w := with_a_body({{id = "dead", patrol = {{40.5, 50.5}}}, {id = "g", speed = 4, facing = 90, patrol = {{25.2, 50.7}}}})
        defer world_destroy(&w)
        g := &w.guards[1]
        for _ in 0 ..< 60 do update(&w, {}, 1.0 / 60)
        testing.expect(t, g.position == {25.2, 50.7} && south(g), "he stands as he should")
        g.facing = {1, 0}
        if !body {
            w.guards[0].dead, w.guards[0].speed = false, 0
            actors.guard_hear_noise(g, {position = {40.5, 50.5}, radius = 40, intensity = 2})
        }
        left := false
        for _ in 0 ..< 60 * 25 {
            update(&w, {}, 1.0 / 60)
            left |= g.position.x > 38
        }
        testing.expectf(t, left && distance(g.position, {25.5, 50.5}) < 0.01, "body %v: at %v", body, g.position)
        testing.expectf(t, south(g), "body %v: looking %v again", body, g.facing)
        at := g.position
        update(&w, {}, 1.0 / 60)
        testing.expect(t, g.position == at, "and stands there")
        g.position.x += 5
        update(&w, {}, 5) // all the way in one long frame
        testing.expect(t, distance(g.position, {25.5, 50.5}) < 0.01)
    }
}
