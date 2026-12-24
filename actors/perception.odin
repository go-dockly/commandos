
package actors

import "../gamemap"
import "../mission"
import "../geom"
import "core:math"

Vision_Config :: struct {
    range: f32,
    // Cosine of the half-angle of the field of view.
    // 90-degree FOV = cos(45 degrees) = 0.70710678.
    fov_cos: f32,
}

VISION_DEFAULT :: Vision_Config{
    range = 24.0,
    fov_cos = 0.70710678,
}

PERCEPTION_EPSILON :: 0.00001

// Pure visibility query. Does not change guard or mission state.
//
// facing and positions are map metres in the top view.
// fov_cos is the cosine of the half-angle of the vision cone.
//
// Height decides sight: the observer's eye stands EYE above its
// floor (observer_h), the target's body points above its own (target_h) in
// its stance, and gamemap's ray against the solid spans decides. A guard in
// a tower sees over a wall; someone crouching behind a car is hidden, and
// anyone behind a train.
guard_can_see :: proc(
    observer: geom.Point,
    facing: geom.Point,
    target: geom.Point,
    level: ^mission.Mission,
    vision: Vision_Config,
    observer_h: f32 = 0,
    target_h: f32 = 0,
    target_stance := gamemap.Stance.Standing,
) -> bool {
    dx := target.x - observer.x
    dy := target.y - observer.y

    distance_sq := dx*dx + dy*dy

    if distance_sq <= PERCEPTION_EPSILON {
        return true
    }

    if distance_sq > vision.range * vision.range {
        return false
    }

    facing_length_sq := facing.x*facing.x + facing.y*facing.y
    if facing_length_sq <= PERCEPTION_EPSILON {
        return false
    }

    distance := math.sqrt(distance_sq)
    facing_length := math.sqrt(facing_length_sq)

    direction_x := dx / distance
    direction_y := dy / distance

    facing_x := facing.x / facing_length
    facing_y := facing.y / facing_length

    dot := facing_x*direction_x + facing_y*direction_y

    if dot < vision.fov_cos {
        return false
    }

    eye := gamemap.eye_point({observer.x, observer.y, observer_h}, .Standing)
    // any part of him, past the map's solids and the trains
    for part in gamemap.BODY[target_stance] {
        p := [3]f32{target.x, target.y, target_h + part}
        if gamemap.can_see(&level.game_map, eye, p) && !mission.traffic_hides(level, eye, p) do return true
    }
    return false
}
