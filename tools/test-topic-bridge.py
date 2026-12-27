"""Protocol tests only: no Codex account, inference, or external network requests."""
import base64
import copy
from concurrent.futures import ThreadPoolExecutor
import http.client
import importlib.util
import json
from pathlib import Path
import subprocess
import threading
import unittest
from unittest.mock import patch

path = Path(__file__).resolve().parents[1] / 'Inkwell.swiftpm/Resources/TopicBridge/inkwell_topic_bridge.py'
spec = importlib.util.spec_from_file_location('topic_bridge', path)
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)
CATALOG = {'code': 'WME02', 'name': 'Mechanics 2', 'syllabusURL': '', 'topics': [
    {'id': 'mass', 'name': 'Centres of mass', 'keywords': []},
    {'id': 'statics', 'name': 'Statics of rigid bodies', 'keywords': []}]}
REQUEST = {'catalog': CATALOG, 'paperTitle': 'Test', 'pictures': [],
           'questions': [{'id': 'q1', 'label': 'Q1', 'text': 'A lamina hangs in equilibrium.'}]}
RESULT = {'catalog': CATALOG, 'assignments': [{'id': 'q1', 'topicIDs': ['mass', 'statics'], 'needsReview': False}]}


class BridgeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = bridge.ThreadingHTTPServer(('127.0.0.1', 0), bridge.Handler)
        cls.server.access_token = 'protocol-test-token'
        cls.server.codex_executable = 'not-invoked'
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=2)

    def request(self, body=REQUEST, token='protocol-test-token', length=None, path='/classify'):
        connection = http.client.HTTPConnection('127.0.0.1', self.server.server_port, timeout=3)
        data = json.dumps(body).encode()
        headers = {'Content-Type': 'application/json', 'Authorization': 'Bearer ' + token}
        if length is not None:
            headers['Content-Length'] = str(length)
        connection.request('POST', path, body=data, headers=headers)
        response = connection.getresponse()
        result = response.status, json.loads(response.read())
        connection.close()
        return result

    def test_pdf_detection_rejects_invalid_input(self):
        for value in ({}, {"pdf": "bm90IHBkZg==", "pageCount": 1}, {"pdf": "JVBERi0=", "pageCount": 0}):
            with self.assertRaises(ValueError):
                bridge.detect_pdf(value)

    def test_full_pdf_reaches_codex_as_a_temporary_file(self):
        pdf = b"%PDF-1.7\nexample"
        body = {"pdf": base64.b64encode(pdf).decode(), "pageCount": 2}
        result = {"portions": [{"number": 1, "page": 2, "top": 0.1, "bottom": 0.9}]}
        sent_paths = []

        def run(command, *, cwd, input, **kwargs):
            paper = cwd / "paper.pdf"
            sent_paths.append(paper)
            self.assertEqual(paper.read_bytes(), pdf)
            self.assertIn(str(paper), input)
            output = Path(command[command.index("--output-last-message") + 1])
            output.write_text(json.dumps(result), encoding="utf-8")
            return subprocess.CompletedProcess(command, 0)

        with patch.object(bridge.subprocess, "run", side_effect=run):
            self.assertEqual(self.request(body, path="/detect-pdf"), (200, result))
        self.assertEqual(len(sent_paths), 1)
        self.assertFalse(sent_paths[0].exists())

    def test_multiple_topics_survive(self):
        self.assertEqual(bridge.validate_result(RESULT, REQUEST)['assignments'][0]['topicIDs'], ['mass', 'statics'])

    def test_unknown_question_and_topic_are_rejected(self):
        for field, value in [('id', 'other-question'), ('topicIDs', ['invented'])]:
            result = copy.deepcopy(RESULT)
            result['assignments'][0][field] = value
            with self.assertRaises(ValueError):
                bridge.validate_result(result, REQUEST)

    def test_missing_question_is_rejected(self):
        result = copy.deepcopy(RESULT)
        result['assignments'] = []
        with self.assertRaises(ValueError):
            bridge.validate_result(result, REQUEST)

    def test_new_topics_can_be_added_and_assigned(self):
        result = copy.deepcopy(RESULT)
        result["catalog"]["topics"].append({"id": "equilibrium", "name": "Equilibrium", "keywords": []})
        result["assignments"][0]["topicIDs"].append("equilibrium")
        self.assertEqual(bridge.validate_result(result, REQUEST), result)

    def test_renamed_catalog_topic_is_rejected(self):
        result = copy.deepcopy(RESULT)
        result["catalog"]["topics"][0]["name"] = "Changed"
        with self.assertRaises(ValueError):
            bridge.validate_result(result, REQUEST)

    def test_changed_catalog_ids_are_rejected(self):
        result = copy.deepcopy(RESULT)
        result['catalog']['topics'].reverse()
        with self.assertRaises(ValueError):
            bridge.validate_result(result, REQUEST)

    def test_foreign_picture_is_rejected(self):
        request = copy.deepcopy(REQUEST)
        request['pictures'] = [{'questionID': 'other', 'jpeg': '/9g='}]
        with self.assertRaises(ValueError):
            bridge.validate_request(request)

    def test_unauthorized_requests_never_invoke_codex(self):
        with patch.object(bridge, 'classify') as classify:
            self.assertEqual(self.request(token='wrong')[0], 401)
            classify.assert_not_called()

    def test_success_returns_structured_result(self):
        with patch.object(bridge, 'classify', return_value=RESULT):
            self.assertEqual(self.request(), (200, RESULT))

    def test_oversized_request_is_rejected_before_inference(self):
        with patch.object(bridge, 'classify') as classify:
            self.assertEqual(self.request(length=10_000_001)[0], 413)
            classify.assert_not_called()

    def test_two_requests_enter_classification_concurrently(self):
        both_started = threading.Barrier(2, timeout=2)

        def classify(request, executable):
            both_started.wait()
            result = copy.deepcopy(RESULT)
            result["assignments"][0]["id"] = request["questions"][0]["id"]
            return result

        other = copy.deepcopy(REQUEST)
        other["questions"][0]["id"] = "q2"
        with patch.object(bridge, "classify", side_effect=classify):
            with ThreadPoolExecutor(max_workers=2) as pool:
                first = pool.submit(self.request, REQUEST)
                second = pool.submit(self.request, other)
                first_status, first_result = first.result(timeout=5)
                second_status, second_result = second.result(timeout=5)
        self.assertEqual((first_status, second_status), (200, 200))
        self.assertEqual(first_result["assignments"][0]["id"], "q1")
        self.assertEqual(second_result["assignments"][0]["id"], "q2")

    def test_bridge_can_process_another_request_after_timeout(self):
        with patch.object(bridge, 'classify', side_effect=subprocess.TimeoutExpired('codex', 150)):
            self.assertEqual(self.request()[0], 504)
        with patch.object(bridge, 'classify', return_value=RESULT):
            self.assertEqual(self.request()[0], 200)


if __name__ == '__main__':
    unittest.main()
