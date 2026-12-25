package game

import "../actors"
import "../mission"
import "../rail"

// One frame of player intent. Defined in actors (player_update consumes it)
// and re-exported here so callers can keep writing game.Input.
Input :: actors.Input

// How close the player must be to the objective to interact with it.
// Building interiors are solid in the greybox, so this must be large enough
// to reach an objective that sits inside a building from its outer face.
OBJECTIVE_INTERACT_RADIUS :: 4.0

// Advances the whole simulation by dt. This is the single entry point the
// renderer and the tests both use; it never reads the keyboard.
//
// Restart works in any state. Once the mission has an outcome the world is
// frozen until restart.
update :: proc(world: ^World, input: Input, dt: f32) {
    if input.restart {
        world_reset(world)
        return
    }

    if dt <= 0 || world.outcome != .PLAYING {
        return
    }

    player := &world.player
    guards := world.guards
    lvl := &world.level

    // 0. Trains run whatever anyone does, over whoever is in their way.
    if len(world.trains) > 0 {
        for &t in world.trains do rail.run_update(&t, dt)
        if mission.traffic_update(&world.level, world.trains) do actors.guards_replan(world.guards)
        actors.guards_run_over(world.guards, &world.level)
        if world.ride.state == .None && mission.traffic_hits(&world.level, world.player.position, world.player.h) {
            world.run_over = true
            world.outcome = .FAILED
            return
        }
    }

    // Charges burn down and go off.
    if len(world.planes) > 0 && !sabotage_update(world, dt) {
        world.outcome = .FAILED
        return
    }

    // 1. Update player movement and deliver emitted footsteps. Interact
    //    next to a ladder (on a map) takes it instead of the objective; at a
    //    plane it lays a charge, at a wagon's open door it climbs in, but the
    //    objective comes first.
    in_wagon := world.ride.state != .None
    took_link := !in_wagon && input.interact && actors.player_try_link(player, lvl)
    if !in_wagon && !took_link && input.interact && !objective_at_hand(world) && !sabotage_plant(world) do in_wagon = ride_board(world)
    stepped := ride_update(world, input, dt) if in_wagon else actors.player_update(player, input, lvl, dt)
    if stepped {
        make_noise(world, {
            position = player.position,
            radius = player.footstep_noise_radius,
            intensity = player.footstep_noise_intensity,
        })
    }

    // 2. Perception and awareness belong to simulation,
    //    not the rendering pass.
    vision := actors.VISION_DEFAULT
    awareness_config := actors.AWARENESS_DEFAULT

    for i in 0..<len(guards) {
        guard := &guards[i]
        if guard.dead do continue

        sees_player := world.ride.state != .Aboard && actors.guard_can_see(
            guard.position,
            guard.facing,
            player.position,
            lvl,
            vision,
            observer_h = guard.h,
            target_h = player.h,
            target_stance = actors.player_stance(player^),
        )

        guard.player_visible = sees_player

        actors.guard_awareness_update(
            &guard.awareness,
            sees_player,
            player.position,
            dt,
            awareness_config,
        )

        if shout, shouted := actors.guard_finds_body(guards, i, lvl, vision); shouted {
            make_noise(world, shout, except = i)
        }
    }

    // 3. Behaviour reacts to this frame's perception.
    actors.guard_update(guards, lvl, dt)

    // 4. Objective and extraction progression.
    progress := input
    if took_link || in_wagon do progress.interact = false
    mission_progress_update(world, progress)
}

// Every guard hears a noise, but over a train close by only a loud one.
make_noise :: proc(world: ^World, noise: actors.Noise_Event, except := -1) {
    for &guard, i in world.guards {
        if guard.dead || i == except do continue
        actors.guard_hear_noise(&guard, noise, mission.traffic_din(&world.level, guard.position))
    }
}

// Ends the mission in failure if a guard has touched the player. Otherwise
// completes the objective on interaction, and ends the mission in success
// once the player reaches extraction with the objective complete.
//
// Being caught takes precedence over everything else in the same frame,
// including reaching extraction.
mission_progress_update :: proc(world: ^World, input: Input) {
    lvl := &world.level

    if world_player_caught(world) {
        world.outcome = .FAILED
        return
    }

    if input.interact && objective_at_hand(world) do world.objective_complete = true

    if world.objective_complete &&
       lvl.extraction.radius > 0 &&
       world_player_within(
           world,
           lvl.extraction.x,
           lvl.extraction.y,
           lvl.extraction.radius,
       ) {
        world.outcome = .SUCCESS
    }
}

objective_at_hand :: proc(world: ^World) -> bool {
    o := world.level.objective
    return !world.objective_complete && o.kind != mission.DESTROY && world_player_within(world, o.x, o.y, OBJECTIVE_INTERACT_RADIUS)
}
