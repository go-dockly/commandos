package testmap

// Small gameplay maps for tests, built the way sandtable's export builds a
// real one: flat ground, features, then gamemap.apply_edits to stamp them.
// Only tests import this package.
//
//   m := testmap.flat(40, 40)
//   testmap.building(&m, 12, 10, 5, 5)
//   level := testmap.level(&m)
//   defer mission.destroy(&level)
//
// Rectangles are given as x, y (top-left corner) and w, d (width along x,
// depth along y), in map metres. A cell is solid when its centre is inside,
// so on the default 1 m cells whole-metre rectangles cover exactly their
// cells.

import "core:fmt"

import "../gamemap"
import "../mission"

BUILDING_HEIGHT :: f32(6)   // well above a standing eye: blocks sight
WALL_HEIGHT     :: f32(2.5)
CRATE_HEIGHT    :: f32(2)   // above a standing eye too, as 2D crates were

// A flat w × d metre map: open ground everywhere at height 0.
flat :: proc(w: f32, d: f32, cell: f32 = 1) -> gamemap.Map {
    cw, ch := int(w / cell), int(d / cell)
    m := gamemap.make_map({size = {w, d}, world_scale = 1}, cell, cw, ch)
    for y in 0 ..< ch {
        for x in 0 ..< cw do gamemap.set_cell(&m, 0, x, y, 0, .Ground)
    }
    return m
}

building :: proc(m: ^gamemap.Map, x, y, w, d: f32, height := BUILDING_HEIGHT) {
    add(m, .Building, "b", x, y, w, d, height)
}

wall :: proc(m: ^gamemap.Map, x, y, w, d: f32, height := WALL_HEIGHT) {
    add(m, .Wall, "w", x, y, w, d, height)
}

// A crate or any other solid box that blocks movement and sight.
crate :: proc(m: ^gamemap.Map, x, y, w, d: f32, height := CRATE_HEIGHT) {
    add(m, .Volume, "v", x, y, w, d, height)
}

// Stamps the features and returns a mission on the map. The mission owns
// the map: free both with mission.destroy.
level :: proc(m: ^gamemap.Map, spawn := [2]f32{}, guards: []mission.Guard_Def = nil) -> mission.Mission {
    problems := gamemap.apply_edits(m, nil, context.temp_allocator)
    for p in problems do fmt.panicf("testmap: %s: %s", p.edit, p.message)
    return mission.Mission{
        player_spawn = {spawn.x, spawn.y},
        guards = guards,
        game_map = m^,
    }
}

@(private)
add :: proc(m: ^gamemap.Map, kind: gamemap.Feature_Kind, prefix: string, x, y, w, d, height: f32) {
    ring := make([][2]f32, 4, m.allocator)
    ring[0], ring[1], ring[2], ring[3] = {x, y}, {x + w, y}, {x + w, y + d}, {x, y + d}
    rings := make([][][2]f32, 1, m.allocator)
    rings[0] = ring
    id := fmt.aprintf("%s:%d", prefix, len(m.features), allocator = m.allocator)
    append(&m.features, gamemap.Feature{id = id, kind = kind, footprint = rings, height = height})
}
