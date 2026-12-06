
package nav

import "core:fmt"
import "core:math"
import "core:mem"
import "core:testing"
import "core:time"
import "../gamemap"
import "../mission"
import "../geom"
import "../testmap"

NAV_BENCH :: #config(NAV_BENCH, false)

BENCH_BURST_FRAMES :: 20
BENCH_FRAME_BUDGET_MS :: 16.6

bench_path :: proc(
    t: ^testing.T,
    label: string,
    level: ^mission.Mission,
    start, goal: geom.Point,
    iterations: int,
) {
    warm := find_path(level, start, goal)
    found := warm.found
    path_destroy(&warm)

    total_us: f64
    min_us: f64 = 1e18
    max_us: f64

    for _ in 0..<iterations {
        began := time.tick_now()
        path := find_path(level, start, goal)
        us := time.duration_microseconds(time.tick_since(began))

        total_us += us
        min_us = min(min_us, us)
        max_us = max(max_us, us)
        path_destroy(&path)
    }

    fmt.printf(
        "nav bench | %s | found=%v | avg %.1f us | min %.1f us | max %.1f us | %d runs\n",
        label, found, total_us / f64(iterations), min_us, max_us, iterations,
    )
}

bench_burst :: proc(
    t: ^testing.T,
    label: string,
    level: ^mission.Mission,
    start, goal: geom.Point,
    paths_per_frame: int,
) {
    total_ms: f64
    worst_ms: f64

    for _ in 0..<BENCH_BURST_FRAMES {
        began := time.tick_now()

        for _ in 0..<paths_per_frame {
            path := find_path(level, start, goal)
            path_destroy(&path)
        }

        ms := time.duration_milliseconds(time.tick_since(began))
        total_ms += ms
        worst_ms = max(worst_ms, ms)
    }

    average_ms := total_ms / f64(BENCH_BURST_FRAMES)
    budget_pct := average_ms / BENCH_FRAME_BUDGET_MS * 100.0

    fmt.printf(
        "nav bench | %s | %d paths/frame | avg %.2f ms | worst %.2f ms | %.1f%% of 16.6 ms budget\n",
        label, paths_per_frame, average_ms, worst_ms, budget_pct,
    )
}

// The free cell centre nearest a point: where a body can stand on the
// ground.
bench_nearest_open_cell :: proc(
    level: ^mission.Mission,
    target: geom.Point,
) -> (geom.Point, bool) {
    m := &level.game_map
    best := target
    best_dist_sq: f32 = 1e30
    found := false

    for y in 0..<m.h {
        for x in 0..<m.w {
            c := gamemap.cell_centre(m, x, y)
            candidate := geom.Point{c.x, c.y}

            if blocked, _ := mission.step_collides(level, candidate, mission.MAP_BODY_RADIUS, 0); blocked {
                continue
            }

            dx := candidate.x - target.x
            dy := candidate.y - target.y
            dist_sq := dx*dx + dy*dy

            if dist_sq < best_dist_sq {
                best_dist_sq = dist_sq
                best = candidate
                found = true
            }
        }
    }

    return best, found
}

@(test)
bench_navigation :: proc(t: ^testing.T) {
    if !NAV_BENCH {
        return
    }

    outer := context.allocator
    backing := make([]byte, 8 * 1024 * 1024, outer)
    defer delete(backing, outer)

    arena: mem.Arena
    mem.arena_init(&arena, backing)
    context.allocator = mem.arena_allocator(&arena)

    level, loaded := mission.load("mission/eagle/mission.json")
    context.allocator = outer

    testing.expect(
        t,
        loaded,
        "could not load mission.json; run the tests from the repository root",
    )
    if !loaded {
        return
    }

    defer mission.destroy(&level)
    m := &level.game_map
    fmt.printf(
        "nav bench | mission.json | grid %dx%d = %d cells of %.2f m | %d features\n",
        m.w, m.h, m.w * m.h, m.cell, len(m.features),
    )

    extraction_center := geom.Point{
        level.extraction.x,
        level.extraction.y,
    }

    extraction_target, target_valid := bench_nearest_open_cell(
        &level,
        extraction_center,
    )

    testing.expect(t, target_valid, "no open cell found near extraction")
    if !target_valid {
        return
    }

    target_dx := extraction_target.x - extraction_center.x
    target_dy := extraction_target.y - extraction_center.y
    target_distance := math.sqrt(target_dx*target_dx + target_dy*target_dy)

    fmt.printf(
        "nav bench | extraction centre=(%.1f, %.1f) | resolved target=(%.1f, %.1f) | offset=%.2f\n",
        extraction_center.x, extraction_center.y,
        extraction_target.x, extraction_target.y, target_distance,
    )

    bench_path(
        t, "mission.json spawn -> extraction (long route)",
        &level, level.player_spawn, extraction_target, 20,
    )

    for guard_def in level.guards {
        if len(guard_def.patrol) >= 2 {
            bench_path(
                t, "mission.json first guard patrol leg (short route)",
                &level, guard_def.patrol[0], guard_def.patrol[1], 50,
            )
            break
        }
    }

    // Baseline and scaling tests: 8, 32 and 64 simultaneous replans.
    bench_burst(
        t, "mission.json baseline",
        &level, level.player_spawn, extraction_target, 8,
    )
    bench_burst(
        t, "mission.json medium stress",
        &level, level.player_spawn, extraction_target, 32,
    )
    bench_burst(
        t, "mission.json high stress",
        &level, level.player_spawn, extraction_target, 64,
    )

    {
        em := testmap.flat(100, 100)
        empty := testmap.level(&em)
        defer mission.destroy(&empty)

        bench_path(
            t, "empty map corner -> corner",
            &empty, {0.5, 0.5}, {99.5, 99.5}, 1,
        )
    }

    {
        sm := testmap.flat(100, 100)
        testmap.wall(&sm, 85, 85, 10, 1)
        testmap.wall(&sm, 85, 94, 10, 1)
        testmap.wall(&sm, 85, 85, 1, 10)
        testmap.wall(&sm, 94, 85, 1, 10)
        sealed := testmap.level(&sm)
        defer mission.destroy(&sealed)

        bench_path(
            t, "sealed goal (unreachable, full-grid expansion)",
            &sealed, {5.5, 5.5}, {90.5, 90.5}, 10,
        )
    }
}
