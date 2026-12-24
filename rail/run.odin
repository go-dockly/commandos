package rail

// A train with something to do: goes at its speed, halts with its front at
// each of its stops, waits, goes on. Round a closed track again and again;
// on an open one until the last stop or the buffer stops.

import "core:math"

// Seconds the doors take. They open once it stands and are shut when it leaves.
DOORS :: f32(2.5)

Stop :: struct {
    at:   f32, // metres along the track, where the train's front halts
    wait: f32, // seconds; below 0: it stays
}

Run :: struct {
    train:   Train,
    speed:   f32, // metres a second, along the track
    stops:   []Stop, // not owned
    next:    int, // len(stops): none left
    to_go:   f32, // metres to it
    waiting: bool,
    waited:  f32,
}

run_make :: proc(train: Train, speed: f32, stops: []Stop) -> (r: Run) {
    r.train, r.speed, r.stops = train, speed, stops
    aim(&r, 0)
    return
}

run_destroy :: proc(r: ^Run) {
    train_destroy(&r.train)
    r^ = {}
}

run_update :: proc(r: ^Run, dt: f32) {
    if dt <= 0 do return
    t := &r.train
    if r.waiting {
        wait := r.stops[r.next].wait
        r.waited += dt
        t.target, t.speed = 0, 0
        t.doors = min(r.waited / DOORS, 1)
        if wait >= 0 do t.doors = clamp(min(t.doors, (wait - r.waited) / DOORS), 0, 1)
        if wait < 0 || r.waited < wait do return
        r.waiting = false
        aim(r, r.next + 1)
    }
    t.target = r.speed
    if r.next < len(r.stops) {
        // as fast as it can still halt from, a little early on the brakes;
        // and in a long frame no farther than there
        there := max(r.to_go, 0) / dt
        t.target = min(r.speed, math.sqrt(2 * 0.8 * BRAKE * max(r.to_go, 0)), there)
        t.speed = min(t.speed, there)
    }
    was := t.front
    train_update(t, dt)
    ran := t.front - was
    if t.track.closed do ran -= math.round(ran / t.track.length) * t.track.length
    r.to_go -= ran
    if r.next >= len(r.stops) do return
    // what is left from where it is, not from many small steps added up
    left := r.stops[r.next].at - t.front
    if t.track.closed do left += math.round((r.to_go - left) / t.track.length) * t.track.length
    r.to_go = left
    if r.to_go < 0.02 do r.waiting, r.waited, t.speed, t.target = true, 0, 0, 0
}

// The next stop from `from` on that lies ahead.
@(private)
aim :: proc(r: ^Run, from: int) {
    t := &r.train
    for i in from ..< from + len(r.stops) {
        if !t.track.closed && i >= len(r.stops) do break
        d := r.stops[i % len(r.stops)].at - t.front
        if t.track.closed {
            d = track_wrap(t.track, d)
            if d < 0.05 && i != 0 do d += t.track.length // the one it stands at: once round
        }
        if d < 0 do continue
        r.next, r.to_go = i % len(r.stops), d
        return
    }
    r.next = len(r.stops)
}
