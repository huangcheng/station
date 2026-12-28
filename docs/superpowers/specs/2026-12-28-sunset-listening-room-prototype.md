# Sunset Listening Room — HTML prototype design

**Status:** proposed, 2026-12-28.
**Scope:** a standalone, responsive HTML design prototype. No dashboard replacement, backend work, production deployment, or character model.

## Intent

Make Station's front page feel like entering a living music room rather than opening a table. The room is the star: a cinematic late-afternoon studio inspired by BSide's piano, skyline, warm light, records, and intimate scale, without copying its artwork or interface. Real station operations remain readable and reachable.

## Goals and non-goals

- Render an actual navigable Three.js scene, not a screenshot or layered imitation.
- Aim for cinematic architectural visualization with stylized original geometry, warm materials, and dramatic lighting; do not promise photorealism.
- Include a grand piano, turntable, speakers, vinyl shelves, acoustic treatment, a city beyond full-height windows, warm sunlight, shadows, and subtle atmospheric movement.
- Use original procedural geometry and an original interface. No external models or textures in the prototype.
- Start with a composed camera shot, then let the visitor inspect the room with restrained drag, zoom, and focus controls.
- Present mount selection, current track, listeners, playback state, and skip action in a restrained overlay that does not cover the scene's focal point.
- Keep the experience usable at desktop and mobile sizes, keyboard accessible, and respectful of reduced-motion preferences.
- Do not add a human presenter, gamify the console, autoplay audio, or invent station metrics.
- Do not connect the prototype to production or represent its preview data as live data.

## Approaches

1. **Sunset Listening Room — selected.** The environment embodies the station and live mounts become selectable broadcast channels. It delivers the requested atmosphere with original geometry and manageable scope.
2. **Character-led studio — rejected.** A convincing human requires dedicated modeling, rigging, and animation, and the user confirmed that no presenter is needed.
3. **Orbital broadcast deck — rejected.** More overtly futuristic but less faithful to the warm musical reference and more likely to obscure ordinary station operations.

## Prototype experience

The scene opens on the piano in the right half of the room, with the turntable and records to the left and a sunset skyline beyond the windows. Navigation remains a thin, quiet layer around the room rather than a conventional card grid.

- A Station wordmark and small live-room label establish the product without introducing a large page heading.
- A compact mount selector switches the room's active channel. Selection changes the visible metadata and softly reframes the camera; the scene itself remains continuous.
- The current track is the strongest typography, paired with artist, mount, elapsed time, listener count, and stream state.
- Play/pause is visual in this static design preview and does not start an audio stream. Skip demonstrates the interface with preview tracks only. Every changing value is explicitly marked as preview data.
- Camera drag and bounded zoom reveal depth; a reset control restores the opening composition.
- Optional atmosphere controls can pause motion and reduce rendering quality.
- An HTML fallback explains the scene when WebGL is unavailable. The interface remains usable if the renderer cannot start.

## Implementation boundaries

- One self-contained HTML file under `console/design/`, with embedded CSS and JavaScript, served locally for browser review.
- Use the Three.js ES module from a pinned public CDN URL; no package or lockfile changes for this prototype.
- No copied BSide images, screenshots, music, fonts, branding, or other assets.
- No changes to the React dashboard, Erlang applications, APIs, or existing user-modified files.
- Pause rendering when the page is hidden, clean up rendering resources, cap pixel density, and provide a reduced-motion composition.

## Verification

Open the prototype in the real browser and inspect the rendered scene at desktop and mobile widths. Verify mount selection, visual playback controls, preview skip, camera reset, keyboard operation, and reduced-motion behavior. Check the browser console for rendering or loading errors. Integration into the real dashboard is a separate design and implementation pass after this visual direction is reviewed.
