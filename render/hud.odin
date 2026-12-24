package render

import "core:strings"

import "../game"
import "../../owgpu/draw"

// 2D overlay, in points. Like render.odin, it only reads the World.
hud_draw :: proc(c: ^draw.Canvas, world: game.World) {
    draw.canvas_text(c, strings.to_upper(world.level.title, context.temp_allocator), 20, 20, 24, DARKGRAY)
    draw.canvas_text(c, "WASD: move   Ctrl: sneak (crouch)   Shift: run   E: interact, take a ladder, a wagon   R: restart", 20, 54, 18, DARKGRAY)
    draw.canvas_text(c, "F: camera follow   P: calculate guard path   Shift + drag: pan   Trackpad scroll: zoom", 20, 78, 18, DARKGRAY)

    if world.level.objective.id != "" {
        if world.objective_complete {
            draw.canvas_text(c, "OBJECTIVE COMPLETE - reach the extraction zone", 20, 102, 20, DARKGREEN)
        } else {
            draw.canvas_text(c, "OBJECTIVE: retrieve the documents (press E near them)", 20, 102, 20, DARKGRAY)
        }
    }

    switch world.outcome {
    case .PLAYING:
        // No banner while the mission is running, but what E does at a wagon.
        w := world
        if hint := game.ride_hint(&w); hint != "" do draw.canvas_text(c, hint, 20, 134, 24, DARKBLUE)
    case .SUCCESS:
        draw.canvas_text(c, "MISSION COMPLETE - press R to restart", 20, 134, 30, DARKGREEN)
    case .FAILED:
        draw.canvas_text(c, "HIT BY A TRAIN - press R to restart" if world.run_over else "CAUGHT - press R to restart", 20, 134, 30, MAROON)
    }
}
