#!/usr/bin/env python3
"""Mailtijd mail-agent: zet labels op nieuwe inbox-mail, niets meer.

Draait als systemd-timer op Strongbad (elke 5 minuten). Per run:
  1. Inbox openen, berichten van de laatste dagen zonder $MT_-categorie zoeken.
  2. Eerst geleerde regels uit $MT_handmatig-correcties (B), dan vaste afzenderregels; wat
     overblijft gaat één voor één naar de host-Qwen (via het luik), met recente correcties
     als few-shot in het prompt.
  3. Het label als IMAP-keyword terugzetten: precies één $MT_<categorie>, plus $MT_belangrijk,
     plus $MT_phishing als het bericht verdacht is (regels hieronder of het oordeel van Qwen),
     of $MT_koud als het koude acquisitie is van iemand die Thijs nooit mailde.
  4. Hooguit één keer per uur: followup() zet $MT_wacht op verzonden mail met een open vraag
     en haalt het weg zodra er een antwoord is (A).
  5. Als de vorige digest ≥7 dagen geleden is én het maandag is (of DIGEST=1): weekly_digest()
     zet een weekoverzicht van de knowledge bank in INBOX (C).

De agent verplaatst, verwijdert en verstuurt NOOIT iets. Hij opent berichten met BODY.PEEK, dus
een bericht blijft ongelezen. Alleen bij het weekoverzicht (C) APPENDt hij één eigen bericht in
INBOX. Alleen standaardbibliotheek; geen venv nodig.

Instellingen via omgeving (zie .env.voorbeeld): IMAP_HOST, IMAP_PORT, IMAP_USER, IMAP_PASSWORD,
QWEN_URL, QWEN_MODEL, PROMPT_FILE, DAYS, MAX_PER_RUN, HEARTBEAT, DRY_RUN, STATE_FILE, DIGEST.
RECHECK=1: eenmalig de phishing-regels (zonder Qwen) over al gelabelde mail van de laatste DAYS
dagen; zet alleen $MT_phishing erbij (met DRY_RUN=1: alleen tonen).
RECHECK=koud: hetzelfde voor koude acquisitie, wel met Qwen (hooguit MAX_PER_RUN berichten); zet
alleen $MT_koud erbij. RECHECK_FOLDER kiest een andere map dan INBOX.
"""
from __future__ import annotations

import email
import email.policy
import imaplib
import json
import os
import re
import sys
import time
import urllib.request
from datetime import date, datetime, timedelta
from email.message import EmailMessage
from email.utils import formataddr, getaddresses, parseaddr, parsedate_to_datetime
from pathlib import Path

PREFIX = "$MT_"
IMPORTANT = "$MT_belangrijk"
# Phishing is een vlag naast de categorie, geen eigen categorie: zo blijft "precies één
# categorie" gelden, ziet de app ook bij een al gelabeld bericht dat het verdacht is, en kan
# RECHECK hem achteraf toevoegen zonder de categorie aan te raken.
PHISHING = "$MT_phishing"
# Koude acquisitie: ook een vlag. De app toont hem apart met een knop naar Ongewenst; de agent
# verplaatst zelf niets.
COLD = "$MT_koud"
WAITING = "$MT_wacht"      # A: Verzonden bericht waar nog een antwoord op wacht
# Thijs zette "Klaar" in de app: dit bericht nooit (meer) als wachtend markeren.
WAITING_DONE = "$MT_wachtklaar"
HANDMADE = "$MT_handmatig"  # B: categorie is door Thijs in de app gecorrigeerd
CATEGORIES = ["actie", "afspraak", "klant", "admin", "kennis", "melding", "reclame"]
# Namen zoals in het prompt (getest op 118 mails) → korte labelnamen.
PROMPT_NAMES = {
    "actie": "actie", "afspraak": "afspraak", "klant_netwerk": "klant", "administratie": "admin",
    "kennis": "kennis", "notificatie": "melding", "reclame": "reclame",
}

HERE = Path(__file__).resolve().parent
STATE_FILE = Path(os.environ.get("STATE_FILE", HERE / "state.json"))


def log(msg: str) -> None:
    print(f"{datetime.now():%Y-%m-%d %H:%M:%S} {msg}", flush=True)


def load_state() -> dict:
    try:
        state = json.loads(STATE_FILE.read_text(encoding="utf-8"))
        return state if isinstance(state, dict) else {}
    except Exception:
        return {}


def save_state(state: dict) -> None:
    try:
        STATE_FILE.write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")
    except Exception as e:
        log(f"state-bestand bewaren mislukt: {e}")


def _state_date(state: dict, key: str) -> datetime | None:
    try:
        return datetime.fromisoformat(state[key])
    except Exception:
        return None


# ---------------------------------------------------------------------------
# Bericht → korte tekst

def clean(text: str) -> str:
    text = re.sub(r"https?://\S+", "[link]", text or "")
    text = re.sub(r"[\u034f\u00ad\u200c\u200b\u2007\s]+", " ", text)
    return text.strip()


def html_to_text(html: str) -> str:
    html = re.sub(r"(?is)<(script|style|head).*?</\1>", " ", html)
    html = re.sub(r"(?s)<[^>]+>", " ", html)
    return (html.replace("&nbsp;", " ").replace("&amp;", "&")
                .replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", '"'))


def body_text(msg: email.message.EmailMessage) -> str:
    plain = html = None
    for part in msg.walk():
        if part.is_multipart() or part.get_content_disposition() == "attachment":
            continue
        ctype = part.get_content_type()
        try:
            content = part.get_content()
        except Exception:
            continue
        if not isinstance(content, str):
            continue
        if ctype == "text/plain" and plain is None:
            plain = content
        elif ctype == "text/html" and html is None:
            html = content
    return plain if plain is not None else html_to_text(html or "")


def has_calendar(msg: email.message.EmailMessage) -> bool:
    return any(p.get_content_type() == "text/calendar" for p in msg.walk())


class Mail:
    def __init__(self, uid: str, raw: bytes):
        self.uid = uid
        self.msg = email.message_from_bytes(raw, policy=email.policy.default)
        self.sender = str(self.msg.get("From", ""))
        self.sender_addr = parseaddr(self.sender)[1].lower()
        self.to = ", ".join(a for _, a in getaddresses([str(self.msg.get("To", ""))]))
        self.subject = str(self.msg.get("Subject", ""))

    def prompt_input(self) -> str:
        return f"Van: {self.sender}\nAan: {self.to}\nOnderwerp: {self.subject}\n\n{clean(body_text(self.msg))[:600]}"


# ---------------------------------------------------------------------------
# Vaste regels (vóór Qwen): goedkoop en voorspelbaar

OWN_REPORTS = ("pbi-brief", "aie-brief", "plop")
OWN_DOMAINS = {"datawijs.nl", "thijsleufkens.com"}


def is_own(addr: str) -> bool:
    """Thijs' eigen adres: daar komen zijn rapporten én notities aan zichzelf vandaan."""
    return addr in {"thijs@" + d for d in OWN_DOMAINS}


def rule(m: Mail) -> tuple[str, bool] | None:
    a, subj, name = m.sender_addr, m.subject.lower(), m.sender.lower()
    if has_calendar(m.msg):
        return ("afspraak", True)
    if "invitations@linkedin.com" in a:
        return ("melding", False)
    if a.endswith("@linkedin.com") and "messaged you" in subj:
        return ("actie", True)
    if is_own(a) and any(r in name or r in subj for r in OWN_REPORTS):
        return ("kennis", False)
    if a.endswith("beehiiv.com") or a.endswith("substack.com"):
        return ("kennis", False)
    return None


# ---------------------------------------------------------------------------
# Phishing: vier signalen; verdacht als er om gegevens gevraagd wordt én minstens twee van de
# andere drie meedoen. Eén signaal alleen (een nieuwsbrief via een mailingdienst heeft vaak een
# andere naam dan domein) is nooit genoeg.

GENERIC_GREETING = re.compile(
    r"\b(beste|geachte|hallo|dear|hello|hi)\s+(gebruiker|klant|relatie|lid|abonnee|heer/mevrouw|"
    r"heer of mevrouw|accounthouder|user|customer|client|member|account ?holder|valued customer)\b")
URGENCY = re.compile(
    r"binnen \d+ (uur|dagen)|within \d+ (hours|days)|uiterlijk|v[óo]{1,2}r \d{1,2}[ -](jan|feb|mrt|maa|apr|mei|jun|jul|aug|sep|okt|nov|dec)|deadline|"
    r"onmiddellijk|direct actie|dringend|urgent|laatste (kans|herinnering|waarschuwing)|"
    r"(wordt|worden|zal worden) (geblokkeerd|opgeschort|beëindigd|gesloten|verwijderd|gedeactiveerd)|"
    r"(will be|has been) (suspended|locked|closed|deactivated|terminated)|"
    r"verloopt (vandaag|binnenkort|op)|expires? (today|soon)|toegang (verliezen|kwijt)|lose access")
DATA_REQUEST = re.compile(
    r"gegevens (te )?(controleren|bevestigen|bijwerken|verifi[eë]ren|updaten|actualiseren)|"
    r"(controleer|bevestig|verifieer|update|actualiseer) (uw|je|jouw) (gegevens|account|profiel|identiteit|inloggegevens)|"
    r"(uw|je|jouw) (account|profiel|gegevens) (verifi[eë]ren|bevestigen|bijwerken|updaten)|"
    r"profiel ?update|accountverificatie|account ?verificatie|inloggegevens|"
    r"(verify|confirm|update|validate) (your )?(account|identity|details|information|profile|billing|payment)|"
    r"login (details|credentials)")
# Woorden in een weergavenaam die geen merk zijn.
NAME_STOP = {
    "team", "service", "services", "support", "klantenservice", "klantendienst", "account", "accounts",
    "info", "noreply", "no-reply", "mail", "email", "the", "from", "via", "voor", "van", "het", "een",
    "and", "en", "met", "news", "nieuws", "nieuwsbrief", "newsletter", "helpdesk", "security",
    "beveiliging", "administratie", "notification", "notifications", "melding", "updates", "update",
}
DOMAIN_STOP = {"com", "net", "org", "info", "mail", "email", "mailer", "news", "send", "www", "co"}


def _domain(addr: str) -> str:
    return addr.rsplit("@", 1)[-1].lower() if "@" in addr else ""


def brand_mismatch(m: Mail) -> bool:
    """Weergavenaam noemt een merk of dienst die niet in het afzenderadres terugkomt."""
    name = parseaddr(m.sender)[0].strip()
    addr = m.sender_addr
    if not name or not addr:
        return False
    # Een ander e-mailadres in de weergavenaam ("GoDutch <service@godutch.nl>" <x@elders.net>).
    for other in re.findall(r"[\w.+-]+@([\w-]+(?:\.[\w-]+)+)", name):
        if other.lower() != _domain(addr):
            return True
    tokens = [t for t in re.findall(r"[a-z0-9]+", name.lower().replace("-", "")) if len(t) >= 3 and t not in NAME_STOP]
    if not tokens:
        return False
    flat = re.sub(r"[^a-z0-9]", "", addr)
    if any(t in flat for t in tokens):
        return False
    labels = [l for l in re.split(r"[.-]", _domain(addr)) if len(l) >= 4 and l not in DOMAIN_STOP]
    squashed = re.sub(r"[^a-z0-9]", "", name.lower())
    return not any(l in squashed for l in labels)


def phishing_signals(m: Mail) -> set[str]:
    text = (m.subject + "\n" + clean(body_text(m.msg))[:4000]).lower()
    found = set()
    if brand_mismatch(m):
        found.add("naam≠domein")
    if GENERIC_GREETING.search(text):
        found.add("geen-naam")
    if URGENCY.search(text):
        found.add("urgentie")
    if DATA_REQUEST.search(text):
        found.add("gegevens")
    return found


def is_phishing(m: Mail) -> bool:
    s = phishing_signals(m)
    return "gegevens" in s and len(s - {"gegevens"}) >= 2


# ---------------------------------------------------------------------------
# Qwen

def _qwen_content(system: str, user: str) -> str:
    url = os.environ.get("QWEN_URL", "http://127.0.0.1:8901/v1").rstrip("/") + "/chat/completions"
    body = {
        "model": os.environ.get("QWEN_MODEL", "klein"),
        "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}],
        "temperature": 0, "max_tokens": 3000,
        # Met denken: in de test 12/12 actie-mails gevonden, zonder 11/12.
        "chat_template_kwargs": {"enable_thinking": True},
    }
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=300) as r:
        res = json.load(r)
    return res["choices"][0]["message"].get("content", "")


def ask_qwen(system: str, user: str) -> tuple[str, bool, bool, bool] | None:
    return parse(_qwen_content(system, user))


def ask_qwen_text(system: str, user: str) -> str:
    """Zelfde luik als ask_qwen, maar geeft gewone tekst terug (voor het weekoverzicht)."""
    return _qwen_content(system, user).strip()


def parse(text: str) -> tuple[str, bool, bool, bool] | None:
    """(categorie, belangrijk, verdacht, koud); verdacht en koud mogen ontbreken (dan false)."""
    try:
        j = json.loads(text.strip())
    except Exception:
        found = re.search(r"\{.*?\}", text or "", re.S)
        try:
            j = json.loads(found.group(0)) if found else None
        except Exception:
            j = None
    if not isinstance(j, dict):
        return None
    cat = PROMPT_NAMES.get(str(j.get("categorie", "")).strip().lower())
    important = j.get("belangrijk")
    if cat is None or not isinstance(important, bool):
        return None
    suspicious = j.get("verdacht") is True
    if cat == "actie":
        important = True  # een mens wacht op Thijs: altijd in Vandaag
    return cat, important, suspicious, j.get("koud") is True


# ---------------------------------------------------------------------------
# IMAP

def q(folder: str) -> str:
    """Mapnaam met aanhalingstekens (imaplib doet dat niet zelf; nodig bij spaties)."""
    if folder.startswith('"'):
        return folder
    return '"' + folder.replace("\\", "\\\\").replace('"', '\\"') + '"'


def connect() -> imaplib.IMAP4_SSL:
    host = os.environ["IMAP_HOST"]
    imap = imaplib.IMAP4_SSL(host, int(os.environ.get("IMAP_PORT", "993")), timeout=60)
    imap.login(os.environ["IMAP_USER"], os.environ["IMAP_PASSWORD"])
    return imap


def search(imap: imaplib.IMAP4_SSL, *crit: str) -> list[str]:
    typ, data = imap.uid("SEARCH", *crit)
    if typ != "OK":
        raise RuntimeError(f"SEARCH mislukt: {data}")
    uids = data[0].split() if data and data[0] else []
    return [u.decode() for u in reversed(uids)]  # nieuwste eerst


def since(days: int) -> str:
    return (datetime.now() - timedelta(days=days)).strftime("%d-%b-%Y")


def unlabeled_uids(imap: imaplib.IMAP4_SSL, days: int) -> list[str]:
    return search(imap, "SINCE", since(days), *sum((["NOT", "KEYWORD", PREFIX + c] for c in CATEGORIES), []))


def labeled_unchecked_uids(imap: imaplib.IMAP4_SSL, days: int) -> list[str]:
    """Al gelabeld (dus voor de phishing-check gezien), maar nog zonder $MT_phishing."""
    unlabeled = set(unlabeled_uids(imap, days))
    return [u for u in search(imap, "SINCE", since(days), "NOT", "KEYWORD", PHISHING) if u not in unlabeled]


def describe(m: Mail) -> str:
    return f"{m.sender[:60]!s} | {m.subject[:80]!s}"


def fetch(imap: imaplib.IMAP4_SSL, uid: str) -> Mail | None:
    # Eerste 64 kB is genoeg voor kopregels en het begin van de tekst; PEEK laat hem ongelezen.
    typ, data = imap.uid("FETCH", uid, "(BODY.PEEK[]<0.65536>)")
    if typ != "OK":
        return None
    for item in data:
        if isinstance(item, tuple) and len(item) >= 2:
            return Mail(uid, item[1])
    return None


def label(imap: imaplib.IMAP4_SSL, uid: str, cat: str | None, important: bool, phishing: bool = False,
          cold: bool = False) -> None:
    flags = " ".join(f for f in (
        PREFIX + cat if cat else None,
        IMPORTANT if important else None,
        PHISHING if phishing else None,
        COLD if cold else None,
    ) if f)
    typ, data = imap.uid("STORE", uid, "+FLAGS.SILENT", f"({flags})")
    if typ != "OK":
        raise RuntimeError(f"STORE mislukt voor {uid}: {data}")


def list_folders(imap: imaplib.IMAP4_SSL) -> list[tuple[str, str]]:
    """(vlaggen, naam) per map uit LIST."""
    typ, data = imap.list()
    if typ != "OK":
        raise RuntimeError(f"LIST mislukt: {data}")
    out = []
    for line in data or []:
        if isinstance(line, bytes):
            line = line.decode(errors="replace")
        m = re.match(r"\(([^)]*)\)\s+(?:\"[^\"]*\"|NIL|\S+)\s+(.*)$", line.strip())
        if not m:
            continue
        name = m.group(2).strip()
        if name.startswith('"') and name.endswith('"'):
            name = name[1:-1]
        out.append((m.group(1), name))
    return out


def find_folder(imap: imaplib.IMAP4_SSL, flag: str, fallback: str) -> str | None:
    """Map met de gegeven IMAP-vlag (\\Sent, \\Archive); val terug op de naam."""
    flag, fallback = flag.lower(), fallback.lower()
    named = None
    for flags, name in list_folders(imap):
        if flag in flags.lower().split():
            return name
        if name.lower() == fallback:
            named = name
    return named


def fetch_raw(imap: imaplib.IMAP4_SSL, uid: str, what: str) -> tuple[set[str], bytes] | None:
    """FETCH met FLAGS erbij; geeft (flags, ruwe bytes) of None. PEEK laat de mail ongelezen."""
    typ, data = imap.uid("FETCH", uid, f"(FLAGS {what})")
    if typ != "OK":
        return None
    flags: set[str] = set()
    raw = None
    for item in data:
        if isinstance(item, tuple) and len(item) >= 2:
            meta = item[0].decode(errors="replace") if isinstance(item[0], bytes) else str(item[0])
            fm = re.search(r"FLAGS \(([^)]*)\)", meta)
            if fm:
                flags = set(fm.group(1).split())
            if isinstance(item[1], bytes):
                raw = item[1]
    if raw is None:
        return None
    return flags, raw


# ---------------------------------------------------------------------------
# A. Wacht op antwoord ($MT_wacht op verzonden mail met een open vraag)

QUESTION_WORDS = ("kun je", "kunt u", "zou je", "laat je weten", "hoor graag",
                  "graag je reactie", "let me know", "could you")


def own_text(msg: email.message.EmailMessage) -> str:
    """Eigen tekst van een bericht: alles vóór het geciteerde deel begint."""
    lines = []
    for line in body_text(msg).splitlines():
        s, low = line.strip(), line.strip().lower()
        if (s.startswith(">") or low.startswith("van:")
                or low.startswith("-----original message")
                or (low.startswith("op ") and "schreef" in low)
                or (low.startswith("on ") and "wrote" in low)):
            break
        lines.append(line)
    return "\n".join(lines)


def has_question(text: str) -> bool:
    """Vraag of verzoek in de eigen tekst: een ? of een van de vraagwoorden."""
    t = text.lower()
    return "?" in text or any(w in t for w in QUESTION_WORDS)


def workdays_between(start: date, end: date) -> int:
    """Werkdagen (ma–vr) ná start, tot en met end."""
    n, d = 0, start + timedelta(days=1)
    while d <= end:
        if d.weekday() < 5:
            n += 1
        d += timedelta(days=1)
    return n


def _skip_rcpt(addr: str, own: str) -> bool:
    """Eigen adres, noreply/no-reply en *.digiboox.app krijgen nooit $MT_wacht."""
    a = addr.lower()
    local, _, domain = a.rpartition("@")
    return (a == own or "noreply" in local or "no-reply" in local
            or domain == "digiboox.app" or domain.endswith(".digiboox.app"))


def replied(imap: imaplib.IMAP4_SSL, archive: str | None, msgid: str,
            rcpts: list[str], sent: datetime) -> bool:
    """Antwoord in INBOX of archief: op de message-id, of van een geadresseerde ná verzending."""
    for folder in ["INBOX"] + ([archive] if archive else []):
        typ, _ = imap.select(q(folder), readonly=True)
        if typ != "OK":
            continue
        mid = msgid.strip("<>")
        if mid and search(imap, "OR", "HEADER", "In-Reply-To", f'"{mid}"',
                          "HEADER", "References", f'"{mid}"'):
            return True
        d = sent.strftime("%d-%b-%Y")
        for addr in rcpts:
            if search(imap, "SINCE", d, "FROM", addr):
                return True
    return False


def followup(imap: imaplib.IMAP4_SSL, dry: bool) -> None:
    """Zet $MT_wacht op verzonden mail met een open vraag; haal het weg bij antwoord."""
    own = os.environ.get("IMAP_USER", "").lower()
    sent_folder = find_folder(imap, "\\Sent", "Sent")
    if not sent_folder:
        log("followup: geen verzonden-map gevonden (\\Sent of 'Sent'); overgeslagen")
        return
    archive = find_folder(imap, "\\Archive", "Archief")
    typ, _ = imap.select(q(sent_folder), readonly=True)
    if typ != "OK":
        log(f"followup: map '{sent_folder}' niet te openen; overgeslagen")
        return
    now = datetime.now()
    todo = []
    for uid in search(imap, "SINCE", since(30)):
        got = fetch_raw(imap, uid, "BODY.PEEK[]<0.65536>")
        if got is None:
            continue
        flags, raw = got
        m = Mail(uid, raw)
        rcpts = [a.lower() for _, a in getaddresses(
            [str(m.msg.get("To", "")), str(m.msg.get("Cc", ""))]) if a]
        if not rcpts:
            log(f"uid {uid}: geen ontvangers; overgeslagen — {describe(m)}")
            continue
        if any(_skip_rcpt(a, own) for a in rcpts):
            log(f"uid {uid}: eigen adres/noreply/digiboox; overgeslagen — {describe(m)}")
            continue
        try:
            sent = parsedate_to_datetime(str(m.msg.get("Date", "")))
        except Exception:
            sent = None
        if sent is None:
            log(f"uid {uid}: geen geldige datum; overgeslagen — {describe(m)}")
            continue
        if sent.tzinfo is not None:
            sent = sent.astimezone().replace(tzinfo=None)
        if WAITING_DONE in flags:
            continue
        waiting = WAITING in flags
        if not waiting and not (workdays_between(sent.date(), now.date()) >= 5
                                and has_question(own_text(m.msg))):
            continue
        todo.append((uid, m, waiting, str(m.msg.get("Message-ID", "")).strip(), rcpts, sent))
    acts = []
    for uid, m, waiting, msgid, rcpts, sent in todo:
        answer = replied(imap, archive, msgid, rcpts, sent)
        if waiting and answer:
            log(f"uid {uid}: antwoord binnen, $MT_wacht weg — {describe(m)}")
            acts.append((uid, False))
        elif not waiting and not answer:
            log(f"uid {uid}: wacht op antwoord, $MT_wacht erbij — {describe(m)}")
            acts.append((uid, True))
        elif waiting:
            log(f"uid {uid}: wacht nog op antwoord — {describe(m)}")
    if not acts:
        return
    if dry:
        log(f"followup: {len(acts)} labels zou je zetten — DRY RUN")
        return
    typ, _ = imap.select(q(sent_folder))
    if typ != "OK":
        raise RuntimeError(f"followup: map '{sent_folder}' niet te openen voor STORE")
    for uid, add in acts:
        typ, data = imap.uid("STORE", uid, "+FLAGS.SILENT" if add else "-FLAGS.SILENT",
                             f"({WAITING})")
        if typ != "OK":
            raise RuntimeError(f"STORE mislukt voor {uid}: {data}")


# ---------------------------------------------------------------------------
# B. Leren van correcties ($MT_handmatig)

FREEMAIL = {"gmail.com", "outlook.com", "hotmail.com", "icloud.com",
            "live.nl", "ziggo.nl", "kpnmail.nl"}


def _learn(imap: imaplib.IMAP4_SSL) -> tuple[dict[str, str], list[tuple[str, str, str]]]:
    """Correcties in INBOX en archief (180 dagen) → (regels, correcties nieuw→oud).

    Regels: afzenderadres → categorie, plus "@domein" → categorie bij ≥2 correcties voor
    hetzelfde domein die allemaal dezelfde categorie hebben (niet voor freemail). Van Thijs'
    eigen adres en domeinen komt nooit een regel: één correctie zou al zijn eigen mail meetrekken.
    Correcties: (adres, onderwerp, categorie) voor de few-shot in het Qwen-prompt.
    Binnen een map is de zoekvolgorde nieuw→oud; INBOX gaat voor het archief.
    """
    archive = find_folder(imap, "\\Archive", "Archief")
    corrections: list[tuple[str, str, str]] = []
    for folder in ["INBOX"] + ([archive] if archive else []):
        typ, _ = imap.select(q(folder), readonly=True)
        if typ != "OK":
            continue
        for uid in search(imap, "SINCE", since(180), "KEYWORD", HANDMADE):
            got = fetch_raw(imap, uid, "BODY.PEEK[HEADER.FIELDS (FROM SUBJECT)]")
            if got is None:
                continue
            flags, raw = got
            cat = next((f[len(PREFIX):] for f in flags
                        if f.startswith(PREFIX) and f[len(PREFIX):] in CATEGORIES), None)
            if cat is None:
                continue
            msg = email.message_from_bytes(raw, policy=email.policy.default)
            addr = parseaddr(str(msg.get("From", "")))[1].lower()
            if not addr:
                continue
            corrections.append((addr, str(msg.get("Subject", "")), cat))
    rules: dict[str, str] = {}
    for addr, _, cat in corrections:  # nieuwste eerst: de eerste wint
        if not is_own(addr):
            rules.setdefault(addr, cat)
    per_domain: dict[str, list[str]] = {}
    for addr, _, cat in corrections:
        dom = _domain(addr)
        if dom and dom not in FREEMAIL and dom not in OWN_DOMAINS:
            per_domain.setdefault(dom, []).append(cat)
    for dom, cats in per_domain.items():
        if len(cats) >= 2 and len(set(cats)) == 1:
            rules.setdefault("@" + dom, cats[0])
    return rules, corrections


def mailed_before(imap: imaplib.IMAP4_SSL, addr: str) -> bool:
    """Heeft Thijs dit adres (of, buiten freemail, iemand op dit domein) ooit gemaild?

    Bij twijfel True: dan komt er geen $MT_koud. Zet daarna de eerder gekozen map niet terug.
    """
    dom = _domain(addr)
    if not re.fullmatch(r"[\w.+=-]+@[\w.-]+", addr, re.ASCII):
        return True
    folder = find_folder(imap, "\\Sent", "Sent")
    if not folder:
        return True
    typ, _ = imap.select(q(folder), readonly=True)
    if typ != "OK":
        return True
    who = f'"{addr if dom in FREEMAIL else "@" + dom}"'
    return bool(search(imap, "OR", "TO", who, "CC", who))


def is_cold(imap: imaplib.IMAP4_SSL, m: Mail, folder: str = "INBOX", dry: bool = False) -> bool:
    """Qwen noemde dit koude acquisitie; klopt dat met de verzonden mail? Kiest `folder` weer terug.

    Een mailinglijst (afmeldkop) is een nieuwsbrief of reclame, geen koude acquisitie.
    """
    if m.msg["List-Unsubscribe"] or m.msg["List-Id"]:
        return False
    try:
        return not mailed_before(imap, m.sender_addr)
    except (RuntimeError, imaplib.IMAP4.error) as e:
        log(f"uid {m.uid}: verzonden mail niet te doorzoeken ({e}); geen $MT_koud")
        return False
    finally:
        typ, _ = imap.select(q(folder), readonly=dry)
        if typ != "OK":
            raise RuntimeError(f"map '{folder}' niet te openen")


def learned_rules(imap: imaplib.IMAP4_SSL) -> dict[str, str]:
    return _learn(imap)[0]


def fewshot_block(corrections: list[tuple[str, str, str]]) -> str:
    """Max 8 recente correcties als voorbeelden in het Qwen-prompt (prompt-namen)."""
    invite = {v: k for k, v in PROMPT_NAMES.items()}
    lines = [f"{addr} | {subj} → {invite.get(cat, cat)}" for addr, subj, cat in corrections[:8]]
    return ("\n\nEerder door Thijs gecorrigeerde mail (afzender | onderwerp → categorie); "
            "vergelijkbare mail hoort waarschijnlijk in dezelfde categorie:\n" + "\n".join(lines))


# ---------------------------------------------------------------------------
# C. Weekoverzicht knowledge bank

DIGEST_SYSTEM = """Je vat nieuwsbrieven uit de map "knowledge bank" samen voor Thijs, zelfstandig data-consultant (Datawijs).
Antwoord in het Nederlands met exact twee regels, zonder opmaak, inleiding of afsluiting:
- regel 1: één zin waar het bericht over gaat;
- regel 2: één zin die begint met "Voor Datawijs:" en zegt waarom dit relevant is voor Thijs' praktijk; als het niet relevant is, alleen "Voor Datawijs: —".
"""


def find_digest_folder(imap: imaplib.IMAP4_SSL) -> str | None:
    for _, name in list_folders(imap):
        if name.lower().endswith("knowledge bank"):
            return name
    return None


def weekly_digest(imap: imaplib.IMAP4_SSL, system: str, dry: bool) -> bool:
    """Zet een weekoverzicht van de knowledge bank in INBOX. True als het digest er is."""
    folder = find_digest_folder(imap)
    if not folder:
        log("weekoverzicht: geen map gevonden die eindigt op 'knowledge bank'")
        return False
    typ, _ = imap.select(q(folder), readonly=True)
    if typ != "OK":
        log(f"weekoverzicht: map '{folder}' niet te openen")
        return False
    entries = []
    for uid in search(imap, "SINCE", since(7))[:40]:
        m = fetch(imap, uid)
        if m is None:
            continue
        user = f"Van: {m.sender}\nOnderwerp: {m.subject}\n\n{clean(body_text(m.msg))[:800]}"
        try:
            text = ask_qwen_text(system, user)
        except Exception as e:
            log(f"weekoverzicht: Qwen niet bereikbaar ({e}); geen digest, volgende run opnieuw")
            return False
        lines = [l.strip() for l in text.splitlines() if l.strip()]
        if not lines:
            log(f"weekoverzicht: leeg antwoord van Qwen (uid {uid}); geen digest")
            return False
        summary = lines[0]
        relevance = next((l for l in lines[1:] if l.lower().startswith("voor datawijs")),
                         "Voor Datawijs: —")
        entries.append((m.sender, m.subject, summary, relevance))
    if not entries:
        log("weekoverzicht: geen nieuwe berichten in de knowledge bank")
        return False
    week = datetime.now().isocalendar()[1]
    addr = os.environ["IMAP_USER"]
    msg = EmailMessage()
    msg["From"] = formataddr(("Mailtijd-agent", addr))
    msg["To"] = formataddr(("Mailtijd-agent", addr))
    msg["Subject"] = f"Weekoverzicht knowledge bank — week {week}"
    body = "\n".join(f"{frm} — {subj}\n{summ}\n{rel}\n" for frm, subj, summ, rel in entries)
    msg.set_content(body, subtype="plain", charset="utf-8")
    if dry:
        log(f"weekoverzicht week {week} (DRY RUN, niets ge-append):\n{body}")
        return True
    typ, data = imap.append("INBOX", f"({PREFIX}kennis)", None, msg.as_bytes())
    if typ != "OK":
        raise RuntimeError(f"APPEND mislukt: {data}")
    log(f"weekoverzicht week {week} in INBOX gezet ({len(entries)} berichten, "
        f"label {PREFIX}kennis, ongelezen)")
    return True


# ---------------------------------------------------------------------------

def run() -> int:
    days = int(os.environ.get("DAYS", "14"))
    max_per_run = int(os.environ.get("MAX_PER_RUN", "60"))
    dry = os.environ.get("DRY_RUN", "") not in ("", "0", "false")
    prompt_file = Path(os.environ.get("PROMPT_FILE", HERE / "prompt-datawijs.txt"))
    system = prompt_file.read_text(encoding="utf-8")

    imap = connect()
    try:
        typ, _ = imap.select("INBOX")
        if typ != "OK":
            raise RuntimeError("INBOX niet te openen")
        if os.environ.get("RECHECK", "") == "koud":
            return recheck_cold(imap, system, days, max_per_run, dry)
        if os.environ.get("RECHECK", "") not in ("", "0", "false"):
            return recheck(imap, days, dry)
        # B: één keer per run de correcties laden; _learn selecteert INBOX en archief.
        try:
            learned, corrections = _learn(imap)
            if learned:
                log(f"{len(learned)} geleerde regels uit $MT_handmatig-correcties")
        except Exception as e:
            log(f"correcties lezen mislukt ({e}); verder zonder geleerde regels")
            learned, corrections = {}, []
        if corrections:
            system += fewshot_block(corrections)
        typ, _ = imap.select("INBOX")
        if typ != "OK":
            raise RuntimeError("INBOX niet te openen")
        uids = unlabeled_uids(imap, days)
        log(f"{len(uids)} berichten zonder label (laatste {days} dagen){' — DRY RUN' if dry else ''}")
        done = by_rule = failed = 0
        for uid in uids[:max_per_run]:
            m = fetch(imap, uid)
            if m is None:
                failed += 1
                continue
            phishing = is_phishing(m)
            learned_cat = learned.get(m.sender_addr)
            if learned_cat is None:
                learned_cat = learned.get("@" + _domain(m.sender_addr))
            if learned_cat is not None:
                result, source = (learned_cat, learned_cat == "actie"), "geleerd"
            else:
                result, source = rule(m), "regel"
            if result is None:
                source = "qwen"
                try:
                    result = ask_qwen(system, m.prompt_input())
                except Exception as e:  # luik vol of Qwen weg: volgende run opnieuw
                    log(f"uid {uid}: Qwen niet bereikbaar ({e}); stop deze run")
                    break
            if result is None:
                failed += 1
                log(f"uid {uid}: geen bruikbaar antwoord, volgende run opnieuw")
                continue
            cat, important = result[0], result[1]
            if len(result) > 2 and result[2]:
                phishing = True
            if phishing:
                important = False  # niet bovenaan zetten; de app toont hem als waarschuwing
            # Alleen als Qwen het zegt, het geen phishing is en Thijs de afzender nooit mailde.
            cold = len(result) > 3 and result[3] and not phishing and is_cold(imap, m, dry=dry)
            if cold:
                cat, important = "reclame", False
            by_rule += source == "regel"
            extra = (" +belangrijk" if important else "") + (" +PHISHING" if phishing else "") + (" +koud" if cold else "")
            log(f"uid {uid}: {cat}{extra} ({source})" + (f" — {describe(m)}" if phishing or cold else ""))
            if not dry:
                label(imap, uid, cat, important, phishing, cold)
            done += 1
        log(f"klaar: {done} gelabeld ({by_rule} via regels), {failed} overgeslagen")

        state = load_state()
        now = datetime.now()
        # A: follow-up hooguit één keer per uur.
        last = _state_date(state, "last_followup")
        if last is None or now - last >= timedelta(hours=1):
            try:
                followup(imap, dry)
                if not dry:
                    state["last_followup"] = now.isoformat()
                    save_state(state)
            except Exception as e:
                log(f"followup overgeslagen: {e}")
        # C: weekoverzicht als de vorige ≥7 dagen geleden is én het maandag is (of DIGEST=1).
        last_digest = _state_date(state, "last_digest")
        due = last_digest is None or now - last_digest >= timedelta(days=7)
        if due and (now.weekday() == 0 or os.environ.get("DIGEST", "") not in ("", "0", "false")):
            try:
                if weekly_digest(imap, DIGEST_SYSTEM, dry) and not dry:
                    state["last_digest"] = now.isoformat()
                    save_state(state)
            except Exception as e:
                log(f"weekoverzicht overgeslagen: {e}")
        # D: conceptmail na een opgenomen gesprek (Lorre). Alleen een concept, nooit versturen.
        archive_dir = os.environ.get("LORRE_ARCHIVE", "/opt/strongbad/lorre-ingest/archive")
        if Path(archive_dir).is_dir():
            try:
                # python3 -I zet de scriptmap niet op sys.path: laad de module via zijn pad.
                import importlib.util
                _spec = importlib.util.spec_from_file_location(
                    "lorre_followup", Path(__file__).resolve().parent / "lorre_followup.py")
                lorre_followup = importlib.util.module_from_spec(_spec)
                _spec.loader.exec_module(lorre_followup)

                def ask(prompt: str) -> str | None:
                    try:
                        return ask_qwen_text("Je schrijft zakelijke e-mails in het Nederlands.", prompt) or None
                    except Exception as e:
                        log(f"Lorre: Qwen niet bereikbaar ({e})")
                        return None

                made = lorre_followup.process(imap, archive_dir, state, ask,
                                              os.environ.get("IMAP_USER", ""), dry, datetime.now().astimezone())
                if made:
                    log(f"Lorre: {made} follow-up-concept(en) in Concepten")
                    if not dry:
                        save_state(state)
            except Exception as e:
                log(f"Lorre overgeslagen: {e}")
    finally:
        try:
            imap.logout()
        except Exception:
            pass

    return heartbeat(dry)


def recheck(imap: imaplib.IMAP4_SSL, days: int, dry: bool) -> int:
    """Alleen regels, geen Qwen: al gelabelde mail nalopen op phishing."""
    uids = labeled_unchecked_uids(imap, days)
    log(f"RECHECK: {len(uids)} gelabelde berichten (laatste {days} dagen){' — DRY RUN' if dry else ''}")
    hits = 0
    for uid in uids:
        m = fetch(imap, uid)
        if m is None or not is_phishing(m):
            continue
        hits += 1
        log(f"uid {uid}: PHISHING [{', '.join(sorted(phishing_signals(m)))}] — {describe(m)}")
        if not dry:
            label(imap, uid, None, False, True)
    log(f"RECHECK klaar: {hits} verdacht van {len(uids)}")
    return 0


def recheck_cold(imap: imaplib.IMAP4_SSL, system: str, days: int, limit: int, dry: bool) -> int:
    """Al gelabelde mail nalopen op koude acquisitie. Verandert de categorie nooit."""
    folder = os.environ.get("RECHECK_FOLDER", "INBOX")
    typ, _ = imap.select(q(folder), readonly=dry)
    if typ != "OK":
        raise RuntimeError(f"map '{folder}' niet te openen")
    uids = search(imap, "SINCE", since(days), *sum(
        (["NOT", "KEYWORD", k] for k in (COLD, PHISHING, HANDMADE)), []))[:limit]
    log(f"RECHECK koud: {len(uids)} berichten in {folder}{' — DRY RUN' if dry else ''}")
    hits = 0
    for uid in uids:
        m = fetch(imap, uid)
        if m is None or rule(m) is not None or is_phishing(m):
            continue
        try:
            result = ask_qwen(system, m.prompt_input())
        except Exception as e:
            log(f"uid {uid}: Qwen niet bereikbaar ({e}); gestopt")
            break
        if result is None or not result[3] or result[2]:
            continue
        if not is_cold(imap, m, folder, dry):
            log(f"uid {uid}: koud volgens Qwen, maar mailinglijst of bekende afzender — {describe(m)}")
            continue
        hits += 1
        log(f"uid {uid}: KOUD — {describe(m)}")
        if not dry:
            label(imap, uid, None, False, cold=True)
    log(f"RECHECK koud klaar: {hits} gemarkeerd")
    return 0


def heartbeat(dry: bool) -> int:
    hb = os.environ.get("HEARTBEAT")
    if hb and not dry:
        Path(hb).parent.mkdir(parents=True, exist_ok=True)
        Path(hb).write_text(datetime.now().isoformat())
    return 0


if __name__ == "__main__":
    sys.exit(run())
