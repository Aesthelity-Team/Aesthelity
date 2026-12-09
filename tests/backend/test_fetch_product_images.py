"""Offline tests for the product image tool. No network, no Firebase."""
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

from Backend.agent import fetch_product_images as tool

PAGE = "https://shop.example.com/p/serum"
PRODUCT = {"id": "verified-x", "name": "Serum", "brand": "X", "source_url": PAGE}


def page(*meta):
    return "<html><head>" + "".join(meta) + "</head><body></body></html>"


class CandidateTests(unittest.TestCase):
    def test_prefers_og_image_and_resolves_relative_links(self):
        html = page('<meta name="twitter:image" content="https://cdn.example.com/t.jpg">',
                    '<meta property="og:image" content="/img/serum.jpg?w=600&amp;h=600">')
        self.assertEqual(tool.candidate_images(html, PAGE),
                         ["https://shop.example.com/img/serum.jpg?w=600&h=600", "https://cdn.example.com/t.jpg"])

    def test_rejects_http_logos_and_credentials(self):
        html = page('<meta property="og:image" content="http://cdn.example.com/a.jpg">',
                    '<meta property="og:image" content="https://cdn.example.com/site-logo.png">',
                    '<meta property="og:image" content="https://u:p@cdn.example.com/a.jpg">',
                    '<meta property="og:image" content="https://cdn.example.com/no-image.png">')
        self.assertEqual(tool.candidate_images(html, PAGE), [])

    def test_reads_json_ld_image(self):
        html = ('<script type="application/ld+json">{"@type":"Product","image":["https://cdn.example.com/p.jpg"]}'
                "</script>")
        self.assertEqual(tool.candidate_images(html, PAGE), ["https://cdn.example.com/p.jpg"])

    def test_bad_json_ld_is_ignored(self):
        self.assertEqual(tool.candidate_images('<script type="application/ld+json">{oops</script>', PAGE), [])


class ProposeTests(unittest.TestCase):
    def fetcher(self, pages):
        def fetch(url):
            if url not in pages:
                raise ValueError("could not fetch")
            return pages[url]
        return fetch

    def test_image_found_when_link_is_a_real_image(self):
        img = "https://cdn.example.com/p.jpg"
        fetch = self.fetcher({PAGE: (page(f'<meta property="og:image" content="{img}">').encode(), "text/html"),
                              img: (b"\xff\xd8data", "image/jpeg")})
        result = tool.propose_image(PRODUCT, fetch)
        self.assertEqual((result["verdict"], result["imageUrl"]), ("image-found", img))

    def test_html_masquerading_as_image_is_rejected(self):
        img = "https://cdn.example.com/p.jpg"
        fetch = self.fetcher({PAGE: (page(f'<meta property="og:image" content="{img}">').encode(), "text/html"),
                              img: (b"<html>", "text/html")})
        self.assertEqual(tool.propose_image(PRODUCT, fetch)["verdict"], "no-image")

    def test_unreachable_page_and_pages_without_images(self):
        self.assertEqual(tool.propose_image(PRODUCT, self.fetcher({}))["verdict"], "no-page")
        fetch = self.fetcher({PAGE: (b"<html></html>", "text/html")})
        self.assertEqual(tool.propose_image(PRODUCT, fetch)["verdict"], "no-image")


class FallbackTests(unittest.TestCase):
    OBF = {"id": "obf-3337875597333", "name": "Cleanser", "brand": "CeraVe", "source_url": PAGE}

    def fetcher(self, pages):
        def fetch(url):
            if url not in pages:
                raise ValueError("blocked")
            return pages[url]
        return fetch

    def test_blocked_page_falls_back_to_open_beauty_facts_for_obf_products(self):
        api = tool.OBF_API.format(barcode="3337875597333")
        img = "https://images.openbeautyfacts.org/images/products/front.jpg"
        fetch = self.fetcher({api: (json.dumps({"product": {"image_front_url": img}}).encode(), "application/json"),
                              img: (b"\xff\xd8", "image/jpeg")})
        result = tool.propose_image(self.OBF, fetch)
        self.assertEqual((result["verdict"], result["imageUrl"], result["imageSource"]),
                         ("image-found", img, "open-beauty-facts"))

    def test_no_fallback_for_other_products_or_unsafe_links(self):
        api = tool.OBF_API.format(barcode="3337875597333")
        bad = {api: (json.dumps({"product": {"image_front_url": "http://x.example/a.jpg"}}).encode(), "application/json")}
        self.assertEqual(tool.propose_image(self.OBF, self.fetcher(bad))["verdict"], "no-page")
        other = {**self.OBF, "id": "verified-cerave"}
        self.assertEqual(tool.propose_image(other, self.fetcher({}))["verdict"], "no-page")
        self.assertEqual(tool.propose_image(self.OBF, self.fetcher({}), use_open_beauty_facts=False)["verdict"], "no-page")


class FakeRef:
    def __init__(self, store, pid):
        self.store, self.pid, self.updates = store, pid, []

    def get(self):
        data = self.store.get(self.pid)
        return SimpleNamespace(exists=data is not None, to_dict=lambda: dict(data or {}), update_time=None)

    def update(self, values, option=None):
        self.store[self.pid].update(values)


class FakeDB:
    def __init__(self, store):
        self.store = store

    def collection(self, _):
        return SimpleNamespace(document=lambda pid: FakeRef(self.store, pid),
                               stream=lambda: [SimpleNamespace(id=k, to_dict=lambda v=v: dict(v))
                                               for k, v in self.store.items()])


def product(**extra):
    return {"is_fictional": False, "ingredient_list_status": "complete", "source_url": PAGE,
            "provenance": {"kind": "manually_verified"}, **extra}


class ApplyTests(unittest.TestCase):
    def proposal(self, pid="a", **extra):
        return {"productID": pid, "verdict": "image-found", "imageUrl": "https://cdn.example.com/p.jpg",
                "sourceUrl": PAGE, **extra}

    def test_only_verified_products_without_an_image_are_proposed(self):
        db = FakeDB({"a": product(), "b": product(image_url="https://cdn.example.com/old.jpg"),
                     "c": {**product(), "is_fictional": True},
                     "d": {**product(), "provenance": {"kind": "agent_found_auto_verified"}},
                     "e": {**product(), "ingredient_list_status": "partial"}})
        self.assertEqual([p["id"] for p in tool.verified_without_image(db)], ["a"])

    def test_apply_saves_only_approved_and_writes_a_backup(self):
        store = {"a": product(), "b": product()}
        with tempfile.TemporaryDirectory() as folder:
            backup = Path(folder) / "backup.json"
            saved = tool.run_apply(FakeDB(store), [self.proposal("a"), self.proposal("b")],
                                   approve={"a"}, all_found=False, backup=backup)
            self.assertEqual(saved, ["a"])
            self.assertEqual(store["a"]["image_url"], "https://cdn.example.com/p.jpg")
            self.assertNotIn("image_url", store["b"])
            self.assertEqual(json.loads(backup.read_text()), {"a": {"image_url": None}})

    def test_apply_skips_a_record_that_changed_since_review(self):
        store = {"a": {**product(), "source_url": "https://other.example.com/x"}}
        with tempfile.TemporaryDirectory() as folder:
            saved = tool.run_apply(FakeDB(store), [self.proposal("a")], approve=None, all_found=True,
                                   backup=Path(folder) / "b.json")
        self.assertEqual(saved, [])
        self.assertNotIn("image_url", store["a"])

    def test_skip_leaves_listed_products_out_of_all(self):
        store = {"a": product(), "b": product()}
        with tempfile.TemporaryDirectory() as folder:
            saved = tool.run_apply(FakeDB(store), [self.proposal("a"), self.proposal("b")], approve=None,
                                   all_found=True, skip={"a"}, backup=Path(folder) / "b.json")
        self.assertEqual(saved, ["b"])

    def test_set_saves_a_checked_image_link_and_rejects_bad_ones(self):
        import os
        img = "https://cdn.example.com/p.jpg"
        store = {"a": product()}
        ok = lambda url: (b"img", "image/png")
        old = os.getcwd()
        with tempfile.TemporaryDirectory() as folder:
            os.chdir(folder)
            try:
                self.assertEqual(tool.run_set(FakeDB(store), ok, "a", "http://cdn.example.com/p.jpg"), [])
                self.assertEqual(tool.run_set(FakeDB(store), lambda u: (b"<html>", "text/html"), "a", img), [])
                self.assertEqual(tool.run_set(FakeDB(store), ok, "missing", img), [])
                self.assertNotIn("image_url", store["a"])
                self.assertEqual(tool.run_set(FakeDB(store), ok, "a", img), ["a"])
                self.assertEqual(store["a"]["image_url"], img)
            finally:
                os.chdir(old)

    def test_walk_saves_pasted_links_skips_blanks_and_can_quit(self):
        import os
        store = {"a": product(), "b": product(), "c": product()}
        answers = iter(["https://cdn.example.com/a.jpg", "", "q"])
        opened, old = [], os.getcwd()
        with tempfile.TemporaryDirectory() as folder:
            os.chdir(folder)
            try:
                saved = tool.run_walk(FakeDB(store), lambda u: (b"img", "image/png"),
                                      ask=lambda _: next(answers), show=opened.append)
            finally:
                os.chdir(old)
        self.assertEqual(saved, ["a"])
        self.assertEqual(len(opened), 3)
        self.assertEqual(store["a"]["image_url"], "https://cdn.example.com/a.jpg")
        self.assertNotIn("image_url", store["b"])

    def test_walk_rejects_a_bad_paste_then_accepts_skip(self):
        import os
        store = {"a": product()}
        answers = iter(["not a link", ""])
        old = os.getcwd()
        with tempfile.TemporaryDirectory() as folder:
            os.chdir(folder)
            try:
                saved = tool.run_walk(FakeDB(store), lambda u: (b"img", "image/png"), ask=lambda _: next(answers))
            finally:
                os.chdir(old)
        self.assertEqual(saved, [])
        self.assertNotIn("image_url", store["a"])

    def test_import_saves_good_rows_in_one_batch_and_reports_bad_ones(self):
        store = {"a": product(), "b": product(), "c": product(), "d": {**product(), "is_fictional": True}}
        rows = [{"id": "a", "image_url": "https://cdn.example.com/a.jpg"},
                {"id": "b", "image_url": "http://cdn.example.com/b.jpg"},
                {"id": "c", "image_url": ""},
                {"id": "d", "image_url": "https://cdn.example.com/d.jpg"},
                {"id": "zzz", "image_url": "https://cdn.example.com/z.jpg"}]
        with tempfile.TemporaryDirectory() as folder:
            backup = Path(folder) / "b.json"
            saved = tool.run_import(FakeDB(store), lambda u: (b"img", "image/png"), rows,
                                    trust_links=False, backup=backup)
            self.assertEqual(saved, ["a"])
            self.assertEqual(set(json.loads(backup.read_text())), {"a"})
        self.assertEqual(store["a"]["image_url"], "https://cdn.example.com/a.jpg")
        for other in "bcd":
            self.assertNotIn("image_url", store[other])

    def test_import_link_check_can_be_trusted_but_https_is_still_required(self):
        def blocked(url):
            raise ValueError("403")
        store = {"a": product(), "b": product()}
        rows = [{"id": "a", "image_url": "https://cdn.example.com/a.jpg"},
                {"id": "b", "image_url": "ftp://cdn.example.com/b.jpg"}]
        with tempfile.TemporaryDirectory() as folder:
            self.assertEqual(tool.run_import(FakeDB(store), blocked, rows, trust_links=False,
                                             backup=Path(folder) / "x.json"), [])
            self.assertEqual(tool.run_import(FakeDB(store), blocked, rows, trust_links=True,
                                             backup=Path(folder) / "y.json"), ["a"])

    def test_nothing_not_found_is_ever_applied(self):
        store = {"a": product()}
        miss = {**self.proposal("a"), "verdict": "no-image", "imageUrl": None}
        self.assertEqual(tool.run_apply(FakeDB(store), [miss], approve=None, all_found=True,
                                        backup=Path("/nonexistent/never-written.json")), [])


if __name__ == "__main__":
    unittest.main()
