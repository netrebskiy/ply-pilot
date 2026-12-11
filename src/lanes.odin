package main

import "base:intrinsics"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:sync"
import "core:thread"

MAX_LANES :: 16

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
	kind:      Job_Kind,
	proc_fn:   Job_Proc,
	user_data: rawptr,
}

Lane_Ctx :: struct {
	idx:     int,
	count:   int,
	pool:    ^Worker_Pool,
	scratch: virtual.Arena,
}

Worker_Pool :: struct {
	lane_count:     int,
	lanes:          [MAX_LANES]Lane_Ctx,
	threads:        [MAX_LANES]^thread.Thread,
	barrier:        sync.Barrier,
	start_sema:     sync.Sema,
	done_sema:      sync.Sema,
	broadcast_u64:  u64,
	shutdown:       bool,

	// Current flat job request (written by main thread before posting start_sema)
	job:            Job_Request,

	// Atomic UI-readable status (Acquire/Release or Relaxed as documented)
	active_job:     u32, // Job_Kind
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

lane_sync_ptr :: proc(ptr: ^rawptr, src_lane: int) {
	v := u64(uintptr(ptr^))
	lane_sync_u64(&v, src_lane)
	ptr^ = rawptr(uintptr(v))
}

// Batched progress update (callers should batch every 64+ items to avoid atomic contention).
lane_progress_add :: proc(delta: u64) {
	ctx := lane_ctx()
	if ctx == nil || ctx.pool == nil || delta == 0 {
		return
	}
	intrinsics.atomic_add_explicit(&ctx.pool.progress_done, delta, .Relaxed)
	if ctx.idx == 0 && ctx.pool.wake_ui_proc != nil {
		ctx.pool.wake_ui_proc(ctx.pool.wake_ui_ctx)
	}
}

lane_progress_set_total :: proc(total: u64) {
	ctx := lane_ctx()
	if ctx == nil || ctx.pool == nil {
		return
	}
	if ctx.idx == 0 {
		intrinsics.atomic_store_explicit(&ctx.pool.progress_total, total, .Relaxed)
	}
}

worker_thread_entry :: proc(t: ^thread.Thread) {
	ctx := cast(^Lane_Ctx)t.data
	pool := ctx.pool

	context.user_ptr = ctx
	context.temp_allocator = arena_allocator(&ctx.scratch)
	context.allocator = pool.allocator

	for {
		sync.sema_wait(&pool.start_sema)
		if intrinsics.atomic_load_explicit(&pool.shutdown, .Acquire) {
			break
		}

		job := pool.job
		if job.proc_fn != nil {
			job.proc_fn(job.user_data)
		}

		// Reset this lane's scratch arena after job completion
		arena_reset(&ctx.scratch)

		// All lanes must complete before Lane 0 signals completion
		lane_sync()

		if ctx.idx == 0 {
			intrinsics.atomic_store_explicit(&pool.active_job, u32(Job_Kind.None), .Release)
			intrinsics.atomic_add_explicit(&pool.completed_gen, 1, .Release)
			sync.sema_post(&pool.done_sema, 1)
			if pool.wake_ui_proc != nil {
				pool.wake_ui_proc(pool.wake_ui_ctx)
			}
		}

		// Ensure next dispatch cannot race with previous barrier cycle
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
		count = clamp(cores, 1, 8)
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
		err := arena_init(&pool.lanes[i].scratch, 16 * mem.Megabyte)
		if err != .None {
			log_msg(.Error, "Failed to initialize scratch arena for worker lane %d", i)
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
		arena_destroy(&pool.lanes[i].scratch)
	}
	pool.lane_count = 0
}

worker_pool_active_job :: proc(pool: ^Worker_Pool) -> Job_Kind {
	return Job_Kind(intrinsics.atomic_load_explicit(&pool.active_job, .Acquire))
}

worker_pool_progress :: proc(pool: ^Worker_Pool) -> (done: u64, total: u64) {
	done = intrinsics.atomic_load_explicit(&pool.progress_done, .Relaxed)
	total = intrinsics.atomic_load_explicit(&pool.progress_total, .Relaxed)
	return done, total
}

worker_pool_dispatch :: proc(pool: ^Worker_Pool, req: Job_Request) -> bool {
	if pool.lane_count <= 0 || req.proc_fn == nil {
		return false
	}
	if worker_pool_active_job(pool) != .None {
		return false
	}
	pool.job = req
	pool.dispatched_gen += 1
	intrinsics.atomic_store_explicit(&pool.progress_done, 0, .Relaxed)
	intrinsics.atomic_store_explicit(&pool.progress_total, 0, .Relaxed)
	intrinsics.atomic_store_explicit(&pool.active_job, u32(req.kind), .Release)
	sync.sema_post(&pool.start_sema, pool.lane_count)
	return true
}

worker_pool_wait_idle :: proc(pool: ^Worker_Pool) {
	for intrinsics.atomic_load_explicit(&pool.completed_gen, .Acquire) < pool.dispatched_gen {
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
