# Native Connections graph verification

In Arrange, open **Connections graph** from the palette. **Scan assembly connections** requests detection without editing the cutting layers. A full completed scan at the default clearance is reused. Click a silhouette to select it. Shift or Ctrl toggles membership. Drag a part to move it, drag empty space or use the middle button to pan, and scroll to zoom. Escape cancels a drag or clears selection. F restores the original layout and camera.

The headless commands are `open_view connections_graph` and `scan_connections`. In the JSON dump, `structure.parts` contains rows of body ID, representative flat ID and degree. Connection rows contain inserting body, tip, receiving body, mouth, kind and direction flag. A false flag means the connection is symmetric. Unresolved bindings are counted separately. Excluded claims identify duplicate and competing fits.

## Assembly check

The local saved assembly produced 357 nodes, 479 connected pairs and 656 fits. Both marks were located for 628 fits, including all 36 open notches. The other 28 fits had at least one unlocated end, including five bores. Their detail paths remain neutral. Five more detector records lacked a resolved binding. The detector also reported ten ambiguous matches and one interference.

The captures archive includes the complete overview and selection plus a smaller neighborhood isolated by removing other layout groups in memory. That view reuses the completed scan. The model file was left unchanged. Graph silhouettes are scaled individually to fit their cells.

## Measurements

Optimized Odin test build, 1200 × 720 headless D3D11, 19 frames per gesture, PNG readback excluded. These are CPU frame submission times. The largest sample in each series is the nearest-rank p95.

| Gesture | Overview median / p95 ms | 7× median / p95 ms |
| --- | --- | --- |
| Selection | 0.164 / 1.215 | 0.131 / 0.686 |
| Node drag | 0.140 / 0.169 | 0.164 / 0.217 |
| Pan | 0.086 / 1.187 | 0.081 / 1.265 |

The first graph frame after detection took 77.15 ms and uploaded 11,390,720 bytes. The worker build currently blocks that frame. Selecting or dragging the busiest node updated its 32 incident pairs and rebuilt one node with 1,588 contour edges. It wrote and uploaded 219,776 bytes in the retained buffer, with zero unrelated contour visits, copies or uploads. The ordinary UI stream added 4,096 bytes when cleared and 15,232 bytes during drag. The measured pans and stationary frames uploaded zero graph bytes. Zoom, clipping changes that alter visible membership, and binding changes can force a full repack. Each frame still checks flat metadata and node visibility.

The empty debug startup benchmark reported 8,650,752 private bytes and 14,487,552 resident bytes at ready. No sustained display refresh, GPU completion, idle process CPU or 200,000-node graph measurement was made.

To repeat the assembly run, set PLY_GRAPH_PROJECT to the local assembly project path and run the focused test.

```powershell
odin test src -collection:ext=./ext -vet -strict-style -define:ODIN_TEST_NAMES=main.connections_panel -define:ODIN_TEST_THREADS=1 -o:speed
```
