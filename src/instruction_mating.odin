package main

// Patch radius is unused by drawing. Zero belongs to authored and legacy marks.
AUTO_MATING :: -1.0

mating_spans :: proc(j: ^Joint) -> []Joint_Contact {
	if len(j.spans) != 0 { return j.spans }
	return j.contacts[:j.count]
}

// Automatic mating uses one ink per connected set of occurrences in a step.
// Choose the swatch whose weakest contrast is best, so a shared receiver
// cannot change color halfway through a group of tabs.
MATING_INKS :: [8]u32{0x0052ff,0x00f6ff,0xffed00,0xff167b,0x6514ec,0x37ff38,0xff570a,0xe100ff}

mating_contrast :: proc(ink,base: u32) -> f32 {
	// Display-space brightness and opponent channels. Hue separation
	// still matters on a dark/light pair where brightness alone cannot win.
	r := f32(ink>>16&255)-f32(base>>16&255)
	g := f32(ink>>8&255)-f32(base>>8&255)
	b := f32(ink&255)-f32(base&255)
	y := 0.2126*r+0.7152*g+0.0722*b
	return 5*y*y+0.30*((r-g)*(r-g)+(b-g)*(b-g))+0.18*(r-b)*(r-b)
}

mating_colors :: proc(s: ^Instr_State,marks: []Instr_Detail) {
	if len(marks)==0 || s.highlight_color!=0 { return }
	Group :: struct {
		parent, size: int,
		score: [len(MATING_INKS)]f32,
		ink: u32,
	}
	root :: proc(groups: []Group,i: int) -> int {
		k := i
		for groups[k].parent!=k {
			groups[k].parent = groups[groups[k].parent].parent
			k = groups[k].parent
		}
		return k
	}
	indices := make(map[[2]u64]int,context.temp_allocator)
	groups := make([dynamic]Group,context.temp_allocator)
	// The command emits consecutive tab/slot pairs for each contact.
	left := 0
	for d,i in marks {
		key := [2]u64{u64(d.view),d.key}
		k,ok := indices[key]
		if !ok {
			k = len(groups)
			indices[key] = k
			append(&groups,Group{parent=k,size=1})
		}
		right := root(groups[:],k)
		if i%2==0 { left = right; continue }
		if left==right { continue }
		if groups[left].size<groups[right].size { left,right = right,left }
		groups[right].parent = left
		groups[left].size += groups[right].size
	}
	inks := MATING_INKS
	for key,k in indices {
		g := &groups[root(groups[:],k)]
		o,_ := instr_override(s,u32(key[0]),key[1])
		ply := o.material==.Plywood || o.material==.Auto && s.plates[s.body_index[key[1]]].origin.w>0
		base := o.color
		if base==0 { base = ply ? 0xeadbc8 : 0xb8bdc4 }
		for ink,j in inks {
			score := mating_contrast(ink,base)
			// Plywood cut walls retain their light and dark layers even
			// when the author colors the broad faces.
			if ply { score = min(score,mating_contrast(ink,0xdbaf76),mating_contrast(ink,0x945c36)) }
			if g.ink==0 || score<g.score[j] { g.score[j] = score }
		}
		best := 0
		for score,j in g.score { if score>g.score[best] { best = j } }
		g.ink = 0x1000000 | inks[best]
	}
	for &d in marks {
		k := indices[{u64(d.view),d.key}]
		d.color = groups[root(groups[:],k)].ink
	}
}

// Compare the same installed point in each occurrence's frame. Common
// subassembly movement cancels, including rotation around a shared pivot.
mating_offset :: proc(s: ^Instr_State,snap: ^Render_Snapshot,j: ^Joint,id: u32) -> (distance,lateral: f64) {
	points: [2]Vec3_f64
	for body,k in ([2]u32{j.tab,j.slot}) {
		o,_ := instr_override(s,id,s.keys[body])
		b := snap.body_fit[body].fit
		points[k] = instr_reference_point(o,(b.min+b.max)*0.5,j.center)
	}
	o,_ := instr_override(s,id,s.keys[j.slot])
	axis := instr_rotate(o,j.axis)
	d := points[0]-points[1]
	return length64(d),length64(cross64(d,axis))
}

// A part may already be visible in an overview before the author
// demonstrates its insertion. Index the first translated pose of each
// occurrence once, independently of the selected steps.
mating_first_moves :: proc(s: ^Instr_State,order: map[u32]int,clearance: f64) -> []int {
	moves := make([]int,len(s.keys),context.temp_allocator)
	// Owner lists are in reading order. A sparse child record shadows
	// the corresponding owner record, including a reset to the default.
	first := make(map[u32]int,context.temp_allocator)
	next := make([]int,len(s.views),context.temp_allocator)
	for i := len(s.views)-1; i >= 0; i -= 1 {
		owner := instr_owner(s,s.views[i].id)
		next[i],first[owner] = first[owner],i+1
	}
	for o in s.overrides {
		if o.visibility==BODY_FLAG_HIDDEN || dot64(o.move,o.move)<=clearance*clearance { continue }
		body,ok := s.body_index[o.key]
		if !ok { continue }
		t := first[o.view]
		if o.view in s.owners { t = order[o.view]+1 }
		else {
			for t != 0 {
				id := s.views[t-1].id
				if id == o.view { break }
				if _,shadow := s.override_index[{o.key,u64(id)}]; !shadow { break }
				t = next[t-1]
			}
		}
		if t != 0 && (moves[body]==0 || t<moves[body]) { moves[body] = t }
	}
	return moves
}

// Prefer a later, aligned withdrawal of the incoming part only if it
// starts seated, stays visible and returns to its mate. A held exploded
// pose belongs to the first frame of the demonstration.
mating_insertion :: proc(s: ^Instr_State,snap: ^Render_Snapshot,j: ^Joint,first,moved: int,clearance: f64) -> int {
	if moved<=first || moved+1>=len(s.views) || j.kind==.cross_lap { return first }
	tab,slot := s.keys[j.tab],s.keys[j.slot]
	initial,_ := mating_offset(s,snap,j,s.views[first].id)
	if initial>clearance { return first }
	for v in s.views[first+1:moved] {
		if !instr_shown(s,v.id,tab) || !instr_shown(s,v.id,slot) { return first }
	}
	for v,i in s.views[moved:] {
		a,_ := instr_override(s,v.id,tab)
		b,_ := instr_override(s,v.id,slot)
		if a.visibility==BODY_FLAG_HIDDEN || b.visibility==BODY_FLAG_HIDDEN { return first }
		d,l := mating_offset(s,snap,j,v.id)
		if i>0 && d<=clearance { return moved }
		if l>clearance || dot64(b.move-a.move,j.axis)<j.engagement ||
		   a.rotation!={} || b.rotation!={} || a.stretch!={} || b.stretch!={} { return first }
	}
	return first
}

// The bearing patch at the bottom of a notch is perpendicular to its walls.
mating_axis :: proc(j: ^Joint, c: Joint_Contact) -> Vec3_f64 {
	if j.kind==.guide { return c.along }
	if j.kind == .cross_lap && c.tab == j.tip { return cross64(j.axis,c.across) }
	return j.axis
}

mating_overlap :: proc(a,b: ^Joint) -> bool {
	for x in mating_spans(a) {
		for y in mating_spans(b) {
			if x.slot != y.slot { continue }
			d := y.origin-x.origin
			if a.kind==.bore && b.kind==.bore {
				// A full ring has just one interval, measured along the bore.
				start := dot64(d,a.axis)
				end := start+dot64(b.axis,a.axis)*y.depth
				if min(x.depth,max(start,end))-max(0,min(start,end))>JOINT_EPS { return true }
				continue
			}
			// Project the second rectangle onto both axes of the first.
			overlap := true
			for axis,k in ([2]Vec3_f64{x.across,mating_axis(a,x)}) {
				start := dot64(d,axis)
				w,h := dot64(y.across,axis)*y.width,dot64(mating_axis(b,y),axis)*y.depth
				lo,hi := start+min(0,w)+min(0,h),start+max(0,w)+max(0,h)
				if min(hi,k==0 ? x.width : x.depth)-max(lo,0) <= JOINT_EPS { overlap = false; break }
			}
			if overlap { return true }
		}
	}
	return false
}

instr_end_mating_preview :: proc(s: ^Instr_State) {
	delete(s.mating_preview)
	s.mating_preview = nil
}

instr_mating :: proc(app: ^App_State,action: Instr_Action) -> bool {
	s,snap := &app.instr,app_get_snapshot(app)
	subset := action == .Selected_Contacts
	if instr_draft(s) && !subset { return false }
	targets := make(map[u32]bool,context.temp_allocator)
	if subset {
		for v in s.views { if s.selected[u64(v.id)] { targets[v.id] = true } }
		if len(targets)==0 { app_set_status(app,"Select steps on the canvas first"); return false }
	} else {
		targets[s.views[s.active].id] = true
	}
	preview := action == .Preview_Contacts
	if preview && len(s.mating_preview)>0 {
		instr_end_mating_preview(s)
		app_set_status(app,"Mating preview closed")
		return true
	}
	if !preview { instr_end_mating_preview(s) }
	all := preview || action == .All_Contacts
	clearing := action == .Clear_Contacts
	r := &s.joints
	if !clearing && (!r.completed || r.scoped || r.generation != snap.generation || r.clearance != JOINT_DEFAULT_CLEARANCE) {
		if !joint_detect(app,JOINT_DEFAULT_CLEARANCE,true) { return false }
		if !app.headless {
			app.joint_job.resume,app.joint_job.resume_view = action,s.views[s.active].id
			return true
		}
	}
	a := context.temp_allocator
	authored := make(map[u32]bool,a)
	if all {
		for d in s.details {
			if d.kind==.Patch && d.radius!=AUTO_MATING { authored[d.view] = true }
		}
	}
	old := make([dynamic]int,a)
	for d,i in s.details {
		if d.kind != .Patch || !all && !targets[d.view] { continue }
		if authored[d.view] { continue }
		append(&old,i)
	}
	next := make([dynamic]Instr_Detail,a)
	counts := make([]int,len(s.views),a)
	skipped,ambiguous,interference,matched := 0,0,0,0
	selected := all || subset || clearing ? 0 : app_selected_part_count(app)
	if !clearing {
		instr_resolve_usage(app)
		order := make(map[u32]int,a)
		for v,i in s.views { order[v.id] = i }
		moves := mating_first_moves(s,order,r.clearance)
		steps := make([]int,len(r.items),a)
		explicit := selected == 2
		issue := make([]string,len(r.items),a)
		seat := make([]bool,len(r.items),a)
		eligible := make([]bool,len(r.items),a)
		for &j,i in r.items {
			tab,slot := s.usage.first[j.tab],s.usage.first[j.slot]
			t := max(order[tab],order[slot])
			steps[i] = t
			if j.status != .confirmed || tab==0 || slot==0 { continue }
			id := s.views[t].id
			if !instr_shown(s,id,s.keys[j.tab]) || !instr_shown(s,id,s.keys[j.slot]) { continue }
			if tab!=slot {
				incoming := order[tab]==t ? j.tab : j.slot
				t = mating_insertion(s,snap,&j,t,moves[incoming]-1,r.clearance)
				id,steps[i] = s.views[t].id,t
			}
			if j.kind==.guide || j.kind==.bore {
				_,lateral := mating_offset(s,snap,&j,id)
				if lateral>r.clearance { issue[i] = "off-axis insertion"; continue }
			}
			if t+1 < len(s.views) {
				following := s.views[t+1].id
				if instr_shown(s,following,s.keys[j.tab]) && instr_shown(s,following,s.keys[j.slot]) {
					d,l := mating_offset(s,snap,&j,id)
					end,_ := mating_offset(s,snap,&j,following)
					seat[i] = d > r.clearance && l <= r.clearance && end <= r.clearance
					if l > r.clearance && end > d+r.clearance { issue[i] = "diverging off axis" }
				}
			}
			eligible[i] = true
		}
		mating_claims(r,eligible,seat,issue)
		for &j,i in r.items {
			if explicit {
				if !app.selected_parts[j.tab] || !app.selected_parts[j.slot] { continue }
			} else if selected > 0 && !app.selected_parts[j.tab] && !app.selected_parts[j.slot] { continue }
			tab,slot := s.usage.first[j.tab],s.usage.first[j.slot]
			index := explicit ? s.active : steps[i]
			id := s.views[index].id
			if !all && !targets[id] { continue }
			reason := issue[i]
			if explicit && reason == "diverging off axis" { reason = "" }
			if j.status == .interference { reason = "interference"; interference += 1 }
			else if j.status == .ambiguous { reason = "ambiguous geometry"; ambiguous += 1 }
			else if tab == 0 || slot == 0 || !instr_shown(s,id,s.keys[j.tab]) || !instr_shown(s,id,s.keys[j.slot]) { reason = "hidden endpoint" }
			else if authored[id] { reason = "authored step" }
			else if reason == "competing wall" { ambiguous += 1 }
			if preview { log_msg(.Info,"Step %d · bodies %d / %d · opening %d · %s",index+1,j.tab,j.slot,j.mouth,reason=="" ? "matched" : reason) }
			if reason != "" { skipped += 1; continue }
			counts[index] += 1
			matched += 1
			if preview { continue }
			for ct in mating_spans(&j) {
				for side in 0 ..< 2 {
					body := side == 0 ? j.tab : j.slot
					face := side == 0 ? ct.tab : ct.slot
					d := Instr_Detail{view=id,key=s.keys[body],kind=.Patch,color=s.highlight_color,face=face-snap.model.bodies[body].face_start}
					if all || subset || selected == 0 && action == .Contacts { d.radius = AUTO_MATING }
					if action != .Features && j.kind==.bore {
						d.p[0],d.p[1] = ct.origin,j.axis*ct.depth
					} else if action != .Features {
						d.p[0],d.p[1],d.p[2] = ct.origin,ct.across*ct.width,mating_axis(&j,ct)*ct.depth
						if ct.corner!=0 { d.p[3] = {ct.corner/ct.width,abs(ct.corner)/ct.depth,0} }
					}
					append(&next,d)
				}
			}
		}
	}
	app_set_status(app,"%d joints · %d skipped (%d ambiguous, %d interfering) · %d authored steps preserved",matched,skipped,ambiguous,interference,len(authored))
	if preview {
		s.mating_preview = make([]int,len(s.views),app.allocator)
		for v,i in s.views {
			s.mating_preview[i] = authored[v.id] ? -1 : counts[i]
			log_msg(.Info,"Step %d · %d joints · authored %v",i+1,counts[i],authored[v.id])
		}
		return true
	}
	if !all && !subset && !clearing && matched == 0 {
		// An empty explicit request must not wipe an authored illustration.
		if selected>0 { return true }
		for k in old { if s.details[k].radius != AUTO_MATING { return true } }
	}
	mating_colors(s,next[:])
	if len(old)==len(next) {
		same := true
		for k,i in old { if s.details[k] != next[i] { same = false; break } }
		if same { return true }
	}
	if len(old)>0 {
		n,k := old[0],0
		for d,i in s.details[old[0]:] {
			if k<len(old) && i+old[0]==old[k] { k += 1; continue }
			s.details[n] = d
			n += 1
		}
		resize(&s.details,n)
	}
	append(&s.details,..next[:])
	s.changed = true
	return true
}

mating_claims :: proc(r: ^Joint_Results, eligible,seat: []bool, issue: []string) {
	a := context.temp_allocator
	// Bucket claims by physical opening. Distinct, disjoint tabs may share one.
	head := make(map[u32]int,a)
	link := make([]int,len(r.items),a)
	laps := make(map[u32]int,a)
	bases := make(map[[2]u32]bool,a)
	for &j,i in r.items {
		if j.status!=.confirmed || eligible!=nil && !eligible[i] { continue }
		if j.kind != .cross_lap {
			link[i],head[j.mouth] = head[j.mouth],i+1
			continue
		}
		// A lap claims both seats. Keep the strongest seating evidence
		// per seat when more than two occurrences compete for it.
		base := j.contacts[j.count-1]
		bases[{min(base.tab,base.slot),max(base.tab,base.slot)}] = true
		for face in ([2]u32{base.tab,base.slot}) {
			if k,ok := laps[face]; ok {
				if !seat[i] || seat[k] { issue[i] = "competing wall" }
				if !seat[k] || seat[i] { issue[k] = "competing wall" }
				if seat[k] { continue }
			}
			laps[face] = i
		}
	}
	for &j,i in r.items {
		// Both ends of a short notched arm can also look like tabs.
		if j.kind != .open_slot { continue }
		for ct in mating_spans(&j) {
			if bases[{min(ct.tab,ct.slot),max(ct.tab,ct.slot)}] { issue[i] = "duplicate"; break }
		}
	}
	for &j,i in r.items {
		if issue[i]=="duplicate" { continue }
		for k := link[i]-1; k>=0; k=link[k]-1 {
			other := &r.items[k]
			if issue[k]=="duplicate" || !mating_overlap(&j,other) { continue }
			if j.tab == other.tab && j.tip == other.tip { issue[i] = "duplicate"; continue }
			if !seat[i] || seat[k] { issue[i] = "competing wall" }
			if !seat[k] || seat[i] { issue[k] = "competing wall" }
		}
	}
}
