
package game

import "core:mem"
import "core:testing"

import "../gamemap"
import "../mission"
import "../nav"
import "../geom"

// Loads the real mission.json and checks the mission is winnable on the
// actual map: from the spawn, the player can reach a spot from which the
// objective can be interacted with, and a spot inside the extraction zone.
//
// This guards against data or tuning changes (moving the objective, resizing
// OBJECTIVE_INTERACT_RADIUS, adding cover) that would silently make the first
// mission impossible. The hand-built missions in mission_flow_test.odin
// cannot catch that.

// True if some cell centre within `reach` of `target` can be reached from
// `from` on the ground, using the same A* that the guards use.
cell_within_reach :: proc(
    level: ^mission.Mission,
    from: geom.Point,
    target: geom.Point,
    reach: f32,
) -> bool {
    m := &level.game_map
    min_x := max(int((target.x - reach) / m.cell) - 1, 0)
    max_x := min(int((target.x + reach) / m.cell) + 1, m.w - 1)
    min_y := max(int((target.y - reach) / m.cell) - 1, 0)
    max_y := min(int((target.y + reach) / m.cell) + 1, m.h - 1)

    for y in min_y..=max_y {
        for x in min_x..=max_x {
            c := gamemap.cell_centre(m, x, y)
            centre := geom.Point{c.x, c.y}

            dx := centre.x - target.x
            dy := centre.y - target.y
            if dx*dx + dy*dy > reach*reach {
                continue
            }

            // Cells without a floor are rejected immediately by find_path,
            // so only genuinely open cells cost a search.
            path := nav.find_path(level, from, centre)
            if path.found {
                return true
            }
        }
    }

    return false
}

spawn_blocked :: proc(level: ^mission.Mission) -> bool {
    blocked, _ := mission.step_collides(level, level.player_spawn, mission.MAP_BODY_RADIUS, 0)
    return blocked
}

@(test)
test_real_mission_objective_and_extraction_are_reachable_from_spawn :: proc(t: ^testing.T) {
    // Everything allocated while loading and searching goes into a scratch
    // arena, so the test runner's leak tracking has nothing to report.
    outer := context.allocator
    backing := make([]byte, 8 * 1024 * 1024, outer)
    defer delete(backing, outer)

    arena: mem.Arena
    mem.arena_init(&arena, backing)
    context.allocator = mem.arena_allocator(&arena)

    level, loaded := mission.load("mission/eagle/mission.json")
    testing.expect(
        t,
        loaded,
        "could not load mission.json; run the tests from the repository root",
    )
    if !loaded {
        return
    }
    defer mission.destroy(&level)

    testing.expect(t, mission_has_objective(&level))
    testing.expect(t, level.extraction.radius > 0)
    testing.expect(
        t,
        !spawn_blocked(&level),
        "player spawn is inside solid geometry",
    )

    objective := geom.Point{level.objective.x, level.objective.y}
    extraction := geom.Point{level.extraction.x, level.extraction.y}

    testing.expect(
        t,
        cell_within_reach(
            &level,
            level.player_spawn,
            objective,
            OBJECTIVE_INTERACT_RADIUS,
        ),
        "no reachable position within OBJECTIVE_INTERACT_RADIUS of the objective",
    )

    testing.expect(
        t,
        cell_within_reach(
            &level,
            level.player_spawn,
            extraction,
            level.extraction.radius,
        ),
        "no reachable position inside the extraction zone",
    )
}
