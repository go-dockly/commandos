package wreck

// Stiff boxes that fall, hit things and lie still. After Mueller et al.,
// "Detailed Rigid Body Simulation with Extended Position Based Dynamics": many
// small steps, each constraint put right once a step, speeds from what moved.

import "core:math"
import "core:math/linalg"

Vec3 :: [3]f32
Quat :: quaternion128
Mat4 :: matrix[4, 4]f32

Kind :: enum {
    Car,  // of: which of the train's
    Span, // of: which of the bridge's
    Pier, // of: which pier
    Part, // of: the body it came off
}

Body :: struct {
    kind:        Kind,
    of, node:    int, // node: a part's, in its vehicle's model
    pos:         Vec3, // its centre of mass
    rot:         Quat,
    vel, spin:   Vec3, // a second, in the world
    lo, hi:      Vec3, // the box, about the centre of mass
    inv_mass:    f32, // 0: it stands whatever comes
    inv_inertia: Vec3, // about its own axes
    reach:       f32, // of its farthest corner
    points:      [dynamic]Vec3, // along its edges: what touches
    hit:         f32, // the hardest blow so far, metres a second
    last_hit:    f32, // when
    gone:        bool, // blown to dust: not there any more
    shed:        bool, // a car whose parts are off
    middle:      Vec3, // a part's centre, in its node
    inside:      bool, // a part still in what it came off: the two do not touch yet
    was:         Vec3, // at the step's start
    turned:      Quat,
    moved:       Vec3, // in the step. Not pos - was: 100 m out that is too coarse to brake by
    rested:      Vec3, // where it was when last looked at for rest
    facing:      Quat,
}

// A box of so many tonnes from lo to hi, its centre of mass at the origin.
// mass 0: fixed.
body_make :: proc(kind: Kind, of: int, pos: Vec3, rot: Quat, lo, hi: Vec3, mass: f32) -> (b: Body) {
    b.kind, b.of, b.node = kind, of, -1
    b.pos, b.rot = pos, rot
    b.lo, b.hi = lo, hi
    b.last_hit = -1
    weigh(&b, mass)
    size := hi - lo
    b.reach = linalg.length(linalg.max(linalg.abs(lo), linalg.abs(hi)))
    // the twelve edges, a point a metre: a corner alone would pass by an edge
    for axis in 0 ..< 3 {
        u, v := (axis + 1) % 3, (axis + 2) % 3
        n := max(int(math.ceil(size[axis])), 1)
        for a in 0 ..< 2 do for c in 0 ..< 2 do for k in 0 ..= n {
            // a corner belongs to its first edge only
            if (k == 0 || k == n) && axis != 0 do continue
            p: Vec3
            p[axis] = lo[axis] + size[axis] * f32(k) / f32(n)
            p[u] = lo[u] if a == 0 else hi[u]
            p[v] = lo[v] if c == 0 else hi[v]
            append(&b.points, p)
        }
    }
    return
}

// Gives it a weight, as a full box; 0: fixed.
weigh :: proc(b: ^Body, mass: f32) {
    b.inv_mass, b.inv_inertia = 0, 0
    if mass <= 0 do return
    q := (b.hi - b.lo) * (b.hi - b.lo)
    b.inv_mass = 1 / mass
    b.inv_inertia = 12 / (mass * Vec3{q.y + q.z, q.x + q.z, q.x + q.y})
}

body_destroy :: proc(b: ^Body) {
    delete(b.points)
}

// Where a point of the body is in the world, and back.
to_world :: proc(b: ^Body, p: Vec3) -> Vec3 {return b.pos + linalg.quaternion_mul_vector3(b.rot, p)}
to_body :: proc(b: ^Body, p: Vec3) -> Vec3 {return linalg.quaternion_mul_vector3(conj(b.rot), p - b.pos)}

// How fast a place in the world moves with it.
speed_at :: proc(b: ^Body, p: Vec3) -> Vec3 {return b.vel + linalg.cross(b.spin, p - b.pos)}

body_matrix :: proc(b: ^Body) -> Mat4 {
    return linalg.matrix4_translate_f32(b.pos) * linalg.matrix4_from_quaternion_f32(b.rot)
}

// I^-1 v, in the world.
@(private)
turn_by :: proc(b: ^Body, v: Vec3) -> Vec3 {
    return linalg.quaternion_mul_vector3(b.rot, b.inv_inertia * linalg.quaternion_mul_vector3(conj(b.rot), v))
}

// How easily it gives way at r (from its centre) along n.
@(private)
give :: proc(b: ^Body, r, n: Vec3) -> f32 {
    if b.inv_mass == 0 do return 0
    c := linalg.cross(r, n)
    return b.inv_mass + linalg.dot(c, turn_by(b, c))
}

@(private)
rotate :: proc(q: Quat, by: Vec3) -> Quat {
    d := quaternion(x = by.x, y = by.y, z = by.z, w = 0) * q
    return linalg.normalize(quaternion(x = q.x + d.x / 2, y = q.y + d.y / 2, z = q.z + d.z / 2, w = q.w + d.w / 2))
}

// Moves it by an impulse times the step: p at r.
@(private)
shove :: proc(b: ^Body, r, p: Vec3) {
    if b.inv_mass == 0 do return
    b.pos += p * b.inv_mass
    b.moved += p * b.inv_mass
    b.rot = rotate(b.rot, turn_by(b, linalg.cross(r, p)))
}

// And its speed by an impulse.
@(private)
kick :: proc(b: ^Body, r, p: Vec3) {
    if b.inv_mass == 0 do return
    b.vel += p * b.inv_mass
    b.spin += turn_by(b, linalg.cross(r, p))
}

// Brings a's point pa back by `far` along n against b's, each by its weight;
// soft: how much it yields, metres a kN, over the step squared. What it took,
// an impulse times the step.
@(private)
put_right :: proc(a, b: ^Body, pa, pb, n: Vec3, far: f32, soft := f32(0)) -> f32 {
    w := give(a, pa - a.pos, n) + soft
    if b != nil do w += give(b, pb - b.pos, n)
    if w <= 0 do return 0
    l := far / w
    ra := pa - a.pos
    rb := pb - b.pos if b != nil else 0
    shove(a, ra, n * l)
    if b != nil do shove(b, rb, -n * l)
    return l
}

// Changes the speed of a at p against b by dv, sharing it out.
@(private)
put_speed :: proc(a, b: ^Body, p, dv: Vec3) {
    d := linalg.length(dv)
    if d < 1e-7 do return
    n := dv / d
    w := give(a, p - a.pos, n)
    if b != nil do w += give(b, p - b.pos, n)
    if w <= 0 do return
    kick(a, p - a.pos, dv / w)
    if b != nil do kick(b, p - b.pos, -dv / w)
}
