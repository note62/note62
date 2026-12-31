# 13 – Headless verze (note62d)

Server bez GUI, který běží trvale v kontejneru nebo na jiném počítači či serveru. Pracuje jen nad adresářovou strukturou vaultu a nabízí:

- **MCP server** – přístup k poznámkám a úkolům pro agenty (Claude, Codex …) odkudkoli,
- **iCal export úkolů** – odběr kalendáře (`webcal://`) s úkoly s termínem,
- **WebDAV sync server** pro aplikace Note62 (viz Vault níže).

## Platforma

- Linux arm64 a x86_64 (výchozí cesta je kontejner) a macOS. Adaptér CloudKit zatím neexistuje (ani na macOS).
- Swift: sdílí balíčky `VaultKit`, `MarkdownKit`, `IndexKit`, `TasksKit` a `SyncKit` s aplikací (na Linuxu bez CloudKitu). Nic z AppKit/UIKit, WebKit ani EventKit.
- Platformní rozdíly za protokoly: sledování souborů přes inotify místo FSEvents, žádný `NSFileCoordinator` (zápis přes dočasný soubor + `rename`), Keychain nahrazený souborem s tajemstvími (práva 600) nebo proměnnými prostředí.
- HTTP server: Hummingbird 2 a hummingbird-websocket (WebSocket `notify`).
- **SQLite:** image `note62d` obsahuje vlastní SQLite (pevná verze, FTS5), GRDB se na ni slinkuje při sestavení a systémová SQLite se nepoužije. FTS5 a chování indexu jsou tak všude stejné a nezáleží na distribuci. Při startu se ověří verze, FTS5 a tokenizer `unicode61 remove_diacritics 2`. Jak, verze a aktualizace: [11](11-distribuce.md), [ADR 0005](adr/0005-linux.md).
- Distribuce: Docker image (`ghcr.io/note62/note62d`, multi-arch) a samostatný binár. Konfigurace jedním souborem `note62d.toml` + proměnné prostředí. Návod na nasazení je níže („Nasazení“).
- Nároky: pro 20 000 poznámek první indexace kolem 30 s a špička paměti kontejneru kolem 154 MiB (z toho server sám do 80 MiB), viz „Měření paměti a doby indexace“ v části Nasazení (měří se v kontejneru v CI, ruční workflow `note62d measure`).

## Vault

Rozhodnuto: **`note62d` je WebDAV sync server** a zároveň má vault u sebe. Aplikace se s ním synchronizují WebDAV adaptérem (06), který rozpozná rozšíření `note62d` (změny od tokenu, WebSocket s oznámením). Rozpoznání: odpověď na `OPTIONS` kořene vaultu nese hlavičky `X-Note62-Server: note62d/<verze>` a `X-Note62-Features: changes, notify, delete-if-empty` (seznam oddělený čárkami); klient je čte při capability probe (`Note62dInfo`), bez nich se chová jako k obecnému WebDAV. Vault na serveru je obyčejná složka, takže nad ní běží index, MCP i iCal.

Další možnosti, jak vault na server dostat:

| Varianta | Popis | Kdy |
| --- | --- | --- |
| **Sync server** (hlavní) | `note62d` poskytuje WebDAV, aplikace se synchronizují s ním | výchozí nasazení |
| **Sync klient** (zatím není: `note62d` `SyncEngine` nepoužívá) | `note62d` se synchronizuje jako další zařízení s jiným WebDAV / S3 serverem (např. Nextcloud) | uživatel už má WebDAV server a chce ho dál používat |
| **Jen složka** | vault do složky dostane jiný nástroj (Syncthing, rsync, NFS) | pokročilí; konflikty řeší ten nástroj |

### Co s čím jde

| `note62d` běží na | WebDAV / S3 | iCloud (CloudKit) |
| --- | --- | --- |
| **Linux** (kontejner, VPS, NAS) | ✅ | ❌ CloudKit na Linuxu není; CloudKit Web Services by vyžadovaly webové přihlášení uživatele a jejich použití pro trvale běžící server je neověřené |
| **macOS** (např. trvale zapnutý Mac) | ✅ | zatím ne (CloudKit adaptér neexistuje; návrh: synchronizuje se jako další zařízení s Apple ID uživatele) |

Kdo synchronizuje přes iCloud a chce MCP pro mobily, potřebuje `note62d` na Macu. Jinak stačí Linux.

Šifrování na straně klienta (06) a serverové funkce se vylučují, když je vault **šifrovaný celý**: server, který obsah nepřečte, nemůže dělat index, MCP ani iCal. Pro případ, kdy uživatel serveru věří a cestě k němu ne (TLS inspekce v síti, cizí reverzní proxy), je **šifrovaný přenos**: server drží klíč vaultu a ukládá čitelně, synchronizace jde po síti šifrovaná a MCP, index, iCal i agenti fungují (viz „Šifrovaný přenos“). Tři režimy:

| Režim | Po síti | Server vidí obsah | MCP, iCal, agenti |
| --- | --- | --- | --- |
| Bez šifrování (výchozí) | jen TLS | ano | ano |
| Šifrovaný přenos | šifrovaná synchronizace a spojení vzdáleného agenta (klíč vaultu) | ano (drží klíč) | ano; MCP a iCal jen přes TLS |
| Plné šifrování ([06](06-sync.md)) | šifrovaná synchronizace | ne | ne |

## MCP server

- Transport **Streamable HTTP** (`/mcp`) pro vzdálené klienty, pro lokální agenty na stejném stroji slouží stdio, a to přes `Tools/note62-mcp` (`note62-mcp --vault <cesta>`), ne přes `note62d`: `note62d` je server pro vzdálené klienty a stdio v něm nebude. Jádro protokolu, stdio transport a čtecí nástroje jsou v balíčku `MCPKit` ([01](01-architektura.md)). HTTP transport je v `note62d` (viz Stav implementace).
- Autentizace: bearer token (tokeny v konfiguraci, každý s názvem a oprávněním `read` / `write` / `propose`).
- Rozhodnuto: **jen lokální MCP server** (v aplikaci a v `note62d`), běží u uživatele. Žádný cloudový ani vzdálený prostředník (např. konektor, který by připojoval vault přes cizí službu); vzdálený klient se připojuje přímo na `note62d` uživatele.
- Stejné nástroje jako MCP server v aplikaci (08) + navíc:

| Nástroj | Oprávnění | Popis |
| --- | --- | --- |
| `search_notes` | read | fulltext a fuzzy hledání |
| `read_note` | read | obsah poznámky (volitelně jen sekce podle nadpisu) |
| `list_notes` | read | výpis složky, filtrování podle tagu / frontmatteru |
| `get_backlinks` | read | zpětné odkazy |
| `list_tasks` | read | pohledy na úkoly (today, overdue, upcoming, tag …) |
| `list_tags` | read | tagy vaultu s počty poznámek |
| `get_outline` | read | osnova poznámky: nadpisy s čísly řádků a `version` (#681, část 3) |
| `create_note` | write | nová poznámka (`path`, `content` nebo `template`); nikdy nepřepíše existující |
| `append_to_note` | write | připojení textu (`text`) na konec poznámky nebo do sekce (`heading`) |
| `edit_note` | write | nahrazení přesného úseku textu (`old_text` → `new_text`, `replace_all`); úsek se musí v poznámce najít právě jednou, jinak chyba |
| `add_task` | write | nový úkol (`text`, `due`, `priority`, `tags`, `path`, `heading`) přes `TasksKit`; bez `path` do `Inbox/Tasks.md` |
| `update_task` | write | změna úkolu (`id` z `list_tasks`, nebo `path` + `line` + `expected_text`; `state`, `due`, `priority`); opakující se úkol se dokončí správně (další výskyt, `done:`); `state: done` spolu s `due` nebo `priority` u opakujícího se úkolu se odmítne (další výskyt dostane datum ze série), a opakování téhož `id` po dokončení skončí konfliktem místo dokončení dalšího výskytu |
| `move_note` | write | přesun / přejmenování (`from`, `to`, `update_links`) s úpravou odkazů |
| `delete_note` | write | smazání poznámky (`path`) do koše vaultu, ne natrvalo; odkazy se nepřepisují, výsledek počítá nefunkční |
| `delete_file` | write | smazání přílohy nebo jiného souboru, který není poznámka (`path`), do koše vaultu; ne složky |
| `archive_note` | write | přesun poznámky do složky s rolí Archiv (`path`); preferovaná náhrada mazání (#681, část 2) |
| `list_trash` | write | výpis koše vaultu (`limit`, `cursor`) bez položek zamčených poznámek a chráněných složek |
| `restore_from_trash` | write | vrácení položky z koše na původní místo (`path` z `list_trash`), nic se nepřepíše |
| `empty_trash` | write | **nevratné** smazání natrvalo všeho, co `list_trash` vypíše (`confirm: true`); u `propose` nedostupné |
| `write_note` | write | přepsání celé poznámky s podmínkou verze (`path`, `content`, `version`); při souběžné změně odmítne a nic nepřepíše (#681, část 3) |
| `insert_into_note` | write | vložení textu na `start`, `after_heading`, `end_of_section` nebo `line`; volitelná `version` |
| `set_properties` | write | nastavení / odebrání vlastností frontmatteru bez přepisu zbytku souboru (`set`, `remove`; volitelná `version`) |
| `add_tag` | write | štítek do vlastnosti `tags` poznámky (`path`, `tag`); má-li ho poznámka, nic se nezmění |
| `remove_tag` | write | odebrání štítku z frontmatteru i z textu poznámky (`path`, `tag`), podštítky zůstanou |
| `rename_tag` | write | přejmenování štítku (a podštítků) v celém vaultu (`from`, `to`); výsledek `changedNotes` |
| `create_folder` | write | nová složka (`path`) i s nadřazenými |
| `delete_folder` | write | celá složka do koše vaultu (`path`); text poznámek předtím do historie; odmítne zamčené poznámky, chráněné a vyloučené složky |
| `move_folder` | write | přesun / přejmenování složky (`from`, `to`, `update_links`) s úpravou odkazů; stejná pravidla jako `delete_folder` a `move_note` |
| `move_file` | write | přesun / přejmenování přílohy (`from`, `to`, `update_links`) s úpravou odkazů; ve vaultu se zamčenými poznámkami se odmítne |
| `write_attachment` | write | uložení souboru z base64 (`name`, `data_base64`, `note`, nejvýš 700 000 bajtů) do `attachments/` vedle poznámky, s unikátním názvem `<název>-YYYY-MM-DD-HHMM.<přípona>`; nic nepřepíše |
| `request_upload` | write (jen `note62d`) | jednorázová adresa, na kterou se soubor pošle přes HTTP `PUT` místo base64 (`name`, `note` nebo `folder`, volitelně `size`, `sha256`); viz „Upload links“ v [13](13-headless.md#upload-links) |
| `list_versions` / `read_version` / `restore_version` | write | historie verzí poznámky (`path`, `version`): výpis, text jedné verze a obnovení (zápis s uložením současného textu do historie), viz 08 |
| `get_daily_note` | read, write | denní poznámka dnešního nebo zadaného dne (`date`), s `create: true` ji vytvoří ze šablony denních poznámek; s právem `read` jen řekne, zda existuje, a nic nevytvoří |
| `capture` | write | adds a paragraph to the quick note chosen in the app (`text`) |
| `add_journal_entry` | write | a new entry of a journal open to agents (`journal`, `text`, `date`); never into a protected one, the server has no keys |
| `complete_task` | write | zkratka za `update_task` se stavem `done` |

`list_habits`, `get_habit` (both `read`), `log_habit` and `unlog_habit` (both `write`) are the tools for habits ([07](07-ukoly.md), described in [08](08-agent.md)); they follow the rules of the other tools above, and "today" is the day of the configured time zone of the server (`timezone`, default UTC), as for the daily note and tasks. `note62-mcp` does not offer them.

- MCP resources `note62://note/<cesta>` pro poznámky (aby je klient mohl připojit jako kontext) zatím nejsou: `MCPServer` neobsluhuje `resources/*`.
- Bez GUI není schvalování zápisů jako v aplikaci. Ochrana: oprávnění tokenu, vyloučené složky, **každý zápis se uloží do historie verzí** a do auditního logu (kdo – token, kdy, co), takže jde vrátit. Volitelně režim „jen návrhy“ (viz níže).
- Headless může zároveň sloužit jako **vzdálený ACP agent pro iOS** (08): server spustí agenta, který nad vaultem pracuje, a předává mu zprávy z WebSocketu `…/.note62d/acp`. Ve výchozím stavu je to **vypnuté**; zapíná se konfigurací `[acp]` a tokenem s rozsahem `acp`, viz „Vzdálení ACP agenti“ níže.

### Zápisové nástroje (F6-4)

Zápisové nástroje (`noteWriteTools` v `MCPKit`) vidí a smí volat jen token s oprávněním `write` (nebo `propose`) a rozsahem `mcp`; token `read` dostane `403` (otestováno přes HTTP), token jen s rozsahem `dav` `401`. Nástroje jsou vázané na vault, ke kterému patří spojení (více vaultů viz níže).

**Atomicita a souběh.** Zápis jde přes `Vault.createFile` (nikdy nepřepíše) a `Vault.replaceNote(…, ifUnchangedFrom:)` (dočasný soubor + `rename`, přepis jen když se soubor od čtení nezměnil). Změna, která mezitím proběhla (jiný agent, sync klient, ruční úprava), se zjistí: nástroj načte poznámku znovu a zkusí to nejvýše 4× (`edit_note` s `old_text`, který už není, končí chybou); poté vrátí chybu o souběhu, nikdy tiše nepřepíše cizí změnu. Zápisy agentů jdou přes stejnou frontu jako zápisy WebDAV (`DAVStore`), takže se s `PUT`/`MOVE`/`DELETE` neprolnou, a navzájem se řadí po vaultech.

**Historie.** Před přepsáním, přesunem nebo smazáním poznámky se dosavadní text uloží jako verze historie (`SyncKit`, důvod `replacedByAgent`) mimo vault, ve stavovém adresáři. Když se historie uložit nedá, zápis se neprovede. Historie se drží pod `history_max_bytes` i při `restore` a verze téhož přesunu se nesmažou. `state_dir` nesmí být index ani ležet v indexu (index lze smazat a přestavět), konfigurace to odmítne. Historie je v podadresáři `note62d` (nikdy ne ve složce aplikace na stejném stroji), její index se čte, mění a ukládá pod zámkem souboru mezi procesy a drží se pod `history_max_bytes` (nejstarší verze se mažou, nejnovější zůstane). Zamkne-li majitel poznámku (objeví se `X.md.n62lock`) nebo chráněnou složku, verze její cesty se z historie serveru smažou při další změně z watcheru, při `rescan`, nejpozději za 10 minut a při startu (docs/16); nejde-li zjistit, jestli je cesta zamčená (poškozená značka), počítá se za zamčenou (při startu se v takovém případě nemaže nic a čištění se zopakuje později). Jméno poznámky se porovnává bez ohledu na velikost písmen a stejnojmenná poznámka v jiné složce zůstane. Testy: `LockedHistoryCleaningTests`, `AgentWriteHardeningTests`. Zápis, který takovou poznámku zastihne mezi uložením verze a přepsáním, svou verzi hned zapomene: prostý text zamčené poznámky v ní nezůstane. Vrácení: `note62d history <cesta>` vypíše uložené verze, `note62d restore <cesta> [--version <id>]` jednu vrátí (bez `--version` nejnovější) a text, který nahrazuje, uloží také jako verzi, takže jde i vrátit zpět. `restore` smí běžet za provozu serveru: bere zámek vaultu `write.lock`, který drží i server při každé změně přes frontu WebDAV (commity `PUT`, `MOVE`, `DELETE`, `MKCOL` i zápisy nástrojů), takže se s nimi neprolne a poznámku přepíše jen tehdy, když má ještě text, ze kterého se vycházelo. Cestu, která je mezitím zamčená, v chráněné složce nebo skrytá, odmítne. Vytvoření poznámky se vrací smazáním, přesun opačným `move_note`, smazání obnovením z koše (viz „Mazání“ níže; text smazané poznámky je navíc v historii).

**Auditní log.** Každé volání zápisového nástroje, i odmítnuté (špatná cesta, překročený limit, neznámé id, zamčená poznámka), přidá jeden řádek JSON do `audit.log` ve stavovém adresáři vaultu: `time` (UTC), `vault`, `token` (jen název, nikdy tajemství), `tool`, `outcome` (`applied`, `proposed`, `unchanged`, `refused`, `conflict`, `failed`), `summary`, `path`, případně `to`, `version` (verze historie; u `move_note` všechny, oddělené čárkou) a `proposal`. U odmítnutí je v `path` cesta, jak ji agent poslal (zkrácená, očištěná). Souhrn je krátký popis („appended 3 lines“), nikdy obsah poznámky; řídicí znaky v hodnotách se escapují, takže agent nepodvrhne řádek. Soubor se zakládá s právy `0600` (adresář `0700`) bez následování symbolických odkazů, každý řádek se zapíše na konec a `fsync`. Při překročení `max_bytes` (5 MiB) se otočí na `audit.log.1` … `audit.log.<keep>` (výchozí 5), starší se zahodí. Před každým zápisem se ověří, že jde log otevřít pro zápis (`prepare`); když ne, zápis se neprovede. Řádek se zapisuje po provedení zápisu; selže-li to, vrátí nástroj chybu, která říká, že změna proběhla. Log leží mimo vault, WebDAV ani MCP ho nevidí. I `note62d restore` zapisuje do logu (`tool: restore`, `token: cli`).

**Bezpečnost cest.** Cesta je relativní k vaultu: žádné `..`, absolutní cesty, symbolické odkazy ani zakázané názvy; jen `.md`; nic do `.note62/`, do vyloučených složek ani do skrytých cest. Zamčená poznámka (`*.md.n62lock`) a poznámky ve zamčených (chráněných) složkách se nečtou, nepřepisují ani nepřesouvají, nevznikne ani poznámka, která by zamčenou zastínila (stejný název bez `.n62lock`), a `move_note` nic nepřesune do chráněné složky ani z ní (docs/16). Při přesunu se odkazy v neviditelných nebo chráněných poznámkách neupraví (výsledek to hlásí). `update_links: false` přesune jen soubor poznámky: neupraví žádný odkaz (ani v přesouvané poznámce, jejíž relativní odkazy se tak mohou rozbít) a nepřesune přílohy. Přesun, který by přepsal víc než 200 poznámek (`maxRewrittenNotes`), se odmítne s radou použít `update_links: false`, aby dlouhý přesun neblokoval ostatní zápisy; výsledek i audit nesou verze všech přepsaných poznámek, takže jde vrátit celý (obnovit verze a přesunout poznámku zpět). Vstup je omezen: celé tělo požadavku může mít nejvýš 1 MiB + 4 KiB (`maxBodyBytes`) a každý textový argument nejvýš 1 MiB, takže se do jednoho volání vejde o něco méně než 1 MiB textu (JSON escapování přidává bajty); delší text se posílá po částech přes `append_to_note`; `old_text` na 64 KiB a počet náhrad v jednom `edit_note` na 10 000, výsledná velikost se spočítá předem a poznámka nad limit se neprovede (hledání i skládání výsledku jsou lineární). Poškozená nebo nečitelná značka chráněné složky (`.note62/locked-folders`) zastaví všechny zápisy do vaultu s vysvětlující chybou (bezpečné selhání), ne jen zápisy do té složky. Dvojče zamčené poznámky a existující cíl se hledají výpisem složky a porovnávají bez ohledu na velikost písmen a normalizaci Unicode (na Linuxu by jinak `tajná.md` prošla vedle `Tajná.md.n62lock`). Cesta napsaná v jiné formě Unicode (NFC × NFD) vede na soubor nebo složku, která ve vaultu je (`Vault.existingSpelling`): nástroj ji otevře, vedle ní druhou nezaloží a výsledek, historie i audit nesou název z disku. Totéž platí pro soubory, které v pracovní kopii zapíše agent ACP vlastními nástroji (má-li kopie jednu poznámku v obou formách, platí naposledy zapsaná). BOM a konce řádků poznámky se zachovají (nové řádky mají převažující styl poznámky, smíšená poznámka zůstane smíšená); obsah, který by vypadal jako zamčený (`N62LOCK`, i za BOM), se odmítne. Chyby jsou psané pro agenta (co se stalo a co dělat) a neobsahují absolutní cesty serveru.

**Mazání (#531).** `delete_note` a `delete_file` přesunou položku do `.trash/` vaultu na serveru (`Vault.moveToTrash`, tentýž mechanismus a rejstřík času jako smazání v aplikaci), nikdy ji nesmažou natrvalo. Pravidla jsou jako u `move_note`: oprávnění `write` (u `propose` vznikne návrh v `Inbox/` a nic se nesmaže), vyloučené a chráněné složky, `.note62/`, symbolické odkazy (cesta ani složka na ní nesmí být odkaz), jiná velikost písmen v cestě (jméno se najde výpisem složky a smaže se položka se skutečným jménem), zamčená poznámka (i jen její dvojče `X.md.n62lock`) a šifrovaná příloha `*.n62lock` se nesmažou. `delete_file` nesmaže ani nezašifrovanou přílohu ve vaultu, který má zamčené poznámky nebo chráněné složky: odkazy uvnitř nich server nezná, takže neví, jestli je příloha nepoužívá zamčená poznámka (docs/16, „Přílohy a Nepoužité přílohy“). Složku maže jen `delete_folder`, který ji celou zkontroluje. Text poznámky se uloží do historie (soubor jen do koše) a poznámka jde do koše jen tehdy, když má ještě uložený text; mezitím změněná poznámka se nesmaže (chyba o souběhu). Odkazy v jiných poznámkách se nepřepisují; výsledek nese `brokenLinks`, `brokenLinkNotes` a `linkingNotes` (viditelné poznámky, nejvýš 20 cest). Auditní řádek má v `to` cestu v koši (`.trash/…`) a `version`. **Obnovení:** koš se nesynchronizuje (06), takže poznámka zmizí ze serveru a zařízení, která se synchronizují, ji smažou lokálně do svého koše, odkud ji obnoví aplikace (a synchronizace ji pošle zpět); na serveru ji správce vrátí z `.trash/` přesunem souboru zpět. `note62d` koš na serveru sám nevysypává.

**Limity (`[limits]`).** Zápisy nejsou neomezené: historie vaultu se drží pod `history_max_bytes` (výchozí 256 MiB, nejstarší verze se mažou), jeden token smí mít v `Inbox/` nejvýš `max_pending_proposals` čekajících návrhů (20) o `max_pending_proposal_bytes` dohromady (4 MiB) a nejvýš `writes_per_minute` zápisových volání za minutu (60, 0 = bez limitu). Volání nad limit se odmítne s vysvětlením; do auditu se zapíše první odmítnutí v minutě s počtem odmítnutých volání (ne každé zvlášť, aby záplava odmítnutí nevytlačila záznamy o skutečných zápisech). Proměnné prostředí `NOTE62D_HISTORY_MAX_BYTES` a `NOTE62D_WRITES_PER_MINUTE`.

**Režim „jen návrhy“.** Token s `permission = "propose"` (zápis + návrhy) nic nezapíše do poznámek a nesmí mít rozsah `dav` (konfigurace to odmítne; WebDAV by měnil vault přímo, takže takový token bere jako čtecí): každý nástroj vytvoří v `Inbox/` poznámku `Proposal <čas> <nástroj> <název>.md` s hlavičkou (`type: agent-proposal`, `status: pending`, `token`, `tool`, `target`, `created`), popisem a diffem (`diff` blok). Majitel návrh použije ručně nebo smaže. I návrh jde do auditního logu (`proposal`). Složka návrhů je pevně `Inbox/`: nastavení „Poznámky agenta“ (složka uložené konverzace v aplikaci, [08](08-agent.md)) se jich zatím netýká (#590).

**Změny a sync.** Zápis agenta vidí `VaultWatcher` jako každou jinou změnu, takže se objeví v kanálu změn WebDAV (`changes`) a v indexu (otestováno).

Plánované deníky (#1289, zatím neimplementováno): server bude muset přijmout `.note62/journals/` a držet zavřené deníky mimo MCP i vzdálené agenty; aktualizuje se před prvním použitím deníků, viz [ADR 0015](adr/0015-journals.md#agents).

## iCal export úkolů

- `GET /ical/<token>/tasks.ics` – kalendář pro odběr (`webcal://`). Token v URL, protože klienti kalendáře autentizaci hlavičkami podporují špatně.
- **`webcal://`** je jen zápis adresy pro klienty kalendáře: `webcal://notes.example.org/ical/<token>/tasks.ics` je totéž co `https://notes.example.org/ical/<token>/tasks.ics`, klient si schéma přeloží a stáhne kalendář přes HTTPS (server na `webcal` nic zvláštního nedělá, TLS drží reverzní proxy). Adresu se tokenem ber jako heslo: kdo ji má, čte úkoly kanálu.
- **Kanál s Basic autentizací** (`basic_auth = true`): adresa je `/ical/<název kanálu>/tasks.ics` a tajemství jde jako heslo (`Authorization: Basic`, jméno se ignoruje; kdo umí hlavičku `Bearer`, pošle ji také). V adrese, v logu proxy ani v historii prohlížeče tak tajemství není; Apple Kalendář se při odběru zeptá na jméno a heslo. Takový kanál se tajemstvím v adrese neotevře a kanál s tajemstvím v adrese se nečte přes název. Bez přihlášení je odpověď `401` s `WWW-Authenticate: Basic`; název kanálu proto smí mít jen písmena, číslice a `-_.~`.
- Víc kanálů s vlastním filtrem v konfiguraci, např. „Vše“, „Práce“ (`folder: Work`), „Kolo“ (`tag: kolo`).
- Obsah:
  - úkol s časem → `VEVENT` s `DTSTART` a délkou 15 min (nastavitelné), `VALARM` volitelně,
  - úkol bez času → celodenní `VEVENT` (`DTSTART;VALUE=DATE`),
  - `SUMMARY` = text úkolu s prioritou (`!!`), `DESCRIPTION` = cesta k poznámce a odkaz `note62://open?…` (pro klienty, které `URL` neukazují), `URL` = týž odkaz `note62://open?vault=<vaultID>&note=<ID poznámky>`, bez názvu vaultu a bez cesty (#1030: `note` je stabilní ID poznámky, klíč `id`, takže odkaz přežije přejmenování i přesun; #1026: `vault` je sdílené ID vaultu, které klienti převezmou, `VaultService.sharedID`: s šifrovaným přenosem `vaultID` hlavičky, jinak `.note62/vault-id.json`; nikdy vlastní `vault.json` serveru, to žádné zařízení nemusí mít, #1026; malými písmeny, aplikace podle něj vault najde bez ohledu na jeho název na zařízení; #1008; RFC 5545 typ URI: UTF-8 v procentech, mezera `%20`, kódováno vše kromě nevyhrazených znaků; řádek se skládá na 75 oktetů jako každý jiný). A task of a note without an `id` is exported as usual, but without a link: no `URL`, and `DESCRIPTION` holds only the path; nothing is written into the note (owner's decision on #1030). Apple Kalendář ukáže u události, jejíž `URL` míří na schéma registrované nějakou aplikací, řádek s ikonou aplikace a tlačítkem Otevřít; Note62 pro Mac schéma obsluhuje (viz [10 – URL schéma](10-integrace.md#url-schéma-a-handoff)). `VTODO` má obě vlastnosti také, `CATEGORIES` = tagy,
  - `UID` = `<ID poznámky>/<identita úkolu v poznámce>@note62d` (#1030): the stable ID of the note (percent-encoded) and the identity of the task within it (`^<block ID>`, else the UUID the index gave it, see [07 – Identita úkolu](07-ukoly.md#identita-úkolu)), so a rename or a move of the note keeps the event. A note without an `id` keeps the identity from the index (`<identita úkolu>@note62d`); of copies of a note that share an ID, a task whose identity a copy with an earlier path already took keeps the identity from the index too, so no event is lost. Přežije změnu termínu, liší se mezi dvěma úkoly se stejným textem a mezi výskyty opakovaného úkolu (hotový výskyt má jiné ID než nový),
  - opakované úkoly: jen nejbližší výskyt (ne `RRULE`), protože další výskyt vzniká až po dokončení,
  - odložené úkoly (`[~]`): vyexportují se jako neaktivní, bez `VALARM`: `VTODO` má `STATUS:NEEDS-ACTION`, `VEVENT` `STATUS:TENTATIVE`. Připomínky a kalendář aplikace (EventKit) je jako aktivní nevyvážejí,
  - hotové úkoly: vynechat (volba: ponechat s `STATUS:CANCELLED`/předponou ✓ za posledních 7 dní).
- Proč `VEVENT` a ne `VTODO`: Apple Kalendář ani Google Kalendář `VTODO` z odebíraného kalendáře nezobrazí a Připomínky odběr `.ics` neumí. Varianta `tasks-vtodo.ics` s `VTODO` pro klienty, kteří to umí (Thunderbird, DAVx⁵ + Tasks.org) – volitelně.
- Odběr je jen pro čtení. Obnovu řídí klient (Apple 5 min – 1 týden podle nastavení, Google cca 8–24 h, mimo naši kontrolu). `ETag` / `Last-Modified` pro levné dotazy.
- Časové pásmo z konfigurace (`Europe/Prague`), `VTIMEZONE` v souboru.
- Generátor je čistá funkce v `TasksKit` (`ICalExport.generate`, běží i na Linuxu): vstupem jsou úkoly s identitou od volajícího (`ICalTask`), konfigurace kanálu (`ICalConfiguration`: složka, tag, délka události, alarm, pásmo, hotové za N dní, `VEVENT` / `VTODO`) a čas `generatedAt`, který je `DTSTAMP`. Stejný vstup dává stejné bajty (řazení podle termínu a identity, CRLF, skládání na 75 oktetů po znacích UTF-8), takže ETag lze odvodit z obsahu. Pro stabilní ETag má `generatedAt` odpovídat poslední změně dat, ne aktuálnímu času.
- Detaily generátoru: délka události je `DURATION` (uplynulý čas, ne `DTEND` v místním čase), takže přes přechod letního času vydrží; čas, který v den přechodu neexistuje (jaro 02:00–03:00) nebo je dvojznačný (podzim), se zapíše tak, jak ho uživatel napsal, a klient ho podle RFC 5545 čte s posunem před přechodem (jarní 02:50 je 03:50 letního času, podzimní 02:30 je to první, letní); kalendář nemá `METHOD` (patří jen do iTIP zpráv); úkol bez termínu a zrušený úkol se nevypisují; hotový úkol s termínem a `done:` v posledních N dnech (včetně dneška) dostane v `VEVENT` předponu „✓“, ve `VTODO` `STATUS:COMPLETED`; připomínka (`VALARM`) jen u úkolů s časem; `VTIMEZONE` obsahuje konkrétní přechody letního času pro roky úkolů s časem (a rok před nimi), ne `RRULE`, protože Foundation poskytuje přechody a ne pravidla; bez `TZNAME`, aby byl výstup stejný na všech platformách.

### Calendar feed: setup, token rotation, privacy

- **Which tasks.** The default feed has only open tasks (also in progress and postponed) with a due date; done tasks (unless `completed_days` is set), cancelled tasks and tasks without a due date are not exported. A task with a due date only is an all-day event (`DTSTART;VALUE=DATE`, `DTEND` the next day). A task with a time is a timed event; with `all_day = true` on the feed it is an all-day event on its due date as well (no time, no reminder). The `UID` is the identity of the task and does not change with `all_day`, so a calendar app updates the events instead of duplicating them.
- **Tag filters.** `tag = "a"` keeps tasks with that tag; `tags = ["a", "b"]` keeps tasks with at least one of the listed tags (OR). `tag` and `tags` in one feed is a configuration error. `exclude_tags = ["a", "b"]` leaves out tasks with any of the listed tags and wins over the include tags; it combines with `folder` (a task must pass every filter). Matching is the same for all three: `#` is optional, case is ignored, the composed and the decomposed spelling of a diacritic are one tag, and a tag must match as a whole (`projekt` does not match `projekt/a`). Duplicates are ignored; an empty list or an entry that is not a tag (empty, with spaces) is a configuration error. The filters are TOML only: `NOTE62D_ICAL_FEEDS` stays `name:secret,…` (all tasks). Example: a feed `exclude_tags = ["birthday"]` for the main calendar and another with `tags = ["birthday"]`.
- **Off by default.** Without an `[[ical.feeds]]` entry nothing is served: every `/ical/...` address is `404`, the same as for an unknown token.
- **Token rotation.** `note62d feeds token` prints a new random token (256 bits, 64 hexadecimal digits, URL-safe) and writes nothing. Replace the `token` of the feed in the configuration with it and restart `note62d`: the old address stops working (`404`), subscribers need the new address. The token is never logged by the server; run the command where nobody looks at your terminal history and delete it from the shell output when you are done.
- **Encrypted vaults.** The server must read the notes. A vault encrypted as a whole (`n62-vault.json` in its root, see [06](06-sync.md)) cannot have a feed: `note62d` refuses to start with a message that names the feed. The encrypted transport works (the server holds the key and stores plain text).
- **Privacy.** Anyone who has the address sees the tasks of the feed (text, note path, due date, priority) and can read them without signing in; treat the address as a password, do not paste it into public places, and rotate the token when it leaks. Use `folder` or `tag` to export only what you want to share, or `basic_auth` when the calendar app can ask for a password. The feed has its own rate limit and failed-login lockout (see "Provoz a monitoring").

## Ostatní

- **Notifikace bez zařízení (návrh):** headless může posílat připomínky úkolů přes push služby, e-mail nebo webhook – užitečné pro sdílené úkoly. Otevřená otázka.
- **Jednoduché webové rozhraní (návrh):** jen pro čtení, hledání a náhled poznámek z prohlížeče (stejný JS bundle náhledu). Otevřená otázka.
- **Zdraví a provoz:** `/healthz`, metriky Prometheus (`/metrics`: počet poznámek a úkolů, doba indexace, chyby, počty požadavků), logy na stderr. Hotovo, viz „Provoz a monitoring“.
- **Zálohy:** historie verzí na serveru je zároveň záloha vaultu. Noční snapshot (tar.zst) do S3 zatím není.
- **Bezpečnost:** server vystavený do internetu jen za reverse proxy s TLS (např. Caddy, nginx). Omezení počtu požadavků na token a na neúspěšná přihlášení, žádné výchozí heslo, tokeny uložené jen jako otisk a první token vytvořený při prvním spuštění, je-li nastavený `token_store` (viz „Provoz a monitoring“).

## Stav implementace

Hotovo v první části (issue F6-1), kód v `Tools/note62d` ([01](01-architektura.md)):

- spustitelný `note62d` + knihovna `Note62dKit`; Hummingbird 2, Swift 6, běží na macOS i Linuxu,
- konfigurace `note62d.toml` + proměnné prostředí (níže),
- `POST /mcp` – MCP přes Streamable HTTP s bearer tokenem a čtecími nástroji z `MCPKit`,
- `GET /ical/<token>/tasks.ics` a `tasks-vtodo.ics` – iCal přes `ICalExport`,
- `GET /healthz`,
- index nad vaultem (`VaultIndexer`) a sledování změn přes `VaultWatcher` (inotify na Linuxu, FSEvents na macOS, záloha polling); `VaultKit` už inotify i polling má, v tomto kroku se jen použily,
- `Dockerfile` (multi-arch).

Hotovo v F6-5 (WebDAV) a #192 (více vaultů): WebDAV sync server s kanálem změn, více vaultů v jedné instanci, běh za reverzní proxy (viz níže). Hotovo v #199: WebSocket s oznámením změn (`notify`) a jeho klient v `SyncKit`.

Hotovo v F6-4: zápisové nástroje MCP, auditní log, historie verzí a režim „jen návrhy“ (viz „Zápisové nástroje“).

Hotovo v F6-6: vlastní SQLite v image a kontrola jejích schopností při startu, vícefázový Docker image bez root uživatele s `HEALTHCHECK`, CI (sestavení na PR, ruční publikace) a návod na nasazení (viz „Nasazení“). Měření paměti a doby indexace v kontejneru dělá ruční workflow `note62d measure` (viz „Měření paměti a doby indexace“).

Hotovo v F6-7: provozní doplňky (viz „Provoz a monitoring“): `/metrics`, omezení počtu požadavků a neúspěšných přihlášení, tokeny jako otisky, příkaz `note62d tokens` a první token při prvním spuštění (jen s nastaveným `token_store`), kanály iCal s Basic autentizací a `webcal://`, ochrana před vyčerpáním limitu sledování souborů při startu.

Hotovo v #308: šifrovaný přenos (viz „Šifrovaný přenos“, [ADR 0008](adr/0008-sifrovany-prenos-note62d.md)): příkaz `note62d encryption`, klíč vaultu na serveru a synchronizační rozhraní, které se klientům jeví jako šifrované úložiště.

Nebude se dělat: stdio `note62d mcp` (na lokální agenty je `note62-mcp`). Zůstává: když se limit sledování souborů vyčerpá až za běhu (nová složka), `VaultWatcher` přejde sám na polling, ale server o tom zatím neví (nezapíše to do logu ani do metrik).

### Konfigurace

Soubor `--config <cesta>` (jinak `$NOTE62D_CONFIG`, jinak `./note62d.toml`, pokud existuje). Příklad je v `Tools/note62d/note62d.example.toml`. Proměnné prostředí mají přednost před souborem:

| Soubor | Proměnná | Výchozí | Význam |
| --- | --- | --- | --- |
| `[vault] path` | `NOTE62D_VAULT` | – (povinné) | složka vaultu (musí mít `.note62/vault.json`, jinak `allow_init`) |
| `[vault] index_dir` | `NOTE62D_INDEX_DIR` | adresář dat aplikace | kde leží `index.sqlite` (v kontejneru `/data/index`) |
| `[vault] exclude` | `NOTE62D_EXCLUDE` | – | složky skryté před MCP, iCal i WebDAV (čárkou oddělené v proměnné) |
| `[vault] allow_init` | `NOTE62D_ALLOW_INIT` | `false` | otevřít složku bez `.note62/vault.json` a založit ji; platí pro všechny vaulty instance (pro jediný vault z `[[vaults]]` jeho vlastní `allow_init`) |
| `[server] host` | `NOTE62D_HOST` | `127.0.0.1` | adresa, na které se poslouchá (v kontejneru `0.0.0.0`) |
| `[server] port` | `NOTE62D_PORT` | `8062` | port |
| `[server] timezone` | `NOTE62D_TIMEZONE` | `UTC` | pásmo pro iCal a „dnes“ v pohledech úkolů |
| `[server] allowed_origins` | `NOTE62D_ALLOWED_ORIGINS` | – | povolené hlavičky `Origin` mimo vlastní host |
| `[vault] state_dir` | `NOTE62D_STATE_DIR` | podadresář `note62d` vedle indexu (`history/`, `audit.log`) | kde leží historie verzí a auditní log; musí být mimo vault a nesmí ho sdílet dva vaulty |
| `[limits] history_max_bytes, max_pending_proposals, max_pending_proposal_bytes, writes_per_minute` | `NOTE62D_HISTORY_MAX_BYTES`, `NOTE62D_WRITES_PER_MINUTE` | 256 MiB, 20, 4 MiB, 60 | limity zápisů agentů, viz „Zápisové nástroje“ |
| `[limits] notify_connections_per_token` | – | 8 | souběžná spojení oznámení (`notify`) na token a vault |
| `[audit] max_bytes, keep` | `NOTE62D_AUDIT_MAX_BYTES` | 5 MiB, 5 | velikost, při které se auditní log otočí, a kolik starých souborů se drží |
| `[[vaults]] name, path, index_dir, state_dir, exclude, allow_init` | – | – | další vaulty, viz „Více vaultů“; `allow_init` (výchozí `false`) založí vault jen v této složce |
| `[server] trust_forwarded_headers` | `NOTE62D_TRUST_FORWARDED` | `false` | věřit `X-Forwarded-Prefix` (jen za proxy, která ji nastavuje) |
| `[server] public_path` | `NOTE62D_PUBLIC_PATH` | – | předpona, kterou proxy v cestě ponechává (server ji z cesty odebere a dává ji do adres v odpovědích) |
| `[dav] enabled` | `NOTE62D_DAV` | `false` | zapnout WebDAV (viz „WebDAV sync server“: potřebuje token s rozsahem `dav`) |
| `[dav] max_request_bytes` | `NOTE62D_DAV_MAX_REQUEST_BYTES` | 104857600 | největší soubor v jednom `PUT`; větší dostane `413` s textem |
| `[encryption] key_file` | `NOTE62D_ENCRYPTION_KEY_FILE` | `encryption/vault.key` ve stavové složce | kde server čte klíč vaultu pro šifrovaný přenos (u `[[vaults]]` `encryption_key_file`); **absolutní cesta** mimo každý vault; zadaný `key_file` nebo značka ve vaultu znamená `required`, viz „Šifrovaný přenos“ |
| `[encryption] required` | `NOTE62D_ENCRYPTION_REQUIRED` | `false` | vault se smí obsluhovat jen šifrovaně: chybějící hlavička, klíč nebo stavová složka server **zamkne** (`503`), nikdy ho nepřepnou na nešifrovaný (u `[[vaults]]` `encryption_required`) |
| `[encryption] header_writes` | `NOTE62D_ENCRYPTION_HEADER_WRITES` | `true` | klient smí přes síť vyměnit hlavičku (změna hesla z aplikace); `false`: `PUT` hlavičky dostane `403` a heslo se mění jen `note62d encryption password` (u `[[vaults]]` `encryption_header_writes`) |
| `[[tokens]] name, token, permission, vaults, scopes` | `NOTE62D_TOKENS` | – | tokeny, `permission` je `read`, `write` nebo `propose`, `vaults` vaulty, které token otevírá, `scopes` k čemu slouží (`mcp`, `dav`, `acp`; bez nich jen `mcp`); v proměnné `jméno[@vault+vault][#mcp+dav+acp]:read\|write\|propose:tajemství,…` |
| `[acp] connections, connections_per_token, configure_timeout_seconds, terminate_grace_seconds, max_snapshot_files, max_snapshot_bytes, max_file_bytes, max_changes_per_sync, max_changes_per_session, max_deletes_per_sync, work_dir, tools` | – | 4, 2, 10, 5, 50000, 512 MiB, 8 MiB, 500, 5000, 50, adresář pro dočasné soubory, `true` | vzdálení ACP agenti: limity spojení, pracovní kopie a nástroje Note62, viz „Vzdálení ACP agenti“ |
| `[[acp.agents]] name, command, args, env, pass_env, vaults, default, isolated` | – | – (bez agenta je funkce vypnutá) | agenti, které server smí spustit; `isolated` už nic nedělá (agent má plná práva), klíč se jen přijme, aby starší soubor nespadl |
| `[[ical.feeds]] name, token, vault, folder, tag, tags, exclude_tags, event_minutes, alarm_minutes, completed_days, basic_auth, all_day` | `NOTE62D_ICAL_FEEDS` | – | kanály iCal; v proměnné `jméno:tajemství,…` (všechny úkoly); `basic_auth = true` čte kanál přes Basic bez tajemství v adrese; `all_day = true` zapíše každý úkol jako celodenní událost v den termínu (čas se ignoruje, bez připomínky); `tags = ["a", "b"]` ponechá úkoly s aspoň jedním z tagů, `exclude_tags` vynechá úkoly s kterýmkoli z nich (jen TOML, ne v proměnné) |
| `[server] token_store` | `NOTE62D_TOKEN_STORE` | – | soubor s tokeny, které spravuje `note62d tokens` (jen otisky); bez něj se příkaz ani první token nepoužijí; musí ležet mimo každý obsluhovaný vault (jinak start skončí chybou) |
| `[monitoring] metrics, token, healthz_public` | `NOTE62D_METRICS`, `NOTE62D_METRICS_TOKEN`, `NOTE62D_HEALTHZ_PUBLIC` | `false`, –, `true` | `/metrics` (potřebuje vlastní `token`) a to, zda `/healthz` smí kdokoli |
| `[rate_limit] requests_per_minute, dav_requests_per_minute, feed_requests_per_minute, failed_logins, failed_login_window_seconds, lockout_seconds, trusted_proxies` | `NOTE62D_REQUESTS_PER_MINUTE`, `NOTE62D_DAV_REQUESTS_PER_MINUTE`, `NOTE62D_FAILED_LOGINS`, `NOTE62D_TRUSTED_PROXIES` | 600, 6000, 60, 20, 600, 300, – | omezení počtu požadavků, viz „Provoz a monitoring“; `0` omezení vypne |

Tokeny a tajemství kanálů musí mít aspoň 20 znaků (tajemství lze místo textu zadat jako otisk `sha256:<64 hex>`, viz „Provoz a monitoring“), nesmí být zástupný text z příkladu a nesmí se opakovat (tajemství a jeho otisk jsou totéž tajemství); token kanálu nikdy neotevře MCP (a naopak), protože leží v URL a ta se zapisuje do logů proxy. Server samotný URL do logu nepíše (chybu požadavku zapíše s cestou, ve které je tajemství kanálu nahrazeno `<redacted>`). Chyba v souboru (neznámý klíč, špatný typ) zastaví start s řádkem chyby, nikdy se tiše neignoruje.

### HTTP rozhraní

- **`POST /mcp`**: jedna zpráva JSON-RPC v těle, odpověď `application/json` (nebo `202` pro notifikaci). Bez tokenu `401`, špatná hlavička `Origin` `403`, před dokončením první indexace `503` s `Retry-After`. Klient staré revize po `initialize` dostane hlavičku `Mcp-Session-Id` (relace se drží v paměti, nejvýše 256, po hodině nečinnosti zanikají, patří tokenu, který je otevřel, a skončí, když se změní jeho oprávnění; `DELETE /mcp` ji ukončí). Moderní revize relaci nepotřebuje. `GET /mcp` je `405` (server neposílá vlastní stream).
- **Oprávnění:** token `read` vidí jen nástroje označené jako čtecí a volání zápisového nástroje dostane `403` s chybou JSON-RPC (`-32001`); token `write` a `propose` vidí všechny (zápisové nástroje viz „Zápisové nástroje“).
- **`GET /ical/<token>/tasks.ics`** (`VEVENT`) a **`tasks-vtodo.ics`** (`VTODO`): kalendář kanálu. Neznámý token je `404`. `DTSTAMP` je pozdější z času poslední změny indexu a začátku dne v časovém pásmu serveru, takže se výstup nemění, dokud se nemění data; `ETag` je otisk obsahu, podporuje `If-None-Match` (`304`) a `Last-Modified`.
- **`GET /healthz`**: `200 {"status":"ok"}`, když jsou všechny vaulty zaindexované, jinak `503` jako `starting` nebo `error` (chyba jednoho vaultu neshodí ostatní, jen se tu ukáže). Bez přihlášení bez jmen vaultů a bez čísel; `vaults` se stavem všech vaultů je navíc jen pro token monitoringu (ne pro tokeny MCP a WebDAV), viz „Provoz a monitoring“.

### Upload links

A file does not have to go through the model as base64. An agent asks the MCP tool `request_upload` for a one-time address and sends the file to it:

```sh
curl --fail-with-body -T scan.pdf 'https://notes.example.org/upload/<key>'
# {"bytes":48213,"link":"![[scan-2026-12-27-1830.pdf]]","path":"attachments/scan-2026-12-27-1830.pdf"}
```

- **Who gets it:** a token with the `write` permission and the `mcp` scope. A token that only proposes changes is not offered the tool. `write_attachment` stays for very small files.
- **Arguments:** `name` (with the extension), then `note` (the file goes to `attachments/` next to it), `folder` (an existing one, its `attachments/`) or neither (`attachments/` in the root); optionally `size` and `sha256`, which are then checked.
- **The link:** the address holds a random key, works for 30 minutes and for one stored file. `PUT` or `POST`, the file is the body. A refused, failed or interrupted upload stores nothing and may be repeated until the link expires. An unknown, used or expired key gets the same `404`, and wrong keys count as failed logins. Revoking the token ends its links; so does a restart of the server.
- **The file:** named and placed as any attachment (docs/05), never replaces a file, never a note or a locked note, nothing into excluded or protected folders, `.note62/` or through symbolic links. It is received into `uploads/` in the state folder, outside the vault, and moved into place when it is complete; the other devices get it by synchronization.
- **Logs:** every link and upload, refused ones too, is in the audit log with the name of the token. The key is never logged by the server. A reverse proxy logs addresses, so it sees keys; they are spent after one upload.
- **TLS** only, as for MCP, also when the vault uses the encrypted transport (the file is not encrypted on the way by the server).
- **Behind a proxy:** the address in the answer uses the `Host` of the MCP request and `https` (`http` only on the machine itself, or what `X-Forwarded-Proto` says with `trust_forwarded_headers`). Let the proxy accept a body of at least `[uploads] max_bytes` (nginx: `client_max_body_size 50m;`).

| Key in `[uploads]` | Default | Meaning |
| --- | --- | --- |
| `max_bytes` | 52428800 | largest file; refused before reading when the size is known |
| `max_open_links` | 20 | links waiting at once |
| `per_minute` | 30 | uploads, and apart from them new links, of one token in a minute (`0` = no limit) |
| `max_pending_bytes` | 209715200 | most bytes all running uploads may have together |

### Upload keys

A service or a script without MCP (a scanner, a mail rule) adds files with a key of its own:

```sh
note62d tokens add scanner --scope upload --folder Invoices   # [--note] [--vault <name>]; the key is shown once
curl --fail-with-body -T scan.pdf -H "Authorization: Bearer $KEY" 'https://notes.example.org/upload?name=scan.pdf'
note62d tokens revoke scanner                                  # works at once
```

The key only adds files to one folder of one vault (into its `attachments/`): it reads, lists, replaces and deletes nothing and opens neither MCP nor WebDAV. It is kept as a fingerprint in the token store (it cannot be written in `note62d.toml`) and goes in the `Authorization` header, never in the address. With `--note` a note with the name, the date and the embedded file is made in the folder for each file, and the answer has its path as `note`. The rules of the files, the limits of `[uploads]` (except `max_open_links`), the audit log and the protection against guessing are those of upload links; under `/v/<vault>/upload` for the vault of a multi-vault server.

### Více vaultů

Jedna instance může sloužit víc vaultů. Každý má jméno (`a-z`, `0-9`, `-`, `_`, nejvýš 64 znaků; názvy `v`, `healthz`, `mcp`, `ical`, `dav` jsou rezervované) a vlastní index, vyloučené složky, sledování změn, relace MCP, mezipaměť kalendářů a kanál změn. Nic z toho se mezi vaulty nesdílí.

**A vault whose ignore rules are not known is not served (#1321).** When `.note62/settings.json` of a vault cannot be read or is damaged ([01](01-architektura.md)), `note62d` logs the vault and the reason at the start and serves the other vaults. Requests of a known token for that vault get `503` (not `404`, so that a client does not take it for gone; a remote agent's connection is closed with `1013`, an outage which the client tries again), `/healthz` answers `error` and the metrics count the vault as failed. With no vault left the start is refused. The commands for one vault (`history`, `restore`, `encryption`) refuse such a vault with the reason. After the file is fixed, restart the server. The calendar feeds of the vault answer `404`.

```toml
[[vaults]]
name = "main"
path = "/data/main"
index_dir = "/data/index/main"
exclude = ["Private"]

[[vaults]]
name = "sandbox"
path = "/data/sandbox"
index_dir = "/data/index/sandbox"

[[tokens]]
name = "laptop"
token = "<openssl rand -hex 24>"
permission = "write"
vaults = ["main", "sandbox"]

[[tokens]]
name = "test-agent"
token = "<openssl rand -hex 24>"
permission = "read"
vaults = ["sandbox"]

[[ical.feeds]]
name = "main-tasks"
token = "<openssl rand -hex 24>"
vault = "main"
```

- **Adresy:** `/v/<jméno>/dav/`, `/v/<jméno>/mcp`, `/v/<jméno>/ical/<token>/tasks.ics`. Vault ze sekce `[vault]` (stará konfigurace s jedním vaultem, jméno `default`) je dostupný i bez předpony (`/dav/`, `/mcp`, `/ical/…`); v nové konfiguraci jen s `[[vaults]]` adresy bez předpony nejsou.
- **Izolace:** token otevírá jen vaulty z `vaults`; při víc vaultech je seznam povinný, stejně jako `vault` u kanálu iCal. Tajemství jednoho vaultu je v jiném prostě špatné tajemství (`401`). Kanál iCal je vázaný na svůj vault. `MOVE` nikdy nepřekročí vault.
- **Neznámý vault:** bez platného tokenu je odpověď `401` stejná pro vault, který existuje, i pro ten, který ne. Až platný token (pro nějaký vault) dostane u neexistujícího vaultu `404`. Adresa iCal je vždy `404`.
- Chyba při otevření vaultu zastaví start (špatná konfigurace); chyba indexace jednoho vaultu za běhu ho označí `error` a ostatní běží dál.

### WebDAV sync server

`/dav/` (resp. `/v/<jméno>/dav/`) je sync server pro aplikaci Note62 (`WebDAVAdapter` v `SyncKit`) a čitelný i pro běžné WebDAV klienty. Metody: `OPTIONS`, `PROPFIND` (`Depth` 0 a 1; `infinity` je `403`), `GET`, `HEAD`, `PUT`, `DELETE`, `MKCOL`, `MOVE`. Zámky (`LOCK`) server neumí: aplikace nezamyká, píše podmíněně.

- **Autentizace:** tokeny z konfigurace, ale jen ty s rozsahem `scopes = ["dav"]`. WebDAV čte i zapisuje celý vault včetně příloh a zamčených souborů a nezapisuje auditní log, proto má **synchronizační token svůj vlastní** a token agenta (MCP, bez `scopes` jen `mcp`) k WebDAV nepustí; stejně tak synchronizační token s rozsahem jen `dav` neotevře MCP. `Authorization: Basic` (jméno se ignoruje, heslo je token) nebo `Bearer`. Bez přihlášení `401` s `WWW-Authenticate: Basic`; tajemství se porovnávají v konstantním čase a nejsou v logu. Token `read` smí jen číst, zápis má `403`.
- **ETag složky je hluboký:** mění se při jakékoli změně kdekoli pod složkou (zápis, přepis, smazání, přesun nebo přejmenování souboru i složky, vytvoření a smazání složky), takže klient u `PROPFIND Depth: 1` pozná nezměněnou podsložku jen z jejího ETagu a nečte ji (`folderETagsDeep = true`, viz 06). Tvar je `"<běh>-<číslo>-<vlastní verze>"`. **Číslo** se udržuje průběžně, nikdy se nepočítá procházením stromu: každá změna zvýší globální čítač a zapíše ho všem složkám nad změněnou cestou (u složky, která vznikla, zmizela, se přesunula nebo byla nahrazena, i jí samotné a vše pod ní); číslo složky je největší z čísel změn v ní a pod ní. Čísla jen rostou, takže se ETag složky nikdy nevrátí k hodnotě, kterou měla pro jiný obsah (ani když složku smažeš a založíš znovu pod stejným jménem, nebo ji nahradíš přesunem). Zápis se zaznamená v tomtéž kroku, který ho provede, ještě před odpovědí klientovi, takže klient po dokončené změně nikdy nedostane starý ETag; ETag složky se přitom čte dřív než její obsah, takže je nejhůř starší než obsah (klient se podívá znovu), nikdy novější. Selhaný krok (přesun, který se zastavil v půli) se zaznamená také. **Běh** je náhodný a nový při každém startu serveru: čítač po restartu začíná znovu, běh zaručí, že se žádný ETag před restartem nerovná žádnému po něm; každý klient proto po restartu jednou projde celý strom a pak zase přeskakuje. **Vlastní verze** je velikost, čas změny a inode samotné složky (jako dřív): změna přímých položek, o které se nikdo nedozvěděl, změní aspoň ETag té složky. **Změny mimo server** (jiný program, který píše do složky vaultu, `note62d restore`) zná server jen tak, jak je ohlásí sledování vaultu (události nebo opakované porovnávání, viz „Více vaultů“ a limit sledování): ohlášená změna se zapíše stejně jako vlastní zápis, a protože ji sledování ohlásí až po chvíli, může klient změnu uvidět o tuto chvíli později (nejpozději při dalším běhu, po ohlášení se ETag změní). Ohlášení „přišlo se o události“ (`rescan`), opravná kontrola indexu, která našla změnu, a zápis nástrojů agentů (MCP, neříkají, kam psaly) označí jako změněnou celou hierarchii: jeden úplný výpis. Dokud sledování vaultu neběží (start serveru, selhání sledování, indexace skončila chybou) a po každé změně tohoto stavu server žádný ETag složky nezaručuje: každý dotaz dostane nový, takže klient nic nepřeskočí a capability probe nahlásí `folderETagsDeep = false`. Změny v cestách s pravidly `ignore`, které sledování nehlásí, zná server z porovnání ignorované části vaultu (nejvýš jednou za sekundu při dotazu na změny). Protože klient bez endpointu změn by je jinak nezjistil, server toto porovnání **vždy** udělá znovu před každým `PROPFIND` kořene (hloubka 0 i 1, tedy na začátku každého úplného výpisu), dřív než vydá první ETag složky; první porovnání po startu označí všechno jako změněné. Cena: místní průchod vaultem (`stat` všech položek) při každém výpisu kořene, bez HTTP; klient s kurzorem ho stejně vyvolá při dotazu na změny. Složku vlastních zkušebních souborů šifrovaného přenosu (`probe`) spravuje jen server, proto je její ETag sledovaný od startu a probe šifrovaného vaultu hlubokou verzi prokáže. **Cena:** změna zvedne čítač a zapíše ho složkám nad sebou, tedy `hloubka` záznamů v hašovací tabulce (mikrosekundy), dotaz na ETag složky je `hloubka` hledání; strom se neprochází při dotazu ani při startu. Paměť je jeden záznam (cesta a číslo, řádově sto bajtů) na každou složku nebo cestu, kde se od startu něco změnilo (ne na každou složku vaultu), a při překročení 200 000 záznamů se zahodí a označí se vše jako změněné. Vault s 100 000 poznámkami v 10 000 složkách tak stojí při startu nic, při zápisu pár záznamů a při klidném vaultu klient místo 10 000 `PROPFIND` pošle jeden. Úplný výpis dál dělá klient každý desátý běh a po restartu serveru (viz 06).
- **Verze a ochrana proti přepsání:** každý soubor má silný `ETag` (velikost, čas změny, inode; přepis stejně velkého souboru ho změní). `PUT` s `If-None-Match: *` na existující soubor a s `If-Match` na jinou verzi jsou `412` a nic nemění; `DELETE` totéž s `If-Match`; `MOVE` s `If-Match` na jinou verzi zdroje je `412` (kontroluje se ve stejném kroku jako přesun, nic se nepřesune); `MOVE` s `Overwrite: F` na existující cíl je `412`. Zápis jde přes dočasný soubor (`fsync` před `rename` i složky po něm), takže se nikdy nezapíše půlka souboru; tělo `PUT` se do něj ukládá po částech a `GET` se posílá po částech, velký soubor nezabere paměť. Zápisy se řadí za sebou, ze dvou souběžných `PUT` se stejným `If-Match` uspěje právě jeden. Dočasné soubory (`.n62d-tmp-*`, vlastní předpona serveru) nejsou vidět; po pádu se při startu uklidí ty starší než minuta a ve viditelné části vaultu (cizí soubory a `.note62/` se nedotknou). Složka odložená při nahrazení se po pádu vrátí na místo, když tam nic není.
- **`MOVE` a `DELETE`:** zdroj a cíl se nesmějí překrývat (stejná cesta, cíl uvnitř zdroje i zdroj uvnitř cíle) – `403`, nic se nesmaže. Soubor nahradí soubor jedním `rename`, složka složku až po úspěšném přesunu (původní cíl se uloží stranou), jiný druh cíle je `409`; přejmenování jen ve velikosti písmen je přejmenování. Složku, v níž leží vyloučená složka, nejde smazat ani přesunout (ani jí nahradit cíl): `403`. Chybějící složka je `409`, `MKCOL` na existující `405`.
- **Cesty:** žádné `.`/`..`, žádný symbolický odkaz na cestě (ani k souboru), nic se nečte ani nezapisuje mimo vault (`403`). Vyloučené složky a `.note62/` neexistují (`404` při čtení, `403` při zápisu, ve výpisu chybí), i ve variantě s jinou velikostí písmen či normalizací a pod jiným názvem téže složky (porovnává se i identita složky na disku). **Výjimka je stav zámků ([16](16-zamcene-poznamky.md)):** klienti vidí, čtou, zapisují a mažou jen `.note62/locked.json`, `.note62/lock-journal/<název>.json`, `.note62/lock-journal/acks/<název>.json`, `.note62/lock-keys/<název>.json` a `.note62/locked-folders/<název>.json` (`<název>` jsou ASCII písmena, číslice, `-`, `_`, `.` a přípona `.json`, ne tečka na začátku; píše se přesně takhle, jiná velikost písmen je skrytá). The marks of the journals `.note62/journals/<name>.json` (ADR 0015) are accessible the same way. Složky `.note62` a ty podsložky ve výpisu jsou, ale nejdou smazat, přesunout ani nahradit souborem; `MOVE` z `.note62/` a do něj je `403`. Cokoli jiného pod `.note62/` (`vault.json`, `settings.json`, `lock-erased/`, `lock-pending/`, značka šifrování…) zůstává skryté, a vyloučená složka nastavená v konfiguraci skrývá i tyto cesty. Změny těchto souborů jdou do protokolu změn jako ostatní. Zakódované `/` ve jménu je `400` (i v `Destination`); `Destination` se dekóduje jednou.
- **Shared vault ID (#1008):** below `.note62/` the clients see, apart from the lock state, `.note62/vault-id.json`, the ID every client of the vault adopts (docs/06, "Shared vault ID"). At the start, before WebDAV serves anything, `note62d` reads it; a vault set up on the server first has none, and the server writes the ID of its own `vault.json` there (created exclusively, never over a file). The file can only be created through WebDAV, and only with an ID in it (`403` otherwise); a `PUT` over an existing file is `412` and `DELETE` is `403`, so a client cannot move the vault to another ID. A file without an ID is left as it is and the server uses its own ID (said in the log). With the encrypted transport the shared ID is the `vaultID` of the header the clients get. `VaultService.sharedID` holds it for what the server tells others (links of the iCal feed and of MCP, part 2 of #1008); the state of the server (index, history, the encryption folder, the mark `encryption-required`) stays under the ID of its own `vault.json`, so nothing is rebuilt.
- **Rozšíření Note62:** `OPTIONS` vrací `X-Note62-Server: note62d/<verze>` a `X-Note62-Features: changes, notify, delete-if-empty`. `DELETE` s hlavičkou `X-Note62-Delete-If-Empty` smaže jen prázdnou složku v jednom kroku s kontrolou (`rmdir`); složka s čímkoli uvnitř nebo soubor vrátí `412` a nic se nesmaže (#1017, viz [06](06-sync.md), „Prázdné složky“). `GET <dav>/.note62d/changes?since=<kurzor>` vrátí `{"cursor":…,"paths":[…],"reset":false}` s cestami, které se od kurzoru změnily (zápisy přes WebDAV, změny na disku, které vidí sledování vaultu, a změny v cestách s pravidly `ignore`, které sledování nehlásí a server je proto při každém dotazu porovná sám (nejvýš jednou za sekundu); vlastní zápis se neopakuje, vyloučené a dočasné cesty se nezapisují). `reset: true` (kurzor chybí, je z jiného běhu serveru, starší než ohraničený log, sledování mohlo přijít o události, nebo selhala indexace a sledování se zastavilo: pak dostává `reset` každý kurzor až do restartu serveru) znamená „vypiš všechno“.
- **Oznámení o změně (`notify`):** WebSocket `<dav>/.note62d/notify` (pro vault `/v/<jméno>/…` na jeho adrese). Vyžaduje stejný token a rozsah `dav` jako WebDAV, ověřuje se při navázání spojení hlavičkou `Authorization`. Prohlížeč ji ze stránky poslat neumí, ale má-li uložené přihlášení Basic k tomuto serveru (zadal ho pro WebDAV), přiloží je k navázání spojení z libovolné stránky, proto se kontroluje i `Origin`: navázání s hlavičkou `Origin`, která neodpovídá hostu požadavku ani není v `allowed_origins`, se odmítne (stejně jako u MCP). Navázání bez `Origin` (aplikace, příkazová řádka) projde. Server pošle `{"event":"hello","cursor":"…"}` a pak při každé změně `{"event":"changed","cursor":"…"}`; zprávy se slučují (nejvýš jedna za 100 ms) a **nenesou cesty**, jen „něco se změnilo“ a kurzor, takže nic neprozradí o chráněných ani vyloučených položkách. Klient si změny vyzvedne přes `changes`. Oznámení přijde jen pro změny, které server zná hned (zápisy přes WebDAV a změny na disku, které vidí sledování vaultu): změny v cestách s pravidly `ignore` zjistí server až při dotazu `changes`, takže se k nim klient dostane nejpozději při dalším pravidelném běhu. Na jeden token a vault je nejvýš 8 souběžných spojení (`[limits] notify_connections_per_token`), další dostane `429`. Obyčejné `GET` na stejnou adresu bez upgradu dostane `401` (bez tokenu), `426` (upgrade chybí) nebo `429`. Odmítnuté navázání spojení knihovna WebSocketu vyřizuje přesměrováním, ne `401`, klient to bere jako selhání spojení. Bez WebSocketu (starý server, proxy, která upgrade nepustí) klient pravidelně volá `changes`.
- **Velikost:** `max_request_bytes` omezuje jeden `PUT`; větší soubor dostane `413` a text s limitem, aplikace to hlásí jako příliš velký soubor. Nastav ho nejvýš na limit proxy před serverem.

### Vzdálení ACP agenti

Server umí pro aplikaci (iOS) spustit agenta ACP a předávat mu zprávy přes WebSocket. Protokol, který klient očekává (hlavičky, `hello`, `configure`, rámcování, kódy zavření), je v [08](08-agent.md#vzdálení-agenti-f7-2b-klient-server-note62d-a-nabídka-v-panelu-hotové); tady je, co dělá a hlídá server.

**Zapnutí.** Ve výchozím stavu je vypnuté: bez `[[acp.agents]]` je cesta `<adresa vaultu>/.note62d/acp` `404` (a bez tokenu `401`, takže se z odpovědi nepozná, které vaulty agenta nabízejí) a `X-Note62-Features` neobsahuje `acp`. Agent s `vaults` se nabízí jen těm vaultům, které jmenuje; `default = true` označí agenta, kterého server použije, když klient nepošle `X-Note62-Agent` (nejvýš jeden na vault; bez výchozího se vezme první nabízený agent v pořadí souboru).

```toml
[acp]
# work_dir = "/var/lib/note62d/acp"       # kde vznikají pracovní kopie; mimo každý vault, rychlý disk
# connections = 4                         # souběžných relací celkem
# connections_per_token = 2               # a na jeden token

[[acp.agents]]
name = "coder"                            # to, co klient posílá v X-Note62-Agent
command = "/usr/local/bin/my-acp-agent"   # program, který mluví ACP přes stdio (cesta nebo název v PATH)
args = ["--acp"]                          # {cwd} v argumentech a v env nahradí pracovní složka relace
pass_env = ["MODEL_API_KEY"]              # co z prostředí serveru agent dostane
# vaults = ["main"]
# default = true

[acp.agents.env]
MODE = "headless"
```

**Práva agenta: upozornění pro správce serveru.** Vzdálený agent běží s **plnými právy a bez omezení** (#499, stejně jako lokální ACP agent v aplikaci, viz [08](08-agent.md#plná-práva-561)): server ani aplikace žádosti agenta o oprávnění nezdržují, nekontrolují jeho příkazy, neodmítají jeho zápisy a nevynucují úroveň oprávnění ani vyloučené složky. Pracovní kopie (viz níže) je jen pohled na soubory, **ne hranice**: agent je proces serveru a **běží s právy uživatele, pod kterým běží `note62d`**. Agent se shellem proto přečte a změní všechno, co ten uživatel smí: vault na disku pod absolutní cestou (i soubory, které do kopie nepřišly), konfiguraci, index, historii verzí, auditní log a **prostředí serveru** (`/proc/<pid serveru>/environ` s tokeny v `NOTE62D_TOKENS`); smí také zapisovat do vaultu mimo celou logiku serveru a volat síť. Kdo dostane token s rozsahem `acp`, má tedy prakticky vzdálený shell pod tímto uživatelem. Spouštěj `note62d` pod vyhrazeným uživatelem bez dalších práv a tokeny `acp` dávej jen tomu, komu takový přístup svěříš. Chceš-li agenta od zbytku serveru oddělit, je to věc nasazení; server ji nijak neověřuje ani nevyžaduje a aplikace se na ni nespoléhá. Hranici dá jedině:

- **obalový program v `command`** (např. `bwrap`, `nsjail` nebo skript), který agenta spustí s omezeným souborovým systémem tak, aby viděl jen `{cwd}` (pracovní složku relace) a to, co sám potřebuje; `bwrap` v kontejneru potřebuje user namespaces, které kontejner ne vždy dovolí;
- nebo **samostatný proces či kontejner** s vlastním uživatelem, do kterého se vault, konfigurace a stav serveru nepřipojí, a se spojením na server přes obalový program, který ho spustí (např. `command` volá `ssh` nebo `docker exec` na ten oddělený prostředek a `{cwd}` zpřístupní sdílením složky relace); ta oddělená strana je věc nasazení, server ji nezkoumá.

Agent, který je v tom samém kontejneru jako `note62d` a nemá obal, **není oddělený**, ať je kontejner jakkoli omezený: vidí svazky `note62d`. **Obal musí zabít všechny potomky agenta** při jeho skončení (u `bwrap` např. `--unshare-pid --die-with-parent`): proces, který přežije zabití skupiny (`setsid`), může při úklidu kopie podstrčit odkaz a smazání by pak šlo mimo kopii; server maže kopii bez následování odkazů, ale nad souběhem s živým cizím procesem nemá moc. Image `note62d` agenta neobsahuje; vlastní image, který ho přidá, na tom nic nemění.

**Token.** Rozsah `acp` je **samostatný**: token s ním nečte MCP ani WebDAV a token `mcp` nebo `dav` neotevře agenta. Důvod: agent běží s právy serveru, kdežto MCP a WebDAV jsou čistě API nad vaultem, a kdo může spustit agenta, má víc moci než kdo čte poznámky. Token je přístup klienta k serveru, ne omezení agenta: token `read` znamená, že server nepromítne do vaultu nic z toho, co agent v kopii udělal (kopie se zahodí), token `write` změny promítne. Klient žádnou úroveň neposílá a starší klient s úrovní `read` nebo `drafts` je v `configure` zadává marně (server ji ignoruje). Token `propose` s rozsahem `acp` je chyba konfigurace (zápisy agenta nejdou přes návrhy, viz níže). Odvolaný, smazaný nebo změněný token (jiné tajemství, oprávnění nebo režim zápisu) ukončí spojení do několika sekund kódem 4401 a **změny, které agent do té doby ještě neuplatnil, se nepromítnou** (server to rozhodne sám při zjištění odvolání, agenta ukončí a před závěrečným promítnutím platnost ověří znovu; nezáleží na tom, co klient potom dělá).

**Note62 tools.** While a session runs, its agent gets the tools of the server's MCP endpoint (notes, search, backlinks, tasks, habits) over the live vault, so it has structured search and tasks besides the files of its copy. They hide what the copy hides: excluded and protected folders, locked notes and the metadata. The server adds one entry to `mcpServers` of `session/new` (and `load`, `resume`, `fork`): the command `note62d mcp-bridge`, which every ACP agent can start, with the address of the vault's `/mcp` on this machine and a random token in its environment. The token is made for the session, opens nothing else and stops with the session. `[acp] tools = false` switches the tools off. A server that gives them says `"tools":true` in `hello`. If they cannot be prepared (the protected folders cannot be read), the session goes on without them and the log says why.

**Writing through the tools.** A client whose changes reach the vault (a `write` token without proposals) also gets the write tools of a `write` MCP token, except the upload links: the agent has its copy for files. A token that only reads or only proposes gets the read tools alone. The tools write like any other client: with the version history and the audit log, under the name of the client's token. What a tool changes is put into the working copy at once, so the end of a turn never writes an older file over it. A tool refuses to change what the agent has already changed in its copy and what is not in the vault yet (the agent's changes are saved when its turn ends); a change over many notes (renaming a tag, moving with links) is then refused as a whole. A revoked token stops the tools too.

**Šifrované spojení.** U vaultu se šifrovaným přenosem jde po spojení nejdřív nabídka serveru a odpověď klienta (verze a nová sůl z každé strany) a potom už jen zapečetěné binární zprávy, počínaje `hello` ([ADR 0014](adr/0014-agent-channel-encryption.md)). Rozhoduje jen vault na serveru: klient bez hlavičky `X-Note62-ACP-Encryption` dostane `hello` s `"protocol":2` (aplikace ohlásí jinou verzi a nezkouší to znovu) a spojení se zavře, totéž klient, který šifrování čeká u vaultu bez něj. Zamčený vault zavře spojení kódem 1013. Cokoli, co se neotevře, zavře spojení kódem 1008 bez důvodu; agent se spustí až po prvním zapečetěném `configure`. Aplikaci a server je nutné aktualizovat zároveň.

**Spojení.** `hello` pošle server hned po ověření tokenu: `{"event":"hello","protocol":1}` (with the tools `…,"tools":true}`). Starší verze serveru přidávala `permissions`, `excludedFolders` a `drafts`; dnešní server nic o omezení agenta neslibuje. Agenta spustí až po `configure` (první zpráva klienta; do `configure_timeout_seconds` jinak zavře kódem 1008). Spuštění, které selže, je 4500. Nad limit spojení je 4429, špatný nebo nedostatečný token 4401 resp. 4403 (spojení se přijme a hned zavře, protože odmítnutí upgradu knihovna vyřizuje přesměrováním). Zpráva nad 16 MiB v kterémkoli směru ukončí spojení (1009), zpráva, která není objekt JSON, jiná událost než `configure` nebo porušení rámcování je 1008. Server předává zprávy beze změn s těmito výjimkami: `cwd` v `session/new`, `session/load`, `session/resume` a `session/fork` je vždy pracovní složka relace, `mcpServers` je vždy jen vlastní server nástrojů (nebo prázdný seznam; klient nesmí na serveru spustit příkaz přes agenta) a `additionalDirectories` se odstraní. Zpráva klienta se zapíše znovu jako jeden řádek (stdio rámuje po řádcích). Řádek agenta, který není objekt JSON nebo platný text UTF-8, se zahodí; řádek nad 16 MiB ukončí spojení kódem 4500. Při zavření spojení i při zastavení serveru se agent ukončí: zavře se jeho vstup, celé skupině procesů jde SIGTERM a po `terminate_grace_seconds` SIGKILL a proces se vždy počká. Agent, který nečte vstup, spojení nezdrží (zápis se po zrušení přeruší). Agent nedědí žádný otevřený soubor serveru: na Linuxu se v něm zavřou všechny deskriptory od 3 výš, na macOS to dělá `POSIX_SPAWN_CLOEXEC_DEFAULT`.

**Zombie procesy.** Agenta samotného server vždy počká. Pomocné procesy agenta, které server zabije se skupinou, ale převezme jako sirotky proces s číslem 1, a v kontejneru je tím `note62d`, který cizí potomky neumí sklízet. Proto spouštěj kontejner s **`init: true`** (compose) resp. **`--init`** (`docker run`, `podman run`): runtime přidá malý init, který sirotky sklidí, a image tak nepotřebuje žádnou další závislost. Vybráno místo vlastního sklízení v serveru (`PR_SET_CHILD_SUBREAPER` a `waitpid(-1)`), protože to by si vzalo stavy ukončení agentů, na které čeká jejich vlastní `waitpid`, a spolehlivě ho jde ověřit až v kontejneru na Linuxu, ne v testech. Bez `init` se zombie hromadí až do `pids_limit`.

**Co vidí agent: pracovní kopie.** Agent běží v pracovní složce relace (`work_dir`, podadresář `note62d-acp-<id instance>-<uuid>`), do které server na začátku **zkopíruje** soubory vaultu, které smí vidět. Vyloučené věci se do kopie nedostanou, takže je agent v kopii nevidí (agent se shellem je ale přečte jinou cestou, viz upozornění výše). Nekopíruje se: složky z `exclude` serveru (bez ohledu na velikost písmen a zápis cesty; složky vyloučené v aplikaci server nezná), `.note62d`, `.note62` a koš, dočasné soubory serveru, chráněné složky, deníky zavřené agentům ([08](08-agent.md#soukromí); nejde-li jejich nastavení přečíst, relace se odmítne) a zamčené poznámky (`*.md.n62lock` i soubory, které se tváří jako zamčené), symbolické odkazy (nikdy se nenásledují) a vše nad limity (`max_snapshot_files`, `max_snapshot_bytes`, `max_file_bytes`: příliš velký vault odmítne relaci kódem 4500, soubor nad `max_file_bytes` se přeskočí). Kopie se pořizuje **jednou** a neobnovuje se: agent vidí vault, jaký byl při navázání. `TMPDIR` agenta je ve složce relace.

Složka relace nese zámek (`flock` na souboru `.lock`), který drží proces serveru, dokud kopie existuje. Při startu server smaže složky, jejichž zámek nikdo nedrží (pád, restart, OOM): číslo procesu v kontejneru je pokaždé stejné, proto se podle něj osiřelé kopie poznat nedají. Mazání nejdřív vrátí vlastníkovi práva na složky (agent po sobě nechává adresáře jen ke čtení) a když se něco smazat nepodaří, zapíše to do logu. Při zastavení serveru se čeká, až se dokončí zápis zpět všech relací (až `terminate_grace_seconds` + 120 s, tedy nejvýš 125 s s výchozími hodnotami); supervisor, který proces zabije dřív (výchozí 10 s u Dockeru), proto potřebuje delší lhůtu (`stop_grace_period` v compose, `--time` u `docker stop`).

**Zápis zpět.**

- Co se promítne, určuje jen token (viz Token): úroveň v `configure` server nečte. **Token `read` neuplatní do vaultu nikdy nic** (kopie se zahodí).
- **Token `write`:** po každém dokončeném tahu agenta (odpověď na `session/prompt`, ještě před tím, než ji klient dostane) a naposledy při ukončení relace server projde kopii a změny **použije přes vlastní zápisovou cestu** (`DAVStore`: fronta a zámek procesu, soubor zapsaný vedle a přejmenovaný, podmínka na verzi), po uložení původního textu do **historie verzí** a se záznamem v **auditním logu** (nástroj `acp_write`, token, cesta, výsledek, nikdy text poznámky). Použijí se jen poznámky Markdown (`*.md`), které smí agent vidět. Ostatní soubory (přílohy, `.git`, výstupy nástrojů) a odmítnuté cesty se prohlédnou jednou a do limitu změn se nepočítají. Zápis do složky vyloučené v konfiguraci serveru, do `.note62d`, `.note62`, koše, na cestu zamčené poznámky nebo na cestu s odkazem se odmítne (do auditu jako `refused`).
- **Limity.** Po tahu se použije nejvýš `max_changes_per_sync` poznámek, zbytek při dalším tahu. **Při ukončení relace se promítne všechno**, po dávkách této velikosti až do konce, ale nejvýš `max_changes_per_session` poznámek (výchozí 5000) za celou relaci: strom nástrojů, který agent po sobě nechal (`npm install`), nesmí zaplnit vault a rozšířit se na všechna zařízení. Každá poznámka nad limit se zapíše do auditu zvlášť (cesta, `refused`). Odmítnuté soubory a konflikty se prohlédnou jednou (znovu až po další změně souboru), takže neujídají limit a nezaplavují audit. Mazání má vlastní, nižší limit `max_deletes_per_sync` (výchozí 50) na jedno promítnutí: smazání se šíří na všechna zařízení, takže kopie omylem vyprázdněná agentem nesmí vyprázdnit vault. Smazání nad limit se při ukončení relace neuplatní (poznámky zůstanou ve vaultu) a každá cesta je v auditu jako `refused`. Co se ani při ukončení nepodaří zapsat, je v auditu jako `failed`; proces, který server zabije uprostřed zápisu zpět (supervisor s krátkou lhůtou), to zapsat nestihne.
- **Smazání je jen jisté smazání.** Poznámka se ve vaultu smaže, jen když v kopii všechny složky nad ní stále jsou složky a poslední kontrola souboru skončí `ENOENT`. Složku, kterou nejde přečíst (`chmod 000`, vyčerpané deskriptory), nebo kterou agent nahradil odkazem, server za smazání nepovažuje. Když se při procházení kopie nějaká složka přečíst nedá, **uplatní se zápisy ze složek, které byly vidět, a nepromítne se žádné smazání** (zápis neviditelného souboru není možný, smazání podle neúplného výpisu by bylo nebezpečné); audit uvede, které složky se neprošly.
- **Čtení kopie.** Soubory kopie se čtou po jednotlivých složkách bez následování odkazů (`openat` s `O_NOFOLLOW`), bez blokování (rouru podstrčenou za soubor server nečeká), jen když jde o běžný soubor s jediným jménem (pevný odkaz se odmítne) na zařízení kopie. Změna se pozná podle velikosti a času změny stavu (`ctime`, který agent nastavit neumí), údaje se berou z otevřeného deskriptoru před čtením.
- **Konflikt.** Změněná nebo smazaná poznámka se použije jen tehdy, když má vault pořád ten obsah, který agent dostal (porovnává se otisk SHA-256 a podmínka `ETag` při zápisu). Jinak se vault **nepřepíše**; při ukončení relace se verze agenta uloží vedle poznámky jako `<název> (conflict <agent> <datum>).md`, pro aplikaci v češtině (a starší, která jazyk v `configure` neposílá) `<název> (konflikt <agent> <datum>).md` (stejně jako to dělá synchronizační klient, [06](06-sync.md)) a do auditu jde `conflict`. Nová poznámka na cestě, kde mezitím vznikla jiná, je také konflikt. **Událost `conflict` v protokolu.** Klient, který v `configure` požádal o události (`"events":["conflict"]`, viz [08](08-agent.md#vzdálení-agenti-f7-2b-klient-server-note62d-a-nabídka-v-panelu-hotové), bod 3a), dostane na konci tahu, po promítnutí změn a **před** odpovědí, která tah ukončuje, pro každou poznámku s konfliktem textovou zprávu `{"event":"conflict","path":"<poznámka>","copy":"<konfliktní kopie>"}`. `copy` je název, pod kterým se verze agenta uloží vedle poznámky při ukončení relace (server si ho zapamatuje a použije ho, pokud je pak ještě volný, jinak zvolí jiný volný název); u smazání poznámky, která se mezitím změnila, `copy` chybí (nic se neukládá) a zpráva nese `"deleted":true`. Zpráva nese jen cestu a název, žádný obsah. Nejvýš 100 událostí na tah, zbytek je v auditu. Klient, který o události nepožádal (starší verze), je nedostane. Konflikt, který se zjistí až při ukončení relace (poslední dávka), se už neoznámí (klient už nemá komu): ví o něm audit, log a konfliktní kopie, která dorazí do místního vaultu synchronizací jako každá jiná nová poznámka. Panel ukáže událost hned po tahu v kartě „Nepoužito: poznámka se mezitím změnila“ (viz [08](08-agent.md#vzdálení-agenti-f7-2b-klient-server-note62d-a-nabídka-v-panelu-hotové), „Vzdálený agent v panelu“), bez čekání na synchronizaci.

**Další omezení.**

- Agent má **síť** (volá model) a vlastní proměnné prostředí: dostane jen malý seznam proměnných serveru (`PATH`, `HOME`, `LANG`, `TZ`, proxy, certifikáty), `env` a `pass_env`. `NOTE62D_*` server agentovi nepředá a konfigurace s nimi v `env` nebo `pass_env` se odmítne; to ale **neznamená, že je agent nepřečte**: agent se shellem je vidí v prostředí procesu serveru. Údaje agenta (klíč k modelu) dej do `pass_env`, ne do konfigurace nebo argumentů.
- Agent může vyčerpat **procesor, paměť a disk** serveru. Limity spojení a kopie to zmírňují, tvrdě je omezí až kontejner (`cpus`, `mem_limit`, `pids_limit`) a diskový limit adresáře `work_dir`.
- Mezi dvěma tahy agent vidí jen svou kopii; změny jiných klientů jeho kopii neobnovují. Z toho plynou konflikty výše.

**Logy.** Server zapisuje začátek a konec relace (vault, agent, token podle jména, zda se změny promítají) a počty změn. Výstup agenta na stderr se zapisuje po řádcích s předponou `agent <název>` (prvních 200 řádků relace, vyčištěný, každý řádek nejvýš 2000 bajtů; delší řádek se ořízne, agenta neukončí) – agent v něm nesmí vypisovat obsah poznámek ani tajemství; zprávy ACP, cesty a obsah poznámek server nezapisuje nikdy.

### Šifrovaný přenos

Volitelný režim vaultu ([ADR 0008](adr/0008-sifrovany-prenos-note62d.md)), pro případ, kdy mezi aplikací a serverem stojí prostředník, který TLS ukončuje a obsah vidí (TLS inspekce v síti, reverzní proxy cizího provozovatele). Server se klientům jeví jako **šifrované úložiště podle ADR 0007**: v kořeni vrací hlavičku `n62-vault.json`, názvy jako zašifrované tokeny a obsah zašifrovaný klíčem vaultu; při zápisu názvy a obsah dešifruje a **ukládá čitelně**. Aplikace se připojí stávající cestou „server je šifrovaný → zadej heslo“, v klientu se nic nemění. Index, MCP, iCal i agenti pracují nad čitelnými soubory.

Nastavení je **jednorázové u serveru, mimo síť** (heslo ani klíč nikdy nejdou přes HTTP):

```sh
note62d encryption init [--password-file <soubor>] [--vault <jméno>]   # heslo ze stdin (na terminálu dvakrát) nebo ze souboru
note62d encryption password [--password-file <soubor>] [--vault <jméno>]   # nové heslo a nový klíč pro obnovení, i za běhu serveru
note62d encryption status [--vault <jméno>]
note62d encryption disable [--vault <jméno>]
```

- `init` vytvoří hlavičku a klíč vaultu a **klíč pro obnovení (24 slov) vypíše jen na konzoli**. Heslo musí mít aspoň 12 znaků (hlavička je pro prostředníka veřejná, slabé heslo by se uhodlo offline). Jde i na serveru, kde už data jsou: na disku zůstávají čitelná, mění se jen to, co vidí klienti. Po `init` restartuj server (klíč se čte při startu); `init` také **označí vault** (`.note62/encryption-required`, jen ID vaultu): server tu značku bere jako povinné šifrování, takže po ztrátě stavové složky (nepřipojený svazek) naběhne zamčený, ne nešifrovaný, i když v konfiguraci nic nenastavíš. Původní hlavičku uloží stranou (`n62-vault.json.original`). `disable` značku smaže a je idempotentní: odstraní všechno, co z nastavení zbylo (i z částečného stavu po výpadku), a po něm `init` vždy projde; běží pod stejným zámkem jako výměna hlavičky, takže běžící výměna hlavičku po něm nevytvoří znovu. Příkazy `init`, `password` a `disable` pouštěj pod uživatelem serveru (jinému se odmítnou; když stavová složka ještě není, rozhoduje vlastník vaultu), `status` nic nevytváří. **Značka se šíří s kopií vaultu** (git s commitnutou `.note62/`, záloha, jiná synchronizace souborů): server nad takovou kopií bez stavové složky je zamčený a `note62d encryption disable` značku umí smazat.
- **Povinnost šifrování** drží značka ve vaultu; stejně ji říká `[encryption] required = true` a zadaný `key_file`. Bez ní by se režim poznal jen podle existence hlavičky a nepřipojený svazek se stavovou složkou by server tiše přepnul na nešifrovaný provoz. **Nové zařízení**, které se k serveru v tomto režimu připojuje, má **čekat výzvu k heslu**; nevyzve-li, server šifrovaný není a nic na něj neposílej (zařízení, které už šifrovaný účet mělo, takový server odmítne samo).
- Server si neukládá heslo, ale **klíč vaultu**: soubor `vault.key` ve složce `encryption/` stavové složky vaultu (mimo vault, práva `0600`), nebo cesta z `[encryption] key_file`. Soubor s klíčem a hlavička leží mimo vault, takže je nevidí MCP, agenti ani synchronizovaný strom (hlavičku klient dostane jako `n62-vault.json`). Konfigurace odmítne `key_file` uvnitř vaultu.
- Při startu server klíč ověří proti hlavičce. Bez platného klíče nebo hlavičky (soubor chybí, cizí klíč, poškozená hlavička, složka stavu není a šifrování je povinné) je synchronizační rozhraní **zamčené**: WebDAV, `changes` i `notify` odpovídají `503` s obecným textem (cesty jsou jen v logu), nikdy se nevrátí k nešifrovanému provozu. Chyba při čtení stavové složky jiná než „neexistuje“ zamyká vždy. MCP a iCal běží dál.
- **Změna hesla a nový klíč pro obnovení** z aplikace mění jen hlavičku (klíč vaultu zůstává). Server hlavičku přijme jen podmíněně (`If-Match` s verzí, ne `*`), se stejným `vaultID` a platným `keyCheck` a s KDF v mezích. Původní hlavičku z `init` drží stranou a nikdy ji nepřepíše, každou nahrazenou ukládá do historie (posledních 20) a už uloženou hlavičku znovu nepřijme (`409`), takže prostředník, který zná token, ji nezničí dvěma zápisy ani nevrátí starou. Porovnává se podle soli KDF a nonce obou zabalení (ne podle bajtů), každá část zvlášť (nová, nebo shodná se současnou), a otisky uložených hlaviček se přidávají do souboru bez omezení, takže staré hlavičce nepomůže jiné formátování, vytlačení z historie ani přepsání nonce zabalení pro obnovení; klíč pro obnovení nejde odebrat. Výměn hlavičky přes síť je nejvýš `[limits] writes_per_minute` za minutu (`429`). Smazat ji nejde. Kdo prostředníkovi nevěří ani v tom, nastaví `header_writes = false` (heslo se pak mění jen na serveru) a když hlavičku někdo vyměnil, vrátí se k ní příkazem `note62d encryption password`, který zabalí klíč z `key_file` novým heslem a vypíše nový klíč pro obnovení; funguje i za běhu a zápis z klienta hlavičku nikdy nevytvoří znovu (ani po `disable`).
- Sonda klienta (`.note62-probe-*`) se obslouží mimo vault, jen v přesném tvaru a s malým tělem. Souběžně se šifruje nebo dešifruje nejvýš 4 soubory a nejvýš 4 soubory se nahrávají (další na místo až 5 s čeká a pak dostane `503` s `Retry-After`; místo se vrací i při zavření spojení; paměť je v nejhorším zhruba 12 × `max_request_bytes`); klient `503` s `Retry-After` zopakuje nejvýš dvakrát. Složek sondy je najednou nejvýš 16. Název delší než 175 B nebo ne v NFC (Linux) se klientům nevypíše: server to zapíše do logu (jednou) a do `/metrics` (`note62d_encryption_unlistable_names`) a `status` je vypíše.
- Verze (`ETag`) a podmíněné zápisy jsou verze čitelného souboru na serveru a na náhodné soli nezávisejí; token téhož souboru je vždy stejný. `MOVE` se v tomto režimu nepoužívá (`405`), `.git`, `.trash` a soubor `n62-vault.json` v kořeni vaultu se klientům nevypisují.

**Co režim chrání:** obsah a názvy synchronizovaných souborů před prostředníkem na cestě (nemůže je přečíst ani podvrhnout).
**Co nechrání:**

- data na serveru (ukradený disk, záloha, kompromitovaný server: server drží klíč i čitelná data),
- **MCP a iCal** šifrované nejsou (jejich klienti dešifrovat neumí), jdou jen přes TLS; z nedůvěryhodné sítě je nepoužívej. **Spojení vzdáleného agenta** server takového vaultu šifruje klíčem vaultu a nešifrované nepřijme ([ADR 0014](adr/0014-agent-channel-encryption.md)). Server a aplikaci je kvůli tomu nutné **aktualizovat zároveň**: aplikace, která šifrované spojení agenta ještě neumí, se k agentovi nepřipojí,
- přístupový token k serveru: prostředník ho vidí. Obsah číst ani podvrhnout nemůže, ale může soubory mazat nebo vracet jejich starší verze; zmírňuje to koš a historie verzí na serveru,
- zařízení v nedůvěryhodné síti má čitelnou kopii vaultu a klíč.

Klient, který se synchronizoval bez šifrování, po zapnutí režimu server nejdřív odmítne jako šifrovaný (nic nestáhne ani nenahraje) a v nastavení synchronizace hlásí „Server teď vyžaduje šifrování“ s polem pro heslo. Po zadání hesla se účet převede na šifrovaný bez odebrání přihlašovacích údajů a bez nového stahování: přenese se jen to, co se mezitím změnilo (postup níže, [ADR 0008](adr/0008-sifrovany-prenos-note62d.md), bod 7).

#### Zapnutí na existujícím serveru v kontejneru

Předpoklad: server už běží podle „Docker a compose“, má zapnutý WebDAV a vault s daty, `/data/state` je trvalý svazek (leží v něm klíč vaultu) a před serverem stojí reverzní proxy s TLS. Data na disku zůstávají čitelná, mění se jen to, co vidí klienti.

1. **Záloha.** Zazálohuj vault a stavovou složku (viz „Zálohy“) dřív, než cokoli změníš.
2. **Heslo do souboru tajemství.** Heslo má mít aspoň 12 znaků a dobře se uhodnout nesmí, hlavička vaultu je pro prostředníka veřejná. Soubor ať je mimo vault a čitelný jen pro uživatele kontejneru (uid 1000):

   ```sh
   umask 077; mkdir -p secrets
   read -rs -p 'Heslo vaultu: ' vault_pw; printf '%s' "$vault_pw" > secrets/vault-password; unset vault_pw
   sudo chown 1000:1000 secrets/vault-password   # v rootless Podmanu místo toho :U za cestou svazku
   ```

   Do `compose.yaml` přidej do `volumes` jen pro čtení `./secrets/vault-password:/run/secrets/vault-password:ro` a kontejner znovu vytvoř (`docker compose up -d`). Heslo nepiš do příkazové řádky ani do proměnných prostředí (vidí je `docker inspect` a historie shellu).
3. **`init`.** Příkaz běží v kontejneru pod uživatelem serveru (jiný uživatel, typicky root, dostane chybu):

   ```sh
   docker compose exec note62d note62d encryption init --password-file /run/secrets/vault-password
   ```

   Vypíše **klíč pro obnovení (24 slov) jen na konzoli**. Ulož ho hned do správce hesel a mimo server; podruhé se nezobrazí a bez hesla a bez něj se data zařízení, která klíč nemají, neotevřou. Výstup nepřesměrovávej do souboru ani do logu.
4. **Smaž soubor s heslem** (`rm secrets/vault-password`, svazek z `compose.yaml` odeber). Server heslo nepotřebuje, drží klíč vaultu (`/data/state/encryption/vault.key`, práva `0600`); heslo si ponech jinde, budeš ho zadávat na zařízeních.
5. **Povinné šifrování.** Přidej do `note62d.toml` `[encryption]` s `required = true` (nebo `NOTE62D_ENCRYPTION_REQUIRED=true`). `init` zapsal do vaultu i značku `.note62/encryption-required`, takže i bez toho server po ztrátě stavové složky naběhne zamčený, ne nešifrovaný; nastavení je druhá pojistka.
6. **Restart.** `docker compose restart note62d`. Klíč se čte při startu, dřív se režim neprojeví. Zkontroluj `docker compose exec note62d note62d encryption status` (hlavička, klíč, počet nevypsaných názvů) a že klient bez šifrování server odmítá: stará zařízení teď hlásí „Server teď vyžaduje šifrování“.
7. **Každé zařízení, které se synchronizovalo bez šifrování.** V aplikaci otevři Nastavení › Synchronizace › Šifrování, zadej heslo vaultu a zvol „Odemknout“. Přihlašovací údaje ani adresa se nemění. Změny, které na zařízení vznikly od zapnutí režimu, se nahrají, změny z jiných zařízení stáhnou; nic se nesmaže ani nezdvojí. Zařízení, které nepřevedeš, jen nesynchronizuje: nic na server čitelně neposílá. **Nové zařízení** se připojí obvyklým postupem (adresa a přihlašovací údaje) a aplikace si o heslo řekne sama; nevyzve-li, server šifrovaný není a nic na něj neposílej.
8. **Zkontroluj, co režim nekryje.** MCP a iCal jdou dál jen přes TLS (viz výše). Přístupový token vidí i prostředník, po podezření ho odvolej (`note62d tokens revoke`).

#### Vypnutí

`docker compose exec note62d note62d encryption disable`, pak odeber `required = true` z konfigurace a server restartuj (vypnutí se projeví hned, ale soubory vaultu se až do restartu obsluhují klíčem v paměti). Příkaz smaže hlavičku, klíč a značku a nesmaže žádná data.

Zařízení s šifrovaným účtem pak hlásí „Server už nemá šifrovaný vault. Nic se nenahrává“ a **nic čitelně nenahraje**, ani nenabídne založit nový vault (server není prázdný). Postup na zařízení je výslovný krok uživatele: odebrat přihlašovací údaje (Nastavení › Synchronizace) a nastavit synchronizaci znovu bez šifrování. Poznámky na zařízení zůstanou a při prvním běhu se porovnají se serverem; shodné soubory se nezdvojí, rozdílné skončí jako konflikt, ve kterém zůstanou obě verze. Než to uděláš, ujisti se, že server a vlastní prostředník jsou důvěryhodné: od té chvíle jde obsah po síti čitelně (jen pod TLS).

### Za reverzní proxy

Server nepředpokládá konkrétní proxy. Poslouchá na `host:port` z konfigurace, TLS řeší proxy. Adresy v odpovědích `PROPFIND` (`href`) jsou absolutní cesty včetně předpony, kterou klient použil: z `X-Forwarded-Prefix` (proxy předponu odebrala; jen s `trust_forwarded_headers = true`), nebo z `public_path` (proxy ji nechala v cestě). Klient, který předponou nešel, dostane adresy bez ní. Předpona smí mít jen segmenty z písmen, číslic a `-_.~`; jiná se ignoruje. Vault ze složky uvnitř jiného vaultu a dva vaulty se společnou složkou indexu server odmítne při startu; bez `index_dir` je složka indexu u víc vaultů odvozená i od jména (kopie vaultu má stejné `vault.id`). Hlavička `Destination` u `MOVE` se čte jen jako cesta (host a schéma se ignorují, proxy je smí změnit), musí ležet ve stejném vaultu. Proxy má pro `PROPFIND`, `MKCOL`, `MOVE` a `OPTIONS` pustit všechny metody dál a nesmí přepisovat `If-Match`/`If-None-Match`, `Depth`, `Destination` a `Overwrite`. Chce-li přístupová brána před serverem vlastní hlavičky, `WebDAVAdapter` v `SyncKit` je umí posílat s každým požadavkem (`extraHeaders`; hodnoty patří do Klíčenky, ne do `.note62/`); nastavení v aplikaci je v nastavení synchronizace (sekce „Vlastní hlavičky“, viz [06](06-sync.md)). Proxy musí pustit dál i WebSocket upgrade (`Upgrade`, `Connection`) na `…/.note62d/notify` a nesmí zkrátit jeho dlouho otevřené spojení dřív než za několik minut (klient posílá ping každých 30 s).

### Spuštění jako služba (Linux)

`Tools/note62d/note62d@.service` je obecná systemd jednotka jako **šablona instance**: `note62d@<název>` čte `/etc/note62d/<název>.toml` a drží stav v `/var/lib/note62d/<název>`. Na jednom stroji tak běží víc instancí vedle sebe, každá s vlastním vaultem, portem, indexem a tokeny; stačí zkopírovat konfiguraci. Dokud nejde víc vaultů obsloužit jednou instancí s vlastními tokeny pro každý, je to doporučený způsob provozu více vaultů (jinak viz „Více vaultů“). Instance nesmějí sdílet vault, složku indexu ani port.

Postup: binár do `/usr/local/bin/note62d` (z image: `docker create --name n62 ghcr.io/note62/note62d:<verze> && docker cp n62:/usr/local/bin/note62d . && docker rm n62`; spustitelný na stejné architektuře v distribuci s glibc 2.39 nebo novější a s balíčky `libcurl4` a `libxml2`, třeba Ubuntu 24.04), uživatel `note62d` (`useradd --system --home-dir /var/lib/note62d --shell /usr/sbin/nologin note62d`), konfigurace `/etc/note62d/main.toml` s právy `600` a vlastníkem `note62d` (tokeny), vault a indexy v lokálních složkách tohoto uživatele, `systemctl enable --now note62d@main`. Zapisovat smí instance jen do své složky `/var/lib/note62d/<název>` (`StateDirectory`); vault mimo ni se přidá do `ReadWritePaths=` v doplňku jednotky (`systemctl edit note62d@main`, `ReadWritePaths=/srv/notes/main`). Vault pod `/home` jednotka nevidí (`ProtectHome=true`): dej ho jinam (`/srv`, `/var/lib`), nebo v doplňku vědomě změň `ProtectHome` (slabší izolace) a zajisti uživateli `note62d` přístup. Druhá instance: `/etc/note62d/work.toml` s jiným `port`, `path`, `index_dir` a `state_dir` a `systemctl enable --now note62d@work`. TLS a přístup z internetu řeší reverzní proxy před serverem.

## Nasazení

Dvě cesty: **kontejner** (Docker nebo Podman, výchozí a nejjednodušší) a systemd na stroji bez kontejneru (výše). Image běží na `linux/amd64` i `linux/arm64`, tedy i na jednodeskových počítačích s 64bitovým systémem; na 32bitovém systému neběží. Společné zásady jsou na konci této části.

### Docker a compose

Image `ghcr.io/note62/note62d:<verze>` je pro `linux/amd64` i `linux/arm64`, malý (Ubuntu 24.04 s jednou binárkou se staticky slinkovanými knihovnami Swiftu a vlastní SQLite), běží jako neprivilegovaný uživatel `ubuntu` (uid 1000) a nenese žádná tajemství. Dokud není publikovaný (viz „Publikace image“), jde sestavit z klonu repa: `docker build -f Tools/note62d/Dockerfile -t note62d .`.

Co kontejner čte a zapisuje:

| Cesta v kontejneru | Obsah | Poznámka |
| --- | --- | --- |
| `/data/vault` | vault (musí mít `.note62/vault.json`, jinak `NOTE62D_ALLOW_INIT=true`) | data uživatele; zálohuje se |
| `/data/index` | index `index.sqlite` | jen mezipaměť, při ztrátě se přestaví |
| `/data/state` | historie verzí zápisů agentů a `audit.log` | zálohuje se |
| `/etc/note62d/note62d.toml` | tokeny (a ostatní nastavení) | připojuje se jen ke čtení, není v image |

Složky na hostiteli musí být zapisovatelné pro uid 1000 (`chown -R 1000:1000 vault state index`; v rootless Podmanu `:U` za cestou svazku, u souboru s tokeny `:ro,U`, takže ho vlastní uživatel kontejneru; práva `600`). Cesty, adresa a port nastavují proměnné prostředí z image (`NOTE62D_VAULT`, `NOTE62D_INDEX_DIR`, `NOTE62D_STATE_DIR`, `NOTE62D_HOST=0.0.0.0`, `NOTE62D_PORT=8062`) a mají přednost před souborem; do `note62d.toml` patří tokeny, kanály, `exclude`, `dav` a časové pásmo. Víc vaultů znamená nejlépe víc kontejnerů (každý svůj vault, port, index a tokeny). Chceš-li víc vaultů v jednom kontejneru: image vždy nastavuje `NOTE62D_VAULT`, a ten by k vaultům z `[[vaults]]` přidal vault `default`; proto nastav `NOTE62D_VAULT: ""` (prázdná hodnota se bere jako nenastavená), připoj každý vault jako vlastní svazek (např. `/data/main`, `/data/work`) a v `note62d.toml` je vypiš v `[[vaults]]` s vlastním `index_dir` a `state_dir` (svazky pod `/data/index/<název>` a `/data/state/<název>` jsou zapisovatelné pro uid 1000, zbylé složky musí být také). `NOTE62D_INDEX_DIR` a `NOTE62D_STATE_DIR` z image platí jen pro jediný vault.

`compose.yaml` (stejný soubor funguje s `docker compose` i `podman compose`):

```yaml
services:
  note62d:
    image: ghcr.io/note62/note62d:0.1.0   # pevná verze, ne "latest"
    container_name: note62d
    restart: unless-stopped
    init: true                            # sklízí osiřelé procesy (vzdálený agent, viz „Vzdálení ACP agenti“)
    stop_grace_period: 3m                 # čas na dokončení zápisu zpět při zastavení
    ports:
      - "127.0.0.1:8062:8062"             # jen lokálně; ven jde reverzní proxy s TLS
    environment:
      NOTE62D_CONFIG: /etc/note62d/note62d.toml
      NOTE62D_TIMEZONE: Europe/Prague
    volumes:
      - ./vault:/data/vault
      - ./index:/data/index
      - ./state:/data/state
      - ./note62d.toml:/etc/note62d/note62d.toml:ro
```

`note62d.toml` vznikne z `Tools/note62d/note62d.example.toml` (`chmod 600`, `chown 1000`), tokeny z `openssl rand -hex 24`. `docker compose up -d` spustí server, `docker compose logs note62d` ukáže použitou verzi SQLite a `docker inspect --format '{{.State.Health.Status}}' <kontejner>` stav `HEALTHCHECK`. Ten volá `GET /healthz` a první indexace velkého vaultu (podle disku a procesoru minuty) se do 5 minut po startu nepočítá jako selhání; je-li port nastavený jen v souboru, nastav ho i v `NOTE62D_PORT`, jinak se kontroluje špatný port. Bez compose:

```sh
docker run -d --name note62d --restart unless-stopped -p 127.0.0.1:8062:8062 \
  -v "$PWD/vault:/data/vault" -v "$PWD/index:/data/index" -v "$PWD/state:/data/state" \
  -v "$PWD/note62d.toml:/etc/note62d/note62d.toml:ro" \
  -e NOTE62D_CONFIG=/etc/note62d/note62d.toml ghcr.io/note62/note62d:0.1.0
```

Podman: příkazy jsou stejné (`podman run`, `podman compose`). `HEALTHCHECK` obrazu Podman použije jen v obrazu ve formátu Docker (stažený z registru jím je; lokální build: `podman build --format docker`).

### Zásady provozu kontejneru

- Index (`/data/index`) a stav patří na rychlý disk (SSD nebo kvalitní karta s rezervou): indexace i zápisy agentů zapisují často. Vault může ležet na stejném disku. Index lze kdykoli smazat.
- U velkého vaultu zkontroluj `fs.inotify.max_user_watches` (každá složka vaultu je jedno sledování; server při startu složky spočítá a vaulty, které by dohromady zabraly víc než polovinu limitu, čte pravidelným procházením, viz „Limit sledování souborů“): `sysctl fs.inotify.max_user_watches`, zvýšení trvale v `/etc/sysctl.d/`.
- Paměť kontejneru lze omezit (`mem_limit` v compose) až podle měření níže, ne naslepo.

### Měření paměti a doby indexace

Měří se v kontejneru v CI, ne na vývojářském stroji. Ruční workflow `.github/workflows/note62d-measure.yml` (Actions → „note62d measure“ → Run workflow; vstup `sizes`, výchozí `5000,20000`, a `settle`, sekundy klidu před čtením ustálené paměti, výchozí 60) sestaví image jako CI (nic nepublikuje), pro každou velikost vygeneruje vault z `Tools/gen-vault --seed 1` (stejný generátor jako v [21](21-overeni-pred-zkusebnim-provozem.md), obsah je pokaždé stejný) a spustí `scripts/note62d-measure.sh`, a to na `ubuntu-latest` (amd64) i `ubuntu-24.04-arm` (arm64). Výsledek je tabulka v souhrnu běhu a artefakt `note62d-measure-<arch>` (tabulka, log serveru, `memory.current` po sekundě, výstup generátoru).

Skript spustí image nad vaultem s prázdným indexem a čeká, až `GET /healthz` odpoví 200 (server odpovídá 503, dokud se vault indexuje; žádný jiný signál není a nebyl potřeba). Doba od `docker run` do této odpovědi je *studený start*. Pak nechá server `settle` sekund v klidu. *Špička* je `memory.peak` cgroup kontejneru (od startu do konce klidu) a `VmHWM` procesu, *ustálená* hodnota je `memory.current` a `anon` z `memory.stat` cgroup, `VmRSS` procesu a `docker stats --no-stream`. Hodnoty cgroup zahrnují i stránkovou cache souborů, které se četly (vault, index), proto je u `anon` a `VmRSS` vidět, kolik zabírá samotný server. Nakonec `docker restart` nad zachovaným indexem dá *teplý start*.

Totéž lokálně nad vlastním vaultem (Docker nebo Podman jako `docker`, cgroup v2): `scripts/note62d-measure.sh <image> <složka vaultu> <složka výsledků> <označení>`. Do popisu měření patří architektura, počet CPU a RAM stroje, verze image (`docker image inspect --format '{{.Id}}' …`) a výstup `docker run --rm <image> --check-sqlite`; workflow je zapisuje do souhrnu.

**Naměřené hodnoty** (12. 12. 2026, commit `8228138`, runnery GitHub Actions se 4 CPU a 15,6 GiB RAM, vault z `gen-vault --seed 1`, 60 s klidu):

| Architektura | Poznámek | Vault MiB | Index MiB | Studený start s | Teplý start s | Špička cgroup MiB | Špička procesu MiB (`VmHWM`) | Ustáleno cgroup MiB | Ustáleno `anon` MiB | Ustáleno procesu MiB (`VmRSS`) |
|---|---|---|---|---|---|---|---|---|---|---|
| amd64 | 5 000 | 21 | 32 | 6,7 | 1,4 | 55 | 58 | 48 | 13 | 54 |
| amd64 | 20 000 | 82 | 108 | 32,3 | 4,6 | 154 | 82 | 134 | 21 | 62 |
| arm64 | 5 000 | 21 | 32 | 6,0 | 1,3 | 52 | 55 | 48 | 13 | 51 |
| arm64 | 20 000 | 82 | 108 | 28,2 | 4,7 | 154 | 78 | 131 | 18 | 56 |

Co z toho plyne: samotný server drží po indexaci 13–21 MiB vlastní paměti (`anon`) a ve špičce do zhruba 80 MiB; zbytek hodnot cgroup je stránková cache vaultu a indexu, kterou jádro při nedostatku paměti uvolní. První indexace trvá zhruba 1,5 s na tisíc poznámek, další start nad hotovým indexem jednotky sekund. Limit paměti kontejneru (`mem_limit`) volte s rezervou nad špičkou cgroup pro svou velikost vaultu (pro 20 000 poznámek tedy nad 154 MiB); těsnější limit jen zpomalí čtení, protože ubude místa na cache. Jde o jeden běh na sdílených runnerech, časy se na jiném stroji a disku budou lišit; vlastní vault změříte skriptem výše.

### Reverzní proxy s TLS

`note62d` mluví jen HTTP a TLS nedělá. Do internetu nikdy nevystavuj port serveru přímo: před ním stojí reverzní proxy, která drží certifikát a posílá provoz na `127.0.0.1:8062`. Stačí jakákoli proxy, která pustí dál metody WebDAV (`PROPFIND`, `MKCOL`, `MOVE`, …) a hlavičky popsané v „Za reverzní proxy“. Příklad s Caddy (certifikát od veřejné autority si obstará sám), `Caddyfile`:

```
notes.example.com {
    reverse_proxy 127.0.0.1:8062
}
```

Má-li být `note62d` pod cestou (`https://example.com/notes/`), použij `public_path` nebo `X-Forwarded-Prefix` podle „Za reverzní proxy“. Při velkých souborech v WebDAV nastav limit těla požadavku proxy aspoň na `[dav] max_request_bytes`. Jiné servery (nginx, Traefik, HAProxy) fungují stejně: TLS vstup, proxy na `127.0.0.1:8062`, žádné přepisování hlaviček `If-Match`, `Depth`, `Destination`, `Overwrite`.

### Provoz a monitoring

Vše níže je ve výchozím stavu bez změny chování, kromě omezení počtu požadavků, které je zapnuté s hodnotami, které běžnou synchronizaci nezastaví.

**Metriky (`GET /metrics`).** Formát Prometheus (text). Ve výchozím stavu **vypnuté** (`404`). Zapnutí: `[monitoring] metrics = true` a `token` (vlastní tajemství nebo otisk; `openssl rand -hex 24`). Přihlášení je `Authorization: Bearer <token>`; tento token **neotevře nic jiného** (MCP, WebDAV ani iCal) a tokeny těchto služeb neotevřou `/metrics`; nesmí se shodovat s jiným tokenem. `/metrics` je jen na kořeni (ne pod `/v/<vault>/`), `POST` a další metody dostanou `405`. Metriky obsahují jen počty a časy a štítky s malou kardinalitou: `endpoint` (`mcp`, `dav`, `ical`, `healthz`, `metrics`, `other`; cesta se do štítku nikdy nedostane), `code` (stavový kód; i odmítnutí příliš velkého těla `413`), `vault` (název z konfigurace), `reason`, `mode`, `table`. Nikdy v nich není název nebo obsah poznámky, cesta, tajemství, jméno tokenu ani adresa klienta.

| Metrika | Typ | Štítky | Význam |
| --- | --- | --- | --- |
| `note62d_info` | gauge | `version` | verze serveru |
| `note62d_uptime_seconds` | gauge | – | doba od startu |
| `note62d_http_requests_total` | counter | `endpoint`, `code` | požadavky podle koncového bodu a stavu |
| `note62d_auth_failures_total` | counter | `endpoint` | požadavky se špatným tajemstvím |
| `note62d_rate_limited_total` | counter | `reason` | odmítnutí `429` (`token`: vyčerpaný limit, `lockout`: klient po příliš mnoha špatných tajemstvích) |
| `note62d_lockouts_total` | counter | – | kolikrát byl klient zablokován |
| `note62d_rate_limit_entries` | gauge | `table` | velikost tabulek omezovače (`buckets`, `clients`) |
| `note62d_vault_ready`, `note62d_vault_failed` | gauge | `vault` | stav vaultu (zaindexovaný / indexace selhala) |
| `note62d_notes`, `note62d_tasks` | gauge | `vault` | počet poznámek a úkolů v indexu |
| `note62d_index_runs_total`, `note62d_index_errors_total` | counter | `vault` | proběhlé a neúspěšné indexace |
| `note62d_index_last_duration_seconds` | gauge | `vault` | doba poslední indexace |
| `note62d_index_last_success_timestamp_seconds` | gauge | `vault` | kdy poslední indexace skončila |
| `note62d_watcher` | gauge | `vault`, `mode` | jak se hledají změny (`events`, `polling`) |

**`/healthz`.** Odpoví každému a každému stejně: `status` a verzi (kontejner ho potřebuje pro `HEALTHCHECK`). Poslaný token se nevyhodnocuje (odpověď neprozradí, zda je platný); stav jednotlivých vaultů (`vaults`) vidí jen ten, kdo pošle token monitoringu, a to všech vaultů (dříve ho viděl každý platný token, jen pro své vaulty). `[monitoring] healthz_public = false` ho zamkne tokenem monitoringu (pak `HEALTHCHECK` v obrazu musí token posílat, nebo ho vypni).

**Omezení počtu požadavků (`[rate_limit]`).**

- *Na token:* každý token má košík (na jednu minutu požadavků, doplňuje se plynule) zvlášť pro MCP (`requests_per_minute`, výchozí 600) a zvlášť pro WebDAV (`dav_requests_per_minute`, 6000, synchronizace velkého vaultu dělá mnoho malých požadavků). Každý kanál iCal má vlastní (`feed_requests_per_minute`, 60) a `/metrics` také. Nad limit je odpověď `429` s `Retry-After`; ostatní tokeny to neovlivní a klient synchronizace `429` zkouší znovu.
- *Na neúspěšná přihlášení:* klient (adresa), který pošle `failed_logins` (20) špatných tajemstvích za `failed_login_window_seconds` (600 s), dostane na `lockout_seconds` (300 s) na požadavky s **neplatným** tajemstvím `429` (a ty se už nepočítají; platí i pro tokeny jiného vaultu nebo rozsahu). Požadavek s **platným** tajemstvím projde i z uzamčené adresy: kdo sdílí adresu s útočníkem (typicky za proxy), tak není vyřazen, a hádání nic nedá, protože neplatné tajemství dostane `429`. Požadavek **bez tajemství** (bez `Authorization`, u kanálu iCal s názvem kanálu s heslem místo tajemství v adrese) uzamčením nedotčen: dostane obvyklé `401` s `WWW-Authenticate`, takže klient, který se musí na heslo teprve zeptat (kalendář s Basic, klient WebDAV), se zeptat může; takový požadavek se nevyhodnocuje a nepočítá. Totéž platí pro navázání WebSocketu `notify`: počítá se, zamyká a bere z košíku tokenu stejně jako HTTP. Počítá se jen požadavek, který tajemství poslal a nebylo správné (včetně neznámého tajemství v adrese kanálu iCal): první požadavek klienta WebDAV bez přihlášení, na který server odpoví `401`, se nepočítá. Veřejný `/healthz` se zamykáním neblokuje. `failed_logins = 0` vypne zamykání, `requests_per_minute = 0` a ostatní limity vypnou své omezení.
- *Adresa klienta:* adresa spojení. `X-Forwarded-For` se **nevěří**, dokud spojení nepřichází z adresy v `trusted_proxies` (adresy nebo sítě, např. `["127.0.0.1", "172.16.0.0/12", "::ffff:10.0.0.0/104"]`); pak se hlavička čte zprava (položky `ip`, `ip:port`, `[v6]`, `[v6]:port`) a klientem je první adresa, která není důvěryhodná proxy. Co klient napsal vlevo, se ignoruje, takže cizího klienta hlavičkou zamknout nejde. Hlavička od odesílatele, který v `trusted_proxies` není, se **ignoruje** a klientem je adresa spojení (hlavičkou tak zamykání obejít nejde); server to jednou zapíše do logu. Položka vpravo, která není adresa (`unknown`), nechá klientem proxy. Za nenastavenou proxy tak všichni sdílejí jeden klíč, což ale legitimním klientům nevadí, protože platné tajemství projde i zamčenou adresou (`429` dostanou jen neplatné pokusy). Za proxy přesto **nastav `trusted_proxies` na její adresu**, aby se klienti počítali každý zvlášť. Adresy IPv6 se počítají po sítích /64. Proxy musí `X-Forwarded-For` doplňovat (nebo přepsat), ne přeposílat vlastní od klienta bez doplnění.
- *Paměť:* obě tabulky mají nejvýše 10 000 záznamů. Plná tabulka se čistí od prošlých záznamů nejvýš jednou za 5 s; mezitím se nový klient nesleduje zvlášť (záplava nových adres tak nezatěžuje server průchody tabulkou) a jeho špatná tajemství se počítají společně v jednom záznamu `overflow`, který se do 10 000 nepočítá. Útočník, který tabulku zaplní (třeba sítí IPv6 /48), tak nemá neomezené pokusy: všichni nesledovaní klienti dohromady mají stejný limit a po jeho překročení jsou uzamčeni společně (platné tajemství projde i tehdy). Čas se měří monotónními hodinami, změna času systému zamčení neovlivní. Počet záznamů ukazuje `note62d_rate_limit_entries`.
- *Log:* zablokování se zapíše bez adresy klienta a bez tajemství, která klient poslal; počty jsou v metrikách.
- Nevyřešeno: útočník s mnoha adresami (síť zombie) jednotlivým omezením neunikne, ale ani ho nezastaví; tajemství mají aspoň 20 znaků a při zachování doporučení (`openssl rand -hex 24`) je jejich hádání nereálné. Proti záplavě patří omezení i na proxy.

**Slow and unused connections, stopping.** A new connection that has not sent the head of its first request within 30 seconds is closed, and at once when the server stops. Long uploads and open WebSockets are not cut, only the head is waited for. A stop that has not ended after 30 seconds is cut short: what still runs is cancelled.

**Tokeny jako otisky a `note62d tokens`.**

- Kdekoli v konfiguraci (`token = "…"` u tokenu, kanálu nebo monitoringu) lze místo tajemství napsat jeho otisk `sha256:<64 malých hex číslic>` (`printf %s "$TAJEMSTVI" | sha256sum`; pro náhodná tajemství stačí SHA-256, sůl ani pomalá funkce nejsou potřeba). Server porovná otisk poslaného tajemství s uloženým v konstantním čase; uniklá konfigurace pak nedá použitelné tokeny. Délka se u otisku nekontroluje (tajemství, ze kterého je, ano při vzniku).
- `[server] token_store = "/data/state/tokens.json"` (nebo `NOTE62D_TOKEN_STORE`) pojmenuje soubor, který spravuje příkaz `note62d` a ve kterém jsou jen otisky (práva `0600`). Soubor ani `first-token.txt` vedle něj nesmí ležet uvnitř žádného obsluhovaného vaultu (kontroluje se skutečné umístění po vyřešení symbolických odkazů, i když soubor ještě neexistuje), jinak by klient s právem zápisu do vaultu mohl přepsat tokeny celé instance; konfigurace se odmítne dřív, než se cokoli vytvoří:
  - `note62d tokens list` vypíše tokeny z konfigurace i ze souboru (název, zdroj, oprávnění, vaulty, rozsahy, stav) **bez tajemství a bez otisků**,
  - `note62d feeds token` vypíše nový náhodný token pro adresu kanálu iCal (nic nezapisuje; vlož ho do `token` kanálu a restartuj),
  - `note62d tokens add <název> [--permission read|write|propose] [--vault <vault>]... [--scope mcp|dav]...` vytvoří token (výchozí `read`, `mcp`; vaulty se u jednoho vaultu doplní) a **jednou** vypíše tajemství (nikam se neukládá; s otiskem se porovnává), platí stejná pravidla jako v konfiguraci (název se nesmí opakovat, `propose` nemá rozsah `dav`),
  - `add` a `revoke` běží pod zámkem (`tokens.json.lock` vedle souboru), souběžné změny se neztratí; soubor vzniká s právy `0600` od začátku, zapisuje se do dočasného souboru, `fsync` a `rename`,
  - `note62d tokens revoke <název>` token odvolá; ve spuštěném serveru platí do sekundy (soubor se čte znovu, když se změní), restart není potřeba. Odvolaný token zůstane v souboru označený (název zůstane obsazený) a nic neotevře. Tokeny z `note62d.toml` se mění tam.
  - Soubor, který nejde přečíst, zastaví start; poškodí-li se za běhu, jeho tokeny nic neotevírají (token z konfigurace dál ano) a server to zapíše do logu.
- **První spuštění:** je-li `token_store` nastavený, soubor ještě není a v konfiguraci není žádný token ani kanál, server vytvoří token `first` (čtení, MCP, všechny vaulty) a jeho tajemství zapíše do `first-token.txt` (práva `0600` od vzniku) vedle souboru s tokeny; nejdřív tajemství, až potom soubor s tokeny (selže-li zápis, `first-token.txt` se smaže a start skončí chybou), existující `first-token.txt` se nikdy nepřepíše (start skončí chybou). Příkaz `note62d tokens` spouštěj jako uživatel, pod kterým běží server (soubor s tokeny i `first-token.txt` mají práva `0600`, jiný uživatel je nepřečte ani nezmění a vzniklý soubor by server nepřečetl); v kontejneru proto `exec` s uživatelem kontejneru. Nepodaří-li se soubor vytvořit pevným odkazem (některé síťové svazky), vytvoří se přímo, stále s právy `0600` a `O_EXCL`; zbylé dočasné soubory (`.<název souboru>.<UUID>.tmp` souboru s tokeny a `first-token.txt`, starší než minuta) po pádu server při startu smaže; jiné soubory, i `.*.tmp`, ve sdílené složce nechá. Tajemství není v logu ani na výstupu; v logu je jen cesta k souboru, a dokud soubor existuje, server při každém startu upozorní, že ho máš přečíst a smazat. Přečti ho, ulož na bezpečné místo a soubor smaž; další tokeny přidáš `note62d tokens add`. V kontejneru: `docker compose exec note62d note62d tokens add <název>`.

**Limit sledování souborů (Linux).** Každá složka vaultu zabere jedno sledování `inotify` z `fs.inotify.max_user_watches` (limit sdílí všechno, co uživatel spouští). Server při startu složky všech vaultů spočítá (nejvýše do poloviny limitu, symbolické odkazy nesleduje) a **zabírají-li vaulty dohromady víc než polovinu limitu**, nepoužije události, ale čte vaulty pravidelně každé 2 s (`polling`), zapíše to do logu (počet složek a limit) a ukáže v metrice `note62d_watcher{mode="polling"}`. Řešení: zvýšit limit v `/etc/sysctl.d/` a restartovat. Na macOS se nic nemění.

**Návod na monitoring.**

```yaml
# prometheus.yml (Prometheus 2.x): token monitoringu v souboru, ne v konfiguraci
scrape_configs:
  - job_name: note62d
    metrics_path: /metrics
    authorization:
      credentials_file: /etc/prometheus/note62d.token
    static_configs:
      - targets: ["note62d.internal:8062"]   # nejlépe z vnitřní sítě, ne přes veřejnou proxy
```

Užitečná upozornění: `note62d_vault_ready == 0` déle než pár minut po startu nebo `note62d_vault_failed == 1` (vault neslouží), `increase(note62d_index_errors_total[15m]) > 0`, `time() - note62d_index_last_success_timestamp_seconds > 1800` (indexace stojí; za běhu se bezpečnostní běh dělá každých 10 minut), `rate(note62d_auth_failures_total[5m])` prudce nahoru (někdo zkouší tajemství) a `increase(note62d_lockouts_total[1h]) > 0`, `rate(note62d_rate_limited_total{reason="token"}[5m]) > 0` trvale (klient má příliš nízký limit nebo se zacyklil), `rate(note62d_http_requests_total{code=~"5.."}[5m]) > 0`. Metriky pro `/metrics` nepouštěj přes veřejnou proxy, nebo ho aspoň v proxy omez na adresy monitoringu; token je druhá vrstva. Logy jdou na standardní chybový výstup (`docker compose logs note62d`).

### Zálohy

- **Vault** je jediný zdroj dat: zálohuj ho jako každou složku se soubory (snímek souborového systému, `rsync`, `restic`). Změny agentů, které `note62d` přepsal, jsou ještě ve verzích v `state`.
- **Stavová složka** (`/data/state`: `history/` a `audit.log`): zálohuj ji při zastaveném serveru (`docker compose stop`, kopie, `start`) nebo ze snímku souborového systému; historie verzí se při běhu zapisuje a kopie za provozu nemusí být konzistentní.
- **Index** (`/data/index`) se nezálohuje, přestaví se z vaultu.
- **Konfigurace s tokeny** (`note62d.toml`) zálohuj odděleně a stejně chráněně jako hesla; není v image ani ve vaultu.
- Obnova: vrať vault a stav, zbytek se založí sám. Vrácení jedné poznámky ze zápisu agenta: `note62d history|restore` (viz „Zápisové nástroje“; v kontejneru `docker compose exec note62d note62d history <cesta>`).

### Aktualizace

Image má pevné značky `<verze>` (a `latest` jen pro vydané verze). Aktualizace: změnit verzi v `compose.yaml`, `docker compose pull && docker compose up -d`. Před větší změnou udělej zálohu stavu. Index se při nekompatibilní verzi schématu přestaví sám (první start trvá déle). Návrat na starší verzi je stejný postup s původní značkou. Binární instalace: nahradit `/usr/local/bin/note62d` a `systemctl restart 'note62d@*'`.

### Zásady zabezpečení

- **TLS:** nikdy nevystavuj `note62d` do internetu bez TLS, tokeny jdou v hlavičce a v URL kanálů iCal. Port publikuj jen na `127.0.0.1` (nebo na vnitřní síť) a ven pouštěj jen proxy.
- **Tokeny:** dlouhé náhodné (`openssl rand -hex 24`), každý klient svůj, nejmenší oprávnění (`read` pro čtení agentů, `propose` pro zápis ke schválení). Do image ani do repa je nevkládej. Preferuj soubor `note62d.toml` připojený jen ke čtení (práva `600`) před proměnnou `NOTE62D_TOKENS`: proměnné prostředí kontejneru jsou vidět v `docker inspect`. Ještě lépe tokeny uložené jako otisk (`note62d tokens`, viz „Provoz a monitoring“): uniklý soubor pak nedá použitelný token a odvolání platí hned, bez restartu.
- **Vzdálený ACP agent je ve výchozím stavu vypnutý** (bez `[[acp.agents]]` ho server nenabízí). **Když ho zapneš, agent běží s plnými právy uživatele, pod kterým běží server, a nic ho neomezuje** (viz „Vzdálení ACP agenti“): přečte a změní vše, co ten uživatel smí, včetně konfigurace a tokenů serveru. Pracovní kopie ho chrání před chybami, ne před agentem se shellem. Spouštěj `note62d` pod vyhrazeným uživatelem a tokeny s rozsahem `acp` dávej jen těm, kterým takový přístup svěříš. Kontejner `note62d` spouštěj s `init: true` (sklízení sirotků) a delší lhůtou zastavení. Token `acp` je samostatný a nic jiného neotevírá.
- **Nedůvěryhodná cesta k serveru** (TLS inspekce, cizí reverzní proxy): zapni šifrovaný přenos (viz výše). Chrání synchronizaci a spojení vzdáleného agenta téhož serveru; MCP a iCal jdou dál jen přes TLS, nepoužívej je z takové sítě.
- **WebDAV je ve výchozím stavu vypnutý** (`[dav] enabled = false`). Zapni ho jen, když ho aplikace Note62 potřebuje, a dej mu vlastní token s `scopes = ["dav"]` (čte a zapisuje celý vault).
- **Kontejner:** běží bez root práv, bez tajemství v image; vault ať je jediná zapisovatelná data (index a stav zvlášť). Chceš-li, přidej `cap_drop: [ALL]` a `security_opt: ["no-new-privileges:true"]` (CI to netestuje).
- **Logy:** server nezapisuje tokeny ani URL kanálů ani adresy klientů; proxy ale URL do svých logů zapisuje, proto kanály iCal mají vlastní token odlišný od MCP, nebo se čtou přes Basic (`basic_auth`), a v adrese tajemství není.
- **Aktualizace:** sleduj vydání (opravy zabezpečení, nová SQLite) a nasazuj je.

### Publikace image (pro vlastníka repa)

Workflow `.github/workflows/note62d-image.yml` se **nespouští sám**. Spustí ho buď ruční běh (Actions, „note62d image (publish)“, zadej značku, např. `0.1.0`, a zda přesunout `latest`), nebo tag `note62d-v<verze>` (`git tag note62d-v0.1.0 && git push origin note62d-v0.1.0` publikuje `0.1.0` a `latest`; verze s příponou, např. `-rc.1`, `latest` nepřesune). Workflow samo odmítne ruční běh z jiné větve než `main` a tag, jehož commit není na `main`, a před nahráním každý image projde kouřovým testem. Víc zaručit neumí: kdo smí psát do repa, může upravit workflow na své větvi. Proto doporučené nastavení repa (krok vlastníka, nic z toho workflow nemění): *environment* (např. `ghcr-publish`) s omezením na větev `main` a na tagy `note62d-v*` a případně se schvalovatelem, který by pak publikační joby používaly, a *ruleset* na tagy `note62d-v*` (vytvářet je smí jen vlastník, bez přepisu a mazání). Obě architektury se sestaví zvlášť (dlouho: desítky minut) a spojí do jedné značky. Při první publikaci:

1. Spusť workflow (výše). Balíček `ghcr.io/note62/note62d` vznikne jako **soukromý** a přiřadí se k repu přes štítek `org.opencontainers.image.source`.
2. V nastavení balíčku (organizace → Packages → `note62d` → Package settings) rozhodni o viditelnosti (veřejný balíček jde stáhnout bez přihlášení) a ověř, že repo `note62/note62` má roli „Write“ (přístup Actions).
3. Ověř bez přihlášení: `docker pull ghcr.io/note62/note62d:<verze>` a `docker run --rm ghcr.io/note62/note62d:<verze> --check-sqlite`.

Značka a `note62d --version` (konstanta `NoteServer.version`) se nekontrolují proti sobě; drž je shodné ručně.

## Fáze

Headless potřebuje jádro (fáze 1) a pro variantu B sync engine (fáze 4). Je to fáze 6 v [plánu prací](15-plan-praci.md); iCal a MCP jen pro čtení jde udělat dřív, hned po fázi 3.
