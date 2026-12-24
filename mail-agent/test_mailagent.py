import email
import email.policy
import json
import os
import tempfile
import unittest
from datetime import date, datetime, timedelta
from email.utils import format_datetime
from pathlib import Path
from unittest import mock

import mailagent
from mailagent import (Mail, followup, has_question, is_phishing, learned_rules, own_text,
                       parse, phishing_signals, rule, weekly_digest, workdays_between)


def mail(frm, subject, body="Hoi", extra=""):
    raw = f"From: {frm}\r\nTo: thijs@datawijs.nl\r\nSubject: {subject}\r\n{extra}Content-Type: text/plain; charset=utf-8\r\n\r\n{body}\r\n"
    return Mail("1", raw.encode())


def raw_mail(frm, to, subject, body="Hoi", extra=""):
    return (f"From: {frm}\r\nTo: {to}\r\nSubject: {subject}\r\n{extra}"
            f"Content-Type: text/plain; charset=utf-8\r\n\r\n{body}\r\n").encode()


def list_line(flags, name):
    return f'({flags}) "/" "{name}"'.encode()


class FakeIMAP:
    """Nep-IMAP: geen netwerk. Mappen met berichten, LIST, SEARCH via een handler,
    FETCH en STORE/APPEND worden geadministreerd."""

    def __init__(self, folders, list_lines, search_handler=None):
        self.folders = folders        # mapnaam -> {uid: (ruwe bytes, flags-string)}
        self.list_lines = list_lines  # ruwe LIST-regels (bytes)
        self.search_handler = search_handler or (lambda folder, crit: [])
        self.selected = None
        self.stores = []              # (map, uid, hoe, flags)
        self.appends = []             # (map, flags, bytes)

    def list(self):
        return "OK", self.list_lines

    def select(self, mailbox="INBOX", readonly=False):
        # Zoals een echte server: aanhalingstekens om de naam horen niet bij de naam.
        self.selected = mailbox[1:-1] if mailbox.startswith('"') and mailbox.endswith('"') else mailbox
        return "OK", [b"1"]

    def uid(self, command, *args):
        if command == "SEARCH":
            uids = self.search_handler(self.selected, args)
            return "OK", [b" ".join(u.encode() for u in uids)]
        if command == "FETCH":
            uid = args[0]
            raw, flags = self.folders[self.selected][uid]
            meta = f"{uid} (FLAGS ({flags}) BODY[] {{{len(raw)}}}".encode()
            return "OK", [(meta, raw), b")"]
        if command == "STORE":
            self.stores.append((self.selected, args[0], args[1], args[2]))
            return "OK", []
        raise AssertionError(f"onverwacht commando: {command}")

    def append(self, mailbox, flags, date_time, message):
        self.appends.append((mailbox, flags, message))
        return "OK", []

    def logout(self):
        return "OK", []


class Test(unittest.TestCase):
    def test_parse(self):
        self.assertEqual(parse('{"categorie": "notificatie", "belangrijk": false}'), ("melding", False, False, False))
        self.assertEqual(parse('```json\n{"categorie": "administratie", "belangrijk": true}\n```'), ("admin", True, False, False))
        self.assertEqual(parse('{"categorie": "actie", "belangrijk": false}'), ("actie", True, False, False))
        self.assertEqual(parse('{"categorie": "reclame", "belangrijk": false, "verdacht": true}'), ("reclame", False, True, False))
        self.assertEqual(parse('{"categorie": "reclame", "belangrijk": false, "verdacht": "ja"}'), ("reclame", False, False, False))
        self.assertEqual(parse('{"categorie": "reclame", "belangrijk": false, "koud": true}'), ("reclame", False, False, True))
        self.assertIsNone(parse('{"categorie": "onzin", "belangrijk": false}'))
        self.assertIsNone(parse("geen json"))

    def test_regels(self):
        self.assertEqual(rule(mail("Max via LinkedIn <invitations@linkedin.com>", "Max accepted your invitation")), ("melding", False))
        self.assertEqual(rule(mail("PBI-brief <thijs@datawijs.nl>", "PBI-brief 5: 17 video's")), ("kennis", False))
        self.assertEqual(rule(mail("Plop <thijs@datawijs.nl>", "Plop Nº 12: Sporen")), ("kennis", False))
        self.assertIsNone(rule(mail("Thijs <thijs@datawijs.nl>", "Canva opzeggen?")))
        self.assertIsNone(rule(mail("Thijs <thijs@example.nl>", "Plop")))
        self.assertEqual(rule(mail("De Dataverteller <the-art-of-data@mail.beehiiv.com>", "De kunst")), ("kennis", False))
        self.assertIsNone(rule(mail("Anna <anna@example.nl>", "Factuur Opleiding")))

    def test_phishing_godutch(self):
        # Nagebouwd op de echte: merk in de naam, ander domein, geen naam, deadline, gegevens.
        m = mail("GoDutch <sstee321@korcham.net>", "Profielupdate voor uw GoDutch-account",
                 body="Beste gebruiker,\n\nOm uw GoDutch-account actief te houden vragen wij u uw gegevens "
                      "te controleren vóór 22 december. Doet u dit niet binnen 48 uur, dan wordt uw account "
                      "opgeschort.\n\n[Gegevens controleren] https://godutch-verify.example/login\n\nGoDutch")
        self.assertEqual(phishing_signals(m), {"naam≠domein", "geen-naam", "urgentie", "gegevens"})
        self.assertTrue(is_phishing(m))

    def test_phishing_vreemd_adres_in_naam(self):
        m = mail('"service@ing.nl" <x@mailer-abc.ru>', "Bevestig uw gegevens",
                 body="Geachte klant, bevestig uw gegevens binnen 24 uur via de link.")
        self.assertTrue(is_phishing(m))

    def test_geen_phishing(self):
        # Echte nieuwsbrief via een mailingdienst: naam ≠ domein, maar geen gegevens-vraag.
        nieuwsbrief = mail("De Dataverteller <the-art-of-data@mail.beehiiv.com>", "De kunst van het vertellen",
                           body="Hoi Thijs, deze week drie lessen over grafieken. Lees verder op de site. "
                                "Laatste kans: early bird voor de cursus loopt af op vrijdag.")
        self.assertFalse(is_phishing(nieuwsbrief))
        # Echte beveiligingsmail van het eigen domein: gegevens-vraag, maar naam = domein en met naam.
        echt = mail("Moneybird <no-reply@moneybird.com>", "Controleer je gegevens",
                    body="Hoi Thijs, controleer je gegevens voor de btw-aangifte. Uiterlijk 31 januari.")
        self.assertFalse(is_phishing(echt))
        # Persoonlijke mail van een klant over inloggegevens.
        klant = mail("Jan Jansen <jan@klant.nl>", "Inloggegevens portaal",
                     body="Hoi Thijs, hierbij je inloggegevens voor het portaal. Graag vóór 5 jan instellen.")
        self.assertFalse(is_phishing(klant))

    def test_invoer(self):
        m = mail("Jan <jan@klant.nl>", "Vraag", body="Kijk op https://x.nl/a?b=1 graag")
        self.assertIn("[link]", m.prompt_input())
        self.assertIn("Onderwerp: Vraag", m.prompt_input())


class TestFollowup(unittest.TestCase):
    def setUp(self):
        patcher = mock.patch.dict(os.environ, {"IMAP_USER": "thijs@datawijs.nl"})
        patcher.start()
        self.addCleanup(patcher.stop)

    def _sent_imap(self, to="jan@klant.nl", body="Kun je dit bekijken?", days_old=10,
                   flags="", msgid="<m1@klant.nl>", inbox_uids=None, archief_uids=None):
        sent_date = format_datetime(datetime.now().astimezone() - timedelta(days=days_old))
        raw = raw_mail("Thijs <thijs@datawijs.nl>", to, "Vraagje", body,
                       extra=f"Date: {sent_date}\r\nMessage-ID: {msgid}\r\n")
        folders = {"Verzonden": {"1": (raw, flags)}, "INBOX": {}, "Archief": {}}
        lines = [list_line("\\HasNoChildren \\Sent", "Verzonden"),
                 list_line("\\HasNoChildren \\Archive", "Archief"),
                 list_line("\\HasNoChildren", "INBOX")]

        def handler(folder, crit):
            if folder == "Verzonden":
                return ["1"]
            if folder == "INBOX":
                return inbox_uids or []
            if folder == "Archief":
                return archief_uids or []
            return []
        return FakeIMAP(folders, lines, handler)

    def test_vraag_herkenning(self):
        self.assertTrue(has_question("Kun je dit bekijken?"))           # met ?
        self.assertTrue(has_question("Zou je dit willen bekijken"))     # zonder ?, wel vraagwoorden
        self.assertTrue(has_question("Laat je weten of het lukt"))
        self.assertTrue(has_question("Let me know what you think"))
        self.assertFalse(has_question("Hierbij de rapportage ter info."))

    def test_geciteerde_vraag_telt_niet(self):
        m = mail("Jan <jan@klant.nl>", "Vraag",
                 body="Hoi Thijs,\n\nZie je hieronder.\n\n"
                      "Op ma 13 jan 2025 om 10:00 schreef Jan <jan@klant.nl>:\n> Kun je dit nog doen?\n")
        self.assertFalse(has_question(own_text(m.msg)))
        m2 = mail("Jan <jan@klant.nl>", "Vraag",
                  body="Hoi Thijs,\n\nAlles goed?\n\n> Eerdere vraag?\n")
        self.assertTrue(has_question(own_text(m2.msg)))
        m3 = mail("Jan <jan@klant.nl>", "Vraag",
                  body="Hoi\n\n-----Original Message-----\nVan: Jan\n> Wat vind je?\n")
        self.assertFalse(has_question(own_text(m3.msg)))
        m4 = mail("Jan <jan@klant.nl>", "Vraag",
                  body="Hoi\n\nOn Mon, 13 Jan 2025 at 10:00 Jan <jan@klant.nl> wrote:\n> Kun je dit?\n")
        self.assertFalse(has_question(own_text(m4.msg)))

    def test_werkdagen(self):
        # vrijdag 3 jan 2025 + 5 werkdagen = vrijdag 10 jan 2025
        self.assertEqual(workdays_between(date(2025, 1, 3), date(2025, 1, 10)), 5)
        self.assertEqual(workdays_between(date(2025, 1, 3), date(2025, 1, 9)), 4)
        # maandag 6 jan + 5 werkdagen = maandag 13 jan
        self.assertEqual(workdays_between(date(2025, 1, 6), date(2025, 1, 13)), 5)
        # weekend telt niet mee
        self.assertEqual(workdays_between(date(2025, 1, 3), date(2025, 1, 5)), 0)

    def test_zet_wacht_bij_open_vraag(self):
        imap = self._sent_imap()
        followup(imap, dry=False)
        self.assertEqual(imap.stores, [("Verzonden", "1", "+FLAGS.SILENT", "($MT_wacht)")])

    def test_te_nieuw_geen_wacht(self):
        imap = self._sent_imap(days_old=2)
        followup(imap, dry=False)
        self.assertEqual(imap.stores, [])

    def test_zonder_vraag_geen_wacht(self):
        imap = self._sent_imap(body="Hierbij de rapportage.\n\nGroet, Thijs")
        followup(imap, dry=False)
        self.assertEqual(imap.stores, [])

    def test_noreply_overgeslagen(self):
        imap = self._sent_imap(to="noreply@klant.nl")
        followup(imap, dry=False)
        self.assertEqual(imap.stores, [])
        imap = self._sent_imap(to="no-reply@klant.nl")
        followup(imap, dry=False)
        self.assertEqual(imap.stores, [])

    def test_eigen_adres_overgeslagen(self):
        imap = self._sent_imap(to="thijs@datawijs.nl")
        followup(imap, dry=False)
        self.assertEqual(imap.stores, [])

    def test_digiboox_overgeslagen(self):
        imap = self._sent_imap(to="iemand@app.digiboox.app")
        followup(imap, dry=False)
        self.assertEqual(imap.stores, [])

    def test_zonder_ontvangers_overgeslagen(self):
        imap = self._sent_imap(to="")
        followup(imap, dry=False)
        self.assertEqual(imap.stores, [])

    def test_bij_antwoord_niet_zetten(self):
        imap = self._sent_imap(inbox_uids=["9"])
        followup(imap, dry=False)
        self.assertEqual(imap.stores, [])

    def test_wacht_weg_bij_antwoord(self):
        imap = self._sent_imap(flags="$MT_wacht", inbox_uids=["9"])
        followup(imap, dry=False)
        self.assertEqual(imap.stores, [("Verzonden", "1", "-FLAGS.SILENT", "($MT_wacht)")])

    def test_wacht_blijft_zonder_antwoord(self):
        imap = self._sent_imap(flags="$MT_wacht")
        followup(imap, dry=False)
        self.assertEqual(imap.stores, [])

    def test_dry_run_zet_niets(self):
        imap = self._sent_imap()
        followup(imap, dry=True)
        self.assertEqual(imap.stores, [])
        imap = self._sent_imap(flags="$MT_wacht", inbox_uids=["9"])
        followup(imap, dry=True)
        self.assertEqual(imap.stores, [])


class TestLearned(unittest.TestCase):
    def _imap(self, corrections):
        """corrections: (uid, from, subject, categorie) in INBOX, oplopend in uid (oud→nieuw)."""
        folders = {"INBOX": {}, "Archief": {}}
        for uid, frm, subj, cat in corrections:
            folders["INBOX"][uid] = (raw_mail(frm, "thijs@datawijs.nl", subj),
                                     f"$MT_handmatig {mailagent.PREFIX}{cat}")
        lines = [list_line("\\HasNoChildren", "INBOX"),
                 list_line("\\HasNoChildren \\Archive", "Archief")]

        def handler(folder, crit):
            if folder == "INBOX" and "$MT_handmatig" in crit:
                return [uid for uid, *_ in corrections]
            return []
        return FakeIMAP(folders, lines, handler)

    def test_adresregel_nieuwste_wint(self):
        imap = self._imap([
            ("1", "Jan <jan@klant.nl>", "Oude correctie", "kennis"),
            ("2", "Jan <jan@klant.nl>", "Nieuwe correctie", "actie"),
        ])
        self.assertEqual(learned_rules(imap).get("jan@klant.nl"), "actie")

    def test_domeinregel_bij_twee_gelijke(self):
        imap = self._imap([
            ("1", "Jan <jan@voorbeeld.nl>", "Een", "klant"),
            ("2", "Piet <piet@voorbeeld.nl>", "Twee", "klant"),
        ])
        rules = learned_rules(imap)
        self.assertEqual(rules.get("@voorbeeld.nl"), "klant")
        self.assertEqual(rules.get("jan@voorbeeld.nl"), "klant")

    def test_geen_domeinregel_bij_freemail(self):
        imap = self._imap([
            ("1", "Jan <jan@gmail.com>", "Een", "klant"),
            ("2", "Piet <piet@gmail.com>", "Twee", "klant"),
        ])
        rules = learned_rules(imap)
        self.assertNotIn("@gmail.com", rules)
        self.assertEqual(rules.get("jan@gmail.com"), "klant")

    def test_eigen_adres_geeft_geen_regel(self):
        imap = self._imap([
            ("1", "Plop <thijs@datawijs.nl>", "Plop Nº 12", "kennis"),
            ("2", "Datawijs <hallo@datawijs.nl>", "Lead", "kennis"),
        ])
        # Wel per adres voor een ander eigen postvak, nooit voor thijs@ of het hele domein.
        self.assertEqual(learned_rules(imap), {"hallo@datawijs.nl": "kennis"})

    def test_geen_domeinregel_bij_tegenstrijdig(self):
        imap = self._imap([
            ("1", "Jan <jan@voorbeeld.nl>", "Een", "klant"),
            ("2", "Piet <piet@voorbeeld.nl>", "Twee", "admin"),
        ])
        self.assertNotIn("@voorbeeld.nl", learned_rules(imap))

    def test_geen_domeinregel_bij_een_correctie(self):
        imap = self._imap([("1", "Jan <jan@voorbeeld.nl>", "Een", "klant")])
        self.assertNotIn("@voorbeeld.nl", learned_rules(imap))

    def test_geleerd_gaat_voor_regel_in_run(self):
        # Een beehiiv-afzender zou via rule() → kennis gaan; geleerd zegt klant.
        folders = {
            "INBOX": {
                "1": (raw_mail("Jan <jan@mail.beehiiv.com>", "thijs@datawijs.nl", "Nummer 5"), ""),
                "2": (raw_mail("Jan <jan@mail.beehiiv.com>", "thijs@datawijs.nl", "Nummer 4"),
                      "$MT_handmatig $MT_klant"),
            },
            "Archief": {},
        }
        lines = [list_line("\\HasNoChildren", "INBOX"),
                 list_line("\\HasNoChildren \\Archive", "Archief")]

        def handler(folder, crit):
            if folder != "INBOX":
                return []
            if "$MT_handmatig" in crit:
                return ["2"]
            if "NOT" in crit:
                return ["1"]
            return []
        imap = FakeIMAP(folders, lines, handler)
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "prompt.txt").write_text("Testprompt", encoding="utf-8")
            (tmp / "state.json").write_text(json.dumps({
                "last_followup": datetime.now().isoformat(),
                "last_digest": datetime.now().isoformat(),
            }), encoding="utf-8")
            env = {"IMAP_USER": "thijs@datawijs.nl", "IMAP_PASSWORD": "x", "IMAP_HOST": "x",
                   "PROMPT_FILE": str(tmp / "prompt.txt"), "DRY_RUN": "", "DAYS": "14"}
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(mailagent, "STATE_FILE", tmp / "state.json"), \
                    mock.patch.object(mailagent, "connect", return_value=imap):
                mailagent.run()
        stores = [s for s in imap.stores if s[1] == "1"]
        self.assertEqual(len(stores), 1)
        self.assertIn("$MT_klant", stores[0][3])
        self.assertNotIn("$MT_kennis", stores[0][3])


class TestKoud(unittest.TestCase):
    """$MT_koud: Qwen moet het zeggen én Thijs mag de afzender nooit gemaild hebben."""

    def _run(self, answer, frm="Isa <isa@apps.example>", known=(), sent=True, recheck=False, dry=False, extra=""):
        folders = {"INBOX": {"1": (raw_mail(frm, "thijs@datawijs.nl", "Hello", "Do you want an app?", extra), "")},
                   "Verzonden": {}}
        lines = [list_line("\\HasNoChildren", "INBOX")]
        if sent:
            lines.append(list_line("\\HasNoChildren \\Sent", "Verzonden"))

        def handler(folder, crit):
            if folder == "Verzonden":
                return ["7"] if any(k in crit for k in known) else []
            return ["1"] if "NOT" in crit else []
        imap = FakeIMAP(folders, lines, handler)
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "prompt.txt").write_text("Testprompt", encoding="utf-8")
            now = datetime.now().isoformat()
            (tmp / "state.json").write_text(json.dumps({"last_followup": now, "last_digest": now}), encoding="utf-8")
            env = {"IMAP_USER": "thijs@datawijs.nl", "PROMPT_FILE": str(tmp / "prompt.txt"), "HEARTBEAT": "",
                   "DRY_RUN": "1" if dry else "", "RECHECK": "koud" if recheck else "",
                   "LORRE_ARCHIVE": str(tmp / "geen")}
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(mailagent, "STATE_FILE", tmp / "state.json"), \
                    mock.patch.object(mailagent, "connect", return_value=imap), \
                    mock.patch.object(mailagent, "ask_qwen", return_value=answer):
                mailagent.run()
        return imap.stores

    KOUD = ("reclame", False, False, True)

    def test_vreemde_krijgt_vlag_in_inbox(self):
        self.assertEqual(self._run(self.KOUD), [("INBOX", "1", "+FLAGS.SILENT", "($MT_reclame $MT_koud)")])

    def test_nooit_belangrijk(self):
        self.assertEqual(self._run(("actie", True, False, True))[0][3], "($MT_reclame $MT_koud)")

    def test_bekende_afzender_houdt_eigen_categorie(self):
        self.assertEqual(self._run(("actie", True, False, True), known=['"@apps.example"']),
                         [("INBOX", "1", "+FLAGS.SILENT", "($MT_actie $MT_belangrijk)")])

    def test_freemail_op_adres_niet_op_domein(self):
        frm = "Isa <isa@gmail.com>"
        self.assertIn("$MT_koud", self._run(self.KOUD, frm=frm, known=['"@gmail.com"'])[0][3])
        self.assertNotIn("$MT_koud", self._run(self.KOUD, frm=frm, known=['"isa@gmail.com"'])[0][3])

    def test_zonder_verzonden_map_geen_vlag(self):
        self.assertEqual(self._run(self.KOUD, sent=False)[0][3], "($MT_reclame)")

    def test_nieuwsbrief_met_afmeldkop_geen_vlag(self):
        extra = "List-Unsubscribe: <https://apps.example/af>\r\n"
        self.assertEqual(self._run(self.KOUD, extra=extra)[0][3], "($MT_reclame)")

    def test_phishing_gaat_voor(self):
        self.assertEqual(self._run(("reclame", False, True, True))[0][3], "($MT_reclame $MT_phishing)")

    def test_gewone_reclame_geen_vlag(self):
        self.assertEqual(self._run(("reclame", False, False, False))[0][3], "($MT_reclame)")

    def test_recheck_zet_alleen_de_vlag(self):
        self.assertEqual(self._run(self.KOUD, recheck=True), [("INBOX", "1", "+FLAGS.SILENT", "($MT_koud)")])
        self.assertEqual(self._run(self.KOUD, recheck=True, dry=True), [])


class TestDigest(unittest.TestCase):
    def setUp(self):
        patcher = mock.patch.dict(os.environ, {"IMAP_USER": "thijs@datawijs.nl"})
        patcher.start()
        self.addCleanup(patcher.stop)

    def _imap(self):
        raw = raw_mail("Nieuwsbrief <nieuws@voorbeeld.nl>", "thijs@datawijs.nl",
                       "Alles over grafieken", body="Deze week: drie lessen over grafieken.")
        folder = "Datawijs knowledge bank"
        folders = {folder: {"1": (raw, "")}, "INBOX": {}}
        lines = [list_line("\\HasNoChildren", "INBOX"),
                 list_line("\\HasNoChildren", folder)]

        def handler(f, crit):
            return ["1"] if f == folder else []
        return FakeIMAP(folders, lines, handler)

    def test_digest_bericht(self):
        imap = self._imap()
        with mock.patch.object(mailagent, "ask_qwen_text",
                               return_value="Drie lessen over grafieken.\nVoor Datawijs: handig voor dashboards."):
            ok = weekly_digest(imap, "apart systeemprompt", dry=False)
        self.assertTrue(ok)
        self.assertEqual(len(imap.appends), 1)
        mailbox, flags, raw = imap.appends[0]
        self.assertEqual(mailbox, "INBOX")
        self.assertEqual(flags, "($MT_kennis)")
        self.assertNotIn("\\Seen", flags)
        msg = email.message_from_bytes(raw, policy=email.policy.default)
        week = datetime.now().isocalendar()[1]
        self.assertEqual(msg["Subject"], f"Weekoverzicht knowledge bank — week {week}")
        self.assertEqual(msg["From"], "Mailtijd-agent <thijs@datawijs.nl>")
        self.assertEqual(msg["To"], "Mailtijd-agent <thijs@datawijs.nl>")
        body = msg.get_content()
        self.assertIn("Nieuwsbrief <nieuws@voorbeeld.nl> — Alles over grafieken", body)
        self.assertIn("Drie lessen over grafieken.", body)
        self.assertIn("Voor Datawijs: handig voor dashboards.", body)

    def test_digest_dry_run_appendt_niets(self):
        imap = self._imap()
        with mock.patch.object(mailagent, "ask_qwen_text",
                               return_value="Eén zin.\nVoor Datawijs: —"):
            ok = weekly_digest(imap, "apart systeemprompt", dry=True)
        self.assertTrue(ok)
        self.assertEqual(imap.appends, [])

    def test_digest_qwen_faalt_geen_digest(self):
        imap = self._imap()
        with mock.patch.object(mailagent, "ask_qwen_text", side_effect=RuntimeError("luik weg")):
            ok = weekly_digest(imap, "apart systeemprompt", dry=False)
        self.assertFalse(ok)
        self.assertEqual(imap.appends, [])


if __name__ == "__main__":
    unittest.main()


class TestQuote(unittest.TestCase):
    def test_mapnaam_met_spatie(self):
        self.assertEqual(mailagent.q("INBOX/knowledge bank"), '"INBOX/knowledge bank"')
        self.assertEqual(mailagent.q('"al"'), '"al"')
