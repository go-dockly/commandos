package game

import "../actors"
import "../mission"
import "../plane"
import "../rail"

// Everything the simulation owns while a mission is running.
// Rendering reads from a World; it never mutates one.
World :: struct {
    level: mission.Mission,
    player: actors.Player,
    guards: []actors.Guard,
    trains: []rail.Run,
    planes: []plane.State, // the mission's, in its order
    objective_complete: bool,
    outcome: mission.Outcome,
    run_over: bool, // failed under a train
    blown_up: bool, // failed too near a plane that went up
    ride: Ride, // the player in a wagon
}

mission_has_objective :: proc(level: ^mission.Mission) -> bool {
    return level.objective.id != ""
}

// Builds a World from a loaded mission. The World takes the mission by
// value; guards keep slice views into the mission's patrol data, trains
// pointers to its tracks and vehicles.
world_init :: proc(level: mission.Mission) -> World {
    world := World{level = level}
    world_reset(&world)
    return world
}

// Returns the world to its clean initial state. Mission data is untouched,
// so this is also the restart path.
world_reset :: proc(world: ^World) {
    actors.guards_destroy(world.guards)

    world.player = actors.player_init(world.level.player_spawn)
    world.player.h, _ = mission.floor_at(&world.level, world.level.player_spawn)
    world.guards = actors.guards_init(&world.level)
    mission.trains_destroy(world.trains)
    world.trains = mission.trains_make(&world.level)
    mission.traffic_destroy(&world.level.traffic) // where the last try's stood
    if len(world.trains) > 0 do mission.traffic_update(&world.level, world.trains)
    delete(world.planes)
    world.planes = make([]plane.State, len(world.level.planes))
    if len(world.planes) > 0 do mission.planes_stand(&world.level, world.planes, world.trains)

    // A mission without an objective never gates extraction.
    world.objective_complete = !mission_has_objective(&world.level)
    world.outcome = .PLAYING
    world.run_over = false
    world.blown_up = false
    world.ride = {}
}

world_destroy :: proc(world: ^World) {
    actors.guards_destroy(world.guards)
    mission.trains_destroy(world.trains)
    delete(world.planes)
    mission.destroy(&world.level)
    world.guards, world.trains, world.planes = nil, nil, nil
}

// True when any guard overlaps the player. Being touched ends the mission
// whatever the guard's awareness state: an unaware patrol that walks into the
// player counts as much as an alerted pursuer. In a wagon nobody touches him:
// he is found there or not.
world_player_caught :: proc(world: ^World) -> bool {
    if world.ride.state == .Aboard do return ride_found(world)
    for guard in world.guards {
        if guard.dead do continue
        dx := guard.position.x - world.player.position.x
        dy := guard.position.y - world.player.position.y
        reach := guard.radius + world.player.radius

        if dx*dx + dy*dy <= reach*reach {
            return true
        }
    }

    return false
}

// True when the player's centre is within radius of a mission-space point.
world_player_within :: proc(world: ^World, x, y, radius: f32) -> bool {
    dx := world.player.position.x - x
    dy := world.player.position.y - y
    return dx*dx + dy*dy <= radius*radius
}
