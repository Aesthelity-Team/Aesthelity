"""Offline barcode tests exercise the GET router with a Firebase verifier stub."""
import unittest
from unittest.mock import Mock, patch

from Backend.analysis_api import APIHandler, AnalysisHTTPServer, _barcode_index, _barcode_key
from tests.backend.test_product_snapshot import ROW, load_snapshot_fixture


class BarcodeTests(unittest.TestCase):
    def handler(self, snapshot):
        db = Mock()
        db.collection.side_effect = AssertionError("barcode route touched Firestore")
        with patch("Backend.analysis_api.ThreadingHTTPServer.__init__"), patch(
            "Backend.analysis_api._barcode_index", wraps=_barcode_index
        ) as build_index:
            server = AnalysisHTTPServer(
                ("127.0.0.1", 0), db=db, app=None, catalog={}, database_id="test",
                demo_mode=True, product_snapshot=snapshot
            )
        self.assertEqual(build_index.call_count, int(snapshot is not None))

        def verify(token):
            if token == "test-signed-in":
                return {"uid": "isolated-test-user"}
            if token == "test-anonymous":
                return {"uid": "test-anonymous", "firebase": {"sign_in_provider": "anonymous"}}
            raise ValueError("unverified token")

        server.token_verifier = Mock(side_effect=verify)
        handler = object.__new__(APIHandler)
        handler.server = server
        handler._send = Mock()
        handler._list_products = Mock(side_effect=AssertionError("barcode route listed catalog"))
        handler._get_product = Mock(side_effect=AssertionError("barcode route loaded product through catalog"))
        return handler

    def lookup(self, handler, code, authorization="Bearer test-signed-in"):
        handler.path = f"/api/v1/barcodes/{code}"
        handler.headers = {"Authorization": authorization}
        handler.do_GET()
        handler._list_products.assert_not_called()
        handler._get_product.assert_not_called()
        self.assertEqual(handler.server.db.mock_calls, [])
        return handler._send.call_args.args

    def test_gtin_uses_ascii_text_and_check_digit(self):
        self.assertEqual(_barcode_key("036000291452"), "00036000291452")
        self.assertEqual(_barcode_key("0036000291452"), "00036000291452")
        self.assertEqual(_barcode_key("4006381333931"), "04006381333931")
        for bad in ("036000291451", "０36000291452", "+036000291452", " 036000291452", 36000291452):
            with self.subTest(bad=bad):
                self.assertIsNone(_barcode_key(bad))

    def test_complete_and_partial_matches_keep_catalog_id(self):
        snapshot = load_snapshot_fixture([
            dict(ROW, id="sheet-row", barcode="036000291452"),
            dict(ROW, id="obf-4006381333931", ingredient_list_status="partial"),
        ])
        handler = self.handler(snapshot)
        for code, status, product_id, coverage in (
            ("0036000291452", "matched", "sheet-row", "complete"),
            ("04006381333931", "partial", "obf-4006381333931", "partial"),
        ):
            with self.subTest(code=code):
                http, reply = self.lookup(handler, code)
                self.assertEqual(http, 200)
                self.assertEqual(reply["status"], status)
                self.assertEqual(reply["barcodeKey"], _barcode_key(code))
                self.assertEqual(reply["product"]["id"], product_id)
                self.assertEqual(reply["product"]["ingredientListStatus"], coverage)
                self.assertEqual(reply["snapshotVersion"], "test-v1")

    def test_explicit_metadata_takes_priority_and_obf_suffix_is_strict(self):
        snapshot = load_snapshot_fixture([
            dict(ROW, id="obf-0036000291452", barcode="4006381333931"),
            dict(ROW, id="obf-00036000291452", barcode=36000291452),
            dict(ROW, id="obf-036000291452-suffix"),
            dict(ROW, id="non-obf-036000291452"),
            dict(ROW, id="obf-036000291451"),
        ])
        handler = self.handler(snapshot)
        self.assertEqual(self.lookup(handler, "4006381333931")[1]["product"]["id"], "obf-0036000291452")
        status, reply = self.lookup(handler, "036000291452")
        self.assertEqual((status, reply["status"]), (200, "missing"))
        self.assertNotIn("product", reply)

    def test_ambiguous_missing_invalid_and_unavailable_are_distinct(self):
        handler = self.handler(load_snapshot_fixture([
            dict(ROW, id="obf-0036000291452"),
            dict(ROW, id="second-row", barcode="036000291452"),
        ]))
        status, reply = self.lookup(handler, "036000291452")
        self.assertEqual((status, reply["status"]), (200, "ambiguous"))
        self.assertNotIn("product", reply)
        self.assertEqual(self.lookup(handler, "4006381333931")[1]["status"], "missing")
        http, reply = self.lookup(handler, "036000291451")
        self.assertEqual((http, reply["error"]["code"]), (400, "INVALID_BARCODE"))
        http, reply = self.lookup(self.handler(None), "036000291452")
        self.assertEqual((http, reply["error"]["code"]), (503, "BARCODE_LOOKUP_UNAVAILABLE"))

    def test_signed_in_firebase_token_is_required_even_in_demo_mode(self):
        handler = self.handler(load_snapshot_fixture([ROW]))
        for authorization in ("", "Bearer rejected", "Bearer test-anonymous"):
            with self.subTest(authorization=authorization):
                self.assertEqual(self.lookup(handler, "036000291452", authorization)[0], 401)


if __name__ == "__main__":
    unittest.main()
