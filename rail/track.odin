package rail

// Trains: a track, vehicles read from their models, and trains of them,
// coupled and uncoupled. No window, no clock, no randomness, as gamemap: the
// game runs on it and sandtable can preview with it.
//
//   track.odin     a line on the map, asked by metres along it
//   vehicle.odin   what a model's named parts say about it; its parts' places
//   train.odin     vehicles in a row: moving, coupling, uncoupling
//   run.odin       a train with stops to make
//
// One number drives everything: metres along the track. Where each vehicle
// stands, how far its wheels have turned and where its rods are all follow
// from it, so nothing can slip or drift, a train runs backwards as well as
// forwards, and a saved game is a few numbers.
//
// Points are the map's: metres, x right, y down, z the height.
//
//   odin test rail

import "core:math/linalg"

Track :: struct {
    points: [][3]f32,
    along:  []f32, // metres to each point; a closed track's end is its start again
    length: f32,
    closed: bool,
}

// A smooth line through the points, a point every `step` metres or so; its
// height goes evenly from one to the next.
// closed: from the last back to the first.
track_make :: proc(points: [][3]f32, closed := false, step := f32(0.5), allocator := context.allocator) -> (t: Track) {
    n := len(points)
    if n < 2 do return
    out := make([dynamic][3]f32, allocator)
    for i in 0 ..< (n if closed else n - 1) {
        b, c := points[i], points[(i + 1) % n]
        // straight on beyond an open track's ends
        a := points[(i + n - 1) % n] if closed || i > 0 else 2 * b - c
        d := points[(i + 2) % n] if closed || i + 2 < n else 2 * c - b
        pieces := max(int(linalg.length(c - b) / step + 0.5), 1)
        for k in 0 ..< pieces {
            u := f32(k) / f32(pieces)
            p := curve(a, b, c, d, u)
            p.z = b.z + (c.z - b.z) * u // evenly: the curve would dip before a rise
            append(&out, p)
        }
    }
    append(&out, points[0] if closed else points[n - 1])

    t.points = out[:]
    t.closed = closed
    t.along = make([]f32, len(out), allocator)
    for i in 1 ..< len(out) do t.along[i] = t.along[i - 1] + linalg.length(out[i] - out[i - 1])
    t.length = t.along[len(out) - 1]
    return
}

track_destroy :: proc(t: ^Track) {
    delete(t.points)
    delete(t.along)
    t^ = {}
}

// Catmull-Rom with the knots spread by the root of the distances, which
// neither loops nor overshoots between points unevenly far apart.
@(private)
curve :: proc(a, b, c, d: [3]f32, u: f32) -> [3]f32 {
    knot :: proc(p, q: [3]f32) -> f32 {return max(linalg.sqrt(linalg.length(q - p)), 1e-4)}
    t1 := knot(a, b)
    t2 := t1 + knot(b, c)
    t3 := t2 + knot(c, d)
    t := t1 + (t2 - t1) * u
    ab := linalg.lerp(a, b, t / t1)
    bc := linalg.lerp(b, c, (t - t1) / (t2 - t1))
    cd := linalg.lerp(c, d, (t - t2) / (t3 - t2))
    return linalg.lerp(linalg.lerp(ab, bc, t / t2), linalg.lerp(bc, cd, (t - t1) / (t3 - t1)), u)
}

// s brought round a closed track; as it is on an open one.
track_wrap :: proc(t: ^Track, s: f32) -> f32 {
    if !t.closed || t.length <= 0 do return s
    r := s - linalg.floor(s / t.length) * t.length
    return r if r < t.length else 0
}

// The point so many metres along. Past an open track's ends the line goes straight on.
track_at :: proc(t: ^Track, metres: f32) -> [3]f32 {
    if len(t.points) < 2 do return {}
    s := track_wrap(t, metres)
    lo, hi := 0, len(t.points) - 2 // the last piece that begins at or before s
    for lo < hi {
        mid := (lo + hi + 1) / 2
        if t.along[mid] <= s do lo = mid
        else do hi = mid - 1
    }
    a, b := t.points[lo], t.points[lo + 1]
    return a + (b - a) * ((s - t.along[lo]) / max(t.along[lo + 1] - t.along[lo], 1e-6))
}

// Metres along to the track's point nearest p, on the map (its height aside),
// and how far off that is.
track_nearest :: proc(t: ^Track, p: [2]f32) -> (at, off: f32) {
    off = max(f32)
    for i in 0 ..< len(t.points) - 1 {
        a, b := t.points[i].xy, t.points[i + 1].xy
        along := b - a
        u := clamp(linalg.dot(p - a, along) / max(linalg.dot(along, along), 1e-12), 0, 1)
        d := linalg.length(a + along * u - p)
        if d < off do at, off = t.along[i] + (t.along[i + 1] - t.along[i]) * u, d
    }
    return track_wrap(t, at), off
}
