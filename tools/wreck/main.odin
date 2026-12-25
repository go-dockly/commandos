package main

// A train on a bridge, to be blown up under it, through the game's camera.
//
//   odin run tools/wreck -o:speed
//   odin run tools/wreck -o:speed -- --front 60 --pier 3 --speed 9 --shot wreck.png --at 4
//   odin run tools/wreck -o:speed -- --front 60 --pier 3 --film folder --for 12     # every frame into the folder
//
//   SPACE      blow it up; again: as it was      1 .. 5   which pier
//   UP DOWN    the train faster, slower          S        a quarter as fast
//   LEFT RIGHT  turn the view, wheel zoom        B        what is reckoned with: boxes

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"

import "vendor:wgpu"

import "../../../owgpu/draw"
import "../../../owgpu/gpu"
import "../../../owgpu/window"

import "../../camera"
import "../../planedraw"
import "../../rail"
import "../../raildraw"
import "../../render"
import "../../wreck"
import "../../wreckdraw"

STEP :: f32(1.0 / 30)
// The bridge from x = 0 on; the track begins so far before it.
LONG :: f32(126)
SPANS :: 6
BEFORE :: f32(300)
DEEP :: f32(28)
WATER :: f32(-DEEP + 0.4)

// Two banks and a river between them.
valley :: proc(_: rawptr, at: [2]f32) -> f32 {
    e := min(at.x, LONG - at.x)
    if e < 0 do return -0.6
    slope := -3.4 - e * 1.05
    river := abs(at.x - LONG / 2 - 6 * planedraw.smooth(-60, 60, at.y))
    return max(slope, -DEEP + 1.4 * planedraw.smooth(7, 12, river) - 1)
}

main :: proc() {
    shot, film := "", ""
    front, speed, at, wait := f32(40), f32(9), f32(0), f32(1.5)
    seconds, height, turn := f64(12), f32(62), f32(25)
    pier := 3
    boxes := false
    for i := 1; i < len(os.args); i += 1 {
        next := os.args[i + 1] if i + 1 < len(os.args) else ""
        switch os.args[i] {
        case "--shot":  shot = next; i += 1
        case "--film":  film = next; i += 1
        case "--front": front, _ = strconv.parse_f32(next); i += 1 // metres onto the bridge, as it goes off
        case "--speed": speed, _ = strconv.parse_f32(next); i += 1
        case "--pier":  pier, _ = strconv.parse_int(next); i += 1
        case "--at":    at, _ = strconv.parse_f32(next); i += 1 // seconds after the blast; below 0: before
        case "--wait":  wait, _ = strconv.parse_f32(next); i += 1 // a film's seconds before it
        case "--for":   seconds, _ = strconv.parse_f64(next); i += 1
        case "--view":  height, _ = strconv.parse_f32(next); i += 1
        case "--turn":  turn, _ = strconv.parse_f32(next); i += 1
        case "--boxes": boxes = true
        case:
            fmt.eprintfln("unknown: %s", os.args[i])
            os.exit(2)
        }
    }
    pier = clamp(pier, 1, SPANS - 1)

    NAMES :: [3]string{"locomotive", "freight_wagon_covered", "freight_wagon_open"}
    MASSES := [3]f32{90, 24, 12}
    vehicles: [3]rail.Vehicle
    for name, i in NAMES {
        path, _ := filepath.join({"../models/train", fmt.tprintf("%s.glb", name)}, context.temp_allocator)
        err: string
        if vehicles[i], err = rail.vehicle_load(path, MASSES[i]); err != "" {
            fmt.eprintfln("%s: %s", path, err)
            os.exit(1)
        }
    }
    engine, covered, open := &vehicles[0], &vehicles[1], &vehicles[2]

    hidden := shot != "" || film != ""
    g, ok := window.open("wreck", 1280, 720, {vsync = true, hidden = hidden})
    if !ok do os.exit(1)
    defer window.close()
    solid, solid_ok := draw.solid_init(g)
    if !solid_ok do os.exit(1)
    depth: draw.Depth
    machines := make(map[^rail.Vehicle]raildraw.Machine)
    for &v in vehicles do machines[&v] = raildraw.machine_make(g, &solid, v.model)
    effects := planedraw.effects_make(g, &solid)

    track := rail.track_make({{-BEFORE, 0, 0}, {0, 0, 0}, {LONG, 0, 0}, {LONG + BEFORE, 0, 0}})
    banks: [2]rail.Track
    banks[0], banks[1] = rail.track_make({{-BEFORE, 0, 0}, {0, 0, 0}}), rail.track_make({{LONG, 0, 0}, {LONG + BEFORE, 0, 0}})
    ground := land(g, &banks)

    train: rail.Train
    w: wreck.Wreck
    scene: wreckdraw.Scene
    charge: Maybe([3]f32)
    begin :: proc(train: ^rail.Train, w: ^wreck.Wreck, scene: ^wreckdraw.Scene, charge: ^Maybe([3]f32), track: ^rail.Track, cars: []rail.Car, front, speed: f32) {
        rail.train_destroy(train)
        wreck.destroy(w)
        wreckdraw.destroy(scene)
        charge^ = nil
        train^ = rail.train_make(track, front, cars)
        train.speed, train.target = speed, speed
        w^ = whole(train)
    }
    cars := []rail.Car{{vehicle = engine}, {vehicle = covered}, {vehicle = open}, {vehicle = open}, {vehicle = covered, turned = true}}
    // so that its front is `front` metres onto the bridge when it goes off
    lead := (-at if at < 0 else 0) if shot != "" else (wait if film != "" else 6)
    begin(&train, &w, &scene, &charge, &track, cars, BEFORE + front - speed * lead, speed)

    blast :: proc(train: ^rail.Train, w: ^wreck.Wreck, charge: ^Maybe([3]f32), pier: int) {
        wreck.destroy(w)
        w^ = whole(train)
        if p, has := wreck.charge_at(w, pier); has do charge^ = p
        wreck.blow(w, pier)
    }
    if shot != "" && at >= 0 {
        blast(&train, &w, &charge, pier)
        for t := f32(0); t < at; t += STEP {
            wreck.update(&w, STEP)
            wreckdraw.record(&scene, &w)
        }
    }

    look := camera.init({LONG / 2, -11, 0}, height)
    look.azimuth, look.min_view_height = turn, 4
    slow := false
    frame := 0
    for window.poll() {
        if window.pressed(.ESCAPE) do break
        dt := STEP if hidden else min(window.dt(), 0.1)
        if window.pressed(.S) do slow = !slow
        if window.pressed(.B) do boxes = !boxes
        for i in 0 ..< SPANS - 1 do if window.pressed(window.Key(int(window.Key.ONE) + i)) do pier = i + 1
        if window.pressed(.UP) do train.target += 1
        if window.pressed(.DOWN) do train.target = max(train.target - 1, 0)
        if window.down(.LEFT) do look.azimuth -= 60 * dt
        if window.down(.RIGHT) do look.azimuth += 60 * dt
        blown := charge != nil
        if window.pressed(.SPACE) || film != "" && !blown && f32(frame) * STEP >= wait {
            if blown do begin(&train, &w, &scene, &charge, &track, cars, BEFORE + front - speed * 6, speed)
            else do blast(&train, &w, &charge, pier)
        }
        pace := dt / 4 if slow else dt
        switch {
        case shot != "":
        case charge != nil:
            wreck.update(&w, pace)
            if w.over do w.time += pace // the dust still settles
            wreckdraw.record(&scene, &w)
        case:
            rail.train_update(&train, pace)
            if train.front - rail.train_length(&train) > BEFORE + LONG + 60 do train.front = BEFORE - 40
        }
        camera.update(&look, dt)
        if shot != "" do window.capture(shot)
        if film != "" {
            path, _ := filepath.join({film, fmt.tprintf("%05d.png", frame)}, context.temp_allocator)
            window.capture(path)
        }

        if f, begun := window.frame_begin(); begun {
            vp := camera.view_projection(look, f32(f.w) / f32(f.h))
            draw.depth_ensure(g, &depth, f.w, f.h)
            pass := wgpu.CommandEncoderBeginRenderPass(f.enc, &{
                label = "wreck", colorAttachmentCount = 1,
                colorAttachments = &wgpu.RenderPassColorAttachment{view = f.view, loadOp = .Clear, storeOp = .Store, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED, clearValue = {0.45, 0.52, 0.36, 1}},
                depthStencilAttachment = &wgpu.RenderPassDepthStencilAttachment{view = depth.view, depthLoadOp = .Clear, depthStoreOp = .Discard, depthClearValue = 1},
            })
            draw.solid_add(&solid, ground, vp, 1, .Two_Sided, render.SUN)
            wreckdraw.bridge_add(g, &solid, &scene, &w, vp, render.SUN)
            if charge != nil {
                wreckdraw.train_add(&solid, &w, machines, vp, render.SUN)
                wreckdraw.effects_add(&solid, &effects, &scene, &w, charge, WATER, vp)
            } else {
                raildraw.train_add(&solid, &train, machines, vp, render.SUN)
                raildraw.steam_add(&solid, &train)
            }
            if boxes do for &b in w.bodies do if !b.gone do box_lines(&solid, &b)
            draw.solid_draw(g, &solid, pass, vp)
            wgpu.RenderPassEncoderEnd(pass)
            wgpu.RenderPassEncoderRelease(pass)
            if !window.frame_end(f) do os.exit(1)
        }
        free_all(context.temp_allocator)
        frame += 1
        if shot != "" || film != "" && f64(frame) * f64(STEP) >= seconds do break
    }
    if gpu.errors > 0 do os.exit(1)
}

// The train where it is and the bridge as it stood.
whole :: proc(train: ^rail.Train) -> wreck.Wreck {
    w := wreck.make_wreck(train, {valley, nil})
    wreck.bridge_add(&w, {from = BEFORE, to = BEFORE + LONG, spans = SPANS, width = 3.6, depth = 2.4, pier = {2.4, 4}})
    return w
}

land :: proc(g: ^gpu.Device, banks: ^[2]rail.Track) -> draw.Solid_Mesh {
    s: draw.Shapes
    defer draw.shapes_destroy(&s)
    N :: f32(2)
    for x := f32(-120); x < LONG + 120; x += N do for z := f32(-110); z < 110; z += N {
        a, b := valley(nil, {x, z}), valley(nil, {x + N, z})
        c, d := valley(nil, {x + N, z + N}), valley(nil, {x, z + N})
        r := planedraw.chance(5, int(x) * 7919 + int(z)).x
        steep := clamp(max(abs(a - b), abs(a - d)) / N, 0, 1)
        grass, rock := [3]f32{112, 126, 84}, [3]f32{138, 128, 108}
        k := grass + (rock - grass) * steep
        k *= 0.94 + 0.10 * r
        draw.shape_quad(&s, {x, a, z}, {x, d, z + N}, {x + N, c, z + N}, {x + N, b, z}, {u8(k.r), u8(k.g), u8(k.b), 255})
    }
    draw.shape_quad(&s, {30, WATER - 0.8, -110}, {30, WATER - 0.8, 110}, {LONG - 30, WATER - 0.8, 110}, {LONG - 30, WATER - 0.8, -110}, {92, 122, 134, 255})
    for &t in banks do raildraw.track_shapes(&s, &t)
    return draw.solid_mesh(g, s.opaque[:])
}

box_lines :: proc(s: ^draw.Shapes, b: ^wreck.Body) {
    corner :: proc(b: ^wreck.Body, k: int) -> [3]f32 {
        return wreck.to_world(b, {b.hi.x if k & 1 != 0 else b.lo.x, b.hi.y if k & 2 != 0 else b.lo.y, b.hi.z if k & 4 != 0 else b.lo.z})
    }
    for k in 0 ..< 8 do for bit in ([]int{1, 2, 4}) do if k & bit == 0 do draw.shape_line(s, corner(b, k), corner(b, k | bit), {255, 230, 0, 255})
}
