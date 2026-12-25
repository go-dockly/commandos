package wreck

// A bridge: stiff spans in a row, each lying on two piers, or on the ground at
// the ends, and as fixed as the piers until one of them goes. The track runs over it. Cut a pier and what it carried comes down:
// a span turns about its other end until it slips off there too.

import "core:math"
import "core:math/linalg"

import "../rail"

// Tipped this far, as a sine, a span slips off its bearings.
TIPS :: f32(0.30)
// And slid this far, metres.
SEAT :: f32(0.6)
BLOCK :: f32(5) // a pier is in blocks about this high
IRON :: f32(0.35) // tonnes a cubic metre of lattice, mostly air
LIFT :: f32(1.4) // metres a second a span's end is thrown up by the charge
TORN :: f32(0.8) // metres of it that are gone with it: else two would wedge, and stay up

Bridge :: struct {
    from, to: f32, // along the track
    spans:    int, // all of a length
    width:    f32,
    depth:    f32, // from the sleepers down
    pier:     [2]f32, // a pier's length along the track, and across
}

BED :: f32(0.25) // from the rails' top down to a span's

// Puts one under a wreck's train. Piers are counted from 1 at `from`.
bridge_add :: proc(w: ^Wreck, b: Bridge) {
    each := (b.to - b.from) / f32(b.spans)
    clear(&w.beds)
    append(&w.beds, Bed{-max(f32), b.from, -1, 0, 1}, Bed{b.to, max(f32), -1, 0, 1})
    top := -BED - b.depth // below the rails
    for k in 0 ..< b.spans {
        s0, s1 := b.from + f32(k) * each, b.from + f32(k + 1) * each
        p0, p1 := drawn(rail.track_at(w.track, s0)), drawn(rail.track_at(w.track, s1))
        rot := along_track(p1 - p0)
        half := Vec3{b.width / 2, b.depth / 2, linalg.length(p1 - p0) / 2 - 0.1}
        o := body_make(.Span, k, (p0 + p1) / 2 + {0, -BED - b.depth / 2, 0}, rot, -half, half, 0) // seated it does not stir
        // what is built into the bank does not hit it
        #reverse for q, i in o.points do if at := to_world(&o, q); at.y < w.ground.height(w.ground.data, at.xz) + 0.3 do unordered_remove(&o.points, i)
        append(&w.bodies, o)
        me := len(w.bodies) - 1
        append(&w.beds, Bed{s0, s1, me, o.pos, rot})
        for e in 0 ..< 2 do for side in ([]f32{-0.4, 0.4}) {
            at := Vec3{side * b.width, -half.y, half.z if e == 1 else -half.z}
            append(&w.pins, Pin{me, at, to_world(&o, at), k + e, false})
        }
    }
    for k in 1 ..< b.spans {
        s := b.from + f32(k) * each
        p := drawn(rail.track_at(w.track, s))
        way, _, _ := rail_axes(w.track, s)
        floor, high := w.ground.height(w.ground.data, p.xz) - 0.5, p.y + top - 0.03
        n := max(int(math.round((high - floor) / BLOCK)), 1)
        tall := (high - floor) / f32(n)
        for i in 0 ..< n {
            // narrower upwards
            slim := 1.25 - 0.35 * f32(i) / f32(n)
            half := Vec3{b.pier.y / 2 * slim, tall / 2 - 0.01, b.pier.x / 2 * slim}
            append(&w.bodies, body_make(.Pier, k, {p.x, floor + (f32(i) + 0.5) * tall, p.z}, along_track({way.x, 0, way.z}), -half, half, 0))
        }
    }

    along_track :: proc(d: Vec3) -> Quat {
        z := linalg.normalize(d)
        x := linalg.normalize(linalg.cross(Vec3{0, 1, 0}, z))
        y := linalg.cross(z, x)
        return linalg.quaternion_from_matrix3_f32({x.x, y.x, z.x, x.y, y.y, z.y, x.z, y.z, z.z})
    }
}

// The charge at a pier's foot: its lowest block is gone, those above fall, and
// so do the ends of the two spans it carried.
blow :: proc(w: ^Wreck, pier: int) {
    foot := -1
    for &b, i in w.bodies do if b.kind == .Pier && b.of == pier {
        if foot < 0 do foot = i
        size := b.hi - b.lo
        weigh(&b, size.x * size.y * size.z * IRON)
        // pushed off its foot, each a little farther than the one below
        b.vel = linalg.quaternion_mul_vector3(b.rot, Vec3{2, 0, 1}) * f32(i - foot)
    }
    if foot >= 0 {
        w.bodies[foot].gone = true
        weigh(&w.bodies[foot], 0)
    }
    #reverse for p, i in w.pins do if p.pier == pier {
        b := &w.bodies[p.body]
        size := b.hi - b.lo
        if b.inv_mass == 0 do weigh(b, size.x * size.y * size.z * IRON)
        r := to_world(b, p.at) - b.pos
        up := Vec3{0, 1, 0}
        kick(b, r, up * (LIFT / 2 / give(b, r, up)))
        front := p.at.z > 0
        if front && b.hi.z > p.at.z - TORN || !front && b.lo.z < p.at.z + TORN { // once, not for each pin
            was := b.hi.z if front else b.lo.z
            now := p.at.z + (-TORN if front else TORN)
            for &q in b.points do if q.z == was do q.z = now
            if front do b.hi.z = now
            else do b.lo.z = now
        }
        for &q in w.pins do if q.body == p.body do q.loose = true
        unordered_remove(&w.pins, i)
    }
}

// Where a pier's charge lies, for the flash. Ask before blow.
charge_at :: proc(w: ^Wreck, pier: int) -> (at: Vec3, ok: bool) {
    for b in w.bodies do if b.kind == .Pier && b.of == pier do return b.pos, true
    return
}
