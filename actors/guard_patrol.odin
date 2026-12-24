package actors

import "../mission"
import "../nav"

// ---------------------------------------------------------------------------
// Patrol path preparation and update
// ---------------------------------------------------------------------------

guard_patrol_path_prepare :: proc(
    guard: ^Guard,
    level: ^mission.Mission,
) {
    if guard.patrol.route.ready &&
       guard.patrol.route.goal_x == guard.patrol.target_index {
        // We reuse goal_x to store the target_index we planned for.
        return
    }

    path_follower_clear(&guard.patrol.route)

    if guard.patrol.target_index < 0 ||
       guard.patrol.target_index >= len(guard.patrol.points) {
        return
    }

    path := nav.find_path(
        level,
        guard.position,
        guard.patrol.points[guard.patrol.target_index],
        start_h = guard.h,
        goal_h = guard.route_h,
        guard = true,
    )

    path_follower_take(&guard.patrol.route, path)
    guard.patrol.route.goal_x = guard.patrol.target_index
    guard.patrol.route.ready = true
}

guard_arrive :: proc(guard: ^Guard) {
    if len(guard.patrol.points) == 0 {
        return
    }
    path_follower_clear(&guard.patrol.route)
    guard.patrol.target_index =
        (guard.patrol.target_index + 1) % len(guard.patrol.points)
    guard.patrol.pause_remaining = guard.patrol.pause_duration
}

guard_patrol_update :: proc(
    guard: ^Guard,
    lvl: ^mission.Mission,
    dt: f32,
) {
    if dt <= 0 || guard.speed <= 0 {
        return
    }

    remaining_time := dt

    for remaining_time > 0 {
        if guard.patrol.pause_remaining > 0 {
            consumed := min(remaining_time, guard.patrol.pause_remaining)
            guard.patrol.pause_remaining -= consumed
            remaining_time -= consumed
            if remaining_time <= 0 {
                break
            }
        }

        guard_patrol_path_prepare(guard, lvl)

        if !guard.patrol.route.found {
            return
        }

        left, arrived := follow_path(
            guard,
            &guard.patrol.route,
            lvl,
            remaining_time,
        )
        remaining_time = left

        if arrived {
            guard_arrive(guard)
            // continue the loop so any leftover time is spent on the
            // next leg / pause
        } else if !guard.patrol.route.ready {
            // path was cleared by a collision
            return
        }
    }
}

// A guard with one point has a post: he stands there, and goes back to it
// from wherever a noise or an alert took him, and looks the way he should.
guard_post_update :: proc(guard: ^Guard, lvl: ^mission.Mission, dt: f32) {
    post := guard.patrol.points[0]
    dx, dy := post.x - guard.position.x, post.y - guard.position.y
    away := dx*dx + dy*dy > lvl.game_map.cell * lvl.game_map.cell
    if !away && !guard.patrol.route.ready do return

    guard_patrol_path_prepare(guard, lvl)
    if !guard.patrol.route.found do return
    if _, arrived := follow_path(guard, &guard.patrol.route, lvl, dt); arrived {
        path_follower_clear(&guard.patrol.route)
        guard.facing = guard.post_facing
    }
}
