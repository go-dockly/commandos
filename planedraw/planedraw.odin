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
    quad: draw.Solid_Mesh,
    puff: draw.Solid_Texture, // a ragged ball of smoke, lit from above
    glow: draw.Solid_Texture, // a soft round light
}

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
    puff, glow := make([][4]u8, N * N, context.temp_allocator), make([][4]u8, N * N, context.temp_allocator)
    for y in 0 ..< N do for x in 0 ..< N {
        p := ([2]f32{f32(x), f32(y)} + 0.5) / (N / 2) - 1
        r := linalg.length(p)
        rag := lumps(p * 2.3 + 7) * 0.6 + lumps(p * 5.1 + 3) * 0.4
        a := clamp((1 - r - (1 - rag) * 0.42) * 3.2, 0, 1)
        shade := clamp(0.80 - p.y * 0.20 + (rag - 0.5) * 0.45, 0, 1)
        puff[y * N + x] = {u8(shade * 255), u8(shade * 255), u8(shade * 255), u8(a * a * (3 - 2 * a) * 255)}
        b := clamp(1 - r, 0, 1)
        glow[y * N + x] = {255, 255, 255, u8(b * b * 255)}
    }
    e.puff, e.glow = draw.solid_texture(g, s, N, N, puff), draw.solid_texture(g, s, N, N, glow)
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
    draw.solid_texture_free(&e.puff)
    draw.solid_texture_free(&e.glow)
    e^ = {}
}

// The plane, or what is left of it. Call effects_add for the fire, after
// everything solid.
plane_add :: proc(s: ^draw.Solid, m: ^Machine, p: ^plane.Model, state: plane.State, at, view_projection: draw.Mat4, light: draw.Light) {
    places := make([]draw.Mat4, len(p.model.nodes), context.temp_allocator)
    plane.places(p, state, at, places)
    soot := 1 - 0.35 * smooth(2, 25, state.time) if state.blown else 1 // it goes on burning
    for q in m.parts {
        if q.broken != state.blown do continue
        texture := &m.textures[q.image] if q.image >= 0 else nil
        kind := draw.Solid_Kind.Blend if q.colour.a < 1 else .Two_Sided
        draw.solid_add(s, q.mesh, view_projection, places[q.node], kind, light, q.colour * {soot, soot, soot, 1}, texture)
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
@(private) WIND :: [3]f32{0.75, 0, 0.35} // metres a second

@(private)
Puff :: struct {
    at:     [3]f32,
    size:   f32, // half its width
    turn:   f32,
    colour: [4]f32,
    glow:   bool,
    far:    f32, // along the view, for the order
}

// The bursts, the burning fuel, the smoke over it, dust and sparks. seed: a
// number a plane, so that two do not burn alike.
effects_add :: proc(s: ^draw.Solid, e: ^Effects, p: ^plane.Model, state: plane.State, at, view_projection: draw.Mat4, seed := 0) {
    if !state.blown do return
    // the picture's axes in the world: a puff faces the camera
    row :: proc(m: draw.Mat4, r: int) -> [3]f32 {return linalg.normalize([3]f32{m[r, 0], m[r, 1], m[r, 2]})}
    right, up, away := row(view_projection, 0), row(view_projection, 1), row(view_projection, 2)

    // the ground is black under it: flat, just above the floor
    spot := p.spots[state.spot]
    scorch :: proc(s: ^draw.Solid, e: ^Effects, vp: draw.Mat4, at: [3]f32, size, turn, alpha: f32) {
        sn, cs := math.sincos(turn)
        m := draw.Mat4{size * cs, size * sn, 0, at.x, 0, 0, 1, at.y, size * sn, -size * cs, 0, at.z, 0, 0, 0, 1}
        draw.solid_add(s, e.quad, vp, m, .Blend, draw.FLAT, {0.07, 0.06, 0.05, alpha}, &e.puff)
    }
    floor := at[3].y
    for b, i in spot.bursts do if state.time > b.after {
        q := (at * [4]f32{b.at.x, 0, b.at.z, 1}).xyz
        a := smooth(0, 1.2, state.time - b.after)
        for k in 0 ..< 3 {
            r := chance(seed, i * 31 + k)
            scorch(s, e, view_projection, {q.x + (r.x - 0.5) * 4, floor + 0.04 + 0.004 * f32(k + i * 3), q.z + (r.y - 0.5) * 4}, (3.6 + 2 * r.z) * b.size, r.x * 6, 0.62 * a)
        }
    }

    puffs := make([dynamic]Puff, context.temp_allocator)
    for b, i in spot.bursts do burst(&puffs, s, (at * [4]f32{b.at.x, b.at.y, b.at.z, 1}).xyz, b.size, state.time - b.after, floor, seed * 100 + i)
    places := make([]draw.Mat4, len(p.model.nodes), context.temp_allocator)
    plane.places(p, state, at, places)
    for f, i in p.fires do fire(&puffs, places[f.node][3].xyz, f.size, state.time - 0.35, seed * 100 + 50 + i)

    // nearer to the camera by its size, so that the ground does not cut it: in
    // the game's straight view that moves it nowhere else
    for &q in puffs {
        q.far = linalg.dot(q.at, away)
        q.at -= away * q.size
    }
    slice.sort_by(puffs[:], proc(a, b: Puff) -> bool {return a.far > b.far})
    for q in puffs {
        sn, cs := math.sincos(q.turn)
        x, y := (right * cs + up * sn) * q.size, (up * cs - right * sn) * q.size
        z := -away
        m := draw.Mat4{x.x, y.x, z.x, q.at.x, x.y, y.y, z.y, q.at.y, x.z, y.z, z.z, q.at.z, 0, 0, 0, 1}
        draw.solid_add(s, e.quad, view_projection, m, .Blend, draw.FLAT, q.colour, &e.glow if q.glow else &e.puff)
    }
}

// Fire from hot to cold, and what it turns into. u: 0 to 1
@(private)
heat :: proc(u: f32) -> [4]f32 {
    HOT :: [?][5]f32{ // u, red, green, blue, alpha
        {0.00, 1.25, 1.18, 0.86, 1.00}, {0.14, 1.25, 0.86, 0.30, 1.00}, {0.32, 1.12, 0.47, 0.10, 0.96},
        {0.50, 0.60, 0.19, 0.06, 0.92}, {0.68, 0.19, 0.13, 0.10, 0.85}, {1.00, 0.17, 0.16, 0.15, 0.00},
    }
    hot := HOT
    for k in 1 ..< len(hot) do if u <= hot[k][0] {
        a, b := hot[k - 1], hot[k]
        c := linalg.lerp(a, b, (u - a[0]) / (b[0] - a[0]))
        return {c[1], c[2], c[3], c[4]}
    }
    return {}
}

@(private)
burst :: proc(out: ^[dynamic]Puff, s: ^draw.Shapes, at: [3]f32, size, t, floor: f32, seed: int) {
    if t < 0 || t > 9 do return
    scale := math.pow(size, 0.6)
    if t < 0.16 do append(out, Puff{at = at + {0, 1, 0}, size = (5 + 60 * t) * scale, colour = {1.3, 1.22, 1.0, 1 - t / 0.16}, glow = true})
    // light on the ground and the smoke
    if t < 1.1 do append(out, Puff{at = at + {0, 1.5, 0}, size = 11 * scale, colour = {1.2, 0.62, 0.22, 0.42 * (1 - t / 1.1)}, glow = true})
    // the fireball, rolling up and turning to smoke
    for k in 0 ..< int(38 * scale) {
        r, q := chance(seed, k), chance(seed, k + 500)
        life := 1.3 + 1.5 * r.z + (3.5 * q.z if k % 3 == 0 else 0)
        u := t / life
        if u >= 1 do continue
        turn := math.TAU * r.x
        way := linalg.normalize([3]f32{math.cos(turn), 0.25 + 1.5 * q.x, math.sin(turn)})
        far := (1.4 + 3.6 * r.y) * scale * (1 - math.exp(-4.2 * t))
        c := heat(math.pow(u, 0.62 if life < 2.8 else 0.50))
        append(out, Puff{
            at     = at + way * far + {0, (1.5 + 1.3 * q.y) * t * math.exp(-0.10 * t), 0} + WIND * t * 0.8,
            size   = (0.7 + 0.7 * q.x + 2.1 * (1 - math.exp(-1.7 * t)) + 0.35 * t) * scale,
            turn   = q.y * 6 + (r.x - 0.5) * 1.6 * t,
            colour = c,
        })
    }
    // dust off the ground, in a ring
    if t < 3 do for k in 0 ..< 30 {
        r := chance(seed, k + 900)
        turn := math.TAU * (f32(k) + r.x) / 30
        far := (1 + (7 + 4 * r.y) * (1 - math.exp(-2.6 * t))) * scale
        fade := 1 - t / 3
        append(out, Puff{
            at     = {at.x + math.cos(turn) * far, floor + 0.5 + 0.5 * t, at.z + math.sin(turn) * far},
            size   = (0.7 + 1.5 * (1 - math.exp(-1.8 * t))) * scale,
            turn   = r.z * 6,
            colour = {0.66, 0.60, 0.48, 0.40 * fade * fade * smooth(0, 0.12, t)},
        })
    }
    // sparks: lines along the way they fly
    if t < 1.9 do for k in 0 ..< int(34 * scale) {
        r, q := chance(seed, k + 1300), chance(seed, k + 1700)
        life := 0.5 + 1.3 * q.x
        if t >= life do continue
        turn := math.TAU * r.x
        v := [3]f32{math.cos(turn) * (4 + 11 * r.y), 5 + 11 * r.z, math.sin(turn) * (4 + 11 * r.y)}
        fly :: proc(v: [3]f32, t: f32) -> [3]f32 {return v * t + {0, -4.9 * t * t, 0}}
        a, b := at + fly(v, t), at + fly(v, max(t - 0.05, 0))
        if a.y > floor do draw.shape_line(s, a, b, {255, u8(210 - 130 * t / life), 90, u8(255 * (1 - t / life))})
    }
}

// Burning fuel at a place: flames, and black smoke over them.
@(private)
fire :: proc(out: ^[dynamic]Puff, at: [3]f32, size, t: f32, seed: int) {
    if t < 0 do return
    strength :: proc(t: f32) -> f32 {return smooth(0, 0.8, t) * (1 - 0.88 * smooth(FIRE_LASTS * 0.45, FIRE_LASTS, t))}
    // out of a fire every `gap` seconds; k counts them from the start
    FLAME_GAP :: f32(0.055)
    for k := int(t / FLAME_GAP); k >= 0; k -= 1 {
        born := f32(k) * FLAME_GAP
        age := t - born
        if age > 1.0 do break
        r := chance(seed, k)
        life := 0.45 + 0.5 * r.x
        now := strength(born)
        if age >= life || r.z > now + 0.15 do continue
        u := age / life
        append(out, Puff{
            at     = at + {(r.y - 0.5) * 1.5 * size, 0.15 + (2.0 + 1.4 * r.x) * age * size, (r.z - 0.5) * 1.5 * size} + WIND * age,
            size   = size * (0.62 + 0.30 * r.y) * (1 - 0.62 * u) * (0.4 + 0.6 * now),
            turn   = r.x * 6 + age * 2,
            colour = heat(0.05 + 0.42 * u) * {1, 1, 1, 0.88 * (1 - u * u)},
        })
    }
    append(out, Puff{at = at + {0, 0.8, 0}, size = 3.4 * size, colour = {1.2, 0.55, 0.16, 0.22 * strength(t) * (0.85 + 0.15 * math.sin(t * 23 + f32(seed)))}, glow = true})
    SMOKE_GAP :: f32(0.24)
    for k := int(t / SMOKE_GAP); k >= 0; k -= 1 {
        born := f32(k) * SMOKE_GAP
        age := t - born
        if age > 9 do break
        r := chance(seed, k + 7000)
        life := 6 + 3 * r.x
        if age >= life do continue
        u := age / life
        now := strength(born)
        grey := 0.13 + 0.22 * u + 0.25 * (1 - now)
        climb := 2.5 * age - 0.075 * age * age
        append(out, Puff{
            at     = at + {(r.y - 0.5) * size, 1.1 * size + climb * (0.7 + 0.3 * now), (r.z - 0.5) * size} + WIND * (age + 0.10 * age * age),
            size   = size * (0.55 + 0.42 * age) * (0.55 + 0.45 * now),
            turn   = r.y * 6 + (r.x - 0.5) * 0.7 * age,
            colour = {grey, grey, grey * 0.98, (0.30 + 0.30 * now) * smooth(0, 0.5, age) * (1 - u) * (1 - u * 0.4)},
        })
    }
}

@(private)
smooth :: proc(a, b, x: f32) -> f32 {
    t := clamp((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)
}

// Three numbers from 0 to 1, the same for the same k.
@(private)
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
