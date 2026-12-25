package planedraw

// Parked planes, their end and the fire after it, through owgpu, in metres: map
// x, height, map y. Apart from render/, so that tools and sandtable draw them as
// the game does.
//
// Fire and smoke are reckoned from the time since the blast, not kept, as the
// locomotive's steam is: the k-th puff of a fire was let out so many seconds
// ago, and is where it got to since. A frame at a time looks the same however
// it was come by.

import "core:math"
import "core:math/linalg"
import "core:slice"

import "../plane"
import "../rail"

import "../../owgpu/draw"
import "../../owgpu/glb"
import "../../owgpu/gpu"

Machine :: struct {
    parts:    []Part,
    textures: []draw.Solid_Texture, // one an image
}

@(private)
Part :: struct {
    mesh:   draw.Solid_Mesh,
    node:   int,
    colour: [4]f32,
    image:  int, // -1: none
    broken: bool,
}

// What the puffs are drawn with; one for all planes.
Effects :: struct {
    quad:  draw.Solid_Mesh,
    smoke: [LOOKS]draw.Solid_Texture, // billows, lit from above
    flame: [LOOKS][HEATS]draw.Solid_Texture, // burning fuel from soot to white hot: hot in its folds, dark on its bulges
    glow:  draw.Solid_Texture, // a soft round light
    ring:  draw.Solid_Texture, // the blast running over the ground
    spots: Spot_Looks, // spots.odin
}
@(private) LOOKS :: 3
@(private) HEATS :: 12

machine_make :: proc(g: ^gpu.Device, s: ^draw.Solid, p: ^plane.Model) -> (out: Machine) {
    m := p.model
    out.textures = make([]draw.Solid_Texture, len(m.images))
    for im, i in m.images do if len(im.texels) > 0 do out.textures[i] = draw.solid_texture(g, s, u32(im.w), u32(im.h), im.texels)
    out.parts = make([]Part, len(m.parts))
    for q, i in m.parts {
        mat := m.materials[q.material]
        out.parts[i] = {draw.solid_mesh(g, transmute([]draw.Solid_Vertex)q.vertices, q.indices), q.node, mat.colour, mat.image, p.broken[q.node]}
    }
    return
}
#assert(size_of(glb.Vertex) == size_of(draw.Solid_Vertex)) // field by field: raildraw/vehicles.odin

machine_destroy :: proc(m: ^Machine) {
    for &p in m.parts do draw.solid_mesh_free(&p.mesh)
    for &t in m.textures do draw.solid_texture_free(&t)
    delete(m.parts)
    delete(m.textures)
    m^ = {}
}

effects_make :: proc(g: ^gpu.Device, s: ^draw.Solid) -> (e: Effects) {
    N :: 256
    texels := make([][4]u8, N * N, context.temp_allocator)
    bulge, edge := make([]f32, N * N, context.temp_allocator), make([]f32, N * N, context.temp_allocator)
    at :: proc(x, y: int) -> ([2]f32, f32) {
        p := ([2]f32{f32(x), f32(y)} + 0.5) / (N / 2) - 1
        return p, linalg.length(p)
    }
    byte :: proc(v: f32) -> u8 {return u8(clamp(v, 0, 1) * 255 + 0.5)}
    for k in 0 ..< LOOKS {
        off := [2]f32{17.3, 5.1} * f32(k + 1)
        for y in 0 ..< N do for x in 0 ..< N { // smoke
            p, r := at(x, y)
            q := p * 2.0 + off
            q += {swirl(q * 1.3 + 31), swirl(q * 1.3 + 57)} * 0.22
            b := billows(q)
            a := clamp((1 - r - (1 - b) * 0.46) * 3.0, 0, 1)
            shade := 0.34 + 0.62 * b - p.y * 0.20
            texels[y * N + x] = {byte(shade), byte(shade), byte(shade), byte(a * a * (3 - 2 * a))}
        }
        e.smoke[k] = draw.solid_texture(g, s, N, N, texels)
        for y in 0 ..< N do for x in 0 ..< N { // flame
            p, r := at(x, y)
            q := p * 1.5 + off + 20
            q += ([2]f32{cloud(q * 1.3 + 5, 3), cloud(q * 1.3 + 31, 3)} - 0.5) * 0.35
            bulge[y * N + x] = bulges(q * 1.7)
            edge[y * N + x] = 1.10 - r - (1 - cloud(q * 1.6 + 47, 5)) * 0.72
        }
        for &t, h in e.flame[k] {
            heat := f32(h) / (HEATS - 1)
            for y in 0 ..< N do for x in 0 ..< N {
                p, r := at(x, y)
                i := y * N + x
                c := ember(heat * 1.22 + (0.60 - bulge[i]) * (0.55 + 1.15 * heat) - r * r * 0.24) * (0.95 - 0.07 * p.x - 0.10 * p.y)
                texels[i] = {byte(c.r), byte(c.g), byte(c.b), byte(smooth(0, 0.16 + 0.16 * (1 - heat), edge[i]))}
            }
            t = draw.solid_texture(g, s, N, N, texels)
        }
    }
    for y in 0 ..< N do for x in 0 ..< N {
        _, r := at(x, y)
        b := clamp(1 - r, 0, 1)
        texels[y * N + x] = {255, 255, 255, byte(b * b * (3 - 2 * b))}
    }
    e.glow = draw.solid_texture(g, s, N, N, texels)
    for y in 0 ..< N do for x in 0 ..< N {
        p, r := at(x, y)
        band := math.exp(-math.pow((r - 0.88) / 0.045, 2)) + 0.25 * smooth(0.25, 0.88, r) * (1 - smooth(0.88, 0.95, r))
        texels[y * N + x] = {255, 255, 255, byte(band * (0.75 + 0.5 * lumps(p * 6 + 20)))}
    }
    e.ring = draw.solid_texture(g, s, N, N, texels)
    e.spots = spot_looks_make(g, s)
    v: [4]draw.Solid_Vertex
    for &c, i in v {
        q := [2]f32{f32(i & 1) * 2 - 1, f32(i >> 1) * 2 - 1}
        c = {pos = {q.x, q.y, 0}, normal = {0, 0, 1}, uv = {q.x / 2 + 0.5, 0.5 - q.y / 2}, colour = 255}
    }
    e.quad = draw.solid_mesh(g, v[:], {0, 1, 3, 0, 3, 2})
    return
}

effects_destroy :: proc(e: ^Effects) {
    draw.solid_mesh_free(&e.quad)
    for &t in e.smoke do draw.solid_texture_free(&t)
    for &hot in e.flame do for &t in hot do draw.solid_texture_free(&t)
    draw.solid_texture_free(&e.glow)
    draw.solid_texture_free(&e.ring)
    spot_looks_destroy(&e.spots)
    e^ = {}
}

// The plane, or what is left of it. Call effects_add for the fire, after
// everything solid.
plane_add :: proc(s: ^draw.Solid, m: ^Machine, p: ^plane.Model, state: plane.State, at, view_projection: draw.Mat4, light: draw.Light) {
    places := make([]draw.Mat4, len(p.model.nodes), context.temp_allocator)
    plane.places(p, state, at, places)
    // it goes on burning: the paint browns, then blackens
    burnt := smooth(1, 30, state.time) if state.blown else 0
    soot := linalg.lerp([3]f32{1, 1, 1}, [3]f32{0.66, 0.58, 0.46}, burnt) * flash_on(p, state)
    // each burst lights it up, and what burns after it
    if state.blown do for b in p.spots[state.spot].bursts do if t := state.time - b.after; !b.shot && t >= 0 {
        soot += [3]f32{1.5, 0.95, 0.45} * b.size * math.exp(-t * 6) + [3]f32{0.30, 0.14, 0.03} * math.exp(-t * 0.9)
    }
    for q in m.parts {
        if q.broken != state.blown do continue
        texture := &m.textures[q.image] if q.image >= 0 else nil
        kind := draw.Solid_Kind.Blend if q.colour.a < 1 else .Two_Sided
        tint := fire_near(p, state, places, q.node, soot)
        draw.solid_add(s, q.mesh, view_projection, places[q.node], kind, light, q.colour * {tint.r, tint.g, tint.b, 1}, texture)
    }
}

// A box that is in the way, as lines; to look at.
box_lines :: proc(s: ^draw.Shapes, f: rail.Footprint) {
    side := [2]f32{-f.along.y, f.along.x} * f.half.y
    way := f.along * f.half.x
    corners := [4][2]f32{f.centre + way + side, f.centre + way - side, f.centre - way - side, f.centre - way + side}
    for a, i in corners {
        b := corners[(i + 1) % 4]
        for h in ([2]f32{f.floor + 0.05, f.top}) do draw.shape_line(s, {a.x, h, a.y}, {b.x, h, b.y}, {255, 230, 0, 255})
        draw.shape_line(s, {a.x, f.floor, a.y}, {a.x, f.top, a.y}, {255, 230, 0, 255})
    }
}

FIRE_LASTS :: f32(70) // seconds until it only smoulders
WIND :: [3]f32{0.75, 0, 0.35} // metres a second

Look :: enum {
    Puff,
    Smoke,
    Flame,
    Glow,
    Lick, // turned the way it points
}

Puff :: struct {
    at:     [3]f32,
    size:   f32, // half its width
    turn:   f32,
    colour: [4]f32,
    look:   Look,
    which:  int, // of its look's pictures
    heat:   f32, // of a flame: 1 white, 0 soot
    lean:   f32, // towards the camera, times its size
    tall:   f32, // that much higher than wide; 0: as high
    along:  [3]f32, // a lick's way
    long:   f32, // and how many times longer than wide it is
    front:  f32, // drawn as if so much nearer
    far:    f32, // along the view, for the order
}

// Everything that burns, smokes and flies. seed: a number a plane, so that two
// do not burn alike.
effects_add :: proc(s: ^draw.Solid, e: ^Effects, p: ^plane.Model, state: plane.State, at, view_projection: draw.Mat4, seed := 0) {
    if !state.blown && state.lit <= 0 do return
    flat :: proc(s: ^draw.Solid, e: ^Effects, vp: draw.Mat4, at: [3]f32, size, turn: f32, colour: [4]f32, texture: ^draw.Solid_Texture) {
        sn, cs := math.sincos(turn)
        m := draw.Mat4{size * cs, size * sn, 0, at.x, 0, 0, 1, at.y, size * sn, -size * cs, 0, at.z, 0, 0, 0, 1}
        draw.solid_add(s, e.quad, vp, m, .Blend, draw.FLAT, colour, texture)
    }
    floor := at[3].y
    spot := p.spots[state.spot]
    puffs, lights := make([dynamic]Puff, context.temp_allocator), make([dynamic]Puff, context.temp_allocator)

    if !state.blown { // caught fire from the plane beside it
        q := (at * [4]f32{spot.at.x, spot.at.y + 0.35, spot.at.z, 1}).xyz
        fire(&puffs, q, 0.30 + 0.50 * smooth(0, 3.5, state.lit), state.lit, seed * 100 + 90, FIRE_LASTS)
    } else {
        t := state.time
        for b, i in spot.bursts do if !b.shot && t > b.after {
            q := (at * [4]f32{b.at.x, 0, b.at.z, 1}).xyz
            u := t - b.after
            // the ground is black under it
            for k in 0 ..< 3 {
                r := chance(seed, i * 31 + k)
                flat(s, e, view_projection, {q.x + (r.x - 0.5) * 4, floor + 0.04 + 0.004 * f32(k + i * 3), q.z + (r.y - 0.5) * 4}, (2.8 + 1.8 * r.z) * b.size, r.x * 6, {0.10, 0.085, 0.07, 0.50 * smooth(0, 1.2, u)}, &e.smoke[k % LOOKS])
            }
            // the blast runs out over it
            if b.size > 0.7 && u < 0.55 do flat(s, e, view_projection, {q.x, floor + 0.12, q.z}, (1.5 + 30 * u) * math.pow(b.size, 0.4), f32(seed), {1, 0.98, 0.92, 0.50 * (1 - u / 0.55)}, &e.ring)
        }
        for b, i in spot.bursts do if !b.shot {
            q := (at * [4]f32{b.at.x, b.at.y, b.at.z, 1}).xyz
            blast(&puffs, s, q, b.size, t - b.after, floor, seed * 100 + i)
        }
        places := make([]draw.Mat4, len(p.model.nodes), context.temp_allocator)
        plane.places(p, state, at, places)
        for f, i in p.fires do fire(&puffs, places[f.node][3].xyz, f.size, t - 0.35, seed * 100 + 50 + i, FIRE_LASTS)
        trails(&puffs, p, state, at, seed)
        spot_add(&puffs, &lights, p, state, places, at, floor, seed)
    }
    for l, i in lights do flat(s, e, view_projection, {l.at.x, floor + 0.075 + 0.002 * f32(i), l.at.z}, l.size, 0, l.colour, &e.glow)
    puffs_add(s, e, puffs[:], view_projection)
}

// Draws puffs, the farthest first; it moves and sorts them. After everything solid.
puffs_add :: proc(s: ^draw.Solid, e: ^Effects, puffs: []Puff, view_projection: draw.Mat4) {
    // the picture's axes in the world: a puff faces the camera
    row :: proc(m: draw.Mat4, r: int) -> [3]f32 {return linalg.normalize([3]f32{m[r, 0], m[r, 1], m[r, 2]})}
    right, up, away := row(view_projection, 0), row(view_projection, 1), row(view_projection, 2)
    for &q in puffs {
        q.far = linalg.dot(q.at, away) - q.front
        // so that the ground does not cut it: in the game's straight view that
        // moves it nowhere else
        q.at -= away * q.size * q.lean
    }
    slice.sort_by(puffs, proc(a, b: Puff) -> bool {return a.far > b.far})
    for q in puffs {
        turn, tall := q.turn, q.tall if q.tall > 0 else 1
        if q.look == .Lick { // seen from the side as far as it can be: never shorter than wide
            seen := [2]f32{linalg.dot(q.along, right), linalg.dot(q.along, up)}
            turn, tall = math.atan2(-seen.x, seen.y), max(q.long * min(linalg.length(seen), 1), 1)
        }
        sn, cs := math.sincos(turn)
        x, y := (right * cs + up * sn) * q.size, (up * cs - right * sn) * q.size * tall
        z := -away
        m := draw.Mat4{x.x, y.x, z.x, q.at.x, x.y, y.y, z.y, q.at.y, x.z, y.z, z.z, q.at.z, 0, 0, 0, 1}
        texture := &e.glow
        #partial switch q.look {
        case .Puff:  texture = &e.spots.puff
        case .Lick:  texture = &e.spots.lick
        case .Smoke: texture = &e.smoke[q.which % LOOKS]
        case .Flame: texture = &e.flame[q.which % LOOKS][clamp(int(q.heat * (HEATS - 1) + 0.5), 0, HEATS - 1)]
        }
        draw.solid_add(s, e.quad, view_projection, m, .Blend, draw.FLAT, q.colour, texture)
    }
}

// A charge that went off t seconds ago, and what it threw about.
blast :: proc(out: ^[dynamic]Puff, s: ^draw.Shapes, at: [3]f32, size, t, floor: f32, seed: int) {
    burst(out, s, at, size, t, floor, seed)
    shards(s, at, size, t, floor, seed)
    streamers(out, at, size, t, floor, seed)
}

@(private)
burst :: proc(out: ^[dynamic]Puff, s: ^draw.Shapes, at: [3]f32, size, t, floor: f32, seed: int) {
    if t < 0 || t > 12 do return
    scale := math.pow(size, 0.6)
    // the flash blinds: nobody sees the plane give way to its pieces
    if t < 0.17 do for wide in ([2]f32{0.62, 1}) {
        append(out, Puff{at = at + {0, 0.5, 0}, size = (10 + 60 * t) * scale * wide, colour = {1.0, 0.965, 0.87, min(1.9 * (1 - t / 0.17), 1)}, look = .Glow, lean = 1})
    }
    // light on the ground and the smoke
    if t < 1.3 do append(out, Puff{at = at + {0, 1.5, 0}, size = 10 * scale, colour = {1.2, 0.66, 0.26, 0.34 * (1 - t / 1.3)}, look = .Glow, lean = 1})

    // the fireball: every billow burns out from the top down, and goes on as smoke
    for k in 0 ..< int(30 * scale) {
        r, q := chance(seed, k), chance(seed, k + 500)
        age := t - 0.16 * r.z * r.z
        if age <= 0 do continue
        turn := math.TAU * r.x
        way := linalg.normalize([3]f32{math.cos(turn), 0.10 + 1.7 * q.x, math.sin(turn)})
        far := (0.8 + 2.7 * r.y) * scale * (1 - math.exp(-5.5 * age))
        climb := (1.9 + 1.5 * q.y + 1.0 * way.y) * scale
        where_ := at + way * far + {0, climb * (age - 0.035 * age * age), 0} + WIND * (0.5 * age + 0.05 * age * age)
        width := (0.45 + 0.55 * q.x + (0.7 + 0.7 * q.z) * (1 - math.exp(-2.4 * age)) + 0.30 * age) * scale
        burnt := age / ((1.25 + 1.35 * q.z) * (1.25 - 0.55 * way.y) * scale)
        spin := (r.x - 0.5) * 1.3 + (q.x - 0.5) * 0.5 * age
        if a := smooth(0.22, 0.75, burnt) * (1 - smooth(5.5 + 3 * r.x, 9 + 3 * r.x, age)); a > 0.01 {
            warm := 1 - smooth(0.5, 1.5, burnt)
            old := smooth(3, 10, age) * 0.13
            append(out, Puff{at = where_, size = width * 1.06, turn = spin, look = .Smoke, which = k, lean = 0.5,
                colour = {0.16 + old + 0.34 * warm, 0.145 + old + 0.09 * warm, 0.14 + old + 0.02 * warm, 0.93 * a}})
        }
        if a := 1 - smooth(0.50, 1.05, burnt); a > 0.01 {
            cool := smooth(0.15, 0.95, burnt)
            append(out, Puff{at = where_ + {0, 0.02, 0}, size = width, turn = spin + f32(k), look = .Flame, which = k, lean = 0.52,
                heat = 0.80 - 0.60 * cool, colour = {1, 1, 1, a * smooth(0, 0.04, age)}})
        }
    }
    // dust: driven out along the ground, and hanging there
    if t < 9 do for k in 0 ..< int(30 * scale) {
        r := chance(seed, k + 900)
        turn := math.TAU * (f32(k) + r.x) / (30 * scale)
        far := (0.6 + (3 + 8.5 * math.sqrt(r.y)) * (1 - math.exp(-3.2 * t))) * scale
        append(out, Puff{
            at     = {at.x + math.cos(turn) * far, floor + 0.35 + 0.22 * t * r.z, at.z + math.sin(turn) * far} + WIND * 0.35 * t,
            size   = (1.6 + 3.0 * (1 - math.exp(-1.6 * t)) + 0.20 * t) * scale,
            colour = {0.74, 0.68, 0.57, (0.13 + 0.38 * math.exp(-1.5 * t)) * smooth(0, 0.10, t) * (1 - smooth(3, 9, t))},
            look = .Glow, lean = 1,
        })
    }
    // sparks: lines along the way they fly
    if t < 2.2 do for k in 0 ..< int(40 * scale) {
        r, q := chance(seed, k + 1300), chance(seed, k + 1700)
        life := 0.5 + 1.7 * q.x
        if t >= life do continue
        v := toss(r, 4, 13, 5, 13)
        a, b := at + fly(v, t), at + fly(v, max(t - 0.05, 0))
        if a.y > floor do draw.shape_line(s, a, b, {255, u8(215 - 120 * t / life), 95, u8(255 * (1 - t / life))})
    }
}

// Three numbers as a throw: outwards, and up.
@(private)
toss :: proc(r: [3]f32, out_lo, out_more, up_lo, up_more: f32) -> [3]f32 {
    turn, far := math.TAU * r.x, out_lo + out_more * r.y
    return {math.cos(turn) * far, up_lo + up_more * r.z, math.sin(turn) * far}
}

@(private)
fly :: proc(v: [3]f32, t: f32) -> [3]f32 {return v * t + {0, -4.905 * t * t, 0}}

// When something thrown from so high is down.
@(private)
lands :: proc(v: [3]f32, high: f32) -> f32 {return (v.y + math.sqrt(v.y * v.y + 2 * 9.81 * max(high, 0))) / 9.81}

// Bits of metal, too small to be pieces of the model: they fly, tumble and lie.
@(private)
shards :: proc(s: ^draw.Shapes, at: [3]f32, size, t, floor: f32, seed: int) {
    if t < 0 do return
    TINTS := [?][4]u8{{30, 28, 25, 255}, {47, 45, 40, 255}, {92, 93, 88, 255}, {24, 22, 20, 255}, {66, 66, 56, 255}}
    for k in 0 ..< int(95 * math.pow(size, 0.6)) {
        r, q, w := chance(seed, k + 2100), chance(seed, k + 2700), chance(seed, k + 3300)
        v := toss(r, 1.5, 9.5 * math.sqrt(size), 3, 11)
        down := lands(v, at.y - floor)
        u := min(t, down)
        c := at + fly(v, u)
        if t > down { // it slides a little
            slide := 0.16 * (1 - math.exp(-5 * (t - down)))
            c += {v.x * slide, 0, v.z * slide}
            c.y = floor + 0.05
        }
        spin := q.x * 6 + (8 + 14 * q.y) * u
        axis := linalg.normalize([3]f32{w.x - 0.5, w.y - 0.5, w.z - 0.5} + {0.01, 0, 0})
        turn := linalg.quaternion_angle_axis_f32(spin, axis)
        // a bent strip, no two alike
        long, wide := 0.03 + 0.17 * q.z * q.z * q.z, 0.02 + 0.07 * w.y * q.z
        corner := [4][3]f32{{-long, 0, -wide}, {-long * w.x, 0.6 * wide, wide * 1.3}, {long * 0.9, -0.5 * wide, wide * w.z}, {long * (0.4 + 0.6 * w.z), 0.4 * wide, -wide}}
        for &o in corner {
            o = linalg.mul(turn, o)
            if t > down do o.y = 0.25 * abs(o.y)
            o += c
        }
        tint := TINTS[k % len(TINTS)]
        draw.shape_triangle(s, corner[0], corner[1], corner[2], tint)
        draw.shape_triangle(s, corner[0], corner[2], corner[3], tint)
    }
}

// Burning fuel thrown out in arcs, its smoke behind it; it burns on where it falls.
@(private)
streamers :: proc(out: ^[dynamic]Puff, at: [3]f32, size, t, floor: f32, seed: int) {
    if t < 0 || t > 26 do return
    n := int(8 * size) if size > 1 else 3
    for k in 0 ..< n {
        r, q := chance(seed, k + 4100), chance(seed, k + 4500)
        r.x = (f32(k) + 0.7 * r.x) / f32(n) // all round
        v := toss(r, 2.6, 4.6, 5.0, 4.5) * math.pow(size, 0.35)
        down := lands(v, at.y - floor)
        burns := min(down, 1.0 + 0.9 * q.x)
        for j in 0 ..< 9 {
            u := t - f32(j) * 0.040
            if u <= 0.10 || u >= burns do continue
            c := chance(seed, k * 40 + j + 5000)
            append(out, Puff{at = at + fly(v, u) + ([3]f32{c.x, c.y, c.z} - 0.5) * 0.25, size = (0.52 - 0.036 * f32(j)) * size * (1 - 0.35 * u / burns), turn = c.x * 6 + t * 3,
                heat = 0.74 - 0.045 * f32(j), colour = {1, 1, 1, 0.95 * (1 - f32(j) / 11)}, look = .Flame, which = j + k, lean = 0.6})
        }
        GAP :: f32(0.040)
        for j in 1 ..< int(burns / GAP) {
            born := f32(j) * GAP
            age := t - born
            life := 1.9 + 1.3 * q.y
            if age <= 0.05 || age >= life do continue
            c := chance(seed, k * 60 + j + 6000)
            grey := 0.17 + 0.10 * age
            append(out, Puff{at = at + fly(v, born) + {(c.x - 0.5) * 0.3, 0.30 * age, (c.z - 0.5) * 0.3} + WIND * 0.6 * age, size = (0.34 + 0.14 * c.y + 0.36 * age) * math.sqrt(size), turn = c.y * 6,
                colour = {grey, grey * 0.96, grey * 0.93, 0.50 * smooth(0, 0.15, age) * math.pow(1 - age / life, 1.3)}, look = .Smoke, which = j, lean = 0.6})
        }
        if down <= burns + 0.3 {
            p := at + fly(v, down)
            fire(out, {p.x, floor + 0.05, p.z}, 0.22 + 0.16 * q.z, t - down, seed + 7000 + k * 10, 8 + 14 * q.y)
        }
    }
}

// Smoke, and flames at first, off the pieces that fly.
@(private)
trails :: proc(out: ^[dynamic]Puff, p: ^plane.Model, state: plane.State, at: draw.Mat4, seed: int) {
    GAP :: f32(0.035)
    LIFE :: f32(2.7)
    if state.time > 7 || len(p.trails) == 0 do return
    first := max(int((state.time - LIFE) / GAP), 1)
    last := int(state.time / GAP)
    was, now := make([]draw.Mat4, len(p.model.nodes), context.temp_allocator), make([]draw.Mat4, len(p.model.nodes), context.temp_allocator)
    then := state
    then.time = f32(first - 1) * GAP
    plane.places(p, then, at, was)
    for j in first ..= last {
        then.time = f32(j) * GAP
        plane.places(p, then, at, now)
        age := state.time - then.time
        for f, i in p.trails {
            a, b := was[f.node][3].xyz, now[f.node][3].xyz
            if linalg.length(b - a) < 3.2 * GAP || then.time > 4 do continue
            c := chance(seed * 100 + i, j + 8000)
            grey := 0.20 + 0.10 * age
            append(out, Puff{at = b + {(c.x - 0.5) * 0.2, 0.28 * age, (c.z - 0.5) * 0.2} + WIND * 0.6 * age, size = f.size * (0.34 + 0.16 * c.y + 0.36 * age), turn = c.y * 6,
                colour = {grey, grey * 0.97, grey * 0.95, 0.40 * smooth(0, 0.12, age) * math.pow(1 - age / LIFE, 1.3)}, look = .Smoke, which = j, lean = 0.5})
            if age < 0.30 && then.time < 1.3 do append(out, Puff{at = b, size = f.size * 0.36 * (1 - age / 0.45), turn = c.x * 6, heat = 0.70 - age, colour = {1, 1, 1, 0.9 * (1 - then.time / 1.3)}, look = .Flame, which = j, lean = 0.55})
        }
        was, now = now, was
    }
}

// Burning fuel at a place: flames, and black smoke over them.
@(private)
fire :: proc(out: ^[dynamic]Puff, at: [3]f32, size, t: f32, seed: int, lasts: f32) {
    if t < 0 do return
    strength :: proc(t, lasts: f32) -> f32 {return smooth(0, 0.6, t) * (1 - (0.90 if lasts >= FIRE_LASTS else 1) * smooth(lasts * 0.45, lasts, t))}
    if t > lasts + 9 && lasts < FIRE_LASTS do return
    // out of a fire every `gap` seconds; k counts them from the start
    FLAME_GAP :: f32(0.075)
    for k := int(t / FLAME_GAP); k >= 0; k -= 1 {
        born := f32(k) * FLAME_GAP
        age := t - born
        if age > 1.1 do break
        r := chance(seed, k)
        life := 0.45 + 0.6 * r.x
        now := strength(born, lasts)
        if age >= life || r.z > now + 0.12 do continue
        u := age / life
        cool := smooth(0.35, 1, u)
        append(out, Puff{
            at     = at + {(r.y - 0.5) * 1.5 * size, 0.12 + (1.7 + 1.5 * r.x) * age * size, (r.z - 0.5) * 1.5 * size} + WIND * age,
            size   = size * (0.62 + 0.40 * r.y) * (1 - 0.72 * u) * (0.4 + 0.6 * now),
            turn   = (r.y - 0.5) * 1.0,
            tall   = 1.35 + 0.9 * u,
            heat   = 0.78 - 0.08 * u - 0.34 * cool,
            colour = {1, 1, 1, 0.90 * (1 - u * u) * smooth(0, 0.10, age)},
            look = .Flame, which = k, lean = 0.9,
        })
    }
    append(out, Puff{at = at + {0, 0.6, 0}, size = 2.6 * size, colour = {1.2, 0.58, 0.18, 0.30 * strength(t, lasts) * (0.82 + 0.18 * math.sin(t * 23 + f32(seed)))}, look = .Glow, lean = 1})
    big := size > 0.5
    SMOKE_GAP := f32(0.17) if big else 0.12
    for k := int(t / SMOKE_GAP); k >= 0; k -= 1 {
        born := f32(k) * SMOKE_GAP
        age := t - born
        if age > 9 do break
        r := chance(seed, k + 7000)
        life := (6 + 3 * r.x) if big else (1.6 + 1.2 * r.x)
        if age >= life do continue
        u := age / life
        now := strength(born, lasts)
        grey := 0.15 + 0.17 * u + 0.30 * (1 - now)
        climb := (2.7 * age - 0.085 * age * age) * (1 if big else 0.55)
        append(out, Puff{
            at     = at + {(r.y - 0.5) * 0.7 * size, 0.95 * size + climb * (0.65 + 0.35 * now), (r.z - 0.5) * 0.7 * size} + WIND * (age + 0.10 * age * age),
            size   = size * ((0.42 + 0.40 * age) if big else (0.60 + 0.95 * age)) * (0.55 + 0.45 * now),
            turn   = (r.y - 0.5) * 2 + (r.x - 0.5) * 0.5 * age,
            colour = {grey, grey * 0.96, grey * 0.94, (0.28 + 0.42 * now) * (1 if big else 0.38) * smooth(0, 0.45, age) * math.pow(1 - u, 0.8)},
            look = .Smoke, which = k, lean = 0.9,
        })
    }
}

smooth :: proc(a, b, x: f32) -> f32 {
    t := clamp((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)
}

// Three numbers from 0 to 1, the same for the same k.
chance :: proc(seed, k: int) -> (out: [3]f32) {
    h := u32(seed) * 0x9E3779B1 + u32(k) * 0x85EBCA77 + 0x2545F491
    for &o in out {
        h ~= h >> 15
        h *= 0x2C1B3C6D
        h ~= h >> 12
        h *= 0x297A2D39
        h ~= h >> 15
        o = f32(h & 0xFFFFFF) / f32(0x1000000)
    }
    return
}

@(private)
lumps :: proc(p: [2]f32) -> f32 {
    i := [2]f32{math.floor(p.x), math.floor(p.y)}
    f := p - i
    f = f * f * (3 - 2 * f)
    at :: proc(x, y: f32) -> f32 {return chance(int(x) + 40, int(y) + 40).x}
    return linalg.lerp(linalg.lerp(at(i.x, i.y), at(i.x + 1, i.y), f.x), linalg.lerp(at(i.x, i.y + 1), at(i.x + 1, i.y + 1), f.x), f.y)
}

// Smooth noise around 0 without a grid to be seen, about -1 to 1.
@(private)
swirl :: proc(p: [2]f32) -> f32 {
    i := [2]f32{math.floor(p.x), math.floor(p.y)}
    f := p - i
    w := f * f * f * (f * (f * 6 - 15) + 10)
    slope :: proc(i: [2]f32, x, y: f32, f: [2]f32) -> f32 {
        a := chance(int(i.x + x) + 400, int(i.y + y) + 400).x * math.TAU
        return math.cos(a) * (f.x - x) + math.sin(a) * (f.y - y)
    }
    return 1.5 * linalg.lerp(linalg.lerp(slope(i, 0, 0, f), slope(i, 1, 0, f), w.x), linalg.lerp(slope(i, 0, 1, f), slope(i, 1, 1, f), w.x), w.y)
}

// Rounded heaps with sharp creases between them, 0 to 1.
@(private)
billows :: proc(p: [2]f32, octaves := 5, finer := f32(0.62)) -> (b: f32) {
    q, amp, all := p, f32(1), f32(0)
    for _ in 0 ..< octaves {
        b += amp * min(1.7 * abs(swirl(q)), 1)
        all += amp
        amp *= finer
        q = {q.x * 1.62 - q.y * 1.21, q.x * 1.21 + q.y * 1.62} + 13.7
    }
    return min(1.35 * b / all, 1)
}

// Lumps on lumps, 0 to 1.
@(private)
cloud :: proc(p: [2]f32, octaves: int) -> f32 {
    v, sum, a, at := f32(0), f32(0), f32(1), p
    for _ in 0 ..< octaves {
        v += a * lumps(at)
        sum += a
        a, at = a * 0.52, at * 2.03 + 7.7
    }
    return v / sum
}

// 1 along ridges that wind between round hollows.
@(private)
bulges :: proc(p: [2]f32) -> f32 {
    v, sum, a, at := f32(0), f32(0), f32(1), p
    for _ in 0 ..< 5 {
        v += a * (1 - abs(2 * lumps(at) - 1))
        sum += a
        a, at = a * 0.55, at * 2.07 + 3.1
    }
    return v / sum
}

// The colour of burning fuel by its heat: 0 soot, 1 nearly white.
@(private)
ember :: proc(heat: f32) -> [3]f32 {
    C := [?][4]f32{ // heat, red, green, blue
        {0.00, 0.050, 0.043, 0.040}, {0.16, 0.110, 0.068, 0.054}, {0.30, 0.330, 0.085, 0.040}, {0.46, 0.780, 0.230, 0.045},
        {0.64, 1.000, 0.500, 0.095}, {0.82, 1.000, 0.780, 0.270}, {1.00, 1.000, 0.930, 0.560}, {1.20, 1.000, 0.985, 0.860},
    }
    if heat <= 0 do return C[0].yzw
    for k in 1 ..< len(C) do if heat <= C[k].x do return linalg.lerp(C[k - 1], C[k], (heat - C[k - 1].x) / (C[k].x - C[k - 1].x)).yzw
    return C[len(C) - 1].yzw
}
