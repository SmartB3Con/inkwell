"""Check continuous navigation, fractional input and releasing rendered pages."""
from contextlib import closing
from pathlib import Path
import tempfile
import threading
import time
import tkinter as tk
from types import SimpleNamespace
import unittest
import pypdfium2 as pdfium
from pdf_view import PDFView, page_layout


class ViewerTests(unittest.TestCase):
    def test_mixed_page_layout(self):
        pages, height = page_layout([(600, 800), (800, 600)], 900)
        self.assertGreater(pages[1][1], pages[0][1] + pages[0][3])
        self.assertGreater(height, pages[1][1] + pages[1][3])

    def test_continuous_scroll_and_release(self):
        root = tk.Tk(); root.geometry("900x650")
        errors, positions = [], []
        viewer = PDFView(root, threading.RLock(), lambda p, n: positions.append((p, n)), errors.append)
        viewer.pack(fill="both", expand=True)
        root.update(); root.withdraw()
        def settle():
            until = time.monotonic() + .4
            while time.monotonic() < until:
                root.update(); time.sleep(.01)
        try:
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "note.pdf"
                with pdfium.PdfDocument.new() as document:
                    for _ in range(6):
                        with closing(document.new_page(612, 792)):
                            pass
                    document.save(str(path))
                viewer.open(path); settle()
                self.assertGreater(viewer.height, viewer.canvas.winfo_height() * 3)
                self.assertLessEqual(len(viewer.photos), 2)
                viewer.yview("moveto", "1"); settle()
                self.assertEqual(positions[-1], (6, 6))
                self.assertLessEqual(len(viewer.photos), 2)
                before = viewer.canvas.canvasy(0)
                for _ in range(120):
                    viewer.wheel(SimpleNamespace(delta=1, state=0))
                settle()
                moved = before - viewer.canvas.canvasy(0)
                self.assertGreater(moved, 40)
                self.assertLess(moved, 80)
                self.assertFalse(errors, errors)
                viewer.active = False; viewer.clear()
                self.assertIsNone(viewer.doc)
                self.assertFalse(viewer.photos)
                self.assertIsNone(viewer.motion_job)
        finally:
            viewer.clear(); root.destroy()


if __name__ == "__main__":
    unittest.main()
