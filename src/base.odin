package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:mem/virtual"
import "core:simd"
import "core:time"

Vec2 :: [2]f32
Vec3 :: [3]f32
Vec4 :: [4]f32

Vec2_f64 :: [2]f64
Vec3_f64 :: [3]f64

// Column-major 4x4 matrix (m[col][row])
Mat4 :: matrix[4, 4]f32

Rect :: struct {
	x0: f32,
	y0: f32,
	x1: f32,
	y1: f32,
}

BBox_f64 :: struct {
	min: Vec3_f64,
	max: Vec3_f64,
}

BBox2_f64 :: struct {
	min: Vec2_f64,
	max: Vec2_f64,
}

Log_Level :: enum {
	Info,
	Warn,
	Error,
}

g_log_quiet: bool = false

log_msg :: proc(level: Log_Level, format: string, args: ..any) {
	if g_log_quiet && level == .Info {
		return
	}
	prefix := "[INFO] "
	switch level {
	case .Info:
		prefix = "[INFO] "
	case .Warn:
		prefix = "[WARN] "
	case .Error:
		prefix = "[ERROR] "
	}
	fmt.eprint(prefix)
	fmt.eprintf(format, ..args)
	fmt.eprintln()
}

// --- Arena helpers ---

arena_init :: proc(arena: ^virtual.Arena, reserve_bytes: uint = 64 * mem.Megabyte) -> virtual.Allocator_Error {
	return virtual.arena_init_growing(arena, reserve_bytes)
}

arena_allocator :: proc(arena: ^virtual.Arena) -> mem.Allocator {
	return virtual.arena_allocator(arena)
}

arena_reset :: proc(arena: ^virtual.Arena) {
	virtual.arena_free_all(arena)
}

arena_destroy :: proc(arena: ^virtual.Arena) {
	virtual.arena_destroy(arena)
}

// --- Alignment helpers ---

align_up_u64 :: proc(val: u64, align: u64) -> u64 {
	return (val + align - 1) & ~(align - 1)
}

align_up_int :: proc(val: int, align: int) -> int {
	return int(align_up_u64(u64(val), u64(align)))
}

// --- FNV-1a 64-bit hashing ---

FNV64_OFFSET_BASIS :: u64(0xcbf29ce484222325)
FNV64_PRIME :: u64(0x00000100000001b3)

fnv64a_bytes :: proc(data: []u8, seed: u64 = FNV64_OFFSET_BASIS) -> u64 {
	h := seed
	for b in data {
		h ~= u64(b)
		h *= FNV64_PRIME
	}
	return h
}

fnv64a_str :: proc(s: string, seed: u64 = FNV64_OFFSET_BASIS) -> u64 {
	return fnv64a_bytes(transmute([]u8)s, seed)
}

fnv64a_u64 :: proc(v: u64, seed: u64 = FNV64_OFFSET_BASIS) -> u64 {
	bytes := transmute([8]u8)v
	return fnv64a_bytes(bytes[:], seed)
}

// --- SIMD Hashing & Array Primitives ---

hash_bytes_simd :: proc(data: []u8, seed: u64 = FNV64_OFFSET_BASIS) -> u64 {
	n := len(data)
	if n < 32 {
		return fnv64a_bytes(data, seed)
	}
	primes := #simd[4]u64{
		0x9e3779b185ebca87,
		0xc2b2ae3d27d4eb4f,
		0x165667b19e3779f9,
		0x85ebca77c2b2ae63,
	}
	state := #simd[4]u64{
		seed ~ 0x9e3779b185ebca87,
		seed ~ 0xc2b2ae3d27d4eb4f,
		seed ~ 0x165667b19e3779f9,
		seed ~ 0x85ebca77c2b2ae63,
	}
	i := 0
	for i + 32 <= n {
		chunk: [4]u64
		mem.copy(&chunk[0], &data[i], 32)
		v := transmute(#simd[4]u64)chunk
		state = (state ~ v) * primes
		i += 32
	}
	lanes := simd.to_array(state)
	h := lanes[0] ~ (lanes[1] << 13 | lanes[1] >> 51) ~ (lanes[2] << 29 | lanes[2] >> 35) ~ (lanes[3] << 47 | lanes[3] >> 17)
	h ~= u64(n) * FNV64_PRIME
	if i < n {
		h = fnv64a_bytes(data[i:], h)
	}
	return h
}

simd_find_u64 :: proc(haystack: []u64, needle: u64, start: int = 0) -> int {
	n := len(haystack)
	if start < 0 || start >= n {
		return -1
	}
	needle_vec := #simd[4]u64{needle, needle, needle, needle}
	i := start
	for i + 4 <= n {
		chunk: [4]u64
		mem.copy(&chunk[0], &haystack[i], 32)
		eq := simd.lanes_eq(transmute(#simd[4]u64)chunk, needle_vec)
		if simd.reduce_or(eq) != 0 {
			arr := simd.to_array(eq)
			for k in 0 ..< 4 {
				if arr[k] != 0 {
					return i + k
				}
			}
		}
		i += 4
	}
	for i < n {
		if haystack[i] == needle {
			return i
		}
		i += 1
	}
	return -1
}

simd_find_u32 :: proc(haystack: []u32, needle: u32, start: int = 0) -> int {
	n := len(haystack)
	if start < 0 || start >= n {
		return -1
	}
	needle_vec := #simd[8]u32{needle, needle, needle, needle, needle, needle, needle, needle}
	i := start
	for i + 8 <= n {
		chunk: [8]u32
		mem.copy(&chunk[0], &haystack[i], 32)
		eq := simd.lanes_eq(transmute(#simd[8]u32)chunk, needle_vec)
		if simd.reduce_or(eq) != 0 {
			arr := simd.to_array(eq)
			for k in 0 ..< 8 {
				if arr[k] != 0 {
					return i + k
				}
			}
		}
		i += 8
	}
	for i < n {
		if haystack[i] == needle {
			return i
		}
		i += 1
	}
	return -1
}

simd_mark_u32_refs :: proc(ids: []u32, id_to_slot: []i32, marks: []u8) {
	n := len(ids)
	max_id := len(id_to_slot)
	max_slot := len(marks)
	i := 0
	for i + 8 <= n {
		chunk: [8]u32
		mem.copy(&chunk[0], &ids[i], 32)
		v := transmute(#simd[8]u32)chunk
		if simd.reduce_or(v) != 0 {
			for k in 0 ..< 8 {
				id := int(chunk[k])
				if id > 0 && id < max_id {
					slot := int(id_to_slot[id])
					if slot >= 0 && slot < max_slot {
						marks[slot] = 1
					}
				}
			}
		}
		i += 8
	}
	for i < n {
		id := int(ids[i])
		if id > 0 && id < max_id {
			slot := int(id_to_slot[id])
			if slot >= 0 && slot < max_slot {
				marks[slot] = 1
			}
		}
		i += 1
	}
}

simd_bbox_pts_f64 :: proc(xs, ys: []f64) -> (b: BBox2_f64, ok: bool) {
	n := min(len(xs), len(ys))
	if n <= 0 {
		return {}, false
	}
	if n < 4 {
		b.min = {xs[0], ys[0]}
		b.max = {xs[0], ys[0]}
		for i in 1 ..< n {
			b.min.x = min(b.min.x, xs[i])
			b.min.y = min(b.min.y, ys[i])
			b.max.x = max(b.max.x, xs[i])
			b.max.y = max(b.max.y, ys[i])
		}
		return b, true
	}
	vmin_x := #simd[4]f64{xs[0], xs[0], xs[0], xs[0]}
	vmax_x := vmin_x
	vmin_y := #simd[4]f64{ys[0], ys[0], ys[0], ys[0]}
	vmax_y := vmin_y
	i := 0
	for i + 4 <= n {
		cx, cy: [4]f64
		mem.copy(&cx[0], &xs[i], 32)
		mem.copy(&cy[0], &ys[i], 32)
		vx := transmute(#simd[4]f64)cx
		vy := transmute(#simd[4]f64)cy
		vmin_x = simd.min(vmin_x, vx)
		vmax_x = simd.max(vmax_x, vx)
		vmin_y = simd.min(vmin_y, vy)
		vmax_y = simd.max(vmax_y, vy)
		i += 4
	}
	b.min.x = simd.reduce_min(vmin_x)
	b.max.x = simd.reduce_max(vmax_x)
	b.min.y = simd.reduce_min(vmin_y)
	b.max.y = simd.reduce_max(vmax_y)
	for i < n {
		b.min.x = min(b.min.x, xs[i])
		b.min.y = min(b.min.y, ys[i])
		b.max.x = max(b.max.x, xs[i])
		b.max.y = max(b.max.y, ys[i])
		i += 1
	}
	return b, true
}

// --- Profiling Timer ---

Timer :: struct {
	start: time.Tick,
}

timer_start :: proc() -> Timer {
	return Timer{start = time.tick_now()}
}

timer_elapsed_ms :: proc(t: Timer) -> f64 {
	d := time.tick_since(t.start)
	return time.duration_milliseconds(d)
}

// --- Color packing (RGBA8 little-endian: R in bits 0..7, A in bits 24..31) ---

pack_rgba8 :: proc(r, g, b, a: u8) -> u32 {
	return u32(r) | (u32(g) << 8) | (u32(b) << 16) | (u32(a) << 24)
}

pack_rgba_f32 :: proc(c: Vec4) -> u32 {
	r := u8(clamp_f32(c.x, 0, 1) * 255.0 + 0.5)
	g := u8(clamp_f32(c.y, 0, 1) * 255.0 + 0.5)
	b := u8(clamp_f32(c.z, 0, 1) * 255.0 + 0.5)
	a := u8(clamp_f32(c.w, 0, 1) * 255.0 + 0.5)
	return pack_rgba8(r, g, b, a)
}

unpack_rgba8 :: proc(c: u32) -> Vec4 {
	return Vec4{
		f32(c & 0xff) / 255.0,
		f32((c >> 8) & 0xff) / 255.0,
		f32((c >> 16) & 0xff) / 255.0,
		f32((c >> 24) & 0xff) / 255.0,
	}
}

lerp_rgba8 :: proc(a, b: u32, t: f32) -> u32 {
	ca := unpack_rgba8(a)
	cb := unpack_rgba8(b)
	clamped := clamp_f32(t, 0, 1)
	res := ca + (cb - ca) * clamped
	return pack_rgba_f32(res)
}

// --- Scalar & Vector Math ---

clamp_f32 :: proc(v, lo, hi: f32) -> f32 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

clamp_f64 :: proc(v, lo, hi: f64) -> f64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

exp_smooth_f32 :: proc(current, target, rate, dt: f32) -> (next: f32, animating: bool) {
	k := 1.0 - math.exp(-rate * dt)
	next = current + (target - current) * k
	if math.abs(target - next) <= 0.005 {
		return target, false
	}
	return next, true
}

rect_width :: proc(r: Rect) -> f32 {
	return max(f32(0), r.x1 - r.x0)
}

rect_height :: proc(r: Rect) -> f32 {
	return max(f32(0), r.y1 - r.y0)
}

rect_contains :: proc(r: Rect, p: Vec2) -> bool {
	return p.x >= r.x0 && p.x < r.x1 && p.y >= r.y0 && p.y < r.y1
}

rect_intersect :: proc(a, b: Rect) -> Rect {
	res := Rect{
		x0 = max(a.x0, b.x0),
		y0 = max(a.y0, b.y0),
		x1 = min(a.x1, b.x1),
		y1 = min(a.y1, b.y1),
	}
	if res.x1 < res.x0 {
		res.x1 = res.x0
	}
	if res.y1 < res.y0 {
		res.y1 = res.y0
	}
	return res
}

rect_pad :: proc(r: Rect, amount: f32) -> Rect {
	res := Rect{
		x0 = r.x0 - amount,
		y0 = r.y0 - amount,
		x1 = r.x1 + amount,
		y1 = r.y1 + amount,
	}
	if res.x1 < res.x0 {
		mid := 0.5 * (r.x0 + r.x1)
		res.x0 = mid
		res.x1 = mid
	}
	if res.y1 < res.y0 {
		mid := 0.5 * (r.y0 + r.y1)
		res.y0 = mid
		res.y1 = mid
	}
	return res
}

rect_round :: proc(r: Rect) -> Rect {
	return Rect{
		x0 = math.round(r.x0),
		y0 = math.round(r.y0),
		x1 = math.round(r.x1),
		y1 = math.round(r.y1),
	}
}

rect_center :: proc(r: Rect) -> Vec2 {
	return Vec2{0.5 * (r.x0 + r.x1), 0.5 * (r.y0 + r.y1)}
}

rect_from_points :: proc(a, b: Vec2) -> Rect {
	return Rect{
		x0 = min(a.x, b.x),
		y0 = min(a.y, b.y),
		x1 = max(a.x, b.x),
		y1 = max(a.y, b.y),
	}
}

rect_overlaps :: proc(a, b: Rect) -> bool {
	return a.x0 <= b.x1 && a.x1 >= b.x0 && a.y0 <= b.y1 && a.y1 >= b.y0
}

rect_contains_rect :: proc(outer, inner: Rect) -> bool {
	return inner.x0 >= outer.x0 && inner.x1 <= outer.x1 && inner.y0 >= outer.y0 && inner.y1 <= outer.y1
}

dot32 :: proc(a, b: Vec3) -> f32 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

cross32 :: proc(a, b: Vec3) -> Vec3 {
	return Vec3{
		a.y * b.z - a.z * b.y,
		a.z * b.x - a.x * b.z,
		a.x * b.y - a.y * b.x,
	}
}

length32 :: proc(v: Vec3) -> f32 {
	return math.sqrt(dot32(v, v))
}

normalize32 :: proc(v: Vec3) -> Vec3 {
	l := length32(v)
	if l <= 1e-8 {
		return Vec3{0, 0, 1}
	}
	return v / l
}

dot64 :: proc(a, b: Vec3_f64) -> f64 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

cross64 :: proc(a, b: Vec3_f64) -> Vec3_f64 {
	return Vec3_f64{
		a.y * b.z - a.z * b.y,
		a.z * b.x - a.x * b.z,
		a.x * b.y - a.y * b.x,
	}
}

length64 :: proc(v: Vec3_f64) -> f64 {
	return math.sqrt(dot64(v, v))
}

normalize64 :: proc(v: Vec3_f64) -> (Vec3_f64, bool) {
	l := length64(v)
	if l <= 1e-12 {
		return Vec3_f64{0, 0, 0}, false
	}
	return v / l, true
}

// --- 3D Matrices (Right-handed view -> Direct3D NDC depth [0, 1]) ---

mat4_identity :: proc() -> Mat4 {
	return Mat4{
		1, 0, 0, 0,
		0, 1, 0, 0,
		0, 0, 1, 0,
		0, 0, 0, 1,
	}
}

mat4_look_at_rh :: proc(eye, target, up: Vec3) -> Mat4 {
	f := normalize32(target - eye)
	s := normalize32(cross32(f, up))
	u := cross32(s, f)

	m := mat4_identity()
	m[0, 0] = s.x
	m[0, 1] = s.y
	m[0, 2] = s.z
	m[0, 3] = -dot32(s, eye)

	m[1, 0] = u.x
	m[1, 1] = u.y
	m[1, 2] = u.z
	m[1, 3] = -dot32(u, eye)

	m[2, 0] = -f.x
	m[2, 1] = -f.y
	m[2, 2] = -f.z
	m[2, 3] = dot32(f, eye)

	m[3, 0] = 0
	m[3, 1] = 0
	m[3, 2] = 0
	m[3, 3] = 1
	return m
}

mat4_perspective_rh_zo :: proc(fov_y_rad, aspect, z_near, z_far: f32) -> Mat4 {
	f := 1.0 / math.tan(fov_y_rad * 0.5)
	m: Mat4
	m[0, 0] = f / max(aspect, 1e-4)
	m[1, 1] = f
	m[2, 2] = z_far / (z_near - z_far)
	m[2, 3] = (z_far * z_near) / (z_near - z_far)
	m[3, 2] = -1.0
	return m
}

mat4_ortho_rh_zo :: proc(left, right, bottom, top, z_near, z_far: f32) -> Mat4 {
	m: Mat4
	rl := max(right - left, 1e-4)
	tb := max(top - bottom, 1e-4)
	fn := max(z_far - z_near, 1e-4)
	m[0, 0] = 2.0 / rl
	m[1, 1] = 2.0 / tb
	m[2, 2] = -1.0 / fn
	m[0, 3] = -(right + left) / rl
	m[1, 3] = -(top + bottom) / tb
	m[2, 3] = -z_near / fn
	m[3, 3] = 1.0
	return m
}

Packed_Orbit_Camera :: struct {
	target:   Vec3,
	yaw:      f32,
	pitch:    f32,
	distance: f32,
	fov_y:    f32,
}
#assert(size_of(Packed_Orbit_Camera) == 28)

Orbit_Camera :: struct {
	target:      Vec3,
	yaw:         f32, // radians around +Z (CAD Z-up)
	pitch:       f32, // radians from XY plane
	distance:    f32, // drives orthographic view scale (half_h = distance * 0.42)
	fov_y:       f32,
	basis_right: Vec3,
	basis_up:    Vec3,
	basis_fwd:   Vec3,
	has_basis:   bool,
}

pack_orbit_camera :: proc(cam: Orbit_Camera) -> Packed_Orbit_Camera {
	return Packed_Orbit_Camera{
		target   = cam.target,
		yaw      = cam.yaw,
		pitch    = cam.pitch,
		distance = cam.distance,
		fov_y    = cam.fov_y,
	}
}

unpack_orbit_camera :: proc(p: Packed_Orbit_Camera) -> Orbit_Camera {
	return Orbit_Camera{
		target   = p.target,
		yaw      = p.yaw,
		pitch    = p.pitch,
		distance = p.distance,
		fov_y    = p.fov_y,
	}
}

vec3_rotate_axis_angle :: proc(v, axis: Vec3, angle: f32) -> Vec3 {
	if math.abs(angle) <= 1e-8 { return v }
	k := normalize32(axis)
	c := math.cos(angle)
	s := math.sin(angle)
	return v * c + cross32(k, v) * s + k * (dot32(k, v) * (1.0 - c))
}

camera_default :: proc() -> Orbit_Camera {
	return Orbit_Camera{
		target   = Vec3{50, 30, 5},
		yaw      = 0.65,
		pitch    = 0.55,
		distance = 220.0,
		fov_y    = 40.0 * math.PI / 180.0,
	}
}

camera_ortho_half_height :: proc(cam: Orbit_Camera) -> f32 {
	return max(f32(5.0), cam.distance * 0.42)
}

camera_basis :: proc(cam: Orbit_Camera) -> (right, up, forward: Vec3) {
	if cam.has_basis {
		return cam.basis_right, cam.basis_up, cam.basis_fwd
	}
	cp := math.cos(cam.pitch)
	sp := math.sin(cam.pitch)
	cy := math.cos(cam.yaw)
	sy := math.sin(cam.yaw)
	// Direction from target toward eye
	to_eye := Vec3{cp * cy, cp * sy, sp}
	forward = -to_eye
	// Free-orbit basis: handle pitch beyond ±90 deg gracefully by flipping world-up sign with cos(pitch)
	world_up := Vec3{0, 0, (cp >= 0) ? 1.0 : -1.0}
	r_raw := cross32(forward, world_up)
	if length32(r_raw) <= 1e-5 {
		r_raw = Vec3{-sy, cy, 0}
	}
	right = normalize32(r_raw)
	up = normalize32(cross32(right, forward))
	return right, up, forward
}

camera_free_orbit :: proc(cam: ^Orbit_Camera, dyaw, dpitch: f32, droll: f32 = 0) {
	right, up, fwd := camera_basis(cam^)
	if math.abs(dyaw) > 1e-8 {
		right = vec3_rotate_axis_angle(right, up, dyaw)
		fwd = vec3_rotate_axis_angle(fwd, up, dyaw)
	}
	if math.abs(dpitch) > 1e-8 {
		up = vec3_rotate_axis_angle(up, right, -dpitch)
		fwd = vec3_rotate_axis_angle(fwd, right, -dpitch)
	}
	if math.abs(droll) > 1e-8 {
		right = vec3_rotate_axis_angle(right, fwd, droll)
		up = vec3_rotate_axis_angle(up, fwd, droll)
	}
	fwd = normalize32(fwd)
	right = normalize32(cross32(fwd, up))
	up = normalize32(cross32(right, fwd))
	cam.basis_right = right
	cam.basis_up = up
	cam.basis_fwd = fwd
	cam.has_basis = true
	cam.yaw += dyaw
	cam.pitch += dpitch
}

camera_eye_pos :: proc(cam: Orbit_Camera) -> Vec3 {
	_, _, fwd := camera_basis(cam)
	// Place orthographic camera far enough back that geometry is never clipped by near plane
	standoff := max(f32(1500.0), cam.distance * 6.0)
	return cam.target - fwd * standoff
}

camera_view_proj :: proc(cam: Orbit_Camera, aspect: f32) -> (view_proj: Mat4, eye: Vec3, z_near: f32, z_far: f32) {
	right, up, fwd := camera_basis(cam)
	standoff := max(f32(1500.0), cam.distance * 6.0)
	eye = cam.target - fwd * standoff

	// Right-handed view matrix directly from free-orbit basis (no gimbal flip)
	view := mat4_identity()
	view[0, 0] = right.x
	view[0, 1] = right.y
	view[0, 2] = right.z
	view[0, 3] = -dot32(right, eye)

	view[1, 0] = up.x
	view[1, 1] = up.y
	view[1, 2] = up.z
	view[1, 3] = -dot32(up, eye)

	view[2, 0] = -fwd.x
	view[2, 1] = -fwd.y
	view[2, 2] = -fwd.z
	view[2, 3] = dot32(fwd, eye)

	half_h := camera_ortho_half_height(cam)
	half_w := half_h * max(aspect, 1e-4)
	z_near = 1.0
	z_far = standoff * 2.5
	proj := mat4_ortho_rh_zo(-half_w, half_w, -half_h, half_h, z_near, z_far)
	view_proj = proj * view
	return view_proj, eye, z_near, z_far
}

camera_project_point :: proc(vp: Mat4, rect: Rect, pt: Vec3) -> Vec2 {
	clip := vp * Vec4{pt.x, pt.y, pt.z, 1.0}
	w := (math.abs(clip.w) > 1e-6) ? clip.w : 1.0
	nx := clip.x / w
	ny := clip.y / w
	return Vec2{
		rect.x0 + (nx * 0.5 + 0.5) * rect_width(rect),
		rect.y0 + (0.5 - ny * 0.5) * rect_height(rect),
	}
}

camera_fit_bbox :: proc(cam: ^Orbit_Camera, bbox: BBox_f64) {
	center := Vec3{
		f32((bbox.min.x + bbox.max.x) * 0.5),
		f32((bbox.min.y + bbox.max.y) * 0.5),
		f32((bbox.min.z + bbox.max.z) * 0.5),
	}
	ext := Vec3{
		f32(bbox.max.x - bbox.min.x),
		f32(bbox.max.y - bbox.min.y),
		f32(bbox.max.z - bbox.min.z),
	}
	radius := max(f32(10.0), length32(ext) * 0.5)
	cam.target = center
	cam.distance = radius * 2.8
}
