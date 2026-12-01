"""The backend's time limits stay lined up with what the app and Cloud Run allow."""

from __future__ import annotations

import unittest

from Backend.agent import ai_normalization, anthropic_provider, timeouts

APP_ANALYSIS_WAIT = 150.0  # AccountDataAPI.analyze
APP_DEFAULT_WAIT = 30.0    # AuthenticatedAPIClient default
CLOUD_RUN_LIMIT = 160.0    # Backend/docs/CLOUD_RUN.md


class TimeoutTests(unittest.TestCase):
    def test_every_ai_call_default_comes_from_the_one_place(self):
        self.assertEqual(anthropic_provider.DEFAULT_TIMEOUT_SECONDS, timeouts.AI_CALL_SECONDS)
        self.assertEqual(ai_normalization.DEFAULT_TIMEOUT, timeouts.AI_CALL_SECONDS)
        self.assertEqual(ai_normalization.PROVIDER_DEADLINE_SECONDS, timeouts.AI_CALL_SECONDS)

    def test_a_single_ai_call_fits_inside_the_apps_normal_wait(self):
        self.assertLess(timeouts.AI_CALL_SECONDS, APP_DEFAULT_WAIT)

    def test_a_research_call_ends_before_the_app_stops_waiting_and_before_cloud_run_cuts_in(self):
        self.assertLess(timeouts.RESEARCH_CALL_SECONDS, APP_ANALYSIS_WAIT)
        self.assertLess(APP_ANALYSIS_WAIT, CLOUD_RUN_LIMIT)

    def test_the_cloud_run_doc_uses_the_limit_assumed_here(self):
        from pathlib import Path
        doc = (Path(__file__).resolve().parents[2] / "Backend" / "docs" / "CLOUD_RUN.md").read_text()
        self.assertIn(f"--timeout {int(CLOUD_RUN_LIMIT)}", doc)


if __name__ == "__main__":
    unittest.main()
