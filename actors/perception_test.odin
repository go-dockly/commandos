package actors

import "core:testing"
import "../mission"
import "../testmap"

@(test)
test_guard_vision_range :: proc(t: ^testing.T) {
    level := open_level()
    defer mission.destroy(&level)

    visible := guard_can_see(
        at(0, 0),
        {1, 0},
        at(20, 0),
        &level,
        VISION_DEFAULT,
    )

    outside_range := guard_can_see(
        at(0, 0),
        {1, 0},
        at(25, 0),
        &level,
        VISION_DEFAULT,
    )

    testing.expect(t, visible)
    testing.expect(t, !outside_range)
}

@(test)
test_guard_vision_fov :: proc(t: ^testing.T) {
    level := open_level()
    defer mission.destroy(&level)

    directly_ahead := guard_can_see(
        at(0, 0),
        {1, 0},
        at(10, 0),
        &level,
        VISION_DEFAULT,
    )

    behind := guard_can_see(
        at(0, 0),
        {1, 0},
        at(-10, 0),
        &level,
        VISION_DEFAULT,
    )

    outside_cone := guard_can_see(
        at(0, 0),
        {1, 0},
        at(5, 8),
        &level,
        VISION_DEFAULT,
    )

    testing.expect(t, directly_ahead)
    testing.expect(t, !behind)
    testing.expect(t, !outside_cone)
}

@(test)
test_guard_vision_building_occlusion :: proc(t: ^testing.T) {
    m := testmap.flat(60, 60)
    testmap.building(&m, ORIGIN.x + 4, ORIGIN.y - 2, 2, 4)
    level := testmap.level(&m)
    defer mission.destroy(&level)

    visible := guard_can_see(
        at(0, 0),
        {1, 0},
        at(10, 0),
        &level,
        VISION_DEFAULT,
    )

    testing.expect(t, !visible)
}

// A wall along y from 0 to 20 with a gap from 8 to 12: two segments.
@(test)
test_guard_vision_wall_opening :: proc(t: ^testing.T) {
    m := testmap.flat(60, 60)
    testmap.wall(&m, ORIGIN.x + 10, ORIGIN.y + 0, 1, 8)
    testmap.wall(&m, ORIGIN.x + 10, ORIGIN.y + 12, 1, 8)
    level := testmap.level(&m)
    defer mission.destroy(&level)

    through_opening := guard_can_see(
        at(5, 10),
        {1, 0},
        at(15, 10),
        &level,
        VISION_DEFAULT,
    )

    through_solid_wall := guard_can_see(
        at(5, 5),
        {1, 0},
        at(15, 5),
        &level,
        VISION_DEFAULT,
    )

    testing.expect(t, through_opening)
    testing.expect(t, !through_solid_wall)
}
