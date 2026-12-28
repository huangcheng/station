# The playlist compose page, polished

**Date:** 2026-12-28 · **Scope:** one API endpoint + the editor page, no new deps.

## Measured problems (live page + code, not impressions)

1. **No preview.** You compose blind: no count, no sample of what the selectors
   pick. `ice_playlists_resolve:tracks(Selectors, Order)` already resolves a
   draft; the API only ever resolves a *saved* playlist.
2. **Order options read twice** on the live page: the trigger renders the full
   label and the list repeats it.
3. **Selectors have no sense of sequence**, though the API resolves them in
   order with fallback between them.
4. **Empty-selectors warning is easy to miss**, and Save is enabled with nothing
   to play.
5. **Track search results** are an unstyled list below the picker; the chosen
   track shows only a filename.
6. **Genre/artist/album are empty for an untagged library**, and the picker says
   only "Nothing in the library yet", with no hint why or what to do instead.

## The design

A compose page should answer one question at all times: **what will this play?**

- **A live preview panel**, beside the form on wide screens, below it on narrow.
  Count of tracks the selectors pick, plus the first 5 titles. Updates 400 ms
  after the last edit (debounced), not on Save. When it is empty, it says so in
  amber, and the Save button is disabled with the reason next to it.
- **Selectors read as a numbered sequence** (1, 2, 3), each with the move and
  remove controls grouped at the end. The sequence is the point: the API
  resolves in order with fallback, and the numbers make that visible.
- **Order**: the trigger shows the value alone ("Albums in order", "Whole albums
  shuffled"), not the duplicated label. Two radio-style options read better than
  a select for two values, and it kills the duplication for free.
- **Track search**: results in a bordered list with a title and an artist, and
  the chosen track shown with its title and a change action, not a bare filename.
- **Empty library types** say why and point at the useful alternative: "No
  genres in this library — pick a folder instead", with a link that switches the
  selector's type.
- Save is disabled while the selectors pick nothing, or while the preview is
  loading for the first time, with the reason in the button's hint.

## API

`POST /playlists/preview`, body `{order, entries}`, same shape as create.
Answers `{tracks: N, sample: [{ref, title, artist}]}` with up to 5 entries, in
the order the playlist would play them. It never saves anything and it never
touches the bridge: a read of the same index the resolver already uses.
`{error, invalid_entry}` for a malformed selector, as create returns.

## Verification

- `rebar3 eunit`: the endpoint resolves a draft without saving (a playlist of
  the same name must be unchanged), returns the count and the sample, and
  refuses a malformed selector.
- Real browser on the deployed console: create a playlist with a folder
  selector, watch the count update without saving; empty selectors disable
  Save; two selectors show 1 and 2; the order control reads once; track search
  shows a titled result and the chosen track's title.
- `scripts/test-console.sh` and `scripts/e2e-console.sh` stay green.
