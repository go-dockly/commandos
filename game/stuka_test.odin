package game

// The Ju 87s of mission/airfield/stuka.json, wingtip to wingtip: every
// charge can be laid by someone who walked there, he gets away in time, the
// planes beside it catch fire as they stand to it, the way out stays open round
// the wrecks. One charge, at the middle one's nose, wins the mission.
// Without ../models there is nothing to test.

import "core:math/linalg"
import "core:os"
import "core:testing"

import "../geom"
import "../mission"
import "../nav"
import "../plane"

STUKAS :: #directory + "../mission/airfield/stuka.json"
@(private = "file") STUKA :: #directory + "../../models/plane/ju87_b2_t6_hk.glb"

@(test)
stukas_set_off_each_other :: proc(t: ^testing.T) {
    if !os.is_file(STUKA) do return
    context.allocator = context.temp_allocator
    for want in ([]string{"wing_l", "wing_r", "nose"}) do for i in 0 ..< 3 {
        level, ok := mission.load(STUKAS)
        if !testing.expect(t, ok, "stuka.json does not load") do return
        w := world_init(level)
        defer world_destroy(&w)
        for &g in w.guards do g.dead = true // only the planes are looked at
        spot := -1
        for s, k in w.level.hangar.of[i].spots do if s.name == want do spot = k
        at := plane.on_map(w.level.hangar.at[i], w.level.hangar.of[i].spots[spot].at)
        // the nearest place to it he can walk to, from which E lays this one
        stand, best := geom.Point{}, max(f32)
        for dy := f32(-2.5); dy <= 2.5; dy += 0.25 do for dx := f32(-2.5); dx <= 2.5; dx += 0.25 {
            p := geom.Point{at.x + dx, at.y + dy}
            d := linalg.length([2]f32{dx, dy})
            if d >= best || d > PLANT_REACH - 0.1 do continue
            if hit, _ := mission.step_collides(&w.level, p, mission.MAP_BODY_RADIUS, 0); hit do continue
            if blocked, _ := mission.traffic_blocks(&w.level, p, 0); blocked do continue
            which, k, near := mission.charge_spot(&w.level, w.planes, {p.x, p.y}, 0, PLANT_REACH)
            if !near || which != i || k != spot do continue
            if path := nav.find_path(&w.level, w.level.player_spawn, p); !path.found do continue
            stand, best = p, d
        }
        if !testing.expectf(t, best < PLANT_REACH, "plane %d: nobody gets to %s", i, want) do return
        w.player.position = stand
        update(&w, {interact = true}, 1.0 / 60)
        testing.expectf(t, w.planes[i].armed && w.planes[i].spot == spot, "plane %d: %s not laid", i, want)
        // he walks off, towards the spawn, by a way that is free
        path := nav.find_path(&w.level, stand, w.level.player_spawn)
        testing.expect(t, path.found)
        left, k := f32(12 * FUSE), 1
        for left > 0 && k < len(path.points) {
            left -= linalg.length([2]f32{path.points[k].x - w.player.position.x, path.points[k].y - w.player.position.y})
            w.player.position = path.points[k]
            k += 1
        }
        for _ in 0 ..< int((FUSE + 2.5) * 60) do update(&w, {}, 1.0 / 60)
        testing.expectf(t, w.planes[i].blown, "plane %d by %s: still there", i, want)
        // those beside it burn first: both for the nose, for a wing the one on its side
        for j in 0 ..< 3 do if j != i {
            side := w.level.hangar.at[j][3].x - w.level.hangar.at[i][3].x
            reached := abs(i - j) == 1 && (want == "nose" || side * (at.x - w.level.hangar.at[i][3].x) > 0)
            testing.expectf(t, (w.planes[j].lit > 0) == reached && !w.planes[j].blown, "plane %d by %s: %d alight %v", i, want, j, w.planes[j].lit > 0)
        }
        for _ in 0 ..< int((2 * SPREAD_LATEST + 9) * 60) do update(&w, {}, 1.0 / 60)
        testing.expectf(t, !w.blown_up, "plane %d by %s killed him", i, want)
        gone := 0
        for s, j in w.planes {
            testing.expect(t, s.blown || s.lit == 0, "it burns and does not go up")
            if s.blown do gone += 1
            for f in plane.in_the_way(w.level.hangar.of[j], s) do testing.expect(t, f.half.x > 0 && f.half.y > 0 && f.top > f.floor)
        }
        testing.expect(t, w.objective_complete == (gone == 3))
        if want == "nose" && i == 1 do testing.expect(t, w.objective_complete, "one charge for all three")
        out := nav.find_path(&w.level, w.level.player_spawn, {w.level.extraction.x, w.level.extraction.y})
        testing.expectf(t, out.found, "plane %d by %s: the wrecks close the way out", i, want)
    }
}

// They stand in nobody's round.
@(test)
stukas_leave_the_guards_their_rounds :: proc(t: ^testing.T) {
    if !os.is_file(STUKA) do return
    context.allocator = context.temp_allocator
    lvl, ok := mission.load(STUKAS)
    if !testing.expect(t, ok) do return
    w := world_init(lvl)
    defer world_destroy(&w)
    w.player.position = {9, 90}
    seen := make([][8]bool, len(w.guards), context.temp_allocator)
    for _ in 0 ..< 60 * 150 {
        update(&w, {}, 1.0 / 60)
        for g, i in w.guards do for q, k in lvl.guards[i].patrol do if linalg.length([2]f32{g.position.x - q.x, g.position.y - q.y}) < 0.8 do seen[i][k] = true
    }
    for d, i in lvl.guards do for _, k in d.patrol do testing.expectf(t, seen[i][k], "%s never came to its point %d", d.id, k)
}

// In the clips: whole at first, still at the end, nothing under the ground or
// far off, and no piece that hangs in the air.
@(test)
stukas_come_to_rest :: proc(t: ^testing.T) {
    if !os.is_file(STUKA) do return
    context.allocator = context.temp_allocator
    p, err := plane.load(STUKA)
    if !testing.expect(t, err == "", err) do return
    n := len(p.model.nodes)
    rest, a, b := make([]plane.Mat4, n), make([]plane.Mat4, n), make([]plane.Mat4, n)
    plane.places(&p, {}, 1, rest)
    for s, k in p.spots {
        testing.expect(t, abs(p.model.clips[s.clip].duration - 9) < 0.01)
        plane.places(&p, {blown = true, spot = k}, 1, b)
        for q in p.model.parts do if p.broken[q.node] do testing.expect(t, linalg.length(rest[q.node][3].xyz - b[q.node][3].xyz) < 0.01)
        plane.places(&p, {blown = true, spot = k, time = 8.8}, 1, a)
        plane.places(&p, {blown = true, spot = k, time = 9}, 1, b)
        for q in p.model.parts do if p.broken[q.node] {
            name := p.model.nodes[q.node].name
            testing.expectf(t, linalg.length(a[q.node][3].xyz - b[q.node][3].xyz) < 0.03, "%s: %s still moves", s.name, name)
            lo, hi, far := max(f32), min(f32), f32(0)
            for v in q.vertices {
                at := b[q.node] * [4]f32{v.pos.x, v.pos.y, v.pos.z, 1}
                lo, hi, far = min(lo, at.y), max(hi, at.y), max(far, linalg.length([2]f32{at.x, at.z}))
            }
            testing.expectf(t, lo > -0.25 && lo < 1.7 && far < 40, "%s: %s from %.2f to %.2f, %.1f m off", s.name, name, lo, hi, far)
        }
    }
}
