package rail

// What a vehicle is, read from its model by its nodes' names. No file beside
// the model to keep in step with it.
//
// The model: metres, y up, facing +z, y = 0 on top of the rails, z = 0
// anywhere between the axles. Its nodes:
//
//   wheel_1, wheel_2 ..    turned by the way they run. An axle stands at its
//                          wheels' radius, so its height is the radius
//   driver_1, driver_2 ..  the same, and joined by rods: a train with one can
//                          pull
//   buffer_front, _rear    empty: where the vehicle ends
//   hook_front, _rear      empty: where the neighbour's chain is hung. A
//                          vehicle without one cannot be coupled there
//   shackle_front, _rear   the chain's first half, hanging, its node on its pin
//     link_front, _rear    the second, its node where the two join
//       link_end_front ..  empty: what goes over the hook
//   chimney_1, chimney_2 ..  empty: where steam comes out
//   door_1, door_2 ..      slide, by the clip "doors"; those of a side meet in the
//                          middle of its opening, where one climbs in
//   anything else          stays, or is moved by a clip
//
// The clip "drive", if there is one, is one turn of driver_1 however long it
// lasts: the rods. The clip "doors", if there is one, opens them from its first
// key to its last; run.odin plays it at a stop, and back before it leaves.

import "core:fmt"
import "core:math"
import "core:math/linalg"

import "../../owgpu/glb"

Mat4 :: matrix[4, 4]f32

End :: enum {
    Front,
    Rear,
}

Wheel :: struct {
    node:   int,
    radius: f32,
}

Coupling :: struct {
    has_hook:      bool,
    hook:          [3]f32, // in the vehicle
    shackle, link: int,    // nodes; -1: no chain at this end
    pin:           [3]f32,
    first, second: [3]f32, // the halves as they hang: pin to joint, joint to end
}

Vehicle :: struct {
    model:    glb.Model,
    length:   f32,
    buffers:  [End]f32, // z; the front one's is the larger
    axles:    [End]f32, // z of the first and the last
    lo, hi:   [3]f32,   // bounds
    wheels:   []Wheel,
    driver:   f32, // driver_1's radius; 0: it cannot pull
    drive:    int, // the clip; -1: none
    doors:    int, // the same
    coupling: [End]Coupling,
    chimneys: [][3]f32,
    doorways: [][3]f32, // the middle of each side's opening; none without the clip "doors"
    mass:     f32, // for what happens when two trains meet; tonnes, or anything else
}

// Reads a model. err is "" if it is a vehicle; temp allocated.
vehicle_load :: proc(path: string, mass := f32(10)) -> (v: Vehicle, err: string) {
    m, e := glb.load(path, apart = true)
    if e != "" do return {}, e
    v, err = vehicle_make(m, mass)
    if err != "" do glb.destroy(&m)
    return
}

// Takes the model over.
vehicle_make :: proc(m: glb.Model, mass := f32(10)) -> (v: Vehicle, err: string) {
    v.model, v.mass, v.lo, v.hi = m, mass, m.lo, m.hi
    at := glb.rest(m, context.temp_allocator)

    wheels := make([dynamic]Wheel)
    defer if err != "" do delete(wheels)
    v.axles = {.Front = min(f32), .Rear = max(f32)}
    for kind in ([]string{"driver", "wheel"}) do for n := 1; ; n += 1 {
        i := glb.find(m, fmt.tprintf("%s_%d", kind, n))
        if i < 0 do break
        p := at[i][3].xyz
        if p.y <= 0 do return {}, fmt.tprintf("%s_%d is not above the rails", kind, n)
        if v.driver == 0 && kind == "driver" do v.driver = p.y
        append(&wheels, Wheel{i, p.y})
        v.axles[.Front], v.axles[.Rear] = max(v.axles[.Front], p.z), min(v.axles[.Rear], p.z)
    }
    if v.axles[.Front] - v.axles[.Rear] < 0.1 do return {}, "fewer than two axles (wheel_1, wheel_2, driver_1 ..)"

    NAMES :: [End]string{.Front = "front", .Rear = "rear"}
    for name, end in NAMES {
        node :: proc(m: glb.Model, what, end: string) -> int {return glb.find(m, fmt.tprintf("%s_%s", what, end))}
        b := node(m, "buffer", name)
        if b < 0 do return {}, fmt.tprintf("no buffer_%s", name)
        v.buffers[end] = at[b][3].z

        c := Coupling{shackle = -1, link = -1}
        if h := node(m, "hook", name); h >= 0 do c.has_hook, c.hook = true, at[h][3].xyz
        s, l, e := node(m, "shackle", name), node(m, "link", name), node(m, "link_end", name)
        if s >= 0 && l >= 0 && e >= 0 {
            c.shackle, c.link, c.pin = s, l, at[s][3].xyz
            c.first, c.second = at[l][3].xyz - at[s][3].xyz, at[e][3].xyz - at[l][3].xyz
        }
        v.coupling[end] = c
    }
    v.length = v.buffers[.Front] - v.buffers[.Rear]
    if v.length <= 0 do return {}, "buffer_front is not in front of buffer_rear"
    v.drive = glb.find_clip(m, "drive")
    v.doors = glb.find_clip(m, "doors")
    v.wheels = wheels[:]
    chimneys := make([dynamic][3]f32)
    for n := 1; ; n += 1 {
        i := glb.find(m, fmt.tprintf("chimney_%d", n))
        if i < 0 do break
        append(&chimneys, at[i][3].xyz)
    }
    v.chimneys = chimneys[:]
    doorways := make([dynamic][3]f32)
    if v.doors >= 0 do for side in ([]f32{1, -1}) {
        sum, count := [3]f32{}, f32(0)
        for n := 1; ; n += 1 {
            i := glb.find(m, fmt.tprintf("door_%d", n))
            if i < 0 do break
            if p := at[i][3].xyz; p.x * side > 0 do sum, count = sum + p, count + 1
        }
        if count > 0 do append(&doorways, sum / count)
    }
    v.doorways = doorways[:]
    return v, ""
}

vehicle_destroy :: proc(v: ^Vehicle) {
    delete(v.wheels)
    delete(v.chimneys)
    delete(v.doorways)
    glb.destroy(&v.model)
    v^ = {}
}

// Every node's place in the vehicle after it ran `rolled` metres forwards.
// hung: for each end, where the end of its chain is held, in the vehicle (the
// neighbour's hook); nil: it hangs. doors: 0 shut to 1 open.
vehicle_places :: proc(v: ^Vehicle, rolled: f32, hung: [End]Maybe([3]f32), out: []Mat4, doors := f32(0)) {
    m := v.model
    poses := make([]glb.Pose, len(m.nodes), context.temp_allocator)
    for n, i in m.nodes do poses[i] = n.pose
    if v.drive >= 0 && v.driver > 0 {
        c := m.clips[v.drive]
        turns := rolled / (math.TAU * v.driver)
        glb.clip_pose(c, (turns - math.floor(turns)) * c.duration, poses)
    }
    if v.doors >= 0 do glb.clip_pose(m.clips[v.doors], clamp(doors, 0, 1) * m.clips[v.doors].duration, poses)
    for w in v.wheels {
        turns := rolled / (math.TAU * w.radius) // whole turns off first: an angle of thousands is a coarse one
        poses[w.node].rotation = linalg.quaternion_angle_axis_f32((turns - math.floor(turns)) * math.TAU, {1, 0, 0})
    }
    glb.places(m, poses, out)

    for c, end in v.coupling {
        to, held := hung[end].?
        if !held || c.shackle < 0 do continue
        joint, tip := chain(c.pin, to, linalg.length(c.first), linalg.length(c.second))
        out[c.shackle] = glb.pose_matrix({c.pin, linalg.quaternion_between_two_vector3(c.first, joint - c.pin), 1})
        out[c.link] = glb.pose_matrix({joint, linalg.quaternion_between_two_vector3(c.second, tip - joint), 1})
    }
}

// Two stiff pieces from a to b, sagging: where they join, and where the second
// ends, which is b unless that is out of reach.
@(private)
chain :: proc(a, b: [3]f32, l1, l2: f32) -> (joint, tip: [3]f32) {
    way := b - a
    d := linalg.length(way)
    if d < 1e-4 do return a - {0, l1, 0}, a - {0, l1 - l2, 0}
    dir := way / d
    reach := clamp(d, abs(l1 - l2) + 1e-4, l1 + l2 - 1e-4)
    x := (reach * reach + l1 * l1 - l2 * l2) / (2 * reach)
    down := linalg.normalize0([3]f32{0, -1, 0} + dir * dir.y) // square to the way
    joint = a + dir * x + down * linalg.sqrt(max(l1 * l1 - x * x, 0))
    return joint, a + dir * reach
}
