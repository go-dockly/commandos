package render

import "core:fmt"
import "core:strings"

import "../game"
import "../mission"
import "../../owgpu/draw"

// 2D overlay, in points. Like render.odin, it only reads the World.
hud_draw :: proc(c: ^draw.Canvas, world: game.World) {
    draw.canvas_text(c, strings.to_upper(world.level.title, context.temp_allocator), 20, 20, 24, DARKGRAY)
    draw.canvas_text(c, "WASD: move   Ctrl: sneak (crouch)   Shift: run   E: interact, take a ladder, a wagon, lay a charge   R: restart", 20, 54, 18, DARKGRAY)
    draw.canvas_text(c, "F: camera follow   P: calculate guard path   Shift + drag: pan   Trackpad scroll: zoom", 20, 78, 18, DARKGRAY)

    if world.level.objective.id != "" {
        if world.objective_complete {
            draw.canvas_text(c, "OBJECTIVE COMPLETE - reach the extraction zone", 20, 102, 20, DARKGREEN)
        } else if world.level.objective.kind == mission.DESTROY {
            draw.canvas_text(c, "OBJECTIVE: blow up the aircraft (press E at a wheel bay or under the nose)", 20, 102, 20, DARKGRAY)
        } else {
            draw.canvas_text(c, "OBJECTIVE: retrieve the documents (press E near them)", 20, 102, 20, DARKGRAY)
        }
    }

    switch world.outcome {
    case .PLAYING:
        // No banner while the mission is running, but what E does at a wagon
        // or a plane, and how long a fuse has left.
        w := world
        hint := game.sabotage_hint(&w)
        if hint == "" do hint = game.ride_hint(&w)
        if hint != "" do draw.canvas_text(c, hint, 20, 134, 24, DARKBLUE)
        if left, ok := game.sabotage_fuse(&w); ok do draw.canvas_text(c, fmt.tprintf("CHARGE SET - %.0f s - get clear", left + 0.5), 20, 166, 24, MAROON)
    case .SUCCESS:
        draw.canvas_text(c, "MISSION COMPLETE - press R to restart", 20, 134, 30, DARKGREEN)
    case .FAILED:
        why := "CAUGHT"
        if world.run_over do why = "HIT BY A TRAIN"
        if world.blown_up do why = "BLOWN UP WITH IT"
        draw.canvas_text(c, fmt.tprintf("%s - press R to restart", why), 20, 134, 30, MAROON)
    }
}
