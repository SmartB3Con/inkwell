"""Continuous PDF canvas; keep only pages near the viewport rendered."""
from bisect import bisect_right
from contextlib import closing
import tkinter as tk
from tkinter import ttk


def page_layout(sizes, viewport, zoom=1.0):
    width = max(200, viewport - 64)
    layouts, top = [], 28.0
    for page_width, page_height in sizes:
        scale = min(4, max(0.05, width / page_width * zoom))
        w, h = page_width * scale, page_height * scale
        layouts.append((max(24, (viewport - w) / 2), top, w, h, scale))
        top += h + 28
    return layouts, top


class PDFView(ttk.Frame):
    def __init__(self, parent, lock, on_page, on_error):
        super().__init__(parent)
        self.lock, self.on_page, self.on_error = lock, on_page, on_error
        self.doc = None
        self.sizes, self.layouts, self.starts = [], [], []
        self.photos, self.items = {}, {}
        self.zoom, self.speed, self.height = 1.0, .55, 1
        self.wheel_remainder = 0.0
        self.render_job = self.resize_job = self.motion_job = None
        self.target = None
        self.active = True
        self.canvas = tk.Canvas(self, bg="#e9edf4", highlightthickness=0,
                                yscrollincrement=1, xscrollincrement=1)
        self.vertical = ttk.Scrollbar(self, orient="vertical", command=self.yview)
        self.horizontal = ttk.Scrollbar(self, orient="horizontal", command=self.canvas.xview)
        self.vertical.pack(side="right", fill="y")
        self.horizontal.pack(side="bottom", fill="x")
        self.canvas.pack(fill="both", expand=True)
        self.canvas.configure(yscrollcommand=self.scrolled, xscrollcommand=self.horizontal.set)
        self.canvas.bind("<Configure>", self.resized)
        self.canvas.bind("<MouseWheel>", self.wheel)
        self.canvas.bind("<Button-4>", lambda _: self.scroll_pixels(-100 * self.speed))
        self.canvas.bind("<Button-5>", lambda _: self.scroll_pixels(100 * self.speed))
        self.canvas.bind("<Button-1>", lambda _: self.canvas.focus_set())
        self.canvas.bind("<Next>", lambda _: self.scroll_pixels(self.canvas.winfo_height() * .9))
        self.canvas.bind("<Prior>", lambda _: self.scroll_pixels(-self.canvas.winfo_height() * .9))
        self.canvas.bind("<Down>", lambda _: self.scroll_pixels(48 * self.speed))
        self.canvas.bind("<Up>", lambda _: self.scroll_pixels(-48 * self.speed))
        self.canvas.bind("<Home>", lambda _: self.yview("moveto", "0"))
        self.canvas.bind("<End>", lambda _: self.yview("moveto", "1"))

    def open(self, path):
        import pypdfium2 as pdfium
        self.clear()
        with self.lock:
            self.doc = pdfium.PdfDocument(str(path))
            try:
                for index in range(len(self.doc)):
                    with closing(self.doc[index]) as page:
                        size = page.get_size()
                        if min(size) <= 0:
                            raise ValueError("Invalid page dimensions")
                        self.sizes.append(size)
            except Exception:
                self.doc.close()
                self.doc = None
                raise
        self.active = True
        self.relayout(False)
        self.canvas.yview_moveto(0)

    def clear(self):
        for name in ("render_job", "resize_job", "motion_job"):
            job = getattr(self, name)
            if job:
                self.after_cancel(job)
                setattr(self, name, None)
        self.target = None
        self.canvas.delete("all")
        self.photos.clear()
        self.items.clear()
        if self.doc is not None:
            with self.lock:
                self.doc.close()
        self.doc = None
        self.sizes, self.layouts, self.starts = [], [], []

    def empty(self):
        self.canvas.delete("all")
        self.canvas.create_text(max(220, self.canvas.winfo_width() / 2), 170,
            text="Your notes, on a bigger screen", fill="#33415d", font=("Segoe UI", 20, "bold"))
        self.canvas.create_text(max(220, self.canvas.winfo_width() / 2), 220,
            text="Send a note from Inkwell on your iPad to start reading.",
            fill="#77839a", font=("Segoe UI", 11))

    def resized(self, _=None):
        if not self.active:
            return
        if self.resize_job:
            self.after_cancel(self.resize_job)
        self.resize_job = self.after(150, self.relayout)

    def relayout(self, preserve=True):
        self.resize_job = None
        if self.motion_job:
            self.after_cancel(self.motion_job)
            self.motion_job = None
        self.target = None
        if self.doc is None:
            self.empty()
            return
        top = max(0, self.canvas.canvasy(0))
        index = max(0, bisect_right(self.starts, top) - 1) if self.starts else 0
        within = (top - self.layouts[index][1]) / self.layouts[index][3] if self.layouts else 0
        width = max(300, self.canvas.winfo_width())
        self.layouts, self.height = page_layout(self.sizes, width, self.zoom)
        self.starts = [item[1] for item in self.layouts]
        self.canvas.delete("all")
        self.photos.clear(); self.items.clear()
        for number, (x, y, w, h, _) in enumerate(self.layouts):
            self.canvas.create_rectangle(x + 3, y + 4, x + w + 3, y + h + 4, fill="#d7dde8", outline="")
            self.canvas.create_rectangle(x, y, x + w, y + h, fill="white", outline="#dce2eb")
            self.canvas.create_text(x + w, y - 12, anchor="e", text=str(number + 1), fill="#7c889d", font=("Segoe UI", 9))
        self.canvas.configure(scrollregion=(0, 0, max(width, max(x + w + 24 for x, _, w, _, _ in self.layouts)), self.height))
        if preserve:
            y = self.layouts[index][1] + within * self.layouts[index][3]
            self.canvas.yview_moveto(max(0, y) / self.height)
        self.schedule_render()

    def yview(self, *args):
        self.target = None
        if self.motion_job:
            self.after_cancel(self.motion_job)
            self.motion_job = None
        self.canvas.yview(*args)
        self.schedule_render()

    def scrolled(self, first, last):
        self.vertical.set(first, last)
        self.schedule_render()

    def schedule_render(self):
        if self.active and self.render_job is None:
            self.render_job = self.after(35, self.render_visible)

    def render_visible(self):
        self.render_job = None
        if not self.active or self.doc is None or not self.layouts:
            return
        from PIL import ImageTk
        top = self.canvas.canvasy(0)
        bottom = top + self.canvas.winfo_height()
        first = max(0, bisect_right(self.starts, top) - 1)
        self.on_page(first + 1, len(self.layouts))
        wanted = {i for i, (_, y, _, h, _) in enumerate(self.layouts) if y + h >= top - 240 and y <= bottom + 240}
        for index in list(self.photos):
            if index not in wanted:
                self.canvas.delete(self.items.pop(index))
                self.photos.pop(index)
        for index in sorted(wanted):
            if index in self.photos:
                continue
            x, y, w, h, scale = self.layouts[index]
            try:
                with self.lock, closing(self.doc[index]) as page:
                    # Bound unusually large pages; ordinary notes render at viewport size.
                    scale = min(scale, (12_000_000 / (self.sizes[index][0] * self.sizes[index][1])) ** .5)
                    bitmap = page.render(scale=scale)
                    try:
                        image = bitmap.to_pil().copy()
                    finally:
                        bitmap.close()
                photo = ImageTk.PhotoImage(image)
                self.photos[index] = photo
                self.items[index] = self.canvas.create_image(x, y, image=photo, anchor="nw")
            except Exception:
                self.on_error("Couldn't render a page. Try sending the note again.")

    def wheel(self, event):
        # Keep fractional high-resolution wheel/trackpad deltas instead of truncating them.
        if event.state & 0x0004:
            self.set_zoom(min(2.5, max(.5, self.zoom + event.delta / 1200)))
        else:
            self.wheel_remainder += -event.delta / 120.0 * 60
            pixels = int(self.wheel_remainder)
            self.wheel_remainder -= pixels
            if pixels:
                self.scroll_pixels(pixels)
        return "break"

    def set_zoom(self, value):
        self.zoom = value
        self.relayout()

    def scroll_pixels(self, delta):
        if self.doc is None:
            return "break"
        maximum = max(0, self.height - self.canvas.winfo_height())
        self.target = max(0, min(maximum, (self.target if self.target is not None else self.canvas.canvasy(0)) + delta))
        if self.motion_job is None:
            self.animate()
        return "break"

    def animate(self):
        self.motion_job = None
        if self.target is None or not self.active:
            return
        current = self.canvas.canvasy(0)
        distance = self.target - current
        if abs(distance) < 2:
            self.canvas.yview_moveto(self.target / self.height)
            self.target = None
            return
        self.canvas.yview_moveto((current + distance * .38) / self.height)
        self.motion_job = self.after(16, self.animate)
