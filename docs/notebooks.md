# Notebooks: paged canvas design note

Status: design agreed, nothing built yet (2026-12-16).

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
| Page size | A4. Portrait or landscape, chosen when the notebook is created and fixed after that. |
| Window fit | Pages fit any window shape (rotation, Split View, Stage Manager) at "fit page". The app never tries to lock orientation. |
| Paging | Sideways, one page at a time, for both orientations. Swipe left for the next page. |
| New page | Swiping past the last page shows a "+". Holding the swipe past a threshold creates the page and switches to it. Letting go early snaps back. (Like GoodNotes.) |
| Navigator | Thumbnail sidebar, opened from a toolbar button only (no edge swipe). |
| Sidebar actions | Reorder by dragging, delete, duplicate, insert a page in between. |
| Library | Several notebooks with folders, laid out like Files. Each cover shows the notebook's first page. |
| Names | Notebooks and folders have names. Defaults are "Untitled" or the date for notebooks and "New Folder" for folders. Rename by long-press, then Rename. |
| Input | **The Pencil edits, fingers navigate.** "Move page" mode is removed. |
| Paper | The existing grid only, drawn inside each page and scaling with zoom. Other paper styles later. |
| Undo/redo | Toolbar arrows only. No finger-tap gestures. |
| Undo history | One shared history for the whole notebook. Undoing a change on another page scrolls to that page. |
| Export | PDF, one A4 page per notebook page. |

## Architecture

### Views

- **Notebook view:** pages side by side in an outer container that handles paging (sideways), zoom and pan.
- **Page view:** one `PKCanvasView` per page, with its own scrolling off. Each page has its own photo layer, grid and editor overlay, all in page coordinates.
- **Only nearby pages are live:** the visible page plus one on each side get a real canvas. Pages further away show a cached image or nothing. This keeps memory and canvas start-up cost bounded.

### Model split

`InkpadModel` splits into:

- **Notebook level:** tool and settings, option strips and toolbar state, the page list and current page, the shared undo history, saving, page operations (add, insert, delete, duplicate, reorder).
- **Page level:** the drawing, photos, selection, lasso, erasing (including the custom classic eraser), shape snapping, move and paste. Most of today's editing code moves here almost unchanged, because it already works in single-page coordinates.

The **active page** is the one being shown. Tool changes apply to every live canvas.

The lasso, move and paste stay **within one page**. Copying on one page and pasting on another still works.

### Undo

One notebook-wide history. Each step records which page it belongs to. Undo and redo apply the step to that page and scroll there first if it isn't the current page. Page operations (add, delete, reorder, duplicate) are undoable steps too.

### Zoom

- Range: from fit page up to about 4×.
- **Pinch** with two fingers. Double-tapping with a finger to toggle between fit page and the last zoom level is optional.
- **Zoom resets to fit page on every page change** (swiping, the sidebar, creating a page).
- **Risk: ink sharpness.** If the outer container just scales the page canvases, PencilKit may render the ink blurry. The fallback is to resize the page canvases for the zoom level and set each canvas's own `zoomScale` to match, so ink renders at full resolution. Phase 1 settles this.
- The grid, editor overlay, photos, lasso hit testing, eraser width and shape snapping must all handle zoom, not just scroll position.

### Gestures

The rule: **the Pencil edits, fingers navigate.**

**Pencil**
- Always uses the current tool: write, erase, lasso, shapes, photos.
- Never scrolls or turns pages.
- Pencil double-tap or squeeze keeps toggling the eraser.

**One finger** (option A: the natural default)
- At fit page: a horizontal swipe turns the page.
- Zoomed in: drag to pan inside the page. Keep pulling at the page's edge to turn the page.
- When the page is taller than the window: dragging up or down scrolls inside the page, and dragging sideways turns the page. Whichever direction the drag starts in wins.
- Past the last page: swipe and hold to create a page.

**Two fingers**
- Pinch to zoom, drag to pan.

**Palm filters** (these make one-finger navigation safe while writing)
- Ignore finger touches while the Pencil is on the glass, and for about 0.3 s after it lifts.
- Ignore touches with a large contact area (`majorRadius`), since those are palms.
- Turn a page only after a quick enough swipe or a minimum distance.

If accidental page turns still happen when testing on a real iPad, add a "Navigate with two fingers only" setting (option B). Don't build it until testing shows a need.

### Storage

```
Notebooks/
  library.json                 // folders and the order of their contents
  <notebook-uuid>.inkpad/
    notebook.json              // version, name, orientation, page order, timestamps
    pages/<page-uuid>.page     // the existing page format: drawing + photos
    thumbs/<page-uuid>.png     // cached thumbnails (can be rebuilt)
```

- Folders and files on disk are named by IDs. Display names live in JSON, so renaming never touches the file system and odd or duplicate names are harmless.
- Saving writes only the page that changed. Reorder, delete and rename rewrite only the JSON.
- **Migration:** the current single drawing becomes page 1 of a notebook (A4 portrait), named after the import date.
- Page coordinates: an A4 page has a fixed size in points (for example 595×842 portrait at 72 pt/inch, or something larger for more drawing detail; decide in phase 3). Ink and photos are stored in page coordinates, independent of zoom and screen.

### PDF export

- One A4 PDF page per notebook page: the grid, photos, then ink.
- PencilKit can't export ink as vectors, so ink goes in as a high-resolution image (about 2–3× scale). It looks sharp, but the strokes can't be selected in a PDF viewer. Drawing strokes as vectors ourselves is a possible later improvement, but the ink would look slightly different.

## Phases

1. **Zoom test (throwaway).** 2–3 page canvases in a zooming, sideways-paging container, on a real iPad. Measure ink sharpness when zoomed, stroke delay (including first stroke, see `TODO.md`) and memory. Choose plain scaling or the canvas `zoomScale` approach.
2. **Model split.** Split `InkpadModel` into the notebook level and page level. Still one page on screen. No visible change.
3. **Notebook storage.** The notebook package format, saving per page, migrating the existing drawing, fixing A4 page coordinates.
4. **Paging and gestures.** Sideways paging, one-finger navigation with palm filters, pinch to zoom, resetting to fit on page change, swipe-and-hold "+", the shared undo history across pages. Remove "Move page" mode. Draw the grid per page.
5. **Thumbnail sidebar.** Cached thumbnails, toolbar button, reorder, delete, duplicate, insert.
6. **Library.** Files-style grid of folders and notebooks with first-page covers, names and renaming, creating a notebook (choose portrait or landscape), moving between folders.
7. **PDF export.**

## Later / parked

- Infinite canvas.
- More page sizes (Letter, Screen) and paper styles (lined, dotted, blank), per notebook or per page.
- Vector ink in PDF export.
- Two-fingers-only navigation setting (only if testing calls for it).
- Lasso across pages.
