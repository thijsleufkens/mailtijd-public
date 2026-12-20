# soverin-mcp: Soverin-mail en -agenda voor Claude

Een MCP-server (stdio) op MailtijdKit. Claude krijgt daarmee dezelfde soort toegang tot
Soverin als tot Microsoft 365: mail zoeken, lezen, versturen en klaarzetten, en afspraken
bekijken, maken, wijzigen, verwijderen en beantwoorden.

## Installeren

```bash
scripts/soverin-mcp-install.sh          # bouwt en zet hem in ~/.local/bin
soverin-mcp login                       # gegevens + wachtwoorden (sleutelhanger)
soverin-mcp check                       # verbinding testen
claude mcp add --scope user soverin -- ~/.local/bin/soverin-mcp
```

- Gegevens zonder wachtwoorden: `~/.config/soverin-mcp/config.json`.
- Wachtwoorden: sleutelhanger, service `nl.datawijs.soverin-mcp` (mail, agenda).
- De binary wordt ondertekend met het Apple Development-certificaat, zodat de sleutelhanger
  hem na een herbouw blijft herkennen.

## Gereedschappen

| Mail | Agenda |
|---|---|
| `mail_list_folders` | `calendar_list_calendars` |
| `mail_search` | `calendar_events` |
| `mail_read` | `calendar_create_event` |
| `mail_send` | `calendar_update_event` |
| `mail_create_draft` | `calendar_delete_event` |
| `mail_move` (ook een hele map), `mail_mark` | `calendar_respond` |
| `mail_respond_invite` (uitnodiging uit een mail) | |
| `mail_create_folder`, `mail_delete_folder` (alleen lege mappen) | |

Uitnodigingen, wijzigingen en afzeggingen stuurt Nextcloud zelf (server-side scheduling);
doet de server het niet, dan mailt soverin-mcp ze als iMIP. Een antwoord met bericht gaat
als eigen iMIP-REPLY, met de server tijdelijk stil (SCHEDULE-AGENT=CLIENT), net als in de app.
