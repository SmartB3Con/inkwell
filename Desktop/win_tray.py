"""Small Windows notification-area icon, using only the standard library."""
import ctypes as c
from ctypes import wintypes as w
import threading
import uuid


class Tray:
    def __init__(self, icon_path, callback):
        self.icon_path = str(icon_path)
        self.callback = callback
        self.ready = threading.Event()
        self.error = None
        self.hwnd = None
        self.thread = threading.Thread(target=self._run, name="Inkwell tray", daemon=True)

    def start(self):
        self.thread.start()
        if not self.ready.wait(5):
            raise RuntimeError("The notification-area icon couldn't start.")
        if self.error:
            raise self.error

    def stop(self):
        if self.hwnd:
            self.post(self.hwnd, 0x0010, 0, 0)  # WM_CLOSE

    def _run(self):
        try:
            self._message_loop()
        except Exception as exc:
            self.error = exc
            self.ready.set()

    def _message_loop(self):
        user = c.WinDLL("user32", use_last_error=True)
        shell = c.WinDLL("shell32", use_last_error=True)
        kernel = c.WinDLL("kernel32", use_last_error=True)

        def function(lib, name, result, args):
            method = getattr(lib, name)
            method.restype, method.argtypes = result, args
            return method

        proc_type = c.WINFUNCTYPE(c.c_ssize_t, w.HWND, w.UINT, w.WPARAM, w.LPARAM)

        class WindowClass(c.Structure):
            _fields_ = [("style", w.UINT), ("proc", proc_type), ("classExtra", c.c_int),
                        ("windowExtra", c.c_int), ("instance", w.HINSTANCE), ("icon", w.HICON),
                        ("cursor", w.HANDLE), ("background", w.HANDLE),
                        ("menu", w.LPCWSTR), ("name", w.LPCWSTR)]

        class NotifyData(c.Structure):
            _fields_ = [("size", w.DWORD), ("hwnd", w.HWND), ("id", w.UINT),
                        ("flags", w.UINT), ("message", w.UINT), ("icon", w.HICON),
                        ("tip", w.WCHAR * 128), ("state", w.DWORD), ("stateMask", w.DWORD),
                        ("info", w.WCHAR * 256), ("timeout", w.UINT),
                        ("title", w.WCHAR * 64), ("infoFlags", w.DWORD),
                        ("guid", c.c_byte * 16), ("balloonIcon", w.HICON)]

        register = function(user, "RegisterClassW", w.ATOM, [c.POINTER(WindowClass)])
        unregister = function(user, "UnregisterClassW", w.BOOL, [w.LPCWSTR, w.HINSTANCE])
        create = function(user, "CreateWindowExW", w.HWND,
            [w.DWORD, w.LPCWSTR, w.LPCWSTR, w.DWORD, c.c_int, c.c_int, c.c_int, c.c_int,
             w.HWND, w.HMENU, w.HINSTANCE, w.LPVOID])
        default = function(user, "DefWindowProcW", c.c_ssize_t, [w.HWND, w.UINT, w.WPARAM, w.LPARAM])
        destroy = function(user, "DestroyWindow", w.BOOL, [w.HWND])
        self.post = function(user, "PostMessageW", w.BOOL, [w.HWND, w.UINT, w.WPARAM, w.LPARAM])
        get_message = function(user, "GetMessageW", w.BOOL, [c.POINTER(w.MSG), w.HWND, w.UINT, w.UINT])
        translate = function(user, "TranslateMessage", w.BOOL, [c.POINTER(w.MSG)])
        dispatch = function(user, "DispatchMessageW", c.c_ssize_t, [c.POINTER(w.MSG)])
        quit_message = function(user, "PostQuitMessage", None, [c.c_int])
        notify = function(shell, "Shell_NotifyIconW", w.BOOL, [w.DWORD, c.POINTER(NotifyData)])
        load_icon = function(user, "LoadImageW", w.HANDLE, [w.HINSTANCE, w.LPCWSTR, w.UINT, c.c_int, c.c_int, w.UINT])
        destroy_icon = function(user, "DestroyIcon", w.BOOL, [w.HICON])
        instance = function(kernel, "GetModuleHandleW", w.HMODULE, [w.LPCWSTR])(None)
        create_menu = function(user, "CreatePopupMenu", w.HMENU, [])
        append_menu = function(user, "AppendMenuW", w.BOOL, [w.HMENU, w.UINT, c.c_size_t, w.LPCWSTR])
        destroy_menu = function(user, "DestroyMenu", w.BOOL, [w.HMENU])
        cursor_position = function(user, "GetCursorPos", w.BOOL, [c.POINTER(w.POINT)])
        foreground = function(user, "SetForegroundWindow", w.BOOL, [w.HWND])
        track_menu = function(user, "TrackPopupMenu", w.UINT,
            [w.HMENU, w.UINT, c.c_int, c.c_int, c.c_int, w.HWND, w.LPVOID])
        taskbar_created = function(user, "RegisterWindowMessageW", w.UINT, [w.LPCWSTR])("TaskbarCreated")
        notification = 0x8001
        data = NotifyData()

        def menu(hwnd):
            handle = create_menu()
            try:
                for number, label in [(1, "Open Inkwell"), (2, "Send a link"), (3, "Pair iPad")]:
                    append_menu(handle, 0, number, label)
                append_menu(handle, 0x800, 0, None)
                append_menu(handle, 0, 4, "Quit Inkwell")
                point = w.POINT()
                cursor_position(c.byref(point))
                foreground(hwnd)
                chosen = track_menu(handle, 0x102, point.x, point.y, 0, hwnd, None)
                action = {1: "tray-open", 2: "tray-link", 3: "tray-pair", 4: "tray-quit"}.get(chosen)
                if action:
                    self.callback(action)
            finally:
                destroy_menu(handle)

        @proc_type
        def window_proc(hwnd, message, wp, lp):
            if message == notification:
                if lp in (0x0202, 0x0203):  # left click / double click
                    self.callback("tray-open")
                elif lp == 0x0205:
                    menu(hwnd)
                return 0
            if message == taskbar_created:
                notify(0, c.byref(data))
                return 0
            if message == 0x0010:
                destroy(hwnd)
                return 0
            if message == 0x0002:
                quit_message(0)
                return 0
            return default(hwnd, message, wp, lp)

        self._proc = window_proc
        name = "InkwellTray_" + uuid.uuid4().hex
        klass = WindowClass()
        klass.proc, klass.instance, klass.name = window_proc, instance, name
        if not register(c.byref(klass)):
            raise c.WinError(c.get_last_error())
        icon = None
        try:
            self.hwnd = create(0, name, "Inkwell receiver", 0, 0, 0, 0, 0, None, None, instance, None)
            if not self.hwnd:
                raise c.WinError(c.get_last_error())
            icon = load_icon(None, self.icon_path, 1, 16, 16, 0x10)
            if not icon:
                raise RuntimeError("The Inkwell tray icon file is missing.")
            data.size, data.hwnd, data.id = c.sizeof(data), self.hwnd, 1
            data.flags, data.message, data.icon = 1 | 2 | 4, notification, icon
            data.tip = "Inkwell on PC — ready for notes and links"
            if not notify(0, c.byref(data)):
                raise RuntimeError("Couldn't add Inkwell to the notification area.")
            self.ready.set()
            message = w.MSG()
            while get_message(c.byref(message), None, 0, 0) > 0:
                translate(c.byref(message))
                dispatch(c.byref(message))
        finally:
            notify(2, c.byref(data))
            if icon:
                destroy_icon(icon)
            unregister(name, instance)
            self.hwnd = None
