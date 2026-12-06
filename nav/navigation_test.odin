package nav

import "core:testing"
import "../mission"
import "../testmap"

@(private = "file")
open_level :: proc() -> mission.Mission {
    m := testmap.flat(40, 40)
    return testmap.level(&m)
}

@(test)
test_navigation_finds_direct_path :: proc(t: ^testing.T) {
    level := open_level()
    defer mission.destroy(&level)

    path := find_path(
        &level,
        {10.5, 10.5},
        {15.5, 15.5},
    )
    defer path_destroy(&path)

    testing.expect(t, path.found)
    testing.expect(t, len(path.points) > 0)
    testing.expect(t, path.points[0].x == 10.5)
    testing.expect(t, path.points[len(path.points)-1].x == 15.5)
    testing.expect(t, path.points[len(path.points)-1].y == 15.5)
}

@(test)
test_navigation_routes_around_building :: proc(t: ^testing.T) {
    m := testmap.flat(40, 40)
    testmap.building(&m, 12, 10, 5, 5)
    level := testmap.level(&m)
    defer mission.destroy(&level)

    path := find_path(
        &level,
        {10.5, 12.5},
        {18.5, 12.5},
    )
    defer path_destroy(&path)

    testing.expect(t, path.found)

    for point in path.points {
        blocked, _ := mission.step_collides(&level, point, mission.MAP_BODY_RADIUS, 0)
        testing.expect(t, !blocked)
    }
}

@(test)
test_navigation_does_not_cut_diagonal_corners :: proc(t: ^testing.T) {
    // two crates touching at a corner: the diagonal between them is shut
    m := testmap.flat(40, 40)
    testmap.crate(&m, 11, 10, 1, 1)
    testmap.crate(&m, 10, 11, 1, 1)
    level := testmap.level(&m)
    defer mission.destroy(&level)

    path := find_path(
        &level,
        {10.5, 10.5},
        {11.5, 11.5},
    )
    defer path_destroy(&path)

    testing.expect(t, path.found)
    testing.expect(t, len(path.points) > 2)
}

@(test)
test_navigation_rejects_blocked_goal :: proc(t: ^testing.T) {
    m := testmap.flat(40, 40)
    testmap.building(&m, 20, 20, 2, 2)
    level := testmap.level(&m)
    defer mission.destroy(&level)

    path := find_path(
        &level,
        {10.5, 10.5},
        {20.5, 20.5},
    )
    defer path_destroy(&path)

    testing.expect(t, !path.found)
    testing.expect(t, len(path.points) == 0)
}

@(test)
test_navigation_rejects_out_of_bounds_positions :: proc(t: ^testing.T) {
    level := open_level()
    defer mission.destroy(&level)

    path := find_path(
        &level,
        {-1, 10},
        {10, 10},
    )
    defer path_destroy(&path)

    testing.expect(t, !path.found)
}
