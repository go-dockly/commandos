package mission

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"

import "../gamemap"
import "../geom"

Outcome :: enum u8 {
    PLAYING,
    SUCCESS,
    // A guard touched the player, a train ran him over, or a blast got him.
    FAILED,
}

// A retrieve-style objective: the player completes it by interacting while
// within OBJECTIVE_INTERACT_RADIUS of (x, y). An empty id means the mission
// has no objective and extraction is available from the start. One of type
// "destroy" is a plane's end instead (planes.odin).
Objective :: struct {
    id: string,
    kind: string `json:"type"`,
    x: f32,
    y: f32,
    building: string,
    plane: string, // of type "destroy"; empty: all of them
}

// Where the player extracts. The zone is a circle of the given radius; a zero
// radius means the mission has no usable extraction.
Extraction :: struct {
    x: f32,
    y: f32,
    radius: f32,
}

// Authored guard data. The actors package turns each definition into a live
// Guard (see actors.guards_init); it lives here so mission never has to
// import actors.
Guard_Def :: struct {
    id: string,
    // The height of the floor the route is on, metres (a tower's
    // roof); 0 the ground. Each point lands on the floor nearest it.
    height: f32,
    // Which way he looks before he walks, and at a post: degrees from the
    // map's +x towards its +y. 0: along +x.
    facing: f32,
    speed: f32,
    pause_duration: f32 `json:"pauseDuration"`,
    patrol: []geom.Point,
}

Mission :: struct {
    title: string,
    player_spawn: geom.Point `json:"playerSpawn"`,
    extraction: Extraction,
    objective: Objective,
    guards: []Guard_Def,
    // The gameplay map, relative to the mission file. Required: sandtable
    // exports every mission with one, and positions are map metres.
    map_file: string `json:"map"`,
    // The trains (trains.odin), and what they run with.
    vehicles: []Vehicle_Def,
    tracks: []Track_Def,
    trains: []Train_Def,
    // Parked planes (planes.odin).
    planes: []Plane_Def,
    railway: Railway `json:"-"`,
    hangar: Hangar `json:"-"`,
    traffic: Traffic `json:"-"`,
    // Filled by load from map_file, or by hand in tests.
    game_map: gamemap.Map `json:"-"`,
}

// The map's ground extent, in metres.
bounds :: proc(lvl: ^Mission) -> geom.Bounds {
    m := &lvl.game_map
    return {f32(m.w) * m.cell, f32(m.h) * m.cell}
}

load :: proc(path: string) -> (Mission, bool) {
    data, read_err := os.read_entire_file(path, context.allocator)
    if read_err != nil {
        fmt.eprintfln("mission: could not read %s: %v", path, read_err)
        return {}, false
    }
    defer delete(data)

    lvl: Mission
    if err := json.unmarshal(data, &lvl); err != nil {
        fmt.eprintfln("mission: invalid JSON in %s: %v", path, err)
        return {}, false
    }
    if lvl.map_file == "" {
        fmt.eprintfln("mission: %s names no map; export it from sandtable, which writes \"map\"", path)
        return {}, false
    }
    map_path := lvl.map_file
    if !filepath.is_abs(map_path) {
        map_path, _ = filepath.join({filepath.dir(path), lvl.map_file}, context.temp_allocator)
    }
    m, err := gamemap.load(map_path)
    if err != .None {
        fmt.eprintfln("mission: map %s: %v", map_path, err)
        return {}, false
    }
    lvl.game_map = m
    if problem := railway_load(&lvl, filepath.dir(path)); problem != "" {
        fmt.eprintfln("mission: %s: %s", path, problem)
        destroy(&lvl)
        return {}, false
    }
    if problem := hangar_load(&lvl, filepath.dir(path)); problem != "" {
        fmt.eprintfln("mission: %s: %s", path, problem)
        destroy(&lvl)
        return {}, false
    }
    return lvl, true
}

// Frees the map, the railway and the planes. Safe to call on a zero Mission. Does not free the guards
// slice: it may be a JSON allocation from load() or compound-literal data in
// tests, and the two ownership paths are not distinguished yet.
destroy :: proc(lvl: ^Mission) {
    railway_destroy(&lvl.railway)
    hangar_destroy(&lvl.hangar)
    traffic_destroy(&lvl.traffic)
    gamemap.destroy(&lvl.game_map)
}
