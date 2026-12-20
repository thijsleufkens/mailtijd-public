"""Conceptmail na een opgenomen gesprek met Lorre.

Leest gesprek-JSON uit een archiefmap en zet via IMAP APPEND een concept
klaar in de map Concepten. Er wordt nóóit iets verstuurd.
"""

from __future__ import annotations

import glob
import json
import os
import re
from datetime import datetime, timedelta, timezone
from email.message import EmailMessage

MAX_TEXT_LEN = 12000
MAX_DRAFTS_PER_RUN = 3
DEFAULT_DAYS = 14
USER_NAME_KEYS = {"thijs", "thijs leufkens"}
FALLBACK_DRAFTS_FOLDER = "Drafts"


def _parse_datetime(value) -> datetime:
    """ISO-8601-tijdstip -> tz-aware datetime (UTC als de zone ontbreekt)."""
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"ongeldig tijdstip: {value!r}")
    s = value.strip()
    if s[-1] in "Zz":
        s = s[:-1] + "+00:00"
    dt = datetime.fromisoformat(s)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt


def _is_person(speaker: dict) -> bool:
    """True voor een echte persoon; False voor anonieme/automatische sprekers."""
    if speaker.get("isUserRenamed"):
        return True
    sid = speaker.get("id") or ""
    return bool(sid) and sid != "UNK" and not sid.startswith("S")


def load_meeting(path) -> dict | None:
    """Laad één gesprek-JSON; geeft None bij elke fout."""
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        session = data["session"]
        transcript = data["transcript"]
        meeting_id = session["id"]
        title = session.get("title") or ""
        recorded_at = _parse_datetime(session.get("recordedAt") or session.get("createdAt"))
        speakers = transcript.get("speakers") or []
        segments = transcript.get("segments") or []
    except Exception:
        return None

    names_by_id = {}
    people = []
    for sp in speakers:
        if not isinstance(sp, dict):
            continue
        sid = sp.get("id")
        name = str(sp.get("displayName") or sid or "Spreker")
        if sid is not None:
            names_by_id[sid] = name
        if _is_person(sp):
            clean = name.strip()
            if clean and clean.casefold() not in USER_NAME_KEYS and clean not in people:
                people.append(clean)

    lines = []
    for seg in segments:
        if not isinstance(seg, dict):
            continue
        name = names_by_id.get(seg.get("speakerId"), "Spreker")
        lines.append(f"{name}: {seg.get('text') or ''}")
    text = "\n".join(lines)[:MAX_TEXT_LEN]

    return {
        "id": meeting_id,
        "title": title,
        "recorded_at": recorded_at,
        "people": people,
        "text": text,
    }


def pending(archive_dir, done_ids: set[str], now, days: int = DEFAULT_DAYS) -> list[dict]:
    """Openstaande gesprekken: laadt, niet in done_ids, opgenomen binnen `days`
    dagen vóór `now`, en met minstens één persoon in people. Oudste eerst."""
    if now.tzinfo is None:
        now = now.replace(tzinfo=timezone.utc)
    cutoff = now - timedelta(days=days)
    result = []
    for path in sorted(glob.glob(os.path.join(archive_dir, "*.json"))):
        meeting = load_meeting(path)
        if meeting is None or meeting["id"] in done_ids:
            continue
        if not cutoff <= meeting["recorded_at"] <= now:
            continue
        if not meeting["people"]:
            continue
        result.append(meeting)
    result.sort(key=lambda m: m["recorded_at"])
    return result


def draft_message(meeting: dict, mail_text: str, me: str) -> EmailMessage:
    """Conceptmail: van Thijs, geen To, subject + X-Mailtijd-Lorre-header, platte tekst."""
    msg = EmailMessage()
    msg["From"] = f"Thijs Leufkens <{me}>"
    msg["Subject"] = f"Follow-up: {meeting['title']}"
    msg["X-Mailtijd-Lorre"] = str(meeting["id"])
    msg.set_content(mail_text, subtype="plain", charset="utf-8")
    return msg


def build_prompt(meeting: dict) -> str:
    """Nederlandse instructie voor de schrijf-agent, gevolgd door het transcript."""
    people = ", ".join(meeting["people"])
    datum = meeting["recorded_at"].strftime("%d-%m-%Y")
    return (
        f"Schrijf namens Thijs Leufkens (Datawijs) een korte, hartelijke follow-up-mail "
        f"aan {people} na het gesprek '{meeting['title']}' van {datum}. "
        f"Bedank kort, vat de afspraken en volgende stappen samen in een paar punten, "
        f"en sluit af met 'Groet, Thijs'. Alleen de mailtekst, geen onderwerpregel. "
        f"Verzin niets wat niet in het gesprek staat. Gewone platte tekst: geen sterretjes, kopjes of andere opmaak.\n\n"
        f"Transcript:\n{meeting['text']}"
    )


def _find_drafts_folder(imap) -> str:
    """Map met de Drafts-vlag uit imap.list(); terugval 'Drafts'."""
    try:
        typ, data = imap.list()
    except Exception:
        return FALLBACK_DRAFTS_FOLDER
    if isinstance(typ, bytes):
        typ = typ.decode("utf-8", "replace")
    if typ == "OK":
        for item in data or []:
            line = item.decode("utf-8", "replace") if isinstance(item, bytes) else str(item)
            if r"\DRAFTS" in line.upper():
                name = _mailbox_name(line)
                if name:
                    return name
    return FALLBACK_DRAFTS_FOLDER


def _mailbox_name(line: str) -> str | None:
    """Mapnaam uit een LIST-regel: '(flags) "/" Drafts' of '(flags) "/" "Mijn map"'.

    De naam staat na het scheidingsteken en is soms wel, soms niet gequote.
    """
    m = re.match(r'\s*\([^)]*\)\s+(?:"(?:[^"\\]|\\.)*"|NIL)\s+(.+?)\s*$', line)
    if not m:
        return None
    name = m.group(1)
    if len(name) >= 2 and name[0] == '"' and name[-1] == '"':
        name = name[1:-1].replace('\\"', '"').replace("\\\\", "\\")
    return name or None


def process(imap, archive_dir, state: dict, ask, me: str, dry: bool, now) -> int:
    """Maakt concepten (max 3 per run) voor openstaande gesprekken via IMAP APPEND.

    ask(prompt) levert de mailtekst; None of leeg -> stoppen (later opnieuw).
    Bij dry=True wordt alleen geprint (geen append, geen state) en is de
    retourwaarde 0. Retourneert het aantal daadwerkelijk aangemaakte concepten.
    """
    done_ids = set(state.get("lorre_done") or [])
    meetings = pending(archive_dir, done_ids, now)[:MAX_DRAFTS_PER_RUN]
    if not meetings:
        return 0

    drafts_folder = FALLBACK_DRAFTS_FOLDER if dry else _find_drafts_folder(imap)
    created = 0
    for meeting in meetings:
        text = ask(build_prompt(meeting))
        if text is None or not str(text).strip():
            break
        msg = draft_message(meeting, str(text), me)
        if dry:
            print(f"--- dry-run: concept voor '{meeting['title']}' ({meeting['id']}) ---")
            print(msg)
            continue
        typ, data = imap.append(drafts_folder, "(\\Draft)", None, bytes(msg))
        if (typ.decode() if isinstance(typ, bytes) else str(typ)) != "OK":
            raise RuntimeError(f"APPEND naar '{drafts_folder}' mislukt: {data!r}")
        state.setdefault("lorre_done", []).append(meeting["id"])
        created += 1
        print(f"Concept klaargezet voor '{meeting['title']}' in map '{drafts_folder}'.")
    return created
