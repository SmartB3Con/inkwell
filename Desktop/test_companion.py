"""Real HTTP/store checks for pairing, note transfer, replacement and link delivery."""
import base64
from contextlib import closing
import http.client
import io
import json
from pathlib import Path
import tempfile
import threading
import unittest
import uuid

import pypdfium2 as pdfium
from inkwell_pc import PDF_LOCK, Server, Store


def pdf(pages=2):
    with PDF_LOCK, pdfium.PdfDocument.new() as doc:
        for _ in range(pages):
            page = doc.new_page(612, 792)
            page.close()
        output = io.BytesIO()
        doc.save(output)
        return output.getvalue()


class CompanionTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="inkwell-pc-test-")
        self.store = Store(self.temporary.name)
        self.server = Server(("127.0.0.1", 0), self.store)
        self.worker = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.worker.start()
        status, result = self.request("POST", "/v1/pair", json.dumps({"code": self.store.begin_pairing()}).encode(),
                                      {"Content-Type": "application/json"}, auth=False)
        self.assertEqual(status, 200)
        self.token = result["token"]

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.worker.join()
        self.temporary.cleanup()

    def request(self, method, path, data=None, headers=None, auth=True):
        headers = dict(headers or {})
        if auth:
            headers["X-Inkwell-Token"] = self.token
        client = http.client.HTTPConnection("127.0.0.1", self.server.server_port, timeout=5)
        try:
            client.request(method, path, body=data, headers=headers)
            response = client.getresponse()
            return response.status, json.loads(response.read())
        finally:
            client.close()

    def upload(self, note_id, data):
        return self.request("PUT", "/v1/notes/" + note_id, data,
                            {"Content-Type": "application/pdf", "X-Inkwell-Title": base64.b64encode("Mechanics • notes".encode()).decode()})

    def test_pairing_is_required_and_single_use(self):
        self.assertEqual(self.request("GET", "/v1/links", auth=False)[0], 401)
        self.assertEqual(self.request("POST", "/v1/pair", b'{"code":"wrong"}', {"Content-Type": "application/json"}, auth=False)[0], 400)
        self.assertTrue(self.store.authorized(self.token))
        self.assertNotIn(self.token, self.store.state_path.read_text())

    def test_expired_pairing_and_browser_origins_are_rejected(self):
        code = self.store.begin_pairing()
        self.store.code_until = 0
        self.assertEqual(self.request("POST", "/v1/pair", json.dumps({"code": code}).encode(), {"Content-Type": "application/json"}, auth=False)[0], 400)
        self.assertEqual(self.request("GET", "/v1/links", headers={"Origin": "https://example.com"})[0], 403)

    def test_note_round_trip_replacement_and_reopening(self):
        note_id = str(uuid.uuid4())
        status, response = self.upload(note_id, pdf())
        self.assertEqual((status, response["pages"]), (200, 2))
        reopened = Store(self.temporary.name)
        record = reopened.state["notes"][note_id]
        self.assertEqual(record["title"], "Mechanics • notes")
        self.assertEqual(reopened.state["lastNoteID"], note_id)
        with PDF_LOCK, pdfium.PdfDocument(str(Path(self.temporary.name) / "notes" / record["file"])) as doc:
            self.assertEqual(len(doc), 2)
            with closing(doc[0]) as page:
                bitmap = page.render(scale=0.2)
                self.assertGreater(bitmap.width, 0)
                bitmap.close()
        self.assertEqual(self.upload(note_id, pdf(1))[0], 200)
        self.assertEqual(len(self.store.state["notes"]), 1)
        self.assertEqual(Store(self.temporary.name).state["notes"][note_id]["pages"], 1)

    def test_invalid_note_preserves_previous_and_rejects_paths(self):
        note_id = str(uuid.uuid4())
        self.upload(note_id, pdf())
        saved = dict(self.store.state["notes"][note_id])
        self.assertEqual(self.upload(note_id, b"not a pdf")[0], 400)
        self.assertEqual(self.store.state["notes"][note_id], saved)
        self.assertEqual(self.upload("../../escape", pdf())[0], 400)
        self.assertFalse(list(Path(self.temporary.name).glob(".receiving-*")))

    def test_links_survive_reopen_and_only_web_urls_are_allowed(self):
        self.store.add_link("https://example.com/lesson?a=1&b=2")
        status, value = self.request("GET", "/v1/links")
        self.assertEqual(status, 200)
        self.assertEqual(value["links"][0]["url"], "https://example.com/lesson?a=1&b=2")
        self.assertEqual(Store(self.temporary.name).state["links"], value["links"])
        for bad in ["javascript:alert(1)", "file:///C:/secret", "https://user:pass@example.com"]:
            with self.assertRaises(ValueError):
                self.store.add_link(bad)

    def test_incomplete_transfer_keeps_existing_note(self):
        note_id = str(uuid.uuid4())
        self.upload(note_id, pdf())
        saved = dict(self.store.state["notes"][note_id])
        client = http.client.HTTPConnection("127.0.0.1", self.server.server_port, timeout=5)
        client.putrequest("PUT", "/v1/notes/" + note_id)
        for key, value in {"X-Inkwell-Token": self.token, "Content-Type": "application/pdf", "Content-Length": "5000"}.items():
            client.putheader(key, value)
        client.endheaders(b"%PDF-incomplete")
        client.sock.shutdown(1)
        self.assertEqual(client.getresponse().status, 400)
        client.close()
        self.assertEqual(self.store.state["notes"][note_id], saved)


if __name__ == "__main__":
    unittest.main()
