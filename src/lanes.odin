package main

import "base:intrinsics"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:sync"
import "core:thread"

MAX_LANES :: 16
JOB_RING_SIZE :: 16
JOB_RING_MASK :: JOB_RING_SIZE - 1
IO_RING_SIZE :: 16
IO_RING_MASK :: IO_RING_SIZE - 1

Job_Kind :: enum u32 {
	None             = 0,
	Load_BRP0_File   = 1,
	Ingest_BRP0_Buf  = 2,
	Tessellate_Model = 3,
	Export_SVG       = 4,
	Export_DXF       = 5,
	Custom           = 6,
	Save_Project     = 7,
	Load_Project     = 8,
	Restore_Version  = 9,
}

Job_Proc :: #type proc(user_data: rawptr)
Wake_UI_Proc :: #type proc(ctx: rawptr)

Job_Request :: struct {
	kind:           Job_Kind,
	proc_fn:        Job_Proc,
	user_data:      rawptr,
	cancel_epoch:   ^u64,
	expected_epoch: u64,
}

Lane_Ctx :: struct {
	idx:            int,
	count:          int,
	pool:           ^Worker_Pool,
	io:             ^IO_Worker,
	scratch:        [2]virtual.Arena,
	scratch1_init:  bool,
	cancel_epoch:   ^u64,
	expected_epoch: u64,
}

Compute_Pool :: Worker_Pool

Worker_Pool :: struct {
	lane_count:     int,
	lanes:          [MAX_LANES]Lane_Ctx,
	threads:        [MAX_LANES]^thread.Thread,
	barrier:        sync.Barrier,
	start_sema:     sync.Sema,
	done_sema:      sync.Sema,
	waiters:        i32,
	broadcast_u64:  u64,
	shutdown:       bool,

	// 16-slot lock-free SPSC ring buffer (main thread writes head, Lane 0 advances tail)
	jobs:           [JOB_RING_SIZE]Job_Request,
	head:           u64,
	tail:           u64,

	// Atomic UI-readable status (Acquire/Release or Relaxed as documented)
	active_job:     u32, // Job_Kind (written only by Lane 0)
	progress_done:  u64,
	progress_total: u64,
	dispatched_gen: u64,
	completed_gen:  u64,

	// Optional UI wakeup callback invoked from Lane 0
	wake_ui_proc:   Wake_UI_Proc,
	wake_ui_ctx:    rawptr,

	// Backing allocator used when creating thread objects
	allocator:      mem.Allocator,
}

IO_Worker :: struct {
	initialized:    bool,
	thread:         ^thread.Thread,
	lane:           Lane_Ctx,
	start_sema:     sync.Sema,
	done_sema:      sync.Sema,
	waiters:        i32,
	shutdown:       bool,

	jobs:           [IO_RING_SIZE]Job_Request,
	head:           u64,
	tail:           u64,

	active_job:     u32,
	progress_done:  u64,
	progress_total: u64,
	dispatched_gen: u64,
	completed_gen:  u64,

	wake_ui_proc:   Wake_UI_Proc,
	wake_ui_ctx:    rawptr,
	allocator:      mem.Allocator,
}

lane_ctx :: proc() -> ^Lane_Ctx {
	return cast(^Lane_Ctx)context.user_ptr
}

lane_idx :: proc() -> int {
	ctx := lane_ctx()
	if ctx == nil {
		return 0
	}
	return ctx.idx
}

lane_count :: proc() -> int {
	ctx := lane_ctx()
	if ctx == nil {
		return 1
	}
	return ctx.count
}

lane_range :: proc(total: int) -> (start: int, end: int) {
	if total <= 0 {
		return 0, 0
	}
	idx := lane_idx()
	cnt := lane_count()
	base := total / cnt
	rem := total % cnt
	if idx < rem {
		start = idx * (base + 1)
		end = start + base + 1
	} else {
		start = rem * (base + 1) + (idx - rem) * base
		end = start + base
	}
	return start, end
}

lane_sync :: proc() {
	ctx := lane_ctx()
	if ctx == nil || ctx.pool == nil || ctx.count <= 1 {
		return
	}
	sync.barrier_wait(&ctx.pool.barrier)
}

lane_sync_u64 :: proc(val: ^u64, src_lane: int) {
	ctx := lane_ctx()
	if ctx == nil || ctx.pool == nil || ctx.count <= 1 {
		return
	}
	if ctx.idx == src_lane {
		intrinsics.atomic_store_explicit(&ctx.pool.broadcast_u64, val^, .Release)
	}
	sync.barrier_wait(&ctx.pool.barrier)
	if ctx.idx != src_lane {
		val^ = intrinsics.atomic_load_explicit(&ctx.pool.broadcast_u64, .Acquire)
	}
	sync.barrier_wait(&ctx.pool.barrier)
}

// Secondary scratch arena per lane (conflict-free with context.temp_allocator / scratch[0], lazily initialized).
lane_scratch :: proc() -> mem.Allocator {
	ctx := lane_ctx()
	if ctx == nil || (ctx.pool == nil && ctx.io == nil) {
		return context.temp_allocator
	}
	if !ctx.scratch1_init {
		ctx.scratch[1].minimum_block_size = ctx.io != nil ? 4 * mem.Megabyte : 16 * mem.Megabyte
		if arena_init(&ctx.scratch[1], 64 * mem.Kilobyte) != .None {
			return context.temp_allocator
		}
		ctx.scratch1_init = true
	}
	return arena_allocator(&ctx.scratch[1])
}

lane_scratch_reset :: proc() {
	ctx := lane_ctx()
	if ctx == nil || !ctx.scratch1_init {
		return
	}
	arena_reset(&ctx.scratch[1])
}

cancel_epoch_bump :: proc(epoch: ^u64) -> u64 {
	return intrinsics.atomic_add_explicit(epoch, 1, .Release) + 1
}

lane_is_cancelled :: proc() -> bool {
	ctx := lane_ctx()
	if ctx == nil || ctx.cancel_epoch == nil {
		return false
	}
	return intrinsics.atomic_load_explicit(ctx.cancel_epoch, .Relaxed) != ctx.expected_epoch
}

// Batched progress update (callers should batch every 64+ items to avoid atomic contention).
lane_progress_add :: proc(delta: u64) {
	ctx := lane_ctx()
	if ctx == nil || delta == 0 {
		return
	}
	if ctx.pool != nil {
		intrinsics.atomic_add_explicit(&ctx.pool.progress_done, delta, .Relaxed)
		if ctx.idx == 0 && ctx.pool.wake_ui_proc != nil {
			ctx.pool.wake_ui_proc(ctx.pool.wake_ui_ctx)
		}
		return
	}
	if ctx.io != nil {
		intrinsics.atomic_add_explicit(&ctx.io.progress_done, delta, .Relaxed)
		if ctx.io.wake_ui_proc != nil {
			ctx.io.wake_ui_proc(ctx.io.wake_ui_ctx)
		}
	}
}

lane_progress_set_total :: proc(total: u64) {
	ctx := lane_ctx()
	if ctx == nil {
		return
	}
	if ctx.pool != nil {
		if ctx.idx == 0 {
			intrinsics.atomic_store_explicit(&ctx.pool.progress_total, total, .Relaxed)
		}
		return
	}
	if ctx.io != nil {
		intrinsics.atomic_store_explicit(&ctx.io.progress_total, total, .Relaxed)
	}
}

worker_thread_entry :: proc(t: ^thread.Thread) {
	ctx := cast(^Lane_Ctx)t.data
	pool := ctx.pool

	context.user_ptr = ctx
	context.temp_allocator = arena_allocator(&ctx.scratch[0])
	context.allocator = pool.allocator
	context.assertion_failure_proc = diag_assertion_failure_proc

	for {
		sync.sema_wait(&pool.start_sema)
		if intrinsics.atomic_load_explicit(&pool.shutdown, .Acquire) {
			break
		}

		// Acquire head before reading the slot published by main thread.
		_ = intrinsics.atomic_load_explicit(&pool.head, .Acquire)
		slot := intrinsics.atomic_load_explicit(&pool.tail, .Acquire) & JOB_RING_MASK
		job := pool.jobs[slot]

		ctx.cancel_epoch = job.cancel_epoch
		ctx.expected_epoch = job.expected_epoch
		if ctx.idx == 0 {
			intrinsics.atomic_store_explicit(&pool.progress_done, 0, .Relaxed)
			intrinsics.atomic_store_explicit(&pool.progress_total, 0, .Relaxed)
			intrinsics.atomic_store_explicit(&pool.active_job, u32(job.kind), .Release)
		}

		// Uniform SPMD cancellation check so all lanes agree on entering proc_fn.
		skip: u64 = 0
		if job.cancel_epoch != nil {
			if ctx.idx == 0 && intrinsics.atomic_load_explicit(job.cancel_epoch, .Acquire) != job.expected_epoch {
				skip = 1
			}
			lane_sync_u64(&skip, 0)
		}

		if skip == 0 && job.proc_fn != nil {
			job.proc_fn(job.user_data)
		}

		ctx.cancel_epoch = nil
		ctx.expected_epoch = 0

		// Reset scratch arenas after job completion
		arena_reset(&ctx.scratch[0])
		if ctx.scratch1_init { arena_reset(&ctx.scratch[1]) }

		// All lanes must complete before Lane 0 advances tail and signals completion
		lane_sync()

		if ctx.idx == 0 {
			next_tail := pool.tail + 1
			intrinsics.atomic_store_explicit(&pool.tail, next_tail, .Release)
			intrinsics.atomic_store_explicit(&pool.active_job, u32(Job_Kind.None), .Release)
			intrinsics.atomic_store_explicit(&pool.completed_gen, next_tail, .Seq_Cst)
			if intrinsics.atomic_load_explicit(&pool.waiters, .Seq_Cst) > 0 {
				sync.sema_post(&pool.done_sema, 1)
			}
			if pool.wake_ui_proc != nil {
				pool.wake_ui_proc(pool.wake_ui_ctx)
			}
		}

		// Ensure next ring cycle cannot race with previous barrier or tail update
		lane_sync()
	}
}

worker_pool_init :: proc(
	pool: ^Worker_Pool,
	requested_lanes: int = 0,
	wake_proc: Wake_UI_Proc = nil,
	wake_ctx: rawptr = nil,
	allocator := context.allocator,
) -> bool {
	count := requested_lanes
	if count <= 0 {
		cores := os.get_processor_core_count()
		count = clamp(cores, 1, MAX_LANES)
	}
	if count > MAX_LANES {
		count = MAX_LANES
	}

	pool^ = Worker_Pool{
		lane_count   = count,
		wake_ui_proc = wake_proc,
		wake_ui_ctx  = wake_ctx,
		allocator    = allocator,
	}
	sync.barrier_init(&pool.barrier, count)

	for i in 0 ..< count {
		pool.lanes[i].idx = i
		pool.lanes[i].count = count
		pool.lanes[i].pool = pool
		// Reset retains only the first block. Bound idle commit per lane
		// while keeping large overflow blocks for geometry jobs.
		// scratch[1] is initialized lazily on first lane_scratch() call.
		pool.lanes[i].scratch[0].minimum_block_size = 16 * mem.Megabyte
		if arena_init(&pool.lanes[i].scratch[0], mem.Megabyte) != .None {
			log_msg(.Error, "Failed to initialize scratch[0] arena for worker lane %d", i)
			worker_pool_destroy(pool)
			return false
		}
	}

	for i in 0 ..< count {
		t := thread.create(worker_thread_entry)
		if t == nil {
			log_msg(.Error, "Failed to create worker thread %d", i)
			worker_pool_destroy(pool)
			return false
		}
		t.data = &pool.lanes[i]
		pool.threads[i] = t
		thread.start(t)
	}

	return true
}

worker_pool_destroy :: proc(pool: ^Worker_Pool) {
	if pool.lane_count <= 0 {
		return
	}
	worker_pool_wait_idle(pool)

	intrinsics.atomic_store_explicit(&pool.shutdown, true, .Release)
	sync.sema_post(&pool.start_sema, pool.lane_count)

	for i in 0 ..< pool.lane_count {
		if pool.threads[i] != nil {
			thread.join(pool.threads[i])
			thread.destroy(pool.threads[i])
			pool.threads[i] = nil
		}
	}
	for i in 0 ..< pool.lane_count {
		arena_destroy(&pool.lanes[i].scratch[0])
		if pool.lanes[i].scratch1_init {
			arena_destroy(&pool.lanes[i].scratch[1])
			pool.lanes[i].scratch1_init = false
		}
	}
	pool.lane_count = 0
}

worker_pool_queue_depth :: proc(pool: ^Worker_Pool) -> int {
	done := intrinsics.atomic_load_explicit(&pool.completed_gen, .Acquire)
	disp := intrinsics.atomic_load_explicit(&pool.dispatched_gen, .Acquire)
	if disp <= done {
		return 0
	}
	return int(disp - done)
}

worker_pool_active_job :: proc(pool: ^Worker_Pool) -> Job_Kind {
	done := intrinsics.atomic_load_explicit(&pool.completed_gen, .Acquire)
	disp := intrinsics.atomic_load_explicit(&pool.dispatched_gen, .Acquire)
	if done >= disp {
		return .None
	}
	k := Job_Kind(intrinsics.atomic_load_explicit(&pool.active_job, .Acquire))
	if k != .None {
		return k
	}
	k = pool.jobs[done & JOB_RING_MASK].kind
	return k != .None ? k : .Custom
}

worker_pool_dispatch :: proc(pool: ^Worker_Pool, req: Job_Request) -> bool {
	if pool.lane_count <= 0 || req.proc_fn == nil {
		return false
	}
	tail := intrinsics.atomic_load_explicit(&pool.tail, .Acquire)
	if pool.head - tail >= JOB_RING_SIZE {
		return false
	}
	r := req
	if r.kind == .None {
		r.kind = .Custom
	}
	pool.jobs[pool.head & JOB_RING_MASK] = r
	next_head := pool.head + 1
	intrinsics.atomic_store_explicit(&pool.head, next_head, .Release)
	intrinsics.atomic_store_explicit(&pool.dispatched_gen, next_head, .Release)
	sync.sema_post(&pool.start_sema, pool.lane_count)
	return true
}

worker_pool_wait_idle :: proc(pool: ^Worker_Pool) {
	target := intrinsics.atomic_load_explicit(&pool.dispatched_gen, .Acquire)
	if intrinsics.atomic_load_explicit(&pool.completed_gen, .Acquire) >= target {
		return
	}
	intrinsics.atomic_add_explicit(&pool.waiters, 1, .Seq_Cst)
	defer intrinsics.atomic_sub_explicit(&pool.waiters, 1, .Release)
	for intrinsics.atomic_load_explicit(&pool.completed_gen, .Seq_Cst) < target {
		sync.sema_wait(&pool.done_sema)
	}
}

worker_pool_dispatch_and_wait :: proc(pool: ^Worker_Pool, req: Job_Request) -> bool {
	if !worker_pool_dispatch(pool, req) {
		return false
	}
	worker_pool_wait_idle(pool)
	return true
}

// Runs an SPMD job inline on the calling thread as a single lane (lane_idx=0, lane_count=1).
lane_run_inline :: proc(proc_fn: Job_Proc, user_data: rawptr) {
	prev_user_ptr := context.user_ptr
	inline_ctx := Lane_Ctx{
		idx   = 0,
		count = 1,
		pool  = nil,
	}
	context.user_ptr = &inline_ctx
	defer context.user_ptr = prev_user_ptr
	proc_fn(user_data)
}

// --- Dedicated Serial IO_Worker (disk saves, exports, background teardown) ---

io_worker_thread_entry :: proc(t: ^thread.Thread) {
	io := cast(^IO_Worker)t.data
	ctx := &io.lane

	context.user_ptr = ctx
	context.temp_allocator = arena_allocator(&ctx.scratch[0])
	context.allocator = io.allocator
	context.assertion_failure_proc = diag_assertion_failure_proc

	for {
		sync.sema_wait(&io.start_sema)
		if intrinsics.atomic_load_explicit(&io.shutdown, .Acquire) {
			break
		}

		_ = intrinsics.atomic_load_explicit(&io.head, .Acquire)
		slot := io.tail & IO_RING_MASK
		job := io.jobs[slot]

		ctx.cancel_epoch = job.cancel_epoch
		ctx.expected_epoch = job.expected_epoch
		intrinsics.atomic_store_explicit(&io.progress_done, 0, .Relaxed)
		intrinsics.atomic_store_explicit(&io.progress_total, 0, .Relaxed)
		intrinsics.atomic_store_explicit(&io.active_job, u32(job.kind), .Release)

		cancelled := job.cancel_epoch != nil && intrinsics.atomic_load_explicit(job.cancel_epoch, .Acquire) != job.expected_epoch
		if !cancelled && job.proc_fn != nil {
			job.proc_fn(job.user_data)
		}

		ctx.cancel_epoch = nil
		ctx.expected_epoch = 0
		arena_reset(&ctx.scratch[0])
		if ctx.scratch1_init { arena_reset(&ctx.scratch[1]) }

		next_tail := io.tail + 1
		intrinsics.atomic_store_explicit(&io.tail, next_tail, .Release)
		intrinsics.atomic_store_explicit(&io.active_job, u32(Job_Kind.None), .Release)
		intrinsics.atomic_store_explicit(&io.completed_gen, next_tail, .Seq_Cst)
		if intrinsics.atomic_load_explicit(&io.waiters, .Seq_Cst) > 0 {
			sync.sema_post(&io.done_sema, 1)
		}
		if io.wake_ui_proc != nil {
			io.wake_ui_proc(io.wake_ui_ctx)
		}
	}
}

io_worker_init :: proc(
	io: ^IO_Worker,
	wake_proc: Wake_UI_Proc = nil,
	wake_ctx: rawptr = nil,
	allocator := context.allocator,
) -> bool {
	io^ = IO_Worker{
		initialized  = true,
		wake_ui_proc = wake_proc,
		wake_ui_ctx  = wake_ctx,
		allocator    = allocator,
	}
	io.lane = Lane_Ctx{
		idx   = 0,
		count = 1,
		io    = io,
	}
	return true
}

io_worker_ensure_started :: proc(io: ^IO_Worker) -> bool {
	if !io.initialized { return false }
	if io.thread != nil { return true }
	io.lane.io = io
	io.lane.scratch[0].minimum_block_size = 4 * mem.Megabyte
	if arena_init(&io.lane.scratch[0], 64 * mem.Kilobyte) != .None {
		return false
	}
	t := thread.create(io_worker_thread_entry)
	if t == nil {
		arena_destroy(&io.lane.scratch[0])
		return false
	}
	t.data = io
	io.thread = t
	thread.start(t)
	return true
}

io_worker_destroy :: proc(io: ^IO_Worker) {
	if io.thread == nil {
		io.initialized = false
		return
	}
	io_worker_wait_idle(io)
	intrinsics.atomic_store_explicit(&io.shutdown, true, .Release)
	sync.sema_post(&io.start_sema, 1)
	thread.join(io.thread)
	thread.destroy(io.thread)
	io.thread = nil
	arena_destroy(&io.lane.scratch[0])
	if io.lane.scratch1_init {
		arena_destroy(&io.lane.scratch[1])
		io.lane.scratch1_init = false
	}
	io.initialized = false
}

io_worker_active_job :: proc(io: ^IO_Worker) -> Job_Kind {
	done := intrinsics.atomic_load_explicit(&io.completed_gen, .Acquire)
	disp := intrinsics.atomic_load_explicit(&io.dispatched_gen, .Acquire)
	if done >= disp {
		return .None
	}
	k := Job_Kind(intrinsics.atomic_load_explicit(&io.active_job, .Acquire))
	if k != .None {
		return k
	}
	k = io.jobs[done & IO_RING_MASK].kind
	return k != .None ? k : .Custom
}

io_worker_is_busy :: proc(io: ^IO_Worker) -> bool {
	return io_worker_active_job(io) != .None
}

io_worker_dispatch :: proc(io: ^IO_Worker, req: Job_Request) -> bool {
	if req.proc_fn == nil || !io_worker_ensure_started(io) {
		return false
	}
	tail := intrinsics.atomic_load_explicit(&io.tail, .Acquire)
	if io.head - tail >= IO_RING_SIZE {
		return false
	}
	r := req
	if r.kind == .None {
		r.kind = .Custom
	}
	io.jobs[io.head & IO_RING_MASK] = r
	next_head := io.head + 1
	intrinsics.atomic_store_explicit(&io.head, next_head, .Release)
	intrinsics.atomic_store_explicit(&io.dispatched_gen, next_head, .Release)
	sync.sema_post(&io.start_sema, 1)
	return true
}

io_worker_wait_idle :: proc(io: ^IO_Worker) {
	if io.thread == nil {
		return
	}
	target := intrinsics.atomic_load_explicit(&io.dispatched_gen, .Acquire)
	if intrinsics.atomic_load_explicit(&io.completed_gen, .Acquire) >= target {
		return
	}
	intrinsics.atomic_add_explicit(&io.waiters, 1, .Seq_Cst)
	defer intrinsics.atomic_sub_explicit(&io.waiters, 1, .Release)
	for intrinsics.atomic_load_explicit(&io.completed_gen, .Seq_Cst) < target {
		sync.sema_wait(&io.done_sema)
	}
}

// --- Content-Addressed Artifact_Cache (open-addressed, LRU + byte budget) ---

AC_DEFAULT_SLOTS :: 256
AC_DEFAULT_BUDGET :: 32 * mem.Megabyte

AC_Kind :: enum u32 {
	None           = 0,
	Offset_Curves  = 1,
	Offset_Network = 2,
	Profile_Curves = 3,
	Label_Glyphs   = 4,
	Warp_Samples   = 5,
	Custom         = 6,
}

AC_Key :: struct {
	kind:    AC_Kind,
	_pad:    u32,
	hash_lo: u64,
	hash_hi: u64,
}

AC_Hasher :: struct {
	kind: AC_Kind,
	lo:   u64,
	hi:   u64,
}

AC_Slot_State :: enum u8 {
	Empty     = 0,
	Occupied  = 1,
	Tombstone = 2,
}

AC_Slot :: struct {
	key:       AC_Key,
	data:      []u8,
	last_used: u64,
	state:     AC_Slot_State,
}

Artifact_Cache :: struct {
	slots:       []AC_Slot,
	count:       int,
	tombstones:  int,
	used_bytes:  int,
	max_bytes:   int,
	max_entries: int,
	clock:       u64,
	hits:        u64,
	misses:      u64,
	evictions:   u64,
	allocator:   mem.Allocator,
}

ac_hash_begin :: proc(kind: AC_Kind) -> AC_Hasher {
	k := u64(kind)
	return AC_Hasher{
		kind = kind,
		lo   = FNV64_OFFSET_BASIS ~ (k * 0x9e3779b185ebca87),
		hi   = 0x6a09e667f3bcc908 ~ (k * 0xc2b2ae3d27d4eb4f),
	}
}

ac_hash_bytes :: proc(h: ^AC_Hasher, data: []u8) {
	h.lo = hash_bytes_simd(data, h.lo)
	h.hi = hash_bytes_simd(data, h.hi ~ (u64(len(data)) * 0x165667b19e3779f9))
}

ac_hash_val :: proc(h: ^AC_Hasher, v: $T) {
	tmp := v
	bytes := ([^]u8)(&tmp)[:size_of(T)]
	ac_hash_bytes(h, bytes)
}

ac_hash_slice :: proc(h: ^AC_Hasher, items: []$T) {
	ac_hash_val(h, u64(len(items)))
	if len(items) > 0 {
		bytes := ([^]u8)(raw_data(items))[:len(items) * size_of(T)]
		ac_hash_bytes(h, bytes)
	}
}

ac_hash_finish :: proc(h: AC_Hasher) -> AC_Key {
	return AC_Key{
		kind    = h.kind,
		hash_lo = h.lo,
		hash_hi = h.hi,
	}
}

ac_next_pow2 :: proc(n: int) -> int {
	p := 16
	for p < n {
		p <<= 1
	}
	return p
}

ac_init :: proc(c: ^Artifact_Cache, max_entries := AC_DEFAULT_SLOTS, max_bytes := AC_DEFAULT_BUDGET, allocator := context.allocator) {
	cap_slots := ac_next_pow2(max(max_entries * 2, 32))
	c^ = Artifact_Cache{
		slots       = make([]AC_Slot, cap_slots, allocator),
		max_bytes   = max(max_bytes, 4096),
		max_entries = max(max_entries, 8),
		allocator   = allocator,
	}
}

ac_clear :: proc(c: ^Artifact_Cache) {
	for &s in c.slots {
		if s.state == .Occupied && s.data != nil {
			delete(s.data, c.allocator)
		}
		s = {}
	}
	c.count = 0
	c.tombstones = 0
	c.used_bytes = 0
}

ac_destroy :: proc(c: ^Artifact_Cache) {
	if c.slots != nil {
		ac_clear(c)
		delete(c.slots, c.allocator)
	}
	c^ = {}
}

ac_find_slot :: proc(c: ^Artifact_Cache, key: AC_Key) -> (idx: int, found: bool) {
	if len(c.slots) == 0 {
		return -1, false
	}
	mask := u64(len(c.slots) - 1)
	pos := int((key.hash_lo ~ (key.hash_hi * 0x9e3779b185ebca87)) & mask)
	first_tomb := -1
	for _ in 0 ..< len(c.slots) {
		s := &c.slots[pos]
		switch s.state {
		case .Empty:
			return first_tomb >= 0 ? first_tomb : pos, false
		case .Tombstone:
			if first_tomb < 0 {
				first_tomb = pos
			}
		case .Occupied:
			if s.key == key {
				return pos, true
			}
		}
		pos = int(u64(pos + 1) & mask)
	}
	return first_tomb, false
}

ac_rehash :: proc(c: ^Artifact_Cache) {
	if len(c.slots) == 0 {
		return
	}
	old := c.slots
	c.slots = make([]AC_Slot, len(old), c.allocator)
	c.count = 0
	c.tombstones = 0
	for &s in old {
		if s.state != .Occupied {
			continue
		}
		idx, _ := ac_find_slot(c, s.key)
		c.slots[idx] = s
		c.count += 1
	}
	delete(old, c.allocator)
}

ac_evict_lru :: proc(c: ^Artifact_Cache) -> bool {
	oldest := -1
	oldest_tick := max(u64)
	for &s, i in c.slots {
		if s.state == .Occupied && s.last_used < oldest_tick {
			oldest_tick = s.last_used
			oldest = i
		}
	}
	if oldest < 0 {
		return false
	}
	s := &c.slots[oldest]
	c.used_bytes -= len(s.data)
	if s.data != nil {
		delete(s.data, c.allocator)
	}
	s^ = AC_Slot{state = .Tombstone}
	c.count -= 1
	c.tombstones += 1
	c.evictions += 1
	return true
}

ac_get :: proc(c: ^Artifact_Cache, key: AC_Key) -> (data: []u8, ok: bool) {
	if len(c.slots) == 0 {
		c.misses += 1
		return nil, false
	}
	idx, found := ac_find_slot(c, key)
	if !found {
		c.misses += 1
		return nil, false
	}
	c.clock += 1
	c.slots[idx].last_used = c.clock
	c.hits += 1
	return c.slots[idx].data, true
}

ac_put :: proc(c: ^Artifact_Cache, key: AC_Key, data: []u8, fallback_allocator := context.allocator) -> []u8 {
	if len(c.slots) == 0 {
		alloc := c.allocator.procedure != nil ? c.allocator : fallback_allocator
		ac_init(c, AC_DEFAULT_SLOTS, AC_DEFAULT_BUDGET, alloc)
	}
	if len(data) > c.max_bytes {
		return nil
	}
	if idx, found := ac_find_slot(c, key); found {
		s := &c.slots[idx]
		c.used_bytes -= len(s.data)
		if s.data != nil {
			delete(s.data, c.allocator)
		}
		buf := make([]u8, len(data), c.allocator)
		copy(buf, data)
		c.clock += 1
		s.data = buf
		s.last_used = c.clock
		c.used_bytes += len(buf)
		return buf
	}
	for c.count >= c.max_entries || (c.used_bytes + len(data) > c.max_bytes && c.count > 0) {
		if !ac_evict_lru(c) {
			break
		}
	}
	if (c.count + c.tombstones) * 4 >= len(c.slots) * 3 {
		ac_rehash(c)
	}
	idx, _ := ac_find_slot(c, key)
	if idx < 0 {
		return nil
	}
	if c.slots[idx].state == .Tombstone {
		c.tombstones -= 1
	}
	buf := make([]u8, len(data), c.allocator)
	copy(buf, data)
	c.clock += 1
	c.slots[idx] = AC_Slot{
		key       = key,
		data      = buf,
		last_used = c.clock,
		state     = .Occupied,
	}
	c.count += 1
	c.used_bytes += len(buf)
	return buf
}

ac_get_slice :: proc(c: ^Artifact_Cache, key: AC_Key, $T: typeid) -> (items: []T, ok: bool) {
	raw, found := ac_get(c, key)
	if !found {
		return nil, false
	}
	if len(raw) == 0 {
		return nil, true
	}
	n := len(raw) / size_of(T)
	return ([^]T)(raw_data(raw))[:n], true
}

ac_put_slice :: proc(c: ^Artifact_Cache, key: AC_Key, items: []$T, fallback_allocator := context.allocator) -> []T {
	raw: []u8
	if len(items) > 0 {
		raw = ([^]u8)(raw_data(items))[:len(items) * size_of(T)]
	}
	stored := ac_put(c, key, raw, fallback_allocator)
	if len(stored) == 0 {
		return nil
	}
	return ([^]T)(raw_data(stored))[:len(stored) / size_of(T)]
}
