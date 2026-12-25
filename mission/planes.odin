package mission

// The mission's parked planes, to blow up.
//
//   "planes": [
//     { "id": "bomber", "model": "../../../models/plane/he111_a1_lt.gltf", "x": 60, "y": 40, "facing": 90 }
//   ],
//   "objective": { "id": "sabotage", "type": "destroy", "plane": "bomber" }
//
// model      relative to the mission file. What a model has to be: plane/plane.odin
// x, y       where it stands, map metres; on the ground there
// facing     which way its nose points: degrees from the map's +x towards its +y,
//            as a guard's
//
// An objective of type "destroy" is done when its plane is blown up; without
// "plane", when all are.

import "core:fmt"
import "core:math/linalg"
import "core:path/filepath"

import "../plane"
import "../rail"

DESTROY :: "destroy"

Plane_Def :: struct {
    id: string,
    model: string,
    x: f32,
    y: f32,
    facing: f32,
}

// What the definitions came to: a model once, however many stand there.
Hangar :: struct {
    models: [dynamic]^plane.Model,
    paths: [dynamic]string,
    of: []^plane.Model, // a plane each
    at: []plane.Mat4,
}

// Loads the models and puts the planes on the ground. What is wrong, or "";
// temp allocated.
hangar_load :: proc(lvl: ^Mission, dir: string) -> (problem: string) {
    h := &lvl.hangar
    h.of = make([]^plane.Model, len(lvl.planes))
    h.at = make([]plane.Mat4, len(lvl.planes))
    next: for d, i in lvl.planes {
        floor, on := floor_at(lvl, {d.x, d.y})
        if !on do return fmt.tprintf("plane %q stands off the map", d.id)
        h.at[i] = plane.place(d.x, d.y, floor, d.facing)

        path := d.model
        if !filepath.is_abs(path) do path, _ = filepath.join({dir, d.model}, context.temp_allocator)
        for p, k in h.paths do if p == path {
            h.of[i] = h.models[k]
            continue next
        }
        m, err := plane.load(path)
        if err != "" do return fmt.tprintf("plane %q: %s: %s", d.id, path, err)
        append(&h.models, new_clone(m))
        append(&h.paths, fmt.aprint(path))
        h.of[i] = h.models[len(h.models) - 1]
    }
    if o := lvl.objective; o.kind == DESTROY {
        if len(lvl.planes) == 0 do return fmt.tprintf("objective %q: no planes to destroy", o.id)
        if o.plane != "" && plane_index(lvl, o.plane) < 0 do return fmt.tprintf("objective %q: no plane %q", o.id, o.plane)
    }
    return ""
}

hangar_destroy :: proc(h: ^Hangar) {
    for m in h.models {
        plane.destroy(m)
        free(m)
    }
    for p in h.paths do delete(p)
    delete(h.models)
    delete(h.paths)
    delete(h.of)
    delete(h.at)
    h^ = {}
}

plane_index :: proc(lvl: ^Mission, id: string) -> int {
    for d, i in lvl.planes do if d.id == id do return i
    return -1
}

// Puts planes and wrecks in everybody's way (traffic.odin). Call it when one
// went up, too: routes planned before are off then.
planes_stand :: proc(lvl: ^Mission, planes: []plane.State, trains: []rail.Run) {
    t := &lvl.traffic
    clear(&t.still)
    for s, i in planes do for f in plane.in_the_way(lvl.hangar.of[i], s) do append(&t.still, plane.box_on_map(lvl.hangar.at[i], f))
    close_cells(lvl, trains)
}

// The nearest place for a charge within reach of someone on the floor at h.
charge_spot :: proc(lvl: ^Mission, planes: []plane.State, p: [2]f32, h, reach: f32) -> (which, spot: int, ok: bool) {
    best := reach
    for s, i in planes {
        if s.armed || s.blown do continue
        for c, k in lvl.hangar.of[i].spots {
            at := plane.on_map(lvl.hangar.at[i], c.at)
            if h < at.z - BODY_HEIGHT - 1 || h > at.z do continue
            if off := linalg.length(at.xy - p); off < best do which, spot, ok, best = i, k, true, off
        }
    }
    return
}
