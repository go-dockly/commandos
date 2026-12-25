package game

// The Ju 52 (models/plane/ju52_*.gltf) in a mission of its own: every charge can
// be reached and laid, and the plane goes up from each.

import "core:fmt"
import "core:math/linalg"
import "core:os"
import "core:testing"

import "../mission"
import "../plane"

JU52 :: #directory + "../mission/airfield/ju52.json"

@(test)
ju52_goes_up_from_every_charge :: proc(t: ^testing.T) {
    if !os.is_file(#directory + "../../models/plane/ju52_1z_bl.gltf") do return // no models here
    for k in 0 ..< 4 {
        lvl, ok := mission.load(JU52)
        testing.expect(t, ok)
        if !ok do return
        w := world_init(lvl)
        defer world_destroy(&w)
        p := lvl.hangar.of[0]
        testing.expect_value(t, len(p.spots), 4)
        spot := p.spots[k]
        c := plane.on_map(lvl.hangar.at[0], spot.at)
        // stand where there is room, near enough
        best, found := [2]f32{}, false
        for r := f32(0.2); r < PLANT_REACH && !found; r += 0.2 do for a in 0 ..< 24 {
            q := c.xy + linalg.matrix2_rotate(f32(a) * 0.2618) * [2]f32{r, 0}
            blocked, _ := mission.step_collides(&w.level, {q.x, q.y}, 0.4, 0)
            if !blocked {best, found = q, true; break}
        }
        testing.expectf(t, found, "%s: nowhere to stand", spot.name)
        w.player.position = {best.x, best.y}
        testing.expect(t, sabotage_hint(&w) != "")
        update(&w, {interact = true}, 1.0 / 60)
        testing.expectf(t, w.planes[0].armed && w.planes[0].spot == k, "%s: %v", spot.name, w.planes[0])
        for &g in w.guards do g.dead = true
        w.player.position = {9, 90}
        for _ in 0 ..< int(60 * (FUSE + 12)) do update(&w, {}, 1.0 / 60)
        testing.expect(t, w.planes[0].blown && w.outcome == .PLAYING && !w.objective_complete)
        testing.expectf(t, w.planes[1].blown == (spot.name == "wing_l"), "%s: the second goes with it from the wheel that is on its side", spot.name)
        testing.expect(t, !w.planes[2].armed, "the third stands too far off")
        far := f32(0)
        for f in w.level.hangar.of[0].spots[k].wreck do far = max(far, linalg.length(f.centre))
        fmt.printfln("%s: charge %.2f m up, stood %.2f m off, %d boxes in the way, farthest %.1f m", spot.name, c.z, linalg.length(best - c.xy), len(p.spots[k].wreck), far)
    }
}

// They stand in nobody's round.
@(test)
ju52s_leave_the_guards_their_rounds :: proc(t: ^testing.T) {
    if !os.is_file(#directory + "../../models/plane/ju52_1z_bl.gltf") do return
    lvl, ok := mission.load(JU52)
    testing.expect(t, ok)
    if !ok do return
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
