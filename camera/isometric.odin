
package camera

import "core:math"

import "../../owgpu/draw"
import "../../owgpu/window"

Isometric :: struct {
    position: [3]f32,
    target: [3]f32,
    azimuth: f32,
    elevation: f32,
    view_height: f32,
    min_view_height: f32,
    max_view_height: f32,
    follow_speed: f32,
    pan_speed: f32,
    follows: bool,
    dragging: bool,
}

DEFAULT_AZIMUTH :: 45.0
DEFAULT_ELEVATION :: 38.0
DEFAULT_VIEW_HEIGHT :: 32.0

init :: proc(
    target: [3]f32 = {0, 0, 0},
    view_height: f32 = DEFAULT_VIEW_HEIGHT,
) -> Isometric {
    c := Isometric{
        target = target,
        azimuth = DEFAULT_AZIMUTH,
        elevation = DEFAULT_ELEVATION,
        view_height = view_height,
        min_view_height = 10.0,
        max_view_height = 70.0,
        follow_speed = 8.0,
        pan_speed = 1.0,
        follows = false,
    }

    rebuild(&c)
    return c
}

rebuild :: proc(c: ^Isometric) {
    az := c.azimuth * math.PI / 180.0
    el := c.elevation * math.PI / 180.0

    distance := max(c.view_height * 1.5, 30.0)
    horizontal := distance * math.cos(el)

    c.position = {
        c.target.x + horizontal * math.sin(az),
        c.target.y + distance * math.sin(el),
        c.target.z + horizontal * math.cos(az),
    }
}

NEAR :: 0.05
FAR  :: 1000

// Projection times view, for a picture of this width over height. Clip depth
// 0 to 1, as WebGPU has it.
view_projection :: proc(c: Isometric, aspect: f32) -> draw.Mat4 {
    half := c.view_height * 0.5
    return draw.ortho(-half * aspect, half * aspect, -half, half, NEAR, FAR) *
        draw.look_at(c.position, c.target, {0, 1, 0})
}

follow :: proc(
    c: ^Isometric,
    target: [3]f32,
    dt: f32,
) {
    if !c.follows do return

    alpha := 1.0 - math.exp(-c.follow_speed * dt)

    c.target.x += (target.x - c.target.x) * alpha
    c.target.y += (target.y - c.target.y) * alpha
    c.target.z += (target.z - c.target.z) * alpha

    rebuild(c)
}

update :: proc(c: ^Isometric, dt: f32) {
    wheel := window.wheel().y

    if wheel != 0 {
        c.view_height = math.clamp(
            c.view_height - wheel * 2.0,
            c.min_view_height,
            c.max_view_height,
        )
    }

    if window.shift_down() && window.button_down(.LEFT) {
        if !c.dragging {
            c.dragging = true
        } else {
            delta := window.mouse_delta()
            size := window.size()

            aspect := size.x / max(size.y, 1.0)

            world_per_pixel := c.view_height / max(size.y, 1.0)

            az := c.azimuth * math.PI / 180.0

            right := [3]f32{
                math.cos(az), 0, -math.sin(az),
            }

            forward := [3]f32{
                -math.sin(az), 0, -math.cos(az),
            }

            pan_x := -delta.x * world_per_pixel * aspect
            pan_z := delta.y * world_per_pixel

            c.target += right * pan_x + forward * pan_z
        }
    } else {
        c.dragging = false
    }

    rebuild(c)
}
