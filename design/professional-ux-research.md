# Professional desktop UX references for Ply Pilot

Research notes · 22 December 2026

**Start with Plasticity, Shapr3D, Superluminal, DaVinci Resolve’s Cut page and Sublime Text.** Together they cover how to start an edit, refine it, inspect the result and get back to work. Shapr3D and Resolve have the clearest design awards in this group. Plasticity is the closest match to a Blender user doing CAD.

## What the four favorites have in common

| Reference | Interaction to study | Question for Ply Pilot |
| --- | --- | --- |
| [Blender](https://docs.blender.org/manual/en/latest/scene_layout/object/editing/transform/control/precision.html) | Move, rotate or scale, then combine axis constraints, precision, snapping and [numeric input](https://docs.blender.org/manual/en/5.2/scene_layout/object/editing/transform/control/numeric_input.html). Clearing numeric input can return control to the mouse. | Can I change my mind about a constraint or value without restarting the move? |
| [RAD Debugger](https://github.com/EpicGames/raddebugger) | A [bitmap view with pixel inspection](https://github.com/EpicGames/raddebugger/pull/396) lets a programmer examine the image represented by data. | Can I see which contour or face caused a warning directly on the part? |
| [Blick](https://blickeditor.com/) | It opens on an editable timeline, keeps curves in that timeline and uses a strip of frame colors for orientation. | Can I start immediately and keep sight of the full assembly sequence while editing a detail? |
| [File Pilot](https://filepilot.tech/) | Search actions, use key sequences and peek inside a folder without navigating into it. | Can I inspect several search results and leave my original selection and camera intact? |

These are personal references. Product documentation establishes how the interactions work. Speed claims would require measurements on comparable hardware and projects.

## Five applications to try

### 1. Plasticity for Blender-style CAD

[Creative Bloq’s hands-on review](https://www.creativebloq.com/3d/3d-software/forget-what-you-know-about-cad-plasticity-has-made-3d-modelling-fun-again) praises its modeling workflows and describes a real cost. As the selection changes between face, edge and solid, tools appear and disappear. Even the reviewer struggled to find some commands.

**Try** changing selection while looking for the same tool. In Ply Pilot, keep familiar command names searchable. If the current selection makes a command impossible, a short reason like “Select two parts” can teach the next step.

### 2. Shapr3D for precise edits

The [2020 Apple Design Award](https://developer.apple.com/design/awards/2020/) recognized the iPad experience. Its [move controls](https://support.shapr3d.com/hc/en-us/articles/7383914603548-Move-and-copy-items-using-the-gizmo) connect a draggable arrow with an editable dimension. [Selecting faces on two bodies](https://support.shapr3d.com/hc/en-us/articles/7873882619548-Adaptive-user-interface) surfaces Align.

**Try** moving by eye, then entering an exact displacement. For Ply Pilot, keep the active axis, signed distance and unit visible beside the part during the existing transform. Preserve the left-hand shortcuts and one undo step.

### 3. Superluminal for visual diagnosis

The [profiler’s documented workflow](https://superluminal.eu/workflow/) goes from a multithreaded overview through a short time interval to the source behind a sample. This is a close interaction match to RAD Debugger. The source is the maker’s walkthrough.

**Try** tracing a single slow interval to code. The Ply Pilot equivalent is to pick a suspect cut, highlight its source edge and receiving face, then return to the same sheet view. Put visual feedback on the geometry and keep the Inspector for properties.

### 4. DaVinci Resolve for overview and detail

The [2020 Australian Good Design Award](https://good-design.org/projects/the-cut-page-davinci-resolve-16/) recognized Resolve 16’s Cut page. Its upper timeline shows the whole edit while the lower timeline shows local detail. The trim tool becomes available as the editor trims.

**Try** trimming a few frames while tracking the clip’s position in a long edit. Compare with Blick’s quieter color strip. For Instructions, test whether highlighting the active step in the existing page overview is enough to keep users oriented before adding another view.

### 5. Sublime Text for reversible navigation

[Goto Anything](https://docs.sublimetext.io/guide/usage/file-management/navigation.html) previews matching files as the query changes. The [original feature description](https://forum.sublimetext.com/t/sublime-text-x-20110123/1083) explains how Escape returns to the starting location. This is a documented interaction, with no measured speed claim.

**Try** inspecting three results and canceling. For Ply Pilot, preview each part under the search cursor, accept with Enter or restore the original camera, selection and focus with Escape. Keep browsing out of document undo.

## Other recognized designs worth borrowing from

| App | Evidence | Specific lesson |
| --- | --- | --- |
| EOSPRINT 2 | [Red Dot 2018, CAD/CAM interface](https://www.red-dot.org/project/eosprint-2-25961) | [Preview precedes export](https://www.eos.info/var/assets/04_consulting_service_software/software/pdf_software/brochure_eosprint_en_web.pdf#page=4). Let users verify holes, cuts and open strokes against the geometry the exporter will write. |
| Feather | [Apple Design Award 2025, Visuals and Graphics](https://developer.apple.com/design/awards/2025/) | Its [translucent drawing guide](https://support.feather.art/docs/3dguide/interface) makes the target surface visible. Identify which side will receive an engraving before committing. |
| Procreate | [Apple Design Awards 2013 and 2022](https://developer.apple.com/news/?id=e409h6ja), the latter for inclusivity | [QuickMenu](https://help.procreate.com/procreate/handbook/5.3/interface-gestures/quickmenu) supports visual selection and a learned flick in the same layout. Keep shortcut hints in stable positions as people learn the keys. |
| Figma | [UX Tools, UI design](https://www.uxtools.co/tools/design), 4.57/5 across 1,603 ratings | [Component edits propagate to instances](https://help.figma.com/hc/en-us/articles/360038665934-Edit-main-components). Before a change, show “Position · this copy” or “Geometry · 12 linked copies” using the real count. |
| ProtoPie | [UX Design Awards 2024, Product](https://ux-design-awards.com/winners/2024-2-protopie) and [4.55/5 across 137 advanced prototyping ratings](https://www.uxtools.co/tools/advanced-prototyping) | A small vocabulary of objects, triggers and responses supports complex behavior. Give repeated commands a predictable way to show targets and consequences. |
| Linear | Top five by adjusted value in a [2025 survey of 6,500+ tech professionals](https://www.lennysnewsletter.com/p/whats-in-your-stack-the-state-of?open=false). Half worked in product. | Its [command menu](https://linear.app/changelog/2019-10-07-contextual-command-menu) responds to the selection and view. Make the target explicit when a canvas selection differs from the open 3D step. |
| Slack | Highest perceived usability among 23 products in [MeasuringU’s 2025 business study](https://measuringu.com/business-software-ux-2025/). The study had 980 participants overall. Slack scored 81.5 on the 100-point System Usability Scale, with a group mean of 70.5. | [Jump and history shortcuts](https://slack.com/help/articles/201374536-Slack-keyboard-shortcuts) support quick detours. Make returning to a previous view as easy as finding a part. |

## What the evidence supports

**The interaction matters more than the icon.** In Autodesk’s [ViewCube experiment, pp. 6–7](https://www.research.autodesk.com/app/uploads/2023/03/viewcube-a-3d-orientation.pdf_recsg8BsEjf1BeIbZ.pdf#page=7), 18 experienced computer users matched target orientations. With 26 possible views, dragging with snapping was 2.1 times as fast as selecting from a list. Clicking the cube showed no statistically significant advantage over the list. Participants had mixed 3D experience. This supports testing direct manipulation for orientation, with no estimate of the gain for moving parts.

**Experts still need discovery.** In [CommunityCommands, pp. 6–7](https://www.research.autodesk.com/app/uploads/2023/03/communitycommands-command-recommendations-for.pdf_recZiyrKCEIuGQLZh.pdf#page=6), 16 of 17 AutoCAD professionals who completed the study underestimated how many commands they used. The study recruited 36, and scripts may have inflated command counts. Observe actual sessions before removing a rarely mentioned action.

**Ratings depend on the task.** The [2024 UX Tools survey](https://www.uxtools.co/survey/design-tools-awards/overview) covered 2,220 designers. For [advanced prototyping](https://www.uxtools.co/tools/advanced-prototyping), Figma had more reported use than ProtoPie but a lower rating, 4.08/5 across 428 ratings. These were self-selected groups. Awards, satisfaction and task time answer different questions, so the shortlist is ordered by fit for Ply Pilot.

## Three tests to run first

| Task | What to observe |
| --- | --- |
| Move one of twelve linked rails exactly 12.5 mm. Change axis mid-move, cancel, repeat and undo. | Can the user predict which copies move? Check the other eleven poses, exact final displacement, clean cancel and one-step undo. Count restarts. |
| Find a rail with a missing tab in its flat outline. Inspect both faces, then return to the sheet. | Can the user identify the source face and tell whether both tabs will export? Compare against the actual SVG or DXF. Record wrong-face choices and time to diagnosis. |
| Open step 4, select two parts, then select steps 1, 2 and 6 on the canvas. Copy object properties with visibility excluded. | Ask which steps will change before the user commits. Check the source, visibility and one-step undo using the [existing copy workflow](instruction-controls.md). |

Compare the current optimized build with one change at a time. Alternate the order across participants and include both occasional and daily users. Record first attempts separately from repeats. Keep correctness results separate from timing. Measure time to first usable frame, input to visible feedback, and the amount of unrelated geometry visited, copied, rebuilt or uploaded during a local edit. These are proposed tests. No app was benchmarked for this review.
