package planedraw

// What one spot of a model gives off besides its bursts (plane.odin's shot_,
// glow_, flame_, smoke_, jet_, trail_ and thud_ with the spot's name): a tank
// that is shot, burns out through its hatches, or loses its turret. A shot and
// the fire after it are as in the film of the Panther in Cologne, 6 March 1945.

import "core:math"
import "core:math/linalg"

import "../plane"

import "../../owgpu/draw"
import "../../owgpu/glb"
import "../../owgpu/gpu"

@(private)
Spot_Looks :: struct {
    puff: draw.Solid_Texture, // a ragged ball, nearly white
    lick: draw.Solid_Texture, // a tongue of flame, its root at the bottom
}

@(private)
spot_looks_make :: proc(g: ^gpu.Device, s: ^draw.Solid) -> (l: Spot_Looks) {
    N :: 256
    puff, lick := make([][4]u8, N * N, context.temp_allocator), make([][4]u8, N * N, context.temp_allocator)
    for y in 0 ..< N do for x in 0 ..< N {
        p := ([2]f32{f32(x), f32(y)} + 0.5) / (N / 2) - 1
        {
            r := linalg.length(p)
            rag := lumps(p * 2.3 + 7) * 0.6 + lumps(p * 5.1 + 3) * 0.4
            a := clamp((1 - r - (1 - rag) * 0.42) * 3.2, 0, 1)
            shade := clamp(0.80 - p.y * 0.20 + (rag - 0.5) * 0.45, 0, 1)
            puff[y * N + x] = {u8(shade * 255), u8(shade * 255), u8(shade * 255), u8(a * a * (3 - 2 * a) * 255)}
        }
        h := (1 - p.y) / 2 // from its root to its tip
        bent := p.x + (lumps({3, p.y * 2.1 + 8}) - 0.5) * 0.55 * h
        rag := lumps({bent * 3.4 + 11, p.y * 1.9 + 5}) * 0.45 + lumps({bent * 7.9 + 2, p.y * 4.1 + 9}) * 0.33 + lumps({bent * 17 + 21, p.y * 9 + 3}) * 0.22
        wide := 1.25 * math.pow(h, 0.55) * math.pow(1 - h, 0.55) + 0.02
        off := abs(bent) / wide
        a := clamp((1 - off * off - (1 - rag) * (0.55 + 0.75 * h)) * 2.3, 0, 1)
        shade := clamp(0.84 + (rag - 0.5) * 0.8, 0, 1)
        lick[y * N + x] = {u8(shade * 255), u8(shade * 255), u8(shade * 255), u8(a * a * (3 - 2 * a) * 255)}
    }
    l.puff, l.lick = draw.solid_texture(g, s, N, N, puff), draw.solid_texture(g, s, N, N, lick)
    return
}

@(private)
spot_looks_destroy :: proc(l: ^Spot_Looks) {
    draw.solid_texture_free(&l.puff)
    draw.solid_texture_free(&l.lick)
}

// Everything of a spot but its bursts. lights: glows that lie on the ground.
@(private)
spot_add :: proc(out, lights: ^[dynamic]Puff, p: ^plane.Model, state: plane.State, places: []draw.Mat4, at: draw.Mat4, floor: f32, seed: int) {
    spot, t := p.spots[state.spot], state.time
    for b, i in spot.bursts do if b.shot do shot(out, lights, (at * [4]f32{b.at.x, b.at.y, b.at.z, 1}).xyz, (at * [4]f32{b.way.x, b.way.y, b.way.z, 0}).xyz, b.size, t - b.after, floor, seed * 100 + i)
    for f, i in spot.fires do fire(out, places[f.node][3].xyz, f.size, t - f.after, seed * 100 + 60 + i, FIRE_LASTS)
    for j, i in spot.jets do jet(out, lights, places[j.node], j.size, t - j.after, j.lasts, floor, seed * 100 + 70 + i)
    for j, i in spot.flames do flame(out, lights, places[j.node], j.size, t - j.after, j.lasts, floor, seed * 100 + 30 + i)
    for j, i in spot.smokes do pale_smoke(out, places[j.node][3].xyz, j.size, t - j.after, j.lasts, seed * 100 + 40 + i)
    for j, i in spot.glows do hole(out, places[j.node][3].xyz, j.size, t - j.after, j.lasts, seed * 100 + 20 + i)
    for b, i in spot.thuds do dust(out, on_floor(at, b.at, floor), 1.25 * math.pow(b.size, 0.6), t - b.after, floor, seed * 100 + 80 + i)
    if len(spot.trails) > 0 {
        poses := make([]glb.Pose, len(p.model.nodes), context.temp_allocator)
        for j, i in spot.trails do spot_trail(out, p, state, j, at, poses, seed * 100 + 90 + i)
    }
}

// How much brighter the flash of a shot makes what it strikes.
@(private)
flash_on :: proc(p: ^plane.Model, state: plane.State) -> f32 {
    bright := f32(1)
    if state.blown do for b in p.spots[state.spot].bursts do if t := state.time - b.after; b.shot && t >= 0 && t < 0.3 do bright *= 1 + 1.3 * math.exp(-t * 14)
    return bright
}

@(private)
put :: proc(out: ^[dynamic]Puff, p: Puff) {
    p := p
    p.lean = 1
    if p.along != 0 do p.look = .Lick
    append(out, p)
}

// Burning powder: white until late, then yellow, orange, gone. u: 0 to 1
@(private)
powder :: proc(u: f32) -> [4]f32 {
    HOT :: [?][5]f32{ // u, red, green, blue, alpha
        {0.00, 1.40, 1.36, 1.16, 1.00}, {0.38, 1.36, 1.22, 0.78, 1.00}, {0.62, 1.30, 0.86, 0.30, 0.95},
        {0.82, 1.10, 0.47, 0.12, 0.75}, {1.00, 0.60, 0.20, 0.07, 0.00},
    }
    hot := HOT
    for k in 1 ..< len(hot) do if u <= hot[k][0] {
        a, b := hot[k - 1], hot[k]
        c := linalg.lerp(a, b, (u - a[0]) / (b[0] - a[0]))
        return {c[1], c[2], c[3], c[4]}
    }
    return {}
}

// Glowing scraps, thrown and falling. born: when the k-th leaves.
@(private)
scrap :: proc(out: ^[dynamic]Puff, at, v: [3]f32, age, life, size, floor: f32) {
    if age < 0 || age >= life do return
    q := at + v * age + {0, -3.6 * age * age, 0}
    if q.y < floor + 0.03 do return
    now := v + {0, -7.2 * age, 0}
    u := age / life
    put(out, Puff{at = q, size = size, along = linalg.normalize0(now), long = 1.3 + 0.13 * linalg.length(now), colour = powder(0.25 + 0.6 * u) * {1, 1, 1, 1}, front = 1})
}

// Two ways square to a way.
@(private)
square :: proc(way: [3]f32) -> (side, other: [3]f32) {
    side = linalg.normalize0(linalg.cross(way, [3]f32{0.31, 0.17, 0.93}))
    return side, linalg.cross(way, side)
}

// A shot that strikes armour: for a moment everything is white, then there is
// pale dust, off the plate, off the tank and off the ground, and sparks.
@(private)
shot :: proc(out, lights: ^[dynamic]Puff, at, way: [3]f32, burst, t, floor: f32, seed: int) {
    size := burst / 0.16 // of a tank's gun: what it kills is near, what one sees is not
    if t < 0 || t > 5 do return
    side, other := square(way)
    if t < 0.12 {
        b := 1 - t / 0.12
        put(out, Puff{at = at + way * 0.3, size = 6.5 * size, colour = {1.4, 1.38, 1.3, b}, look = .Glow, front = 3})
        put(out, Puff{at = at + way * 0.2, size = 2.2 * size, colour = {1.4, 1.4, 1.35, b}, look = .Glow, front = 4})
        append(lights, Puff{at = at, size = 11 * size, colour = {1.35, 1.3, 1.15, 0.8 * b}})
    }
    for k in 0 ..< 30 {
        r, q := chance(seed, k), chance(seed, k + 400)
        life := 2.0 + 2.8 * r.x
        if t >= life do continue
        out_ := (0.5 + 4.2 * r.y) * (1 - math.exp(-5.5 * t))
        fan := (side * (r.z - 0.5) + other * (q.x - 0.5)) * 2.3
        fade := 1 - t / life
        tone := 0.76 + 0.14 * q.y
        put(out, Puff{
            at     = at + (way + fan) * out_ * size + {0, (0.25 + 0.55 * q.z) * t, 0} + WIND * t,
            size   = (0.16 + (0.6 + 1.3 * q.y) * (1 - math.exp(-2.6 * t)) + 0.24 * t) * size,
            turn   = q.x * 6 + (r.z - 0.5) * t,
            colour = {tone, tone * 0.97, tone * 0.90, 0.62 * fade * fade * smooth(0, 0.07, t)},
        })
    }
    dust(out, at, 0.62 * size, t, floor, seed)
    for k in 0 ..< int(26 * size) {
        r, q := chance(seed, k + 2000), chance(seed, k + 2600)
        scrap(out, at, way * (4 + 9 * r.x) + side * (r.y - 0.5) * 13 + other * (r.z - 0.5) * 13 + {0, 2.5, 0}, t, 0.25 + 0.6 * q.x, 0.035 + 0.035 * q.y, floor)
    }
}

// A shot's hole with a fire behind it.
@(private)
hole :: proc(out: ^[dynamic]Puff, at: [3]f32, size, t, lasts: f32, seed: int) {
    if t < 0 || t > lasts do return
    n := f32(seed)
    now := smooth(0, 0.5, t) * (1 - smooth(lasts * 0.6, lasts, t)) * (0.86 + 0.14 * math.sin(t * 19 + n) * math.sin(t * 7.7 + n * 2.1))
    put(out, Puff{at = at, size = 0.62 * size, colour = {1.25, 0.70, 0.24, 0.55 * now}, look = .Glow, front = 0.5})
    put(out, Puff{at = at, size = 0.21 * size, colour = {1.4, 1.32, 1.05, now}, look = .Glow, front = 0.6})
    put(out, Puff{at = at, size = 0.12 * size, colour = {1.4, 1.38, 1.25, now}, look = .Glow, front = 0.7})
}

// The big flame over a hatch: fat and ragged, white where it is thick and
// orange at its edges, tongues tearing off its top, leaning with the wind.
@(private)
flame :: proc(out, lights: ^[dynamic]Puff, place: draw.Mat4, size, t, lasts, floor: f32, seed: int) {
    if t < 0 || t > lasts + 1.2 do return
    n := f32(seed) * 1.37
    strength :: proc(t, lasts, n: f32) -> f32 {
        if t < 0 || t > lasts do return 0
        breath := 0.86 + 0.09 * math.sin(t * 6.1 + n) + 0.08 * math.sin(t * 10.7 + n * 2.3) * math.sin(t * 2.3 + n)
        start := 1 + 0.45 * math.exp(-t * 1.6) // it leaps up first
        return smooth(0, 0.14, t) * (1 - smooth(lasts * 0.55, lasts, t)) * breath * start
    }
    at, way := place[3].xyz, plane.way_of(place)
    big := math.pow(size, 0.8)
    // where it is at u of its height, h high
    line :: proc(way: [3]f32, u, h, t, n: f32) -> [3]f32 {
        lean := WIND * (0.42 * u * u * h / 1.6)
        sway := [3]f32{math.sin(t * 3.1 + n - u * 2.6), 0, math.cos(t * 2.5 + n * 1.3 - u * 2.2)} * (0.13 * u * h * 0.6)
        return way * (h * 0.30 * (1 - math.exp(-3.5 * u))) + {0, h * u * 0.74, 0} + lean + sway
    }

    AHEAD :: f32(12) // it shines through its own smoke, whichever way the wind takes that
    GAP :: f32(0.0085)
    for k := int(min(t, lasts) / GAP); k >= 0; k -= 1 {
        born := f32(k) * GAP
        age := t - born
        if age > 0.75 do break
        r, q := chance(seed, k), chance(seed, k + 30000)
        now := strength(born, lasts, n)
        life := (0.34 + 0.38 * r.x)
        if age >= life || now < 0.04 do continue
        u := age / life
        h, w := 3.5 * big * now, 0.62 * big * math.sqrt(now)
        u2 := 0.02 + u * (0.45 + 0.62 * r.y)
        here := line(way, u2, h, t, n)
        ahead := line(way, u2 + 0.08, h, t, n)
        turn := math.TAU * r.z
        belly := 0.22 + 2.7 * u2 * math.exp(-1.75 * u2)
        spread := [3]f32{math.cos(turn), 0.35 * (q.z - 0.5), math.sin(turn)} * (w * belly * math.sqrt(q.x))
        edge := k % 3 == 0 // the orange around and behind it
        c := powder((0.44 if edge else 0.02) + (0.54 if edge else 0.86) * math.pow(u, 1.35) + 0.10 * (q.z - 0.5))
        if k % 5 < 3 { // rolling, as the puffs of a fireball
            put(out, Puff{
                at     = at + here + spread * (1.15 if edge else 0.85),
                size   = w * (0.34 + 0.80 * u * (1 - 0.50 * u)) * (0.65 + 0.7 * q.y) * (1.15 if edge else 1),
                turn   = r.x * 6 + (q.x - 0.5) * 9 * age,
                colour = c * {1, 1, 1, (0.55 if edge else 0.72) * (1 - math.pow(u, 5))},
                front  = AHEAD if edge else AHEAD + 0.6 * big,
            })
        } else { // tongues, torn off at the end
            put(out, Puff{
                at     = at + here + spread * (1.35 if edge else 1.0) + {0, 0.25 * h * u * u * u, 0},
                size   = w * (0.36 + 0.42 * u) * (0.6 + 0.8 * q.y),
                along  = linalg.normalize0(ahead - here + spread * 0.35 + [3]f32{r.x - 0.5, 0, q.x - 0.5} * 0.10 * big),
                long   = 1.35 + 0.75 * q.z,
                colour = c * {1, 1, 1, 0.85 * (1 - math.pow(u, 5))},
                front  = AHEAD if edge else AHEAD + 0.8 * big,
            })
        }
    }
    if now := strength(t, lasts, n); now > 0.04 {
        h, w := 3.5 * big * now, 0.62 * big * math.sqrt(now)
        for k in 0 ..< 10 { // its white body; each stays for some frames, and fades in and out
            slot := t * 9 + f32(k) * 0.37
            id := int(slot)
            in_ := math.sin(math.PI * (slot - f32(id)))
            r := chance(seed, id * 10 + k + 60000)
            u := (f32(k) + r.x) / 10 * 0.50
            put(out, Puff{
                at     = at + line(way, u + 0.05 * (slot - f32(id)), h, t, n) + [3]f32{r.y - 0.5, 0, r.z - 0.5} * (w * (0.3 + 1.1 * u)),
                size   = w * (0.40 + 0.95 * u) * (0.8 + 0.4 * r.z),
                turn   = r.x * 6,
                colour = powder(0.02 + 0.55 * u) * {1, 1, 1, 0.80 * in_},
                front  = AHEAD + 0.9 * big,
            })
        }
        put(out, Puff{at = at + line(way, 0.35, h, t, n), size = 1.25 * h, colour = {1.25, 0.78, 0.34, 0.26 * min(now, 1)}, look = .Glow, front = -2})
        append(lights, Puff{at = at + WIND, size = 5.2 * big, colour = {1.25, 0.84, 0.42, 0.34 * min(now, 1)}})
    }
    // a shower of burning scraps as it leaps up, a few later
    many := int(44 * size)
    side, other := square(way)
    for k in 0 ..< many + int(min(t, lasts) / 0.16) {
        born := 0.9 * f32(k) / f32(many) if k < many else f32(k - many) * 0.16
        age := t - born
        if age < 0 || age > 1.3 do continue
        r, q := chance(seed, k + 100000), chance(seed, k + 130000)
        hard := f32(1) if k < many else 0.5
        scrap(out, at + way * 0.2, (way * (3.5 + 5 * r.x) + side * (r.y - 0.5) * 8 + other * (r.z - 0.5) * 8 + {0, 2, 0}) * hard, age, 0.45 + 0.8 * q.x, 0.05 + 0.075 * q.y, floor)
    }
}

// Thick pale smoke that hangs about.
@(private)
pale_smoke :: proc(out: ^[dynamic]Puff, at: [3]f32, size, t, lasts: f32, seed: int) {
    GAP, LIFE :: f32(0.13), f32(8)
    if t < 0 || t > lasts + LIFE do return
    for k := int(min(t, lasts) / GAP); k >= 0; k -= 1 {
        born := f32(k) * GAP
        age := t - born
        if age > LIFE do break
        r, q := chance(seed, k + 7000), chance(seed, k + 9000)
        life := LIFE * (0.6 + 0.4 * r.x)
        if age >= life do continue
        u := age / life
        now := (0.45 + 0.55 * smooth(0, 1, born)) * (1 - 0.7 * smooth(lasts * 0.5, lasts, born))
        tone := 0.74 + 0.12 * u + 0.08 * q.x
        put(out, Puff{
            at     = at + {(r.y - 0.5) * 1.2 * size, 0.3 + 1.75 * age - 0.06 * age * age, (r.z - 0.5) * 1.2 * size} + WIND * (1.5 * age + 0.08 * age * age),
            size   = size * (0.55 + 0.62 * age) * (0.75 + 0.5 * q.y),
            turn   = r.y * 6 + (r.x - 0.5) * 0.6 * age,
            colour = {tone, tone * 0.985, tone * 0.95, 0.52 * now * smooth(0, 0.5, age) * math.pow(1 - u, 1.2)},
            front  = -1,
        })
    }
}

// Burning powder forced out of a hatch from within: narrow and white where it
// comes out, ragged and orange where it ends, roaring up and down, with smoke
// and burning scraps. place: the opening's, which it leaves along y.
@(private)
jet :: proc(out, lights: ^[dynamic]Puff, place: draw.Mat4, size, t, lasts, floor: f32, seed: int) {
    SMOKE_LIFE :: f32(3.4)
    if t < 0 || t > lasts + SMOKE_LIFE + 1 do return
    strength :: proc(t, lasts: f32, seed: int) -> f32 {
        if t < 0 || t > lasts do return 0
        surge := 0.80 + 0.20 * math.sin(t * 13 + f32(seed)) * math.sin(t * 5.1 + f32(seed) * 1.7)
        return smooth(0, 0.16, t) * (1 - 0.85 * smooth(lasts * 0.62, lasts, t)) * surge
    }
    at, way := place[3].xyz, plane.way_of(place)
    side, other := square(way)
    reach := 7.4 * math.pow(size, 0.7) // metres, at full strength

    GAP :: f32(0.013)
    for k := int(min(t, lasts) / GAP); k >= 0; k -= 1 {
        born := f32(k) * GAP
        age := t - born
        if age > 0.85 do break
        r, q := chance(seed, k), chance(seed, k + 20000)
        now := strength(born, lasts, seed)
        life := (0.30 + 0.36 * r.x) * (0.55 + 0.45 * now)
        if age >= life || now < 0.05 do continue
        u := age / life
        far := reach * now * (0.62 + 0.45 * r.y) * (1 - math.exp(-2.4 * u)) / 0.91
        wide := size * (0.04 + 0.50 * u * u + 0.18 * u)
        turn := math.TAU * r.z
        put(out, Puff{
            at     = at + way * far + (side * math.cos(turn) + other * math.sin(turn)) * wide * q.x + [3]f32{0, 1.4 * age * age, 0} + WIND * age,
            size   = size * (0.24 + 0.62 * math.pow(u, 0.8)) * (0.75 + 0.5 * q.y) * (0.6 + 0.4 * now),
            along  = linalg.normalize0(way + (side * math.cos(turn) + other * math.sin(turn)) * 0.18 * u + [3]f32{0, 0.35 * u, 0}),
            long   = 2.6 - 1.0 * u,
            colour = powder(0.02 + 0.90 * math.pow(u, 1.2)) * {1, 1, 1, 0.95},
        })
    }
    if now := strength(t, lasts, seed); now > 0 {
        // its core, without a gap from the opening on
        CORE :: 12
        for k in 0 ..< CORE {
            r := chance(seed, int(t * 30) * CORE + k + 90000)
            u := (f32(k) + r.x) / CORE
            put(out, Puff{
                at     = at + way * u * reach * 0.46 * now + side * (r.y - 0.5) * 0.30 * size * u,
                size   = size * (0.24 + 0.32 * u) * (0.85 + 0.3 * r.z),
                along  = way,
                long   = 2.4,
                colour = powder(0.35 * u) * {1, 1, 1, 0.95 - 0.35 * u},
                front  = 0.4,
            })
        }
        put(out, Puff{at = at + way * reach * 0.3, size = 5.0 * size, colour = {1.25, 0.72, 0.28, 0.26 * now}, look = .Glow, front = -1})
        append(lights, Puff{at = at + way * reach * 0.2, size = 4.6 * math.pow(size, 0.7), colour = {1.25, 0.84, 0.42, 0.26 * now}})
    }
    for k in 0 ..< int(min(t, lasts) / 0.028) + 1 {
        born := f32(k) * 0.028
        age := t - born
        if age > 1.2 do continue
        r, q := chance(seed, k + 40000), chance(seed, k + 60000)
        scrap(out, at, (way * (8 + 9 * r.x) + side * (r.y - 0.5) * 8 + other * (r.z - 0.5) * 8) * math.pow(size, 0.3), age, 0.35 + 0.7 * q.x, 0.035 + 0.04 * q.y, floor)
    }
    SMOKE_GAP :: f32(0.085)
    for k := int(min(t, lasts) / SMOKE_GAP); k >= 0; k -= 1 {
        born := f32(k) * SMOKE_GAP
        age := t - born - 0.30 // it is flame before
        if age > SMOKE_LIFE do break
        now := strength(born, lasts, seed)
        if age < 0 || now < 0.05 do continue
        r := chance(seed, k + 80000)
        u := age / (SMOKE_LIFE * (0.7 + 0.3 * r.x))
        if u >= 1 do continue
        grey := 0.34 + 0.22 * u
        put(out, Puff{
            at     = at + way * reach * now * (0.72 + 0.35 * r.y) + [3]f32{(r.x - 0.5) * size, 2.6 * age - 0.2 * age * age, (r.z - 0.5) * size} + WIND * (age + 0.1 * age * age),
            size   = size * (0.7 + 0.85 * age),
            turn   = r.y * 6 + (r.x - 0.5) * age,
            colour = {grey, grey, grey * 0.97, 0.50 / max(size, 1) * smooth(0, 0.25, age) * (1 - u)},
        })
    }
}

// What a burning piece leaves behind it in the air: each puff stays where the
// piece was when it let it out.
@(private)
spot_trail :: proc(out: ^[dynamic]Puff, p: ^plane.Model, state: plane.State, j: plane.Jet, at: draw.Mat4, poses: []glb.Pose, seed: int) {
    GAP, LIFE :: f32(0.04), f32(3.2)
    t := state.time - j.after
    if t < 0 || t > j.lasts + LIFE do return
    for k := int(min(t, j.lasts) / GAP); k >= 0; k -= 1 {
        born := f32(k) * GAP
        age := t - born
        r := chance(seed, k)
        life := LIFE * (0.55 + 0.45 * r.x)
        if age > LIFE do break
        if age >= life do continue
        was := plane.place_then(p, state.spot, j.node, j.after + born, at, poses)[3].xyz
        fade := 1 - 0.7 * born / j.lasts
        u := age / life
        drift := WIND * age + [3]f32{(r.y - 0.5) * 0.9 * age, 0.5 * age, (r.z - 0.5) * 0.9 * age}
        if age < 0.55 do put(out, Puff{at = was + drift, size = j.size * (0.95 - 0.5 * age), turn = r.x * 6 + age * 3, colour = {1.18, 1.08 - 0.7 * age, 0.95 - age, fade * (1 - smooth(0.25, 0.55, age))}, look = .Flame, which = k})
        grey := 0.20 + 0.22 * u
        put(out, Puff{
            at     = was + drift,
            size   = j.size * (0.55 + 0.75 * age),
            turn   = r.y * 6 + (r.x - 0.5) * age,
            colour = {grey, grey * 0.97, grey * 0.95, 0.50 * fade * smooth(0.15, 0.5, age) * (1 - u)},
            look   = .Smoke, which = k,
        })
    }
}

// Dust off the ground, in a ring.
@(private)
dust :: proc(out: ^[dynamic]Puff, at: [3]f32, scale, t, floor: f32, seed: int) {
    if t < 0 || t >= 3 do return
    for k in 0 ..< 30 {
        r := chance(seed, k + 900)
        turn := math.TAU * (f32(k) + r.x) / 30
        far := (1 + (7 + 4 * r.y) * (1 - math.exp(-2.6 * t))) * scale
        fade := 1 - t / 3
        put(out, Puff{
            at     = {at.x + math.cos(turn) * far, floor + 0.5 + 0.5 * t, at.z + math.sin(turn) * far},
            size   = (0.7 + 1.5 * (1 - math.exp(-1.8 * t))) * scale,
            turn   = r.z * 6,
            colour = {0.66, 0.60, 0.48, 0.40 * fade * fade * smooth(0, 0.12, t)},
        })
    }
}

@(private)
on_floor :: proc(at: draw.Mat4, p: [3]f32, floor: f32) -> [3]f32 {
    q := at * [4]f32{p.x, p.y, p.z, 1}
    return {q.x, floor, q.z}
}
