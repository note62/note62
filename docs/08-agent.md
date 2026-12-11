# 08 – Agent

Panel agenta vpravo. Agent vidí vault, odpovídá a navrhuje změny, které uživatel schvaluje. Primárně Claude, další přes stejné rozhraní.

## Dvě vrstvy

| Vrstva | Kdy | Kde |
| --- | --- | --- |
| **ACP klient** (Agent Client Protocol, JSON-RPC 2.0) | CLI agenti: Claude Code, Codex, Gemini CLI, Copilot CLI | Mac přímá verze lokálně přes stdio, iOS a Mac App Store vzdáleně přes síť |
| **Přímá API modelů** | bez instalovaného agenta | všude: Claude API, OpenAI, Gemini, GitHub Models |

## ACP klient

Note62 vystupuje jako **klient** (jako editor Zed). Agent je samostatný proces.

- **Spuštění (Mac, přímá verze):** `Process` s cestou k agentovi z nastavení (předvolby pro `claude-code-acp`, `codex` s ACP adaptérem, `gemini --experimental-acp`, `copilot --acp`; přesné příkazy se ověří). PATH se načte z login shellu uživatele, aby se našly binárky z Homebrew/npm.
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

## MCP server Note62 (návrh)

Rozhodnuto: MCP server je **jen lokální** (v aplikaci a v `note62d`), bez cloudového či vzdáleného prostředníka.

Agentům se při `session/new` předá MCP server Note62 (běží v aplikaci, stdio přes pomocný binár nebo lokální HTTP). Dává agentovi nástroje, které Markdown soubory samy neumí:

| Nástroj | Co dělá |
| --- | --- |
| `search_notes` | fulltext a fuzzy hledání přes index |
| `get_backlinks` | kdo odkazuje na poznámku |
| `list_tasks` | úkoly podle pohledu (today, overdue, tag …) |
| `update_task` | změna stavu/termínu úkolu (přes schválení) |
| `create_note` | nová poznámka ze šablony (přes schválení) |

Díky tomu agent nemusí procházet celý vault a úkoly mění správně (doplní `done:`, opakování).

## Přímá API

- Klíče v Keychainu (synchronizovaném přes iCloud Keychain, volitelně jen lokálně).
- Poskytovatelé: Anthropic (Claude), OpenAI, Google Gemini, GitHub Models (PAT s `models:read`), plus libovolný OpenAI-kompatibilní endpoint (Ollama, LM Studio) – návrh.
- Vlastní smyčka s nástroji: `read_note`, `search_notes`, `list_tasks`, `propose_edit`, `create_note`. Zápisy jen přes `propose_edit` → karta s diffem → schválení.
- Výchozí model pro Claude: nejnovější Sonnet (poměr cena/výkon), volba v nastavení.
- Streamování odpovědí, zrušení běhu, zobrazení spotřeby tokenů za konverzaci.

### Jádro přímé API (AgentKit, F7-1)

Implementace je v `Packages/AgentKit`, bez UI, na macOS, iOS i Linuxu:

- **Poskytovatel** je protokol `AgentProvider` (jeden streamovaný požadavek → události). Zatím jen `ClaudeProvider` (Messages API, SSE, tool use, spotřeba tokenů); model je položka konfigurace (`ClaudeConfiguration.model`, výchozí `claude-sonnet-5-5`). Opakuje se jen chyba 429/529/5xx a ztracené spojení, a jen dokud se nic z odpovědi nedoručilo; pauza podle `retry-after`.
- **Klíč** se čte přes protokol `SecretStore` při každém požadavku (Keychain jen na Apple, v testech paměť). Nikdy se neloguje a z textů chyb se maže. Endpoint musí být HTTPS (výjimka: loopback pro lokální proxy).
- **Smyčka** `AgentSession`: limity `AgentLimits` (kola nástrojů, velikost kontextu, velikost výsledku nástroje a příloh, výstupní tokeny), zrušení zrušením čtecího tasku nebo `cancel()`. Tah, který selže nebo se zruší, vrátí historii do stavu před ním.
- **Nástroje** `read_note`, `search_notes`, `list_tasks` čtou přes `Vault.readNote` a `VaultIndex`. `propose_edit` (nahrazení jedinečného úseku) a `create_note` jen vytvoří `EditProposal` s diffem.
- **Aplikace návrhu** (`ProposalStore.approve`) po schválení zapíše atomicky přes `Vault.writeNote`, a jen když je soubor stále takový, jaký návrh viděl (u nové poznámky když neexistuje); jinak `conflict` a nic se nezapíše. Před zápisem se znovu ověří, že cesta není zamčená, ignorovaná ani vyloučená.
- **Soukromí:** zamčené poznámky (`*.md.n62lock`), ignorované cesty, `.note62/` a složky vyloučené z agenta jsou pro agenta nevidět: nástroje je nevrací, kontext (aktuální poznámka, výběr, přílohy) je vynechá a oznámí událostí `contextSkipped`.

## AI v zařízení

Poskytovatel „Apple (v zařízení)“ přes framework Foundation Models: zdarma, offline, bez klíče, jen na systémech a zařízeních s Apple Intelligence. Hodí se na rychlé akce nad poznámkou a výběrem (shrnutí, převod na úkoly, oprava textu). Na práci s celým vaultem je model malý, tam se použije API nebo CLI agent. Podrobnosti v [17](17-hledani-a-ai.md).

## Panel agenta

- Výběr agenta: „Claude Code · ACP · lokálně“, „Claude Sonnet · API“, „Codex · vzdáleně (vlastní server)“.
- Kontext: aktuální poznámka je připojená automaticky (lze odepnout), přidání dalších přes `@` nebo přetažením z levého panelu, výběr textu jde jako citace.
- Rychlé akce nad výběrem: shrnout, přeložit, opravit pravopis, převést na úkoly, vysvětlit. Výchozí poskytovatel pro ně je AI v zařízení, pokud je dostupná.
- Návrh úpravy: diff po řádcích (zelená/červená), možnost schválit jen část (po blocích – návrh pro pozdější verzi), upravit návrh ručně před schválením.
- Historie konverzací uložená lokálně v `Application Support` (ne ve vaultu). Volitelně „Uložit konverzaci jako poznámku“.

## Soukromí

- Nic se neposílá bez akce uživatele. Kontext, který odejde, je vidět v panelu.
- Zamčené poznámky ([16](16-zamcene-poznamky.md)) se agentovi nikdy nepošlou.
- Složky vyloučené z agenta (nastavení vaultu, např. `Personal/`): nejdou do kontextu a MCP server je nevrací. CLI agent s přímým přístupem k disku je ale přečíst může – aplikace to řekne.

## Otevřené otázky

- Jak dostat vault ke vzdálenému agentovi (pro iOS): `note62-bridge` se sync klientem (WebDAV/S3), nebo agent pracuje jen přes ACP `fs/*` metody a MCP server Note62 na telefonu (agent nemá vlastní kopii, všechno čte přes klienta)? Druhá varianta je čistší, ale funguje jen u agentů, kteří ACP `fs` opravdu používají.
- Mac App Store verze: `Process` ve sandboxu nespustí žádnou binárku mimo bundle (`process-exec*` zamítnut, ani s `inherit`), login shell tam PATH nenačte. Lokální CLI agent jde jen přes `NSUserUnixTask` a obalový skript, který uživatel povolí do `~/Library/Application Scripts/<bundle id>/`; agent pak běží mimo sandbox a přijetí v App Store review je neověřené. Základ App Store verze zůstává přímá API a vzdálené agenty. Podrobnosti: [ADR 0004](adr/0004-sandbox-agent.md).
