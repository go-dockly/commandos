package actors

import "../mission"
import "../nav"
import "../geom"
import "core:math"

// ---------------------------------------------------------------------------
// Explicit behaviour: what the guard is *doing*.
// Guard_Awareness_State remains the separate "what it knows" layer.
// ---------------------------------------------------------------------------
Guard_Behaviour :: enum u8 {
    PATROL,
    PURSUE,      // direct steering while the player is visible
    INVESTIGATE, // walking an A* path to last-known position
    SEARCH,      // scanning in place at last-known position
    RECOVER,     // returning to the nearest patrol waypoint
}

// Shared path-walking state used by patrol, investigation and recovery.
Path_Follower :: struct {
    path:  []geom.Point,
    // The floor height at each point, and the seconds a link
    // (ladder, stairs) to that point takes, 0 walked.
    heights:    []f32,
    link_times: []f32,
    link_spent: f32,        // seconds into the link being taken
    link_from:  geom.Point, // and where it started
    link_from_h: f32,
    index: int,
    ready: bool,
    found: bool,
    // Investigation tracks the integer goal cell so we can avoid
    // replanning when the target cell has not changed.
    goal_x: int,
    goal_y: int,
}

Guard_Patrol :: struct {
    points:         []geom.Point, // the authored route
    target_index:   int,
    pause_duration: f32,
    pause_remaining: f32,
    route:          Path_Follower,   // current path to the next waypoint
}

Guard_Search :: struct {
    active:            bool,
    complete:          bool,
    pause_remaining:   f32,
    base_facing:       geom.Point,
    angle:             f32,
    direction:         f32,
    sweeps_completed:  int,
}

Guard :: struct {
    id:                 string,
    position:           geom.Point,
    h:                  f32, // floor height, metres
    route_h:            f32, // the floor its patrol is on (Guard_Def.height)
    facing:             geom.Point,
    post_facing:        geom.Point, // which way he looks at his post (Guard_Def.facing)
    awareness:          Guard_Awareness,
    behaviour:          Guard_Behaviour,
    speed:              f32,
    radius:             f32,
    hearing_threshold:  f32,
    player_visible:     bool,
    pause_duration:     f32 `json:"pauseDuration"`,
    patrol:             Guard_Patrol,
    search:             Guard_Search,
    investigation:      Path_Follower,
    dead:               bool, // run over; he lies where it was
    found:              bool, // and somebody knows
    bodies_seen:        [dynamic]int, // the dead he knows of, as indices of the guards
}

GUARD_DEFAULT_SPEED :: 3.5
GUARD_DEFAULT_PAUSE :: 1.0
GUARD_RADIUS :: 0.8
GUARD_DEFAULT_HEARING_THRESHOLD :: 0.2
// Finding a body he shouts: heard some 35 m off.
GUARD_SHOUT_RADIUS :: 40.0
GUARD_SHOUT_INTENSITY :: 1.5

GUARD_SEARCH_PAUSE :: 0.75
GUARD_SEARCH_HALF_ANGLE :: 1.2217305
GUARD_SEARCH_ANGULAR_SPEED :: 1.5707963
GUARD_SEARCH_SWEEPS :: 2


// ---------------------------------------------------------------------------
// Shared movement helper
// ---------------------------------------------------------------------------

path_follower_clear :: proc(f: ^Path_Follower) {
    delete(f.path)
    delete(f.heights)
    delete(f.link_times)
    f.path = nil
    f.heights = nil
    f.link_times = nil
    f.link_spent = 0
    f.index = 0
    f.ready = false
    f.found = false
    f.goal_x = 0
    f.goal_y = 0
}

// Takes over a found path (the follower must be clear).
path_follower_take :: proc(f: ^Path_Follower, path: nav.Path) {
    f.path = path.points
    f.heights = path.heights
    f.link_times = path.link_times
    f.index = 0
    f.link_spent = 0
    f.found = path.found
}

// Attempt a single collision-checked step toward `target`.
// Returns the time consumed and whether the step was blocked.
// On success, updates guard.position and guard.facing.
guard_step_toward :: proc(
    guard: ^Guard,
    target: geom.Point,
    lvl: ^mission.Mission,
    dt: f32,
) -> (consumed: f32, blocked: bool) {
    if dt <= 0 || guard.speed <= 0 {
        return 0, false
    }

    dx := target.x - guard.position.x
    dy := target.y - guard.position.y
    distance := math.sqrt(dx*dx + dy*dy)

    if distance <= 0.0001 {
        return 0, false
    }

    step := min(guard.speed * dt, distance)
    direction := geom.Point{
        x = dx / distance,
        y = dy / distance,
    }
    candidate := geom.Point{
        x = guard.position.x + direction.x * step,
        y = guard.position.y + direction.y * step,
    }

    blocked_, h := mission.step_collides(lvl, candidate, guard.radius, guard.h, guard = true, from = guard.position)
    if blocked_ {
        return 0, true
    }

    guard.position = candidate
    guard.h = h
    guard.facing = direction
    return step / guard.speed, false
}

// Whether the next step has to wait for a train to pass. Nobody walks into a
// moving one, but only a guard on his round looks out for one that is coming:
// after a noise or the player he runs in front of it.
guard_waits_for_train :: proc(guard: ^Guard, target: geom.Point, lvl: ^mission.Mission, dt: f32) -> bool {
    if len(lvl.traffic.cars) == 0 do return false
    dx, dy := target.x - guard.position.x, target.y - guard.position.y
    distance := math.sqrt(dx*dx + dy*dy)
    if distance <= 0.0001 do return false
    step := min(guard.speed * dt, distance)
    next := geom.Point{guard.position.x + dx / distance * step, guard.position.y + dy / distance * step}
    if blocked, moving := mission.traffic_blocks(lvl, next, guard.h, guard.position); blocked && moving do return true
    calm := guard.behaviour == .PATROL || guard.behaviour == .RECOVER
    return calm && mission.train_coming(lvl, next, guard.h) && !mission.train_coming(lvl, guard.position, guard.h)
}

// Routes planned round a train that left, or through one that came, are
// planned anew. On a ladder he finishes that first.
guards_replan :: proc(guards: []Guard) {
    for &g in guards {
        if g.patrol.route.link_spent == 0 do path_follower_clear(&g.patrol.route)
        if g.investigation.link_spent == 0 do path_follower_clear(&g.investigation)
    }
}

// Those a train reached die.
guards_run_over :: proc(guards: []Guard, lvl: ^mission.Mission) {
    for &g in guards do if !g.dead && mission.traffic_hits(lvl, g.position, g.h) do guard_die(&g)
}

guard_die :: proc(g: ^Guard) {
    g.dead = true
    g.player_visible = false
    path_follower_clear(&g.patrol.route)
    path_follower_clear(&g.investigation)
}

// Whether guard i sees one of the dead he did not know of. He is alert then,
// goes there and looks around, and back to his round; from where no way leads
// there he only looks. The first to find a body shouts. Whoever sees the
// player, or hunts him, has no eyes for it yet.
guard_finds_body :: proc(guards: []Guard, i: int, lvl: ^mission.Mission, vision: Vision_Config) -> (shout: Noise_Event, shouted: bool) {
    g := &guards[i]
    if g.dead || g.player_visible || g.awareness.state == .ALERTED do return
    if g.patrol.route.link_spent != 0 || g.investigation.link_spent != 0 do return // on a ladder
    search: for &body, k in guards {
        if !body.dead do continue
        for known in g.bodies_seen do if known == k do continue search
        guard_can_see(
            g.position, g.facing, body.position, lvl, vision,
            observer_h = g.h, target_h = body.h, target_stance = .Prone,
        ) or_continue
        append(&g.bodies_seen, k)

        was := g.awareness
        g.awareness = {state = .ALERTED, suspicion = 1, last_known_position = body.position, last_known_source = .SIGHT}
        g.search = {}
        path_follower_clear(&g.investigation)
        guard_investigation_path_prepare(g, lvl, body.position)
        if !g.investigation.found {
            g.awareness = was
            path_follower_clear(&g.investigation)
            dx, dy := body.position.x - g.position.x, body.position.y - g.position.y
            if d := math.sqrt(dx*dx + dy*dy); d > 0.0001 do g.facing = {dx / d, dy / d}
        }

        if body.found do return
        body.found = true
        return {position = g.position, radius = GUARD_SHOUT_RADIUS, intensity = GUARD_SHOUT_INTENSITY}, true
    }
    return
}

// Advance the guard along the follower for up to `dt` seconds.
// Returns the unused time and whether the path was fully consumed.
// On collision the path is cleared and remaining time is returned.
follow_path :: proc(
    guard: ^Guard,
    follower: ^Path_Follower,
    lvl: ^mission.Mission,
    dt: f32,
) -> (remaining: f32, arrived: bool) {
    remaining = dt
    arrived = false

    if dt <= 0 || guard.speed <= 0 {
        return
    }

    for remaining > 0 {
        if follower.index >= len(follower.path) {
            arrived = true
            return
        }

        target := follower.path[follower.index]
        if follower.index < len(follower.link_times) && follower.link_times[follower.index] > 0 {
            // a link: no walking, the guard is on it for its time
            total := follower.link_times[follower.index]
            if follower.link_spent == 0 {
                follower.link_from = guard.position
                follower.link_from_h = guard.h
            }
            take := min(remaining, total - follower.link_spent)
            follower.link_spent += take
            remaining -= take
            t := follower.link_spent / total
            to_h := follower.heights[follower.index]
            guard.position = {
                follower.link_from.x + (target.x - follower.link_from.x) * t,
                follower.link_from.y + (target.y - follower.link_from.y) * t,
            }
            guard.h = follower.link_from_h + (to_h - follower.link_from_h) * t
            if follower.link_spent >= total {
                guard.position = target
                guard.h = to_h
                follower.link_spent = 0
                follower.index += 1
            }
            continue
        }
        if guard_waits_for_train(guard, target, lvl, remaining) do return 0, false
        consumed, blocked := guard_step_toward(guard, target, lvl, remaining)
        if blocked {
            path_follower_clear(follower)
            return remaining, false
        }
        if consumed <= 0 {
            // Already on the waypoint (or zero-length segment).
            follower.index += 1
            continue
        }
        remaining -= consumed

        // If we covered the full distance to this waypoint, advance.
        dx := target.x - guard.position.x
        dy := target.y - guard.position.y
        if dx*dx + dy*dy <= 0.0001*0.0001 {
            follower.index += 1
        }
    }
    return
}

// ---------------------------------------------------------------------------
// Behaviour transitions
// ---------------------------------------------------------------------------

// Derive (or force) the correct behaviour from awareness + search state.
// Called at the start of each guard_update so the rest of the code can
// switch on a single enum instead of a nest of flags.
guard_sync_behaviour :: proc(guard: ^Guard) {
    if guard.awareness.state == .RECOVERING {
        guard.behaviour = .RECOVER
        return
    }

    if guard.search.active {
        guard.behaviour = .SEARCH
        return
    }

    if guard.awareness.state == .ALERTED {
        if guard.player_visible {
            guard.behaviour = .PURSUE
        } else {
            guard.behaviour = .INVESTIGATE
        }
        return
    }

    if guard.awareness.state == .SUSPICIOUS &&
       guard.awareness.last_known_source == .SOUND {
        guard.behaviour = .INVESTIGATE
        return
    }

    guard.behaviour = .PATROL
}


// ---------------------------------------------------------------------------
// Init / destroy
// ---------------------------------------------------------------------------

guards_init :: proc(lvl: ^mission.Mission) -> []Guard {
    guards := make([]Guard, len(lvl.guards), context.allocator)
    for definition, i in lvl.guards {
        speed := definition.speed
        if speed <= 0 {
            speed = GUARD_DEFAULT_SPEED
        }
        pause := definition.pause_duration
        if pause < 0 {
            pause = GUARD_DEFAULT_PAUSE
        }
        position := geom.Point{}
        if len(definition.patrol) > 0 {
            position = definition.patrol[0]
        }
        h, _ := mission.floor_at(lvl, position, definition.height)
        target_index := 0
        if len(definition.patrol) > 1 {
            target_index = 1
        }
        s, c := math.sincos(math.to_radians(definition.facing))
        facing := geom.Point{c, s}

        guards[i] = Guard{
            id = definition.id,
            position = position,
            h = h,
            route_h = definition.height,
            facing = facing,
            post_facing = facing,
            awareness = guard_awareness_init(),
            behaviour = .PATROL,
            speed = speed,
            radius = GUARD_RADIUS,
            hearing_threshold = GUARD_DEFAULT_HEARING_THRESHOLD,
            patrol = Guard_Patrol{
                points = definition.patrol,
                target_index = target_index,
                pause_duration = pause,
            },
        }
    }
    return guards
}

guards_destroy :: proc(guards: []Guard) {
    for &guard in guards {
        path_follower_clear(&guard.patrol.route)
        path_follower_clear(&guard.investigation)
        delete(guard.bodies_seen)
    }

    delete(guards)
}

// ---------------------------------------------------------------------------
// Hearing
// ---------------------------------------------------------------------------

// din: how loud it is around him otherwise; the noise must be louder.
guard_hear_noise :: proc(guard: ^Guard, noise: Noise_Event, din: f32 = 0) {
    if guard.awareness.state == .ALERTED {
        return
    }

    if !guard_can_hear(guard.position, noise, guard.hearing_threshold) || noise_intensity_at(noise, guard.position) <= din {
        return
    }

    previous_source := guard.awareness.last_known_source

    guard_awareness_hear_noise(&guard.awareness, noise.position)

    // Only face the noise if it became the active investigation target.
    if guard.awareness.last_known_source == .SOUND &&
       guard.awareness.last_known_position.x == noise.position.x &&
       guard.awareness.last_known_position.y == noise.position.y {

        dx := noise.position.x - guard.position.x
        dy := noise.position.y - guard.position.y
        direction_length := math.sqrt(dx*dx + dy*dy)

        if direction_length > 0.0001 {
            guard.facing = {
                dx / direction_length,
                dy / direction_length,
            }
        }
    }

    // A new audible event restarts an unfinished sound search.
    // A visual last-known position is never replaced by a later noise event.
    if guard.awareness.last_known_source == .SOUND &&
       (previous_source != .SOUND ||
        guard.awareness.last_known_position.x != noise.position.x ||
        guard.awareness.last_known_position.y != noise.position.y) {

        guard.search.active = false
        guard.search.complete = false
        guard.search.pause_remaining = 0
        guard.search.sweeps_completed = 0
    }
}

// ---------------------------------------------------------------------------
// Top-level update (orchestration only)
// ---------------------------------------------------------------------------

guard_update :: proc(guards: []Guard, lvl: ^mission.Mission, dt: f32) {
    if dt <= 0 {
        return
    }

    for i in 0..<len(guards) {
        guard := &guards[i]
        if guard.dead do continue
        guard_sync_behaviour(guard)

        switch guard.behaviour {
        case .RECOVER:
            guard_recover_update(guard, lvl, dt)
        case .PURSUE, .INVESTIGATE, .SEARCH:
            guard_investigate_update(guard, lvl, dt)
        case .PATROL:
            if len(guard.patrol.points) == 1 {
                guard_post_update(guard, lvl, dt)
            } else {
                guard_patrol_update(guard, lvl, dt)
            }
        }
    }
}
