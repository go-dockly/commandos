package geom

// Single simulation coordinate type: map metres in the top view, x right and
// y down. Height is never a Point coordinate; actors carry their floor height
// separately, and the renderer maps (x, y) at height h to 3D (x, h, y).
Point :: struct {
    x: f32,
    y: f32,
}

// The ground extent of a mission, in map metres: width along x, depth along
// y. "height" is kept for vertical measures only.
Bounds :: struct {
    width: f32,
    depth: f32,
}
