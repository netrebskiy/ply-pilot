# Asset scratch

Instructions → Canvas · Shift+A

## Appearance

A floating sheet of 15 fixed left-hand shortcuts opens beside the pointer. Use the shared blurred popup background with a 1 px border and 2 px corners. Keep the rest of the canvas at normal brightness.

Show a white letter inside the standard status bar keycap at the lower right of each slot. Center the SVG preview, tool icon or a muted plus sign in the slot. Use the native hover fill to mark the current slot. Leave out grid lines, dots, tile outlines, titles, asset names and footer text.

Default assignments are editable. Empty positions stay put.

| Q | W | E | R | T |
|---|---|---|---|---|
| Warning | Rotate | Fragile | | |
| **A** | **S** | **D** | **F** | **G** |
| Motion arrow | Step arrow | Divider | Repeat box | Completed box |
| **Z** | **X** | **C** | **V** | **B** |
| | | | | |

The preferred slot size is six times the UI font size. Anchor the nearest corner 12 px from the pointer, flip when needed and shrink to fit the canvas. Never reverse the keyboard layout. The opening pointer has no active slot until it moves.

## Choosing and placing

1. Aim at the target. Tap **Shift+A** and then press **Q**. The grid closes and the warning preview follows the pointer. Alternatively click a symbol or use the arrow keys and Enter.
2. Click once per copy. Each completed placement selects the new artwork, records a single undo step and leaves the asset active. **Ctrl+Z** removes the last placement. **Esc** stops placement and discards only the unfinished preview.
3. To browse, hold **Shift+A** and slide onto a symbol. Releasing **A** after at least 250 ms picks the hovered asset. Release over empty space to dismiss. The release never stamps. Releasing sooner latches the grid open.
4. **Shift+A** during placement lets you switch assets. Dismissing the grid resumes the existing tool. Esc closes the topmost interaction first. Temporary focus loss leaves the chosen asset available.

Use physical shortcut positions. Ignore key repeat and the opening A press. A fresh A after releasing the chord selects its slot. Plain A outside scratch keeps Align. Text input, modal edits, Step 3D and Arrange retain their bindings.

Use existing artwork tools for placement. Click to place a symbol or step chevron. To add a pointer to a symbol, press the left mouse button at the target, drag until the symbol clears the target, and release at the desired symbol center. The preview keeps the arrowhead at the press point. A target hidden under the symbol produces just the symbol.

The symbol and pointer share one placement undo step. Move the symbol to keep the arrowhead on the target while the tail follows the symbol’s edge. Moving the symbol over the target temporarily hides the pointer. Copying or deleting the symbol includes its pointer. Deleting the pointer alone keeps the symbol.

Press **Esc** to leave persistent placement. Select a number or SVG symbol and toggle **Show arrow** in the Inspector. Turning it on for the first time adds an editable pointer aimed into the page. Hiding and restoring it keeps the tip, curve and style. Select the symbol or its pointer and choose **Arrow head** for Arrow, Bullet or Square. With the pointer selected, **Tab** edits its endpoints and curve. Width, color and fade are available in the Inspector. Cancel a drag with **Esc** or release outside the canvas to drop the preview without consuming a number.

Motion arrows take a drag or two points. Dividers use a polyline and finish with Enter or double-click. Boxes can fit the initial selection, or use two corners. After each commit clear construction points, guides and fit mode. Keep the typed repeat count for the next box. Ordinary artwork commands outside scratch retain their single-use behavior.

## Assignment

Right-drag an asset to move it to an empty slot or swap it with another asset. The grid previews the result as you drag. Release outside the grid to cancel. Right-click the destination and choose **Undo slot change** to reverse the move. For headless replay, `instr Move_Asset Q S` moves Q to S.

Click an empty position or right-click any position to open the searchable dropdown at the slot’s lower-right corner. It flips left or up near a window edge. The grid stays visible with the edited slot highlighted. Filtering keeps the search field in place. Enter or a click assigns the selected result and returns to the grid. Esc returns without changing the slot. Choose a built-in tool, a symbol already in the project, **Use selected SVG**, or **Import SVG…**. The selected SVG option retains its size, tint and rotation. Built-in tools start with their usual defaults. Use **Clear slot** to remove a binding or **Undo slot change** on the last edited slot to restore the previous assignment.

Choose **Text** to pin an editable circular badge. Each placement run starts at **1**. Placing a symbol advances the number by one. Undo and redo update the next number within that run. Press **Esc** to finish placing. Choosing Text again starts a new run at **1**.

Select a symbol or a detail view with a **Text** badge to change the label, font, height, bold, italic, alignment, fade, badge size, color and outline width. The circle grows around longer labels and keeps its center fixed. Set **Badge outline** to zero to hide the ring. The detail frame has its own border controls.

New text uses Arial Bold at 10 mm. **Text fade (%)** controls how much the bottom of the lettering lightens. The default is 70%. Set it to 0% for solid lettering. The outline stays solid.

The personal grid persists across projects. Each saved custom symbol owns a copy of its parsed curves. Placing it adds normal SVG artwork to the document, so a recipient does not need the source file or the personal library. Saving a slot and preparing previews run on the I/O worker. Headless assignments stay local to the current run. Slot edits do not change document history.

## Checks

Exercise short tap, held release, empty release, keyboard and pointer selection, repeat placement, cancellation, undo, assignment and an SVG settings round trip. Inspect the native canvas render at a small panel size. Verify that the original artwork placement tests and Arrange shortcuts still pass.

