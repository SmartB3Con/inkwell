"""Builds tools/notability-test/fixtures/mixed.note: a synthetic Notability note that uses the
less common parts of the format (NS.key.N dictionaries, a blank page inserted after a PDF page,
ink groups with a transform, shape-tool shapes, a short curvesstyles array, a rotated picture,
a text box). Used by the CI check of the .note reader; the layout follows the public write-ups
of the format (see Services/NotabilityNote.swift)."""
import io
import os
import plistlib
import struct
import zipfile
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "fixtures")
W = 716.8
INSET = W / 38.4


class Archive:
    """A tiny NSKeyedArchiver writer."""

    def __init__(self):
        self.objects = ["$null"]
        self.classes = {}

    def add(self, value):
        self.objects.append(value)
        return plistlib.UID(len(self.objects) - 1)

    def cls(self, name):
        if name not in self.classes:
            self.classes[name] = self.add({"$classname": name, "$classes": [name, "NSObject"]})
        return self.classes[name]

    def obj(self, name, **fields):
        d = {"$class": self.cls(name)}
        d.update(fields)
        return self.add(d)

    def string(self, text):
        return self.add(text)

    def array(self, items, indexed=False):
        if indexed:
            d = {"$class": self.cls("NSArray")}
            for i, item in enumerate(items):
                d["NS.object.%d" % i] = item
            return self.add(d)
        return self.add({"$class": self.cls("NSArray"), "NS.objects": list(items)})

    def dict(self, entries, indexed=False):
        keys = [self.string(k) for k in entries]
        values = list(entries.values())
        if indexed:
            d = {"$class": self.cls("NSDictionary")}
            for i, (k, v) in enumerate(zip(keys, values)):
                d["NS.key.%d" % i] = k
                d["NS.object.%d" % i] = v
            return self.add(d)
        return self.add({"$class": self.cls("NSDictionary"), "NS.keys": keys, "NS.objects": values})

    def date(self, seconds):
        return self.obj("NSDate", **{"NS.time": seconds})

    def dump(self, root):
        return plistlib.dumps({"$version": 100000, "$archiver": "NSKeyedArchiver", "$top": {"$0": root},
                               "$objects": self.objects}, fmt=plistlib.FMT_BINARY)


def ink_hash(archive, curves, styles_short=False):
    """curves: list of (points[(x,y)], width, rgba bytes, style)."""
    numpoints = b"".join(struct.pack("<i", len(c[0])) for c in curves)
    points = b"".join(struct.pack("<ff", x, y) for c in curves for (x, y) in c[0])
    widths = b"".join(struct.pack("<f", c[1]) for c in curves)
    frac = b"".join(struct.pack("<f", 0.8 + 0.1 * (i % 5)) for c in curves for i in range((len(c[0]) - 1) // 3 + 1))
    colors = b"".join(bytes(c[2]) for c in curves)
    styles = bytes(c[3] for c in curves)
    if styles_short:
        styles = styles[:-1]
    return dict(numcurves=len(curves), numpoints=len(points) // 8, numfractionalwidths=len(frac) // 4,
                curvesnumpoints=numpoints, curvespoints=points, curveswidth=widths,
                curvesfractionalwidths=frac, curvescolors=colors, curvesstyles=styles)


def tiny_pdf(width, height):
    """A one-page PDF with a box drawn on it."""
    content = b"0 0 1 RG 4 w 20 20 %d %d re S" % (width - 40, height - 40)
    objs = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] /Contents 4 0 R >>" % (width, height),
        b"<< /Length %d >>\nstream\n" % len(content) + content + b"\nendstream",
    ]
    out = io.BytesIO()
    out.write(b"%PDF-1.4\n")
    offsets = []
    for i, body in enumerate(objs, 1):
        offsets.append(out.tell())
        out.write(b"%d 0 obj\n" % i + body + b"\nendobj\n")
    xref = out.tell()
    out.write(b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1))
    for off in offsets:
        out.write(b"%010d 00000 n \n" % off)
    out.write(b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, xref))
    return out.getvalue()


def tiny_png(w, h):
    raw = b"".join(b"\x00" + bytes([255, 0, 0, 255]) * w for _ in range(h))
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def tiny_jpeg(w, h):
    """A real camera-style JPEG (needs Pillow): blue with a white band."""
    from PIL import Image, ImageDraw
    image = Image.new("RGB", (w, h), (30, 90, 200))
    ImageDraw.Draw(image).rectangle([0, h // 3, w, 2 * h // 3], fill=(255, 255, 255))
    out = io.BytesIO()
    image.save(out, "JPEG", quality=85)
    return out.getvalue()


def main():
    os.makedirs(OUT, exist_ok=True)
    a = Archive()

    # Page 1: a landscape PDF page (792 x 612) -> slot ceil(W * 612/792) = 554 units high.
    # Page 2: a blank page inserted after it (W * 21/16 = 940.8 units).
    pdf_slot = -(-W * 612 // 792)
    page2_top = pdf_slot

    curves = [
        # pen on page 1
        ([(100, 100), (110, 90), (130, 90), (140, 100)], 1.4, (0, 0, 0, 255), 3),
        # highlighter on page 1
        ([(100, 200), (150, 200), (200, 200), (250, 200)], 28.0, (255, 255, 0, 0x6B), 4),
        # pen across the page break (page 1 -> page 2)
        ([(300, pdf_slot - 20), (300, pdf_slot - 5), (300, pdf_slot + 5), (300, pdf_slot + 20)], 1.867, (0, 0x6F, 0xFF, 255), 3),
        # pencil on page 2, its style missing (styles array one short) -> pen
        ([(100, page2_top + 100), (120, page2_top + 120), (140, page2_top + 100), (160, page2_top + 120)], 2.0, (0xED, 0x36, 0x24, 255), 5),
    ]
    hash_fields = ink_hash(a, curves, styles_short=True)

    # An ink group: one curve in group space, scaled 2x and moved onto page 2.
    group_archive = Archive()
    group_hash = group_archive.obj("InkedSpatialHash", **ink_hash(group_archive, [
        ([(0, 0), (5, 5), (10, 5), (15, 0)], 1.0, (0, 128, 0, 255), 3)]))
    group_blob = group_archive.dump(group_hash)
    group = plistlib.dumps({"index": 2, "inkGroup": {
        "inkGroupObjects": [{"type": 1, "object": group_blob}],
        "transform": [2.0, 0.0, 0.0, 2.0, 400.0, page2_top + 300.0]}}, fmt=plistlib.FMT_BINARY)

    shapes = plistlib.dumps({
        "kinds": ["line", "circle"],
        "indices": [0, 1],
        "shapes": [
            {"appearance": {"style": 3, "strokeWidth": 2.0, "strokeColor": {"rgba": [1.0, 0.0, 0.0, 1.0]}},
             "startPt": [50.0, page2_top + 500.0], "endPt": [250.0, page2_top + 500.0]},
            {"appearance": {"style": 3, "strokeWidth": 1.5, "strokeColor": {"rgba": [0.0, 0.0, 1.0, 1.0]}},
             "rotatedRect": {"corners": [[300.0, page2_top + 450.0], [400.0, page2_top + 450.0],
                                         [400.0, page2_top + 550.0], [300.0, page2_top + 550.0]]}},
        ]}, fmt=plistlib.FMT_BINARY)

    spatial = a.obj("InkedSpatialHash", groupsArrays=a.array([a.add(group)]), shapes=shapes, **hash_fields)
    overlay = a.obj("NBHandwritingOverlay", SpatialHash=spatial)

    pdf_name = "11111111-2222-4333-8444-555555555555.pdf"
    pdf_file = a.obj("PDFFile", pdfFileName=a.string(pdf_name), type=0, version=2)
    layout = a.array([
        a.dict({"kPageLayoutDocumentPageNumberKey": 1, "kPageLayoutPDFFileKey": pdf_file,
                "kPageLayoutPDFPageNumberKey": 1}, indexed=True),
        a.dict({"kPageLayoutDocumentPageNumberKey": 2, "kPageLayoutPDFPageNumberKey": 0x7FFFFFFFFFFFFFFF}, indexed=True),
    ], indexed=True)

    image = a.obj("ImageMediaObject",
                  documentOrigin=a.string("{150, %g}" % (page2_top + 650)),
                  documentContentOrigin=a.string("{150, %g}" % (page2_top + 650)),
                  unscaledContentSize=a.string("{120, 60}"),
                  rotationDegrees=0.5,
                  figure=a.obj("Figure", FigureBackgroundObjectKey=a.obj("ImageObject",
                      kImageObjectSnapshotKey=a.obj("GLSnapshot", relativePath=a.string("Images/Image .png")))))
    # A JPEG on the PDF page, placed by documentContentOrigin only, shown at half size.
    photo = a.obj("ImageMediaObject",
                  documentContentOrigin=a.string("{400.0, 100.0}"),
                  unscaledContentSize=a.string("{200.0, 100.0}"),
                  contentScale=0.5,
                  figure=a.obj("Figure", FigureBackgroundObjectKey=a.obj("ImageObject",
                      kImageObjectSnapshotKey=a.obj("ImageSnapshot", relativePath=a.string("Images/photo.jpg")),
                      rect=a.string("{{0, 0}, {0, 0}}"))))
    box_text = a.dict({"stringKey": a.string("Box text\nsecond line"),
                       "subRangesKey": a.array([a.dict({
                           "subRangeRangeKey": a.string("{0, 20}"),
                           "subRangeFontKey": a.dict({"NSFontNameAttribute": a.string("HelveticaNeue"), "NSFontSizeAttribute": 20.0}),
                           "subRangeColorCrossPlatformKey": a.string("0.0,0.435294,1.0,1.0")})])})
    box = a.obj("TextBlockMediaObject",
                documentOrigin=a.string("{60, 300}"), documentContentOrigin=a.string("{60, 300}"),
                unscaledContentSize=a.string("{250, 80}"),
                textStore=a.obj("FormattedString", attributedString=box_text))

    rich = a.obj("FormattedString",
                 reflowState=a.obj("NBReflowStateLocked", pageWidthInDocumentCoordsKey=W),
                 pageLayoutArray=layout,
                 pdfFiles=a.array([pdf_file]),
                 mediaObjects=a.array([image, photo, box]),
                 attributedString=a.dict({"stringKey": a.string("\n\n")}),
                 **{"Handwriting Overlay": overlay})
    attrs = a.obj("PaperAttributes", paperIdentifier=a.string("Legacy:13"), paperSize=a.string("letter"),
                  paperSizingBehavior=a.string("lockedWidth:716.8:iPad"), lineStyle2=a.string("Lines:0.5"))
    model = a.obj("NBNoteTakingSessionDocumentPaperLayoutModel", documentPaperAttributes=attrs)
    root = a.obj("NoteTakingSession", richText=rich, sessionFormatVersion=9,
                 NBNoteTakingSessionDocumentPaperLayoutModelKey=model)
    session = a.dump(root)

    m = Archive()
    meta_root = m.dict({
        "noteName": m.string("Mixed fixture"),
        "noteSubject": m.string("Biology"),
        "uuidKey": m.string("ABCDEF00-0000-5000-8000-000000000042"),
        "noteCreationDateKey": m.date(700000000.0),
        "noteModifiedDateKey": m.date(700001000.0),
    })
    metadata = plistlib.dumps({"$version": 100000, "$archiver": "NSKeyedArchiver", "$top": {"root": meta_root},
                               "$objects": m.objects}, fmt=plistlib.FMT_BINARY)

    with zipfile.ZipFile(os.path.join(OUT, "mixed.note"), "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("Mixed fixture/Session.plist", session)
        z.writestr("Mixed fixture/metadata.plist", metadata)
        z.writestr("Mixed fixture/PDFs/" + pdf_name, tiny_pdf(792, 612))
        z.writestr(zipfile.ZipInfo("Mixed fixture/Images/Image .png"), tiny_png(24, 12))
        z.writestr("Mixed fixture/Images/photo.jpg", tiny_jpeg(200, 100))
    print("wrote", os.path.join(OUT, "mixed.note"), "pdf slot", pdf_slot)


if __name__ == "__main__":
    main()
