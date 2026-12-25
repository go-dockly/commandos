package plane

// testmap/plane.gltf: a box 2 m wide, 3 m high and 10 m long, that breaks in two.

import "core:math"
import "core:math/linalg"
import "core:testing"

import "../../owgpu/glb"

PATH :: #directory + "../testmap/plane.gltf"

@(private = "file")
near :: proc(a, b: [3]f32, off := f32(0.01)) -> bool {
    return linalg.length(a - b) < off
}

@(test)
its_nodes_say_what_it_is :: proc(t: ^testing.T) {
    p, err := load(PATH)
    defer destroy(&p)
    testing.expect(t, err == "", err)
    testing.expect(t, len(p.spots) == 2 && p.spots[0].name == "left" && p.spots[1].name == "nose")
    left := p.spots[0]
    testing.expect(t, near(left.at, {1.5, 1.5, 0}))
    testing.expect(t, len(left.bursts) == 2 && left.bursts[1].size == 1.6 && left.bursts[1].after == 0.5)
    testing.expect(t, len(p.solid) == 1 && p.solid[0].half == {5, 1} && p.solid[0].top == 3)
    testing.expect(t, len(left.wreck) == 2 && len(p.fires) == 1)
    testing.expect(t, len(left.fires) == 1 && len(left.jets) == 1 && len(left.trails) == 1 && len(left.thuds) == 1)
    testing.expect(t, left.jets[0].size == 1.2 && left.jets[0].after == 0.3 && left.jets[0].lasts == 2)
    testing.expect(t, near(left.thuds[0].at, {8, 0, 2.5}) && left.thuds[0].after == 2)
    nose := p.spots[1]
    testing.expect(t, len(nose.fires) + len(nose.jets) + len(nose.trails) + len(nose.thuds) == 0, "each spot has its own")
    testing.expect(t, len(nose.flames) == 1 && len(nose.smokes) == 1 && len(nose.glows) == 1 && nose.flames[0].lasts == 20)
    testing.expect(t, len(nose.bursts) == 2 && len(left.flames) == 0)
    for b in nose.bursts do testing.expect(t, b.shot == (b.size == 0.2))
    for b in nose.bursts do if b.shot do testing.expect(t, near(b.way, {1, 0, 0}), "its way, though it strikes at 0 seconds")
    broken := 0
    for q in p.model.parts do if p.broken[q.node] do broken += 1
    testing.expect_value(t, broken, 2)
    testing.expect_value(t, len(p.model.parts), 3)
}

@(test)
a_vehicle_is_no_plane :: proc(t: ^testing.T) {
    p, err := load(#directory + "../testmap/vehicle.gltf")
    defer destroy(&p)
    testing.expect(t, err != "")
}

@(test)
its_nose_points_where_it_faces :: proc(t: ^testing.T) {
    for facing in ([]f32{0, 90, 200}) {
        at := place(20, 30, 1, facing)
        s, c := math.sincos(math.to_radians(facing))
        testing.expect(t, near(on_map(at, {0, 0, 5}), {20 + 5 * c, 30 + 5 * s, 1}))
        testing.expect(t, abs(linalg.determinant(at) - 1) < 1e-4, "a turn, no mirror")
        p, _ := load(PATH)
        defer destroy(&p)
        f := box_on_map(at, p.solid[0])
        testing.expect(t, linalg.length(f.along - [2]f32{c, s}) < 1e-4 && f.floor == 1 && f.top == 4)
    }
}

@(test)
the_pieces_start_where_it_stood_and_lie_still :: proc(t: ^testing.T) {
    p, _ := load(PATH)
    defer destroy(&p)
    at := place(20, 30, 0, 90) // its +z is the map's +y, its +x the map's too
    out := make([]Mat4, len(p.model.nodes), context.temp_allocator)
    front := -1
    for n, i in p.model.nodes do if n.name == "front" do front = i
    where_is :: proc(p: ^Model, s: State, at: Mat4, out: []Mat4, node: int) -> [3]f32 {
        places(p, s, at, out)
        return out[node][3].xzy
    }
    testing.expect(t, near(where_is(&p, {}, at, out, front), {20, 32.5, 1.5}))
    testing.expect(t, near(where_is(&p, {blown = true, spot = 0}, at, out, front), {20, 32.5, 1.5}))
    lies := where_is(&p, {blown = true, spot = 0, time = 2}, at, out, front)
    testing.expectf(t, near(lies, {20 + 8, 32.5, 1.5}), "%v", lies)
    testing.expect(t, near(where_is(&p, {blown = true, spot = 0, time = 500}, at, out, front), lies))
    // what is in the way is where it lies
    f := box_on_map(at, p.spots[0].wreck[1])
    testing.expectf(t, near({f.centre.x, f.centre.y, 0}, {lies.x, lies.y, 0}), "%v", f)
}

@(test)
where_a_piece_was :: proc(t: ^testing.T) {
    p, _ := load(PATH)
    defer destroy(&p)
    at := place(20, 30, 0, 90)
    out := make([]Mat4, len(p.model.nodes), context.temp_allocator)
    poses := make([]glb.Pose, len(p.model.nodes), context.temp_allocator)
    node := p.spots[0].trails[0].node // under a piece that moves
    for time in ([]f32{0, 0.4, 1, 5}) {
        places(&p, {blown = true, spot = 0, time = time}, at, out)
        testing.expect(t, near(place_then(&p, 0, node, time, at, poses)[3].xyz, out[node][3].xyz))
    }
    testing.expect(t, !near(place_then(&p, 0, node, 0, at, poses)[3].xyz, out[node][3].xyz), "it did move")
}
