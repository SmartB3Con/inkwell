# Inkwell – everything you've asked for

The full list of your instructions, kept up to date as new ones come in.

**Status key**
- ✅ = in the latest build
- 🔨 = code written, being built and tested now
- 🛠️ = implemented locally; build and device checks pending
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
8. ✅ **Double-tap** Pencil to switch tool (build b1bc380).
   - Your words (8 Oct): "for switch its ddouble tap". Double-tap always switches between your last two tools. There's no setting for it any more.
9. ✅ **Squeeze (Pencil Pro) toggles the eraser.**
   - Bug: it stayed on eraser permanently.
   - Fix: a quick squeeze toggles on and off; squeeze-and-hold erases only while held. A toast shows the tool.
   - ✅ **Still not right (6 Oct)** – the squeeze toggle for the eraser still misbehaved. Now each squeeze flips the moment you squeeze (it no longer waits for the "let go" signal, which some iPadOS versions drop); a long squeeze-and-hold still erases only while held.
   - ✅ **Squeeze still doesn't work (6 Oct, build ce839a8).** Fix it properly. Fixed in build 33743a6.
     - Now, as Apple recommends, each squeeze acts once when you let go. If the "let go" signal never arrives, it acts after 1 second anyway.
     - Squeezes are now heard wherever the Pencil is hovering: over a page, the toolbar or a menu. Before, the app only listened on the page stack, and PDFKit's own page views may have been catching the squeeze first.
     - Settings › Apple Pencil has a live test row. Squeeze and it says whether Inkwell heard it. It also warns if the iPad is set to run a Shortcut on squeeze; then apps never get the squeeze.
   - ✅ **"Squeeze should only TOGGLE ERASER FFS FIX THIS"** (8 Oct, build b1bc380).
     - Squeeze now only toggles the eraser: eraser on, squeeze again to go back to the tool you had. The squeeze menu (Hold to Erase, Previous Tool, Colours, Off) is gone, so an old setting can't change it.
     - A squeeze iPadOS reports as "cancelled" instead of "let go" now counts too. Before, those squeezes did nothing.
   - ✅ **Eraser only while you're squeezing** (10 Oct, build d0c6231). Your words: "also for fucks sake the pencil still switches to eraser forever when i squeeze pencil when it is supposed to temporarily TOGGLE when i am squeezing pencil".
     - ✅ **The pen/eraser switch animation is "kinda buns"** (13 Oct, build e2f16ab). Your words: "the switch from pen to eraser when i squeeze the animation is kinda buns".
       - Now one chip: your tool and the eraser side by side; a highlight slides to the eraser while you squeeze and back when you let go, then it fades. The toolbox buttons spring too.
     - Squeeze and hold: eraser. Let go: back to the tool you had. Squeezing while on the eraser borrows your last tool the same way.
     - If iPadOS ever loses a "let go", the next squeeze puts it right; leaving the note or the app also ends it.
     - Double-tap still swaps your own last two tools (a squeeze doesn't count as one).
9a. ✅ **Can't change the pen colour** (6 Oct). The rainbow **+** button next to the colour dots (in the floating toolbox's style tray) opens every colour plus a custom picker.
    - ✅ **Tap the colour you've already picked to change it** (10 Oct, build d0c6231), like Notability. Your words: "also when i click a colour i should be able to change it not click the other button while having it selected".
    - ✅ **Better thickness picking** (10 Oct, build d0c6231). Your words: "also improve the thickness slection and shit".
      - The three size dots show their real thickness, in the pen's colour.
      - Tap the size you already have: a live preview, a slider, −/+ in 0.1 pt steps and 8 quick sizes.
10. ✅ Ink can't go **outside the page border**. Strokes are clipped at the edge.
11. ✅ **The eraser must keep working when it crosses into the next or previous page** (e.g. erasing bottom-to-top).
    - ✅ **Erasing a stroke or shape only erased it on one page** (13 Oct, build e2f16ab). Your words: "if i erase an object/stroke only erases on 1 page".
      - A stroke written across the page border is now one stroke: the whole-stroke eraser takes every piece, on every page. (Strokes written before this build are still separate pieces.)
12. ✅ Draw-and-hold shape snapping.
    - ✅ Faster.
    - ✅ A snapped **straight line becomes a selectable object you can move and adjust** (end handles).
    - ✅ **Tapping anywhere else must let go of the snapped line or shape and go straight back to normal writing** (6 Oct).
      - Works with a finger or the Pencil, on any page. It also lets go of lasso selections, text boxes and pictures.
      - A Pencil tap that only lets go leaves no dot. Writing straight away still writes.
13. ✅ If the page is still scrolling, the **first Pencil touch only stops the scroll** (no ink); the next touch writes.
14. ✅ **Smoother, better performance, cut the bloat, efficient.**
14a. ✅ **The lasso picks up a whole stroke even if it only catches part of it** (10 Oct, build d0c6231). Your words: "allow me to select a whole object even if i selected just a small part of it".
    - Catching any part of a stroke or shape selects all of it, like Notability (it used to need half of it inside).
14b. ✅ **Text boxes: less basic** (10 Oct, build d0c6231). Your words: "Improve the textbox  thing make it less basic".
    - ✅ **Still "plain and buns"** (13 Oct, build e2f16ab). Your words: "also the text box is still plain and buns".
      - The formatting bar now sits on top of the keyboard while you type. The box is a tinted card with a "Type here" hint while editing, and the page scrolls so the keyboard never covers it.
    - The bar under a selected text box: font (System, Serif, Rounded, Monospaced, Marker, Handwriting, Chalkboard), size (−/+ or a list), bold, italic, underline, strikethrough, alignment, bullets, colour (12 + custom), and a background fill and border.
    - Boxes grow as you type. Return on a bullet starts the next one; return on an empty bullet ends the list.
    - A new text box starts with the font, size and colour you used last.
    - Exports, thumbnails and PDFs show the styling.

14c. ✅ **Optimise the app for battery as much as practical, backed by research** (22 Oct; build 3.1.1). Your words: "Optimise the app for battery to the best extent and do research on how to make it optimised".
    - Researched Apple's [timer guidance](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/EnergyGuide-iOS/MinimizeTimerUse.html), [file I/O guidance](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/EnergyGuide-iOS/MinimizeIO.html), [Low Power Mode guidance](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/EnergyGuide-iOS/LowPowerMode.html) and [WWDC22 battery session](https://developer.apple.com/videos/play/wwdc2022/10083/). Main findings: eliminate unnecessary wakeups, batch file access, stop invisible work, adapt optional work to power/thermal conditions and avoid unnecessary high refresh rates.
    - The study timer now checks once a second instead of four times. Its display ticker stops when the app is inactive, while its stored timestamps keep the countdown/stopwatch accurate across leaving the app. Timers have scheduling tolerance.
    - The editor's study tracking and speedrun share one clock. It stops while hidden, during replay, and while the app is inactive; resuming restores study tracking. Speedrun updates refresh its own views instead of publishing a change to the whole editor every second.
    - The writing gauge stops its timer when its displayed rate reaches zero; its optional updates slow in Low Power Mode/thermal pressure. Replay requests 30 fps normally, 15 while saving power, and pauses on leaving the app. Selection autoscroll requests at most 60/30 fps; live Pencil rendering is untouched.
    - Automatic search indexing pauses between pages while the app is inactive, during writing (until a two-second pause), in Low Power Mode or under serious/critical thermal pressure. Deferred work resumes from notifications, keeps the latest page snapshots, and avoids rechecking unchanged notes. An explicit foreground search can still request recognition. Vision is told to prefer background processing.
    - Library study/progress results are cached per note and refreshed when the note/activity changes. Thumbnail caches now have memory budgets, replacing the unlimited page-background cache.
    - Automatic backups wait during Low Power Mode or overheating, then retry when maintenance is allowed; Back Up Now overrides this. Local autosaving continues normally. Backup jobs stop between files if iOS expires their background time, skip unchanged subject/divider metadata, and don't recopy a whole note just because its reconstructable search index changed.
    - Status: included in the verified 3.1.1 IPA; iOS compilation and simulator checks for power-state decisions/subject-order persistence passed (#40c). Actual battery measurements remain pending. No percentage improvement is claimed.
    - Device verification after the build: compare the previous and new builds with Instruments Energy/Power, CPU, Core Animation and File Activity at the same screen brightness, paper and workload. Check idle reading, continuous writing, a large library scan, speedrun, replay, leaving/reopening the app, Low Power Mode on/off and thermal transitions. Check countdown accuracy, saved study/AFK totals, search completion after deferral and backup recovery.

## Pages
15. ✅ **Auto-add pages:** writing on page n of n adds page n+1.
    - ✅ Bug: you couldn't write on the auto-added page ("it still thinks it's the border"). Fixed.
16. ✅ **Pages sidebar on the right, like Notability:** numbered, scrollable mini pages.
17. ✅ **The gap between pages is too big.** Now Notability-tight.
    - ✅ **No gap at all** between pages. Still a gap in the 5 Oct build (reported 6 Oct). Cause: with page breaks off, PDFKit keeps a fixed 10 pt margin round every page. Now page breaks stay on with zero margins.
17a. ✅ **Carry on writing from one page to the next** (still not working, reported 6 Oct) in a single stroke. The pen must keep going across the page border, like the eraser does.
17c. ✅ **Drag a lasso selection (or a text box / image) onto another page.** It used to stop at the page border, the same problem as writing across pages (6 Oct). Now a copy floats above the pages while you drag; let go and the page under its centre takes it (one Undo puts it back).
    - ✅ **Still can't drag things across pages** (13 Oct, build e2f16ab). Your words: "cant drag stuff across  pages".
      - Drag near the top or bottom of the screen and the pages scroll, so the next page comes to you. A lasso can reach over the border, and a selection on two pages moves together.
17b. ✅ **When a new page is auto-added, leave the notepad undisturbed.** The page is added in the background, with no reload, jump or flicker.
17d. ✅ **The note jumps to the top when your hand moves a certain way** (15 Oct, build 3.0.45). Your words: "for some reason it like teleports to the top when i move my hand in a way idk".
    - Cause (most likely): iPad scrolls to the top when the status bar (clock, battery) is tapped, so a hand brushing it sent the note back to page 1. That's now off for the pages. First Page in the page menu still works.
18. ✅ **Time spent working on each page.** Shown under each page in the pages sidebar and in the timer panel.
    - ✅ **Check it counts accurately, and it must not be wiped when you exit the note** (6 Oct). Saved every 20 seconds and on close; labels show seconds too, so short sessions no longer look like zero.
18b. ✅ **On the left of the top bar: a live timer of the time accumulated on the page you're on** (6 Oct). Green dot = counting now. Tap it for this page / today / all time.
    - ✅ **It looked like it only counted while the note was open and reset when you left and came back, or the next day (7 Oct).** A page's time must keep adding up for good, across closing the note, leaving the app and new days.
      - A note now reopens on the page you were last on. It used to reopen on page 1, so the timer showed page 1's time.
      - The timer shows which page it is counting ("P3").
      - Saving adds new time on top of what's already saved, instead of overwriting it, so closing and reopening quickly can't lose time.
    - ✅ **A red AFK timer next to it: how long you've been away** (13 Oct, build e2f16ab). Your words: "for the stopwatch on each page like it should also have a red afk timer of how long ive been afk".
      - Shows once nothing has happened for 30 seconds, counting from your last touch.
    - ✅ **A cumulative AFK tally** (16 Oct, build 3.0.48). Your words: "also time on note there should be a tally for how much time afk so cumulative time".
      - Tap the page timer: AFK on this page, in this note today, and in this note all time (red, under the study time). Also in Note Info.
      - AFK = the note open but not counted as studying: a break longer than a thinking pause (3 min, 5 on PDF pages) after its first 30 seconds, and the wait before you leave the note. Short pauses you carry on from count as studying, so study time + AFK = time the note was open.
      - Saved with the note, so it adds up for good, like the page times.
18c. ✅ **A strokes-per-minute meter at the top, with its log viewable** (13 Oct, build e2f16ab). Your words: "also include metering at the top for strokes per minute" and "have that logging and shit viewable too".
    - A small speedometer in the top bar: green with the needle left when slow, yellow mid, red right when flat out; scaled for joined-up writing (green under 15 a minute, red above 35). Tap it for today minute by minute, the last two weeks and records.
    - Asked: "is this shit lowk doing too much for a study app" – answered in chat.
    - ✅ **Per second, averaged** (13 Oct, build 955b5ba). Your words: "the strokes per minute thing like it should actually be per second if you get what i mean like averaged shit". A running average of the last few seconds, updated four times a second, shown as strokes a second (0.4/s).
    - Your words: "like it should be green at low with turn at the left then yellow at medium freq strokes with it at mid and at red with high it should be at the end", "ykwim the like meter", "ofc do it with the amount of strokes cursive writing takes".
18a. ✅ **Total study time = time you were actually engaging with the PDF/notes and writing**, worked out by an algorithm (not just "note open"). See it **per subject** too (6 Oct).
    - The algorithm:
      - Signals: Pencil strokes, touches, scrolling and zooming, and the Pencil hovering over the page.
      - The first 30 seconds after any signal count.
      - A longer pause counts only if you carry on afterwards: up to 3 minutes while writing, 5 minutes on PDF pages.
      - Leaving the note or switching apps stops the clock.
    - Where: Library → Study Calendar shows today, this week, this month and all time; a month heatmap; what you studied each day; and time per subject.
19. ✅ **Version history.** ••• menu → Version History. Saved every 15 minutes of work and on close, kept 30 days; restore, or restore as a separate note.
    - ✅ **A side pane to view version history** with its own button (the clock-arrow button in the top bar), not just a menu sheet (6 Oct).
    - ✅ **View an old version right in the pane**, page by page, without restoring it as a separate note. Keep both options: "Restore" (replace) and "Restore as Separate Note" (6 Oct). Tap a version and it shows read-only over the note, with Back to Current, Restore as Separate Note and Restore.
20. ✅ **Sped-up timeline replay of the work on a page.** It includes picking work back up later, e.g. left on Monday and picked up Tuesday, shown with the exact date and time to the minute.
    - Where: ••• menu → Replay This Page, or long-press a page in the sidebar → Replay Page.
    - ✅ **Replay needs dedicated buttons**, not hidden in a menu, and you can **swipe to see other pages' replays** (6 Oct).
      - Buttons: ▶ in the top bar, and a ▶ under every page in the pages sidebar.
      - In the replay: swipe the page, use the ‹ › arrows, or tap a page number.
    - ✅ **Replay the whole note** (13 Oct, build e2f16ab), every page in the order you wrote it. Your words: "should be able to replay whole file".
      - Hold the replay button (or More › Replay Whole Note, or the "Whole note" switch inside the replay): every page you wrote on, in the order you wrote them, moving on by itself.

## Maths
21. ✅ Convert handwriting to maths (first version).
22. ✅ That version wasn't good enough. **Use a real handwriting-to-LaTeX recognition pipeline**, researched from the leading open-source projects.
    - Chosen: **Texo / FormulaNet** (open source), converted to Core ML. It runs on the iPad, offline.
    - Shown with KaTeX typesetting.
23. ✅ It must recognise **integrals and trig notation** (and fractions, roots, powers, sums, etc.) and calculate or solve them.

## Search
20a. ✅ **Search, including handwriting search.** Handwriting is recognised in the background, so you can find notes by what you wrote, both in the library and inside a note (with matches highlighted).
    - ✅ "Where is the search?" (6 Oct). It's the 🔍 in the note's top bar (the centred title could cover it before; the bar no longer overlaps), and the search box at the top of the library.
    - Library: the search box finds notes by title, handwriting, typed text and PDF text. Each card shows the matching line and page. Tapping a card opens the note with the matches highlighted.
    - Inside a note: the 🔍 button in the top bar (or ⌘F with a keyboard) opens the search bar. It shows "x of n", has ↑/↓ to jump between matches and lists matching lines with page numbers.
    - Free and offline: Apple's on-device text recognition (Vision). Nothing leaves the iPad, with no API or account.

## Timer and ChatGPT
24. ✅ **A timer inside the note.** The ring pill in the top bar: countdown or stopwatch.
    - ✅ **The timer must not disappear when you exit a note or the app.** It keeps running and stays visible (6 Oct). There is one timer for the whole app: it keeps going when the app is closed, and shows as a chip in the library header.
    - ✅ **Laps in the stopwatch** (6 Oct). There's a 🏁 button while it runs; the fastest lap shows green and the slowest red.
    - ✅ **Set the countdown with a round dial** (13 Oct, build e2f16ab). Your words: "Also the countdown i cannot set a time i wanna set it shoul.d be like a centripetal slider and the minus button always goes down from 30 min not whatever the button is i clicked".
      - Drag the knob round: once round is an hour, keep going for up to 3 hours. − and + step from the time that's set; presets 5–60.
      - Bug: the minus button always counted down from 30 minutes, not from the time you'd picked.
24b. ✅ **Speedrun marks were wrong on Edexcel multiple choice** (13 Oct, build 955b5ba). Your words: "and the parsing isnt working properly like for edexcel mcqs of the physics, science shit idk work on it, have a look at real PPs and stuff".
    - Why: multiple-choice questions print only "(Total for Question 1 = 1 mark)", and the counter ignored totals whenever a paper also had part marks like "(2)", so every MCQ counted 0.
    - Now it goes question by question: a question's total fills in whatever its part marks don't show.
    - Checked on real June 2023 IAL papers: physics units 1, 2 and 4 (80, 80, 90), chemistry unit 1 (80), biology unit 1 (80), maths P1 and M1 (75 each) all add up to the total on their front page. Before, physics came to 57–75 and chemistry to 64. GitHub now reads these papers with the iPad's own PDF reader on every change.
    - (Superseded by 24c: pages with no marks aren't timed now.)
24a. ✅ **Speedrun mode: pages get vaulted at a marks-per-minute pace** (13 Oct, build e2f16ab). Your words: "Add a speedrun mode wherein i can like vault pages for an hour after some set amount of time has been set. for example like basically it should be capable of counting marks in a paper and i should be able to set it that its like this vault thing must be such that at a pace that i need to be doing the number of marks per minute that i set right e.g. could be 2 marks per minute each minute (Can turn off the vault by clicking on a unlock on the top bar)".
    - How: the ⚡ button in the top bar. Marks per page are read from the paper (change any with − / +); pick the pace and how long pages stay vaulted (default 1 hour). The top bar shows the time left on your page; the red unlock ends it.
    - Inkwell counts the marks on each page of the paper. You set a pace (e.g. 2 marks a minute). When a page's time is up at that pace, the page is vaulted: locked so you can't write on it, for an hour.
    - An unlock button in the top bar turns the vault off.
    - Your words: "like basically vaulting the pages ive done/am on counting the marks per page and so by that pacing like 4 marks on a page after 2 mins or whaytever my ratio is it gets vaulted".
24c. ✅ **Vault by the time spent on each page, not one countdown for the whole paper** (19 Oct; build 3.1.1). Your words: "vaulting should be based on how much time being spent on each page man not this bs system where its all counting down".
    - Each page with marks gets its own time: its marks at your pace (4 marks at 2 a minute = 2 minutes).
    - Only time spent on that page counts: its page timer (top left), from when the speedrun started. Time on other pages, AFK and time with the note closed don't use it up.
    - When a page has used up its time it vaults for your vault time, then opens again for good. The run ends when every timed page has had its time, or with the red unlock.
    - The top bar shows the page's own time left ("P3 01:42"), with ⏸ while it isn't counting. Pages with no marks aren't timed (add marks with + to time one).
25. ✅ **When the timer finishes, share the note to ChatGPT for marking.**
26. ✅ **Select something, then "Ask ChatGPT":**
    - It's shared to ChatGPT and **ChatGPT's response appears in a side pane**.
    - Where: lasso something → **Ask ChatGPT** in the selection bar, or the speech-bubble button in the top bar (sends the current page).
    - **No API key and no OpenAI API model.** It just uses ChatGPT: a chatgpt.com side pane plus "send to ChatGPT app".
27. ℹ️ **Get Codex on the iPad.** Codex CLI via iSH: iSH can't run Codex CLI (it emulates 32-bit Linux) and apps can't call each other.
    - **Get Codex on the iPad instead:** it's built into the **ChatGPT app** (iPhone/iPad, since May 2026; preview on all plans, including free).
    - Connect GitHub and it can work on `bond-anant32/inkwell` in the cloud. Every push rebuilds the .ipa.
    - It can also remote-control Codex running on a computer.
    - "How to get Codex?" asked again on 6 Oct; steps given in chat.
    - ✅ **Terminal method (real Codex CLI, from the iPad):** GitHub Codespaces in Safari. The repo has a `.devcontainer` that installs Codex CLI automatically, plus an `AGENTS.md` briefing. Sign in with `codex login --device-auth`. Free: 120 core-hours a month, about 60 hours on the 2-core machine.

## Note info
20b. ✅ **Info button** showing when the note was created and last modified (6 Oct).
    - In a note: tap the title (ⓘ). It shows created, last modified, pages, subject and study time. You can rename it there too.
    - In the library: long-press a note → Info.

20c. ✅ **Auto-delete a new note you left untouched** – no writing, nothing changed. **Only for notes you create, never imported ones** (6 Oct).

20d. ✅ **Tag a note from the top bar: CW, Exercises, HW, Notes, Worksheets** (13 Oct, build e2f16ab). Your words: "also in the top bar i should be able to tag each note as CW, exercises (for which i should be able to input book page and exact questions and exercise), HW, Notes, worksheets".
    - The tag button next to the note's title; the tag shows on cards, lists and Info.
    - Exercises also take the book page, the exercise and the exact questions.

## Library: subjects and dividers
28. ✅ **Subjects and dividers exactly like Notability.**
29. ✅ **Drag and drop subjects into dividers.** Long-press a subject and drop it on a divider tab; drop it on "Subjects" to take it out again. Notes drop onto subjects.
30. ✅ **The "create subject / divider" button goes at the top right**, above the subjects and dividers ("+ New" next to the Inkwell logo).
31. ✅ **Not the default Apple UI – be creative.** Library redesigned: dark ink sidebar with notebook-style subjects and binder-tab dividers, a warm paper desk, notebook cards with subject-coloured spines, serif titles, floating New Note button.

31b. ✅ **Subjects inside dividers keep their own folder name** (10 Oct, build d0c6231). Your words: "Also like the folders after nesting the subjects in the divider and shit shouldnt have the name of the host folder as the name."
    - A backup's folders now come in as Chemistry › AS › U1 PP. It used to make a subject called "AS – U1 PP" inside Chemistry.
    - Subjects already imported that way are split up automatically into nested dividers (only ones holding imported notes).
31c. ✅ **Dividers inside dividers** (10 Oct, build d0c6231). Your words: "Also dividers should be able to be inside dividers."
    - Drag a divider by its tab onto another divider. Or use its ••• menu: New Divider Inside, Move Into…
    - Drop it on "Subjects" to take it back to the top level.
    - Deleting a divider keeps what's in it; its subjects and dividers move up one level.
    - Counts and "last touched" include everything inside.
31d. ✅ **Favourites at the top of a subject** (13 Oct, build e2f16ab). Your words: "and favourited should be at the top of that subject".
    - In every subject; not in search results.
    - ✅ **Don't pin favourites in All Notes** (22 Oct; build 3.1.1). All Notes now follows the selected sort without moving favourites to the top. Favourites stay pinned inside individual subjects.
31e. ✅ **A ring on each note showing how much of it you've done** (13 Oct, build e2f16ab). Your words: "also on the page of the subjects there should be a like circle showing what percentage of the pages ive touched and there should be indication if something is not changed yet/ not much drawing footprint on it (indicate i havent solved much yet)" and "esp if new".
    - The ring counts pages with writing on them. Labels: New (just arrived, untouched), Not started, Barely started (under a quarter). Tap the ring, or use the ✓ in the note's top bar or the card's menu, to mark it complete: full and green.
    - Your words: "the ring will be green if marked as complete and full, and there should be option to mark as complete, seamless".
31a. ✅ **"Last touched" date beside every subject and divider**, plus **a calendar** of your study days and what you worked on (6 Oct). Library sidebar → Study Calendar.

31f. ✅ **Create topical question documents from multiple past papers** (21 Oct; build 3.1.1). Your words: "make it possible to make topical questions from multiple past papers like i should be able to in the subject click a button and go into past papers and select questions i want that should be added in a new document".
    - Each subject has a **Topical Questions** button. Browse its imported papers (or all subjects), select questions across papers, preview and adjust crops, then review, reorder or remove selections.
    - Edexcel whole questions are detected from their printed question numbers and totals, including questions spanning pages. Scans and other layouts have a manual first/last page and crop picker.
    - Create a named, writable A4 document in the starting subject and open it immediately. Each question keeps its source paper/page label; optional blank working pages go after each question. The original papers are untouched, and Inkwell ink/answers aren't copied.
    - No paid services or network needed. Simulator regression checks for question boundaries, continuation pages, cross-paper ordering, working pages, missing sources, invalid crops and rotated scans passed, as did iOS compilation in the private repository (#40c). Physical iPad UI/device checks remain pending.

31g. ✅ **Properly order subjects inside dividers** (22 Oct; build 3.1.1). Your words: "should be able to properly oirder subjects inside dividers".
    - Divider menu > **Reorder Subjects** opens a list with drag handles. The order is saved immediately and survives reopening the app.
    - Drop one subject onto another to insert it immediately above that subject, including when moving between dividers. Drop on a divider's tab to append to its subjects.
    - A subject's long-press menu and accessibility actions also offer **Move Up / Move Down**. Other dividers keep their own order. Included in the verified 3.1.1 IPA; simulator checks passed (#40c).

31h. 🔨 **Index past-paper questions by module and multiple topics** (23 Oct). Your words: "topics should be classified" and "say a question has 2 topics then it should be a part of both topics". Mechanics 2 examples: centres of mass and statics of rigid bodies. Discover/store the module's topic list, classify each question against it, browse matching questions across papers and keep corrections. Research an accurate, fast LLM option with less than 1 GB RAM and low CPU/GPU use on the iPad. If local inference cannot meet that, you proposed a terminal/Codex bridge rather than a paid OpenAI API.
    - Latest steering: "goorm shutdown actually ... find out a way i can run a terminal on ipad that can interface with codex so that inkwell can get to codex basically". Goorm is no longer a deployment target. Research iPad-only terminal hosting first; no user VM address is required for that route.
    - Superseding direction: "is it possible for you to make your own lightweight shadow terminal in app that can interface with codex" / "or use an open source one". Prefer an embedded component inside Inkwell. Public Litter source confirms an in-process Codex runtime (`codex_app_server::in_process`) and iOS process-execution hooks; a terminal renderer alone (e.g. SwiftTerm) does not supply Codex execution. Investigate a minimal native Codex build with shell/plugins disabled, using ChatGPT sign-in and remote inference. Native integration now builds and its simulator runtime checks pass; physical-iPad sign-in/classification and memory use still need device validation. The external Python/loopback bridge remains an experimental fallback prototype, not the selected final architecture.
    - Researched current official Codex non-interactive/authentication docs, Hugging Face's SmolLM2 model card, Arm's mobile benchmark and Pearson's current IAL maths specification. Small local models have no demonstrated accuracy for this classifier or proven iPad memory/power figures. Do not promise the 1 GB/latency target without measurements. M2's five main topic areas come from Pearson's 2018 specification, issue 3.
    - Experimental iPad-only candidate: [iSH-AOK ARM64 beta](https://testflight.apple.com/join/X1flyiqE) plus the Linux ARM64 Codex binary and a loopback HTTP bridge. [Its documentation](https://github.com/emkey1/ish-AOK) describes ARM64 guests and Shortcuts support; actual Codex login, operation, memory and Inkwell round-trip on the user's iPad are not yet verified. Standard iSH's i386 environment and a-Shell's WASM restrictions do not establish support for the current CLI. iPadOS background suspension remains a limit; keep the terminal visible during long jobs, or validate a one-shot Shortcuts path.
    - Implemented: persisted module catalog and per-paper question cache, many-to-many tags, lightweight local suggestions explicitly marked for review, and a bounded remote/loopback classifier client. No model is loaded on the iPad; no OpenAI API key is embedded. The native build and simulator checks pass; actual iPad account/classification and resource measurements remain pending.
    - Native proof: `NativeCodex/` wraps Apache-licensed upstream Codex's in-process server behind three C functions, with ChatGPT-only authentication and shell/plugins/subagents disabled. The dedicated `native-codex.yml` workflow pins upstream revision `be2951ea34f0d295ed0becf97079f92fa5f6950e` and attempts iPad/simulator static libraries before integrating them into Inkwell. The iPad/simulator compiler proof passed on 23 Oct. Updated runtime startup, account-read, command rejection, shutdown under queue pressure and restart passed on 25 Oct. Released and anonymously checksum-verified the native integration in 3.1.4 (1004). Physical-iPad sign-in/classification and memory measurements remain pending.
    - 25 Oct steering: "well make those changes and make github work." Implemented the Swift native client and in-app ChatGPT sign-in sheet, selected native classification by default, kept the terminal bridge as an explicit optional connection, and added bounded request/response handling, strict catalog validation, cancellation, background shutdown and a short idle shutdown. Index loading/rendering now honours cancellation and cannot overwrite a newer saved index. Rust shutdown uses a separate signal so a full request queue cannot prevent stopping; only account and classification methods are accepted.
    - The IPA workflow depends on the pinned native component, checks its digest/source key, links the static XCFramework and bundles license notices. Compilation is cached separately from verification: native simulator startup, account-read, command rejection, shutdown under queue pressure and restart must always pass before publication. Fixed the standalone smoke harness to load UIKit before Rust reads UIDevice. [The native smoke and IPA build passed](https://github.com/SmartB3Con/inkwell/actions/runs/40141929091). [Complete iOS 16 Swift type checking and simulator regressions passed](https://github.com/SmartB3Con/inkwell/actions/runs/40142428303), covering multiple topic tags, manual corrections, malformed assignments, foreign diagrams and old metadata.
    - Bridge protocol checks pass on GitHub. Windows localhost restrictions make local socket checks unreliable. Published 3.1.4 (1004) to the approved SideStore Gist and verified the anonymous manifest, icon and entire IPA against the private release SHA-256. Final UI review found that empty module catalogs could not be saved for topic discovery; fixed in `831d166`. Nonempty classifier output is still required; saving a module draft can now omit topics. Its final cached rebuild passed and 3.1.6 (1006) was published to the same approved Gist; the public manifest and full IPA were verified anonymously. The IPA matches the local/private-release SHA-256 `25e1e2a418a92e78cfa4ad56e0864bb32e9488725ae3d540f5d6588acde772c3` (98,923,344 bytes).



## Getting files in and out
32. ✅ Import notes (PDF, images, .inkwell) and share notes (PDF, images, .inkwell).
32b. ✅ **Import my notes from Notability** (6 Oct).
    - Library → Import → Import from Notability.
    - Notability backs up or exports as PDF; Inkwell imports the whole folder. Folders become subjects (and dividers). Names and dates are kept.
    - The handwriting is read with Vision so search finds it.
    - Notability's own .note files can be imported too (32c).
32c. ✅ **Import Notability's own .note files (the "NTB" backup format), e.g. from a Dropbox backup** (7 Oct, build 7fe6b2b). Dropbox shows up in the Files picker once the Dropbox app is installed.
    - Library → Import → Import from Notability → choose the backup folder. Or pick single .note files, or open one from Dropbox / Files with Inkwell.
    - Your words: "make sure the current file on the app overwrites any other files and make sure theres no problems of same file names if in different folders and also for the folders and dividers they should be auto imported like so just follow the same nesting rules" (7 Oct).
    - The newest copy of a note wins. Notability can leave older backup copies; Inkwell matches them by the note's own Notability id and keeps only the newest.
    - Importing again updates a note that changed in Notability. The old state stays in Version History. Notes that haven't changed are skipped.
    - Two notes with the same name in different folders stay two separate notes.
    - Folders become subjects and dividers with the same nesting rules as 32b.
    - Handwriting comes over as real ink you can erase, move and keep writing with. Paper, PDF pages, pictures and text boxes come over too.
    - Not brought over (Inkwell doesn't have them): typed maths, sticky notes, audio recordings.
    - .ntb files are read too now (32d).
    - Checked automatically on GitHub: sample notes are read in the iOS simulator, and hundreds of damaged copies are read to make sure a bad file can't crash Inkwell.
    - If you move a note to another subject in Notability, importing again updates its pages but leaves it where it is in Inkwell.
32d. ✅ **Read Notability's .ntb files too** (8 Oct, build 59e2c7e). Your words: "and why werent we able to read ntb files?? why cant we iddnt you use an opensource library and shit".
    - Why it wasn't there: .ntb is Notability 16's newer format. In its backups it usually sits next to a .note of the same note, which Inkwell already read, so .note came first.
    - The open-source project that decoded the format (sempere, GPL) is written for its own app, so its code can't be dropped in. Inkwell has its own reader of the layout they documented, in Services/NotabilityBundle.swift.
    - Now: folder import, Restore and single files read .ntb.
      - A .note next to it is still preferred (it holds more).
      - An .ntb whose .note is in another folder is matched by the moment the note was made.
    - What comes over: ink (pen, highlighter, pieces split by the eraser), erased strokes stay erased, shape-tool lines, paper style, PDF pages, pictures.
    - Not yet: shapes other than lines, typed text in an .ntb.
    - Checked on GitHub with a made-up .ntb (tools/notability-test/make_bundle.py) and sempere's sample, plus hundreds of damaged copies.
32e. ✅ **Import Word documents** (8 Oct, build 59e2c7e; not tried on the iPad yet). Your words: "add support for docx".
    - .docx and .doc become notes of PDF pages to write on, like in Notability. Library › Import, or "Open in Inkwell" from Files, Dropbox or Mail.
    - Free and offline: iOS's own document viewer lays the document out, and it's printed onto US Letter pages.
32f. ✅ **Dates of imported notes are wrong** (10 Oct, build d0c6231). Your words: "Thing is the like last date modified is all fucked up now after importing.. what can be done about that? Also i mean the ones that say note 2 october 2026 you can ddef bring to the front".
    - Why: Notability's own "modified" date can be stamped onto lots of old notes at once (an update or a sync rewrites them). In a backup, a file's date can also be when it was downloaded.
    - Now:
      - Six or more notes "changed" seconds apart, although they were made weeks apart, are spotted. For those, the time of the newest ink in the note's .ntb is used (Notability records when every stroke was written), or else the day the note was made.
      - A note is never dated before the date in a title like "Note 2 October 2026", so those come to the front.
      - Backup PDFs that were only just downloaded use the date stamped inside the PDF.
      - Sorting by Date Modified breaks ties by Date Created.
    - Notes already imported are fixed when the app opens, if you haven't changed them in Inkwell.
    - For the best dates, run Restore or Import from Notability on the same backup again. It reads the ink times and puts the dates right ("Put right the dates of N notes").
    - ✅ **Sort by the date in the title, newest first** (16 Oct, build 3.0.48). Your words: "yeah so are you even doing the sorting thing like it should be able to be sorted by newest first like based on the title which says the date".
      - Library › Sort (↑↓) › **Date in Title**. It reads the date anywhere in a title: "Note 2 October 2026", "CW 2 Oct", "Oct 2, 2026", "2/10/26", "2026-10-02", or a session like "June 2019".
      - Without a year, the year nearest to when the note was made. Notes with no date in the title go by the day they were made. Favourites stay on top.
      - The sort you pick is remembered. Title sort now puts "Note 2" before "Note 10".
32g. ✅ **Past papers file themselves by module code** (10 Oct, build d0c6231). Your words: "also if a past paper says  say WMA11/01 like ok basically for all math further math chemistry and physics modules i want it to be able to recognise the module and then put it into that unit Past papers so like for chem if i have wch11 written on the first page it should put it on chemistry AS u1 PP Like automatically" and "file names will not have that no".
    - Pearson Edexcel IAL codes: maths (WMA11–14 P1–P4, WMA01/02 C12/C34, WME01–03, WST01–03, WDM11), further maths (WFM01–03), chemistry (WCH11–16 and WCH01–06), physics (WPH…) and biology (WBI…).
    - It goes in your subject for that unit's past papers if you have one (e.g. "U1 PP" in Chemistry, or Chem › AS › "Unit 1 past papers"). Otherwise it makes one: Chemistry › AS U1 PP.
    - The import sheet says what it found ("Filed by the WCH11 on the first page"), and you can change it there.
    - Checked on GitHub in the iOS simulator: codes in text, handwritten-style "wma 11", misread letters (WCHI1), a printed PDF and a scanned page; the right subject among look-alikes.
    - The code is read from the first page itself (printed text, or handwriting/scans read on the iPad), not the file name.
32h. ✅ **After importing a file: ask which subject it goes in, with an Open Note button** (10 Oct, build d0c6231). Your words: "Also when i import a file into inkwell it should give me the prompt of which subject and shit to put it into and be able to click open note".
    - After Import, Open in Inkwell, share, paste, drag-and-drop or photos: a sheet lists what came in. Each has a subject menu (every subject by where it is, or New Subject…) and Open Note.
    - With a note open, the new one opens straight away and a banner says where it went.
32i. ✅ **Show where each note was imported from** (13 Oct, build e2f16ab). Your words: "also if its possible add indication of where file was imported from".
    - On cards ("Dropbox", "iCloud Drive", "Another app"…), and the full folder path and file name in Info.
33. ✅ **Share to Inkwell from other apps**, in the installed app.
34. ℹ️ **Inkwell in the main share-sheet row, "first", not just under More.**
    - iOS doesn't let apps choose their position.
    - You pin it yourself: share sheet → More → Edit → + Inkwell → drag it to the top.
35. ✅ **After sharing into Inkwell: open the note and show a confirmation**, like Notability.

## Keeping your notes safe
32a. ✅ **Your notes must survive app updates and moving to another iPad** (6 Oct). There must be a way to preserve them.
    - Updates installed over the top keep your notes. Never delete the app to update it.
    - Settings → Keep Your Notes Safe:
      - Choose a backup folder in iCloud Drive. Notes are copied there automatically.
      - Back Up Now.
      - Restore from a Backup (use this on a new iPad).
      - Export Everything (.zip).
    - Notes also show in the Files app under On My iPad › Inkwell.
    - The build number (commit) shows in Settings and Note Info, so you can check which build you have.
    - ✅ **Restore from Dropbox failed** (8 Oct, fixed in build b1bc380). Your words: "i cant restore from my dropbox backup idk what the problem is it says that folder doesnt contain an inkwell backup choose the inkwell backup folder or the folder its in?? Its named inkwell backup.. and a notability folder inside that".
      - The folder held Notability's backup, and Restore only knew Inkwell's own backup.
      - Restore now also brings over Notability notes found in the folder (same rules as 32c), and finds an Inkwell backup up to two folders down.
      - It reads Dropbox / iCloud Drive folders the way Apple says to, so they download first.
      - When there's nothing to restore, it says what's in the folder.

## Installing it as a real app
36. ✅ **Home-screen app, for free.** GitHub builds the .ipa (current private repo `SmartB3Con/inkwell`; original `bond-anant32/inkwell` preserved) and you install it with SideStore, AltStore or Sideloadly.
37. ✅ "Go ahead with the GitHub thing" / "push it to GitHub for me" – done.
38. ✅ **Export Inkwell.ipa from inside Swift Playgrounds** (Riley Testut's method) – in Settings.
39. ✅ **SideStore setup** guide (`SIDESTORE-SETUP.md`). It keeps the app alive with no PC after setup.
40. ℹ️ Free sideloading means Developer Mode stays on and SideStore refreshes every 7 days.
40b. ✅ **Updating without the cable** (8 Oct). Your words: "is there a way to seamlessly push updates from my laptop only instead of me having to delete the file in my ipad while connected with a cable using apple devices app and then addd the updated file".
    - Works now: the new Inkwell.ipa lands in Desktop\Inkwell, which OneDrive syncs. On the iPad: SideStore › My Apps › + › Browse › OneDrive › Desktop › Inkwell › Inkwell.ipa. It installs over the old one and keeps your notes. No cable, nothing to delete.
    - One-tap updates in SideStore (an "Update" button) need a SideStore source: a link to a small list and the .ipa. Anyone with the link can download the app file (the code stays private).
    - Asked (10 Oct): "also is it possible to put the source on a link that requires authentication so that doing update is seamless jus 1 button". SideStore can't sign in to a link, so the closest is a secret link (long, unguessable, not listed anywhere).
    - ✅ **One-tap updates set up** (14 Oct, build 3.0.43). You asked "how to do one tap updates", then said "yes".
      - The source is a secret GitHub Gist (link in SIDESTORE-SETUP.md). Every build is numbered (now 3.1.<run>, previously 3.0.<build>) so SideStore sees it as newer, and each build is published there with tools/publish-update.py.
      - From now on every build I send you also goes to the source, so the Update button appears by itself.
      - You: SideStore › Sources › + › paste the link, once. Then My Apps › Update.
    - ✅ **Resume Gist updates** (23 Oct). Your words: "publish to github gists so i can update it". You explicitly approved creating a secret `SmartB3Con` Gist containing `Inkwell.ipa`, `icon.png`, `source.json` and `README.md`; the earlier approval-review block is resolved. Published **3.1.1 (1001)** to [the replacement SideStore source](https://gist.githubusercontent.com/SmartB3Con/2e3db10bb675dc614b18160b52364d4f/raw/source.json). Verified the manifest, icon and entire IPA without authentication; the IPA's size and SHA-256 match the local verified build. `tools/update-source.json` and `SIDESTORE-SETUP.md` now use this source. Replace the old source once; future verified builds from the release helper publish here automatically. The previous `bond-anant32` Gist remains unchanged.
    - ✅ **Native Codex/topic-index release** (25 Oct): **3.1.6 (1006)** is built and published to that same approved source. In-app ChatGPT sign-in UI, native runtime, multi-topic browsing and module discovery are included. Native startup/account-read/command rejection/shutdown/restart and full Swift/simulator checks pass. Anonymous manifest and complete IPA checksum match the private build. Physical-iPad login/classification accuracy, RAM and battery still require device validation.
40c. ✅ **GitHub's free build allowance ran out** (19 Oct; private-account build 3.1.1 downloaded 23 Oct). Your words: "ive used up all github actions i think".
    - Right: about 213 Mac minutes this month, which GitHub counts 10× (2,130 of the 2,000 free minutes for a private repo). Old builds' app files also filled 1.9 GB of the 500 MB free storage, which is what stopped build 50 (it compiled, then couldn't save the app).
    - Fixed: builds only run when the app itself changes (not for notes like this file), a newer push cancels an older build, and the app goes on one "Latest build" release that each build replaces, instead of a new 50 MB copy kept for a month.
    - Initially chose to **wait for the monthly reset** and keep the repo private. On 22 Oct you authorised making the repo public, compiling the pending changes and updating the existing Gist. **Superseded on 23 Oct:** create a new private repository under the different account you signed into and build the IPA there.
    - Current instruction (23 Oct): "oh yeah i signed into a different account i want you to take this codebase, push it to gh in a private repo and buildd the ipa there ig". Explicitly approved again in this chat on 23 Oct: upload the current code to `SmartB3Con/inkwell` and run GitHub Actions. Preserve the old repository and Gist. The release checkout is `C:\Users\world\AppData\Local\Temp\inkwell-release-h00jcnca` because this workspace's Git metadata is read-only. Its target is verified private; the prepared commit `79ed11c` was pushed successfully.
    - [IPA build 1 succeeded](https://github.com/SmartB3Con/inkwell/actions/runs/39971222305) for `fba9827`. That release contains the app snapshot from `fba9827`; later topic/Codex changes in the workspace are not part of its IPA. Downloaded **3.1.1 (build 1001)** to Desktop\Inkwell\Inkwell.ipa and verified the release SHA-256, ZIP contents, executable, app version and unchanged bundle identifier. [Simulator checks passed](https://github.com/SmartB3Con/inkwell/actions/runs/39973556520) on `79ed11c`, whose app/check sources match the released app.
    - Codex runs `tools/release-update.ps1` directly: detect the account actually signed into `gh`; create a private repository when needed; enforce private visibility; push the prepared checkout; watch the build and simulator checks; download and verify the matching IPA; save it as Desktop\Inkwell\Inkwell.ipa; publish it to the configured `SmartB3Con` SideStore Gist. Never change the old repo or publish to the old Gist. The helper now handles an empty run list correctly on Windows PowerShell and explicitly starts workflows excluded by docs/tools-only push filters, instead of watching a null run ID. PowerShell syntax validation passes. The workflow uses version 3.1.<run> and a build-number offset so a new repository's first build is newer than existing 3.0 updates.
    - 25 Oct connection diagnosis: this session cannot resolve `api.github.com` (DNS error 11001), and even localhost socket connections are denied (Windows error 10013). This is a session network restriction rather than a repository-name or Swift compile error. The GitHub connector is not installed/connected here. The release helper now stops on the DNS failure before attempting to replace the existing sign-in, while respecting an explicitly configured HTTP proxy. Host-wide network/security settings were not changed; authenticated GitHub access is still required to push/build/publish the new implementation.
    - 25 Oct resumed: authenticated GitHub access works with the approved network permission. Pushed native integration/topic browser commit `a22f38b` and its documentation follow-up `50a849a` to private `SmartB3Con/inkwell`. Removed duplicated topic-index revision declarations in `fa0b6dc`; [that full native/app build](https://github.com/SmartB3Con/inkwell/actions/runs/40140509287) compiled both native targets, then exposed the standalone harness UIKit-loading failure. The UIKit fix passed the real native runtime smoke test and full IPA build in run 40141929091. [Simulator checks passed](https://github.com/SmartB3Con/inkwell/actions/runs/40140535731) for the same commit; earlier runs were superseded. The initial native compiler proof [passed on 23 Oct](https://github.com/SmartB3Con/inkwell/actions/runs/39989779970). Bridge protocol checks passed on GitHub; this Windows session's socket restrictions can interrupt their local HTTP requests. Superseded by the verified native integration release 3.1.6 (1006), app commit `831d166`; the current local IPA matches GitHub release SHA-256 `25e1e2a418a92e78cfa4ad56e0864bb32e9488725ae3d540f5d6588acde772c3` (98,923,344 bytes). [Final native/IPA build passed](https://github.com/SmartB3Con/inkwell/actions/runs/40143333682) and [complete Swift/simulator checks passed](https://github.com/SmartB3Con/inkwell/actions/runs/40143332163). The release helper now waits 15 seconds for push-triggered runs before dispatching a missing workflow, preventing duplicate builds caused by GitHub indexing delays.

    - Failure reporting now names the failed command; failed build/check runs save their summary, annotations and failed-step logs to `GitHub-build-failure.log`, showing compiler or allowance errors and keeping the existing IPA. Per #41a, Codex must execute subsequent commands itself; do not ask you to rerun the helper.
    - Build 50 (per-page speedrun, 24c) already compiled fine; only saving the app file failed.
    - ℹ️ **Asked whether the repo can be unlisted to use Actions** (22 Oct). GitHub has no unlisted repository setting. Standard GitHub-hosted Actions runners are free for public repos. The public-repo choice was superseded by the new private-repo instruction on 23 Oct. The old SideStore Gist remains unchanged.
40a. ℹ️ **Selling it on the App Store for about $5/year** (asked, not started).
    - Blockers:
      - The ChatGPT web-view pane (OpenAI's terms and App Review rule 5.2.2).
      - Notability look-alike risk (rule 4.1, copycats).
      - Check the maths model's licence for commercial use.
      - "Inkwell" may already be taken.
    - Costs: $99/yr developer fee; Apple keeps 15% (small business rate). That leaves about $4.25 per subscriber per year.
    - The hard part is marketing, not code.

## How to work with me
41. ✅ **Keep all your instructions in this document, always**, and update it before every context compaction.
41a. ✅ **Handle commands myself** (23 Oct). Your words: "nah you need to do it all yourself never ask me to execute a command". Run the repository, GitHub and build commands directly; never hand terminal commands back to you to execute. If access is blocked, state the exact blocker and continue any independent work.
41b. ✅ **Carry approvals forward** (23 Oct). Your words: "Yes never be like this ever again". Routine Inkwell GitHub builds and SideStore Gist publication are authorised; perform the necessary steps directly and do not ask to reconfirm the same action.
42. ✅ **Codex improves the design in parallel** (10 Oct, build d0c6231). Your words: "also ask codex on 6.1 sol high effort to improve the design and shit in parallel+". Codex (gpt-6.1-sol, high effort) works on its own copy of the code (branch codex-design); its changes are checked and merged in.
    - Codex's design pass: one indigo / warm-paper theme with proper dark mode, softer cards and shadows, larger touch targets (44 pt), calmer animations, and roomier toolbars, panels, timer, calendar and settings. Behaviour unchanged.
    - It built cleanly on GitHub and was merged into main.

## Specification topic catalogs (25 Oct)
43. ✅ **Supply specification-based classification for FP1, FP2, FP3, M2, Physics Units 4–6 and Chemistry Units 4–6.** Your words: "do it for specifications fp1 fp2 fp3 m2 physics u4 u5 u6 chemistry u4 u5 u6" and "So basically you ask codex to make it by topic".
    - Implemented all ten Pearson Edexcel IAL 2018 catalogs using the official maths issue 3, physics issue 3 and chemistry issue 1 specification PDFs. See `SPECIFICATION-TOPICS.md` for source links, unit codes and tag counts. Unit 6 includes practical skills plus experiment-context tags; a question can belong to both.
    - Known paper codes load the supplied catalog. All ten can be selected in Module & Topics. Existing custom catalogs are preserved; empty supported catalogs load the supplied list. Older science codes are not silently mapped to 2018 content.
    - Codex receives the fixed list with short topic scopes and section references and returns all assessed topic IDs. Prompt instructions distinguish assessed skills from incidental keywords. Supplied catalog metadata is kept after classification; unsupported modules still require a reviewed draft or custom list.
    - Shipped in **3.1.7 (1007)**, app commit `8e5bf50`. [Native/IPA build passed](https://github.com/SmartB3Con/inkwell/actions/runs/40181101753), including native startup/account-read/command rejection/shutdown/restart; [full Swift/simulator checks passed](https://github.com/SmartB3Con/inkwell/actions/runs/40181101703). Published to the existing approved SideStore Gist. Local IPA SHA-256 matches the private release: `ea619b651be1743a0debbc3ce9b07eeae15718131197ce1cba568ef3d6c97750`, 98,952,454 bytes. The public manifest, icon and complete IPA were verified without authentication; the downloaded IPA matches that SHA-256. Real-model classification accuracy and physical-iPad sign-in/RAM remain device checks; do not claim those are measured.

## Classifier controls and daily time (9 Nov)
44. ✅ **Show what Codex says while classification is loading.** Stream public commentary into a bounded live-updates panel with connection/completion/failure status, preserving the final structured result separately. UI refreshes are coalesced; no reasoning events are displayed. Included in the verified 3.1.9 build; authenticated on-device streaming remains a device check.
45. ✅ **Let me select the Codex model and toggle Fast mode.** Discover image-capable models using the pinned app-server's `model/list`; persist the selection; send the exact model and advertised Fast service tier on classification requests. Unsupported selections produce an error rather than silently changing models. Model access and Fast usage remain subject to the ChatGPT account. Native model-discovery smoke check and full iOS compilation passed; live account/model access remains a device check.
46. ✅ **Read the specification and classify based on it.** Download/cache the official PDFs for the ten supplied IAL modules, extract their actual module pages (including practical context for Unit 6), and attach the text with source URL and PDF page numbers. Require Codex to consult it before mapping assessed outcomes to the fixed topic IDs. Failed downloads stop classification and keep saved tags. Custom/unsupported modules without supplied excerpts are not claimed to have been verified against a PDF. Build and all ten source-section checks passed; real-model classification accuracy remains a device check.
47. ✅ **Check the accuracy of the daily time total.** Found and fixed attribution of entire intervals to their ending day: study and AFK now split at local midnights, including confirmed reading pauses and 23/25-hour DST days. Closing/reopening waits for queued saves; stale save callbacks cannot replace newer totals. The calendar's Today card refreshes at midnight. Added targeted regression checks for midnight, DST, rapid saves and reopening alongside existing engagement/AFK checks. All targeted timing regressions and the final IPA build passed. A tracker/save/reopen integration check also confirms 60 seconds are saved on each side of midnight. Historical day allocations cannot be reconstructed from old aggregate data.


    - Released **3.1.9 (1009)**, app commit `227385d`. [Final native/IPA build passed](https://github.com/SmartB3Con/inkwell/actions/runs/42654932203); [complete iOS 16 type check and simulator regressions passed](https://github.com/SmartB3Con/inkwell/actions/runs/42654932195). Existing bridge regressions passed (10 checks). Published to the same approved SmartB3Con SideStore Gist. Local IPA and complete anonymous public download both match the GitHub release SHA-256 `f40c20812d3d87f9bf8093cc2c5679813479c4618d82ccbb5928710fc0234244` (98,996,059 bytes); exact public manifest and icon verified. The old temporary Git checkout had incomplete metadata, so the current writable release checkout is `C:\Users\world\AppData\Local\Temp\inkwell-release-20261109`. No owner iPad activity files were available to inspect; the timing check verifies counter/storage logic.

## PC companion (10 Nov)
48. ✅ **A button sends the open note to a program on this PC; opening that program shows the note.** Same-Wi-Fi connection confirmed by the owner. Implemented Send to PC in the note toolbar/share menu, paired connection with a single-use code, complete rendered PDF snapshots including ink/images/text, and a Windows viewer with a saved note inbox, page navigation and reopening the latest received note. Re-sending a note updates its copy. No cloud relay or paid service. Six real HTTP/storage regression checks pass; viewer rendering, navigation and link-box UI verified. Installed desktop/Start menu shortcuts. Complete iOS compilation/regressions passed and IPA 3.1.10 (1010) is published. Owner declined a new firewall rule: no firewall or network-profile changes were made. Existing enabled Python viewer TCP permissions already cover the current Wi-Fi; receiver responds on localhost and 192.168.1.185.
49. ✅ **Paste a link into a box on this PC and send it to an accessible section in the iPad app.** Implemented the PC link box and PC & Links → Links from PC, accessible from library and settings. Only HTTP(S) links; nothing opens automatically. Links persist on PC and cache on iPad, refresh on opening/manual refresh and every ten seconds while the screen is visible and active. No background polling. Link protocol/persistence checks pass; physical iPad transfer remains a device check.
50. ✅ **Keep the PC program lightweight and in the system tray beside the clock.** Owner explicitly clarified “widget drawer” means the system tray. Added a native Windows tray icon/menu using the standard library, startup hidden to tray, close/minimize-to-tray, explicit Quit, lazy PDF rendering imports, release of open PDF/image buffers when hidden, and event-driven UI updates without an idle UI timer. Native tray startup/shutdown checks and the six transfer regressions passed. Installed and verified close-to-tray: the viewer window disappears while the receiver remains reachable. Measured warm hidden idle use: 45.4 MiB working set, 22.7 MiB private memory, and 0.03 CPU seconds over 107.1 seconds. These are local observations, not a fixed resource limit for every note. No automatic Windows-login startup entry is added.


    - Released **3.1.10 (1010)**. [Intel IPA packaging and provenance gate passed](https://github.com/SmartB3Con/inkwell/actions/runs/42858791022), from build commit `de16ac4`; its app/project/native/harness trees are verified identical to app commit `543341d`. [Complete iOS 16 type checking and simulator regressions passed](https://github.com/SmartB3Con/inkwell/actions/runs/42851532712), including private-address validation. Native startup/account/model discovery/command rejection/shutdown/restart passed in job `129964127003` (run `42851532794`, attempt 2). Six desktop HTTP/PDF/storage checks and native tray start/stop passed locally; GUI rendering, next-page navigation, link entry, saved link persistence and close-to-tray were verified. Physical iPad-to-PC pairing/transfer remains a device check.
    - GitHub's ARM runner allocation failed once and repeatedly queued packaging. The explicit `build-ipa-verified.yml` fallback requires exact source/resource/project/harness equality with the passed checks, successful native smoke/upload/verify steps, release-asset publication timestamps and SHA-256 digests, component source key and pinned upstream revision, then builds on a standard Intel Mac. Its gate and build passed. Default IPA packaging also uses a standard Intel Mac; native checks retain ARM. No paid/larger runner was selected.
    - Published to the same approved SmartB3Con SideStore Gist. The exact public manifest, PNG icon and complete anonymous IPA download were verified. Local/public IPA and GitHub release digest match SHA-256 `33bd36bfcfd2d549320a4a12096be651520c03fb683fbb0f543b32170c319016`, **99,054,734 bytes**. Desktop/Start menu shortcuts open the viewer directly; close/minimize hides it to the tray and explicit Quit stops it. The companion is running on this PC. No firewall changes or Windows-login startup entry were made.

51. ✅ **Improve the Windows viewer: better appearance, note location, continuous page scrolling and lower sensitivity.** Owner clarified scrolling was too sensitive and explicitly declined a sensitivity control. Installed a refreshed navy/light layout, full local saved-file path with Show in folder, received time/page count, continuous scrolling across all pages, viewport-only PDF rendering and cache eviction, zoom/fit-width, and smoother fixed scrolling at 60 pixels per wheel notch with fractional trackpad deltas preserved. No sensitivity slider. The tray receiver, pairing and saved notes remain intact. Six transfer/storage regressions and two continuous-view checks passed, covering mixed page sizes, navigation to page 6, fractional wheel motion, bounded rendered-page count and clearing buffers. Visually reviewed the installed viewer with an existing five-page note and visible page boundary. Windows companion updated directly; no iPad update was required.

52. ✅ **Paste clipboard images by tapping the page with the select tool.** With Lasso active, tapping open paper offers Paste Image when the clipboard contains one. The image is centred at the tapped point and fitted inside that page. The first tap away from an existing selection clears it.
53. ✅ **Reselect and edit snapped lines and shapes. Overhaul automatic straightening and shape recognition.** Tap a shape with Lasso or circle it. Lines have two independent endpoints for length and angle. Outlines have four handles for proportional resizing. The shape marker is stored in the reserved ink byte, with conservative recognition of older generated shapes. Equal-length resampling, perpendicular least squares, rotated ellipse fitting, and corner/closure checks improve draw-and-hold recognition. Ten targeted geometry and persistence regressions passed in the iOS simulator. Physical iPad verification of the paste menu, Pencil holds and drag handles remains pending.

    - Released **3.1.12 (1012)**, app commit `e6c9248`. [Native and IPA build passed](https://github.com/SmartB3Con/inkwell/actions/runs/45062116385); [Swift and simulator checks passed](https://github.com/SmartB3Con/inkwell/actions/runs/45062116377). Published to the approved SideStore Gist. The exact public manifest, icon and complete anonymous IPA were verified. Local and anonymous downloads match the private release SHA-256 `6970e7ce653624853f5b463a6fbcabeeab5e22ec07005a8025b1d34cd1d2b5af` (99,063,777 bytes). The prepared checkout for this build was `C:\Users\world\AppData\Local\Temp\inkwell-release-20261122`.


54. ✅ **Move the toolbar to the top, bottom, left or right**, with the chosen position remembered. The side toolbars show colours and sizes from their settings button. Released in 3.1.13; physical iPad layout checks remain pending.
55. ✅ **Squeeze a selected shape to duplicate it, then move the copy with Pencil hover.** Squeeze continues to borrow the eraser when no single shape is selected. Hover placement ends when the Pencil touches down or leaves hover range. Released in 3.1.13; physical Pencil Pro and iPad hover checks remain pending.

    - Released **3.1.13 (1013)**, app commit `25149f4`. The [IPA build](https://github.com/SmartB3Con/inkwell/actions/runs/47559386716) and [iOS 16 type check and simulator regressions](https://github.com/SmartB3Con/inkwell/actions/runs/47559431216) passed. Published to the approved SideStore Gist; the full public IPA and release download both match SHA-256 `70cfba0f812aafe52718a77891a508e524564d041c4093ac77780a7358b99ba6` (99,088,679 bytes). Physical Pencil Pro hover and toolbar layout need an iPad check.

56. 🛠️ **Selected shape still does not duplicate on Pencil squeeze (owner report).** Fix squeeze handling for lasso-selected ink, including older/unmarked or multiple strokes, without switching to the eraser. Handle missing squeeze-began events and use the Pencil hover pose to begin moving the copy. Released in 3.1.15; physical Pencil Pro verification pending.

    - Released **3.1.15 (1015)**, app commit `b3a8e31`. [IPA build](https://github.com/SmartB3Con/inkwell/actions/runs/47560672618) and [iOS 16 type check and simulator checks](https://github.com/SmartB3Con/inkwell/actions/runs/47560672758) passed, including seven squeeze-routing checks. Public SideStore IPA and GitHub release match SHA-256 `e66822fa4d10335ee22c75de18fbccc6bbe92281992c9cbda68f773a52c084b9` (99,087,931 bytes). Pencil hardware and hover still require physical iPad testing.

## Editor and library refresh (13 Dec)
57. ✅ **Select, move and resize pictures with Lasso and Hand. Add Take Photo to the note and library.** Tap with Lasso or circle the centre of an image, then drag. Drag the corner to resize or tap Fit Page. New photo imports remain editable. For older flattened imports, More → Copy Paper as Movable Image places the page background on the next page without changing the original. The camera asks for access on first use.
58. ✅ **Fix file search**, including imported filenames and renamed notes. Search defaults to all notes and ranks current titles and original filenames first. File Names skips the background content search. Photo text recognition runs on device and its highlights move with the image.
59. ✅ **Improve draw-and-hold lines and shapes and precise alignment.** Snap distance is limited in screen points. Align uses nearby endpoints and guides, Free disables them. Hold and drag before lifting to position outlines or change a line endpoint.
60. ✅ **Refresh the look of the app**, covering shared styling, navigation, library, editor and settings. Updated colours, typography, note previews, search, compact layout, floating tools and calendar.

    - Released **3.1.17 (1017)** from app commit `7a6fd2d`. [IPA build](https://github.com/SmartB3Con/inkwell/actions/runs/49143751984), [iOS 16 type check and simulator suite](https://github.com/SmartB3Con/inkwell/actions/runs/49143783870) and [iPad UI check](https://github.com/SmartB3Con/inkwell/actions/runs/49143751985) passed. The iPad test found an imported image by its original filename, opened the renamed note, selected the photo with Lasso, dragged it and verified the saved position and size. The public SideStore and GitHub release IPAs match SHA-256 `9823f40fedc524669c166a9e79b1a540acb476189e8ce4e7b5fecd1791c2a19a` (99,213,382 bytes). Real camera capture and physical Pencil feel still need device testing.

61. ✅ **Choose source papers for topical classification and browsing, mark recently imported papers, and show question images while selecting.**
62. ✅ **Reduce memory use and UI lag while preparing and classifying papers with Codex.** Physical iPad memory and battery measurements remain pending.
63. ✅ **Show newly added papers across subjects in the topical picker, including notes without an imported-page marker.**
64. ✅ **Ask Codex to classify topical questions as easy, medium or hard relative to the specification and show the suggested difficulty.**
65. ✅ **Filter topical questions by easy, medium, hard or unrated difficulty.**
66. ✅ **Import multiple years of PaperLords papers for a selected module.**

67. ✅ **Provide functional Codex conversations about selected ink, the current page and the full note in a side pane.** Signed-in use on a physical iPad remains pending.
68. ✅ **Add specification-based topical catalogues for P3, P4, M3 and S2.**
69. ✅ **In Topical Questions, use a matching examiner report where available to identify difficult questions and show a starred marker with evidence, including when browsing the original paper without creating a topical document.** The simulator suite verifies evidence matching. Live report search via signed-in Codex remains pending on a physical iPad.
70. ✅ **Open the owner’s formula sheet PDF in an overlay covering roughly 40% of the note, with a button to choose or replace the file.**
71. ✅ **Dismiss the formula sheet when tapping elsewhere on the note.**

    - Released **3.1.23 (1023)** from app commit `387fdd6`. The [IPA build](https://github.com/SmartB3Con/inkwell/actions/runs/49670986740) and [iOS 16 type check and simulator suite](https://github.com/SmartB3Con/inkwell/actions/runs/49670986857) passed. The public SideStore IPA matches the GitHub release SHA-256 `61e74921b90eedc7b5c129a4f4250e1d5c72d2d444d30b3f1672ff5f0fa9e46e` (99,344,032 bytes).

72. ✅ **Provide a Windows command to push changes, monitor GitHub builds and checks, and update the existing SideStore source without a Codex session.** Build-Inkwell.cmd uses the local GitHub CLI login, retries hosted-runner capacity failures, verifies the IPA and public source, and records failure logs. The IPA build and simulator checks run on Intel Macs. When the Codex engine inputs match a previously tested build, the IPA build verifies and reuses that engine. GitHub availability and quotas still apply.

73. ✅ **Format responses in the Send to GPT pane**, including Markdown and readable mathematical expressions. iPad verification pending.
74. ✅ **Make paper selection optional when making topical questions.** Include available papers by default, offer an optional paper filter, and allow all matching topic questions to be added at once. iPad verification pending.
75. ✅ **Limit topical papers to the selected module.** Include that module’s papers automatically, with an optional paper filter.
76. ✅ **Organize automatic backups by divider and module, with each note stored as an .inkwell file.** Keep legacy backups restorable. File-provider restore checks pending.
77. ✅ **Fix local paper indexing.** Try the paper title for its module code, continue past individual paper errors, and report papers where no questions were detected. Further diagnosis depends on the reported symptom. iPad checks pending.
78. ✅ **Fix FP1 files missing from indexing and previews.** Recognise FP module names, refresh saved indexes as papers are added, retry empty detection results, and show retry when a question preview cannot load. The two affected files and their exact failure are not yet available for verification.
79. ✅ **Recognise FP1 paper filenames starting with `wfm01_01_que`**, including when the note has been renamed. Use the original import filename as a module-code fallback. Device verification remains pending.
80. ✅ **Keep topical classification running when the topical screen closes.** Preserve progress and per-paper results, allow stopping from the same module, and request time from iPadOS when the app is backgrounded. iPadOS can still suspend work; background and device checks are pending.
81. ✅ **Keep topical questions within the chosen subject.** The paper list, classification, browsing and topic counts use the selected subject only.
82. ✅ **Review the app for bugs.** Fixed chat cancellation state, safer backup restore, index correction preservation, and examiner question-number matching. Device checks remain pending.
83. ✅ **Show the question image immediately when opening a topical question, with an Adjust Crop button.** Remove extracted question text from the detail screen while retaining crop and evidence controls. iPad checks pending.
84. ✅ **Remove topic selection buttons from the question detail screen.** Save crop adjustments without changing topic classifications. iPad checks pending.
85. ✅ **Let Codex independently rate all questions for difficulty.** Consider verified examiner reports when available. Show a star in the note toolbar for hard questions on the current page, including generated topical documents. Preserve ratings when creating the document. iPad checks pending.
86. ✅ **Use one Select All / Deselect All toggle in the topical paper picker.** Apply it to the displayed papers in the selected module. iPad checks pending.
87. ✅ **Remove the working-page option from topical document creation.** Generate only question portions. iPad checks pending.
88. ✅ **Allow Codex to add missing topic concepts dynamically.** Preserve existing IDs and specification metadata, mark additions as suggestions, and allow multiple topic IDs per question. iPad checks pending.
89. ✅ **Batch Codex classification and resume from saved batches.** Reuse unchanged question ratings using content and crop fingerprints. Reclassify changed questions.
90. ✅ **Browse questions matching all selected topics.** Add a combination picker to Topical Questions.
91. ✅ **Upload diagrams selectively.** Send images for short text or visual cues and report missing required images so incomplete classifications can be retried. Examiner-report and specification caching remain unchanged. iPad checks pending.
92. ✅ **Show actual Codex classification and detection counts and surface paper failures.** Retry incomplete classifications. Investigate reported immediate completion on device; the affected papers and error details are not yet available.
93. ✅ **Use Codex to detect question locations from paper images when text detection finds none**, then classify those questions. Question crops can be adjusted when necessary. iPad verification pending.
94. ✅ **Send the paper PDF to the terminal bridge for Codex to read from a temporary local path when question detection fails.** Bridge tests passed; iPad checks pending.
95. ✅ **Make the repository public and build the IPA on an Apple silicon runner when available.**
96. ✅ **Use an Intel IPA runner when Apple silicon capacity prevents acquiring a runner.** Release retries rerun failed jobs. Compile the native iPad and simulator libraries on separate Mac runners and cache each target independently so one timeout does not discard the other build. When Apple silicon runners cannot be acquired, use the Intel simulator and smoke test, with Apple silicon still selectable in the native workflow.

97. ✅ **Recover missing M2 question boundaries with on-device OCR.** Retry older indexes while preserving saved questions and edits. iPad verification pending.
98. ⏳ **Investigate automatic updates for the iPad app without SideStore.** TestFlight requires an Apple Developer Program account.

99. ✅ **Use text-first paper indexing with a full-PDF Codex fallback.** When detection is incomplete, send the full past-paper PDF through the selected connection where supported. Preserve previous results and show bridge errors and retry instructions.

100. ✅ **Allow indexing across multiple modules and show their progress in one place.** Run local and Codex indexing independently across modules. Each module has independent progress and cancellation.

101. ✅ **Recover from empty FP1 indexes in the paper view.** Show newly detected questions and offer a Codex retry for the affected paper. iPad verification pending.

102. ✅ **Audit question indexing for incomplete papers and edits made while indexing.** Try Codex detection for partial results, preserve newer crops, reject stale writes, and avoid duplicating worksheet pages when the model returns multiple regions on one page.

103. ✅ **Remove the Needs Review category and labels from Topical Questions.** Keep all indexed questions browsable.

104. ✅ **Finish classification in one run when Codex returns valid topic tags.** An unrated difficulty does not invalidate topic tags.

105. ✅ **Run Codex classification for multiple modules concurrently.** Keep separate thread results and cancellation. Read question text first, using images or the PDF on the selected connection when detection is incomplete. iPad verification pending.
106. ✅ **Improve Codex classification.** Consider every subpart and supplied diagram, reuse existing topics, and judge difficulty against the module standard. Report missing required images rather than saving a classification from incomplete input. iPad verification pending.

107. ✅ **Resolve only regular geometric shapes when drawing and holding.** Slightly oval circles become true circles. Triangles are equilateral, pentagons and hexagons are regular, rectangles have perpendicular adjacent sides and equal opposite sides, and near-square sketches become exact squares. Leave distinctly irregular shapes as ink. Preserve the centre, intended rotation and proportional resizing, and keep earlier saved outlines editable. Resampling and primitive-fit selection follow established sketch recognition techniques, with least-squares geometric constraints for the final shape. Add regressions for rough shapes, equal radii, equal sides and angles, page-edge fitting, and rejected loops. Numerical and Swift simulator checks passed. Physical Pencil verification pending.

108. ✅ **Remember the formula sheet's reading position when the overlay is closed.** Restore the last page and position within it on reopening, including from another note or after an app restart. Reset when a new PDF is chosen. iPad verification pending.

109. ✅ **Allow direct IPA packaging as soon as the iPad native library has compiled.** Use the exact source run and verify the arm64 library and IPA, with simulator verification running independently. Reuse successful app checks when the app sources and test inputs are identical.

**Release 3.1.31 (build 1031)** — direct device IPA compilation and verified SideStore publication completed. The full iOS regression checks passed on identical app and test inputs. The separate native simulator verification remained in progress at publication. Actual iPad/Pencil use and live Codex classification require device verification.
