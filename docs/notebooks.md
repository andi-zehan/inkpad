# Notebooks: paged canvas design note

Status: all seven phases done (2026-12-16): zoom test, model split, notebook storage, paging and gestures, thumbnail sidebar, library and PDF export. Phase 4 still needs a check on a real iPad (see its entry under Phases). Next: items from "Later / parked", as needed.

## Goal

Replace Inkpad's single fixed canvas with **paged notebooks**: several notebooks, organised in folders, each made of A4 pages you swipe through sideways, with zoom.

An infinite canvas was considered and **parked**. It's harder to build (an area that grows in every direction, performance when zoomed far out, a navigator) and isn't needed now.

## Where we start from

- One `PKCanvasView` with a fixed `contentSize` of 1600×2200 and zoom locked at 1 (`Inkpad/InkpadModel.swift`).
- One document, one `DrawingStore` file (the drawing plus photos).
- Pencil only. Fingers are blocked, and panning uses the Pencil in "Move page" mode.
- The custom layers (`GridUIView`, `EditorInteractionView`, photos) follow the scroll position (`pageOffset`) but not zoom.
- `InkpadModel` assumes exactly one canvas: tool, undo (`replacePage` snapshots), selection by stroke index, move/paste clamped to `contentSize`.

## Decisions

| Area | Decision |
|---|---|
| Canvas type | Paged notebook. Infinite canvas parked. |
| Architecture | One canvas per page (see below), not one tall canvas with page edges drawn on it. |
| Page size | A4. Each page can be portrait or landscape. Only empty pages can turn. |
| Window fit | Pages fit any window shape (rotation, Split View, Stage Manager) at "fit page". The app never tries to lock orientation. |
| Paging | Sideways, one page at a time, for both orientations. Swipe left for the next page. |
| New page | Swiping past the last page, or before the first, shows a "+". Holding the swipe past a threshold creates a page at that end and switches to it. Letting go early snaps back. (Like GoodNotes.) |
| Navigator | Thumbnail sidebar, opened from a toolbar button only (no edge swipe). |
| Sidebar actions | Reorder by dragging, delete, duplicate, insert a page in between. |
| Library | Several notebooks with folders, laid out like Files. Colored covers keep a portrait shape. Uncovered notes show the first page. |
| Launch | Reopens the notebook that was open when Inkpad quit; if the library was showing, opens the library. The first launch opens the migrated notebook. |
| Library order | Items keep the order stored in `library.json`; new and moved items go to the end. Folders can hold folders. |
| Deleting | Delete moves a notebook or folder (with everything in it) to **Recently Deleted** without asking; a banner offers Undo. Recently Deleted is a grey folder with a trash badge at the end of the top level, shown while it has something in it. Its items show the days they have left, can't be opened, and offer Recover (back to their folder and position, or the top level if that folder is gone; a taken name gets a number) and Delete Now. Its toolbar has Empty. Items are removed for good after 30 days, checked at launch and whenever Inkpad comes to the foreground. Delete Now and Empty ask first and can't be undone. |
| Undo | Create, rename, recolour, move, delete and recover are undoable in the library: Undo/Redo in the toolbar, ⌘Z/⇧⌘Z, and the banner after a move, delete or recover. Undoing a create moves the new item to Recently Deleted, so nothing written in it is lost. The history lasts until Inkpad quits and is cleared when anything is removed for good. It is separate from the editor's undo. |
| Folder colours | Blue (default), green, yellow, orange or purple, chosen in the New Folder sheet or later by long-press → Color. |
| Names | Notebooks and folders have names. Defaults are "Untitled" or the date for notebooks and "New Folder" for folders. Rename by long-press, then Rename. Within one folder, no two folders and no two notebooks may share a name (ignoring case and surrounding spaces); a folder and a notebook may. Create and Rename are disabled for a taken name, defaults get a number ("New Folder 2"), and Move disables destinations where the name is in use. Duplicates made before this rule are left alone. |
| Quick Note | Opens blank portrait paper immediately. Untitled notes use the creation date and time plus a short notebook identifier in the library and exports. Tap the pencil in Style to name the note. Rename belongs to library undo history. |
| Style | Paper changes the visible page and future pages. Orientation changes future pages and also turns the current page if empty. Use the current style for new pages to copy both defaults together. Page and default changes share a single save and undo step. |
| Input | **The Pencil edits, fingers navigate.** "Move page" mode is removed. |
| Paper | Blank, lined, dotted or squared. Style shows the current page and the defaults for new pages. |
| Appearance | Always light, library included. In dark mode PencilKit shows ink with its lightness flipped and its hue kept (black shows as white, white as black, mid-tones barely change; the stored colour is unchanged). That suits dark paper, but Inkpad's paper is always light. When the library followed dark mode, tiles drawn while the app switched back to a page kept white ink and looked erased. A darker ink colour wouldn't help: every colour is converted. Canvases and every image rendered from a drawing are light too. |
| Undo/redo | Toolbar arrows only. No finger-tap gestures. |
| Undo history | One shared history for the whole notebook. Undoing a change on another page scrolls to that page. |
| Export | From the editor: the page on screen or the whole notebook, as PDF (one A4 page per notebook page) or PNG (one image per page). Not from the library for now. |

## Architecture

### Views

- **Notebook view:** pages side by side in an outer container that handles paging (sideways), zoom and pan.
- **Page view:** one `PKCanvasView` per page, with its own scrolling off. Each page has its own photo layer, grid and editor overlay, all in page coordinates.
- **Only nearby pages are live.** Opening a notebook creates lightweight page models and loads the current page and its immediate neighbours. When a clean page leaves that window, Inkpad releases its canvas, drawing and photos. Dirty pages stay loaded until saving succeeds. The strip still keeps layout views for all pages. Undo snapshots and cached thumbnails also use memory.

### Model split

`InkpadModel` splits into:

- **Notebook level:** tool and settings, option strips and toolbar state, the page list and current page, the shared undo history, saving, page operations (add, insert, delete, duplicate, reorder).
- **Page level:** the drawing, photos, selection, lasso, erasing (including the custom classic eraser), shape snapping, move and paste. Most of today's editing code moves here almost unchanged, because it already works in single-page coordinates.

The **active page** is the one being shown. Tool changes apply to every live canvas.

The lasso, move and paste stay **within one page**. Copying on one page and pasting on another still works.

As built in phase 2: `NotebookModel` (`Inkpad/NotebookModel.swift`) and `PageModel` (`Inkpad/PageModel.swift`). Pages never read tool settings; the notebook passes in what an edit needs (eraser radius, tool configuration) and pages report back through the `PageModelHost` protocol (edits, tool begin/end, shape-snap size). The tool is applied to every page, so switching pages keeps it.

### Undo

The notebook owns the toolbar's shared `UndoManager`. Each canvas has a separate, one-step PencilKit history. When PencilKit reports a changed drawing, the page records the previous drawing, photos and selection in the notebook history. Those snapshots target the page model, so undo and redo survive eviction of the original canvas.

Undo steps also remember the selection, so undoing a lasso move or duplicate keeps the content selected. A selection is shown only while the lasso is active, and is dropped when PencilKit itself changes the stroke count, since it refers to strokes by index. Undo and redo apply the step and then scroll to its page if it isn't the current one. Page operations (add, delete, reorder, duplicate) are undoable steps too.

The notebook watches which pages report edits during a step and switches pages on the next run loop pass. Deleting a page removes its file and releases its canvas. Undo retains the content needed to restore the page.

### Zoom

- Range: from fit page up to about 4×.
- **Pinch** with two fingers. Double-tapping with a finger to toggle between fit page and the last zoom level is optional.
- **Zoom resets to fit page on every page change** (swiping, the sidebar, creating a page).
- The grid, editor overlay, photos, lasso hit testing, eraser width and shape snapping must all handle zoom, not just scroll position.

#### Chosen approach: scale view (decided in phase 1)

- Pages are scaled by a zooming `UIScrollView` the standard way (`viewForZooming`). Page views and their canvases keep their unzoomed size (page size × 1); each canvas's own zoom stays at 1.
- As built in phase 4 (`Inkpad/PageStripView.swift`): each page sits in its own zooming scroll view (`PageSlotView`) inside a sideways paging scroll view (`PagerScrollView`), rather than one scroll view zooming the whole strip. Zoom stays per page, so the page being left can keep its zoom until the swipe settles.
- **Smooth, and memory stays under about 350 MB.** The trade-off: ink is drawn at fit resolution and scaled up, so it looks slightly soft when zoomed in. Judged "good enough" for now.
- Sharp ink when zoomed is **parked**, not dropped. The findings below are what a later attempt should start from.
- **Keep zoom behind one boundary.** Zoom lives in the page-strip view (the outer scroll view and its page layout). Page-level code (editing, overlays, hit testing) works in page coordinates and never reads the zoom directly, except where a size must stay constant on screen (eraser cursor, selection handles), which divides by the zoom. Then swapping the zoom approach later touches only the page strip.

#### Phase 1 results (ZoomLab, iPad Air M2)

| Approach | Result |
|---|---|
| A. Scale the pages with the outer scroll view's zoom | Smooth, under about 350 MB. Ink soft when zoomed in, "good enough". **Chosen.** |
| B. A, plus raising `contentScaleFactor` after zooming | No difference: PencilKit ignores it (matches other developers' reports). |
| C. Resize pages and set each canvas's `zoomScale` on every pinch frame | Perfectly sharp, but stutters while pinching. |
| D. Hybrid: A while pinching, C once on release, then re-assign the drawing | Smooth and sharp, but memory reaches about 1000 MB over repeated zooms; redraws even when pinching at max zoom. |
| E. D with canvases sized to the visible area, plus the rules below | Panning very good. Zooming not: memory peaks at about 1200 MB, and visible areas flicker as they redraw after a zoom. |

One crash during early testing (no report; the debugger caught it) was most likely memory.

#### Parked: sharp ink when zoomed

What we learned, for a later attempt:

- **PencilKit only renders sharp at a zoom if the canvas's own `zoomScale` matches it.** Scaling the canvas from outside (a transform, or a zooming parent) shows the fit-resolution ink enlarged. `contentScaleFactor` is ignored.
- **PencilKit doesn't re-render when its zoom jumps in one step.** Re-assigning the drawing (`canvas.drawing = PKDrawing()`, then the original) forces it; nudging `zoomScale` doesn't; recreating the canvas does but costs more.
- **Memory is the hard part.** A canvas sized to the page at the zoom (about 6000 × 8700 pixels at 4×) reaches about 1000 MB. Sizing canvases to the visible area fixed panning but not zooming: the re-render after each zoom still peaks at about 1200 MB, and the redraw flickers. Other developers report the same blur and memory issues ([Apple forums](https://developer.apple.com/forums/thread/698317), [Photoslop](https://github.com/CryptoJones/Photoslop/pull/434)).
- **GoodNotes shows it's possible:** soft while pinching, then a snap to sharp. It may not use `PKCanvasView` for rendering finished ink at all.
- Ideas not yet tried: re-render only the canvas on screen, not its neighbours; render finished ink ourselves (tiled, at the zoom) and use `PKCanvasView` only for the stroke being drawn; cap zoom lower (for example 2.5×) for sharp rendering.
- Rules worth keeping for any re-render approach: re-render only when the zoom actually changed; never during a stroke; the re-render must not count as an edit or reach undo; keep the content under the fingers in place on release; soft limits at min and max zoom.
- ZoomLab (branch `phase1-zoom-lab`) has all five modes, live memory and frame-stall readouts, and a scripted pinch for the Simulator.

### Gestures

The rule: **the Pencil edits, fingers navigate.**

**Pencil**
- Always uses the current tool: write, erase, lasso, shapes, photos.
- Never scrolls or turns pages.
- Pencil double-tap or squeeze toggles the eraser. One `UIPencilInteraction` belongs to the page strip and stays in place as canvases come and go.

**One finger** (option A: the natural default)
- At fit page: a horizontal swipe turns the page.
- Zoomed in: drag to pan inside the page. Keep pulling at the page's edge to turn the page.
- When the page is taller than the window: dragging up or down scrolls inside the page, and dragging sideways turns the page. Whichever direction the drag starts in wins.
- Past the last page: swipe and hold to create a page.

**Two fingers**
- Pinch to zoom, drag to pan.

**Palm filters** (these make one-finger navigation safe while writing)
- Ignore finger touches while the Pencil is on the glass, and for 0.5 s after it lifts (0.3 s was at the limit in testing).
- Ignore touches with a large contact area (`majorRadius` above 60 pt, so 63 pt and up), since those are palms. 70 pt was at the limit in testing.
- Turn a page only after a quick enough swipe or a minimum distance.

If accidental page turns still happen when testing on a real iPad, add a "Navigate with two fingers only" setting (option B). Don't build it until testing shows a need.

### Storage

```
Notebooks/
  library.json                 // folders, the order of their contents, and Recently Deleted
  <notebook-uuid>.inkpad/
    notebook.json              // version, name, orientation, page order, timestamps
    pages/<page-uuid>.page     // the existing page format: drawing + photos
    thumbs/<page-uuid>-2.png   // cached thumbnails (can be rebuilt)
```

- Folders and files on disk are named by IDs. Display names live in JSON, so renaming never touches the file system and odd or duplicate names are harmless.
- Saving writes only the page that changed. Reorder, delete and rename rewrite only the JSON.
- **Migration:** the current single drawing becomes page 1 of a notebook (A4 portrait), named after the import date. The page file is a byte-for-byte copy; the old `drawing.pkdrawing` is left in place as a backup. Migration runs only while `library.json` is missing, and `library.json` is written last, so an interrupted first launch simply migrates again. With no old drawing, an empty "Untitled" notebook is created.
- **Page coordinates (decided in phase 3):** A4 portrait is **1600 × 2263 pt**, landscape 2263 × 1600. This keeps the old canvas width, so the old drawing becomes page 1 without scaling, and phase 1's memory figures (measured at 1600 wide) still apply. A fit page is shrunk on every iPad screen, never enlarged, so ink is sharp at fit and up to about 1.5×. The size is stored per notebook in `notebook.json` (`pageWidth`, `pageHeight`), so changing it later only affects new notebooks. Ink and photos are stored in page coordinates, independent of zoom and screen.

As built in phase 3 (`Inkpad/NotebookStore.swift`):

- `library.json` was `{version: 1, notebooks: [id]}` in phase 3. Since phase 6 it is version 2: `{version, items}`, where each item is `{kind: "notebook", id}` or `{kind: "folder", id, name, created, items}`. A version 1 file is read and rewritten as version 2. Version 3 (2026-12-17) adds `color` to folders (missing or unknown reads as blue) and `deleted: [{item, parent, index, deleted}]` for Recently Deleted; version 1 and 2 files are rewritten as version 3. Deleted notebooks keep their packages in place until purged.
- On every launch the library is repaired: packages not listed (a crash while creating one) are added at the top level, entries whose package is gone are dropped (in Recently Deleted too), and leftover `.deleting-<id>` folders are removed.
- Removing from Recently Deleted for good renames each package to `.deleting-<id>` first, then saves `library.json`, then removes the folders, so a crash never brings a deleted notebook back.
- `notebook.json` holds `version`, `id`, `name`, `orientation`, `pageWidth`, `pageHeight`, `pages` (order), `created` and optional `cover`, `pageStyles` and `newPageStyle`. No modified date: saving a page never rewrites it. The library can use page file dates instead.
- A page has no file until it is first saved. New notebooks are built in a `.creating-<id>` folder and moved into place.
- Unreadable files, or a newer `version`, are reported and never overwritten: the notebook opens as one locked page and nothing saves. An unreadable page is locked on its own.
- `thumbs/<page-uuid>-2.png` (phase 5; `-2` since phase 6, because older thumbnails could hold dark-mode white ink and are not trusted): 320 px wide, rendered like the page (paper, grid, photos, ink) and rewritten after each save of that page. A thumbnail older than its page file is ignored and rendered again; deleting a page deletes its thumbnail. Failing to write one is harmless.

### PDF and PNG export

- One A4 PDF page per notebook page: the grid, photos, then ink.
- PencilKit can't export ink as vectors, so ink goes in as a high-resolution image (about 2–3× scale). It looks sharp, but the strokes can't be selected in a PDF viewer. Drawing strokes as vectors ourselves is a possible later improvement, but the ink would look slightly different.

As built in phase 7 (`Inkpad/Export.swift`, called `PDFExport.swift` until PNG export was added on 2026-12-17):

- PDF pages are exact A4 (595.28 × 841.89 pt, turned for landscape pages). Inkpad's page is 1 : 1.4144 rather than 1 : √2, so the page is scaled to fit and centered; the sliver left over is paper.
- The grid is vector lines (0.35 pt). Photos are drawn at their full resolution. Ink is an image at 3 pixels per PDF point (216 dpi), covering only the area with ink, and rendered with light traits like thumbnails.
- The document title is the notebook's name, and so is the suggested file name (characters file systems refuse become "-").
- Export goes through the system **share sheet** (since 2026-12-18; before that, only the Save dialog, `fileExporter`): Save to Files, Print, AirDrop, Mail, Messages, Markup and so on. The files are made in memory, written to a fresh folder in the temporary directory, and handed to `UIActivityViewController` as finished file URLs (`ShareSheet` in `Inkpad/Export.swift`). The sheet points at the Export button. The folder is removed when the sheet finishes, or if preparation fails or is cancelled. For PNGs, iPadOS lists image actions first and puts Save to Files under View More. For PNGs the sheet also offers **Save Image** (several pages: Save N Images), which adds them to Photos as full-resolution PNGs. The app asks only for add-only Photos access (`NSPhotoLibraryAddUsageDescription`), the first time Save Image is used, and can't read the library.
- **Why finished files:** the first share sheet version (2026-12-16) used the share sheet (`ShareLink` with a `Transferable` that wrote the file when asked) and was dropped because the app froze for about 6 seconds after the tap before the sheet appeared.
- **Cause found (2026-12-18, Share Lab, Simulator, iPad Pro 13-inch, iOS 27.3):** the share sheet asks for a `ShareLink` item's file synchronously on the main thread while presenting, and that `Transferable`'s closure needed the main actor (to read the notebook). The main thread waited until a timeout of about 6 s, then ran the closure and showed the sheet. It froze every time, not only the first. The PDF format and page count made no difference. The same lazy `ShareLink` with a closure that doesn't need the main thread showed in about 0.6 s, and so did every finished-file approach (`ShareLink` with a URL, `UIActivityViewController` with URLs, URLs plus `LPLinkMetadata`, or `Data`). Taps took about 50 ms to start the sheet and the rest was its animation. The first share of a launch took about 0.15 s longer. The Save dialog took 3.1 s on first use and 1.2 s afterwards. The lab was debug-only and has been removed; it is on the `t3/share-sheet-lab` branch (`Inkpad/ShareLab.swift`, driven by `UITests/ShareLabUITests.swift`). **On a real iPad (same day, one run each unless noted):** A froze again for 6.5–7.5 s (11.6 s until shown on the first share of the launch). F started in about 0.1 s and was shown in 0.73 s (2 runs). C started in 0.25 s and was shown in 0.87 s (3 runs), and most of that start is making the PDF, which takes about 160 ms on the iPad against under 10 ms in the Simulator. E was like C. D started in 1.1 s, so `LPLinkMetadata` costs time on a device. B once took 3 s, which is unexplained. The Save dialog was shown in 1.5 s.
- The editor's **Export** button follows Style (in the “…” menu when compact). It opens a strip below the toolbar, like the tool options: a sliding switch between **PNG** and **PDF** (small page icons with a blue PNG or red PDF label), a sliding switch between **This Page** and **Whole Notebook**, and an **Export** button that opens the share sheet. The strip stays open behind the sheet. It closes once the files have been sent or saved, and stays open after Cancel. The two choices are remembered across launches; the first time it shows PNG and This Page. The whole notebook as PNG is one image per page. Export uses loaded pages, including unsaved edits, and reads unloaded pages individually from disk. A known unreadable page disables the choices it affects (This Page only for the page on screen). If export discovers an unreadable page, it stops without producing a partial file.
- File names: the whole notebook as PDF is "Name.pdf". A single page, or each page of the whole notebook as PNGs, is "Name-007.pdf" / "Name-007.png", numbered by its position in the notebook, with three digits (more past 999 pages) so the files sort in order.
- PNG: the page itself, without the PDF's paper margin, on opaque paper, at the PDF ink's density (3 px per PDF point; about 1786 × 2526 px for a portrait page). Grid, photos and ink as in the PDF.
- Several PNGs are shared together, one file per page (the sheet's header says “3 Images”). Save to Files then asks for a folder. Each PNG is written off the main thread before rendering the next page. PDF keeps a single document in memory. Both formats show progress and accept cancellation between pages.
- Export from the library (long-press a notebook) was removed on 2026-12-17, for now.
- Rendering runs on the main thread. That's fast for typical notebooks (milliseconds per page without photos); move it off the main thread if a long notebook with photos shows a pause.

## Phases

1. **Zoom test (throwaway). Done: scale view chosen, sharp zoom parked; see "Chosen approach".** 2–3 page canvases in a zooming, sideways-paging container, on a real iPad. Measure ink sharpness when zoomed, stroke delay (including first stroke, see `TODO.md`) and memory. Choose plain scaling or the canvas `zoomScale` approach.
2. **Model split. Done.** Split `InkpadModel` into the notebook level and page level. Still one page on screen. No visible change.
3. **Notebook storage. Done.** The notebook package format, saving per page, migrating the existing drawing, fixing A4 page coordinates.
4. **Paging and gestures. Done; to check on a real iPad:** palm filter thresholds (`StripTouchObserver.palmRadius`, `pencilGrace`; strengthened once to 60 pt and 0.5 s), accidental page turns while writing, and undoing a Pencil stroke after its original canvas has been released. Sideways paging, one-finger navigation with palm filters, pinch to zoom, resetting to fit on page change, swipe-and-hold "+", the shared undo history across pages. Remove "Move page" mode. Draw the grid per page.
5. **Thumbnail sidebar. Built (2026-12-16).** A floating panel on the leading edge (`Inkpad/PageSidebar.swift`), opened by the **Pages** toolbar button. Tap a thumbnail to go there; drag to reorder; long-press for New Page Before, New Page After, Duplicate and Delete (off for the last page); Add Page at the end. Every action is an undo step, and the page on screen stays on screen when pages move. The panel floats over the pages rather than pushing them aside. Cached thumbnails, toolbar button, reorder, delete, duplicate, insert.
6. **Library. Built (2026-12-16).** `Inkpad/LibraryView.swift` and `Inkpad/LibraryModel.swift`. A Files-style grid of folders and notebooks; each notebook shows its first-page thumbnail as the cover (rendered from the page and cached in `thumbs/` if missing), its name and when it last changed. **New Notebook** asks for a name (default: today's date) and portrait or landscape (the last choice is remembered), then opens the notebook. **New Folder** asks for a name (default "New Folder"). Long-press for Rename, Move (a list of all folders) and Delete. The **Library** button at the leading end of the editor's toolbar saves and closes the notebook and returns to the folder it was opened from. It stays enabled on a page that couldn't be opened. The tool and its settings carry over from one notebook to the next. An unreadable `library.json` shows "Library Unavailable" and nothing is written.
7. **PDF export. Built (2026-12-16).** See "As built in phase 7" under PDF export.

## Later / parked

- Fix `PageSidebarUITests.testPageActionsAreUndoable()` in `UITests/PageStripUITests.swift`. XCTest timed out waiting for the app to become idle after long-pressing the Page 1 thumbnail. Verify that Duplicate, New Page Before, Delete and all three undo steps complete reliably. The later “No matching device” error came from removing the simulator before Xcode finished collecting diagnostics.
- Infinite canvas.
- More page sizes (Letter, Screen).
- Vector ink in PDF export.
- Two-fingers-only navigation setting (only if testing calls for it).
- Lasso across pages.
- Sharp ink when zoomed in (see "Parked: sharp ink when zoomed").
- Dark theme. It needs dark paper too, so PencilKit's ink conversion becomes correct, and the whole app must switch at once (see "Appearance" under Decisions).
