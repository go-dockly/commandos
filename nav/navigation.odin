package nav

import "core:math"

import "../gamemap"
import "../mission"
import "../geom"

Path :: struct {
    points: []geom.Point,
    found: bool,
    // The floor height at each point, and for a point reached by a link (a
    // ladder, stairs) the seconds the link takes, 0 walked.
    heights: []f32,
    link_times: []f32,
}

path_destroy :: proc(p: ^Path) {
    delete(p.points)
    delete(p.heights)
    delete(p.link_times)
    p^ = {}
}

// A route on the gameplay map, as a Path: the start itself, then cell
// centres. start_h and goal_h pick the floors (gamemap.node_at: the highest
// at or under the height, else the lowest), and guard keeps the route out of
// No_Guards cells. Its clearance is the body's, rounded up to whole cells,
// so whatever it routes through a body fits (mission.step_collides).
find_path :: proc(
    level: ^mission.Mission,
    start: geom.Point,
    goal: geom.Point,
    start_h: f32 = 0,
    goal_h: f32 = 0,
    guard := false,
) -> Path {
    m := &level.game_map
    from, fok := gamemap.node_at(m, {start.x, start.y, start_h})
    to, tok := gamemap.node_at(m, {goal.x, goal.y, goal_h})
    if !fok || !tok do return {}
    clear_cells := math.ceil(max(mission.MAP_BODY_RADIUS - m.cell / 2, 0) / m.cell)
    agent := gamemap.Agent{radius = clear_cells * m.cell, guard = guard, closed = level.traffic.closed}
    to = beside_trains(m, to, {goal.x, goal.y}, agent)
    p := gamemap.find_path(m, from, to, agent, context.temp_allocator)
    if !p.found do return {}
    n := len(p.nodes)
    result := Path{
        points = make([]geom.Point, n),
        heights = make([]f32, n),
        link_times = make([]f32, n),
        found = true,
    }
    for node, i in p.nodes {
        c := gamemap.node_point(m, node)
        result.points[i] = {c.x, c.y}
        result.heights[i] = c.z
        if l := p.links[i]; l >= 0 do result.link_times[i] = gamemap.link_cost(m.links[l])
    }
    result.points[0] = start
    return result
}

// The goal, or if a parked train closes it (someone was last seen right beside
// one) the nearest open cell to it.
@(private)
beside_trains :: proc(m: ^gamemap.Map, to: gamemap.Node, goal: [2]f32, agent: gamemap.Agent) -> gamemap.Node {
    if len(agent.closed) == 0 || gamemap.standable(m, to, agent) do return to
    h, _ := gamemap.height(m, to)
    best, best_d := to, max(f32)
    REACH :: 4
    for y in int(to.y) - REACH ..= int(to.y) + REACH do for x in int(to.x) - REACH ..= int(to.x) + REACH {
        li := gamemap.floor_near(m, x, y, h)
        if li < 0 do continue
        n := gamemap.Node{u16(li), i32(x), i32(y)}
        d := gamemap.cell_centre(m, x, y) - goal
        if d2 := d.x * d.x + d.y * d.y; d2 < best_d && gamemap.standable(m, n, agent) do best, best_d = n, d2
    }
    return best
}
