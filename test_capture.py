import unittest
from unittest.mock import patch

import capture


class CaptureTests(unittest.TestCase):
    def mock_draft(self, profile):
        card = dict.fromkeys(capture.CARD["required"], "")
        card.update(deck=profile.deck, model=profile.cloze, tag="LabMed::Biochemistry",
                    text="A {{c1::first}} and {{c2::second}} example.", on_syllabus=True,
                    extra='Useful context.<br><a href="https://example.org/ref">Source</a>')
        return {"cards": [card], "withheld": False, "reason": "", "review": False}

    def test_standard_cloze_and_source(self):
        profile = capture.Profile()
        result = self.mock_draft(profile)
        source = "https://example.org/ref"
        note = capture.note_payload(result["cards"][0], [profile.deck], profile,
                                    {"Cloze": ["Text", "Back Extra", "Source"]}, source=source)
        self.assertNotIn(source, note["fields"]["Back Extra"])
        self.assertNotIn("Source", note["fields"]["Back Extra"])
        self.assertIn("Useful context.", note["fields"]["Back Extra"])
        self.assertIn(source, note["fields"]["Source"])

    def test_custom_extra_and_dedicated_reference(self):
        profile = capture.Profile(cloze="Custom Cloze")
        card = self.mock_draft(profile)["cards"][0]
        card.update(extra="Clarification here.<br>Source: lecture notes.",
                    lecture='<a href="https://example.org/lecture">Lecture</a>')
        note = capture.note_payload(card, [profile.deck], profile,
                                    {"Custom Cloze": ["Text", "Extra", "Lecture"]})
        self.assertNotIn("lecture notes", note["fields"]["Extra"])
        self.assertIn("https://example.org/lecture", note["fields"]["Lecture"])

    def test_fresh_install_can_save_multiple_cards_from_one_note(self):
        profile = capture.Profile()
        with patch.object(capture, "load_profile", return_value=profile), \
             patch.object(capture, "anki", side_effect=[["Default"], ["Text", "Back Extra"], 55]) as api, \
             patch.object(capture, "draft", return_value=self.mock_draft(profile)), \
             patch.object(capture, "duplicates", return_value={}), \
             patch.object(capture, "add_verified", return_value={"nid": 12, "cids": [34, 35]}):
            result = capture.execute({"text": "Example", "url": "https://example.org/ref"})
        self.assertEqual(result["ids"], "nid:12 cid:34\nnid:12 cid:35")
        self.assertEqual(result["history_notes"][0]["deck"], profile.deck)
        self.assertNotIn("example.org", result["history_notes"][0]["fields"]["Back Extra"])
        api.assert_any_call("createDeck", deck=profile.deck)


if __name__ == "__main__":
    unittest.main()
