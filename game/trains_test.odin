package game

// Trains out of a mission file, through mission.load and update: they stand
// where it puts them, on the ground, halt at their stops, start again with the
// mission, and what cannot be right is refused.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

import "../gamemap"
import "../mission"
import "../rail"
import "../testmap"

VEHICLE :: #directory + "../testmap/vehicle.gltf"

// A mission of these trains on 100 x 40 m, its right half 2 m up.
@(private = "file")
load :: proc(t: ^testing.T, name, tracks, trains: string) -> (lvl: mission.Mission, ok: bool) {
    dir := os.temp_directory(context.temp_allocator) or_else "."
    m := testmap.flat(100, 40)
    for y in 0 ..< 40 do for x in 50 ..< 100 do gamemap.set_cell(&m, 0, x, y, 2)
    defer gamemap.destroy(&m)
    map_name := fmt.tprintf("trains_%s.map.json", name)
    map_path, _ := filepath.join({dir, map_name}, context.temp_allocator)
    path, _ := filepath.join({dir, fmt.tprintf("trains_%s.json", name)}, context.temp_allocator)
    testing.expect_value(t, gamemap.save(m, map_path), gamemap.Error.None)
    defer os.remove(map_path)
    defer os.remove(gamemap.bin_path(map_path, context.temp_allocator))
    model, _ := strings.replace_all(VEHICLE, "\\", "/", context.temp_allocator)
    text := strings.concatenate({
        `{"map": "`, map_name, `", "playerSpawn": {"x": 5, "y": 5}, "vehicles": [{"id": "v", "model": "`, model, `", "mass": 20}],`,
        ` "tracks": [`, tracks, `], "trains": [`, trains, `]}`,
    }, context.temp_allocator)
    testing.expect(t, os.write_entire_file(path, transmute([]byte)text) == nil)
    defer os.remove(path)
    return mission.load(path)
}

THROUGH :: `{"id": "main", "points": [{"x": -60, "y": 30}, {"x": 0, "y": 30}, {"x": 100, "y": 30}, {"x": 160, "y": 30}]}`

@(test)
a_mission_runs_its_trains :: proc(t: ^testing.T) {
    lvl, ok := load(t, "runs", THROUGH, `{"id": "a", "track": "main", "x": -10, "y": 31, "speed": 6,
        "cars": [{"vehicle": "v"}, {"vehicle": "v", "turned": true}], "stops": [{"x": 80, "y": 29, "wait": 2}]}`)
    testing.expect(t, ok, "loads")
    if !ok do return
    w := world_init(lvl)
    defer world_destroy(&w)
    testing.expect_value(t, len(w.trains), 1)
    train := &w.trains[0].train

    front :: proc(train: ^rail.Train) -> [3]f32 {return rail.track_at(train.track, train.front)}
    testing.expectf(t, abs(front(train).x + 10) < 0.1, "at its start: %v", front(train))
    testing.expect(t, train.cars[1].turned)
    // the rails lie over the ground, and outside the map as high as at its edge
    testing.expect(t, abs(front(train).z - mission.RAIL_TOP) < 0.05)
    testing.expect(t, abs(rail.track_at(train.track, 200).z - 2 - mission.RAIL_TOP) < 0.05)

    stood := 0
    for _ in 0 ..< 60 * 40 {
        update(&w, {}, 1.0 / 60)
        if w.trains[0].waiting {
            stood += 1
            testing.expectf(t, abs(front(train).x - 80) < 0.1, "halted at %v", front(train))
        }
    }
    testing.expectf(t, abs(stood - 120) <= 2, "stood %d frames", stood)
    testing.expectf(t, front(train).x > 120, "went on: %v", front(train))

    update(&w, {restart = true}, 1.0 / 60)
    testing.expectf(t, abs(front(&w.trains[0].train).x + 10) < 0.1, "back at its start: %v", front(&w.trains[0].train))
    testing.expect(t, w.trains[0].train.speed == 0)

    // nothing moves once the mission is decided
    w.outcome = .FAILED
    for _ in 0 ..< 60 do update(&w, {}, 1.0 / 60)
    testing.expect(t, w.trains[0].train.speed == 0)
}

// Each for its own reason, which the one who wrote the mission gets to read.
@(test)
trains_that_cannot_be_are_refused :: proc(t: ^testing.T) {
    m := testmap.flat(100, 40)
    defer gamemap.destroy(&m)
    refused :: proc(t: ^testing.T, m: gamemap.Map, tracks, trains, why: string, vehicle := VEHICLE) {
        model, _ := strings.replace_all(vehicle, "\\", "/", context.temp_allocator)
        text := strings.concatenate({`{"vehicles": [{"id": "v", "model": "`, model, `"}], "tracks": [`, tracks, `], "trains": [`, trains, `]}`}, context.temp_allocator)
        lvl: mission.Mission
        testing.expect(t, json.unmarshal(transmute([]byte)text, &lvl, allocator = context.temp_allocator) == nil, text)
        lvl.game_map = m
        problem := mission.railway_load(&lvl, ".")
        testing.expectf(t, strings.contains(problem, why), "%q, not %q", problem, why)
        mission.railway_destroy(&lvl.railway)
    }
    CARS :: `"cars": [{"vehicle": "v"}]`
    refused(t, m, THROUGH, `{"track": "main", "x": 0, "y": 30, ` + CARS + `, "stops": [{"x": 50, "y": 30}]}`, "") // this one can
    refused(t, m, THROUGH, `{"track": "side", "x": 0, "y": 30, ` + CARS + `}`, `no track "side"`)
    refused(t, m, THROUGH, `{"track": "main", "x": 0, "y": 30, "cars": [{"vehicle": "tram"}]}`, `no vehicle "tram"`)
    refused(t, m, THROUGH, `{"track": "main", "x": 0, "y": 30}`, "no cars")
    refused(t, m, THROUGH, `{"track": "main", "x": 0, "y": 30, "speed": -6, ` + CARS + `}`, "speed below 0")
    refused(t, m, THROUGH, `{"track": "main", "x": 0, "y": 10, ` + CARS + `}`, "starts 20 m from")
    refused(t, m, THROUGH, `{"track": "main", "x": -55, "y": 30, ` + CARS + `}`, "only 5 m of track")
    refused(t, m, THROUGH, `{"track": "main", "x": 0, "y": 30, ` + CARS + `, "stops": [{"x": 50, "y": 3}]}`, "stop 1 is 27 m from")
    refused(t, m, `{"id": "main", "points": [{"x": 0, "y": 30}]}`, "", "too few points")
    refused(t, m, "", "", "nowhere.glb", vehicle = "nowhere.glb")
}
