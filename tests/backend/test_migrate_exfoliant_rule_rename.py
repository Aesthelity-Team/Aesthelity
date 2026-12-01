"""The Firestore rename migration plans only the two documents it should touch."""

import unittest

from Backend import migrate_exfoliant_rule_rename as m


class PlanTests(unittest.TestCase):
    def test_fresh_database_creates_new_and_retires_old(self):
        self.assertEqual(
            m.plan({"reviewStatus": "approved"}, None, delete=False),
            [("create", m.NEW_ID), ("retire", m.OLD_ID)],
        )

    def test_delete_flag_removes_the_old_document(self):
        self.assertEqual(
            m.plan({"reviewStatus": "approved"}, {"reviewStatus": "approved"}, delete=True),
            [("delete", m.OLD_ID)],
        )

    def test_running_twice_does_nothing(self):
        self.assertEqual(m.plan({"reviewStatus": "retired"}, {"reviewStatus": "approved"}, delete=False), [])
        self.assertEqual(m.plan(None, {"reviewStatus": "approved"}, delete=False), [])

    def test_unapproved_new_document_is_fixed(self):
        self.assertEqual(m.plan(None, {"reviewStatus": "draft"}, delete=False), [("overwrite-as-approved", m.NEW_ID)])

    def test_the_seed_script_has_the_new_rule_and_not_the_old_one(self):
        self.assertEqual(m.new_record()["reviewStatus"], "approved")
        from Backend.seed_analysis_references import REFERENCES
        self.assertNotIn(m.OLD_ID, [r["referenceID"] for r in REFERENCES])


if __name__ == "__main__":
    unittest.main()
