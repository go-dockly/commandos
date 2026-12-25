package wreckdraw

// A wreck through owgpu, in metres: map x, height, map y. The cars as raildraw
// has them; a bridge of lattice girders, to stand in until there is a model of
// one; and dust, steam and spray.
//
// As in planedraw a puff is reckoned from when and where it began. Those that
// come off something moving begin along its way, which record() keeps.

import "core:math"
import "core:math/linalg"

import "../planedraw"
import "../rail"
import "../raildraw"
import "../wreck"

import "../../owgpu/draw"
import "../../owgpu/gpu"

RUST  :: [4]u8{112, 84, 70, 255}
DARK  :: [4]u8{84, 66, 58, 255}

// The bridge's bodies on the GPU, one mesh each, and where the boiler was.
Scene :: struct {
    meshes: map[int]Shape, // a body each
    way:    [dynamic][3]f32, // of the engine, WAY seconds apart
}

@(private)
Shape :: struct {
    mesh: draw.Solid_Mesh,
    size: [2][3]f32, // of the body it was made for: a blast shortens spans
}

WAY :: f32(1.0 / 30)

destroy :: proc(c: ^Scene) {
    for _, &m in c.meshes do draw.solid_mesh_free(&m.mesh)
    delete(c.meshes)
    delete(c.way)
    c^ = {}
}

// Call it after every update of the wreck.
record :: proc(c: ^Scene, w: ^wreck.Wreck) {
    for f32(len(c.way)) * WAY <= w.time do append(&c.way, w.bodies[0].pos)
}

// The spans and what stands of the piers, each where it is now.
bridge_add :: proc(g: ^gpu.Device, s: ^draw.Solid, c: ^Scene, w: ^wreck.Wreck, view_projection: draw.Mat4, light: draw.Light) {
    for &b, i in w.bodies do if (b.kind == .Span || b.kind == .Pier) && !b.gone {
        size := [2][3]f32{b.lo, b.hi}
        if had, ok := c.meshes[i]; !ok || had.size != size {
            if ok do draw.solid_mesh_free(&had.mesh)
            c.meshes[i] = {girder(g, b.lo, b.hi, b.kind == .Span), size}
        }
        m := c.meshes[i]
        draw.solid_add(s, m.mesh, view_projection, wreck.body_matrix(&b), .Two_Sided, light)
    }
}

// A box of lattice: posts at its edges, crosses in its sides. rails: a deck and
// the track on it.
@(private)
girder :: proc(g: ^gpu.Device, lo, hi: [3]f32, rails: bool) -> draw.Solid_Mesh {
    s: draw.Shapes
    defer draw.shapes_destroy(&s)
    size := hi - lo
    long := 2 if rails else 1 // the axis its bays follow
    bays := max(int(math.round(size[long] / (2.6 if rails else 2.2))), 1)
    u, v := (long + 1) % 3, (long + 2) % 3
    at :: proc(lo, size: [3]f32, long, u, v: int, along, a, b: f32) -> (p: [3]f32) {
        p[long], p[u], p[v] = lo[long] + size[long] * along, lo[u] + size[u] * a, lo[v] + size[v] * b
        return
    }
    for a in ([]f32{0, 1}) do for b in ([]f32{0, 1}) do draw.shape_cylinder(&s, at(lo, size, long, u, v, 0, a, b), at(lo, size, long, u, v, 1, a, b), 0.17, 6, RUST)
    corners := [5][2]f32{{0, 0}, {1, 0}, {1, 1}, {0, 1}, {0, 0}}
    for k in 0 ..= bays {
        t := f32(k) / f32(bays)
        for e in 0 ..< 4 {
            a, b := corners[e], corners[e + 1]
            draw.shape_cylinder(&s, at(lo, size, long, u, v, t, a.x, a.y), at(lo, size, long, u, v, t, b.x, b.y), 0.10, 5, RUST)
            if k == bays do continue
            n := f32(k + 1) / f32(bays)
            draw.shape_cylinder(&s, at(lo, size, long, u, v, t, a.x, a.y), at(lo, size, long, u, v, n, b.x, b.y), 0.08, 4, DARK)
            draw.shape_cylinder(&s, at(lo, size, long, u, v, t, b.x, b.y), at(lo, size, long, u, v, n, a.x, a.y), 0.08, 4, DARK)
        }
    }
    if rails {
        draw.shape_box(&s, {(lo.x + hi.x) / 2, hi.y - 0.06, (lo.z + hi.z) / 2}, {size.x, 0.12, size.z}, {104, 88, 72, 255})
        for n in 0 ..< int(size.z / 0.65) do draw.shape_box(&s, {0, hi.y + 0.04, lo.z + 0.32 + 0.65 * f32(n)}, {2.6, 0.12, 0.26}, {74, 58, 46, 255})
        for x in ([]f32{-0.75, 0.75}) do draw.shape_box(&s, {x, hi.y + 0.17, (lo.z + hi.z) / 2}, {0.08, 0.16, size.z}, {136, 130, 124, 255})
    }
    return draw.solid_mesh(g, s.opaque[:])
}

train_add :: proc(s: ^draw.Solid, w: ^wreck.Wreck, machines: map[^rail.Vehicle]raildraw.Machine, view_projection: draw.Mat4, light: draw.Light) {
    for c, i in w.cars {
        m, ok := machines[c.vehicle]
        if !ok do continue
        places := make([]draw.Mat4, len(c.vehicle.model.nodes), context.temp_allocator)
        wreck.car_places(w, i, places)
        raildraw.machine_add(s, &m, view_projection, places, light)
    }
}

// The charge, dust or spray at every blow, and the boiler's steam. water: how
// high it stands; charge: where one went off as the wreck began.
effects_add :: proc(s: ^draw.Solid, e: ^planedraw.Effects, c: ^Scene, w: ^wreck.Wreck, charge: Maybe([3]f32), water: f32, view_projection: draw.Mat4) {
    puffs := make([dynamic]planedraw.Puff, context.temp_allocator)
    if at, ok := charge.?; ok do planedraw.blast(&puffs, s, at, 2.2, w.time, at.y - 2.5, 77)
    for h, i in w.hits do blow(&puffs, h, w.time - h.time, h.at.y < water + 1, i)
    if w.cars[0].vehicle.driver > 0 && w.bodies[0].hit > wreck.LOSES_PARTS {
        // it burst at the first blow that was hard enough
        for h in w.hits do if h.body == 0 && h.speed > wreck.LOSES_PARTS {
            steam(&puffs, c, w.time, h.time)
            break
        }
    }
    planedraw.puffs_add(s, e, puffs[:], view_projection)
}

// What a blow throws up: earth, or water. By its weight and its speed.
@(private)
blow :: proc(out: ^[dynamic]planedraw.Puff, h: wreck.Hit, t: f32, wet: bool, seed: int) {
    LASTS :: f32(7)
    if t < 0 || t > LASTS do return
    size := clamp(math.pow(h.mass, 0.30) * math.pow(h.speed, 0.7) * 0.17, 0.25, 4.5)
    count := int(clamp(6 * size, 4, 26))
    for k in 0 ..< count {
        r, q := planedraw.chance(seed + 300, k), planedraw.chance(seed + 300, k + 400)
        life := (1.4 + 1.2 * r.z) if wet else LASTS * (0.45 + 0.55 * r.z)
        u := t / life
        if u >= 1 do continue
        turn := math.TAU * (f32(k) + r.x) / f32(count)
        far := size * (0.4 + 1.5 * r.y) * (1 - math.exp(-2.4 * t))
        high := size * (2.2 + 3.2 * q.x) * t - 4.9 * t * t if wet else size * (0.3 + 0.9 * q.x) * (1 - math.exp(-1.3 * t)) + 0.25 * t
        fade := (1 - u) * (1 - u)
        append(out, planedraw.Puff{
            at     = h.at + {math.cos(turn) * far, max(high, 0) + 0.2 * size, math.sin(turn) * far} + (0 if wet else planedraw.WIND * t * 0.5),
            size   = size * (0.35 + 0.5 * q.y) * (0.5 + 1.3 * (1 - math.exp(-1.5 * t))),
            turn   = q.z * 6 + (r.x - 0.5) * 0.6 * t,
            look   = .Smoke, which = k, lean = 1,
            colour = {0.86, 0.92, 0.95, 0.65 * fade} if wet else {0.63, 0.56, 0.45, 0.55 * fade * planedraw.smooth(0, 0.08, t)},
        })
    }
}

// A burst boiler: all of its steam in some seconds, thick at first.
@(private)
steam :: proc(out: ^[dynamic]planedraw.Puff, c: ^Scene, now, since: f32) {
    GAP :: f32(0.045)
    LASTS :: f32(9)
    for k := int(min(now - since, LASTS) / GAP); k >= 0; k -= 1 {
        born := f32(k) * GAP
        age := now - since - born
        life := f32(3.2)
        if age >= life do break
        r, q := planedraw.chance(911, k), planedraw.chance(912, k)
        left := 1 - born / LASTS
        u := age / life
        from := c.way[clamp(int((since + born) / WAY), 0, len(c.way) - 1)]
        way := linalg.normalize0([3]f32{r.x - 0.5, 0.35 + 0.5 * r.y, r.z - 0.5})
        append(out, planedraw.Puff{
            at     = from + way * (1 + 9 * left * (1 - math.exp(-1.6 * age))) + {0, 1.3 * age, 0} + planedraw.WIND * age,
            size   = (0.7 + 0.8 * q.x + 2.2 * u) * (0.45 + 0.55 * left),
            turn   = q.y * 6 + (q.z - 0.5) * age,
            look   = .Smoke, which = k, lean = 1,
            colour = {0.95, 0.95, 0.94, 0.62 * left * (1 - u) * (1 - u) * planedraw.smooth(0, 0.1, age)},
        })
    }
}
