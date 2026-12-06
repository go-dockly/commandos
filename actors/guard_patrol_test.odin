package actors

import "core:testing"
import "core:fmt"

import "../mission"
import "../geom"
import "../testmap"

@(test)
test_guard_patrol_routes_around_adjacent_crates :: proc(t: ^testing.T) {
    m := testmap.flat(60, 60)
    testmap.crate(&m, 33, 42, 4, 3)
    testmap.crate(&m, 38, 45, 4, 3)
    level := testmap.level(&m)
    defer mission.destroy(&level)

    guard := test_guard(
        position = {25, 48},
        patrol = []geom.Point{
            {25, 48},
            {43.5, 49.5},
        },
        target_index = 1,
        speed = 3.2,
        pause_duration = 1.0,
    )

    guards := []Guard{guard}
    defer path_follower_clear(&guards[0].investigation)
    defer path_follower_clear(&guards[0].patrol.route)

    reached_waypoint := false

    for _ in 0..<1000 {
        guard_update(guards, &level, 0.05)

        testing.expect(
            t,
            !blocked_at(&level, guards[0].position),
        )

        if guards[0].patrol.target_index == 0 {
            reached_waypoint = true
            break
        }
    }

    if guards[0].patrol.route.index < len(guards[0].patrol.route.path) {
        next := guards[0].patrol.route.path[guards[0].patrol.route.index]
        fmt.printfln("  next node: %.2f, %.2f", next.x, next.y)
        fmt.printfln("  next node blocked: %v",
            blocked_at(&level, next),
        )
    }
    testing.expect(t, reached_waypoint)
}
