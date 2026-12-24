# Development restart on Windows

Run `build.bat dev` from the repository root to compile and launch PlyPilot. Use the same command after a code change. Each successful development build has a unique name in `build`. It requests a restart from the development window in the same build directory. Use one development window per checkout. A compiler error leaves that window running.

The first time you switch from a regular build, save your work and close that window normally. A regular executable has no restart receiver. Opening a development build alongside it would create a second independent session and could prevent Fusion from connecting.

| Command | Behavior |
| --- | --- |
| `build.bat dev` | Build and start or update the development session |
| `build.bat dev-build` | Compile a development executable without launching it |
| `build.bat` | Run the normal build and verification |
| `build.bat release` | Run optimized build and verification |

The development command launches after compilation. Its exit code covers compilation and launch. Check the application for the outcome of the asynchronous handoff. There is no filesystem watcher. Regular builds have no reload listener.

## What happens during a restart

Finish the current drag, text edit or background operation. Exit persistent placement with Esc. The old window pauses input at a frame boundary. The I/O worker writes and verifies a private project snapshot without creating a manual version, overwriting the original file, updating the recent project or marking the document clean.

The replacement opens the project in a hidden window. It restores the original path, dirty state, saved versions, studio, panel layouts, cameras, canvas navigation, active step and selection. After successful validation and frame submission it requests ownership of the session. The old process exits and the replacement reopens the Fusion port. Retry any Fusion request that arrived during the pause.

Undo and redo start from a fresh baseline. Transient tools and open popups are not restored. The two processes briefly need enough memory for both workspaces. Larger documents take longer to transfer.

## Recovery

If writing or loading fails, or the candidate exits before acceptance, the original window resumes. The candidate waits up to five minutes for a snapshot. The old window waits up to 90 seconds for the replacement after writing it.

The old process logs the recovery number. The corresponding `build/dev-sessions/<number>.plyp` and `.plyp.session` files contain the project and private session state. With no dev session running, launch a compatible previous executable using the recovery number. The following command shows the format.

```powershell
.\build\PlyPilot-dev-1798131224154757200.exe --recover 1798131229249667000
```

Replace both example numbers with your own. The executable and recovery numbers are different. Recovery restores the original save destination. If you have subsequently edited that file, use Save As to avoid overwriting it. You can also open the recovery project as a separate .plyp file without its session metadata.

The build folder is ignored by Git. The executable, debug symbols and recovery files remain there until removed. Recovery files can contain unsaved work. Keep the last working build and snapshot pair until you have verified your saved project.
