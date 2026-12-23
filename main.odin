
package main

import "core:fmt"
import "core:os"

import "../owgpu/gpu"
import "../owgpu/window"

import "camera"
import "game"
import "mission"
import "nav"
import "render"

// Translates the keyboard into one frame of simulation input.
input_poll :: proc() -> game.Input {
    input := game.Input{
        sneak = window.down(.LEFT_CONTROL),
        run = window.down(.LEFT_SHIFT),
        interact = window.pressed(.E),
        restart = window.pressed(.R),
    }

    if window.down(.W) do input.move.y -= 1
    if window.down(.S) do input.move.y += 1
    if window.down(.A) do input.move.x -= 1
    if window.down(.D) do input.move.x += 1

    return input
}

main :: proc() {
    // ./commandos path/to/mission.json   (e.g. a mission exported by sandtable)
    // --shot picture.png: the first frame as a picture, without a window
    mission_path := "mission/eagle/mission.json"
    shot := ""
    for i := 1; i < len(os.args); i += 1 {
        if os.args[i] == "--shot" && i + 1 < len(os.args) {
            i += 1
            shot = os.args[i]
        } else {
            mission_path = os.args[i]
        }
    }

    // first: a bad file should fail before a window opens
    level, mission_ok := mission.load(mission_path)
    if !mission_ok {
        os.exit(1)
    }

    world := game.world_init(level)
    defer game.world_destroy(&world)

    g, window_ok := window.open("Operation Eagle Nest - Greybox", 1280, 720, {vsync = true, hidden = shot != ""})
    if !window_ok do os.exit(1)
    defer window.close()

    r: render.Renderer
    if !render.init(&r, g, world) do os.exit(1)
    defer render.destroy(&r)

    cam := camera.init(render.point_to_world(world.player.position, world.player.h + 1), 65)
    cam.follows = true

    nav_debug_path := nav.Path{}
    defer delete(nav_debug_path.points)

    if shot != "" do window.capture(shot)

    for window.poll() {
        if window.pressed(.ESCAPE) do break

        dt := window.dt()

        // Toggle camera follow with F.
        if window.pressed(.F) {
            cam.follows = !cam.follows
        }

        game.update(&world, input_poll(), dt)

        // Recalculate a debug path for the west guard on demand.
        if window.pressed(.P) {
            delete(nav_debug_path.points)
            nav_debug_path = nav.Path{}

            if len(world.guards) > 0 {
                guard := &world.guards[0]

                if len(guard.patrol.points) > 0 &&
                   guard.patrol.target_index >= 0 &&
                   guard.patrol.target_index < len(guard.patrol.points) {
                    nav_debug_path = nav.find_path(
                        &world.level,
                        guard.position,
                        guard.patrol.points[guard.patrol.target_index],
                        start_h = guard.h,
                        goal_h = guard.route_h,
                    )
                }
            }
        }

        camera.update(&cam, dt)
        camera.follow(&cam, render.point_to_world(world.player.position, world.player.h + 1), dt)

        if f, ok := window.frame_begin(); ok {
            view_projection := camera.view_projection(cam, f32(f.w) / f32(f.h))
            render.frame(&r, f.enc, f.view, f.w, f.h, window.size(), window.scale(), view_projection, world, nav_debug_path)
            if !window.frame_end(f) do os.exit(1)
        }

        free_all(context.temp_allocator)
        if shot != "" do break
    }

    if gpu.errors > 0 {
        fmt.eprintfln("%d wgpu errors (the first are printed above)", gpu.errors)
        if shot != "" do os.exit(1)
    }
}
