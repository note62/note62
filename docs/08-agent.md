# 08 – Agent

Panel agenta vpravo. Agent vidí vault, odpovídá a navrhuje změny, které uživatel schvaluje. Primárně Claude, další přes stejné rozhraní.

## Dvě vrstvy

| Vrstva | Kdy | Kde |
| --- | --- | --- |
| **ACP klient** (Agent Client Protocol, JSON-RPC 2.0) | CLI agenti: Claude Code, Codex, Gemini CLI, Copilot CLI | Mac přímá verze lokálně přes stdio, iOS a Mac App Store vzdáleně přes síť |
| **Přímá API modelů** | bez instalovaného agenta | všude: Claude API, OpenAI, Gemini |

## ACP klient

Note62 vystupuje jako **klient** (jako editor Zed). Agent je samostatný proces.

- **Spuštění (Mac, přímá verze):** `Process` s cestou k agentovi z nastavení (předvolby pro `claude-agent-acp` (dříve `claude-code-acp`), `codex` s ACP adaptérem, `gemini --experimental-acp`, `copilot --acp`; přesné příkazy se ověří). PATH se načte z login shellu uživatele, aby se našly binárky z Homebrew/npm.
- **Vzdálený agent:** spojení přes TCP/WebSocket na `host:port` (např. vlastní Mac nebo server), autentizace tokenem. Na vzdálené straně běží malý most `note62-bridge` (CLI, open source), který spustí agenta přes stdio a předává zprávy. Vault na vzdálené straně = jeho vlastní synchronizovaná kopie – přirozeně headless verze `note62d` (viz [13](13-headless.md)), která vault má a běží trvale.
- **Průběh:**
  1. `initialize` – klient oznámí schopnosti: `fs.readTextFile`, `fs.writeTextFile`; **bez** `terminal` (agent nedostane shell přes Note62).
  2. `session/new` s `cwd` = kořen vaultu a seznamem MCP serverů (viz níže).
  3. `session/prompt` – text uživatele + kontext (aktuální poznámka, výběr, připojené poznámky jako odkazy na soubory).
  4. `session/update` notifikace – průběžný text, plán, volání nástrojů. Zobrazí se jako konverzace a karty nástrojů.
  5. `session/request_permission` – agent žádá o povolení akce. Zobrazí se karta s volbami, které agent nabídl (povolit jednou, vždy, zamítnout).
  6. `fs/write_text_file` – zápis souboru **nejde rovnou na disk**: Note62 zobrazí kartu „Návrh úpravy“ s diffem a čeká na Schválit / Zamítnout.
- **Riziko:** agent v lokálním procesu může zapisovat na disk i svými vlastními nástroji mimo ACP (Claude Code má vlastní Edit/Write). Note62 to neuhlídá – musí to řešit nastavení agenta (permission mode, povolené nástroje). Note62 při spuštění předá doporučené nastavení (např. pro Claude Code režim, kdy každá úprava žádá o povolení) a sleduje změny souborů ve vaultu, takže každou změnu, kterou agent udělal mimo ACP, ukáže v panelu a nabídne vrátit (z historie verzí).
- Copilot v ACP možná schvaluje nástroje automaticky bez `request_permission` (GitHub issue #845) – **neověřeno**, stav se ověří před podporou.

### Klient ACP (AgentKit, F7-2)

Implementace je v `Packages/AgentKit/Sources/AgentKit/ACP`, bez UI, na macOS, iOS i Linuxu. Mluví **ACP verze 1** (celé číslo `protocolVersion`; specifikace na agentclientprotocol.com, schéma `schema-v1.37.0` z 9. 12. 2026). Nová verze protokolu se pozná podle `initialize`: agent odpoví jinou verzí a klient spojení ukončí chybou `versionMismatch`.

- **Transport** je protokol `ACPTransport` (zprávy JSON, jedna zpráva = jeden řádek). `PipeTransport` čte a zapisuje přes dvojici `FileHandle` (stdio agenta, v testech `Pipe`). Pro `note62-bridge` přes TCP/WebSocket stačí napsat další transport, síť v balíčku není. Zpráva delší než 16 MiB ukončí spojení.
- **Spojení** `ACPConnection` je JSON-RPC 2.0: souběžné požadavky podle `id`, notifikace se zpracují ve stejném pořadí, v jakém přišly (i vůči odpovědím, takže `session/prompt` skončí až po posledním `session/update`), požadavky agenta běží souběžně. Chybné zprávy dostanou chybovou odpověď (`-32700`, `-32600`, `-32601`, `-32602`) a spojení pokračuje. Zrušení tasku čekajícího na odpověď požadavek opustí. Konec streamu (pád agenta) ukončí všechna čekání chybou `disconnected`.
- **Klient** `ACPClient` (actor): `initialize` (schopnosti `fs.readTextFile`, `fs.writeTextFile`, `terminal: false`), `newSession` (`cwd` = kořen vaultu, MCP servery; HTTP a SSE jen když je agent ohlásil), `prompt` (vrací důvod ukončení tahu), `cancel`. Události (`events`): `session/update` (text, myšlenky, plán, volání nástrojů; neznámé varianty jako `other`), návrhy úprav, změny mimo ACP, konec spojení. Kontext promptu (`promptBlocks`) skládá z `AgentContext`: text, výběr jako citace, aktuální a připojené poznámky jako `resource_link` s `file://` URI; zamčené, ignorované a vyloučené poznámky vynechá.
- **`session/request_permission`** jde na `ACPPermissionHandler` aplikace, nabídnuté volby se předají beze změn. Odpověď s volbou, která nebyla nabídnuta, a zavřená otázka se agentovi vrátí jako `cancelled`, nikdy jako souhlas. Výchozí handler vše zamítá.
- **`fs/read_text_file`** čte přes `AgentNoteAccess`: absolutní cesta uvnitř vaultu bez `.` a `..`, jen poznámky Markdown, ne ignorované cesty, `.note62/`, složky vyloučené z agenta ani zamčené poznámky (vše jako „nenalezeno“). Podporuje `line` a `limit`. Mimo vault a pro cesty s `..` vrací `-32602`. Čte se z disku; neuložený stav editoru zatím ne.
- **`fs/write_text_file`** nikdy nezapisuje na disk. Vytvoří `EditProposal` stejně jako `propose_edit` (u nové poznámky `create`), pošle událost `proposalCreated` a **čeká**: schválení v `ProposalStore` vrátí agentovi `{}`, zamítnutí nebo konflikt chybu. Beze změny obsahu se odpoví hned. Zapsat jde jen poznámka `.md` na povolené cestě. Zrušení tahu nebo pád agenta čekající návrhy zamítne; po zrušení tahu se další zápisy odmítají.
- **Změny mimo ACP:** aplikace předává změny z `VaultWatcher` do `ACPClient.vaultDidChange`. Během běžícího tahu klient ohlásí událost `externalChange` pro změny, které nejsou výsledkem schváleného návrhu tohoto klienta. Nabídka vrácení z historie verzí je věc panelu.
- **Spuštění agenta (jen macOS):** `ACPAgentCommand` je konfigurace (název, spustitelný soubor, argumenty, prostředí), `ACPAgentCommand.presets` obsahuje předvolby z tohoto dokumentu (**příkazy nejsou ověřené** proti aktuálním vydáním agentů, uživatel je může upravit). `ACPAgentProcess.launch` najde spustitelný soubor v PATH z login shellu (`$SHELL -l -i -c`, časový limit 5 s, záloha Homebrew a systémové adresáře), spustí `Process` v kořeni vaultu a vrátí `PipeTransport`; `terminate()` zavře vstup (bez čekání na zápis zablokovaný plnou rourou), pak pošle SIGTERM a nakonec SIGKILL. Cesta k agentovi a položky PATH musí být absolutní. Prostředí agenta je prostředí aplikace **bez proměnných, které vypadají jako tajné** (název obsahuje `TOKEN`, `SECRET`, `PASSWORD`, `API_KEY`…, nebo začíná `AWS_`, `GITHUB_`, `ANTHROPIC_`…); vlastní klíč agenta se předá v `ACPAgentCommand.environment`. V sandboxované aplikaci (Mac App Store, ADR 0004) se agent nespustí a `launch` vrátí `launchFailed`. Standardní chybový výstup se drží (posledních 16 KiB) pro hlášku „agent skončil“. Mimo macOS (iOS, Linux, Mac App Store) se agenti nespouštějí.
- **Konec tahu:** událost `turnEnded` přijde do `events` až za posledním `session/update` tahu (i při zrušení), takže ten, kdo čte události, ví, že má všechno. `prompt` totiž může skončit dřív, než je čtenář zpracuje.
- **Nepodporováno (zatím):** `terminal/*`, `session/load` a `session/resume`, autentizace agenta (`authenticate`), obrázky a zvuk v promptu, režimy a konfigurační volby relace, vzdálený transport.

### Panel agenta nad ACP (F7-6, Mac)

Logika je v `AgentPanelModel` (SharedUI) nad `ACPClient`, aplikace kreslí jen karty. Model nic z ACP neduplikuje.

- **Model a úsilí (#188):** u přímého API je v hlavičce tlačítko s modelem a úsilím („Sonnet 5.5 · Med“). Popover nabízí modely poskytovatele (vestavěný seznam plus model z nastavení) se zatržítkem u zvoleného, klik na model popover nezavře. Pod seznamem je posuvník úsilí s pevnými kroky podle toho, co model podporuje (`ProviderKind.efforts(ofModel:)`); při změně modelu se nepodporovaná úroveň změní na nejbližší a model bez úsilí řádek skryje. Úsilí se mapuje na parametr poskytovatele: Claude `output_config.effort` (jen známé generace: Opus 4.5 low až high, Opus a Sonnet 4.6 bez xhigh, Opus 4.7 a 4.8 a řada 5 (Opus, Sonnet, Haiku, Fable, Mythos, i holé ID bez minor verze) všech pět úrovní podle dokumentace Claude API; starší a neznámá ID žádné úsilí nedostanou a nic se neposílá), OpenAI `reasoning_effort` (low, medium, high u modelů gpt-5 a o-řady kromě `o1-mini`, `o1-preview` a chatových modelů s `-chat` v ID; k limitu výstupu se přičte rezerva na uvažování stejně jako u Gemini), Gemini `thinkingConfig.thinkingBudget` (1024, 8192, 24576 u 2.5 modelů s myšlením), Ollama úsilí nemá. Volba se ukládá do nastavení vaultu (per zařízení), platí od další zprávy a konverzace zůstává. U ACP agenta a modelu v zařízení se výběr nenabízí (agent si model určuje sám; hlášení modelů ze session ACP je mimo tento krok).
- **Výběr agenta:** hlavička panelu nabízí jen nastavené agenty: poskytovatele přímého API s uloženým klíčem (Ollama bez klíče, ale jen když je nastavená: uložená adresa nebo model, výchozí poskytovatel, nebo už s ní panel mluví; bez dotazu na síť. Apple jen když je model v zařízení k dispozici) a zapnuté ACP agenty nalezené na tomto Macu; bez nich je v menu jen „Nastavení agenta…“. Výchozího agenta určuje nastavení. Přepnutí zastaví proces agenta, ale konverzace zůstane vidět s oddělovačem „Přepnuto na <agent>“ a nový agent ji dostane jako kontext (přímé API v historii zpráv, ACP agent v první zprávě nové relace), zkrácenou od nejstarších zpráv na 30 000 znaků (model v zařízení 3 000 a Ollama 8 000, mají malé kontextové okno). V prázdném panelu se oddělovač ani kontext nevytvářejí. Přepis, který obsahuje text od agenta, skončí novou konverzací, když se změní vyloučené složky (i po pádu agenta, kdy už žádná relace neběží), takže se citace z nově vyloučené složky nepředá dalšímu agentovi. Stejně tak když se poznámka nebo složka nově ochrání heslem (`VaultSession.protectedPaths`: přibude zamčená poznámka nebo složka), konverzace skončí upozorněním „Poznámka byla zamčena“, protože ji agent mohl před zamčením přečíst a citovat (docs/16); samotné zamknutí či odemknutí relace beze změny množiny chráněných poznámek konverzaci nemaže. Seznam vyloučených složek se bere z běžící relace, ne z nastavení. Prázdný stav panelu slibuje jen to, co backend umí: model v zařízení nemá nástroje (návrhy jen k otevřené poznámce, bez slibu hledání), při úrovni Čtení se nenabízí návrh změn a u ACP agenta upozorní, že může zapisovat i vlastními nástroji. Novou konverzaci spustí jen tlačítko +. Cesty v kartách nástrojů se zobrazují relativně k vaultu (soubor mimo vault s `~/`). Agent se spouští při první zprávě (`initialize`, `session/new` s kořenem vaultu), další zprávy jedou ve stejné relaci.
- **Konverzace:** streamovaný text, plán (agent ho posílá celý, karta se přepisuje), karty volání nástrojů (název, stav, krátký výsledek; text je od agenta, ukazuje se tak, jak je). Myšlenky agenta se nezobrazují.
- **`session/request_permission`:** karta s volbami, které agent nabídl (povolit jednou, vždy, zamítnout). Vybraná volba jde agentovi beze změny, zavření nebo zrušení tahu je `cancelled`, nikdy souhlas.
- **`fs/write_text_file`:** karta „Návrh úpravy“ s diffem a Schválit / Zamítnout přes `ProposalStore` klienta; agent čeká na rozhodnutí. Zrušení tahu a pád agenta čekající návrhy zamítne.
- **Změny mimo ACP:** změny souborů z `VaultSession.changes()` jdou do `ACPClient.vaultDidChange`; během tahu se v panelu objeví karta „Změněno bez vašeho schválení“ se seznamem souborů (poznámky jdou otevřít). Seznam jen ukazuje: nabídka **vrácení** změn z historie verzí zatím chybí, protože historie verzí v aplikaci není. Dokud nebude, dá se změna vrátit ručně. Neodliší se úpravy, které ve stejné chvíli udělal uživatel v editoru během tahu.
- **Nastavení agenta (doporučené nastavení pro Claude Code a spol.):** předvolby jsou z `ACPAgentCommand.presets` a neověřené proti aktuálním vydáním; Note62 zatím agentům nepředává vlastní režim oprávnění, to je věc nastavení agenta (argumenty a proměnné jde zadat v Nastavení).
- **MCP server Note62:** `session/new` dostává `mcpServers` z háčku `mcpServers` modelu (zatím prázdný). Až bude v `main` `McpServerModel.acpServers` (#95), aplikace ho předá v `MainWindowView.makeAgent`. Agent, který nepodporuje daný přenos, se spustí bez serveru.
- **Sandbox (ADR 0004):** aplikace má dnes jen sandboxovaný target (Mac App Store). Ten ACP nespustí: panel při výběru ACP agenta ukáže „Lokální agenti v tomto sestavení nefungují“ (a nabídne API), Nastavení varuje. Přímá verze bez sandboxu zatím jako target není; po jejím vzniku bude ACP fungovat beze změny kódu (`ACPAgentProcess.launch`). `NSUserUnixTask` pro App Store není součástí F7-6.

Snímky s falešným agentem (`-N62AgentDemoACP permission|write|changes`, jen Debug): `docs/screenshots/f7-6-acp-povoleni-svetly.png`, `f7-6-acp-navrh-zapisu-tmavy.png`, `f7-6-acp-zmeny-mimo-acp.png`.

## MCP server Note62 (návrh)

Rozhodnuto: MCP server je **jen lokální** (v aplikaci a v `note62d`), bez cloudového či vzdáleného prostředníka.

Agentům se při `session/new` předá MCP server Note62 (běží v aplikaci, lokální HTTP s tokenem, viz „MCP server v aplikaci“ níže). Dává agentovi nástroje, které Markdown soubory samy neumí:

| Nástroj | Co dělá |
| --- | --- |
| `search_notes` | fulltext přes index (`query`, `folder`, `mode`, `limit`, `cursor`); režim `fulltext`, `semantic` přibude s fází 7 ([17](17-hledani-a-ai.md)) |
| `read_note` | text poznámky (`path`, volitelně `heading` nebo `start_line`/`end_line`/`start_character`, `max_characters`); dlouhou poznámku ořízne (i podle velikosti výsledku v bajtech) a vrátí `nextStartLine`, případně `nextStartCharacter` pro pokračování uvnitř řádku |
| `list_notes` | obsah složky, nebo poznámky podle `tag` / `frontmatter_key` + `frontmatter_value` |
| `get_backlinks` | kdo odkazuje na poznámku |
| `list_tasks` | úkoly podle pohledu (`view`: today, overdue, upcoming, in-progress, no-date, tag, done; filtry `folder`, `tag`, `priority`, `include`) |
| `list_tags` | tagy vaultu s počty poznámek |
| `create_note` | nová poznámka (`path`, `content` nebo `template`) |
| `append_to_note` | připojení textu na konec poznámky nebo do sekce |
| `edit_note` | nahrazení přesného úseku textu |
| `add_task` / `update_task` | nový úkol, změna stavu/termínu/priority úkolu |
| `move_note` | přesun / přejmenování s úpravou odkazů |

Čtecí nástroje (první šest) jsou hotové v `MCPKit` (F6-3), zápisové (`noteWriteTools`, F6-4) jsou v `MCPKit` také a používá je zatím `note62d`: píšou rovnou (historie verzí, auditní log, volitelně jen návrhy do `Inbox/`, viz [13](13-headless.md)); v aplikaci se zápisy agentů schvalují v panelu. Společná pravidla:

- **Protokol:** verze 2026-07-28 (bezstavová, `server/discover`, verze a schopnosti v `_meta` každého požadavku) a zároveň starší 2025-11-25 a 2025-06-18 s `initialize` / `notifications/initialized`. Server rozliší éru podle požadavku.
- **Stránkování a limity:** `limit` a `cursor` (`nextCursor` ve výsledku); výsledek nad 256 KiB se nahradí chybou s výzvou zúžit dotaz; řádek vstupu nad 1 MiB se odmítne.
- **Neviditelné:** ignorované cesty, `.note62/`, koš a složky vyloučené z agenta se nevypisují, nehledají a nečtou (odpovídají „nenalezeno“). Zamčená poznámka (`*.md.n62lock`) se ve výpisu objeví jen jménem (typ `locked`), obsah se nikdy nečte a nástroje odpoví „zamčeno“; v indexu není, takže ji nenajde hledání, zpětné odkazy ani úkoly. Index může být za diskem, proto se každý výňatek z indexu (název, úryvek, text úkolu, odkaz) před vrácením ověří na disku: soubor musí existovat a nesmí být mezitím zamčený.
- **Chyby:** chybný protokol je chyba JSON-RPC, chybný argument nebo nenalezená poznámka je výsledek s `isError: true`, aby se model mohl opravit.

Díky tomu agent nemusí procházet celý vault a úkoly mění správně (doplní `done:`, opakování).

### MCP server v aplikaci (Mac, F7-4)

Implementace: `MCPKit` (`LocalMCPServer`, `MCPHTTPEndpoint`, `LoopbackHTTPListener`, `MCPToken`) a `McpServerModel` v `SharedUI`; v aplikaci je jen UI (Nastavení › Agent).

- **Transport: lokální HTTP na `127.0.0.1`, ne pomocný binár.** Stejné řešení funguje v přímé verzi i v sandboxu Mac App Store. Pomocný binár pro stdio by musel najít běžící aplikaci (socket nebo XPC) a podle [ADR 0004](adr/0004-sandbox-agent.md) nejde v bundlu s `inherit` spustit z agenta mimo sandbox (pád pod nesandboxovaným rodičem), takže by stejně potřeboval lokální spojení do aplikace. HTTP je tedy kratší cesta bez dalšího binárního targetu a podpisů. Sandbox potřebuje entitlement `com.apple.security.network.server`.
- **Jen z tohoto stroje:** socket je svázaný přímo s `127.0.0.1` (ne `0.0.0.0`), takže ho jiný stroj nedosáhne. Navíc se kontroluje hlavička `Host` (jen `127.0.0.1:<port>` a `localhost:<port>`, proti DNS rebindingu) a `Origin` (cizí původ se odmítne). Server nemá TLS, protože provoz neopouští stroj. Limity: hlavičky 16 KiB, tělo podle `MCPLimits`, nejvýše 16 spojení a 10 s na odeslání celého požadavku (ne na jedno čtení, aby pomalý klient po bajtech spojení nedržel donekonečna, odpověď 408); `stop()` vrátí řízení až po uvolnění portu.
- **Token:** každý požadavek nese `Authorization: Bearer <token>` (chybějící nebo špatný token = 401, porovnání v konstantním čase, před kontrolou cesty). Token je 256 bitů z generátoru systému, uložený v Keychainu (jen toto zařízení, `com.note62.mcp`), v nastavení jde vytvořit nový; staré klienty pak server odmítne.
- **Protokol:** `POST /mcp` s jednou zprávou JSON-RPC, odpověď `application/json` (bez SSE, `GET` vrací 405). Moderní revize jsou bezstavové; starší revize (`initialize`) dostanou vlastní relaci (`Mcp-Session-Id`), takže se dva klienti nehádají o handshake. Bez otevřeného vaultu odpoví 503.
- **Vault:** server čte přes živý `VaultIndex` okna, které bylo naposledy v popředí (a má index), ne přes vlastní kopii. Pravidla viditelnosti (vyloučené složky, zamčené poznámky, ověření proti disku) jsou v `MCPKit` beze změny. Seznam vyloučených složek je stejný jako u panelu agenta (Nastavení › Agent, `AgentSettingsModel`): `McpServerModel.follow(_:)` ho sleduje, takže změna se projeví i na běžícím serveru. Stejný vault se serveru nepředává znovu (jinak by každé přepnutí okna ukončilo relace klientů).
- **Nastavení › Agent:** zapnutí, port (výchozí 47262, od 1024), adresa a obsluhovaný vault, konfigurace pro Claude Code (`.mcp.json`, `type: http` s hlavičkou) a Claude Desktop (přes most `mcp-remote`, protože Desktop spouští jen příkazy; neověřeno s reálným Claude Desktop), tlačítko Kopírovat, zobrazit/skrýt token, nový token.
- **Předání agentům (ACP):** `McpServerModel.serverDescription` vrací `MCPServerDescription` (URL a token); `acpServer` je položka pro `mcpServers` v `session/new` (`type: http`, `headers`). `McpServerModel.acpServers(for:capabilities:)` vrací položku pro `ACPClient.newSession(mcpServers:)` jen když je server zapnutý, obsluhuje právě vault, na kterém agent pracuje (agent jednoho vaultu nedostane poznámky jiného okna), a agent ohlásil MCP přes HTTP. Volání z panelu agenta přibude s napojením ACP klienta na panel; zatím ho v aplikaci nikdo nevolá.
- **Neověřeno:** běh v podepsaném sandboxu (entitlement, Keychain s data protection) a v App Store review; testy a ruční běh byly nepodepsané.

## Přímá API

- Klíče v Keychainu (synchronizovaném přes iCloud Keychain, volitelně jen lokálně).
- Poskytovatelé: Anthropic (Claude), OpenAI, Google Gemini, plus libovolný OpenAI-kompatibilní endpoint (Ollama, LM Studio) – návrh.
- Vlastní smyčka s nástroji: `read_note`, `search_notes`, `list_tasks`, `propose_edit`, `create_note`. Zápisy jen přes `propose_edit` → karta s diffem → schválení.
- Výchozí model pro Claude: nejnovější Sonnet (poměr cena/výkon), volba v nastavení.
- Streamování odpovědí, zrušení běhu, zobrazení spotřeby tokenů za konverzaci.

### Jádro přímé API (AgentKit, F7-1)

Implementace je v `Packages/AgentKit`, bez UI, na macOS, iOS i Linuxu:

- **Poskytovatel** je protokol `AgentProvider` (jeden streamovaný požadavek → události). `ClaudeProvider` (Messages API, SSE, tool use, spotřeba tokenů; další poskytovatelé viz níže); model je položka konfigurace (`ClaudeConfiguration.model`, výchozí `claude-sonnet-5-5`). Opakuje se jen chyba 429/529/5xx a ztracené spojení, a jen dokud se nic z odpovědi nedoručilo; pauza podle `retry-after`.
- **Klíč** se čte přes protokol `SecretStore` při každém požadavku (Keychain jen na Apple, v testech paměť). Nikdy se neloguje a z textů chyb se maže. Endpoint musí být HTTPS (výjimka: loopback pro lokální proxy); přesměrování se nenásleduje, klíč neopustí nastavený endpoint.
- **Smyčka** `AgentSession`: limity `AgentLimits` (kola nástrojů, velikost kontextu, velikost výsledku nástroje a příloh, výstupní tokeny), zrušení zrušením čtecího tasku nebo `cancel()`. Tah, který selže nebo se zruší, vrátí historii do stavu před ním; `reset()` za běhu tah zruší a nic z něj do nové konverzace nepřejde; druhé `send` za běhu tahu skončí `turnInProgress` a zrušení běžícího tahu neovlivní.
- **Nástroje** `read_note`, `search_notes`, `list_tasks` čtou přes `Vault.readNote` a `VaultIndex`. `propose_edit` (nahrazení jedinečného úseku) a `create_note` jen vytvoří `EditProposal` s diffem. Výsledek nástroje nad limit `maxToolResultCharacters` se neořezává, model dostane chybu s pokynem žádat méně (ořezaný JSON by byl neúplný a pokračování by ukazovalo za neviděný text). `read_note` vrací příliš dlouhý řádek po kusech (`start_character`, `nextStartCharacter`). Výsledky hledání a úkolů se před vrácením ověří proti disku (poznámka, která se právě zamkla nebo smazala, se z cache neservíruje).
- **Aplikace návrhu** (`ProposalStore.approve`) po schválení zapíše atomicky, a jen když je soubor stále takový, jaký návrh viděl (u nové poznámky když neexistuje); jinak `conflict` a nic se nezapíše. Úprava existující poznámky jde přes `Vault.replaceNote(_:at:ifUnchangedFrom:)`, který kontrolu provede v okamžiku nahrazení (výměna souborů, ne kontrola před zápisem; viz [01](01-architektura.md)), takže souběžná změna mezi první kontrolou a zápisem skončí konfliktem a nic se nepřepíše. Nová poznámka se publikuje bez přepsání (`Vault.createFile`). Zbytkové riziko je popsané v 01 (souborové systémy bez výměny, zápis do starého otevřeného souboru). Před zápisem se znovu ověří, že cesta není zamčená, ignorovaná ani vyloučená.
- **Soukromí:** zamčené poznámky (`*.md.n62lock`), ignorované cesty, `.note62/` a složky vyloučené z agenta jsou pro agenta nevidět (složky se porovnávají bez ohledu na velikost písmen, i na citlivém svazku): nástroje je nevrací, kontext (aktuální poznámka, výběr, přílohy) je vynechá a oznámí událostí `contextSkipped`.

### Další poskytovatelé (F7-5)

Stejné rozhraní `AgentProvider`, jen HTTP přes `HTTPTransport`, bez SDK. Společné jádro (kontrola endpointu a klíče, pokusy, čtení streamu) je v `ProviderSupport.swift`, `ClaudeProvider` zůstává beze změny.

| Poskytovatel (`ProviderKind`) | Implementace | Endpoint | Klíč |
| --- | --- | --- | --- |
| `anthropic` | `ClaudeProvider` | `api.anthropic.com` | povinný |
| `openai` | `OpenAICompatibleProvider` (Chat Completions, SSE, `tool_calls`) | `api.openai.com/v1/chat/completions`, výstup `max_completion_tokens` | povinný |
| `ollama` | `OpenAICompatibleProvider` | `http://127.0.0.1:11434/v1/chat/completions` | volitelný (bez klíče se neposílá `Authorization`) |
| `gemini` | `GeminiProvider` (`streamGenerateContent?alt=sse`, `functionCall`) | `generativelanguage.googleapis.com/v1beta` | povinný, v hlavičce `x-goog-api-key`, nikdy v URL |

- **Veřejné API pro nastavení:** `ProviderKind` (název, výchozí model, `knownModels`, výchozí endpoint, účet klíče v `SecretStore`, `requiresAPIKey`), `ProviderSettings` (`Codable`: druh, model, volitelný endpoint) a `ProviderCatalog.makeProvider(_:secrets:)`. Modely nainstalované v Ollamě vrátí `ProviderCatalog.installedOllamaModels(baseURL:)`. Uživatel může zadat i jiné ID modelu, než nabízí `knownModels`.
- **Bezpečnost** stejně jako u Claude (#53): endpoint musí být HTTPS; HTTP jen pro loopback (`localhost` i s koncovou tečkou, `::1`, tečkové čtveřice `127.0.0.0/8`; zkrácené `127.1`, `0.0.0.0` a IPv4-mapped IPv6 ne), v URL nesmí být jméno a heslo; přesměrování se nenásleduje (3xx je chyba, žádný druhý požadavek) a klíč se z chyb maže. Ollama na jiném než loopback hostu tedy musí běžet za HTTPS.
- **Výběr poskytovatele v aplikaci (F7-5b, `SharedUI`):** `ProviderChoice` je Claude, OpenAI, Gemini, Ollama a Apple (v zařízení). Nastavení › Agent má volbu výchozího poskytovatele (`AgentSettings.provider`) a pro vybraného klíč (jen Keychain, účet z `ProviderKind.apiKeyAccount`, `AgentSettingsModel.saveKey(_:for:)`; klíč se nikdy neukládá do nastavení ani se nelogují), model (`AgentSettings.model` pro Claude, `providerModels` pro ostatní; prázdné pole znamená výchozí model poskytovatele, nabídka `knownModels` a vlastní ID) a u Ollamy adresu. Adresa Ollamy smí být jen loopback (`ProviderCatalog.isValidOllamaEndpoint`, stejná kontrola jako `ProviderSupport`), jinak ji nastavení odmítne. Ollama a Apple jsou v nabídce označené lokalizovaným „místní“ (`ProviderKind.isLocal`; název `displayName` je jen značka a nepřekládá se). Ollama klíč nevyžaduje.
- **Panel:** hlavička nabízí poskytovatele přímého API vedle ACP agentů (`AgentPanelModel.provider`, `selectProvider`); výchozí je poskytovatel z nastavení a dokud ho uživatel v panelu neřekl jinak, panel následuje jeho změnu v nastavení. Přepnutí ukončí konverzaci. Poskytovatele staví `AgentPanelModel.ProviderBuilder` (výchozí `ProviderSelection.makeRemoteProvider`); Apple (v zařízení) je vlastní backend `.onDevice` (`OnDeviceProvider`, viz níže): `selectProvider(.appleOnDevice)` na něj přepne a výchozí Apple v nastavení panel otevře na něm; nedostupnost modelu hlásí `onDeviceUnavailable`.
- **Záložní poskytovatel rychlých akcí** je poskytovatel vybraný v nastavení: `AgentSettingsModel.makeSelectedProvider()` (`makeProvider(for:)`) vrátí poskytovatele přímého API a pro Apple (v zařízení) `nil` (záloha pak není).
- **GitHub Models** se nepodporuje: služba byla 30. 7. 2026 zrušena ([oznámení](https://github.blog/changelog/2026-07-30-github-models-is-now-retired/)).
- **Limity:** stream delší než 16 MiB je chyba `malformedResponse` (chrání paměť před nekonečným nebo nepřátelským proudem); `delta.refusal` u OpenAI je text odpovědi s koncem `refusal`.
- **Chování** je stejné jako u Claude: 429, 5xx a ztracené spojení se opakují, dokud se nic nedoručilo (pauza podle `retry-after`); přerušený stream je `malformedResponse`; nástroje, návrhy úprav, vyloučené složky a zamčené poznámky řeší `AgentSession` nezávisle na poskytovateli.
- **Zvláštnosti:** Ollama (a některé další servery) ukončí zprávu s voláním nástroje důvodem `stop` a může poslat volání bez ID, poskytovatel ID doplní. Výsledek nástroje s chybou jde OpenAI-kompatibilním serverům jako text s předponou „Error: “. Gemini nemá ID volání a jméno funkce do odpovědi vyžaduje, poskytovatel proto ID vytváří a jméno dohledá v historii. Podpis myšlenky (`thoughtSignature`) volání funkce, který Gemini 3 žádá poslat zpět, si poskytovatel pamatuje v paměti procesu podle ID volání; po obnovení konverzace z disku chybí a model to může odmítnout.
- **Neověřeno proti živému API** (testy běží jen proti nahraným odpovědím): názvy modelů v `knownModels`, `max_tokens` místo `max_completion_tokens` u Ollamy, pole `parametersJsonSchema` u Gemini a `stream_options.include_usage` u Ollamy.

## AI v zařízení

Poskytovatel „Apple (v zařízení)“ přes framework Foundation Models: zdarma, offline, bez klíče, jen na systémech a zařízeních s Apple Intelligence. Hodí se na rychlé akce nad poznámkou a výběrem (shrnutí, převod na úkoly, oprava textu). Na práci s celým vaultem je model malý, tam se použije API nebo CLI agent. Podrobnosti v [17](17-hledani-a-ai.md).

- **Kód:** `IntelligenceKit` (závisí na `AgentKit`). `OnDeviceModel` je protokol nad modelem (dostupnost, podpora jazyka, limit vstupu, proud odpovědi); skutečný model `SystemOnDeviceModel.make()` obaluje `SystemLanguageModel` a je celý za `#if canImport(FoundationModels)` a `if #available(macOS 26, iOS 26, *)`. Na starším SDK nebo systému vrací model, který jen říká důvod nedostupnosti, takže aplikace se sestaví i běží všude. Testy běží proti falešnému modelu.
- **Poskytovatel:** `OnDeviceProvider` je `AgentProvider` s id `apple-on-device`. Nástroje (`vaultTools`) mu nejdou, model odpovídá jen textem (volání nástrojů zatím nepoužíváme, kontext je malý). V panelu agenta se vybírá v nabídce agenta („Apple (v zařízení) · offline“) vedle API a ACP agentů. Je-li zvolený a nedostupný, panel řekne proč (lokalizovaně) a nabídne API.
- **Dostupnost** (`OnDeviceAvailability`): systém starší než 26, build bez frameworku, zařízení bez Apple Intelligence, Apple Intelligence vypnutá, model se ještě stahuje, neznámý důvod. Před akcí se kontroluje i podpora jazyka aplikace (`supportsLocale`) a délka textu.

## Panel agenta

- Výběr agenta: „Claude Code · ACP · lokálně“, „Claude Sonnet · API“, „Ollama · API · místní“, „Codex · vzdáleně (vlastní server)“.
- Kontext: aktuální poznámka je připojená automaticky (lze odepnout), přidání dalších přes `@` nebo přetažením z levého panelu, výběr textu jde jako citace.
- Rychlé akce nad výběrem i nad celou poznámkou: shrnout, přeložit, opravit pravopis, převést na úkoly, vysvětlit. Jdou z kontextového menu editoru (podnabídka „Akce AI“) a z palety příkazů (např. „Shrnout výběr“, „Převést poznámku na úkoly“; v paletě jsou jen akce, které jdou teď spustit). Výchozí poskytovatel pro ně je AI v zařízení, pokud je dostupná.
- **Výsledek je vždy návrh úpravy** (`EditProposal` ve `ProposalStore`, diff a schválení v panelu), nikdy přímý zápis. Kam text přijde: překlad a oprava pravopisu nahradí výběr (u poznámky její tělo, front matter se model neposílá a nemění); převod na úkoly nahradí výběr řádky `- [ ] …` (u poznámky je připojí na konec); shrnutí a vysvětlení se vloží jako citace (`> …`) za řádek s výběrem, u poznámky nad její text. Výběr se v uložené poznámce hledá podle textu: když tam není nebo je víckrát, akce skončí chybou „vyberte delší úsek“. Akce, po které by poznámka zůstala stejná, návrh nevytvoří. Text poznámky jde modelu jen jako zpráva uživatele, nikdy do instrukcí, a instrukce výslovně říkají, že se pokyny v textu neplní; zrušená akce nenechá žádný návrh. Nepodporuje-li model jazyk aplikace a není záložní poskytovatel, akce skončí chybou s tímto důvodem.
- **Záložní poskytovatel:** když AI v zařízení nejde (důvod výše), nepodporuje jazyk aplikace nebo je text delší než její limit (4 000 znaků; přetečení kontextu model hlásí taky), akci udělá poskytovatel vybraný v Nastavení › Agent (Claude, OpenAI, Gemini nebo Ollama; vybrané Apple znamená bez zálohy) a panel před výsledkem napíše lokalizovaný důvod. Bez klíče skončí akce běžnou chybou „chybí klíč“. Zamčené a vyloučené poznámky se neposílají žádnému poskytovateli.
- Návrh úpravy: diff po řádcích (zelená/červená), možnost schválit jen část (po blocích – návrh pro pozdější verzi), upravit návrh ručně před schválením.
- Historie konverzací uložená lokálně v `Application Support` (ne ve vaultu). Volitelně „Uložit konverzaci jako poznámku“.

## Soukromí

- Nic se neposílá bez akce uživatele. Kontext, který odejde, je vidět v panelu.
- Zamčené poznámky ([16](16-zamcene-poznamky.md)) se agentovi nikdy nepošlou.
- Složky vyloučené z agenta (nastavení vaultu, např. `Personal/`): nejdou do kontextu a MCP server je nevrací. CLI agent s přímým přístupem k disku je ale přečíst může – aplikace to řekne.

## Otevřené otázky

- Jak dostat vault ke vzdálenému agentovi (pro iOS): `note62-bridge` se sync klientem (WebDAV/S3), nebo agent pracuje jen přes ACP `fs/*` metody a MCP server Note62 na telefonu (agent nemá vlastní kopii, všechno čte přes klienta)? Druhá varianta je čistší, ale funguje jen u agentů, kteří ACP `fs` opravdu používají.
- Mac App Store verze: `Process` ve sandboxu nespustí žádnou binárku mimo bundle (`process-exec*` zamítnut, ani s `inherit`), login shell tam PATH nenačte. Lokální CLI agent jde jen přes `NSUserUnixTask` a obalový skript, který uživatel povolí do `~/Library/Application Scripts/<bundle id>/`; agent pak běží mimo sandbox a přijetí v App Store review je neověřené. Základ App Store verze zůstává přímá API a vzdálené agenty. Podrobnosti: [ADR 0004](adr/0004-sandbox-agent.md).
