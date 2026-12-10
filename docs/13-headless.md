# 13 – Headless verze (note62d)

Server bez GUI, který běží trvale např. na Raspberry Pi nebo jiném počítači či serveru. Pracuje jen nad adresářovou strukturou vaultu a nabízí:

- **MCP server** – přístup k poznámkám a úkolům pro agenty (Claude, Codex …) odkudkoli,
- **iCal export úkolů** – odběr kalendáře (`webcal://`) s úkoly s termínem,
- volitelně **synchronizační cíl** pro aplikace Note62 (viz Vault níže).

## Platforma

- Linux arm64 a x86_64 (Raspberry Pi 4/5 s 64bit OS), volitelně macOS.
- Swift na Linuxu: sdílí balíčky `VaultKit`, `MarkdownKit`, `IndexKit`, `TasksKit` a `SyncKit` (bez CloudKitu) s aplikací. Nic z AppKit/UIKit, WebKit ani EventKit.
- Platformní rozdíly za protokoly: sledování souborů přes inotify místo FSEvents, žádný `NSFileCoordinator` (zápis přes dočasný soubor + `rename`), Keychain nahrazený souborem s tajemstvími (práva 600) nebo proměnnými prostředí.
- HTTP server: Hummingbird nebo Vapor (návrh: Hummingbird, je menší).
- Distribuce: Docker image (`ghcr.io/note62/note62d`, multi-arch) a samostatný binár. Konfigurace jedním souborem `note62d.toml` + proměnné prostředí.
- Nároky: vault s tisíci poznámkami by se měl vejít do 100 MB RAM (neověřeno, ověřit na Pi).

## Vault

Headless pracuje nad obyčejnou složkou. Jak se do ní dostanou data, je **otevřená otázka**:

| Varianta | Popis | Pro / proti |
| --- | --- | --- |
| A. **Sync klient** | note62d se synchronizuje jako další zařízení přes WebDAV / S3 adaptér | jednoduché; **nefunguje s CloudKitem** (na Linuxu není, CloudKit Web Services by vyžadovaly přihlášení uživatele přes web) |
| B. **Sync server** (návrh) | note62d sám poskytuje synchronizační endpoint, aplikace ho mají jako další adaptér „Note62 Server“ | vault je doma, žádná cloudová služba; potřebuje dostupnost zvenku (reverse proxy, VPN) |
| C. **Jen složka** | vault do složky dostane něco jiného (Syncthing, rsync, NFS) | nulová práce; konflikty řeší jiný nástroj |

Varianta B: endpoint kompatibilní s WebDAV podmnožinou, kterou adaptér už používá (`PROPFIND`, `GET`, `PUT` s `If-Match`, `MOVE`, `DELETE`, ETag = SHA-256 obsahu). V aplikaci tedy stačí stávající WebDAV adaptér s předvolbou „Note62 Server“. Navíc endpoint pro změny od tokenu (rychlejší než procházet celý strom) a WebSocket s oznámením o změně, aby se aplikace synchronizovaly hned.

Šifrování na straně klienta (06) a headless se vylučují: server, který šifrovaný obsah nepřečte, nemůže dělat index, MCP ani iCal. Vault se šifrováním headless nepodporuje.

## MCP server

- Transport **Streamable HTTP** (`/mcp`) pro vzdálené klienty, volitelně stdio (`note62d mcp`) pro lokální agenty na stejném stroji.
- Autentizace: bearer token (tokeny v konfiguraci, každý s názvem a oprávněním `read` / `write`). OAuth 2.1 podle specifikace MCP pro připojení jako vlastní konektor v claude.ai – návrh pro pozdější verzi.
- Stejné nástroje jako MCP server v aplikaci (08) + navíc:

| Nástroj | Oprávnění | Popis |
| --- | --- | --- |
| `search_notes` | read | fulltext a fuzzy hledání |
| `read_note` | read | obsah poznámky (volitelně jen sekce podle nadpisu) |
| `list_notes` | read | výpis složky, filtrování podle tagu / frontmatteru |
| `get_backlinks` | read | zpětné odkazy |
| `list_tasks` | read | pohledy na úkoly (today, overdue, upcoming, tag …) |
| `create_note` | write | nová poznámka (volitelně ze šablony) |
| `append_to_note` | write | připojení textu na konec poznámky nebo do sekce (např. `## Úkoly`) |
| `edit_note` | write | nahrazení přesného úseku textu (jako Edit v Claude Code) |
| `add_task` / `update_task` | write | úkoly přes `TasksKit` (správně `done:`, opakování) |
| `move_note` | write | přesun / přejmenování s úpravou odkazů |

- MCP resources: `note62://note/<cesta>` pro poznámky, aby je klient mohl připojit jako kontext.
- Bez GUI není schvalování zápisů jako v aplikaci. Ochrana: oprávnění tokenu, vyloučené složky, **každý zápis se uloží do historie verzí** a do auditního logu (kdo – token, kdy, co), takže jde vrátit. Volitelně režim „jen návrhy“: zápisy agenta jdou do `Inbox/` jako poznámka s diffem ke schválení v aplikaci (návrh).
- Headless může zároveň sloužit jako **vzdálený ACP agent pro iOS** (08): `note62-bridge` běží vedle a vault má lokálně.

## iCal export úkolů

- `GET /ical/<token>/tasks.ics` – kalendář pro odběr (`webcal://`). Token v URL, protože klienti kalendáře autentizaci hlavičkami podporují špatně (Apple Kalendář umí Basic auth – volitelně).
- Víc kanálů s vlastním filtrem v konfiguraci, např. „Vše“, „Práce“ (`folder: Work`), „Kolo“ (`tag: kolo`).
- Obsah:
  - úkol s časem → `VEVENT` s `DTSTART` a délkou 15 min (nastavitelné), `VALARM` volitelně,
  - úkol bez času → celodenní `VEVENT` (`DTSTART;VALUE=DATE`),
  - `SUMMARY` = text úkolu s prioritou (`!!`), `DESCRIPTION` = cesta k poznámce a odkaz `note62://open?…`, `CATEGORIES` = tagy,
  - `UID` = identita úkolu z indexu (viz [07 – Identita úkolu](07-ukoly.md#identita-úkolu)) + `@note62d`. Přežije změnu termínu, liší se mezi dvěma úkoly se stejným textem a mezi výskyty opakovaného úkolu (hotový výskyt má jiné ID než nový),
  - opakované úkoly: jen nejbližší výskyt (ne `RRULE`), protože další výskyt vzniká až po dokončení,
  - hotové úkoly: vynechat (volba: ponechat s `STATUS:CANCELLED`/předponou ✓ za posledních 7 dní).
- Proč `VEVENT` a ne `VTODO`: Apple Kalendář ani Google Kalendář `VTODO` z odebíraného kalendáře nezobrazí a Připomínky odběr `.ics` neumí. Varianta `tasks-vtodo.ics` s `VTODO` pro klienty, kteří to umí (Thunderbird, DAVx⁵ + Tasks.org) – volitelně.
- Odběr je jen pro čtení. Obnovu řídí klient (Apple 5 min – 1 týden podle nastavení, Google cca 8–24 h, mimo naši kontrolu). `ETag` / `Last-Modified` pro levné dotazy.
- Časové pásmo z konfigurace (`Europe/Prague`), `VTIMEZONE` v souboru.

## Ostatní

- **Notifikace bez zařízení (návrh):** headless může posílat připomínky úkolů přes push služby, e-mail nebo webhook – užitečné pro sdílené úkoly. Otevřená otázka.
- **Jednoduché webové rozhraní (návrh):** jen pro čtení, hledání a náhled poznámek z prohlížeče (stejný JS bundle náhledu). Otevřená otázka.
- **Zdraví a provoz:** `/healthz`, metriky Prometheus (`/metrics`: počet poznámek, úkolů, doba indexace, chyby sync), logy na stdout.
- **Zálohy:** historie verzí na serveru je zároveň záloha vaultu. Volitelně noční snapshot (tar.zst) do S3.
- **Bezpečnost:** server vystavený do internetu jen za reverse proxy s TLS (např. Caddy, nginx). Rate limiting na tokeny, žádné výchozí heslo, tokeny generované při prvním spuštění.

## Fáze

Headless potřebuje jádro (fáze 1) a pro variantu B sync engine (fáze 4). Je to fáze 6 v [plánu prací](15-plan-praci.md); iCal a MCP jen pro čtení jde udělat dřív, hned po fázi 3.
