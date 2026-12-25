# Operation Eagle Nest — Greybox v0.1

A small, deliberately readable infiltration sandbox for the Commandos-inspired prototype.

**Last reviewed:** 2026-12-06
**Repository:** [go-dockly/commandos](https://github.com/go-dockly/commandos)
**Branch:** main
**Engine/language:** Odin on WebGPU (`vendor:wgpu`), through [owgpu](https://github.com/go-dockly/owgpu)
**Stage:** Greybox systems prototype; preparing the first playable mission

## Build and run

Check out [owgpu](https://github.com/go-dockly/owgpu) beside this repository and set up the toolchain as its README says. Then

```
odin build . -out:commandos -o:speed
./commandos                                                     # Operation Eagle Nest
./commandos mission/railway/mission.json                        # one with a train; needs ../models
./commandos mission/airfield/mission.json                       # one with planes to blow up; needs ../models
./commandos ../sandtable/levels/krakow/build/mission.json       # a mission sandtable exported
./commandos --shot picture.png                                  # the first frame as a picture, without a window
for p in gamemap rail plane wreck actors nav game; do odin test $p; done   # the simulation, without a window
```

## Current baseline

- Every mission plays on a gameplay map (see *Gameplay map* below), as [sandtable](https://github.com/go-dockly/sandtable) exports it: `mission.load` refuses a mission without `"map"`. There is no 2D geometry any more; buildings, walls, cover and trees are map features with real heights.
- Operation Eagle Nest, the greybox mission, is a 100 × 100 m map (`mission/eagle/map.json`, generated once from its old 2D layout: barracks 4 m, watchtower 8 m, walls 2.5 m, crates 2 m, a 1 m barrel, trees with trunks and canopies from 3 m).
- Shared mission collision queries used by movement and navigation.
- Player movement and guard patrol behaviour.
- Guard vision with range, field-of-view and occlusion by the map's solid spans.
- Sound events with distance-based intensity and hearing thresholds.
- Guard awareness states: UNAWARE, SUSPICIOUS, ALERTED and RECOVERING.
- Last-known-position tracking with sight taking priority over sound.
- A guard who sees a dead one is alert and shouts (`guard_finds_body`), once for each body; the player comes first.
- A guard with a single patrol point has a post, looks the way his `"facing"` says (degrees from the map's +x towards +y), and returns to it after a noise or an alert.
- Guard investigation, search pauses/scanning and return-to-patrol behaviour.
- Grid-based A* navigation with obstacle avoidance and diagonal corner-cut prevention.
- Regression coverage for pursuit steering, pursuit around obstacles, patrol/recovery navigation and the recent moving-target jitter issue.
- A headless simulation entry point: `game.update(world, input, dt)`. `Input` is a plain struct filled from the keyboard in `main.odin`, and `World` owns the mission, player, guards and mission progress, so the whole simulation runs without a window.
- The documents objective: modelled in mission data, completed by pressing E within `OBJECTIVE_INTERACT_RADIUS` of it.
- Extraction gated on the objective, a success outcome that freezes the world, and restart (R) via `world_reset`.
- Failure: any guard touching the player (overlapping circles) ends the mission as `FAILED`, whatever the guard's awareness state; so does a moving train. The world freezes until restart.
- Greybox feedback: objective marker, locked/unlocked extraction pad, objective status text and a mission-complete banner.
- Rendering is separated from the simulation. `render/render.odin` (3D scene) and `render/hud.odin` (2D overlay) read a `World` by value and draw the map the rules use (floors at their heights, solid spans as boxes, links), so what you see is what blocks movement and sight, at its real height. `main.odin` is only the window, camera, input and frame loop. Only `main.odin` and the `render/`, `raildraw/`, `planedraw/` and `camera/` packages touch the window and the GPU, through owgpu's `window/` and `draw/`.

## Gameplay map (`gamemap/`)

The layered grid sandtable builds from a capture and the game plays on (sandtable's `docs/map_spec.md`): layer 0 the ground, upper layers roofs and floors, solid spans per cell for sight, links (stairs, ladders, doors, windows, drops, climbs) between places walking can't join, and interiors as maps of their own. It holds the format (`.map.json` plus little-endian `.map.bin`), one A* over (layer, x, y) nodes and links, `can_see` (a 3D ray against spans) with stance heights, `visible` for drawing a cone, and the edits sandtable applies. No window, no clock, no randomness. sandtable imports it with `-collection:cmd=../commandos`.

`odin test gamemap`: 14 tests. On a 400 × 400 cell town (200 m at 0.5 m) a corner-to-corner path takes about 40 ms with `-o:speed`, a 30 m cone under 1 ms. A mission that names a map (`"map": "map.json"`, as sandtable's export writes it) plays on it: positions are map metres, the player and guards have a floor height, movement is a body 0.8 m across that needs a floor within a 0.4 m step under it, guards route with gamemap's A* (stairs and ladders included), and sight is `gamemap.can_see_body` from a 1.7 m eye against the target's stance: sneaking crouches, so a low wall hides you. `E` next to a ladder's end takes it. A guard's `"height"` is the floor its patrol is on (a tower roof). `game/map_slice_test.odin` plays the slice headless: a patrol, sight over a low wall, a tower guard, the ladder, a guard following up it, and a mission loaded with its map files.

## Trains (`rail/`)

Vehicles coupled into trains on a track, as `gamemap` without a window, a clock or randomness, so sandtable can preview with it. `track.odin` is a line on the map measured in metres, `vehicle.odin` reads a vehicle from its model, `train.odin` moves, couples and uncouples, `run.odin` makes a train's stops, and opens the doors of cars that have any while it stands there.

One number drives a train: the metres its front has come along the track. Places, wheels, rods and chains follow from it, so nothing slips and a saved train is a few numbers.

A vehicle needs no file beside its model: the nodes' names say what it is (`wheel_1`, `driver_1`, `buffer_front`, `hook_rear`, `shackle_rear`, `link_rear`; the list is at the top of `vehicle.odin`). Models are in metres, face +z and stand with y = 0 on the rails; a wheel's radius is its axle's height.

The mission places them (`mission/trains.odin`), in map metres like spawns and patrols: `vehicles` name the models, `tracks` are lines through points, which may lie outside the map, and `trains` have a place, a speed, cars and stops. A train or a stop goes to the track's nearest place to its `x`, `y`; rails lie on the ground unless a point gives its `h`. What cannot be right is refused with the reason. Draw them in sandtable ([its guide](https://github.com/go-dockly/sandtable/blob/main/docs/tracks.md)), whose export writes all three; model paths are relative to the exported mission.

The models are in [models](https://github.com/go-dockly/models), checked out beside this repository.

```
./commandos mission/railway/mission.json    # a yard with a train that comes, waits and goes
odin run tools/train                        # one to drive
```

A train is in everybody's way (`mission/traffic.odin`):

- It blocks sight and movement, standing or moving. A tower guard sees over it; under a bridge nobody minds the one on it.
- Moving, it kills whom it runs into, the player (`FAILED`) and guards alike. Standing right beside a passing one is safe.
- A guard on his round lets a coming train pass. After a noise or the player he does not look, so he can be lured in front of one.
- Guards walk round a parked train, and plan anew when one stops or leaves.

- Its din drowns what is not louder at a guard's ear (`traffic_din`): run past behind him while it goes by. A slow train is quieter, a parked one silent.
- A dead guard is hidden while the train is over him. Whoever sees him then shouts, goes there alert, looks around and returns to his round; those in earshot come to the shout, unless the din drowns that too.

The player can ride in a car that has doors (`game/ride.odin`):

- `E` at an open doorway climbs in, while the train stands. It takes 0.6 s, in which he can be seen, heard and touched as anywhere. When he is at the documents too, `E` takes those first.
- Inside, nobody sees, hears or touches him, and he goes where the wagon goes. The doors open at the next stop: `E` gets him out, on the side the held direction points to, else on the side he came in. If there is no room there he takes the other side, if neither has any he stays.
- An alerted guard who gets to a doorway while the doors are open finds him: `FAILED`. One who saw him climb in comes looking. A calm one walks past, and once the doors are shut he is safe.
- A wagon that carries him through the extraction zone counts as reaching it.

In the Yard the train halts three times: by the spawn, at the station, by the way out.

Not there yet: points.

## Planes (`plane/`)

Parked aircraft that can be blown up. `plane.odin` reads one from its model and says where its pieces are at any time after the blast, without a window, a clock or randomness; `planedraw/` draws it and the fire, for `render/` and `tools/plane`.

A model holds the plane twice: under `whole` as it stands, under `broken` cut in pieces, which are shown from the moment the charge goes off, behind the flash. How they fly is baked, one clip of 9 s for each place a charge can lie, so a blast is always the same and a saved one is two numbers. After it they lie where the clip left them. As with vehicles the nodes' names say the rest (`charge_*`, `burst_*`, `fire_*`, `trail_*`, `solid_*`, `over_*`, `wreck_*`, clips `blast_*`; the list is at the top of `plane.odin`).

A tank goes the same way. What only one of its spots gives off has that spot's name in it: `shot_*` where it is struck, a flash and pale dust and no fireball, `glow_*` in the holes, `flame_*` and `jet_*` out of its hatches, `smoke_*`, `trail_*` what its turret draws after it through the air, and `thud_*` the dust where that comes down (`planedraw/spots.odin`).

The mission places them (`mission/planes.odin`), in map metres: `"planes": [{ "id", "model", "x", "y", "facing" }]`, facing in degrees like a guard's post. An objective of `"type": "destroy"` is done when the plane it names in `"plane"` is gone, or all of them if it names none.

```
./commandos mission/airfield/mission.json    # three bombers on an apron, four guards
./commandos mission/airfield/fighters.json   # four fighters in two pairs, close enough for one to set off the other
./commandos mission/airfield/ju52.json       # three transports: the right charge takes two, the third needs its own
./commandos mission/airfield/stuka.json      # three Stukas wingtip to wingtip: the right charge takes all three
odin run tools/plane                         # one to blow up: 1 2 3, SPACE, B
```

What happens (`game/sabotage.odin`):

- `E` within `PLANT_REACH` of a wheel bay or the nose lays a charge there. It goes off after `FUSE`, 8 s, and cannot be taken back. One plane takes one.
- Each burst kills who is within `DEADLY_REACH` (7.5 m) times its size, the player (`FAILED`) and guards alike, unless a wall stands between. The fuel goes up a moment after the charge, and reaches further.
- A plane whose side is within `SPREAD_REACH` (7 m) times a burst's size catches fire, and goes up itself after 2.6 to 5.5 s, sooner the nearer it stands; a wall between keeps it off. Its wings count, though men walk under them (`over_*`): of bombers parked wing tip to wing tip, a charge in the wheel bay on that side takes the next one along, one under the nose does not.
- The bang is heard all over the airfield, and guards come to look: a second plane is easier, or harder, for it.
- A plane blocks sight and movement, and guards walk round it. So do the big pieces of its wreck, where they lie; small ones are in nobody's way.

Not there yet: pieces do not hit houses or people, and nobody notices a charge.

## A train and its bridge blown up (`wreck/`)

A plane is blown up where it stands, so how it breaks can be baked. A train is anywhere on its bridge, at any speed. So this is reckoned as it happens: from the moment the charge goes off every car, span and pier block is a stiff box with its weight, 600 steps a second. No window, clock or randomness: the same blast at the same moment is the same wreck, whatever the frames' length.

```
odin run tools/wreck -o:speed       # SPACE blows it up, 1 .. 5 which pier, UP DOWN the train's speed, S slowly, B the boxes
```

- **The bridge** (`bridge.odin`): spans lie on piers, and do not stir until a pier under them goes. Then the pier folds, the two spans it carried tip about their other ends and slide off there.
- **The train** (`wreck.odin`): wheels keep to the rails, also to those of a span that is falling, until they are past the end, lifted or pushed off (`FLANGE`). Couplings hold `COUPLING`, 650 kN: two wagons hanging from one, never an engine. The driver brakes after `NOTICES`, 1 s, and every car by itself once a coupling parts.
- **Damage**: from a blow of `LOSES_PARTS`, 7 m/s, a car's wheels and doors come off and fly by themselves, and an engine's boiler bursts. `Wreck.hits` tells of every hard blow: where, how fast, how heavy.
- `wreckdraw/` draws it: lattice girders in place of a model of a bridge, dust, spray, steam, and the charge as `planedraw` has it.

Not there yet: it is not in the game. No mission has a bridge, nobody can lay a charge at one, and nobody is hurt by it. The cars' bodies do not bend or break. Loads and girders are full boxes, water is ground.

## Test coverage already present

| Test file | Existing coverage |
|---|---|
| guards_test.odin | Patrol and investigation movement, collision avoidance, arrival at last-known position, searching/scanning, recovery and patrol resumption, reacquisition, hearing, sight-over-sound priority, obstacle routing, unreachable targets, direct pursuit, moving-target jitter regression |
| awareness_test.odin | Initial state, suspicion accumulation/decay, alert persistence, sound suspicion, visual override, sound suspicion persistence during investigation |
| perception_test.odin | Vision range, field of view, building occlusion, wall openings |
| sound_test.odin | Noise intensity falloff, radius limits, hearing thresholds and invalid noise |
| navigation_test.odin | Direct paths, building avoidance, diagonal corner rules, blocked goals and out-of-bounds positions |
| game_test.odin | Pipeline through `game.update` with synthetic input: footsteps heard without line of sight, sneaking quieter than walking, sight building suspicion into an alert, player input stopped by geometry |
| mission_flow_test.odin | Objective interaction range and edge-triggering, extraction gating, missions without an objective, success and frozen world, restart returning to a clean state |
| mission_failure_test.odin | A guard touching the player fails the mission, the exact touch distance, failure winning over extraction in the same frame, frozen world, restart after failure, and a full see-alert-chase-catch pipeline |
| rail_test.odin | Rolling without sliding, both ways round; rods with the drivers at every quarter; buffers together and the chain on the hook, on a curve; uncoupling, rolling out, coupling again; the buffer stops; the gap across a ring's closing; footprints, and what they hide; halting on the spot at any frame length, once a lap; rails that rise without dipping |
| trains_test.odin | Trains out of a mission file: on the ground, halting, going on, starting again with the mission; every way a train can be wrong, refused for its own reason |
| traffic_test.odin | Trains among people: stopped by one, leaving one that stopped right beside, run over or just beside it, hidden behind it; a guard waiting, lured, stopping at its side, walking round, planning anew; footsteps drowned; a body under it; the restart; bridges |
| ride_test.odin | The player in a wagon: from stop to stop, out on either side or where there is room; only through an open door, and on its last moment; seen climbing in and dragged out, passed by a calm guard, safe behind shut doors; what is heard; the documents first, the way out aboard |
| plane_test.odin | A plane read from its model, and what is none; what each spot gives off, and where a flying piece was; its nose where it faces; the pieces where it stood at first, lying still at the end, and the wreck's boxes with them |
| sabotage_test.odin | Planes among people: in the way, walked round; a charge laid in reach, once; the fuse; who is killed by which burst, and sheltered by a wall; the noise; the wreck in the way where it lies; the player too near; the restart; fire going over to the plane beside it, and not further; one or all to destroy; every way a plane can be wrong |
| wreck_test.odin | A train on a whole bridge and round a bend as before; a pier cut: its two spans down and no others; falling by the book; the train over the edge, nothing thrown up or sunk in; the same wreck at any frame length; what a coupling holds; cars in time and past it; off the rails and not drawn back; wheels that come off |
| stuka_test.odin | The Stukas of `mission/airfield/stuka.json`, from `../models`: every charge can be laid and got away from, which neighbour catches fire from it, all three gone by the one at the middle nose, the way out open; guards keep their rounds; the pieces whole at first, lying on the ground at the end |
| bodies_test.odin | A dead guard found, shouted about, once; hidden by walls and low crates; the player first, a noise after; out of reach; guards returning to their posts |
| mission_reachability_test.odin | Loads the real `mission/eagle/mission.json` and checks, with the guards' own A*, that a position within `OBJECTIVE_INTERACT_RADIUS` of the objective and a position inside the extraction zone are both reachable from the spawn. |

Do not add duplicate tests for these behaviours without first identifying a specific uncovered case. Prefer strengthening an existing regression test or adding an integration test that covers a real gap.

## Important implementation notes

- `mission/mission.odin` models player spawn, extraction location/radius, the documents objective, guard patrol definitions and the map the mission names; everything solid lives in the map.
- `mission.json` also contains `routes`, which the runtime Mission structure does not model. Treat them as design notes, not an implemented gameplay system.
- Building interiors are solid on the map until a building gets an interior map, so the documents objective (inside the barracks) is reached from the building's outer face. `OBJECTIVE_INTERACT_RADIUS` is sized for that; revisit it if buildings gain walkable interiors.
- A mission with no objective (empty id) has extraction available from the start.
- Being caught is checked before the objective and extraction in `mission_progress_update`, so a guard touching the player on the same frame they reach extraction is a failure. Tests that walk the player across a map must keep guards off the route.
- The guard tests exercise AI functions and update behaviour directly. `game_test.odin` and `mission_flow_test.odin` cover the pipeline and mission flow through `game.update` with synthetic input on small hand-built missions, each on a flat map from `testmap` (a package only tests import: flat ground plus buildings, walls and crates, stamped the way sandtable stamps a real map; actor tests offset their positions by `ORIGIN` so nobody starts on the map's edge); `mission_reachability_test.odin` covers the real `mission.json`, but only for reachability, not for a full playthrough.
- Within one `game.update`, a heard footstep turns the guard towards the noise before the perception pass runs. A guard with a clear view of the player can therefore hear, turn and see in the same frame, and sight then replaces the sound as the last-known source.
- The current jitter regression checks moving-target pursuit over time and caps coarse direction changes at 80 over 400 updates. It is useful coverage, but the threshold is permissive and should be treated as a regression guard, not proof of perfect pursuit.
- Navigation is gamemap's A* over (layer, x, y) nodes and links; `nav.find_path` wraps it for the actors. `navigation_bench_test.odin` is the measuring tool: it does nothing in a normal `odin test nav`, and `odin test nav -o:speed -define:NAV_BENCH=true -define:ODIN_TEST_NAMES=nav.bench_navigation -define:ODIN_TEST_THREADS=1` logs timings on Eagle Nest's map for a long route, a short patrol leg, an empty map, an unreachable goal and a burst of guards replanning in one frame. Last run (2026-12-06, Linux x86-64, `-o:speed`): spawn to extraction 0.21 ms, a patrol leg 0.07 ms, 8 replans in a frame 1.6 ms (9.5% of 16.6 ms), 64 replans 12.7 ms, an unreachable goal 3.9 ms.
- Every folder is an Odin package: `game/` (the world and its update), `actors/`, `mission/`, `nav/`, `gamemap/`, `rail/`, `plane/`, `wreck/` and `geom/` make up the simulation, `camera/` and `render/` show it, `raildraw/` draws tracks and trains (for `render/`, `tools/train` and sandtable), `planedraw/` planes and their blasts (for `render/` and `tools/plane`), `wreckdraw/` a bridge and a train coming down (for `tools/wreck`), `testmap/` is for tests.
- Keep gameplay geometry authoritative and independent of rendering. Gaussian splatting and production art remain later visual milestones, not prerequisites for the first playable mission.

## What is not yet a complete playable mission

The objective, extraction gating, success outcome and restart are implemented (see the baseline above). What remains:

1. Playable feedback — the greybox HUD shows objective status and the outcome, but not guard awareness beyond sphere colour.
2. Manual playthrough — the objective, extraction, failure and restart loop is covered by tests but has not yet been played through in a running build.
3. Failure tuning — touching is currently instant failure, so patrol routes and guard speed decide how forgiving the mission is. Judge that in a playthrough before changing the rule.

These are the priorities for the first playable mission. New AI features, Gaussian rendering, character animation, inventory, multiple commandos and a mission editor should not displace this milestone unless they are required to make the core loop playable.

## Recommended next milestone: first playable mission

Build the smallest complete loop using the existing greybox:

1. Load the current mission and spawn the player and guards.
2. Allow the player to infiltrate while guards patrol, perceive, investigate and recover.
3. Reach and interact with the documents objective.
4. Mark the objective complete and enable extraction.
5. Reach the extraction zone and trigger mission success.
6. Allow restart so the mission can be replayed.

### Acceptance criteria

- The mission can be started from a clean launch.
- The objective is visible/readable and can be completed through player interaction.
- Extraction cannot complete before the objective is complete.
- Entering extraction after objective completion produces a clear success state.
- Restart returns the mission to a clean initial state.
- Existing guard, awareness, perception, sound and navigation tests continue to pass.
- New tests cover objective interaction, progression gating, extraction and restart.

## Working agreements for future development

- Work from the current main state unless a different branch is explicitly agreed.
- Inspect the current implementation and tests before proposing new tests or changing behaviour.
- Avoid duplicating existing coverage; identify the precise missing behaviour first.
- Make one focused change at a time, run the tests (`odin test` on `gamemap`, `rail`, `plane`, `wreck`, `actors`, `nav` and `game`), and report the actual result.
- Keep patches aligned with the current source files; do not assume an older file layout or enum/state model.
- Preserve the separation between mission/gameplay geometry and rendering.
- Update this document when a milestone materially changes what is implemented or what remains.

## Source of truth

The code and tests on the reviewed branch are authoritative. [mission/eagle/README.md](mission/eagle/README.md) describes the mission; this file records the current implementation baseline and the immediate next milestone.