# Inkwell – Notability-style notes for iPad

Two ways to run it:
1. **Swift Playgrounds (quickest).** Unzip `Inkwell.zip` on the iPad and open `Inkwell.swiftpm` in Swift Playgrounds 4.4+ (iPadOS 16+). Tap ▶.
2. **As a real app (free).** See **BUILD-AS-APP.md**. You get a home-screen icon and "Inkwell" in other apps' share sheets.

If it won't build, paste the error to Claude.

## Version 3 – what's new
- **Smoother and lighter:**
  - Finishing a stroke only refreshes the few views that need it (undo buttons, page counter).
  - Autosave writes to disk in the background.
  - Page thumbnails draw off the main thread.
  - The eraser no longer rebuilds every layer.
- **Ink stays on the page.** A stroke that goes past the edge is cut exactly at the border.
- **Stop-touch.** If the page is still gliding after a flick, touching it with the Pencil just stops it. The next touch writes.
- **Faster shape snapping.** Hold still for about 0.35 s. A snapped **line stays selected with draggable end handles** you can adjust, or drag the line itself to move it. Other shapes get a move/resize box. Fingers can grab the handles too.
- **Auto-add pages.** Writing on the last page adds a new page after it (Settings to turn it off).
- **Pages sidebar on the right.** Numbered, scrollable mini pages that follow you. Toggle it with the sidebar button at the top right.
- **Convert handwriting.** Lasso your writing, tap **Convert**, then choose **Convert to Text** or **Convert to Maths**. Recognition is on-device (Apple Vision) and you can fix the result before inserting it.
  - Maths does arithmetic, √, powers, sin/cos/tan (degrees), log/ln, and solves equations for one unknown (e.g. `2x + 3 = 11` → `x = 4`).
  - It can write the answer next to your handwriting.
- **Subjects & Dividers, like Notability.**
  - Collapsible dividers that hold coloured subjects.
  - Change a subject's colour, move it between dividers, and drag notes onto subjects, Favorites or Unfiled.
- **Getting files in from other apps:**
  - **Import → Paste PDF or Image**, after Share → Copy in another app.
  - Drag files in from Files, Safari or Photos in Split View.
  - Share sheet → Inkwell, in the installed-app version.

## Earlier features
- **Ink and tools:**
  - Vector ink engine (what you see while writing is what stays).
  - Ballpoint, fountain and felt-tip pens, plus pencil and highlighter.
  - Favourites tray.
  - Partial or whole eraser.
  - Lasso with move, resize, recolour, duplicate and delete.
- **Pencil and gestures:**
  - Pencil double-tap to switch to the previous tool.
  - Pencil Pro squeeze for the eraser.
  - Hover preview.
  - Two-finger undo and three-finger redo.
- **Notes and pages:**
  - Paper templates.
  - PDF, image and .inkwell import.
  - Export to PDF (vector), PNG or .inkwell.
  - Text boxes and photos.

## Not included (yet)
Audio recording, handwriting search, iCloud sync, Notability's own `.note` files (export them from Notability as PDF and import that).
