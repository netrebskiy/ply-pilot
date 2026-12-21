load_project .build/out/instruction_art/art.plyp
studio instructions
instr_pdf before.pdf 150
instr Orbit 0.8 0.3
instr_pdf pending.pdf 150
render_png pending.png 1280 720
instr Commit_Camera
instr_pdf committed.pdf 150
undo
instr_pdf undone.pdf 150
select_part 0
render_png selected.png 1280 840
instr Edit_Rope
instr Rope_Controls 15
render_png rope.png 1280 840
instr Toggle_Rope 1
render_png hidden.png 1280 840
