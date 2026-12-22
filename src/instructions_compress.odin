package main

import deflate "core:compress/deflate"
import "core:fmt"
import "core:sync"
import "core:thread"

// A slot belongs to the producer until start, then to its worker until done.
// Only the producer appends PDF objects and publishes their offsets.
Instr_PDF_Encoder :: struct {
	worker: ^thread.Thread,
	start,done: sync.Sema,
	stop,ok: bool,
	id,w,h: int,
	rgba: [dynamic]u8,
	arrow: Arrow_Mask,
	color,mask: [dynamic]u8,
}

Instr_PDF_Queue :: struct {
	slots: [3]Instr_PDF_Encoder,
	sent,written: int,
	buf: ^[dynamic]u8,
	offsets: []int,
}

instr_pdf_encode :: proc(e: ^Instr_PDF_Encoder) -> bool {
	if len(e.arrow.pixels) > 0 {
		// A single palette entry supplies the ink. Coverage lives in the mask.
		indices := make([]u8,len(e.arrow.pixels))
		defer delete(indices)
		return deflate.deflate_zlib(&e.color,indices) == nil && deflate.deflate_zlib(&e.mask,e.arrow.pixels) == nil
	}
	alpha := non_zero_make([]u8,e.w*e.h)
	defer delete(alpha)
	rgb := e.rgba[:]
	for &a,i in alpha {
		src,dst := 4*i,3*i
		a = rgb[src+3]
		// MSAA resolves to premultiplied RGBA. Only partially covered pixels
		// need division to recover the original color for the PDF soft mask.
		if a == 255 || a == 0 {
			rgb[dst],rgb[dst+1],rgb[dst+2] = rgb[src],rgb[src+1],rgb[src+2]
		} else {
			for k in 0..<3 {
				rgb[dst+k] = u8(min(255,(int(rgb[src+k])*255+int(a)/2)/int(a)))
			}
		}
	}
	return deflate.deflate_zlib(&e.mask,alpha) == nil && deflate.deflate_zlib(&e.color,rgb[:3*len(alpha)]) == nil
}

instr_pdf_worker :: proc(t: ^thread.Thread) {
	e := cast(^Instr_PDF_Encoder)t.data
	defer delete(e.color)
	defer delete(e.mask)
	for {
		sync.sema_wait(&e.start)
		if e.stop { return }
		e.ok = instr_pdf_encode(e)
		sync.sema_post(&e.done,1)
	}
}

instr_pdf_close :: proc(q: ^Instr_PDF_Queue) {
	// On a failure or cancellation the output is discarded, but submitted
	// work must finish before its input or the export snapshot can be freed.
	for q.written < q.sent { _ = instr_pdf_collect(q,discard=true) }
	for &e in q.slots {
		if e.worker == nil { continue }
		e.stop = true
		sync.sema_post(&e.start,1)
		thread.join(e.worker)
		thread.destroy(e.worker)
		delete(e.rgba)
	}
}

instr_pdf_collect :: proc(q: ^Instr_PDF_Queue,discard := false) -> bool {
	e := &q.slots[q.written%len(q.slots)]
	sync.sema_wait(&e.done)
	q.written += 1
	defer delete(e.arrow.pixels)
	if discard || !e.ok { return e.ok }
	color := "/DeviceRGB"
	if len(e.arrow.pixels) > 0 {
		c := e.arrow.color
		color = fmt.tprintf("[/Indexed /DeviceRGB 0 <%02X%02X%02X>]",u8(c),u8(c>>8),u8(c>>16))
	}
	for data,i in ([2][]u8{e.color[:],e.mask[:]}) {
		id := e.id+i
		space := i == 0 ? fmt.tprintf("%s /SMask %d 0 R",color,id+1) : "/DeviceGray"
		q.offsets[id] = len(q.buf^)
		header := fmt.tprintf("%d 0 obj\n<< /Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace %s /BitsPerComponent 8 /Filter /FlateDecode /Length %d >>\nstream\n",id,e.w,e.h,space,len(data))
		append(q.buf,..transmute([]u8)header)
		append(q.buf,..data)
		append(q.buf,..transmute([]u8)string("\nendstream\nendobj\n"))
	}
	return true
}

// A successful acquire transfers ownership of arrow pixels to the queue.
instr_pdf_acquire :: proc(q: ^Instr_PDF_Queue,id,w,h: int,arrow := Arrow_Mask{}) -> ^Instr_PDF_Encoder {
	if q.sent-q.written == len(q.slots) && !instr_pdf_collect(q) { return nil }
	e := &q.slots[q.sent%len(q.slots)]
	if e.worker == nil {
		e.worker = thread.create(instr_pdf_worker)
		if e.worker == nil { return nil }
		e.worker.data = e
		thread.start(e.worker)
	}
	e.id,e.w,e.h,e.arrow = id,w,h,arrow
	if len(arrow.pixels) == 0 {
		clear(&e.rgba)
		if non_zero_resize(&e.rgba,4*w*h) != nil { return nil }
	}
	return e
}

instr_pdf_submit :: proc(q: ^Instr_PDF_Queue) {
	sync.sema_post(&q.slots[q.sent%len(q.slots)].start,1)
	q.sent += 1
}

instr_pdf_drain :: proc(q: ^Instr_PDF_Queue) -> bool {
	for q.written < q.sent { if !instr_pdf_collect(q) { return false } }
	return true
}
