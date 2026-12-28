# Sunset Listening Room Prototype Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver the approved cinematic Three.js dashboard concept as a standalone responsive HTML prototype and open it in a real browser.

**Architecture:** One HTML document owns the semantic interface, visual styling, procedural room construction, rendering lifecycle, and preview-state transitions. Three.js renders original geometry behind accessible HTML controls; no application code or API is touched.

**Tech Stack:** HTML, CSS, vanilla JavaScript, Three.js 0.180.0 ES modules, ego-browser.

**Spec:** `docs/superpowers/specs/2026-12-28-sunset-listening-room-prototype.md`

## Global Constraints

- Deliver a standalone prototype under `console/design/`; do not change the React dashboard, backend, Erlang applications, or APIs.
- Use original procedural geometry and an original interface; no copied BSide assets and no human character.
- Use a pinned Three.js CDN URL, without modifying frontend packages or lockfiles.
- Label preview data and preview actions clearly; do not autoplay audio or claim live station state.
- Provide responsive and keyboard-accessible controls, reduced-motion support, and a useful WebGL failure state.
- Verify visually and interactively in a real browser. Do not add synthetic test files.
- Leave existing unrelated working-tree changes untouched.

## Review Focus

- WebGL or CDN failure: the visitor must receive an explicit fallback and retain usable HTML controls; Task 1 checks disabled WebGL.
- Narrow viewport: metadata and controls must not overlap or overflow; Task 1 checks desktop and mobile screenshots and DOM bounds.
- Continuous rendering: hidden tabs and paused motion must not waste GPU work; Task 2 checks visibility, pause, resize, and camera reset.
- Preview versus live state: every transition must remain visibly marked as a preview and no stream request may occur; Task 3 checks mount, playback, skip, and network activity.
- Procedural scene depth: repeated geometry must not become an unbounded draw-call or resource leak; Task 2 inspects renderer statistics and repeated reset/focus behavior.

---

### Task 1: Standalone cinematic room and interface

**Files:**
- Create: `console/design/sunset-listening-room.html`

**Interfaces:**
- Produces: a directly servable HTML document with `#scene`, `#room-status`, `#mount-tabs`, `#track-title`, `#track-artist`, `#listener-count`, `#elapsed`, `#play-toggle`, `#skip-preview`, `#reset-camera`, and `#motion-toggle`.
- Produces: `createRoomScene(container: HTMLElement): { setMount(index: number): void; setPlaying(playing: boolean): void; setPaused(paused: boolean): void; resetCamera(): void; getStats(): object; dispose(): void }` in the page module.

- [ ] **Step 1: Build the approved interface and scene**
  Implement one full-viewport composition with a sunset skyline, grand piano, turntable, speakers, vinyl shelving, acoustic wall treatment, wood floor, practical lights, window framing, soft shadows, and subtle dust. Use a restrained charcoal/brass/ivory interface around the scene; no dashboard cards or copied artwork. Include visible `DESIGN PREVIEW · NOT LIVE` labeling and accessible HTML controls.
- [ ] **Step 2: Implement scene lifecycle and composition**
  Use a pinned Three.js import map, ACES tone mapping, capped pixel density, soft shadows, procedural textures, and shared geometry/materials where practical. Provide a composed opening camera, bounded pointer drag and zoom, focus transitions, camera reset, reduced-motion detection, hidden-tab suspension, resize handling, and `dispose()` cleanup. Show a readable HTML error in `#room-status` if module loading or WebGL initialization fails; keep the rest of the interface operable.
- [ ] **Step 3: Serve and inspect the first composition**
  Run: `python3 -m http.server 4173 --bind 127.0.0.1 --directory console/design`.
  Expected: the prototype loads at `http://127.0.0.1:4173/sunset-listening-room.html` with a successful Three.js module response.
  In ego-browser, capture desktop and 390px mobile screenshots, inspect the actual render, console errors, canvas dimensions, and horizontal overflow. Refine the composition until the room is unmistakably three-dimensional, the piano is the focal point, and essential controls fit both sizes. Disable WebGL through CDP in this same preview task and verify the fallback and HTML controls.

### Task 2: Interactive preview and final browser review

**Files:**
- Modify: `console/design/sunset-listening-room.html`
- Modify: `.superpowers/sdd/sunset-listening-room-prototype/progress.md`

**Interfaces:**
- Consumes: the scene API and stable element IDs from Task 1.
- Produces: local-only mount selection, visual play/pause, deterministic preview skip, motion toggle, and camera reset.

- [ ] **Step 1: Connect preview state to the interface and room**
  Provide two explicitly preview mounts, `/calm` and `/ost`, with original preview metadata. Selection updates mount tabs, title, artist, listener count, elapsed time, turntable/indicator color, and camera focus without reloading the scene. Play/pause changes only visible preview state; skip cycles deterministic preview tracks and announces the change. No audio is created and no station endpoint is contacted. Buttons expose names, state, focus indicators, and disabled/busy behavior where applicable.
- [ ] **Step 2: Verify the complete browser flow**
  In the real browser at desktop and mobile widths, select each mount, toggle playback, skip a track, drag and zoom the camera, reset it, pause/resume motion, and operate the same controls by keyboard. Verify the resulting labels and ARIA state, reduced-motion rendering, no unexpected network/API requests, and no page errors. Verify motion stops in a hidden document and resumes on return; inspect stable geometry counts and renderer statistics after repeated focus/reset operations.
- [ ] **Step 3: Record the verification evidence**
  Write `.superpowers/sdd/sunset-listening-room-prototype/progress.md` with the completed checks, browser sizes, and any limitations. Save final screenshots under `console/docs/screens/` only if they add useful design documentation; do not include machine-specific paths or credentials.
- [ ] **Step 4: Commit only the prototype artifacts**
  Run: `git add -- docs/superpowers/specs/2026-12-28-sunset-listening-room-prototype.md docs/superpowers/plans/2026-12-28-sunset-listening-room-prototype.md console/design/sunset-listening-room.html .superpowers/sdd/sunset-listening-room-prototype/progress.md`.
  Commit the approved design and prototype separately from unrelated working-tree changes; use imperative English commit subjects with verification paths in the body. Do not commit until the browser checks are green.
- [ ] **Step 5: Present the result**
  Keep the completed prototype page open for the user's requested review. Report its repository-relative path and local URL, the interactions verified, and that dashboard integration remains a separate pass.
