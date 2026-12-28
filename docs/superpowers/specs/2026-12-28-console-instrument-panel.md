# Console: from a marketing page to an instrument panel

**Status:** agreed direction (option B), 2026-12-28.
**Scope:** `console/frontend` only. No Erlang change, no API change, no new dependency.

## Why

The console was built with the janus dashboard's visual system, which is a
*marketing* scale: display type at `clamp(2.25rem, 3.4vw, 3rem)` with
`tracking-[-0.057em]`, eyebrows at 9px in uppercase mono, and data tables whose
cells inherit 12–14px. Measured on the deployed console at 1440px:

| Thing | Measured | Consequence |
|---|---|---|
| Page title | 48px, weight 600, tracking -0.057em | Dominates the page; at -5.7% tracking long words look crushed |
| Table body text | 12px, row height 61px | Each row is mostly empty space with tiny text floating in it |
| Nav group labels | 9px uppercase mono | Below a comfortable reading size |
| Breadcrumb | 10px mono | Below a comfortable reading size |
| Table width | 1348px for a one-row table | Nothing for the eye to land on |

So: every page has the same shape (huge title, one sentence, a table the full
width of the window), the type scale has almost nothing in the middle, and
monospace is used for labels, mounts, counts and state alike, so a row reads as
disconnected fragments rather than one thing. Colour has one role: lime means
both "this nav item is active" and "this mount is playing". `--success`,
`--warning` and `--destructive` tokens already exist and go almost unused.

The design's *tokens* are sound (light/dark, AA-checked destructive, sidebar
tokens). The *usage* is what fails. Keep the tokens; change the scale and the
composition.

## The direction

A **control panel for a radio station**, not a landing page. Two rules decide
everything else:

1. **The station's state is the subject.** A page's largest element should be
   what the station is doing, not the word "Status".
2. **Density where there is data, air where there is none.** A 102-track
   library wants tight rows; an empty trash wants a sentence, not a big card.

## Type scale

One scale for the whole app, in `rem`, no `clamp()` on titles:

| Role | Size | Weight | Tracking | Notes |
|---|---|---|---|---|
| Page title | 1.5rem (24px) | 600 | -0.01em | Down from 36–48px |
| Section heading | 0.9375rem (15px) | 600 | normal | Card and group titles |
| Body / table data | 0.875rem (14px) | 400 | normal | Up from 12px |
| Secondary text | 0.8125rem (13px) | 400 | normal | Artist line, descriptions |
| Labels | 0.75rem (12px) | 500 | normal | Field labels, table heads |
| Eyebrow / nav group | 0.6875rem (11px) | 500 | +0.06em | Up from 9px, letterspacing halved |
| Numeric values | inherits role size | 500 | normal | `tabular-nums` |

**Monospace is for data that is a literal**, and nothing else: mount paths,
track refs, log lines, durations. Labels, counts, state words, breadcrumbs and
nav are the UI font. The breadcrumb moves to 12px UI font.

## Colour roles

The palette keeps its lime as the *station's* accent, but gains distinct roles:

| Role | Token | Used for |
|---|---|---|
| Live / playing | `--success` (teal-green), with a filled dot | A mount that is streaming |
| Attention | `--warning` | A mount with nothing to play, a root that cannot be scanned |
| Fault | `--destructive` | An unreachable station, a failed delete, ERROR log lines |
| Action / active nav | `--primary` (lime) | Buttons, the active nav item, links |
| Secondary | `--muted-foreground` | Artist line, timestamps, placeholders |

Lime stops meaning "playing". The "playing" badge becomes a status indicator
(filled dot + word), and the destructive and warning colours get their first
real use. Dark theme gets visible surface separation: sidebar, header, and
content must not be three near-identical darks (currently 0.155 / 0.17 / 0.155
oklch lightness).

## Layout

- Content column: `max-width: 1100px`, so a one-row table never spans 1350px.
- Page header: title 24px, description 13px on one line where it fits, eyebrow
  dropped to a small label. The header stops being half the first screen.
- Table rows: `padding: 0.625rem 1rem`, body 14px, secondary line 13px. A row
  with two lines of text is ~56px; a single-line row ~40px.
- Table heads: 12px UI font, weight 500, muted, no uppercase mono.

## The Status page becomes a dashboard

Today it is a table with one row. The API already returns everything needed:
`now.title`, `now.artist`, `now.since_ms` (elapsed, so **no backend change**),
`listeners`, `status`, `order`, `mount`, `entries`.

One **now-playing card per mount**, a grid that collapses to one column under
900px:

```
┌──────────────────────────────────────────────────────────────┐
│ ● playing                       /genshin            ⧉ copy URL │
│                                                              │
│ 04. 零露漙然 Heavy Is the Dew                                 │
│ unknown artist                                               │
│                                                              │
│ 1:36 playing   ·   102 tracks   ·   shuffle                  │
│                                                              │
│ [Skip]                                    0 listening         │
└──────────────────────────────────────────────────────────────┘
```

- The **track title is the largest text on the page** (20px, 600). The mount is
  a mono literal beside the state indicator.
- `since_ms` drives a "playing for X" label, refreshed on the existing 5s poll;
  it is a counter, not a fake progress bar, because the API has no duration.
- The mount's stream URL can be copied with one click, which is the thing an
  operator most often needs to paste into a player.
- A mount that is not playing shows its reason in `--warning`, not an empty cell.
- When there are no playlists at all, one empty state with a link to create one.
- Playlists and Library keep their tables (they *are* lists), at the new density.
- Logs keeps its table, but ERROR lines are `--destructive`, WARN is
  `--warning`, and INFO is secondary; the level badge stops being the only cue.
- Maintenance's three empty cards become one section with three quiet rows when
  there is nothing to report, rather than three large boxes saying "empty".

## What is deliberately not in this pass

- No chart, no history: the station has no time series, and faking one is worse
  than a number.
- No new dependencies, no design-token rewrite, no router or state changes.
- No change to the API. `now.since_ms` is enough for elapsed time.
- The login page is already good and stays as it is.

## Verification

Real browser against the deployed console, per the project's E2E rule:

1. Sign in at `https://radio.example.com/login`, both themes, at 1440 and 390px.
2. Status: the track title is the largest element; skip changes the track in the
   browser *and* in the station's own stream metadata; copy URL yields
   `https://radio.example.com/genshin`.
3. Playlists, Library, Logs, Maintenance: same shell, denser rows, no 48px
   titles, mono only on literals.
4. Measured: body 14px, table body 14px, nav labels 11px, content ≤1100px.
5. `scripts/test-console.sh` green, `scripts/e2e-console.sh` 9 checks ×3 green
   (the status page changes, so its assertions are updated where they name the
   old table).
