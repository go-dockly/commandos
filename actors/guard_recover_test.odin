package actors

import "core:testing"

import "../mission"
import "../geom"
import "../testmap"

@(test)
test_guard_recovery_routes_around_building :: proc(t: ^testing.T) {
    m := testmap.flat(60, 60)
    testmap.building(&m, 12, 10, 5, 5)
    level := testmap.level(&m)
    defer mission.destroy(&level)

    guard := test_guard(
        position = {10.5, 12.5},
        awareness = Guard_Awareness{
            state = .RECOVERING,
            suspicion = 1,
            last_known_source = .SIGHT,
        },
        patrol = []geom.Point{
            {10.5, 12.5},
            {18.5, 12.5},
        },
        target_index = 1,
        speed = 3.5,
        pause_duration = 1,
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

        if guards[0].awareness.state == .UNAWARE {
            reached_waypoint = true
            break
        }
    }

    testing.expect(t, reached_waypoint)
    testing.expect(t, guards[0].position.x == 18.5)
    testing.expect(t, guards[0].position.y == 12.5)
    testing.expect(t, guards[0].awareness.suspicion == 0)
    testing.expect(t, guards[0].awareness.last_known_source == .NONE)
}


@(test)
test_guard_recovery_does_not_reset_when_path_unreachable :: proc(t: ^testing.T) {
    m := testmap.flat(60, 60)
    // a wall across the whole map: the patrol point is on the far side
    testmap.building(&m, 20, 0, 2, 60)
    level := testmap.level(&m)
    defer mission.destroy(&level)

    guard := test_guard(
        position = {10.5, 10.5},
        awareness = Guard_Awareness{
            state = .RECOVERING,
            suspicion = 1,
            last_known_source = .SIGHT,
        },
        patrol = []geom.Point{
            {10.5, 10.5},
            {30.5, 10.5},
        },
        target_index = 1,
        speed = 3.5,
        pause_duration = 1,
    )

    guards := []Guard{guard}
    defer path_follower_clear(&guards[0].investigation)
    defer path_follower_clear(&guards[0].patrol.route)

    for _ in 0..<100 {
        guard_update(guards, &level, 0.1)
    }

    testing.expect(t, guards[0].awareness.state == .RECOVERING)
    testing.expect(t, guards[0].awareness.suspicion == 1)
    testing.expect(t, guards[0].awareness.last_known_source == .SIGHT)
    testing.expect(t, guards[0].position.x < 20)
}
