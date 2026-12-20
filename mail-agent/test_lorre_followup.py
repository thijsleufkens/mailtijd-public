"""Tests voor lorre_followup.py (unittest, geen netwerk)."""

from __future__ import annotations

import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stdout
from datetime import datetime, timedelta, timezone
from email import message_from_bytes

import lorre_followup as lf

NOW = datetime(2025, 2, 1, 12, 0, 0, tzinfo=timezone.utc)
ME = "thijs@datawijs.nl"

SPEAKERS = [
    {"id": "S1", "displayName": "Jan Jansen", "isUserRenamed": True},   # renamed -> persoon
    {"id": "S2", "displayName": "Spreker 2", "isUserRenamed": False},    # S-id -> geen persoon
    {"id": "UNK", "displayName": "Unknown", "isUserRenamed": False},     # UNK -> geen persoon
    {"id": "S3", "displayName": "Thijs", "isUserRenamed": True},         # de gebruiker zelf
]

SEGMENTS = [
    {"startMs": 0, "endMs": 1000, "text": "Hallo Jan,", "speakerId": "S3"},
    {"startMs": 1000, "endMs": 2000, "text": "Hallo Thijs,", "speakerId": "S1"},
    {"startMs": 2000, "endMs": 3000, "text": "We spreken af.", "speakerId": "S9"},
]

NO_PEOPLE_SPEAKERS = [
    {"id": "S2", "displayName": "Spreker 2", "isUserRenamed": False},
    {"id": "UNK", "displayName": "Unknown", "isUserRenamed": False},
]


def meeting_json(sid, title, recorded_at, speakers=None, segments=None, created_at=False):
    session = {"id": sid, "title": title}
    session["createdAt" if created_at else "recordedAt"] = recorded_at
    return {
        "exportedAt": "2025-02-01T09:00:00Z",
        "session": session,
        "transcript": {
            "segments": SEGMENTS if segments is None else segments,
            "speakers": SPEAKERS if speakers is None else speakers,
        },
    }


def write_json(dirpath, filename, data):
    path = os.path.join(dirpath, filename)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f)
    return path


class FakeImap:
    """Nep-imap: list() geeft een Drafts-map, append() onthoudt aanroepen."""

    def __init__(self):
        self.appends = []
        self.list_calls = 0

    def list(self):
        self.list_calls += 1
        return ("OK", [b'(\\HasNoChildren \\Drafts) "/" "Drafts"'])

    def append(self, mailbox, flags, date_time, message):
        self.appends.append((mailbox, flags, date_time, message))
        return ("OK", [b"APPEND completed"])


class FakeImapZonderDraftsFlag(FakeImap):
    def list(self):
        self.list_calls += 1
        return ("OK", [b'(\\HasNoChildren) "/" "INBOX"'])


class FakeImapSoverin(FakeImap):
    """Soverin zet de mapnaam niet tussen aanhalingstekens."""
    def list(self):
        self.list_calls += 1
        return ("OK", [b'(\\HasNoChildren) "/" INBOX',
                       b'(\\HasNoChildren \\UnMarked \\Drafts) "/" Drafts'])


class FakeImapAppendNO(FakeImap):
    def append(self, mailbox, flags, date_time, message):
        return ("NO", [b"Invalid mailbox name"])


class DraftsFolderTests(unittest.TestCase):
    def test_ongequote_naam(self):
        self.assertEqual(lf._find_drafts_folder(FakeImapSoverin()), "Drafts")

    def test_gequote_naam_met_spatie(self):
        self.assertEqual(lf._mailbox_name('(\\Drafts) "/" "Mijn concepten"'), "Mijn concepten")

    def test_nil_scheidingsteken(self):
        self.assertEqual(lf._mailbox_name('(\\Drafts) NIL Drafts'), "Drafts")


class LoadMeetingTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = self.tmp.name

    def test_personen_en_tekst(self):
        path = write_json(self.dir, "m1.json",
                          meeting_json("m1", "Kennismaking", "2025-01-30T10:00:00Z"))
        m = lf.load_meeting(path)
        self.assertIsNotNone(m)
        self.assertEqual(m["id"], "m1")
        self.assertEqual(m["title"], "Kennismaking")
        self.assertEqual(m["recorded_at"],
                         datetime(2025, 1, 30, 10, 0, tzinfo=timezone.utc))
        self.assertIsNotNone(m["recorded_at"].tzinfo)
        # alleen Jan Jansen telt: S2 (S-id), UNK en Thijs (gebruiker zelf) vallen af
        self.assertEqual(m["people"], ["Jan Jansen"])
        self.assertIn("Jan Jansen: Hallo Thijs,", m["text"])
        self.assertIn("Thijs: Hallo Jan,", m["text"])
        self.assertIn("Spreker: We spreken af.", m["text"])

    def test_created_at_fallback(self):
        path = write_json(self.dir, "m2.json",
                          meeting_json("m2", "Follow-up", "2025-01-29T09:30:00+01:00",
                                       created_at=True))
        m = lf.load_meeting(path)
        self.assertIsNotNone(m)
        self.assertEqual(m["recorded_at"].utcoffset(), timedelta(hours=1))

    def test_fouten_geven_none(self):
        bad = os.path.join(self.dir, "broken.json")
        with open(bad, "w", encoding="utf-8") as f:
            f.write("{ geen json")
        self.assertIsNone(lf.load_meeting(bad))
        self.assertIsNone(lf.load_meeting(write_json(self.dir, "leeg.json", {"foo": "bar"})))
        self.assertIsNone(lf.load_meeting(os.path.join(self.dir, "bestaat-niet.json")))

    def test_tekst_max_12000_tekens(self):
        segments = [{"startMs": 0, "endMs": 1, "text": "x" * 13000, "speakerId": "S1"}]
        path = write_json(self.dir, "groot.json",
                          meeting_json("g1", "Groot", "2025-01-30T10:00:00Z",
                                       segments=segments))
        m = lf.load_meeting(path)
        self.assertIsNotNone(m)
        self.assertEqual(len(m["text"]), 12000)


class PendingTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = self.tmp.name
        write_json(self.dir, "a.json", meeting_json("a", "Oudste", "2025-01-20T10:00:00Z"))
        write_json(self.dir, "b.json", meeting_json("b", "Nieuwste", "2025-01-25T10:00:00Z"))
        # 20 dagen oud -> valt buiten de standaard 14 dagen
        write_json(self.dir, "c.json", meeting_json("c", "Te oud", "2025-01-12T12:00:00Z"))
        write_json(self.dir, "d.json", meeting_json("d", "Zonder personen", "2025-01-28T10:00:00Z",
                                                    speakers=NO_PEOPLE_SPEAKERS))
        write_json(self.dir, "e.json", meeting_json("e", "Al gedaan", "2025-01-29T10:00:00Z"))
        with open(os.path.join(self.dir, "broken.json"), "w", encoding="utf-8") as f:
            f.write("{")
        with open(os.path.join(self.dir, "notities.txt"), "w", encoding="utf-8") as f:
            f.write("geen json")

    def test_selectie_en_volgorde(self):
        result = lf.pending(self.dir, {"e"}, NOW)
        # c (te oud), d (geen personen), e (done) en broken.json vallen af; oudste eerst
        self.assertEqual([m["id"] for m in result], ["a", "b"])

    def test_days_parameter(self):
        result = lf.pending(self.dir, set(), NOW, days=30)
        ids = [m["id"] for m in result]
        self.assertIn("c", ids)       # 20 dagen oud valt binnen 30 dagen
        self.assertNotIn("d", ids)    # nog steeds geen personen


class DraftMessageTests(unittest.TestCase):
    def test_headers_en_body(self):
        meeting = {
            "id": "abc123",
            "title": "Kennismaking Datawijs",
            "recorded_at": NOW,
            "people": ["Jan Jansen"],
            "text": "Jan Jansen: Hallo",
        }
        body = "Beste Jan,\n\nBedankt voor het gesprek.\n\nGroet, Thijs"
        msg = lf.draft_message(meeting, body, ME)
        self.assertEqual(msg["From"], f"Thijs Leufkens <{ME}>")
        self.assertIsNone(msg["To"])
        self.assertEqual(msg["Subject"], "Follow-up: Kennismaking Datawijs")
        self.assertEqual(msg["X-Mailtijd-Lorre"], "abc123")
        self.assertEqual(msg.get_content_type(), "text/plain")
        self.assertEqual(msg.get_content_charset(), "utf-8")
        self.assertIn("Beste Jan", msg.get_content())
        self.assertIn("Groet, Thijs", msg.get_content())


class BuildPromptTests(unittest.TestCase):
    def test_prompt_inhoud(self):
        meeting = {
            "id": "abc123",
            "title": "Kennismaking",
            "recorded_at": datetime(2025, 1, 30, 10, 0, tzinfo=timezone.utc),
            "people": ["Jan Jansen", "Piet Pietersen"],
            "text": "Jan Jansen: Hallo\nThijs: Hoi",
        }
        prompt = lf.build_prompt(meeting)
        self.assertIn("Thijs Leufkens (Datawijs)", prompt)
        self.assertIn("Jan Jansen, Piet Pietersen", prompt)
        self.assertIn("'Kennismaking'", prompt)
        self.assertIn("30-01-2025", prompt)
        self.assertIn("Groet, Thijs", prompt)
        self.assertIn("Alleen de mailtekst, geen onderwerpregel", prompt)
        self.assertIn("Verzin niets wat niet in het gesprek staat", prompt)
        self.assertTrue(prompt.endswith(meeting["text"]))


class ProcessTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = self.tmp.name
        write_json(self.dir, "m1.json", meeting_json("m1", "Kennismaking", "2025-01-30T10:00:00Z"))

    def test_maakt_concept_en_vult_state(self):
        imap = FakeImap()
        state = {}
        prompts = []

        def ask(prompt):
            prompts.append(prompt)
            return "Beste Jan, ..."

        with redirect_stdout(io.StringIO()):
            count = lf.process(imap, self.dir, state, ask, ME, False, NOW)
        self.assertEqual(count, 1)
        self.assertEqual(len(imap.appends), 1)
        mailbox, flags, date_time, raw = imap.appends[0]
        self.assertEqual(mailbox, "Drafts")
        self.assertEqual(flags, "(\\Draft)")
        self.assertIsNone(date_time)
        parsed = message_from_bytes(raw)
        self.assertEqual(parsed["X-Mailtijd-Lorre"], "m1")
        self.assertEqual(parsed["Subject"], "Follow-up: Kennismaking")
        self.assertEqual(parsed["From"], f"Thijs Leufkens <{ME}>")
        self.assertIsNone(parsed["To"])
        self.assertEqual(state["lorre_done"], ["m1"])
        self.assertEqual(len(prompts), 1)
        self.assertIn("Kennismaking", prompts[0])

    def test_soverin_mapnaam_ongequote(self):
        imap = FakeImapSoverin()
        with redirect_stdout(io.StringIO()):
            lf.process(imap, self.dir, {}, lambda p: "Beste Jan, ...", ME, False, NOW)
        self.assertEqual(imap.appends[0][0], "Drafts")

    def test_append_no_markeert_niet_als_klaar(self):
        state = {}
        with redirect_stdout(io.StringIO()), self.assertRaises(RuntimeError):
            lf.process(FakeImapAppendNO(), self.dir, state, lambda p: "Beste Jan, ...", ME, False, NOW)
        self.assertNotIn("lorre_done", state)

    def test_dry_doet_niets(self):
        imap = FakeImap()
        state = {}
        with redirect_stdout(io.StringIO()):
            count = lf.process(imap, self.dir, state, lambda p: "Beste Jan, ...", ME, True, NOW)
        self.assertEqual(count, 0)
        self.assertEqual(imap.appends, [])
        self.assertEqual(imap.list_calls, 0)
        self.assertNotIn("lorre_done", state)

    def test_ask_none_geeft_geen_append_en_geen_state(self):
        imap = FakeImap()
        state = {}
        with redirect_stdout(io.StringIO()):
            count = lf.process(imap, self.dir, state, lambda p: None, ME, False, NOW)
        self.assertEqual(count, 0)
        self.assertEqual(imap.appends, [])
        self.assertNotIn("lorre_done", state)

    def test_stopt_bij_lege_tekst(self):
        write_json(self.dir, "m2.json", meeting_json("m2", "Tweede", "2025-01-31T10:00:00Z"))
        imap = FakeImap()
        state = {}
        antwoorden = iter(["Beste Jan, ...", "   "])
        with redirect_stdout(io.StringIO()):
            count = lf.process(imap, self.dir, state, lambda p: next(antwoorden), ME, False, NOW)
        self.assertEqual(count, 1)
        self.assertEqual(len(imap.appends), 1)
        self.assertEqual(state["lorre_done"], ["m1"])  # m1 is ouder dan m2

    def test_max_drie_per_run(self):
        for i in range(2, 6):
            write_json(self.dir, f"m{i}.json",
                       meeting_json(f"m{i}", f"Gesprek {i}", f"2025-01-{20 + i}T10:00:00Z"))
        imap = FakeImap()
        state = {}
        with redirect_stdout(io.StringIO()):
            count = lf.process(imap, self.dir, state, lambda p: "Beste Jan, ...", ME, False, NOW)
        self.assertEqual(count, 3)
        self.assertEqual(len(imap.appends), 3)
        self.assertEqual(len(state["lorre_done"]), 3)

    def test_slaat_reeds_gedane_over(self):
        imap = FakeImap()
        state = {"lorre_done": ["m1"]}
        with redirect_stdout(io.StringIO()):
            count = lf.process(imap, self.dir, state, lambda p: "Beste Jan, ...", ME, False, NOW)
        self.assertEqual(count, 0)
        self.assertEqual(imap.appends, [])
        self.assertEqual(state["lorre_done"], ["m1"])

    def test_terugval_drafts_map(self):
        imap = FakeImapZonderDraftsFlag()
        state = {}
        with redirect_stdout(io.StringIO()):
            count = lf.process(imap, self.dir, state, lambda p: "Beste Jan, ...", ME, False, NOW)
        self.assertEqual(count, 1)
        self.assertEqual(imap.appends[0][0], "Drafts")


if __name__ == "__main__":
    unittest.main()
