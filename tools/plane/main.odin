package main

// A parked plane to look at and to blow up, through the game's camera.
//
//   odin run tools/plane                                # ../models/plane/he111_a1_lt.gltf
//   odin run tools/plane -- ../models/plane/he111_1g_kl.gltf
//   odin run tools/plane -- --blow wing_l --shot blast.png --at 1.5
//   odin run tools/plane -- --blow nose --film folder --for 8     # every frame into the folder
//
//   1 2 3 ..  blow it up from there     SPACE  as it was
//   LEFT RIGHT  turn the view, wheel zoom       B  what is in the way

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"

import "vendor:wgpu"

import "../../../owgpu/draw"
import "../../../owgpu/gpu"
import "../../../owgpu/window"

import "../../camera"
import "../../plane"
import "../../planedraw"
import "../../render"

STEP :: f32(1.0 / 30)

main :: proc() {
    path, shot, film, blow := "../models/plane/he111_a1_lt.gltf", "", "", ""
    at, wait, seconds := f32(0), f32(0), f64(8)
    height, turn, lift := f32(30), f32(camera.DEFAULT_AZIMUTH), f32(1.5)
    boxes := false
    for i := 1; i < len(os.args); i += 1 {
        next := os.args[i + 1] if i + 1 < len(os.args) else ""
        switch os.args[i] {
        case "--shot": shot = next; i += 1
        case "--film": film = next; i += 1
        case "--blow": blow = next; i += 1
        case "--at":   at, _ = strconv.parse_f32(next); i += 1 // seconds after the blast; below 0: before
        case "--for":  seconds, _ = strconv.parse_f64(next); i += 1
        case "--wait": wait, _ = strconv.parse_f32(next); i += 1 // a film's seconds before it
        case "--view": height, _ = strconv.parse_f32(next); i += 1
        case "--turn": turn, _ = strconv.parse_f32(next); i += 1
        case "--lift": lift, _ = strconv.parse_f32(next); i += 1
        case "--boxes": boxes = true
        case:          path = os.args[i]
        }
    }
    model, err := plane.load(path)
    if err != "" {
        fmt.eprintfln("%s: %s", path, err)
        os.exit(1)
    }
    defer plane.destroy(&model)
    chosen := 0
    for s, i in model.spots {
        fmt.printfln("%d: %s", i + 1, s.name)
        if s.name == blow do chosen = i
    }

    hidden := shot != "" || film != ""
    g, ok := window.open("plane", 1280, 720, {vsync = true, hidden = hidden})
    if !ok do os.exit(1)
    defer window.close()
    solid, solid_ok := draw.solid_init(g)
    if !solid_ok do os.exit(1)
    depth: draw.Depth
    machine := planedraw.machine_make(g, &solid, &model)
    effects := planedraw.effects_make(g, &solid)
    shapes: draw.Shapes
    draw.shape_quad(&shapes, {-300, 0, -300}, {-300, 0, 300}, {300, 0, 300}, {300, 0, -300}, {118, 132, 92, 255})
    draw.shape_quad(&shapes, {-60, 0.01, -14}, {-60, 0.01, 14}, {60, 0.01, 14}, {60, 0.01, -14}, {158, 156, 146, 255})
    ground := draw.solid_mesh(g, shapes.opaque[:])
    draw.shapes_destroy(&shapes)

    stand := plane.place(0, 0, 0, 0)
    state := plane.State{spot = chosen, blown = blow != "" && at >= 0 && film == "", time = max(at, 0)}
    look := camera.init({0, lift, 0}, height)
    look.azimuth, look.min_view_height = turn, 2

    frame := 0
    for window.poll() {
        if window.pressed(.ESCAPE) do break
        dt := STEP if hidden else min(window.dt(), 0.1)
        for i in 0 ..< min(len(model.spots), 9) do if window.pressed(window.Key(int(window.Key.ONE) + i)) do state = {blown = true, spot = i}
        if window.pressed(.SPACE) do state = {}
        if window.pressed(.B) do boxes = !boxes
        if window.down(.LEFT) do look.azimuth -= 60 * dt
        if window.down(.RIGHT) do look.azimuth += 60 * dt
        if state.blown && shot == "" do state.time += dt
        if film != "" && blow != "" && !state.blown && f32(frame) * STEP >= wait do state = {blown = true, spot = chosen}
        camera.update(&look, dt)
        if shot != "" do window.capture(shot)
        if film != "" {
            to, _ := filepath.join({film, fmt.tprintf("%05d.png", frame)}, context.temp_allocator)
            window.capture(to)
        }

        if f, begun := window.frame_begin(); begun {
            vp := planedraw.moved(camera.view_projection(look, f32(f.w) / f32(f.h)), planedraw.shake(&model, state))
            draw.depth_ensure(g, &depth, f.w, f.h)
            pass := wgpu.CommandEncoderBeginRenderPass(f.enc, &{
                label = "plane", colorAttachmentCount = 1,
                colorAttachments = &wgpu.RenderPassColorAttachment{view = f.view, loadOp = .Clear, storeOp = .Store, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED, clearValue = {0.45, 0.52, 0.36, 1}},
                depthStencilAttachment = &wgpu.RenderPassDepthStencilAttachment{view = depth.view, depthLoadOp = .Clear, depthStoreOp = .Discard, depthClearValue = 1},
            })
            draw.solid_add(&solid, ground, vp, 1, .Two_Sided)
            planedraw.plane_add(&solid, &machine, &model, state, stand, vp, render.SUN)
            planedraw.effects_add(&solid, &effects, &model, state, stand, vp)
            if boxes do for b in plane.in_the_way(&model, state) do planedraw.box_lines(&solid, plane.box_on_map(stand, b))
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
