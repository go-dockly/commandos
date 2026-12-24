package raildraw

// Tracks and trains through owgpu, in metres: map x, height, map y. Apart from
// render/, so that sandtable draws them as the game does.

import "core:math"
import "core:math/linalg"

import "../rail"

import "../../owgpu/draw"
import "../../owgpu/glb"
import "../../owgpu/gpu"

// A machine's model on the GPU: a mesh a part, each drawn where its node
// stands. One a model, however many of it there are.
Machine :: struct {
    parts: []Machine_Part,
    textures: []draw.Solid_Texture, // one an image
}

@(private = "file")
Machine_Part :: struct {
    mesh: draw.Solid_Mesh,
    node: int,
    colour: [4]f32,
    image: int, // -1: none
}

// The same fields in the same places, so a part's vertices go up as they are.
#assert(size_of(glb.Vertex) == size_of(draw.Solid_Vertex))
#assert(offset_of(glb.Vertex, uv) == offset_of(draw.Solid_Vertex, uv))
#assert(offset_of(glb.Vertex, colour) == offset_of(draw.Solid_Vertex, colour))

machine_make :: proc(g: ^gpu.Device, s: ^draw.Solid, m: glb.Model) -> (out: Machine) {
    out.textures = make([]draw.Solid_Texture, len(m.images))
    for im, i in m.images do if len(im.texels) > 0 do out.textures[i] = draw.solid_texture(g, s, u32(im.w), u32(im.h), im.texels)
    out.parts = make([]Machine_Part, len(m.parts))
    for p, i in m.parts {
        mat := m.materials[p.material]
        out.parts[i] = {draw.solid_mesh(g, transmute([]draw.Solid_Vertex)p.vertices, p.indices), p.node, mat.colour, mat.image}
    }
    return
}

machine_destroy :: proc(m: ^Machine) {
    for &p in m.parts do draw.solid_mesh_free(&p.mesh)
    for &t in m.textures do draw.solid_texture_free(&t)
    delete(m.parts)
    delete(m.textures)
    m^ = {}
}

// places: every node's place in the world. Two-sided, as scanned models are
// open where nobody looks.
machine_add :: proc(s: ^draw.Solid, m: ^Machine, view_projection: draw.Mat4, places: []draw.Mat4, light: draw.Light) {
    for p in m.parts {
        texture := &m.textures[p.image] if p.image >= 0 else nil
        draw.solid_add(s, p.mesh, view_projection, places[p.node], .Two_Sided, light, p.colour, texture)
    }
}

// Every car of a train; machine: a vehicle's model on the GPU.
train_add :: proc(s: ^draw.Solid, t: ^rail.Train, machines: map[^rail.Vehicle]Machine, view_projection: draw.Mat4, light: draw.Light) {
    for c, i in t.cars {
        m, ok := machines[c.vehicle]
        if !ok do continue
        places := make([]draw.Mat4, len(c.vehicle.model.nodes), context.temp_allocator)
        rail.car_places(t, i, places)
        machine_add(s, &m, view_projection, places, light)
    }
}

// A puff of steam out of every chimney at each stroke: two cylinders, both
// ways, so four a turn of the drivers. Reckoned from where the train is and how
// fast it goes, not kept: the k-th last stroke was so many metres ago, and the
// puff has hung there since.
steam_add :: proc(s: ^draw.Shapes, t: ^rail.Train) {
    LIFE :: f32(2.2) // seconds
    pace := abs(t.speed)
    if pace < 0.2 do return
    way := math.sign(t.speed)
    for c, i in t.cars do if c.vehicle.driver > 0 {
        stroke := math.TAU * c.vehicle.driver / 4
        run := way * (-c.rolled if c.turned else c.rolled) // the train's way
        since := run - math.floor(run / stroke) * stroke
        for ago := since; ago < pace * LIFE; ago += stroke {
            then := t^
            then.front -= way * ago
            place := rail.car_place(&then, i)
            age := ago / pace
            u := age / LIFE
            for p in c.vehicle.chimneys {
                at := (place * [4]f32{p.x, p.y, p.z, 1}).xyz
                at.y += age * (3 - age / 2)
                draw.shape_sphere(s, at, 0.35 + 1.1 * math.sqrt(u), {236, 236, 232, u8(110 * (1 - u))}, 8, 12)
            }
        }
    }
}

GAUGE :: f32(1.435)
@(private = "file") RAIL_WIDTH :: f32(0.067)
@(private = "file") RAIL_HEIGHT :: f32(0.16)
@(private = "file") SLEEPERS :: f32(0.65) // metres apart

// Rails, sleepers and ballast along a track, its heights the top of the rails.
// Once, into a mesh: it does not move.
track_shapes :: proc(s: ^draw.Shapes, t: ^rail.Track) {
    STEEL, WOOD, STONE :: [4]u8{128, 122, 116, 255}, [4]u8{84, 68, 54, 255}, [4]u8{128, 122, 112, 255}
    frame :: proc(t: ^rail.Track, at: f32) -> (p, side: [3]f32) {
        a, b := rail.track_at(t, at - 0.2), rail.track_at(t, at + 0.2)
        q := rail.track_at(t, at)
        d := linalg.normalize0([2]f32{b.x - a.x, b.y - a.y})
        return q.xzy, {-d.y, 0, d.x}
    }
    // a bar along the track: from `from` to `to` off its middle, between two heights
    bar :: proc(s: ^draw.Shapes, p, side, q, side2: [3]f32, from, to, low, high: f32, colour: [4]u8) {
        up := [3]f32{0, 1, 0}
        a, b := p + side * from, p + side * to
        c, d := q + side2 * to, q + side2 * from
        draw.shape_quad(s, a + up * high, b + up * high, c + up * high, d + up * high, colour)
        draw.shape_quad(s, a + up * low, a + up * high, d + up * high, d + up * low, colour)
        draw.shape_quad(s, b + up * high, b + up * low, c + up * low, c + up * high, colour)
    }
    n := max(int(t.length / SLEEPERS), 1)
    step := t.length / f32(n)
    for i in 0 ..< n {
        at := f32(i) * step
        p, side := frame(t, at)
        q, side2 := frame(t, at + step)
        for z in ([2]f32{-1, 1}) {
            inner, outer := z * GAUGE / 2, z * (GAUGE / 2 + RAIL_WIDTH)
            bar(s, p, side, q, side2, min(inner, outer), max(inner, outer), -RAIL_HEIGHT, 0, STEEL)
        }
        bar(s, p, side, q, side2, -1.9, 1.9, -0.6, -RAIL_HEIGHT - 0.09, STONE)
        m, across := frame(t, at + step / 2)
        along := [3]f32{across.z, 0, -across.x}
        bar(s, m - along * 0.13, across, m + along * 0.13, across, -1.3, 1.3, -0.4, -RAIL_HEIGHT, WOOD)
        for e in ([2]f32{-0.13, 0.13}) { // its ends along the track
            c := m + along * e
            draw.shape_quad(s, c - across * 1.3 + {0, -0.4, 0}, c + across * 1.3 + {0, -0.4, 0}, c + across * 1.3 + {0, -RAIL_HEIGHT, 0}, c - across * 1.3 + {0, -RAIL_HEIGHT, 0}, WOOD)
        }
    }
}
