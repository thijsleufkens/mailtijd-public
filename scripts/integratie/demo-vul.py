"""Vult de lokale testservers met verzonnen mail en afspraken voor screenshots.
Dovecot op 127.0.0.1:1143 (user anna@studionoord.nl / geheim), Radicale op 127.0.0.1:5232.
Alles is verzonnen; er komt geen echte mail of afspraak in.

Starten (alleen bereikbaar op deze computer):
  docker run -d --name mt-demo-dovecot -p 127.0.0.1:1143:143 \
    --tmpfs /srv/mail:uid=1000,gid=1000,mode=0770 \
    -v "$PWD/dovecot.conf":/etc/dovecot/dovecot.conf:ro dovecot/dovecot:2.3.21
  docker run -d --name mt-demo-radicale -p 127.0.0.1:5232:5232 tomsquest/docker-radicale:3.2.3.0
  python3 demo-vul.py
Op een arm-Mac draait Dovecot via emulatie: zet dan `default_vsz_limit = 0` in een kopie van
dovecot.conf. In de app (ontwikkelbuild) een account met IMAP 127.0.0.1:1143 en agenda
http://127.0.0.1:5232/anna/ toevoegen; het wachtwoord staat in dovecot.conf."""
import imaplib, time, urllib.request, base64, uuid
from datetime import datetime, timedelta, timezone
from email.message import EmailMessage
from email.utils import format_datetime

ME = ("Anna de Vries", "anna@studionoord.nl")
NOW = datetime.now().astimezone()


def mail(frm, subject, body, ago_h, to=ME, attach=None):
    m = EmailMessage()
    m["From"] = f"{frm[0]} <{frm[1]}>"
    m["To"] = f"{to[0]} <{to[1]}>"
    m["Subject"] = subject
    m["Date"] = format_datetime(NOW - timedelta(hours=ago_h))
    m["Message-ID"] = f"<{uuid.uuid4()}@demo.studionoord.nl>"
    m.set_content(body)
    if attach:
        m.add_attachment(b"%PDF-1.4 demo", maintype="application", subtype="pdf", filename=attach)
    return m, NOW - timedelta(hours=ago_h)


INBOX = [
    (("Joris Bakker", "joris@bakkerbouw.nl"), "Offerte nieuwe website: kun je vóór vrijdag reageren?",
     "Hoi Anna,\n\nWe hebben jullie offerte doorgenomen en zijn enthousiast. Twee vragen:\n"
     "kan de planning een week naar voren, en zit hosting in de prijs?\n\nKun je vóór vrijdag reageren?\n\nGroet,\nJoris",
     2, None, "$MT_actie $MT_belangrijk"),
    (("Femke Jansen", "femke@kleurrijk.nl"), "Kennismaking dinsdag",
     "Hoi Anna,\n\nLeuk dat het lukt! Dinsdag om 10:00 bij ons op kantoor, koffie staat klaar.\n\nFemke", 5, None, "$MT_afspraak"),
    (("Studio Drukwerk", "facturen@studiodrukwerk.nl"), "Factuur 2026-118",
     "Beste klant,\n\nIn de bijlage vind je factuur 2026-118 voor het drukwerk van november.\n\nMet vriendelijke groet,\nStudio Drukwerk",
     9, "factuur-2026-118.pdf", "$MT_admin"),
    (("Hostingbedrijf", "billing@hostingbedrijf.nl"), "Je factuur voor december",
     "Hallo,\n\nJe factuur voor december staat klaar. Het bedrag wordt automatisch afgeschreven.", 30,
     "factuur-dec.pdf", "$MT_admin"),
    (("Ruben de Groot", "ruben@groenwerk.nl"), "Re: ontwerp nieuwsbrief",
     "Ziet er goed uit! Alleen het logo mag iets kleiner. Verder akkoord.\n\nRuben", 26, None, "$MT_klant"),
    (("Design Weekly", "nieuws@designweekly.nl"), "Vijf trends voor 2027",
     "Deze week: variabele lettertypes, rustige kleuren en meer.", 20, None, "$MT_kennis"),
    (("Pakketdienst", "noreply@pakketdienst.nl"), "Je pakket is onderweg",
     "Je pakket wordt morgen tussen 10:00 en 12:00 bezorgd.", 14, None, "$MT_melding"),
    (("Webwinkel", "aanbiedingen@webwinkel.nl"), "Alleen vandaag: 20% korting",
     "Profiteer nu van 20% korting op alle bureaustoelen.", 40, None, "$MT_reclame"),
    (("Sanne Visser", "sanne@visserfotografie.nl"), "Foto's voor de website",
     "Hoi Anna,\n\nDe foto's staan klaar in de gedeelde map. Laat je weten welke je kiest?\n\nSanne",
     50, None, "$MT_actie"),
    (("Coworking Centraal", "info@coworkingcentraal.nl"), "Kerstborrel vrijdag 18 december",
     "Iedereen is welkom op de kerstborrel!", 70, None, "$MT_melding"),
]

SENT = [
    (("Lars Smit", "lars@smitadvies.nl"), "Planning voorjaar",
     "Hoi Lars,\n\nKun je laten weten welke weken in maart voor jou passen?\n\nGroet,\nAnna", 24 * 8, "$MT_wacht"),
]

im = imaplib.IMAP4("127.0.0.1", 1143)
im.login(ME[1], "geheim")
for f in ["Archive", "Nieuwsbrieven"]:
    im.create(f)
for frm, subj, body, ago, att, kw in INBOX:
    m, d = mail(frm, subj, body, ago, attach=att)
    flags = kw + (" \\Seen" if ago > 24 else "")
    im.append("INBOX", f"({flags})", imaplib.Time2Internaldate(d), bytes(m))
for to, subj, body, ago, kw in SENT:
    m, d = mail(ME, subj, body, ago, to=to)
    im.append("Sent", f"(\\Seen {kw})", imaplib.Time2Internaldate(d), bytes(m))
for i in range(6):
    m, d = mail(("Archief", "oud@studionoord.nl"), f"Oud project {i+1}", "Afgerond.", 24 * (10 + i))
    im.append("Archive", "(\\Seen)", imaplib.Time2Internaldate(d), bytes(m))
im.logout()

# Agenda
BASE = "http://127.0.0.1:5232/anna/"
AUTH = "Basic " + base64.b64encode(b"anna:geheim").decode()


def req(method, url, body=b"", ctype="text/calendar"):
    r = urllib.request.Request(url, data=body or None, method=method,
                               headers={"Authorization": AUTH, "Content-Type": ctype})
    try:
        return urllib.request.urlopen(r).status
    except urllib.error.HTTPError as e:
        return e.code


cal = BASE + "werk/"
mk = (b'<?xml version="1.0"?><C:mkcalendar xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
      b'<D:set><D:prop><D:displayname>Werk</D:displayname></D:prop></D:set></C:mkcalendar>')
print("mkcalendar", req("MKCALENDAR", cal, mk, "application/xml"))

today = NOW.replace(hour=0, minute=0, second=0, microsecond=0)


def ev(day, h, m, dur_min, title, loc="", desc=""):
    s = (today + timedelta(days=day, hours=h, minutes=m)).astimezone(timezone.utc)
    e = s + timedelta(minutes=dur_min)
    uid = str(uuid.uuid4())
    f = "%Y%m%dT%H%M%SZ"
    ics = ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//demo//NL\r\nBEGIN:VEVENT\r\n"
           f"UID:{uid}\r\nDTSTAMP:{s.strftime(f)}\r\nDTSTART:{s.strftime(f)}\r\nDTEND:{e.strftime(f)}\r\n"
           f"SUMMARY:{title}\r\nLOCATION:{loc}\r\nDESCRIPTION:{desc}\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n")
    print(title, req("PUT", cal + uid + ".ics", ics.encode()))


ev(0, 9, 30, 30, "Stand-up Studio Noord", "https://meet.google.com/abc-defg-hij")
ev(0, 13, 0, 60, "Lunch met Femke", "Café de Zon")
ev(0, 15, 30, 90, "Ontwerpsessie Bakker Bouw", "Studio")
ev(1, 10, 0, 60, "Kennismaking Kleurrijk", "Kleurrijk, Utrecht")
ev(1, 14, 0, 45, "Review nieuwsbrief Groenwerk", "https://zoom.us/j/123456789")
ev(2, 9, 0, 120, "Fotoshoot website", "Visser Fotografie")
ev(3, 11, 0, 60, "Planning Q1", "Studio")
ev(4, 16, 0, 60, "Vrijdagmiddagborrel", "Coworking Centraal")
print("klaar")
