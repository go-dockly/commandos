package main

// A train to look at, on a track of its own, through the game's camera.
//
//   odin run tools/train                       # models from ../models/train
//   odin run tools/train -- some/folder
//   odin run tools/train -- --shot train.png --at 12     # after 12 s; --view 4 --behind 15 --turn 90: closer, there
//
//   UP DOWN   faster, slower, backwards     SPACE  uncouple the last wagons
//   LEFT RIGHT  turn the view, wheel zoom   back onto them: coupled again
//   D         doors open, shut (--doors: open from the start)

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"

import "vendor:wgpu"

import "../../../owgpu/draw"
import "../../../owgpu/gpu"
import "../../../owgpu/window"

import "../../camera"
import "../../rail"
import "../../raildraw"
import "../../render"

STEP :: f32(1.0 / 30)

main :: proc() {
    folder, shot, film := "../models/train", "", ""
    at, seconds := f64(0), f64(10)
    open := false
    height, behind, turn := f32(24), f32(14), f32(camera.DEFAULT_AZIMUTH)
    for i := 1; i < len(os.args); i += 1 {
        next := os.args[i + 1] if i + 1 < len(os.args) else ""
        switch os.args[i] {
        case "--shot": shot = next; i += 1
        case "--film": film = next; i += 1 // every frame into this folder
        case "--at":   at, _ = strconv.parse_f64(next); i += 1
        case "--view": height, _ = strconv.parse_f32(next); i += 1
        case "--behind": behind, _ = strconv.parse_f32(next); i += 1
        case "--turn": turn, _ = strconv.parse_f32(next); i += 1
        case "--doors": open = true
        case "--for":  seconds, _ = strconv.parse_f64(next); i += 1
        case:          folder = os.args[i]
        }
    }

    NAMES :: [4]string{"locomotive", "freight_wagon_open", "freight_wagon_open_torn", "freight_wagon_covered"}
    MASSES := [4]f32{90, 12, 11, 24}
    vehicles: [4]rail.Vehicle
    for name, i in NAMES {
        path, _ := filepath.join({folder, fmt.tprintf("%s.glb", name)}, context.temp_allocator)
        err: string
        if vehicles[i], err = rail.vehicle_load(path, MASSES[i]); err != "" {
            fmt.eprintfln("%s: %s", path, err)
            os.exit(1)
        }
    }
    engine, wagon, torn, covered := &vehicles[0], &vehicles[1], &vehicles[2], &vehicles[3]

    hidden := shot != "" || film != ""
    g, ok := window.open("train", 1280, 720, {vsync = true, hidden = hidden})
    if !ok do os.exit(1)
    defer window.close()
    solid, solid_ok := draw.solid_init(g)
    if !solid_ok do os.exit(1)
    depth: draw.Depth
    machines := make(map[^rail.Vehicle]raildraw.Machine)
    for &v in vehicles do machines[&v] = raildraw.machine_make(g, &solid, v.model)

    // two straights and two bends, 90 m across: about the tightest a real line has in a yard
    track := rail.track_make({{0, 0, 0}, {40, 0, 0}, {80, 0, 0}, {120, 0, 0}, {151.8, 13.2, 0}, {165, 45, 0}, {151.8, 76.8, 0}, {120, 90, 0}, {80, 90, 0}, {40, 90, 0}, {0, 90, 0}, {-31.8, 76.8, 0}, {-45, 45, 0}, {-31.8, 13.2, 0}}, closed = true)
    shapes: draw.Shapes
    raildraw.track_shapes(&shapes, &track)
    draw.shape_quad(&shapes, {-300, -0.55, -300}, {-300, -0.55, 400}, {450, -0.55, 400}, {450, -0.55, -300}, {116, 132, 92, 255})
    line := draw.solid_mesh(g, shapes.opaque[:])
    draw.shapes_destroy(&shapes)

    train := rail.train_make(&track, 60, {{vehicle = engine}, {vehicle = covered}, {vehicle = wagon}, {vehicle = torn, turned = true}, {vehicle = covered, turned = true}, {vehicle = covered}})
    train.target = 7
    if open do train.doors = 1
    cut: rail.Train

    look := camera.init({0, 1.5, 0}, height)
    look.azimuth, look.min_view_height = turn, 2
    now := f64(0)
    simulate :: proc(train, cut: ^rail.Train, dt: f32) {
        rail.train_update(train, dt)
        rail.train_update(cut, dt)
        if len(cut.cars) > 0 && train.speed < cut.speed && rail.train_gap(train, cut) <= 0 {
            rail.train_couple(train, cut)
            train.target = 0
        }
    }
    for ; now < at; now += f64(STEP) do simulate(&train, &cut, STEP)

    frame := 0
    for window.poll() {
        if window.pressed(.ESCAPE) do break
        dt := STEP if hidden else min(window.dt(), 0.1)
        if window.pressed(.UP) do train.target += 1
        if window.pressed(.DOWN) do train.target -= 1
        if window.pressed(.SPACE) && len(cut.cars) == 0 && len(train.cars) > 3 do cut, _ = rail.train_uncouple(&train, len(train.cars) - 3)
        if window.pressed(.D) do open = !open
        train.doors = clamp(train.doors + (dt if open else -dt) / rail.DOORS, 0, 1)
        if window.down(.LEFT) do look.azimuth -= 60 * dt
        if window.down(.RIGHT) do look.azimuth += 60 * dt
        simulate(&train, &cut, dt)
        now += f64(dt)

        middle := rail.track_at(&track, train.front - behind)
        look.target = {middle.x, 1.5, middle.y}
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
                label = "train", colorAttachmentCount = 1,
                colorAttachments = &wgpu.RenderPassColorAttachment{view = f.view, loadOp = .Clear, storeOp = .Store, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED, clearValue = {0.45, 0.52, 0.36, 1}},
                depthStencilAttachment = &wgpu.RenderPassDepthStencilAttachment{view = depth.view, depthLoadOp = .Clear, depthStoreOp = .Discard, depthClearValue = 1},
            })
            draw.solid_add(&solid, line, vp, 1, .Two_Sided, render.SUN)
            raildraw.train_add(&solid, &train, machines, vp, render.SUN)
            raildraw.train_add(&solid, &cut, machines, vp, render.SUN)
            raildraw.steam_add(&solid, &train)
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
