# Inkwell – everything you've asked for

The full list of your instructions, kept up to date as new ones come in.

**Status key**
- ✅ = in the latest build
- 🔨 = code written, being built and tested now
- ⏳ = to do
- ℹ️ = answered or not possible (reason given)

## Core goal
1. ✅ Multi-file Swift app that runs on iPad in **Swift Playgrounds**.
2. ✅ **Fully replicate Notability:**
   - Apple Pencil note taking
   - page scaling and zooming
   - the UI
   - importing notes
   - sharing via the share sheet
3. ✅ Use PencilKit "and all that". The vector ink engine replaced PencilKit drawing at your request (#6); PencilKit is still used to migrate old notes.
4. ✅ **Free.** No SaaS, no subscriptions, no paid API.

## Pencil and ink
5. ✅ Pencil couldn't draw – fixed.
6. ✅ Ink felt "too smooth / low friction" and **strokes changed after lifting the Pencil**. Researched, then replaced with a **vector ink engine like Notability's**.
7. ✅ Page brighter (pure white, light ruled lines) and the pen more black.
8. ✅ **Double-tap** Pencil to switch tool.
9. ✅ **Squeeze (Pencil Pro) toggles the eraser.**
   - Bug: it stayed on eraser permanently.
   - Fix: a quick squeeze toggles on and off; squeeze-and-hold erases only while held. A toast shows the tool.
10. ✅ Ink can't go **outside the page border**. Strokes are clipped at the edge.
11. ✅ **The eraser must keep working when it crosses into the next or previous page** (e.g. erasing bottom-to-top).
12. ✅ Draw-and-hold shape snapping.
    - ✅ Faster.
    - ✅ A snapped **straight line becomes a selectable object you can move and adjust** (end handles).
13. ✅ If the page is still scrolling, the **first Pencil touch only stops the scroll** (no ink); the next touch writes.
14. ✅ **Smoother, better performance, cut the bloat, efficient.**

## Pages
15. ✅ **Auto-add pages:** writing on page n of n adds page n+1.
    - ✅ Bug: you couldn't write on the auto-added page ("it still thinks it's the border"). Fixed.
16. ✅ **Pages sidebar on the right, like Notability:** numbered, scrollable mini pages.
17. ✅ **The gap between pages is too big.** Now Notability-tight.
    - 🔨 **No gap at all** between pages.
17a. 🔨 **Carry on writing from one page to the next** in a single stroke. The pen must keep going across the page border, like the eraser does.
17b. 🔨 **When a new page is auto-added, leave the notepad undisturbed.** The page is added in the background, with no reload, jump or flicker.
18. ✅ **Time spent working on each page.** Shown under each page in the pages sidebar and in the timer panel.
19. ✅ **Version history.** ••• menu → Version History. Saved every 15 minutes of work and on close, kept 30 days; restore, or restore as a separate note.
20. ✅ **Sped-up timeline replay of the work on a page.** It includes picking work back up later, e.g. left on Monday and picked up Tuesday, shown with the exact date and time to the minute.
    - Where: ••• menu → Replay This Page, or long-press a page in the sidebar → Replay Page.

## Maths
21. ✅ Convert handwriting to maths (first version).
22. ✅ That version wasn't good enough. **Use a real handwriting-to-LaTeX recognition pipeline**, researched from the leading open-source projects.
    - Chosen: **Texo / FormulaNet** (open source), converted to Core ML. It runs on the iPad, offline.
    - Shown with KaTeX typesetting.
23. ✅ It must recognise **integrals and trig notation** (and fractions, roots, powers, sums, etc.) and calculate or solve them.

## Search
20a. 🔨 **Search, including handwriting search.** Handwriting is recognised in the background, so you can find notes by what you wrote, both in the library and inside a note (with matches highlighted).
    - Library: the search box finds notes by title, handwriting, typed text and PDF text. Each card shows the matching line and page. Tapping a card opens the note with the matches highlighted.
    - Inside a note: the 🔍 button in the top bar (or ⌘F with a keyboard) opens the search bar. It shows "x of n", has ↑/↓ to jump between matches and lists matching lines with page numbers.
    - Free and offline: Apple's on-device text recognition (Vision). Nothing leaves the iPad, with no API or account.

## Timer and ChatGPT
24. ✅ **A timer inside the note.** The ring pill in the top bar: countdown or stopwatch.
25. ✅ **When the timer finishes, share the note to ChatGPT for marking.**
26. ✅ **Select something, then "Ask ChatGPT":**
    - It's shared to ChatGPT and **ChatGPT's response appears in a side pane**.
    - Where: lasso something → **Ask ChatGPT** in the selection bar, or the speech-bubble button in the top bar (sends the current page).
    - **No API key and no OpenAI API model.** It just uses ChatGPT: a chatgpt.com side pane plus "send to ChatGPT app".
27. ℹ️ **Get Codex on the iPad.** Codex CLI via iSH: iSH can't run Codex CLI (it emulates 32-bit Linux) and apps can't call each other.
    - **Get Codex on the iPad instead:** it's built into the **ChatGPT app** (iPhone/iPad, since May 2026; preview on all plans, including free).
    - Connect GitHub and it can work on `bond-anant32/inkwell` in the cloud. Every push rebuilds the .ipa.
    - It can also remote-control Codex running on a computer.
    - ✅ **Terminal method (real Codex CLI, from the iPad):** GitHub Codespaces in Safari. The repo has a `.devcontainer` that installs Codex CLI automatically, plus an `AGENTS.md` briefing. Sign in with `codex login --device-auth`. Free: 120 core-hours a month, about 60 hours on the 2-core machine.

## Library: subjects and dividers
28. ✅ **Subjects and dividers exactly like Notability.**
29. ✅ **Drag and drop subjects into dividers.** Long-press a subject and drop it on a divider tab; drop it on "Subjects" to take it out again. Notes drop onto subjects.
30. ✅ **The "create subject / divider" button goes at the top right**, above the subjects and dividers ("+ New" next to the Inkwell logo).
31. ✅ **Not the default Apple UI – be creative.** Library redesigned: dark ink sidebar with notebook-style subjects and binder-tab dividers, a warm paper desk, notebook cards with subject-coloured spines, serif titles, floating New Note button.

## Getting files in and out
32. ✅ Import notes (PDF, images, .inkwell) and share notes (PDF, images, .inkwell).
33. ✅ **Share to Inkwell from other apps**, in the installed app.
34. ℹ️ **Inkwell in the main share-sheet row, "first", not just under More.**
    - iOS doesn't let apps choose their position.
    - You pin it yourself: share sheet → More → Edit → + Inkwell → drag it to the top.
35. ✅ **After sharing into Inkwell: open the note and show a confirmation**, like Notability.

## Installing it as a real app
36. ✅ **Home-screen app, for free.** GitHub builds the .ipa (repo `bond-anant32/inkwell`, private) and you install it with SideStore, AltStore or Sideloadly.
37. ✅ "Go ahead with the GitHub thing" / "push it to GitHub for me" – done.
38. ✅ **Export Inkwell.ipa from inside Swift Playgrounds** (Riley Testut's method) – in Settings.
39. ✅ **SideStore setup** guide (`SIDESTORE-SETUP.md`). It keeps the app alive with no PC after setup.
40. ℹ️ Free sideloading means Developer Mode stays on and SideStore refreshes every 7 days.

## How to work with me
41. ✅ **Keep all your instructions in this document, always**, and update it before every context compaction.
