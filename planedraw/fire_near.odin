package planedraw

// What a blast and the fires after it do to what is around them: the picture is
// thrown about, and the pieces near a fire shine in its light and char.

import "core:math"
import "core:math/linalg"

import "../plane"

import "../../owgpu/draw"

// How far the bursts of one throw the picture about, in metres; add up all.
shake :: proc(p: ^plane.Model, state: plane.State) -> [2]f32 {
    if !state.blown do return 0
    t, much := state.time, f32(0)
    for b in p.spots[state.spot].bursts do if t >= b.after do much += b.size * math.exp(-4.2 * (t - b.after))
    if much < 0.01 do return 0
    return {math.sin(t * 61) + 0.6 * math.sin(t * 97 + 1), math.sin(t * 71 + 2) + 0.6 * math.sin(t * 113)} * much * 0.14
}

// A projection times view, the picture moved by so many metres.
moved :: proc(vp: draw.Mat4, by: [2]f32) -> draw.Mat4 {
    x := by.x * linalg.length([3]f32{vp[0, 0], vp[0, 1], vp[0, 2]})
    y := by.y * linalg.length([3]f32{vp[1, 0], vp[1, 1], vp[1, 2]})
    return draw.Mat4{1, 0, 0, x, 0, 1, 0, y, 0, 0, 1, 0, 0, 0, 0, 1} * vp
}

// The colour of a piece of the wreck, `soot`, with the fires about it.
@(private)
fire_near :: proc(p: ^plane.Model, state: plane.State, places: []draw.Mat4, node: int, soot: [3]f32) -> [3]f32 {
    if !state.blown || len(p.fires) == 0 do return soot
    t, charred, shine := state.time, f32(0), f32(0)
    burns := smooth(0.35, 1.2, t) * (1 - 0.9 * smooth(FIRE_LASTS * 0.45, FIRE_LASTS, t))
    for f, i in p.fires {
        off := linalg.length(places[f.node][3].xyz + {0, 0.8, 0} - places[node][3].xyz)
        charred = max(charred, f.size * math.exp(-off * off / 16))
        shine += 0.5 * f.size * burns * (0.85 + 0.15 * math.sin(t * 19 + f32(i) * 5)) / (1 + off * off / 11)
    }
    return soot * (1 - 0.40 * min(charred, 1) * smooth(0.8, 14, t)) + [3]f32{1, 0.50, 0.16} * shine
}
