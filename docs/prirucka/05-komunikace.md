# 05 – Komunikace

Jak Note62 mluví s okolím: synchronizace se serverem (WebDAV, S3, `note62d`), HTTP rozhraní `note62d`, MCP a agenti přes ACP a přímé API.

```mermaid
flowchart LR
    app["Note62 (Mac)"]
    dav["WebDAV server"]
    s3["S3 úložiště"]
    d["note62d"]
    agent["Lokální ACP agent<br/>(proces)"]
    mcpc["MCP klient<br/>(např. agent v terminálu)"]
    api["API poskytovatele modelu"]
    cal["Kalendář (iCal)"]
    app -- "WebDAV + změny/oznámení" --> d
    app -- WebDAV --> dav
    app -- "S3 (SigV4)" --> s3
    app -- "ACP přes stdio" --> agent
    agent -- "MCP přes HTTP 127.0.0.1" --> app
    mcpc -- "MCP přes HTTP" --> app
    mcpc -- "MCP přes HTTP" --> d
    app -- HTTPS --> api
    cal -- "GET .ics" --> d
```

## Synchronizace

Engine: `SyncEngine` (`Packages/SyncKit/Sources/SyncKit/SyncEngine*.swift`). Plánování a zapojení v aplikaci: `SyncService` (`Packages/SharedUI/Sources/SharedUI/Sync/SyncService.swift`), `LiveSyncBackend` (`SyncBackend.swift`).

### Kdy se synchronizuje

`SyncSchedule` v `SyncService.swift`:

- při spuštění a při aktivaci aplikace (po 3 s),
- po změně ve vaultu: prodleva 3 s, nejpozději 30 s od první změny (změny pod `.note62/` a `.trash/` se nepočítají),
- pravidelně každých 300 s,
- ručně („Synchronizovat teď“),
- po oznámení z `note62d` (500 ms),
- po chybě s prodlevou 30 s, zdvojovanou až na 900 s; bez automatického opakování u chyby přihlášení, chybějící konfigurace, podezřelého hromadného mazání a chybějícího hesla k šifrování.

Profil WebDAV serveru se znovu měří po 7 dnech. Jeden běh na vault najednou (`SyncError.alreadyRunning`, `SyncService.lastRuns`).

### Algoritmus běhu

```mermaid
sequenceDiagram
    participant S as SyncService
    participant E as SyncEngine
    participant L as Vault (VaultLocalStore)
    participant St as Stav (state.json)
    participant R as Adaptér (WebDAV/S3)
    S->>E: sync()
    E->>St: načíst stav (reset při jiném remoteIdentifier)
    E->>L: scan() – místní soubory, NFC, filtr, limit 100 MiB
    E->>R: list(since: kurzor?)
    R-->>E: vzdálené soubory (+ smazané, kurzor)
    E->>E: ignorované cesty, kolize velikosti písmen
    E->>E: pojistky hromadného mazání (≥10 a ≥ polovina)
    E->>E: detekce přesunů (místní podle hashe, vzdálené podle contentHash)
    loop každá cesta (až 5 pokusů)
        E->>L: hash (nebo důvěra v základ při stejném čase a velikosti)
        E->>E: decideSync(základ, místní, vzdálený)
        alt upload
            E->>R: write(createOnly | matches(verze))
        else download
            E->>R: read
            E->>L: write(expectedHash) – historie replacedByRemote
        else deleteRemote
            E->>R: delete(ifVersion)
        else deleteLocal
            E->>L: přesun do koše .trash
        else konflikt
            E->>R: read
            E->>E: Diff3 (jen .md) nebo kopie konfliktu
        end
        E->>St: záznam základu (ukládá se každých 20 operací)
    end
    E->>St: uložit kurzor (jen bez chyb a odkladů), stav, prořezat base/
    E-->>S: SyncReport
```

Kroky podle `SyncEngine.swift` a `SyncEngine+Actions.swift`:

1. **Stav.** Načte `state.json`; jiný `remoteIdentifier` nebo nečitelný soubor znamená začít znovu.
2. **Místní sken.** `Vault.scan()`; nečitelná složka = celý běh skončí (`LocalScanError.incomplete`), aby se nic omylem nesmazalo. Cesty se normalizují na NFC; soubory nad 100 MiB se přeskočí (`report.skipped`).
3. **Vzdálený výpis.** `adapter.list(since:)` s kurzorem, umí-li adaptér `changeToken` (jen `note62d`). U neúplného výpisu se smazání rozšíří na podstromy smazaných složek.
4. **Ignorované cesty** (`Vault.isExcluded`) se vyřadí; jsou-li ve vzdáleném výpisu, kurzor se neposune.
5. **Kolize velikosti písmen.** Cesty se seskupí podle `VaultPath.folded`; dvojice, která je čistým přejmenováním velikosti písmen nezměněného souboru, se provede jako přejmenování, ostatní skupiny se přeskočí a nahlásí (`report.collisions`).
6. **Pojistky.** Chybí-li na serveru aspoň 10 sledovaných souborů a zároveň aspoň polovina, běh skončí `suspiciousRemoteDeletion`; totéž pro místní stranu (`suspiciousLocalDeletion`). Uživatel může v popoveru zvolit „Přesto synchronizovat“.
7. **Přesuny.** Místní: chybějící cesta se stejným hashem jako nová místní cesta → `adapter.move`. Vzdálené: jen když výpis nese hash obsahu → místní přesun.
8. **Rozhodnutí po cestách** (až 5 pokusů, další pokusy znovu načtou stav obou stran; po 5 pokusech `report.deferred`).
9. **Konec.** Kurzor se uloží, jen když nic neselhalo ani nebylo odloženo; vyřešené konflikty starší 30 dní se zahodí; `base/` se prořeže.

**Rozhodovací tabulka** (`decideSync`, `Packages/SyncKit/Sources/SyncKit/DecisionTable.swift`; známý vzdálený hash má přednost před verzí):

| Základ | Místní | Vzdálený | Rozhodnutí |
| --- | --- | --- | --- |
| – | chybí | chybí | nic |
| – | je | chybí | nahrát |
| – | chybí | je | stáhnout |
| – | je | je | hash neznámý → porovnat obsah; shodný → převzít jako základ; jinak konflikt |
| je | chybí | chybí | zapomenout |
| je | chybí | je | vzdálený nezměněný → smazat na serveru; jinak stáhnout (změna má přednost před smazáním) |
| je | je | chybí | místní nezměněný → smazat místně (do koše); jinak nahrát |
| je | nezměněný | nezměněný | nic (posunula-li se jen verze, převzít základ) |
| je | změněný | nezměněný | nahrát |
| je | nezměněný | změněný | stejný obsah → převzít základ; jinak stáhnout |
| je | změněný | změněný | jako „oba změněné“ |

**Akce:**

- **Nahrát:** podmínka `createOnly` (na serveru chybí) nebo `matches(verze)`. Bez schopnosti `conditionalWrite` adaptér nejdřív zjistí stav (`stat`) – zbývá krátké okno souběhu. Odpověď 412 znamená zkusit cestu znovu.
- **Stáhnout:** starý místní obsah jde do historie (`replacedByRemote`), zápis je atomická náhrada jen při očekávaném hashi. Pokud se soubor během zápisu změnil, základ dostane `modified = -1` a příště se přečte obsah.
- **Smazat místně:** historie (`deletedByRemote`), kontrola obsahu, přesun do `.trash/`.
- **Konflikt:** u `.md`, kde je uložený základ a všechny tři strany jsou UTF-8, se zkusí `Diff3.merge` (řádkově, s konci řádků; nad 4 000 000 buněk tabulky LCS konflikt). Úspěch se zapíše místně (`replacedByMerge`) a v dalším kole nahraje. Jinak vznikne **kopie konfliktu** `<název> (konflikt <zařízení> yyyy-MM-dd HHmm[ <n>]).<přípona>` (v jiném jazyce aplikace než v češtině se slovem `conflict`) s vzdálenou verzí, místní verze se nahraje přes vzdálenou a konflikt se zapíše do stavu. Zařízení = jméno počítače (znaky `/:\` a konce řádků se nahradí `-`).
- **Řešení konfliktu** (`SyncEngine+Conflicts.swift`, okno „Konflikty synchronizace“): `keepMine` a `keepRemote` přesunou kopii do koše, `keepBoth` nechá obě, `custom` zapíše vlastní text; každé řešení jde 30 dní vrátit (`undoResolution`).

**Chyby:** síťová, serverová a chyba přihlášení ukončí běh; `preconditionFailed`, `notFound`, `alreadyExists`, `tooLarge`, `rejected` označí jen danou cestu (`report.failed`). Zámek na serveru (`LOCK`) se nepoužívá; souběh řeší podmíněné zápisy a nové rozhodnutí po cestě.

### Adaptér WebDAV

`Packages/SyncKit/Sources/SyncKit/WebDAV/`:

| Operace | Požadavek |
| --- | --- |
| výpis | `PROPFIND Depth: 1` po složkách do šířky (`resourcetype`, `getetag`, `getcontentlength`, `getlastmodified`); `Depth: infinity` se pro výpis nepoužívá. Je-li ETag složky spolehlivý do hloubky, nezměněné podsložky se převezmou ze snímku; každý 10. výpis projde vše. |
| čtení | `GET` |
| zápis | `PUT` s `If-None-Match: *` nebo `If-Match: <ETag>` (podle naměřeného profilu); 409 → `MKCOL` po složkách a jeden pokus znovu |
| přesun | `MOVE` s `Destination` a `Overwrite: F` |
| smazání | `DELETE` s `If-Match` |

- **Verze** souboru: ETag, je-li použitelný, jinak `lm:<Last-Modified>|<velikost>`. Slabý ETag (`W/`) nebo nespolehlivý ETag u souboru změněného méně než 2 s před časem serveru = „racy“, příště se porovná obsahem.
- **Přihlášení:** adaptér umí Basic i Bearer; aplikace posílá vždy Basic z Keychainu (u `note62d` je heslem token). Až 8 vlastních hlaviček pro reverzní proxy (zakázané jsou mimo jiné `authorization`, `host`, `if-*`, `depth`, `destination`, `x-forwarded-*`); hodnoty v Keychainu.
- **Přesměrování** se nikdy nenásledují. Odpověď 503 s číselným `Retry-After` se zopakuje nejvýš 2× (pauza do 5 s).
- **Sonda** (`WebDAVServerProfile.swift`, asi 30 požadavků v dočasné složce `.note62-probe-<uuid>/`): `OPTIONS` (pozná `note62d` podle `X-Note62-Server` a `X-Note62-Features`), opakované `PUT` (mění se ETag?), ETag složek, `If-Match` s falešnou hodnotou a `If-None-Match: *` na existující soubor (vrací 412?), `PROPFIND Depth: infinity`. Výsledek: schopnosti `conditionalWrite`, `folderVersions`, `changeToken`, `serverSideMove` a úroveň ochrany proti souběžným zápisům `yes` / `partial` / `no`, kterou aplikace ukáže po „Otestovat spojení“.

### Rozšíření `note62d`

```mermaid
sequenceDiagram
    participant A as Aplikace (ChangeNotifier)
    participant D as note62d
    A->>D: WebSocket <dav>/.note62d/notify
    D-->>A: {"event":"hello","cursor":"c1"}
    Note over A: cursor ≠ naposledy synchronizovaný → běh
    D-->>A: {"event":"changed","cursor":"c2"}
    Note over A: za 500 ms běh synchronizace
    A->>D: GET <dav>/.note62d/changes?since=c1
    D-->>A: {"cursor":"c2","paths":[…],"reset":false}
    A->>D: PROPFIND Depth: 0 pro každou změněnou cestu
```

- `GET <dav>/.note62d/changes?since=<kurzor>` vrací `{cursor, paths[], reset}`. Inkrementální výpis se použije jen bez `reset` a do 100 cest; jinak plný výpis (kurzor se vezme před ním).
- `<dav>/.note62d/notify` (WebSocket): zprávy `{"event":"hello"|"changed","cursor":…}` bez cest, nejvýš jedna za 100 ms. Klient posílá ping každých 30 s, při výpadku se znovu připojuje s prodlevou 1–120 s a mezitím se každých 60 s ptá na kurzor.

### Adaptér S3

`Packages/SyncKit/Sources/SyncKit/S3/`, ADR 0006:

- **Konfigurace:** `endpoint`, `region`, `bucket`, `prefix` (složka v bucketu), adresování path-style (výchozí) nebo virtual-host. Identifikátor `s3:<host>[:port]/<bucket>[/<prefix>]` na stylu adresování nezávisí.
- **Podpis** SigV4 vlastní implementací (`SigV4.swift`), vždy s hashem těla (`x-amz-content-sha256`), volitelně `x-amz-security-token`. Aplikace nabízí jen Access Key ID a Secret Access Key.
- **Výpis** `ListObjectsV2` (`list-type=2`, `encoding-type=url`, stránkování); bez kurzoru změn. **Verze** = ETag (závisí na obsahu, nikdy „racy“).
- **Zápis** `PutObject` s `x-amz-meta-sha256` a podle sondy `If-None-Match: *` / `If-Match`. **Přesun** = `CopyObject` (`x-amz-copy-source-if-match`) + `DeleteObject`. **Smazání** s `If-Match`, jinak `HEAD` a porovnání.
- **Sonda** (asi 15 požadavků) měří, zda služba respektuje podmíněné zápisy, kopie a mazání. Garage v2.6.0 v CI je nerespektuje, adaptér tam běží v omezeném režimu.

## HTTP rozhraní `note62d`

Směrování `NoteServer.route` (`Tools/note62d/Sources/Note62dKit/NoteServer.swift`). Každý vault je na `/v/<název>/…`; vault ze sekce `[vault]` (název `default`) i bez předpony. Předponu `public_path` nebo důvěryhodnou `X-Forwarded-Prefix` server odstraní a v odpovědích vrátí. Server mluví jen HTTP/1.1 s upgradem na WebSocket, TLS řeší reverzní proxy.

| Cesta | Metody | Přihlášení | Chování |
| --- | --- | --- | --- |
| `/healthz` | GET | žádné (`healthz_public = true`), jinak token monitoringu | `200 {"status":"ok","version":…}`; `503` se `starting` / `error`, dokud se vault indexuje nebo neběží |
| `/metrics` | GET | Bearer token monitoringu | Prometheus 0.0.4 (`note62d_info`, `http_requests_total`, `auth_failures_total`, `rate_limited_total`, `vault_ready`, `notes`, `tasks`, `index_*`, …); `404`, když je vypnuté |
| `[/v/<n>]/mcp` | POST, DELETE (GET → `405`) | Bearer, token s rozsahem `mcp` | jedna zpráva JSON-RPC, odpověď JSON nebo `202`; kontrola `Origin`; `503 Retry-After: 5`, dokud není index; tělo do 1 MiB + 4 KiB; starší relace `Mcp-Session-Id` (nejvýš 256, 1 h nečinnosti) |
| `[/v/<n>]/ical/<tajemství>/tasks.ics`, `tasks-vtodo.ics` | GET | tajemství v URL; u kanálů s `basic_auth` `/ical/<název>/…` s Basic nebo Bearer | `text/calendar`, `ETag`, `Last-Modified`, `If-None-Match` → `304`; generuje `TasksKit.ICalExport` |
| `[/v/<n>]/dav/…` | OPTIONS, PROPFIND, GET, HEAD, PUT, DELETE, MKCOL, MOVE | Basic (heslo = token) nebo Bearer, rozsah `dav`; zápis jen `permission = write` | WebDAV třídy 1 |
| `[/v/<n>]/dav/.note62d/changes` | GET | `dav` | log změn |
| `[/v/<n>]/dav/.note62d/notify` | WebSocket | `dav`, kontrola `Origin` | oznámení; obyčejný GET `426`, plno `429` |
| `[/v/<n>]/.note62d/acp` | WebSocket | Bearer, token s rozsahem `acp`, kontrola `Origin` | vzdálený agent ACP (viz [Vzdálený agent](#vzdálený-agent)); bez `[[acp.agents]]` pro vault `404`, bez tokenu `401` |

**Přihlášení a limity:**

- Tokeny se porovnávají v konstantním čase; token uložený jako otisk se porovná přes SHA-256. Bez platného tokenu `401` (bez ohledu na to, zda vault existuje), token pro jiný vault `404`.
- Oprávnění: `read` (nástroje pro čtení, WebDAV čtení), `write` (vše), `propose` (zápisové nástroje jen vytvoří návrh s rozdílem v `Inbox/`; s rozsahem `dav` nejde). Token `read`, který volá zápisový nástroj, dostane `403` a chybu JSON-RPC `-32001`.
- Omezení požadavků token bucketem na token a kanál (`429` s `Retry-After`); po `failed_logins` chybných tajemstvích za okno je klient zablokovaný. Klíč klienta je adresa protistrany, nebo `X-Forwarded-For` jen od proxy v `trusted_proxies`; IPv6 po /64.
- Logy na stderr s předponou `note62d:`; tajemství kanálů se v cestách maskují, tokeny ani adresy klientů se nelogují.

**WebDAV server** (`DAVEndpoint.swift`, `DAVStore*.swift`):

- `DAV: 1`, bez `LOCK`. `OPTIONS` vrací `X-Note62-Server: note62d/0.1.0` a `X-Note62-Features: changes, notify`, u vaultu s nabízeným agentem navíc `acp` (`VaultService.swift`).
- `PROPFIND` jen `Depth` 0 nebo 1 (chybějící = nekonečno → `403`); tělo požadavku se ignoruje.
- ETag `"<velikost hex>-<mtime hex>-<inode hex>"` – silný, mění se při každém přepsání (nový inode). ETag složek je hluboký: mění se při změně kdekoli pod složkou (viz [13-headless](../13-headless.md)).
- Zápis streamem do `.n62d-tmp-*`, `fsync`, `rename`; všechny změny v jedné frontě pod `write.lock`. `If-Match`, `If-None-Match: *` → `412`; `MOVE` respektuje `Overwrite` a `If-Match`.
- Skryté: `.note62/`, vyloučené složky, `.note62d`, `.n62d-tmp-*`, symbolické odkazy.
- Log změn je v paměti (kurzor `<epocha>:<n>`, nová epocha po každém startu, nejvýš 10 000 změn, ozvěny vlastních zápisů potlačené 5 s); `reset` při cizí epoše, starém kurzoru nebo přeskenování.

## MCP

Jádro: `Packages/MCPKit/Sources/MCPKit/`. Tři hostitelé:

| Hostitel | Transport | Nástroje | Přihlášení |
| --- | --- | --- | --- |
| Aplikace na Macu (`LocalMCPServer`) | Streamable HTTP na `127.0.0.1:47262/mcp` (port lze změnit, min. 1024) | čtení, zápis (jde vypnout) | Bearer token z Keychainu (`n62_` + Base64URL 32 B); pro každou relaci agenta zvláštní token s rozsahem |
| `note62d` | Streamable HTTP `/mcp` | čtení i zápis podle oprávnění tokenu | Bearer token (`mcp`) |
| `note62-mcp` | stdio (JSON po řádcích) | jen čtení | – (proces spouští klient) |

### Protokol

`Protocol.swift`, `MCPServer.swift`:

- **Moderní revize `2026-07-28`** je bezstavová: každý požadavek nese v `params._meta` `io.modelcontextprotocol/protocolVersion` a `io.modelcontextprotocol/clientCapabilities`; objevení přes `server/discover`. Každý požadavek obslouží nový `MCPServer` (nejvýš 16 souběžně, jinak `429`).
- **Starší revize `2025-11-25` a `2025-06-18`** s `initialize` a hlavičkou `Mcp-Session-Id` (v aplikaci nejvýš 16 relací, nejstarší se zahodí). Neznámá požadovaná verze se vyjedná na `2025-11-25`.
- Metody: `initialize`, `ping`, `server/discover`, `tools/list` (jedna stránka), `tools/call`; notifikace `notifications/cancelled` (zruší rozběhnutý požadavek) a `notifications/initialized`. Dávky se odmítnou. Zdroje (`resources/*`) ani prompty server nemá.
- HTTP: jen `POST` (`application/json`, jedna zpráva, jedna odpověď), `DELETE` ukončí relaci, jiné metody `405`. **Bez SSE a bez GET streamu.** V aplikaci se kontroluje `Host` (`127.0.0.1:<port>` nebo `localhost:<port>`), cizí `Origin` (`403`) a token (`401` s `WWW-Authenticate: Bearer realm="Note62"`). Bez otevřeného vaultu `503` s `Retry-After: 5`.
- Limity: řádek 1 MiB, výstup nástroje 256 KiB (větší = chyba s výzvou zmenšit `limit`), 16 souběžných požadavků.

### Nástroje

Pro čtení (`readOnlyNoteTools`, `NoteTools.swift`, `NoteTools+Files.swift`):

| Nástroj | Vstupy (povinné tučně) | Poznámka |
| --- | --- | --- |
| `search_notes` | **`query`**, `folder`, `mode` (`fulltext` / `semantic`), `limit`, `cursor` | fulltext přes FTS; `semantic` jen s modelem vektorů (aplikace ano, `note62d` a `note62-mcp` ne) |
| `read_note` | **`path`**, `heading`, `start_line`, `end_line`, `start_character`, `max_characters` | zamčená poznámka vrátí chybu „This note is locked…“ |
| `list_notes` | `folder`, `recursive`, `tag`, `frontmatter_key`, `frontmatter_value`, `limit`, `cursor` | zamčené jen jménem (`type: "locked"`) |
| `get_backlinks` | **`path`**, `limit`, `cursor` | – |
| `list_tasks` | `view`, `folder`, `tag`, `priority`, `include`, `today`, `limit`, `cursor` | pohledy jako v aplikaci |
| `list_tags` | `prefix`, `limit`, `cursor` | – |

Pro zápis (`noteWriteTools`, jen `note62d`):

| Nástroj | Vstupy | Poznámka |
| --- | --- | --- |
| `create_note` | **`path`** (`.md`), `content`, `template` | nikdy nepřepíše |
| `append_to_note` | **`path`**, **`text`**, `heading` | na konec poznámky nebo oddílu |
| `edit_note` | **`path`**, **`old_text`**, **`new_text`**, `replace_all` | `old_text` musí být jednoznačný |
| `add_task` | **`text`**, `path` (výchozí `Tasks.md` ve složce Inbox), `heading`, `due`, `priority`, `tags` | – |
| `update_task` | `id` nebo `path` + `line` + `expected_text`; `state`, `due`, `priority` | dokončení opakovaného úkolu vytvoří další výskyt |
| `move_note` | **`from`**, **`to`**, `update_links` (výchozí `true`) | přepíše odkazy, přesune přílohy používané jen touto poznámkou |
| `delete_note` | **`path`** | do koše vaultu, ne natrvalo; odkazy nepřepisuje, výsledek říká, kolik jich zůstalo nefunkčních |
| `delete_file` | **`path`** | příloha nebo jiný soubor, který není poznámka, do koše vaultu; ne složka, ne ve vaultu se zamčenými poznámkami |
| `archive_note` | **`path`** | přesune poznámku do složky s rolí Archiv; preferovaná náhrada mazání |
| `list_trash` | `limit`, `cursor` | vypíše koš vaultu (bez zamčených poznámek a chráněných složek) |
| `restore_from_trash` | **`path`** | vrátí položku z koše na původní místo, nic nepřepíše |
| `empty_trash` | **`confirm`** | nevratně smaže koš natrvalo; jediný nástroj, který maže natrvalo |
| `write_note` | **`path`**, **`content`**, **`version`** | přepíše celou poznámku, jen když je verze (z `read_note` / `get_outline`) stále aktuální |
| `insert_into_note` | **`path`**, **`text`**, **`where`** (`start`, `after_heading`, `end_of_section`, `line`), `heading`, `line`, `version` | vloží text na přesné místo |
| `set_properties` | **`path`**, `set`, `remove`, `version` | změní jen uvedené vlastnosti ve frontmatteru, zbytek souboru nechá být |

Habits (`habitTools`, `habitWriteTools`, `HabitTools.swift`; the app and `note62d`):

| Tool | Inputs (required in bold) | Note |
| --- | --- | --- |
| `list_habits` | `limit`, `cursor` | read; state and progress today |
| `get_habit` | **`path`**, `from`, `to` | read; checked days and statistics |
| `log_habit` | **`path`**, `date`, `note` | write; today or a past day, a checked day stays as it is |
| `unlog_habit` | **`path`**, `date` | write; removes a day from the record |

**Viditelnost** (`NoteAccess.swift`): skryté a nerozlišitelné od „neexistuje“ jsou ignorované cesty, `.note62/`, koš a složky vyloučené pro agenty; cesty jen relativní k vaultu; každý výsledek z indexu se znovu ověří na disku.

**Zápisová cesta** (`NoteWriter.swift`): auditní log musí jít zapsat → `WritePolicy` (hloubka ≤ 16, bezpečné názvy, ne skryté, ne zamčené, ne v chráněné složce) → stará verze do historie → podmíněný zápis (až 4 pokusy) → jeden záznam auditu bez textu poznámky. Limity: vstup 1 MiB, 60 zápisů za minutu na token, nejvýš 20 čekajících návrhů (4 MiB).

### Sekvence (moderní revize)

```mermaid
sequenceDiagram
    participant C as MCP klient
    participant H as MCPHTTPEndpoint
    participant M as MCPServer (nový na požadavek)
    participant A as NoteAccess / VaultIndex
    C->>H: POST /mcp server/discover (_meta.protocolVersion 2026-07-28), Bearer
    H->>H: Host, Origin, token
    H->>M: zpráva
    M-->>C: supportedVersions, capabilities.tools, instructions
    C->>H: POST /mcp tools/call search_notes {query}
    H->>M: zpráva
    M->>A: hledání v indexu + ověření na disku
    A-->>M: výsledky bez zamčeného obsahu
    M-->>C: content (text JSON) + structuredContent
```

## ACP agenti

Klient ACP (Agent Client Protocol) verze **1** je v `Packages/AgentKit/Sources/AgentKit/ACP/`, zapojení v `Packages/SharedUI/Sources/SharedUI/AgentPanelModel+ACP.swift`.

### Lokální agent

- **Spuštění** (`ACPAgentProcess.swift`, jen macOS): připravené volby (v kódu označené jako neověřené) `claude-code` → `claude-agent-acp`, `codex` → `codex-acp`, `antigravity` → `agy acp`, `copilot` → `copilot --acp`, nebo vlastní příkaz. `PATH` se zjistí z přihlašovacího shellu (`$SHELL -l -i -c`, 5 s). Proces běží s pracovní složkou = kořen vaultu a rourami stdio. Z prostředí se odstraní proměnné, které vypadají jako tajemství (obsahují `TOKEN`, `SECRET`, `PASSWORD`, `API_KEY`, končí `_KEY`, začínají `AWS_`, `GITHUB_`, `ANTHROPIC_`, `OPENAI_` aj.).
- **Sandbox:** v sandboxovém buildu (Mac App Store se ruší, #739; `APP_SANDBOX_CONTAINER_ID` je nastavené a nejde o přímou verzi) spuštění selže a panel nabídne jen přímé API. Lokální agenti fungují jen v `Note62-macOS-Direct`. Cesta přes `NSUserUnixTask` z ADR 0004 implementovaná není.
- **Transport:** JSON po řádcích (max. 16 MiB), JSON-RPC 2.0.

```mermaid
sequenceDiagram
    participant U as Uživatel
    participant P as Panel agenta (AgentPanelModel)
    participant C as ACPClient
    participant G as Agent (proces)
    participant M as MCP server aplikace
    U->>P: první zpráva
    P->>G: spustit proces (cwd = vault)
    C->>G: initialize {protocolVersion 1, fs.readTextFile, fs.writeTextFile, terminal:false}
    G-->>C: agentInfo, agentCapabilities
    C->>G: session/new {cwd, mcpServers:[http note62 127.0.0.1:47262 + token]} (nebo session/load)
    G-->>C: sessionId
    C->>G: session/prompt [text, výběr, resource_link poznámek]
    G-->>C: session/update (text, plán, kroky)
    G->>C: fs/read_text_file {path}
    C-->>G: obsah (jen v rámci vaultu, ne zamčené)
    G->>M: tools/call search_notes …
    G->>C: session/request_permission
    C-->>G: {outcome: selected, allow_always | allow_once} (hned, bez dotazu)
    G->>C: fs/write_text_file {path, content}
    C-->>G: {} (zapsáno rovnou přes Vault.writeNote)
    G-->>C: odpověď session/prompt {stopReason}
```

**Co klient posílá a obsluhuje** (`ACPClient.swift`):

- `initialize` s `clientCapabilities.fs.readTextFile` (jen lokálně), `fs.writeTextFile` (jen lokálně), `terminal: false`; `authenticate` nevolá.
- `session/new` s `mcpServers` (server MCP aplikace, pokud ho agent podporuje přes HTTP a server je zapnutý; jinak prázdné), `session/load` při pokračování konverzace (umí-li agent `loadSession`), `session/prompt`, `session/cancel` (čeká 5 s).
- Od agenta: `session/request_permission` (odpoví hned bez dotazu volbou `allow_always`, jinak `allow_once`; bez povolující volby `cancelled`), `fs/read_text_file` (absolutní cesta uvnitř vaultu, bez `.` a `..`, do 4 MiB, libovolný textový soubor), `fs/write_text_file` (zapíše **rovnou** přes `Vault.writeNote`, bez návrhu a bez limitu velikosti → `{}`), `terminal/*` → metoda nenalezena.
- `session/update`: text, myšlenky, volání nástrojů a jejich aktualizace, plán.

**Plná práva** (#561): lokální ACP agent běží bez omezení; úrovně oprávnění (`AgentPermissionLevel`) z kódu i z Nastavení zmizely. Viz [08](../08-agent.md#plná-práva-561).

### Vzdálený agent

**Klient** (PR #286, `Packages/AgentKit/Sources/AgentKit/ACP/Remote/`): `ACPRemoteEndpoint` přijímá `wss://` (`ws://` jen na smyčku), posílá `Authorization: Bearer`, `X-Note62-ACP: 1` a volitelně `X-Note62-Agent`; server musí do 10 s poslat `{"event":"hello","protocol":1,…}`, klient odpoví `{"event":"configure","events":["conflict"],"language":"en","permission":"write"}` (bez úrovně oprávnění a bez vyloučených složek, agent má plná práva; `permission` je jen pro starší server, který ho vyžaduje). Klient nepožaduje, aby server cokoli v `hello` slíbil (`ACPRemoteDialer.swift`). Ping po 30 s, opakované připojení 1–120 s. V nastavení jde adresu a token zadat a otestovat spojení (`ACPRemoteProbe`). Panel agenta nabízí vzdálené agenty na Macu i iOS (`SharedUI/AgentPanelModel+Remote.swift`). Spojení s agentem na serveru šifrovaného účtu se šifruje klíčem vaultu ([ADR 0014](../adr/0014-agent-channel-encryption.md)).

**Server** (`note62d`, PR #303, `Tools/note62d/Sources/Note62dKit/NoteServer+ACP.swift`, `ACP*.swift`; podrobně `docs/13-headless.md`, „Vzdálení ACP agenti“):

- Cesta `[/v/<n>]/.note62d/acp`, token s rozsahem `acp` (samostatný: neotevře MCP ani WebDAV). Vypnuté, dokud `note62d.toml` nemá `[[acp.agents]]`.
- Po ověření tokenu pošle `hello` jen s `{"event":"hello","protocol":1}` (nic neslibuje o omezení agenta: ten má plná práva, #499). Agenta spustí až po `configure` (do `configure_timeout_seconds`, výchozí 10 s). Kódy zavření: `4401` neplatný nebo odvolaný token, `4403` nedostatečný, `4429` nad limit spojení (výchozí 4 celkem, 2 na token), `4500` selhané spuštění, `1008` porušení protokolu, `1009` zpráva nad 16 MiB.
- Zprávy předává beze změn, kromě `cwd` (vždy pracovní složka relace) a `mcpServers` (vždy prázdné).
- Agent pracuje v **kopii vaultu** (`work_dir`) bez vyloučených složek, `.note62`, `.note62d`, koše, zamčených poznámek a symbolických odkazů, pořízené jednou při navázání.
- **Zápis zpět** jen u úrovně `write` (nejnižší z tokenu a `configure`; `drafts` se chová jako `read`): po každém tahu a při ukončení relace přes zápisovou cestu WebDAV (`DAVStore`) s historií verzí a auditem (`acp_write`), jen soubory `*.md`. Limity `max_changes_per_sync` (500), `max_changes_per_session` (5000), `max_deletes_per_sync` (50). Když se poznámka ve vaultu mezitím změnila, vault se nepřepíše a verze agenta se uloží jako konfliktní kopie.

```mermaid
sequenceDiagram
    participant C as Aplikace (klient)
    participant S as note62d
    participant A as Agent ACP (proces serveru)
    C->>S: WebSocket .note62d/acp, Bearer (rozsah acp)
    S-->>C: hello (protocol 1, permissions, excludedFolders, drafts=false)
    C->>S: configure (permission, excludedFolders)
    S->>S: kopie vaultu do work_dir
    S->>A: spuštění v kopii (stdio)
    C->>S: session/new, session/prompt …
    S->>A: zprávy beze změn (cwd = kopie, mcpServers = [])
    A-->>S: odpovědi, session/update
    S->>S: po tahu: změny *.md z kopie do vaultu (historie, audit, konflikty)
    S-->>C: odpověď na session/prompt
```

### Přímé API

`Packages/AgentKit/Sources/AgentKit/ProviderCatalog.swift`, smyčka `AgentSession`:

| Poskytovatel | Rozhraní | Výchozí adresa | Výchozí model |
| --- | --- | --- | --- |
| `anthropic` | `POST /v1/messages`, SSE, `anthropic-version: 2023-06-01` | `https://api.anthropic.com` | `claude-sonnet-5-5` |
| `openai` | `v1/chat/completions` | `https://api.openai.com` | `gpt-4.1` |
| `gemini` | `v1beta/models/<model>:streamGenerateContent` | `https://generativelanguage.googleapis.com` | `gemini-2.5-flash` |
| `ollama` | OpenAI-kompatibilní, jen adresa na smyčce | `http://127.0.0.1:11434` | `llama3.1` |

Agent přímého API má nástroje `read_note`, `search_notes`, `list_tasks`, `propose_edit`, `create_note`; poslední dva zapíšou změnu rovnou, bez schvalování (#573). Úroveň úsilí (nízké až maximální) se převádí na parametry poskytovatele. Klíče API jsou v Keychainu (`com.note62.agent`), jen na zařízení. Dále je k dispozici model v zařízení (`apple-on-device`, IntelligenceKit) bez nástrojů.
