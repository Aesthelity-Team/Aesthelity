"""The prompts live in one file. Versions must not change by accident, because a change re-researches saved results."""

from __future__ import annotations

import unittest

from Backend.agent import playbook

VERSIONS = {
    "explain": "explain-v3", "profile": "profile-v2", "resolve": "resolve-v2",
    "identify": "identify-v2", "label": "label-v1", "research": "research-v3",
}


class PromptsFileTests(unittest.TestCase):
    def test_every_lane_loads_with_its_version(self):
        for lane, version in VERSIONS.items():
            self.assertEqual(playbook.load(lane).version, version, lane)

    def test_each_prompt_starts_with_the_shared_sections_and_then_its_own_lane(self):
        text = playbook.load("profile").system
        self.assertIn("Calm, kind and plain", text)
        self.assertIn("Aesthelity ingredient agent", text)
        self.assertIn("work for people using the Aesthelity app", text)
        self.assertIn("pore-clogging", text)
        self.assertNotIn("Look up ONE ingredient", playbook.load("explain").system)

    def test_a_lane_never_sees_another_lanes_instructions(self):
        self.assertNotIn("alsoContains", playbook.load("explain").system)
        self.assertNotIn("howCommon", playbook.load("research").system)

    def test_an_unknown_lane_is_an_error(self):
        with self.assertRaises(ValueError):
            playbook.load("nope")


if __name__ == "__main__":
    unittest.main()
