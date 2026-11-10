"""Inkwell on PC: a local note viewer and paired Wi-Fi receiver. No cloud service."""
from __future__ import annotations

import argparse
import base64
from contextlib import closing
import datetime as dt
import hmac
import ipaddress
import json
import os
from pathlib import Path
import queue
import re
import secrets
import socket
import tempfile
import threading
import time
import urllib.parse
import urllib.request
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_PDF = 150_000_000
PDF_LOCK = threading.RLock()  # PDFium requires serialized calls, including GUI rendering.


def now():
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")


def local_address():
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.connect(("192.168.1.1", 9))
            value = probe.getsockname()[0]
            if ipaddress.ip_address(value).is_private:
                return value
    except OSError:
        pass
    return "127.0.0.1"


def write_json(path, value):
    fd, temporary = tempfile.mkstemp(prefix=".writing-", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            json.dump(value, stream, ensure_ascii=False, indent=2)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        Path(temporary).unlink(missing_ok=True)


class Store:
    def __init__(self, root):
        self.root = Path(root)
        self.root.mkdir(parents=True, exist_ok=True)
        (self.root / "notes").mkdir(exist_ok=True)
        self.lock = threading.RLock()
        self.upload_lock = threading.Lock()
        self.events = queue.Queue(maxsize=100)
        self.notify_hook = None
        self.code = ""
        self.code_until = 0
        self.attempts = {}
        self.state_path = self.root / "index.json"
        if self.state_path.exists():
            self.state = json.loads(self.state_path.read_text(encoding="utf-8"))
        else:
            self.state = {"notes": {}, "links": [], "tokens": [], "lastNoteID": None}
            self.save()

    def save(self):
        write_json(self.state_path, self.state)

    def notify(self, kind, value=None):
        try:
            self.events.put_nowait((kind, value))
        except queue.Full:
            pass
        hook = self.notify_hook
        if hook:
            try:
                hook()
            except Exception:
                pass  # A closing window never prevents the note being saved.

    def begin_pairing(self):
        with self.lock:
            self.code = secrets.token_hex(5).upper()
            self.code_until = time.monotonic() + 300
            self.attempts.clear()
            return self.code

    def pair(self, code, client):
        with self.lock:
            attempts, started = self.attempts.get(client, (0, time.monotonic()))
            if time.monotonic() - started > 60:
                attempts, started = 0, time.monotonic()
            if attempts >= 5:
                raise ValueError("Too many attempts. Wait a minute, then click Pair iPad on the PC.")
            self.attempts[client] = attempts + 1, started
            if not self.code or time.monotonic() > self.code_until or not hmac.compare_digest(self.code, code):
                raise ValueError("The pairing code is wrong or expired. Click Pair iPad on your PC for a new code.")
            token = secrets.token_hex(32)
            # Store hashes so the on-disk inbox does not contain bearer credentials.
            import hashlib
            self.state["tokens"] = (self.state["tokens"] + [hashlib.sha256(token.encode()).hexdigest()])[-10:]
            self.save()
            self.code = ""
            self.notify("paired")
            return token

    def authorized(self, token):
        import hashlib
        if len(token) != 64:
            return False
        digest = hashlib.sha256(token.encode()).hexdigest()
        with self.lock:
            return any(hmac.compare_digest(digest, saved) for saved in self.state["tokens"])

    def add_link(self, raw):
        value = raw.strip()
        parsed = urllib.parse.urlsplit(value)
        if len(value) > 4096 or parsed.scheme.lower() not in ("http", "https") or not parsed.hostname or parsed.username or parsed.password:
            raise ValueError("Paste a complete http:// or https:// web link.")
        try:
            parsed.port
        except ValueError:
            raise ValueError("That link has an invalid port.") from None
        if any(ord(c) < 32 for c in value):
            raise ValueError("That link contains invalid characters.")
        with self.lock:
            item = {"id": str(uuid.uuid4()), "url": value, "createdAt": now()}
            self.state["links"] = [item] + self.state["links"][:199]
            self.save()
        return item

    def accept_pdf(self, note_id, title, temporary):
        import pypdfium2 as pdfium
        with open(temporary, "rb") as stream:
            if stream.read(5) != b"%PDF-":
                raise ValueError("The note is not a PDF.")
        # Never execute PDF actions. PDFium is used only to inspect and render pages.
        with PDF_LOCK, pdfium.PdfDocument(str(temporary)) as doc:
            count = len(doc)
            if not 1 <= count <= 5000:
                raise ValueError("The note has an unsupported page count.")
        # Immutable filenames let an open renderer finish reading the previous version.
        file_id = uuid.uuid4().hex + ".pdf"
        destination = self.root / "notes" / file_id
        with self.lock:
            previous = self.state["notes"].get(note_id)
            previous_last = self.state["lastNoteID"]
            os.replace(temporary, destination)
            record = {"id": note_id, "title": title, "file": file_id, "pages": count, "updatedAt": now()}
            self.state["notes"][note_id] = record
            self.state["lastNoteID"] = note_id
            try:
                self.save()
            except Exception:
                self.state["lastNoteID"] = previous_last
                if previous is None:
                    self.state["notes"].pop(note_id, None)
                else:
                    self.state["notes"][note_id] = previous
                destination.unlink(missing_ok=True)
                raise
            # The UI releases the old PDF when it opens the replacement.
            self.notify("note", note_id)
        return record


class Server(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address, store):
        self.store = store
        super().__init__(address, Handler)


class Handler(BaseHTTPRequestHandler):
    server_version = "InkwellPC/1"

    def log_message(self, *_):
        pass

    def reply(self, status, value):
        data = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            self.wfile.write(data)
        except (OSError, BrokenPipeError):
            pass

    def local_only(self):
        peer = ipaddress.ip_address(self.client_address[0])
        networks = [ipaddress.ip_network(c) for c in ("127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
        if not any(peer in network for network in networks) or self.headers.get("Origin"):
            self.reply(403, {"error": "This connection is only available to local paired devices."})
            return False
        self.connection.settimeout(45)
        return True

    def authenticated(self):
        if not self.local_only():
            return False
        if not self.server.store.authorized(self.headers.get("X-Inkwell-Token", "")):
            self.reply(401, {"error": "Connect to this PC again in Inkwell's PC & Links screen."})
            return False
        return True

    def do_GET(self):
        if self.path == "/health":
            if self.local_only():
                self.reply(200, {"app": "inkwell-pc", "protocol": 1})
            return
        if self.path == "/v1/links":
            if not self.authenticated():
                return
            with self.server.store.lock:
                links = list(self.server.store.state["links"])
            self.server.store.notify("links-read")
            return self.reply(200, {"links": links})
        self.reply(404, {"error": "Unknown request."})

    def do_POST(self):
        if not self.local_only():
            return
        if self.path == "/focus" and ipaddress.ip_address(self.client_address[0]).is_loopback:
            self.server.store.notify("focus")
            return self.reply(200, {"ok": True})
        if self.path != "/v1/pair":
            return self.reply(404, {"error": "Unknown request."})
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= 1024 or self.headers.get_content_type() != "application/json":
                raise ValueError("Invalid pairing request.")
            data = self.rfile.read(size)
            if len(data) != size:
                raise ValueError("Incomplete pairing request.")
            code = json.loads(data)["code"]
            if not isinstance(code, str) or len(code) > 20:
                raise ValueError("Invalid pairing code.")
            token = self.server.store.pair(code.upper(), self.client_address[0])
            self.reply(200, {"token": token})
        except (ValueError, KeyError, TypeError) as exc:
            self.reply(400, {"error": str(exc)})
        except OSError:
            self.reply(500, {"error": "Couldn't save the PC connection."})

    def do_PUT(self):
        if not self.authenticated():
            return
        try:
            if not self.path.startswith("/v1/notes/"):
                return self.reply(404, {"error": "Unknown request."})
            note_id = str(uuid.UUID(self.path.removeprefix("/v1/notes/")))
            size = int(self.headers.get("Content-Length", "0"))
            if self.headers.get_content_type() != "application/pdf" or not 0 < size <= MAX_PDF:
                raise ValueError("Send a PDF note smaller than 150 MB.")
            encoded = self.headers.get("X-Inkwell-Title", "")
            if len(encoded) > 2048:
                raise ValueError("The note title is too long.")
            title = base64.b64decode(encoded, validate=True).decode("utf-8").strip()[:200] or "Untitled note"
        except (ValueError, UnicodeError):
            return self.reply(400, {"error": "Invalid note transfer."})
        store = self.server.store
        if not store.upload_lock.acquire(blocking=False):
            return self.reply(429, {"error": "Another note is arriving. Try again in a moment."})
        fd, temporary = tempfile.mkstemp(prefix=".receiving-", dir=store.root)
        try:
            with os.fdopen(fd, "wb") as stream:
                remaining = size
                while remaining:
                    data = self.rfile.read(min(remaining, 64 * 1024))
                    if not data:
                        raise ValueError("The note transfer was interrupted. Send it again.")
                    stream.write(data)
                    remaining -= len(data)
                stream.flush()
                os.fsync(stream.fileno())
            record = store.accept_pdf(note_id, title, temporary)
            self.reply(200, {"ok": True, "pages": record["pages"]})
        except ValueError as exc:
            self.reply(400, {"error": str(exc)})
        except Exception:
            self.reply(500, {"error": "Couldn't read or save this note. The previous copy was kept."})
        finally:
            Path(temporary).unlink(missing_ok=True)
            store.upload_lock.release()


def run_window(store, server, start_hidden=True):
    import tkinter as tk
    from tkinter import ttk, messagebox
    from win_tray import Tray

    root = tk.Tk()
    if start_hidden:
        root.withdraw()
    root.title("Inkwell on PC")
    root.geometry("1120x820")
    root.minsize(820, 600)
    root.configure(bg="#f5f5fa")
    style = ttk.Style(root)
    style.theme_use("clam")
    style.configure("TButton", padding=8, font=("Segoe UI", 10))
    style.configure("Treeview", rowheight=38, font=("Segoe UI", 11))
    style.configure("Treeview.Heading", font=("Segoe UI", 10, "bold"))
    style.configure("TLabel", font=("Segoe UI", 10))
    icon = Path(__file__).with_name("AppIcon.png")
    if icon.exists():
        original = tk.PhotoImage(file=str(icon))
        root._icon = original.subsample(8, 8)
        del original
        root.iconphoto(True, root._icon)

    header = tk.Frame(root, bg="#343767", height=64)
    header.pack(fill="x")
    tk.Label(header, text="Inkwell on PC", font=("Segoe UI", 19, "bold"), fg="white", bg="#343767").pack(side="left", padx=20, pady=14)
    status = tk.StringVar(value="Ready to receive notes over Wi-Fi")
    ttk.Button(header, text="Pair iPad", command=lambda: pairing()).pack(side="right", padx=16)
    body = tk.PanedWindow(root, orient="horizontal", sashwidth=6, bg="#e2e3eb")
    body.pack(fill="both", expand=True)
    sidebar = tk.Frame(body, bg="#f7f7fc", width=280)
    body.add(sidebar, minsize=250, width=285)
    tk.Label(sidebar, text="SENT NOTES", bg="#f7f7fc", fg="#555879", font=("Segoe UI", 10, "bold")).pack(anchor="w", padx=16, pady=(18, 8))
    tree = ttk.Treeview(sidebar, show="tree", selectmode="browse")
    tree.pack(fill="both", expand=True, padx=12, pady=4)
    link_box = tk.Frame(sidebar, bg="#f7f7fc")
    link_box.pack(fill="x", padx=14, pady=16)
    tk.Label(link_box, text="Send a link to iPad", bg="#f7f7fc", font=("Segoe UI", 11, "bold")).pack(anchor="w")
    link_entry = ttk.Entry(link_box, font=("Segoe UI", 11))
    link_entry.pack(fill="x", pady=8)
    link_status = tk.StringVar(value="Open PC & Links in Inkwell to receive it.")
    link_status_label = tk.Label(link_box, textvariable=link_status, bg="#f7f7fc", fg="#62657b", wraplength=245, justify="left")
    link_status_label.pack(anchor="w", pady=(6, 0))
    viewer = tk.Frame(body, bg="#e7e8ee")
    body.add(viewer, minsize=500)
    title = tk.StringVar(value="Your note will appear here")
    tk.Label(viewer, textvariable=title, anchor="w", font=("Segoe UI", 16, "bold"), bg="#fff", fg="#2c2e48", padx=18, pady=12).pack(fill="x")
    controls = ttk.Frame(viewer, padding=(12, 4))
    controls.pack(fill="x")
    page_label = tk.StringVar(value="No note selected")
    canvas = tk.Canvas(viewer, bg="#e7e8ee", highlightthickness=0)
    vertical = ttk.Scrollbar(viewer, orient="vertical", command=canvas.yview)
    vertical.pack(side="right", fill="y")
    canvas.configure(yscrollcommand=vertical.set)
    canvas.pack(fill="both", expand=True)
    footer = tk.Label(root, textvariable=status, anchor="w", bg="#fff", fg="#555879", padx=16, pady=8, font=("Segoe UI", 10))
    footer.pack(fill="x")
    current = {"id": None, "file": None, "doc": None, "page": 0, "photo": None,
               "render": None, "visible": not start_hidden, "closing": False}

    def clean_old_files():
        with store.lock:
            kept = {record["file"] for record in store.state["notes"].values()}
        for path in (store.root / "notes").glob("*.pdf"):
            if re.fullmatch(r"[0-9a-f]{32}\.pdf", path.name) and path.name not in kept:
                try:
                    path.unlink()
                except OSError:
                    pass

    def draw():
        current["render"] = None
        if not current["visible"]:
            return
        doc = current["doc"]
        if doc is None:
            canvas.delete("all")
            canvas.create_text(max(200, canvas.winfo_width() // 2), 180,
                text="Send a note from your iPad\n\nTap the computer button in an open note.",
                fill="#686b83", font=("Segoe UI", 15), justify="center")
            return
        try:
            from PIL import ImageTk
            with PDF_LOCK, closing(doc[current["page"]]) as page:
                width, height = page.get_size()
                scale = max(0.15, min(2.5, (canvas.winfo_width() - 40) / width))
                if width * height * scale * scale > 16_000_000:
                    scale = (16_000_000 / (width * height)) ** 0.5
                bitmap = page.render(scale=scale)
                image = bitmap.to_pil().copy()
                bitmap.close()
            photo = ImageTk.PhotoImage(image)
            current["photo"] = photo
            canvas.delete("all")
            canvas.create_image(max(20, (canvas.winfo_width() - image.width) // 2), 16, anchor="nw", image=photo)
            canvas.configure(scrollregion=(0, 0, max(canvas.winfo_width(), image.width + 40), image.height + 32))
            with PDF_LOCK:
                page_label.set(f"Page {current['page'] + 1} of {len(doc)}")
        except Exception:
            status.set("Couldn't render this page. Try sending the note again.")

    def schedule_draw(_=None):
        if not current["visible"]:
            return
        if current["render"]:
            root.after_cancel(current["render"])
        current["render"] = root.after(150, draw)

    def open_note(note_id, force=False):
        if not current["visible"]:
            current["id"] = note_id
            return
        import pypdfium2 as pdfium
        with store.lock:
            record = store.state["notes"].get(note_id)
            if not record:
                return
            record = dict(record)
        if current["file"] == record["file"] and current["doc"] is not None and not force:
            return
        try:
            with PDF_LOCK:
                document = pdfium.PdfDocument(str(store.root / "notes" / record["file"]))
        except Exception:
            status.set("Couldn't open this saved note. Send it again from your iPad.")
            return
        if current["doc"]:
            with PDF_LOCK:
                current["doc"].close()
        current.update(id=note_id, file=record["file"], doc=document, page=0)
        title.set(record["title"])
        canvas.yview_moveto(0)
        schedule_draw()
        clean_old_files()

    def refresh_notes(select=None):
        with store.lock:
            notes = sorted(store.state["notes"].values(), key=lambda n: n["updatedAt"], reverse=True)
        existing = set(tree.get_children())
        for index, record in enumerate(notes):
            text = record["title"] + f"  ·  {record['pages']}p"
            if record["id"] in existing:
                tree.item(record["id"], text=text)
            else:
                tree.insert("", "end", iid=record["id"], text=text)
            tree.move(record["id"], "", index)
        if select and tree.exists(select):
            tree.selection_set(select)
            tree.see(select)
            open_note(select)

    def turn(delta):
        if current["doc"]:
            with PDF_LOCK:
                current["page"] = min(len(current["doc"]) - 1, max(0, current["page"] + delta))
            canvas.yview_moveto(0)
            schedule_draw()

    def pairing():
        code = store.begin_pairing()
        window = tk.Toplevel(root)
        window.title("Connect your iPad")
        window.geometry("510x310")
        window.resizable(False, False)
        window.transient(root)
        ttk.Label(window, text="In Inkwell on iPad, open PC & Links", font=("Segoe UI", 13, "bold")).pack(pady=(20, 12))
        ttk.Label(window, text="PC address").pack()
        address = ttk.Entry(window, justify="center", font=("Segoe UI", 13))
        address.insert(0, f"http://{local_address()}:{server.server_port}")
        address.configure(state="readonly")
        address.pack(fill="x", padx=28, pady=8)
        ttk.Label(window, text="Pairing code (one use, valid for 5 minutes)").pack()
        ttk.Label(window, text=code, font=("Consolas", 23, "bold")).pack(pady=8)
        ttk.Label(window, text="Keep this program open. Allow Local Network access on iPad.").pack(pady=8)
        ttk.Button(window, text="Done", command=window.destroy).pack()

    def send_link(_=None):
        try:
            store.add_link(link_entry.get())
            link_entry.delete(0, "end")
            link_status.set("Link ready for your iPad. Open PC & Links in Inkwell.")
            status.set("Link saved for your iPad")
        except ValueError as error:
            link_status.set(str(error))

    def show_window():
        current["visible"] = True
        root.deiconify()
        root.lift()
        refresh_notes(store.state.get("lastNoteID"))
        schedule_draw()

    def hide_to_tray():
        current["visible"] = False
        if current["render"]:
            root.after_cancel(current["render"])
            current["render"] = None
        if current["doc"] is not None:
            with PDF_LOCK:
                current["doc"].close()
        current["doc"] = None
        current["photo"] = None
        canvas.delete("all")
        root.withdraw()

    def poll(_event=None):
        if current["closing"]:
            return
        for _ in range(100):
            try:
                kind, value = store.events.get_nowait()
            except queue.Empty:
                break
            if kind == "note":
                refresh_notes(value)
                status.set("Note received and saved on this PC")
            elif kind == "paired":
                status.set("iPad connected — ready to receive notes")
            elif kind == "links-read":
                link_status.set("Your iPad checked for links at " + dt.datetime.now().strftime("%H:%M"))
            elif kind in ("focus", "tray-open"):
                show_window()
            elif kind == "tray-link":
                show_window()
                link_entry.focus_set()
            elif kind == "tray-pair":
                show_window()
                pairing()
            elif kind == "tray-quit":
                quit_app()
                return

    def quit_app():
        current["closing"] = True
        store.notify_hook = None
        hide_to_tray()
        tray.stop()
        threading.Thread(target=server.shutdown, daemon=True).start()
        root.destroy()

    ttk.Button(link_box, text="Send link", command=send_link).pack(fill="x", pady=(0, 4), before=link_status_label)
    link_entry.bind("<Return>", send_link)
    ttk.Button(controls, text="← Previous", command=lambda: turn(-1)).pack(side="left")
    ttk.Button(controls, text="Next →", command=lambda: turn(1)).pack(side="left", padx=6)
    ttk.Label(controls, textvariable=page_label).pack(side="right", padx=8)
    tree.bind("<<TreeviewSelect>>", lambda _: open_note(tree.selection()[0]) if tree.selection() else None)
    canvas.bind("<Configure>", schedule_draw)
    canvas.bind("<MouseWheel>", lambda event: canvas.yview_scroll(int(-event.delta / 120) * 3, "units"))
    root.bind("<Prior>", lambda _: turn(-1))
    root.bind("<Next>", lambda _: turn(1))
    root.protocol("WM_DELETE_WINDOW", hide_to_tray)
    root.bind("<Unmap>", lambda event: hide_to_tray() if event.widget == root and root.state() == "iconic" else None)
    tray = Tray(Path(__file__).with_name("AppIcon.ico"), store.notify)
    tray.start()
    root.bind("<<InkwellPCEvent>>", poll)
    store.notify_hook = lambda: root.event_generate("<<InkwellPCEvent>>", when="tail")
    refresh_notes(store.state.get("lastNoteID"))
    root.after(100, poll)
    if not start_hidden:
        root.after(200, draw)
    clean_old_files()
    root.mainloop()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--data-dir", default=str(Path(os.environ.get("LOCALAPPDATA", str(Path.home()))) / "InkwellPC"))
    parser.add_argument("--port", type=int, default=8766)
    parser.add_argument("--headless", action="store_true")
    parser.add_argument("--show", action="store_true", help="Open the viewer instead of starting in the tray")
    args = parser.parse_args()
    try:
        server = Server(("0.0.0.0", args.port), Store(args.data_dir))
    except OSError:
        try:
            request = urllib.request.Request(f"http://127.0.0.1:{args.port}/focus", data=b"", method="POST")
            with urllib.request.urlopen(request, timeout=2) as response:
                if response.status == 200:
                    return
        except OSError:
            pass
        raise RuntimeError("The PC receiver port is already in use.") from None
    if args.headless:
        server.serve_forever()
    else:
        threading.Thread(target=lambda: server.serve_forever(poll_interval=2), daemon=True).start()
        run_window(server.store, server, start_hidden=not args.show)
        server.server_close()


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        import tkinter as tk
        from tkinter import messagebox
        root = tk.Tk()
        root.withdraw()
        messagebox.showerror("Inkwell on PC", str(error))
        root.destroy()
