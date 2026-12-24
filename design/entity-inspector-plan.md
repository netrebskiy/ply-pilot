# Entity Inspector and bulk editing

## What the author sees

A single selection shows the entity's properties in normal Inspector order. A mixed selection shows their **union**. Each property appears once, in an expanded group labeled **n of k**. The denominator is the number of distinct selected entities in the active editing context. The numerator counts entities offering that property, regardless of whether their values agree. Each contributes at most once. Do not count backing segments, derived labels or the number of distinct values.

Sort by **occurrence descending**, then **standard Inspector order ascending**. A shared property always outranks a specialized one. A rare property stays visible even when it is the only field for one item. Keep all groups expanded and scrollable. Type, selection order, focus, value, mixed state, writability and the last edit never change the sort. Use the same order for keyboard traversal. Hide redundant 1 of 1 headings for single selection.

### Worked selection

Select a repeat box, a completed box and a circular detail with Text **2**. The following is a slice of the full Inspector, in display order.

| Coverage | Property | Display | Targets |
| --- | --- | --- | --- |
| 3 of 3 | Border width | Mixed | Both boxes and the detail |
| 3 of 3 | Border color | Mixed | Both boxes and the detail |
| 2 of 3 | Edge fade | 19 mm | Both boxes |
| 2 of 3 | Font | Arial | Repeat box and detail |
| 2 of 3 | Text height | 10 mm | Repeat box and detail |
| 2 of 3 | Bold | Off | Repeat box and detail |
| 2 of 3 | Italic | Indeterminate | Repeat box and detail |
| 1 of 3 | Detail shape | Circle | Detail |
| 1 of 3 | Shadow | Off | Detail |
| 1 of 3 | Detail symbol | Text | Detail |
| 1 of 3 | Badge position | Top left | Detail |
| 1 of 3 | Repeat label | ×4 | Repeat box |
| 1 of 3 | Badge text | 2 | Detail |

**Equal counts can describe different subsets.** Hover or focus any row to outline just its targets in the canvas and show a breakdown such as **1 repeat box · 1 detail**. Leave the actual selection, active camera and other panels alone. Use the row's own target list for preview and commit. A group is a heading, never a target list. Show the scope and target count in popovers too.

Changing the detail symbol to **Bang** keeps **Detail symbol** available, removes **Badge text**, and moves Font and Text height to **1 of 3**. Switching back restores **2**. Recompute once after commit. Never move the row under a scrub or lose the focused field when a group changes. If a field truly disappears, focus its controlling field.

### Scope and capabilities

- Use the last explicitly focused selection context. Opening the Inspector, a picker or the palette retains that context. Do not merge a background Step 3D selection with canvas marks. An empty active selection shows context defaults, without editing another panel's selection. The manual's page style and all-map scale have their own labeled **All pages** scope. Show them once outside selection counts where relevant.
- Count the entities the user actually selected. A curve path selected as a whole counts once. Individual controls in Edit count at that edit level. A repeat box with text is one entity. So is a detail with a badge. For a group, inspect the group unless its children were explicitly selected. Do not turn selection into a list of all drawn primitives.
- **Supported** means a property is meaningful in the current committed state, including read-only facts. Keep supported but temporarily locked fields visible. If any of a row's targets are locked, disable that row, show the reason and affected count, and keep other rows editable. Do not silently skip a locked target. A property absent on an entity never contributes to its count and cannot be written there. A badge in Bang mode has no editable text, just as a divider has no font.
- Merge properties only when meaning, units, scope and edit semantics match. Box and detail **Border width** both mean printed millimeters. Arrow width, sheet width, label height, camera roll, object rotation, motion fade and part fade have distinct keys. Use role-specific content fields for **Repeat label** and **Badge text** so entering ×8 cannot overwrite a detail number. Both use the same text widget and share the typography fields.
- Read-only values show a common value or Mixed. Numeric fields show Mixed until edited. A literal replaces all applicable values. An expression such as `$ + 0.1` adds 0.1 to each original value. Scrubbing uses the same per-target baseline. Mixed booleans show a dash, the first click sets all true, the next sets all false. Enum menus offer the intersection of legal choices. Show mixed colors as a split swatch, with an explicit choice to set a color. Only deliberate input changes values. Never serialize a placeholder or turn mixed into zero.
- Keep Inspector controls property-only. Creating, duplicating, fitting and deleting stay in the palette and shortcuts.

## Flat data model

Use a small compile-time catalog and typed adapters in the existing Odin package. Keep values in the authoritative entities. No per-entity property dictionary, per-frame string lookup or persistent mirror of document state is needed. The following is a proposed data layout, with names illustrative.

```odin
Entity_Ref :: struct {
    kind: Entity_Kind,
    owner: u64, // view, component or enclosing path when required
    id: u64,
}

Property_Def :: struct {
    key: Property_Key,
    order: u16,
    section: Section,
    label: string,
    widget: Widget,
    unit: Unit,
    step: f64,
    scope: Property_Scope,
}

Property_Value :: union {bool, f64, Color_Value, Enum_Value, Text_Value, Entity_Ref}
Property_Row :: struct {
    key: Property_Key,
    supported, writable: int,
    first: Property_Value,
    mixed: bool,
}
Inspector_Summary :: struct {
    context: Inspection_Context,
    selection_revision, value_revision: u64,
    rows: [Property_Key]Property_Row,
    visible: [dynamic]Property_Key,
}
Edit_Target :: struct {
    ref: Entity_Ref,
    before, after: Property_Value,
}
```

- Key the catalog by a dense enum. Give every key a unique standard order. Suggested ranges are identity and ownership, placement and dimensions, frame and paint, shape and marker, box settings, text, then specialized geometry and effects. Preserve existing relative order for established controls. The catalog defines a stable rank per field within these ranges. New fields declare an explicit rank. Never use widget creation order or localized names to sort. Section labels may repeat between counts. Pair controls such as X/Y only when their ranks are adjacent and their target sets match.
- Store numeric values in canonical units, with explicit color encoding, enum domain and reference type. Borrow immutable strings only for the lifetime of a valid summary. An edit owns its text or pins an immutable snapshot until completion. Compare string content across pools. Keep inherited and explicit colors distinct even if currently identical. Use each domain's normalized equality for mixed detection and no-op checks. Display rounding must never overwrite precision.
- Each kind declares a static ordered slice of candidate keys. A typed adapter resolves a reference, reads a key and returns absent, read-only, locked or writable plus a canonical value and constraints. A companion adapter validates and plans changes to its original domain. Reuse these operations for display, target resolution and headless commands. Avoid a giant universal entity record. Assert that each kind offers a key at most once and every exposed editable key has read, validate, preview, apply and undo coverage.
- Keep revisions for selection membership, document identity and model changes affecting values or capabilities. Invalidate summaries on undo, redo, load, studio or edit-level change, and commits affecting dependencies. Use existing selection and version revisions where available. Do not key validity to array length alone. Preview state belongs to the active edit and never changes support counts.

### Adapter coverage

| Domain | Stable reference | Example fields |
| --- | --- | --- |
| Arrange sheets, groups, parts, labels | Flat item ID, with component ownership resolved for shared data | Position, rotation, sheet size and ID, part properties, label content, typography, parent and anchor according to capabilities |
| Arrange artwork and Edit controls | Curve or node ID with owner and edit level. Resolve whole paths from their selected members | Transform, style and applicable point or segment values |
| Instructions pages and steps | Page object ID or view ID, independent of printed number | Format, layout lock, page number, step identity, placement, scale and applicable camera properties |
| Sheet maps | Stable page ID and sheet ID via the existing map key | Offset, scale, visibility, outlines and tab |
| Arrows, chevrons, dividers, SVGs, notes, checks and crosses | Instruction object ID | Pose, width or size, ink, fade, dash, symbol or text where supported |
| Boxes and detail views | Instruction object ID, with the owning view resolved for a detail | Frame, box variant, corner, edge fade, shadow, shape, symbol, text and typography |
| Callouts and leaders | Callout object ID plus the chosen target identity | Derived part ID, target count, offsets and paper option. Keep automatic content read-only |
| Step 3D parts, ropes and controls | View ID plus occurrence key or rope ID, with control identity in Edit | Per-step color, material, fade, X-ray intensity, diameter, trim and spline controls |
| Manual and project-wide values | Explicit document scope | Page style, all-map scale and project engraving settings with their true ownership |

Use existing IDs such as `instr_object_id`, `instr_map_id` and `rope_id`. If a control only has an ordinal, bind it to its owner and topology revision. A topology change cancels the pending edit. A slot may accelerate lookup after validation. Never use an array index, page number, selection order or pointer as long-lived identity.

### Build the Inspector

1. Read ordered references from the active selection and deduplicate by logical entity. Reuse `Arrange_Selection` and Instructions selection maps. Keep the selected count k constant for this summary. Reuse an existing ID lookup or resolve a batch in one pass. Avoid a document scan per selected ID.
2. For each selected entity, visit only the candidate keys of its kind. For each present key increment supported, count writable, capture the first value and mark mixed on any disagreement. Intersect legal ranges and enum choices, retaining a reason when the intersection is empty. Compute mixed independently for bold, italic and alignment. A missing value is different from false, zero, empty or inherited.
3. Emit each supported key once. Sort visible keys by `(-supported, order)` and introduce a heading when the count changes. Preserve every visible key, including read-only and one-off fields. Key the UI by context and property, independent of row index. Use the same order for one entity or 200,000.
4. Resolve only the hovered or edited property's exact subset from the selected references and the same support predicate. Retain at most one transient hover list and the active edit's targets. Clear them on revision changes. Never use a common count to reuse another field's subset.
5. For k entities, p visible properties and b candidate bindings visited, aggregation costs O(b + p log p) after selection resolution. Extra summary space is O(number of catalog keys), plus selected references if needed and O(n) for one active edit. Do not build a k by p table. No scanning or sorting on unchanged idle frames.

## One edit transaction

1. **Begin.** Freeze context, document generation, selection revision, property key, exact supported references and original values. Resolve concrete write owners and dependencies. Reject stale or locked targets up front. Keep focus and targets through the font catalog, text input, color picker and scrubber.
2. **Plan.** Parse a literal, expression, style mask or explicit enum/boolean assignment once. Evaluate relative changes against each original value. Normalize to its actual storage precision, then validate bounds, legal combinations and dependent geometry for all targets. For example, check each label's measured clearance. Report the first failing item, reason and total failures. Reject the whole edit if any target fails. Never clamp some targets silently.
3. **Resolve shared writes.** Count occurrences in the UI, deduplicate writes by actual owner and field. Two linked occurrences can share one effect but have separate poses. Apply a relative change to their shared value once. Surface the number of linked occurrences affected outside the selection. Reject conflicting proposals for one owner. Plan shared-node movement from the original geometry before writing any endpoint.
4. **Preview.** Draw the validated proposal through temporary overrides. Repeated mouse moves replace the proposal. They never accumulate on the last preview. Invalid input leaves the model untouched and provides an inline error. Esc, focus loss, an external selection change, a document switch or stale dependencies discard the pending edit. Do not preview by issuing commands and undoing them.
5. **Commit.** Revalidate identity, membership, ownership and original values before applying. A single typed property command carries explicit targets and an operation through the normal command dispatcher, including headless replay. Preflight storage and allocations. Commit all validated owner changes together, or none. Reuse the existing domain history mechanism, with one undo step for the complete change. Omit unchanged owners. An all-no-op command creates no history or dirty state. Refresh affected summaries and geometry once, then restore focus by key. Redo uses the captured result independently of the current selection.
6. **Failure case.** Select widths 0.2, 0.5 and 0.8 mm. Entering `$ - 0.3` fails on the first, leaving all three intact. Entering `$ + 0.1` previews 0.3, 0.6 and 0.9. Undo restores the three originals. Deleting a target or reloading before confirmation cannot redirect the operation to a replacement in its slot.

## Migration and verification

1. Start with Instructions details, arrows and the two box variants. Replace the one-mark branch in `instructions.odin` with the catalog summary. Split reading from UI in `inspector.odin`. Change `Inspector_Edit_State` in `main.odin` from a single item index to the bounded active edit. Give `color_picker.odin` and the font menu the same target ownership.
2. Extract the existing label widgets from `panels.odin` and the formatting masks from `commands.odin`. Share the projection path described in the [artwork plan](instruction-artwork-plan.md). Refactor the expression and preview logic in `interaction.odin` and `transforms.odin` to take explicit resolved subsets. The current numeric evaluator assumes the entire selection supports the field. Retain old command syntax as adapters to the same domain logic. Do not dispatch N toggle commands for one bulk assignment.
3. Migrate the remaining selection contexts in the table. Keep existing edit-mode behavior and headless compatibility. Remove superseded per-kind UI branches after parity tests. A new entity needs a reference resolver, candidate bindings and domain-specific operations, with no new Inspector selection branch.
4. Test every pair of kinds, single-kind and empty selections, rare properties, read-only rows, same count with different subsets, identical and mixed values, mask preservation, order independence and conditional fields. Permute the same references and verify identical rows. For every row compare displayed coverage with the exact changed owner set, including aliases and no-ops. Exercise selection changes, slot reuse, stale popovers, failed validation, cancel, single undo, redo and save/reopen. Compare UI and headless results, printed pixels and immutable exports during preview.
5. Run `build.bat` for native verification. Separately profile selection, hover, first edit, repeated scrubbing, commit and undo in optimized builds from one through 200,000 items. Report summary time, active edit bytes, frame times and unrelated geometry visited, copied, rebuilt and uploaded. A local border change should leave unrelated geometry and 3D images untouched. Check idle CPU and empty-app memory.
