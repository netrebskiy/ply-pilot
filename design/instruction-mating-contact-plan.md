# Detect mating areas from the installed faces

Review and implementation plan · 22 December 2026

## Start with what the illustration needs

**Which regions of two installed parts face each other, and which of those connections does this step make?** Answer the first question once for the model. Answer the second from the saved steps. Both sides of a highlight, its color group and the explanation in preview should come from the same answer.

Following [the repo's review](near-the-zero-point.md) of Ryan Fleury's [Near the Zero Point](https://www.dgtlgrove.com/p/near-the-zero-point), start with the smallest operation that gives the author a useful result. Here that operation is **intersect two facing, trimmed surfaces and retain the matching regions on both parts**. Compose those regions to find where one part fits between or inside the walls of another. A joint name can describe the result afterward. The physical gap is a separate measurement.

**Author decision for G1** — Highlight only interlocking notches and slot walls. Keep the three long support strips on each rail and their footprints on G2 clear, even though they touch and the illustrated movement closes the gap.

## What failed in Atakebune

I ran the current headless highlight command with no part selection on a local copy with 1,185 bodies and 154 views. Both examples produced **zero patches**. This copy has SHA-256 `DBA9F451364822DFD8EC2BD8FACD0240A874C09E181B3444CF4154C2D3E512F9`. Reidentify occurrences on other revisions. All numbers below are diagnostic, local to this copy.

| Step | Installed geometry | Evidence in the illustration |
| --- | --- | --- |
| 26, view 166 | Each G1 rail (339, 341) meets G2 (340) and the two layers of each crosspiece (335–338). Each rail has three long bearing regions on G2 measuring about 91, 66 and 91 mm². | Both rails are 111.7 mm below their installed position. They seat in step 27. |
| 32, view 160 | G8 (239) fits through G9 (240) on four flat walls. Each of its two shoulders overlaps both the collar and the E12 deck (241), about 6.37 and 10.90 mm² respectively per shoulder. | G8 and G9 are raised by 118.5 and 56.2 mm respectively. Both seat in step 33. Their relative motion matters even though both arrive together. |
| 32, same assembly | G9 sits inside E12. Their coaxial radii are 5.583767 and 5.784000 mm over 3.175 mm of depth. The **radial clearance is 0.200233 mm**. | The collar guides into the hole. There is no flat collar-to-deck seat. The gap under the pin shoulders must stay unpainted. |

An independent probe intersected opposing planar face outlines with holes. The two rails gave 66 candidate face pairs, 50 at effectively zero gap, eight at 0.10 mm and eight at 0.15 mm. The probe sampled curves and only checked the example neighborhoods. These counts measure possible overlaps. Deciding which to paint still requires step evidence. The round fit was measured separately from the model's arc data.

### Why the existing code misses them

1. [The joint worker](../src/joints.odin#L508) starts from recognized tips and lap seats. [A lap seat](../src/joint_laps.odin#L14) starts with a single four-edge loop and [matching](../src/joint_laps.odin#L92) compares seat centers. A notch shared by two laminations can therefore disappear before step matching. The worker found other partners for G1 and G8, but none of the intended connections above.
2. [Step assignment](../src/instruction_mating.odin#L210) can only choose among the supplied joints. Resolving competition by one mouth or seat risks excluding two contacts that occupy different parts of one face. Increasing clearance alone leaves the missing candidates unresolved.
3. [Patch emission](../src/instruction_mating.odin#L303) and [drawing](../src/shaders.odin#L871) describe a rectangle with an optional rounded corner. A bounding rectangle on a shoulder would bridge the gap between the collar and deck. The contact region needs to survive through drawing and picking.

## Proposed implementation order

### 1. Produce paired contact regions on demand

Keep the existing Instructions job, cancellation, generation and clearance checks. Leave Arrange classification and manufacturing tolerances alone. Run the new calculation in a diagnostic comparison first. No detection on open, orbit, draw or export.

- Sweep installed solid occurrence bounds, allowing the search clearance once per pair. Visit each unordered pair once. Reject flat-only and surface bodies. Use face bounds and compatible surface directions to narrow the work before reading loops. Reuse geometry for linked copies while keeping occurrence transforms and keys distinct.
- Record two occurrence keys, two local face references, the finite region on each side, signed gap range, overlap area and a decision with its reason. Work in local `f64` millimeters. Separate the numerical tolerance for touching from the fit search limit, currently 0.25 mm. A nearby face alone earns no highlight.
- For planes, require opposing outward normals. Project the two trimmed faces into one frame, intersect the filled regions including holes and islands, then map each connected result back to both surfaces. Check signed separation throughout. Reject edge-only and point-only intersections, unresolved slivers and penetration. Evaluate [existing face projection](../src/projection.odin#L1407) and [polygon intersection](../src/clipper.odin#L147) for reuse. Bound curve approximation error and report uncertain cases.
- For cylinders, check coaxiality and facing inner and outer surfaces. Intersect trimmed angular and axial regions, explicitly handling the wraparound seam. Use radial clearance and actual engaged length. Map the same angular interval to each radius. Reject eccentric interference, tangency and disjoint axial spans.
- Keep separate face references across split walls and laminated parts. Merge duplicate coverage only. Resolve competition over the same physical area, allowing other parts to occupy disjoint regions of a shared face. Leave unsupported surfaces inspectable in the report.

### 2. Decide which contacts tell the assembly story

Index visibility and relative pose changes by occurrence in saved order once. Start at the later first appearance, require both endpoints shown and follow existing ghost rules. Check relative transforms around the actual contact, so shared motion cancels. A seat closes its normal gap. A sliding wall gains engaged area even if its normal gap stays constant. Check both signals. Preserve held exploded poses, later insertion after an overview and explicit two-part requests. A missing next frame alone cannot disqualify an otherwise unique fit.

Use the same regions to distinguish a fit from a support. Look for facing boundaries on opposite sides of the inserted material over a shared depth, or a surrounding bore. Their reactions constrain sideways travel. Include the end of a notch only where it terminates that same channel within its walls. Keep independent flat supports out even when they belong to the same pair of parts. Movement determines when a connection is made. It cannot turn every closing surface into a mate.

| Evidence | Automatic result |
| --- | --- |
| Opposing walls capture a part, or a bore encloses it over finite depth within clearance | Mark the engaged regions on both sides, including guided fits with radial clearance. |
| A flat support closes as the parts seat | Exclude standalone supports. For G1 mark only the interlocking notches and slot walls. Keep the long strips clear on both parts. |
| Surfaces slide alongside each other without capture or closure | Skip incidental contact. In particular, keep step 6 locks limited to their passages through the uprights. |
| Isolated flat contact with no motion evidence, inconsistent poses or unresolved competition | Explain in preview and leave unmarked pending author review. |

Assign each accepted connection once. Filter that assignment for the active step, selected steps and whole manual. Preserve occurrence selection semantics. Group connected accepted pairs per step using [the existing contrast choice](../src/instruction_mating.odin#L26). Distinct groups may use different colors. Preserve explicit colors and authored faces.

### Step 32 acceptance criteria for the pin and collar

**Highlight A and B only.** The [section and top view](mating-pin-areas.html) illustrate the expected result. Use one contrasting color for both fits because they share the collar.

- **A · Include** the four inner slot walls of G9 and the matching band of the G8 pin stem within the collar thickness.
- **B · Include** the outer cylindrical wall of G9 and the E12 bore over their shared 3.175 mm depth. Leave the 0.200233 mm radial gap clear.
- **C · Exclude** the inner shoulders of G8 and their footprints on top of G9.
- **D · Exclude** the outer shoulders of G8 and their footprints on E12.

### 3. Paint exactly what was accepted

Use the existing whole-face path when the contact covers a face. For partial coverage, derive the draw and pick geometry from the paired trims, including inner loops and curved boundaries. Transform each side with its own occurrence in the illustration. Keep the paired identity explicit even when drawing one side takes more fragments than the other. Whole-face highlighting changes extent only.

Keep legacy marks readable and authored. Save enough local geometry to draw and export without running detection. Build a deterministic replacement before committing, discard stale work and apply one undoable change. An unchanged rerun creates no history. After the comparison passes, remove the superseded Instructions recognition and conflict rules. Retain what Arrange still needs.

### 4. Verify before switching the default

1. Freeze expected regions independently of detector output. For steps 25–27 verify the interlocking notches and slot walls on both G1 rails and both layers of both crosspieces. Require zero highlight on all six long support strips and their G2 footprints. Require both sides of A and B in step 32 only, with no marks on C or D in steps 31–33. Exclude unrelated holes, hidden partners and repeat marks in the seated view.
2. Render cleared, current and proposed results with identical cameras. Include isolated reverse views, a section through the collar and a close-up of the annular gap. Check changed pixels against independently projected masks on both sides, allowing an antialiasing boundary. Check Step 3D, thumbnails, PNG and rendered PDF. Report missed and extra regions by occurrence and face.
3. Keep [previously reviewed cases](instruction-mating-verification.md) including rib notches plus tabs, lock passages only and the four openings on receiver 290 in the original fixture. Cover long rounded tips, arches, split walls, adjacent empty slots, holes, cylindrical seams, off-axis bores, interference, touching edges, shared motion and unrelated parallel sheets.
4. Exercise selected steps, reordered views, hidden partners, linked copies, manual edits, group colors, undo, redo, save and reopen. Compare against a scoped Arrange run. Run `build.bat` and measure optimized cold detection, warm rerun and one visibility edit separately. Record candidate pairs, face visits, clipping work, rebuilt patches and upload bytes. A visibility edit should reuse installed contacts.

Keep the project and render evidence local. Switch only after reviewing the extra and missed areas on both the new and previous cases.
