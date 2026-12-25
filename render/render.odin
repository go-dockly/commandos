package render

import "../actors"
import "../game"
import "../gamemap"
import "../mission"
import "../nav"
import "../plane"
import "../planedraw"
import "../rail"
import "../raildraw"
import "../geom"

import "core:math"
import "vendor:wgpu"

import "../../owgpu/gpu"
import "../../owgpu/draw"

// Everything that turns simulation state into pixels lives in render.odin and
// hud.odin, on WebGPU through owgpu's draw/: solid shapes for the scene, a canvas for
// the display. This is the only place (besides main.odin and the isometric
// camera) that touches them, so the simulation stays headless.
//
// The render procs take the World by value. A World is a handful of slices
// and small structs, so the copy is cheap, and it means a render proc cannot
// mutate the simulation.

Colour :: [4]u8

RAYWHITE   :: Colour{245, 245, 245, 255}
GRAY       :: Colour{130, 130, 130, 255}
DARKGRAY   :: Colour{80, 80, 80, 255}
YELLOW     :: Colour{253, 249, 0, 255}
GOLD       :: Colour{255, 203, 0, 255}
ORANGE     :: Colour{255, 161, 0, 255}
RED        :: Colour{230, 41, 55, 255}
MAROON     :: Colour{190, 33, 55, 255}
GREEN      :: Colour{0, 228, 48, 255}
DARKGREEN  :: Colour{0, 117, 44, 255}
BLUE       :: Colour{0, 121, 241, 255}
DARKBLUE   :: Colour{0, 82, 172, 255}

// The passes, and the mission's map as meshes: it does not change while it is
// played, so it is built once.
Renderer :: struct {
    g: ^gpu.Device,
    solid: draw.Solid,
    canvas: draw.Canvas,
    depth: draw.Depth,
    ground: draw.Solid_Mesh,
    edges: draw.Solid_Mesh,
    rails: draw.Solid_Mesh,
    machines: map[^rail.Vehicle]raildraw.Machine,
    planes: map[^plane.Model]planedraw.Machine,
    effects: planedraw.Effects,
}

// Falls on the models; the greybox round them is flat.
SUN :: draw.Light{{-0.5, -1, -0.35}, 0.5}

init :: proc(r: ^Renderer, g: ^gpu.Device, level: game.World) -> (ok: bool) {
    r.g = g
    r.solid = draw.solid_init(g) or_return
    r.canvas = draw.canvas_init(g) or_return

    lvl := level.level
    shapes: draw.Shapes
    defer draw.shapes_destroy(&shapes)
    render_map(&shapes, &lvl.game_map)
    r.ground = draw.solid_mesh(g, shapes.opaque[:])
    r.edges = draw.solid_mesh(g, shapes.lines[:])

    clear(&shapes.opaque)
    for &t in lvl.railway.tracks do raildraw.track_shapes(&shapes, &t)
    r.rails = draw.solid_mesh(g, shapes.opaque[:])
    for &v in lvl.railway.vehicles do r.machines[&v] = raildraw.machine_make(g, &r.solid, v.model)
    for m in lvl.hangar.models do r.planes[m] = planedraw.machine_make(g, &r.solid, m)
    if len(r.planes) > 0 do r.effects = planedraw.effects_make(g, &r.solid)
    return gpu.errors == 0 // a shader that does not compile is one, and printed
}

destroy :: proc(r: ^Renderer) {
    draw.solid_mesh_free(&r.ground)
    draw.solid_mesh_free(&r.edges)
    draw.solid_mesh_free(&r.rails)
    for _, &m in r.machines do raildraw.machine_destroy(&m)
    delete(r.machines)
    for _, &m in r.planes do planedraw.machine_destroy(&m)
    delete(r.planes)
    planedraw.effects_destroy(&r.effects)
    draw.depth_destroy(&r.depth)
    draw.canvas_destroy(&r.canvas)
    draw.solid_destroy(&r.solid)
    r^ = {}
}

// The whole frame into `target` (w x h pixels, the window's size in points
// times `scale`): the scene, then the display over it.
frame :: proc(
    r: ^Renderer,
    enc: wgpu.CommandEncoder,
    target: wgpu.TextureView,
    w, h: u32,
    size: [2]f32,
    scale: f32,
    steady: draw.Mat4, // projection times view, before blasts shake it
    state: game.World,
    debug_path: nav.Path,
) {
    draw.depth_ensure(r.g, &r.depth, w, h)
    thrown: [2]f32
    for p, k in state.planes do thrown += planedraw.shake(state.level.hangar.of[k], p)
    view_projection := planedraw.moved(steady, thrown)
    sky := RAYWHITE
    pass := wgpu.CommandEncoderBeginRenderPass(enc, &{
        label = "scene",
        colorAttachmentCount = 1,
        colorAttachments = &wgpu.RenderPassColorAttachment{
            view = target, loadOp = .Clear, storeOp = .Store, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED,
            clearValue = {f64(sky.r) / 255, f64(sky.g) / 255, f64(sky.b) / 255, 1},
        },
        depthStencilAttachment = &wgpu.RenderPassDepthStencilAttachment{
            view = r.depth.view, depthLoadOp = .Clear, depthStoreOp = .Discard, depthClearValue = 1,
        },
    })
    draw.solid_add(&r.solid, r.ground, view_projection, 1, .Two_Sided)
    draw.solid_add(&r.solid, r.edges, view_projection, 1, .Lines)
    draw.solid_add(&r.solid, r.rails, view_projection, 1, .Two_Sided)
    for &t in state.trains {
        raildraw.train_add(&r.solid, &t.train, r.machines, view_projection, SUN)
        raildraw.steam_add(&r.solid, &t.train)
    }
    for s, i in state.planes {
        m := state.level.hangar.of[i]
        planedraw.plane_add(&r.solid, &r.planes[m], m, s, state.level.hangar.at[i], view_projection, SUN)
    }
    world(&r.solid, state, debug_path)
    // see-through, so after all that is not
    for s, i in state.planes do planedraw.effects_add(&r.solid, &r.effects, state.level.hangar.of[i], s, state.level.hangar.at[i], view_projection, i)
    draw.solid_draw(r.g, &r.solid, pass, view_projection)
    wgpu.RenderPassEncoderEnd(pass)
    wgpu.RenderPassEncoderRelease(pass)

    draw.canvas_begin(&r.canvas, size, scale)
    hud_draw(&r.canvas, state)
    draw.canvas_draw(&r.canvas, enc, target, w, h)
}

// Map a simulation point into the renderer's 3D space (x → x, y → z).
point_to_world :: proc(p: geom.Point, height: f32 = 0) -> [3]f32 {
    return [3]f32{p.x, height, p.y}
}

// What moves or changes, as shapes for this frame. debug_path is optional;
// pass an empty result to draw nothing.
world :: proc(s: ^draw.Shapes, world: game.World, debug_path: nav.Path) {
    render_debug_path(s, debug_path)
    render_objective(s, world)
    render_charges(s, world)
    render_extraction(s, world)
    if world.ride.state == .Aboard do render_stowaway(s, world)
    else do render_player(s, world.player)
    render_guards(s, world.guards)
}

render_debug_path :: proc(s: ^draw.Shapes, path: nav.Path) {
    if !path.found || len(path.points) == 0 {
        return
    }

    // Path nodes sit just above ground level.
    for i in 0..<len(path.points) {
        point := point_to_world(path.points[i], 0.18)
        draw.shape_sphere(s, point, 0.20, GOLD)

        if i + 1 < len(path.points) {
            next := point_to_world(path.points[i + 1], 0.18)
            draw.shape_line(s, point, next, GOLD)
        }
    }
}

// Objective marker: gold until retrieved, then greyed out.
render_objective :: proc(s: ^draw.Shapes, world: game.World) {
    if world.level.objective.id == "" || world.level.objective.kind == mission.DESTROY {
        return
    }

    color := GOLD
    if world.objective_complete {
        color = GRAY
    }

    draw.shape_box(s, {world.level.objective.x, 0.5, world.level.objective.y}, {1.2, 1, 1.2}, color)
}

// Where a charge can be laid, and one that is: it blinks, faster towards the end.
render_charges :: proc(s: ^draw.Shapes, world: game.World) {
    for p, i in world.planes do if !p.blown {
        at := world.level.hangar.at[i]
        for c, k in world.level.hangar.of[i].spots {
            q := plane.on_map(at, c.at)
            if !p.armed {
                draw.shape_sphere(s, {q.x, q.z, q.y}, 0.16, GOLD)
            } else if k == p.spot && p.lit == 0 {
                on := math.mod(p.time * (4 if p.time < 3 else 1.5), 1) < 0.5
                draw.shape_sphere(s, {q.x, q.z, q.y}, 0.3, RED if on else MAROON)
            }
        }
    }
}

// Extraction: faded while locked, solid green once the objective is complete.
render_extraction :: proc(s: ^draw.Shapes, world: game.World) {
    color := GREEN
    if !world.objective_complete {
        color.a = 76
    }

    e := world.level.extraction
    draw.shape_cylinder(s, {e.x, 0.5, e.y}, {e.x, 1.5, e.y}, e.radius, 16, color)
}

PLAYER_FACING_INDICATOR_LENGTH :: 2.5
GUARD_FACING_INDICATOR_LENGTH  :: 1.8

// Inside a wagon he cannot be seen: a small mark over its roof says where.
render_stowaway :: proc(s: ^draw.Shapes, world: game.World) {
    top := rail.car_footprint(&world.trains[world.ride.train].train, world.ride.car).top
    draw.shape_sphere(s, point_to_world(world.player.position, top + 1), 0.4, BLUE)
}

render_player :: proc(s: ^draw.Shapes, player: actors.Player) {
    lift: f32 = 0.6 if player.crouched else 1
    position := point_to_world(player.position, player.h + lift)
    facing_tip := point_to_world(
        {
            player.position.x + player.facing.x * PLAYER_FACING_INDICATOR_LENGTH,
            player.position.y + player.facing.y * PLAYER_FACING_INDICATOR_LENGTH,
        },
        player.h + lift,
    )

    draw.shape_sphere(s, position, player.radius, BLUE)
    draw.shape_line(s, position, facing_tip, DARKBLUE)
}

render_guards :: proc(s: ^draw.Shapes, guards: []actors.Guard) {
    for guard in guards {
        if guard.dead { // lies as he faced
            lie := [3]f32{guard.facing.x, 0, guard.facing.y} * 0.6
            at := point_to_world(guard.position, guard.h + 0.3)
            draw.shape_capsule(s, at - lie, at + lie, 0.3, {70, 30, 36, 255})
            continue
        }
        position := point_to_world(guard.position, guard.h + 1)
        facing_tip := point_to_world(
            {
                guard.position.x + guard.facing.x * GUARD_FACING_INDICATOR_LENGTH,
                guard.position.y + guard.facing.y * GUARD_FACING_INDICATOR_LENGTH,
            },
            guard.h + 1,
        )

        color := RED
        #partial switch guard.awareness.state {
        case .SUSPICIOUS:
            color = ORANGE
        case .ALERTED:
            color = MAROON
        }

        draw.shape_sphere(s, position, guard.radius, color)
        draw.shape_line(s, position, facing_tip, MAROON)
    }
}
MAP_FLOOR_COLOURS := [gamemap.Surface]Colour{
    .Ground = {150, 152, 140, 255},
    .Road   = {170, 170, 166, 255},
    .Grass  = {110, 150, 90, 255},
    .Gravel = {170, 160, 130, 255},
    .Roof   = {196, 120, 84, 255},
    .Floor  = {170, 150, 120, 255},
    .Water  = {80, 120, 170, 255},
    .Deep   = {40, 60, 110, 255},
}

// The gameplay map, the way the rules see it: each floor a thin slab at its
// height, each solid span a box (buildings, walls, cars; canopies green and
// floating). Runs of equal cells along x are merged into one box, so a
// street-sized map is a few thousand boxes, not one per cell. Built once, in
// init.
render_map :: proc(shapes: ^draw.Shapes, m: ^gamemap.Map) {
    c := m.cell
    SLAB :: f32(0.06)
    for &l, li in m.layers {
        for ly in 0 ..< l.h {
            lx := 0
            for lx < l.w {
                i := ly * l.w + lx
                if l.height[i] == gamemap.NO_FLOOR {
                    lx += 1
                    continue
                }
                run := 1
                for lx + run < l.w && l.height[i + run] == l.height[i] && l.surface[i + run] == l.surface[i] do run += 1
                h := gamemap.metres(l.height[i])
                x0 := f32(l.x + lx) * c
                y0 := f32(l.y + ly) * c
                col := MAP_FLOOR_COLOURS[l.surface[i]]
                if li > 0 do col = MAP_FLOOR_COLOURS[.Roof]
                draw.shape_box(shapes, {x0 + f32(run) * c * 0.5, h - SLAB * 0.5, y0 + c * 0.5}, {f32(run) * c, SLAB, c}, col)
                lx += run
            }
        }
    }
    for y in 0 ..< m.h {
        for k in 0 ..< gamemap.SPANS {
            x := 0
            for x < m.w {
                s := m.spans[y * m.w + x][k]
                if s.top <= s.bottom {
                    x += 1
                    continue
                }
                run := 1
                for x + run < m.w && m.spans[y * m.w + x + run][k] == s do run += 1
                lo := max(gamemap.metres(s.bottom), 0)
                hi := gamemap.metres(s.top)
                ground, _ := gamemap.height(m, {0, i32(x), i32(y)})
                canopy := lo > ground + 1
                col := Colour{90, 130, 80, 255} if canopy else Colour{150, 110, 80, 255}
                centre := [3]f32{(f32(x) + f32(run) * 0.5) * c, (lo + hi) * 0.5, (f32(y) + 0.5) * c}
                draw.shape_box(shapes, centre, {f32(run) * c, hi - lo, c}, col)
                draw.shape_box_edges(shapes, centre, {f32(run) * c, hi - lo, c}, {80, 80, 80, 102})
                x += run
            }
        }
    }
    for l in m.links {
        if l.a.interior != "" || l.b.interior != "" do continue
        a := gamemap.node_point(m, {u16(l.a.layer), i32(l.a.x), i32(l.a.y)})
        b := gamemap.node_point(m, {u16(l.b.layer), i32(l.b.x), i32(l.b.y)})
        draw.shape_line(shapes, {a.x, a.z + 0.1, a.y}, {b.x, b.z + 0.1, b.y}, YELLOW)
        draw.shape_sphere(shapes, {a.x, a.z + 0.2, a.y}, 0.2, YELLOW)
        draw.shape_sphere(shapes, {b.x, b.z + 0.2, b.y}, 0.2, YELLOW)
    }
}
