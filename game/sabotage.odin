package game

// Blowing up parked planes: E lays a charge at a wheel bay or under the nose,
// and some seconds later it goes off. It bursts more than once, as the fuel
// goes after the charge. Whoever is near dies, the player too, unless a wall is
// between; everybody hears it. The wreck is in the way where it came to lie.
// A plane close beside one that bursts catches fire, and goes up in its turn.

import "core:math/linalg"

import "../actors"
import "../gamemap"
import "../mission"
import "../plane"
import "../rail"

PLANT_REACH :: f32(2.2) // from him to the spot, metres
FUSE :: f32(8) // seconds
// A burst of size 1 kills this near.
DEADLY_REACH :: f32(7.5)
// A burst of size 1 sets a plane alight whose side is this near, and so long it
// burns before it goes up: less the nearer it is.
SPREAD_REACH :: f32(7)
SPREAD_SOONEST :: f32(2.6)
SPREAD_LATEST :: f32(5.5)
BLAST_NOISE_RADIUS :: f32(150)
BLAST_NOISE_INTENSITY :: f32(6) // over any train
@(private = "file") CHEST :: f32(1.1)

// Lays a charge, if there is a place for one.
sabotage_plant :: proc(world: ^World) -> bool {
    p := world.player
    which, spot, ok := mission.charge_spot(&world.level, world.planes, {p.position.x, p.position.y}, p.h, PLANT_REACH)
    if ok do world.planes[which] = {armed = true, spot = spot, time = FUSE}
    return ok
}

// What there is to say about it, for the overlay; "" for nothing.
sabotage_hint :: proc(world: ^World) -> string {
    if world.ride.state != .None || world.player.climb.active do return ""
    p := world.player
    if _, _, ok := mission.charge_spot(&world.level, world.planes, {p.position.x, p.position.y}, p.h, PLANT_REACH); ok do return "E: lay a charge"
    return ""
}

// Seconds until the next charge goes off; ok is false if none is laid.
sabotage_fuse :: proc(world: ^World) -> (left: f32, ok: bool) {
    left = max(f32)
    for s in world.planes do if s.armed && !s.blown && s.lit == 0 do left, ok = min(left, s.time), true
    return
}

// Burns the fuses down and sets off what is due. false if the player died.
sabotage_update :: proc(world: ^World, dt: f32) -> (alive: bool) {
    lvl := &world.level
    went_up := false
    for &s, i in world.planes {
        since := f32(-1) // the frame's start, in seconds after the blast
        switch {
        case s.blown:
            since = s.time
            s.time += dt
        case s.armed:
            s.time -= dt
            if s.lit > 0 do s.lit += dt
            if s.time > 0 do continue
            s.blown, s.time = true, -s.time
            went_up = true
        case:
            continue
        }
        for b in lvl.hangar.of[i].spots[s.spot].bursts do if b.after > since && b.after <= s.time {
            at := plane.on_map(lvl.hangar.at[i], b.at)
            blast(world, at, DEADLY_REACH * b.size)
            spread(world, i, at, SPREAD_REACH * b.size)
            make_noise(world, {position = {at.x, at.y}, radius = BLAST_NOISE_RADIUS, intensity = BLAST_NOISE_INTENSITY})
        }
    }
    if went_up {
        mission.planes_stand(lvl, world.planes, world.trains)
        actors.guards_replan(world.guards)
        if lvl.objective.kind == mission.DESTROY && planes_gone(world) do world.objective_complete = true
    }
    return !world.blown_up
}

// Sets the planes beside one that burst alight, at the charge's place that is
// nearest. A charge that lies there already goes off no later for it.
@(private = "file")
spread :: proc(world: ^World, from: int, at: [3]f32, reach: f32) {
    lvl := &world.level
    for &s, i in world.planes {
        if i == from || s.blown || s.lit > 0 do continue
        off := max(f32)
        for part in ([][]rail.Footprint{lvl.hangar.of[i].solid, lvl.hangar.of[i].over}) do for f in part {
            b := plane.box_on_map(lvl.hangar.at[i], f)
            d := rail.footprint_off(b, at.xy)
            // a wall between keeps the fire off
            if d < min(off, reach) && gamemap.can_see(&lvl.game_map, at, {b.centre.x, b.centre.y, (max(b.floor, 0) + b.top) / 2}) do off = d
        }
        if off >= reach do continue
        burns := SPREAD_SOONEST + (SPREAD_LATEST - SPREAD_SOONEST) * max(off, 0) / reach
        if !s.armed {
            best := max(f32)
            for c, k in lvl.hangar.of[i].spots do if d := linalg.length(plane.on_map(lvl.hangar.at[i], c.at).xy - at.xy); d < best do best, s.spot = d, k
            s.time = burns
        }
        s.armed, s.lit, s.time = true, 0.001, min(s.time, burns)
    }
}

// Whether what the objective names is blown up.
@(private = "file")
planes_gone :: proc(world: ^World) -> bool {
    lvl := &world.level
    if lvl.objective.plane != "" do return world.planes[mission.plane_index(lvl, lvl.objective.plane)].blown
    for s in world.planes do if !s.blown do return false
    return true
}

// Kills who is within reach of it, in the open.
@(private = "file")
blast :: proc(world: ^World, at: [3]f32, reach: f32) {
    // planes do not shelter: the burst is in one, and they are thin
    reaches :: proc(m: ^gamemap.Map, at, body: [3]f32, reach: f32) -> bool {
        return linalg.length(body - at) < reach && gamemap.can_see(m, at, body)
    }
    m := &world.level.game_map
    for &g in world.guards do if !g.dead && reaches(m, at, {g.position.x, g.position.y, g.h + CHEST}, reach) do actors.guard_die(&g)
    p := world.player
    if reaches(m, at, {p.position.x, p.position.y, p.h + CHEST}, reach) do world.blown_up = true
}
