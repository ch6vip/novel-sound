# Custom theme visual acceptance

The screenshots in this folder document the three custom-theme phases on MuMu
instance `Reader-Panels-20261209` (Android 12, 540 × 1200 at 180 dpi), using the
isolated package `com.fqapp.fqapp.mod`. Phase 3 was captured from commit
`6276d058e9ca5fce7176f1ec1dca4f26b4358a4a`; its arm64 profile APK SHA-256 was
`4FCF63DD84DA0972E50C208D3EF2B8649284F54267EB02A31DBF647586DFACEC`.

## Phase 1 — package library and editor

`01-theme-library.png` through `15-reader-controls.png` show the library,
create/edit/save and selection flow, color changes, restart persistence, theme
file import, and application to the shelf and reader.

## Phase 2 — backgrounds, dock and portable theme files

`phase2-picker-day.png` and `phase2-picker-night.png` show the Android image
picker for day/night backgrounds. `phase2-editor-background.png`,
`phase2-day-effects.png`, `phase2-dock-adjusted.png`, and
`phase2-settings-after-restart.png` show background adjustments, dock controls,
and persistence. `phase2-export-picker.png`, `phase2-exported.png`,
`phase2-import-picker.png`, and `phase2-imported.png` record export/import.
`phase2-category-real.png` and `phase2-mine.png` are the secondary-page theme
spot checks after the #633 page-shell changes were incorporated into #657.

## Phase 3 — navigation, typography, covers and effects

- `phase3-editor-options.png` shows the selected floating dock, 65% opacity,
  centered position, filled navigation icons, built-in Songti, oval covers,
  title gradient, and aurora effect; the day background image and blur/dim
  controls are also visible.
- `phase3-cover-effects.png` shows the live editor selections for oval covers,
  title gradient and animated aurora.
- `phase3-theme-library-selected.png` shows the edited custom package saved and
  selected in the theme library.
- `phase3-home.png` shows the selected theme on the home surface: oval covers,
  title overlays, serif interface text, animated background and floating dock.
- `phase3-shelf-after-restart.png` shows the oval local-book cover and floating
  dock after restarting the app.
- `phase3-reader.png` shows the imported local test text in the reader with the
  selected interface font and theme backdrop; `phase3-reader-controls.png`
  shows the reader controls under that theme.
- `phase3-mine-after-restart.png` shows the themed “我的” secondary page after
  restart.
- `phase3-secondary-page.png` is an additional secondary-page spot check on
  the phase 3 APK after opening the category/discovery surface.

## Final regression — `ffe059ff`

These follow-up captures use the arm64 profile APK built from `ffe059ff`
(`627312F54B282BA3749A27E9A02004C1CEA967C24057489E36B20B3DCE74393C`). They
were taken on the independent MuMu `QA-PR503` instance (Android 12,
540 × 1200 at 180 dpi) so the shared `Reader-Panels-20261209` instance could
remain available to another workspace.

- `phase3-final-ffe-build-id.png` shows the installed build revision.
- `phase3-final-ffe-editor-effects.png` shows the dynamic scene selected, then
  solid navigation icons and the cover title gradient toggled while the editor
  remained responsive.
- `phase3-final-ffe-dynamic-settings.png` and
  `phase3-final-ffe-dynamic-shelf.png` show the animated backdrop and floating
  dock applied on secondary settings and bookshelf surfaces.
- `phase3-final-ffe-home-restart.png` and
  `phase3-final-ffe-restart-library.png` record app-process restart and the
  selected custom package still present afterward.
- `phase3-final-ffe-low-contrast-warning.png` shows the 4.35:1 warning; saving
  remains available. The custom package was then exported through Android's
  save picker, imported through its open picker, and deleted. The selected
  deletion returned to the inherited bookroom theme, and deleting the remaining
  package left the built-in library intact; see
  `phase3-final-ffe-export-picker.png`, `phase3-final-ffe-imported.png`,
  `phase3-final-ffe-selected-delete-fallback.png`, and
  `phase3-final-ffe-empty-library.png`.
