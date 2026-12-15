# Ply-Pilot deterministic headless verification script
# Exercises: HTTP POST ingestion, BRP0 serialization, 2.5D thickness offset,
# exact 2D SVG/DXF export, and offscreen D3D11 PNG rendering.

# 1. Send serialized BRP0 design over HTTP POST to local ingest server
post_sample plate_with_hole

# 2. Save received BRP0 and verify zero-copy reload roundtrip
save_brp0 plate.brp0
load_brp0 build/out/plate.brp0

# 3. Select top planar face (Face #0), apply +4.0mm 2.5D thickness offset (18mm -> 22mm)
select_face 0
offset_face 0 4.0

# 4. Export exact 2D SVG (Y-down sweep-flag inversion + cardinal viewBox) and DXF R12 (CCW arcs)
export_svg 0 face_0.svg
export_dxf 0 face_0.dxf

# 5. Position camera and render offscreen D3D11 PNG
camera 40 32 400
vector_view 0 0 -5
render_png preview.png 800 600 tests/golden/preview.png
font_delta 3
render_png preview_large.png 1920 1080 tests/golden/preview_large.png
font_delta -3

# Check profiler command dispatch, partial batch flush and docked view rendering.
profile_start
open_view profiler
render_png profiler.png 1400 900
profile_stop
