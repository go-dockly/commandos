package plane

// A parked plane that can be blown up, read from its model by its nodes' names,
// as rail reads a vehicle. No window, no clock, no randomness.
//
// The model: metres, y up, facing +z, y = 0 the ground. Two planes in one file,
// of which one is drawn: as it stands, and the same in pieces.
//
//   whole                    everything under it: before
//   broken                   everything under it: after
//   charge_<spot>            empty: where a charge is laid. One spot at least
//   clip blast_<spot>        moves the pieces from where they were to where they
//                            come to lie. The wreck is its last key
//   burst_<spot>_1, _2 ..    empty: where it bursts. Its scale is no size but
//                            x: how big, 1 a charge; y: seconds after the first
//   fire_1, fire_2 ..        empty, under the piece that burns; scale x: how big
//   trail_1, trail_2 ..      empty, under a piece that smokes as it flies; scale
//                            x: how big. None need be there
//   fire_<spot>_1 ..         as fire_1, of one spot; y: seconds after the first
//                            burst when it catches
//   shot_<spot>_1 ..         a burst too, but a shot that strikes: a white flash,
//                            pale dust and sparks, thrown along the node's y.
//                            Scale as a burst's: it kills no further than that
//   glow_<spot>_1 ..         empty in the hole it leaves: the fire within shines
//                            out of it. Scale as a jet's
//   flame_<spot>_1 ..        empty in an opening: a tall ragged flame, white hot,
//                            that comes out along y and turns upwards. Scale as a
//                            jet's, 1 is 3.5 m high
//   smoke_<spot>_1 ..        empty: thick pale smoke, of powder and of what
//                            smoulders. Scale as a jet's
//   jet_<spot>_1 ..          empty in an opening (a hatch): burning powder shoots
//                            out of it along the node's y. Scale is no size but
//                            x: how big, 1 a hatch; y: seconds after the first
//                            burst; z: for how many
//   trail_<spot>_1 ..        empty, under a piece that flies: the smoke and fire
//                            it draws after it. Scale as a jet's
//   thud_<spot>_1 ..         empty on the ground where something heavy comes
//                            down: dust. Scale as a burst's
//   solid_1, solid_2 ..      empty: a box on the ground that is in the way.
//                            Scale: half its width, its height, half its length
//                            along the node's z
//   wreck_<spot>_1 ..        the same, of the wreck
//   over_1, over_2 ..        the same, of what is over everybody's head, a wing: it
//                            is in nobody's way, but catches fire. None need be

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"

import "../rail"

import "../../owgpu/glb"

Mat4 :: matrix[4, 4]f32

Burst :: struct {
    at:    [3]f32, // in the model
    size:  f32,
    after: f32, // seconds
    way:   [3]f32, // the node's y
    shot:  bool, // something struck it: no fireball
}

Fire :: struct {
    node: int,
    size: f32,
}

// What a node gives off for a while.
Jet :: struct {
    node:  int,
    size:  f32,
    after: f32, // seconds
    lasts: f32,
}

Spot :: struct {
    name:   string, // a node's, without its "charge_"
    at:     [3]f32,
    clip:   int,
    bursts: []Burst, // in the order they come
    thuds:  []Burst, // to look at: they kill nobody
    fires:  []Jet, // these last
    jets:   []Jet,
    flames: []Jet,
    smokes: []Jet,
    glows:  []Jet,
    trails: []Jet,
    wreck:  []rail.Footprint, // in the model: x and z
}

Model :: struct {
    model:  glb.Model,
    broken: []bool, // a node each: under "broken"
    spots:  []Spot,
    solid:  []rail.Footprint,
    over:   []rail.Footprint,
    fires:  []Fire,
    trails: []Fire,
}

// What became of one.
State :: struct {
    armed: bool,
    blown: bool,
    spot:  int, // of the charge
    time:  f32, // seconds until it bursts; since then, once it is blown
    lit:   f32, // seconds since the plane beside it set it alight; 0: nothing did
}

// Reads a model. err is "" if it is a plane; temp allocated.
load :: proc(path: string) -> (p: Model, err: string) {
    m, e := glb.load(path, apart = true)
    if e != "" do return {}, e
    p, err = plane_make(m)
    if err != "" do destroy(&p)
    return
}

// Takes the model over, whatever comes of it.
plane_make :: proc(m: glb.Model) -> (p: Model, err: string) {
    p.model = m
    at := glb.rest(m, context.temp_allocator)

    whole, broken := glb.find(m, "whole"), glb.find(m, "broken")
    if whole < 0 || broken < 0 do return p, "no nodes \"whole\" and \"broken\""
    p.broken = make([]bool, len(m.nodes))
    for &b, i in p.broken {
        for up, steps := i, 0; up >= 0 && steps <= len(m.nodes); up, steps = m.nodes[up].parent, steps + 1 do b |= up == broken
    }

    spots := make([dynamic]Spot)
    for n, i in m.nodes do if strings.has_prefix(n.name, "charge_") {
        s := Spot{name = n.name[len("charge_"):], at = at[i][3].xyz}
        s.clip = glb.find_clip(m, fmt.tprintf("blast_%s", s.name))
        all, shots := bursts(m, at, "burst", s.name), bursts(m, at, "shot", s.name)
        for b in shots {
            b := b
            b.shot = true
            append(&all, b)
        }
        delete(shots)
        slice.sort_by(all[:], proc(a, b: Burst) -> bool {return a.after < b.after})
        s.bursts, s.thuds = all[:], bursts(m, at, "thud", s.name)[:]
        s.flames, s.smokes, s.glows = jets(m, "flame", s.name), jets(m, "smoke", s.name), jets(m, "glow", s.name)
        s.fires, s.jets, s.trails = jets(m, "fire", s.name), jets(m, "jet", s.name), jets(m, "trail", s.name)
        s.wreck = boxes(m, at, fmt.tprintf("wreck_%s", s.name))
        append(&spots, s)
        if s.clip < 0 && err == "" do err = fmt.tprintf("charge_%s without a clip blast_%s", s.name, s.name)
        if len(s.bursts) == 0 && err == "" do err = fmt.tprintf("charge_%s without a burst_%s_1 or shot_%s_1", s.name, s.name, s.name)
    }
    p.spots = spots[:]
    if len(p.spots) == 0 && err == "" do err = "nowhere to lay a charge (charge_<spot>)"

    p.solid, p.over = boxes(m, at, "solid"), boxes(m, at, "over")
    places_of :: proc(m: glb.Model, name: string) -> []Fire {
        out := make([dynamic]Fire)
        for k := 1; ; k += 1 {
            f := glb.find(m, fmt.tprintf("%s_%d", name, k))
            if f < 0 do break
            append(&out, Fire{f, m.nodes[f].pose.scale.x})
        }
        return out[:]
    }
    p.fires, p.trails = places_of(m, "fire"), places_of(m, "trail")
    return
}

destroy :: proc(p: ^Model) {
    for s in p.spots {
        delete(s.bursts)
        delete(s.thuds)
        delete(s.fires)
        delete(s.jets)
        delete(s.flames)
        delete(s.smokes)
        delete(s.glows)
        delete(s.trails)
        delete(s.wreck)
    }
    delete(p.spots)
    delete(p.solid)
    delete(p.over)
    delete(p.fires)
    delete(p.trails)
    delete(p.broken)
    glb.destroy(&p.model)
    p^ = {}
}

// A node's y, though its scale there is a time and may be 0.
way_of :: proc(place: Mat4) -> [3]f32 {
    return linalg.normalize0(linalg.cross(place[2].xyz, place[0].xyz))
}

@(private)
bursts :: proc(m: glb.Model, at: []Mat4, what, spot: string) -> [dynamic]Burst {
    out := make([dynamic]Burst)
    for k := 1; ; k += 1 {
        i := glb.find(m, fmt.tprintf("%s_%s_%d", what, spot, k))
        if i < 0 do break
        append(&out, Burst{at = at[i][3].xyz, size = m.nodes[i].pose.scale.x, after = m.nodes[i].pose.scale.y, way = way_of(at[i])})
    }
    return out
}

@(private)
jets :: proc(m: glb.Model, what, spot: string) -> []Jet {
    out := make([dynamic]Jet)
    for k := 1; ; k += 1 {
        i := glb.find(m, fmt.tprintf("%s_%s_%d", what, spot, k))
        if i < 0 do break
        s := m.nodes[i].pose.scale
        append(&out, Jet{i, s.x, s.y, s.z})
    }
    return out[:]
}

@(private)
boxes :: proc(m: glb.Model, at: []Mat4, name: string) -> []rail.Footprint {
    out := make([dynamic]rail.Footprint)
    for k := 1; ; k += 1 {
        i := glb.find(m, fmt.tprintf("%s_%d", name, k))
        if i < 0 do break
        half := m.nodes[i].pose.scale
        c, z := at[i][3], at[i][2]
        append(&out, rail.Footprint{{c.x, c.z}, linalg.normalize0([2]f32{z.x, z.z}), {half.z, half.x}, c.y, c.y + half.y})
    }
    return out[:]
}

// Where a plane stands: on the map at x, y, the floor there h high, its nose
// turned `facing` degrees from the map's +x towards its +y.
place :: proc(x, y, h, facing: f32) -> Mat4 {
    s, c := math.sincos(math.to_radians(facing))
    return Mat4{
        s, 0, c, x,
        0, 1, 0, h,
        -c, 0, s, y,
        0, 0, 0, 1,
    }
}

// A point of the model on the map: x, y and height.
on_map :: proc(at: Mat4, p: [3]f32) -> [3]f32 {
    return (at * [4]f32{p.x, p.y, p.z, 1}).xzy
}

// A box of the model on the map.
box_on_map :: proc(at: Mat4, f: rail.Footprint) -> rail.Footprint {
    c := at * [4]f32{f.centre.x, f.floor, f.centre.y, 1}
    d := at * [4]f32{f.along.x, 0, f.along.y, 0}
    return {{c.x, c.z}, {d.x, d.z}, f.half, c.y, c.y + f.top - f.floor}
}

// What of it is in the way now.
in_the_way :: proc(p: ^Model, s: State) -> []rail.Footprint {
    return p.spots[s.spot].wreck if s.blown else p.solid
}

// Every node's place in the world. The pieces lie as the blast left them.
places :: proc(p: ^Model, s: State, at: Mat4, out: []Mat4) {
    m := p.model
    poses := make([]glb.Pose, len(m.nodes), context.temp_allocator)
    for n, i in m.nodes do poses[i] = n.pose
    if s.blown do glb.clip_pose(m.clips[p.spots[s.spot].clip], s.time, poses)
    glb.places(m, poses, out)
    for &o in out do o = at * o
}

// Where one node was `time` seconds after the blast, in the world: for what it
// left behind it on its way. poses: as many as there are nodes, to work in.
place_then :: proc(p: ^Model, spot, node: int, time: f32, at: Mat4, poses: []glb.Pose) -> Mat4 {
    m := p.model
    for n, i in m.nodes do poses[i] = n.pose
    glb.clip_pose(m.clips[p.spots[spot].clip], time, poses)
    out := glb.pose_matrix(poses[node])
    for up, steps := m.nodes[node].parent, 0; up >= 0 && steps < len(m.nodes); up, steps = m.nodes[up].parent, steps + 1 do out = glb.pose_matrix(poses[up]) * out
    return at * out
}
