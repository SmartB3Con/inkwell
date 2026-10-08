"""Builds tools/notability-test/fixtures/mixed.ntb: a synthetic Notability .ntb (the newer format,
see Services/NotabilityBundle.swift) with the parts the reader has to get right: a PDF page, a
stroke split by the eraser (a jump), a float32 stroke, a highlighter, an erased stroke and the
record that erases it, a shape-tool line, a shape it can't read, and a picture under assets/.
Used by the CI check of the reader."""
import hashlib
import os
import struct
import zipfile

from make_fixture import OUT, W, tiny_pdf, tiny_png


class Ref:
    """A field that points at something written later (FlatBuffers offsets point forward)."""

    def __init__(self, write):
        self.write = write


class Builder:
    """A tiny forward-writing FlatBuffers encoder: tables are [vtable][table], children after."""

    def __init__(self):
        self.buf = bytearray(4)          # the root offset, patched in finish()

    def pad(self, n=4):
        while len(self.buf) % n:
            self.buf.append(0)

    def table(self, fields):
        """fields: {slot: bytes (stored inline) or Ref}. Fields are packed in slot order."""
        self.pad()
        slots = max(fields) + 1 if fields else 0
        offsets, layout, size = {}, [], 4
        for slot in sorted(fields):
            value = fields[slot]
            width = 4 if isinstance(value, Ref) else len(value)
            offsets[slot] = size
            layout.append((slot, size, value))
            size += width
        vtable = len(self.buf)
        self.buf += struct.pack("<HH", 4 + 2 * slots, size)
        for slot in range(slots):
            self.buf += struct.pack("<H", offsets.get(slot, 0))
        self.pad()
        start = len(self.buf)
        self.buf += struct.pack("<i", start - vtable)
        refs = []
        for slot, at, value in layout:
            if isinstance(value, Ref):
                refs.append(start + at)
                self.buf += b"\0\0\0\0"
            else:
                self.buf += value
        for at, value in zip(refs, [v for _, _, v in layout if isinstance(v, Ref)]):
            target = value.write()
            struct.pack_into("<I", self.buf, at, target - at)
        return start

    def raw_vector(self, data, count):
        self.pad()
        start = len(self.buf)
        self.buf += struct.pack("<I", count) + data + b"\0"
        return start

    def string(self, text):
        data = text.encode()
        return self.raw_vector(data, len(data))

    def table_vector(self, writers):
        self.pad()
        start = len(self.buf)
        self.buf += struct.pack("<I", len(writers))
        slots = []
        for _ in writers:
            slots.append(len(self.buf))
            self.buf += b"\0\0\0\0"
        for at, write in zip(slots, writers):
            struct.pack_into("<I", self.buf, at, write() - at)
        return start

    def finish(self, root_writer):
        root = root_writer()
        struct.pack_into("<I", self.buf, 0, root)
        return bytes(self.buf)


def u8(v): return struct.pack("<B", v)
def u32(v): return struct.pack("<I", v)
def i64(v): return struct.pack("<q", v)
def f32(*v): return struct.pack("<%df" % len(v), *v)
def header(seq, page): return struct.pack("<III", 0, seq, page)


def node(width):
    return struct.pack("<ee", width, 0.5) + b"\xff\x00"


def geometry(segments, wide=False):
    """segments: the first node's width, then ("curve", c1, c2, end, width) / ("jump", start, width)."""
    first, rest = segments[0], segments[1:]
    out = bytearray([1 if wide else 0]) + struct.pack("<H", len(segments)) + b"\x03\0\0\0\0"
    if wide:
        out += b"\0\0\0\0"
    out += node(first)
    point = (lambda p: struct.pack("<ff", *p)) if wide else (lambda p: struct.pack("<ee", *p))
    for kind, *values in rest:
        if kind == "curve":
            c1, c2, end, width = values
            out += b"\x00" + point(c1) + point(c2) + point(end) + node(width)
        else:
            start, width = values
            out += b"\x03" + point(start) + node(width)
    return bytes(out)


def main():
    b = Builder()
    pdf = tiny_pdf(792, 612)
    pdf_name = hashlib.sha256(pdf).hexdigest() + ".pdf"
    png = tiny_png(30, 20)
    png_name = hashlib.sha512(png).hexdigest() + ".png"

    def record(seq, ms, kind, payload):
        return lambda: b.table({0: struct.pack("<II", 0, seq), 1: i64(ms), 4: u8(kind), 5: Ref(payload)})

    def stroke(seq, page, origin, rgba, width, segments, tool=None, wide=False):
        fields = {0: header(seq, page), 1: f32(*origin), 7: bytes(rgba), 8: f32(width),
                  9: Ref(lambda: (lambda g: b.raw_vector(g, len(g)))(geometry(segments, wide)))}
        if tool is not None:
            fields[4] = u8(tool)
        return lambda: b.table(fields)

    document = lambda: b.table({
        0: Ref(lambda: b.table({0: Ref(lambda: b.string("Bundle fixture"))})),
        1: Ref(lambda: b.table({0: Ref(lambda: b.table({
            0: Ref(lambda: b.table({0: u8(0), 1: f32(18.8)})),
            3: f32(W, 940.8),
            4: f32(0, 0, W / 38.4, W / 38.4)}))})),
    })
    records = [
        record(1, 1_700_000_000_000, 1, document),
        record(2, 1_700_000_100_000, 2, lambda: b.table({0: header(2, 0), 1: Ref(lambda: b.string(pdf_name))})),
        # Pen on the PDF page, split by the eraser: two pieces.
        record(3, 1_700_000_200_000, 15, stroke(3, 0, (118.67, 100), (0, 0, 0, 255), 1.4, [
            1.0, ("curve", (10, -10), (30, -10), (40, 0), 1.6),
            ("jump", (100, 0), 0.8), ("curve", (110, 0), (120, 0), (130, 0), 1.2)])),
        # Highlighter on page 2, full-precision points.
        record(4, 1_700_000_300_000, 15, stroke(4, 1, (200, 50), (255, 255, 0, 255), 20, [
            1.0, ("curve", (20.5, 0), (40.25, 0), (60.125, 0), 1.0)], tool=2, wide=True)),
        # A red stroke the eraser removed (record 9).
        record(5, 1_700_000_400_000, 15, stroke(5, 1, (300, 300), (237, 54, 36, 255), 2, [
            1.0, ("curve", (5, 5), (10, 5), (15, 0), 1.0)])),
        # Shape-tool line on page 2, and a shape this reader doesn't decode.
        record(6, 1_700_000_500_000, 18, lambda: b.table({
            0: header(6, 1), 1: f32(50, 500), 4: u8(1), 5: Ref(lambda: b.table({3: f32(100, 0)})),
            9: bytes((255, 0, 0, 255)), 10: f32(2)})),
        record(7, 1_700_000_600_000, 18, lambda: b.table({0: header(7, 1), 1: f32(50, 700), 4: u8(4)})),
        # A picture on page 2.
        record(8, 1_700_000_700_000, 22, lambda: b.table({
            0: header(8, 1), 2: Ref(lambda: b.string(png_name)), 3: f32(100, 600, 120, 80)})),
        record(9, 1_700_000_900_000, 25, lambda: b.table({
            0: Ref(lambda: b.raw_vector(struct.pack("<II", 0, 5), 1))})),
    ]
    bundle = b.finish(lambda: b.table({
        3: Ref(lambda: b.string("00000000-0000-0000-0000-000000000000")),
        4: i64(1_700_000_000_000),
        6: Ref(lambda: b.table_vector(records)),
    }))

    os.makedirs(OUT, exist_ok=True)
    path = os.path.join(OUT, "mixed.ntb")
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("version", "1")
        z.writestr("manifest.json", '{"appVersion":"16.12.4"}')
        z.writestr("noteBundle", bundle)
        z.writestr(pdf_name, pdf)
        z.writestr("assets/" + png_name, png)
    print("wrote", path, len(bundle), "bytes of bundle")


if __name__ == "__main__":
    main()
