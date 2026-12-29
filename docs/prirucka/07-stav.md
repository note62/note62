# 07 – Stav

Stav k `main` po sloučení PR #322 (commit `acfc09ef`), otevřené PR a issue podle GitHubu ke dni vzniku této příručky. Aktuální seznam vždy na GitHubu (`gh pr list`, `gh issue list`).

## Hotovo (na `main`)

### Mac

| Oblast | Co funguje | Hlavní kód |
| --- | --- | --- |
| Vault | výběr nebo založení vaultu (volitelně struktura PARA), víc vaultů v oknech, nedávné vaulty, role složek, sledování změn na disku | `VaultKit`, `SharedUI/VaultLibrary.swift`, `Apps/Note62-macOS/WelcomeView.swift` |
| Okno | ribbon, postranní panel, karty, pravý panel (Agent, Zpětné odkazy, Osnova, Tagy, Vlastnosti, Informace), stavový pruh, paleta příkazů, rychlé otevření | `Apps/Note62-macOS/MainWindowView.swift` a sousední |
| Poznámky | vytvoření, přejmenování a přesun s přepisem odkazů a vrácením, Archivovat (přesun do složky s rolí Archiv, ⌃⌘A), přílohy (vložení, přetažení), šablony, denní poznámky | `SharedUI/VaultSession+Refactor.swift`, `+Archive`, `+Attachments`, `+Daily`, `IndexKit/Links/` |
| Editor | zvýraznění, chipy, našeptávání `[[`, `#`, `@`, `/`, `every`, klávesové příkazy, automatické ukládání, řešení změn na disku | `EditorKit` |
| Náhled | markdown-it, callouty, úkoly, pohledy, KaTeX, Mermaid, PlantUML, Graphviz, Markmap, vložení poznámek, synchronizace posunu, export HTML a PDF, tisk | `PreviewKit`, `Web/` |
| Hledání | fulltext s operátory `tag:`, `path:`, frází; sémantické hledání a OCR obrázků a PDF v zařízení | `IndexKit`, `SharedUI/SearchQuery.swift` |
| Úkoly | gramatika, pevné pohledy, bloky `tasks`, opakování, seskupení podle oblasti a projektu, notifikace s akcemi | `TasksKit`, `SharedUI/Task*.swift` |
| Pohledy | tabulka, kanban, kalendář, uložené pohledy, vizuální editor definice, bloky `view` | `ViewsKit`, `Apps/Note62-macOS/View*.swift` |
| Zamčené poznámky | zamčení poznámky a složky, Touch ID, klíč pro obnovení, automatické zamčení; nový pár klíčů hybridní postkvantový (X-Wing) na macOS 26, jinak klasický X25519 s upozorněním v Nastavení › Zabezpečení; převod stávajících klíčů zatím bez UI (#307) | `LockKit` (`LockSuite.swift`, `LockKeyUpgrade.swift`), `Apps/Note62-macOS/Lock*.swift` |
| Deníky (#1289) | složka se značkou `.note62/journals/`, seznam, nový deník, nastavení, časová osa, nový zápis, ochrana heslem s vlastní dobou zamknutí, přepínač pro agenty; úkoly zápisů zůstávají mimo přehledy | `VaultKit/Journals/`, `SharedUI/Journals/`, `Apps/Note62-macOS/JournalViews.swift` |
| Synchronizace | WebDAV a S3, rozšíření `note62d`, konflikty s oknem řešení, historie verzí, šifrování vaultu, převod účtu na šifrovaný přenos `note62d` bez konfliktů | `SyncKit`, `SharedUI/Sync/` |
| Koš | přesun poznámky a složky do koše s vrácením (⌘⌫ ve stromu, ⌘Z), vysypání po 30 dnech, prohlížeč koše s obnovou (Soubor › Koš…) | `VaultKit/TrashLedger.swift`, `SyncKit/History/VaultTrash.swift`, `Apps/Note62-macOS/ItemTrashing.swift`, `TrashViews.swift` |
| Agent | panel s historií konverzací, přímé API (Anthropic, OpenAI, Gemini, Ollama), lokální ACP agenti (jen přímá verze), zápisy agenta bez schvalování, návrhy úprav ke schválení u rychlých akcí AI | `AgentKit`, `IntelligenceKit`, `SharedUI/AgentPanelModel*.swift` |
| MCP | server MCP na `127.0.0.1` s tokenem (čtení i zápis, zápis jde vypnout), konfigurace pro klienty | `MCPKit`, `Apps/Note62-macOS/McpSettingsView.swift` |
| Vzhled | témata Note62, Papír, Vysoký kontrast, akcentní barva, volby témat, vlastní témata ze složky | `ThemeKit`, `SharedUI/AppearanceModel.swift` |
| Distribuce | Mac jen přímá verze s aktualizacemi Sparkle (notarizovaný DMG); Mac App Store se ruší, App Store zůstává jen pro iOS. Sandboxový macOS target v kódu zatím zůstává | `project.yml`, `Makefile` (`release-direct`) |

### Server a nástroje

- `note62d`: MCP (čtení i zápis s audit logem a historií), iCal kanály, WebDAV server s logem změn a oznámeními, víc vaultů v jedné instanci, vzdálení agenti ACP přes WebSocket nad pracovní kopií vaultu (rozsah tokenu `acp`, #303), tokeny s oprávněními a rozsahy, správa tokenů s otisky, metriky, omezení požadavků, šifrovaný přenos, image pro `amd64` a `arm64` s vlastní SQLite, měření paměti v CI.
- `n62`, `note62-mcp`, `gen-vault`.

### iOS a iPadOS – **rozpracováno**

Na `main` existuje základ aplikace (`Apps/Note62-iOS/`): úvodní obrazovka (vytvořit vault v dokumentech aplikace, viditelný v aplikaci Soubory, nebo otevřít složku odjinud), iPad se třemi sloupci, iPhone se spodní lištou (Poznámky, Úkoly, Hledat, Dnes), editor s lištou nad klávesnicí, náhled, hledání, úkoly, nová poznámka a složka, přejmenování, přesun a Archivovat, smazání do koše s vrácením a koš, připnutí. **Chybí:** synchronizace (#315, #312), šifrování vaultu (#304), agent a MCP (iOS cíl nemá `MCPKit` a aplikace nepoužívá AgentKit), otevření zamčených poznámek („Locked notes can be opened on the Mac for now.“, `Apps/Note62-iOS/NoteColumn.swift`), hardwarová klávesnice a víc oken na iPadu (#316, #313). Přehled zbytku fáze 5 je v #69.

## Rozpracováno (otevřené PR)

| PR | Název | Issue | Co přinese |
| --- | --- | --- | --- |
| #316 | F5-7 iPad: hardwarová klávesnice, více oken, editor vedle náhledu | #313 | iPad |
| #315 | F5-6 iOS: nastavení a běh synchronizace včetně šifrování vaultu | #312, #304 | synchronizace na iOS |
| #320 | Šifrování vaultu: volitelné sdílení klíče přes iCloud Keychain | #306 | klíč vaultu přes iCloud Keychain (výchozí vypnuto) |
| #326 | Mac editor: hledání a nahrazování v textu poznámky (⌘F) | #324 | hledání a nahrazení v poznámce |
| #331 | Mac Nastavení › Obecné: výchozí režim zobrazení a chování při spuštění | #330 | nastavení po spuštění |
| #332 | Mac pohledy: trvalá lišta Filtr / Řazení / Seskupení / Vlastnosti | #328 | lišta pohledů |
| #325 | Nálezy Codexu: komentář na řádku vlastnosti a složité klíče ve frontmatteru | – | opravy frontmatteru |
| #281 | Agent: zabezpečení zápisu u ACP agentů a úrovně Čtení / Koncepty / Zápis | #180 | rozlišení Koncepty / Zápis, zabezpečení zápisu agenta mimo schválení |
| #235 | Zamčené poznámky: šifrování příloh a žurnál přechodů | #195 | šifrované přílohy, žurnál zámků |
| #329 | note62d: zkrátit tělo DAVStore pod limit lintu | #309 | úprava kódu bez změny chování |

## Otevřená issue bez PR

| Issue | Téma |
| --- | --- |
| #311 | Šifrovaný přenos: zbývá ověření v provozu (aplikační část sloučená v #314) |
| #302 | Vzdálení ACP agenti v panelu agenta (výběr, stavy spojení); server je sloučený v #303 |
| #307 | Zamčené poznámky: hybridní postkvantové zabalení – jádro a výchozí sada sloučené v #322 (ADR 0009); Linux přes swift-crypto 4 hotový (#603); zbývá UI převodu stávajících klíčů a souborů, `n62` |
| #304 | Šifrování vaultu: iOS, potíže výpisu (`listingIssues`), převod existujících dat |
| #230, #231, #260, #261, #268, #258 | navazující práce na zamčených poznámkách (synchronizace zámků, odložené přepisy odkazů, okrajové případy) |
| #327 | konverzace agenta se při selhání zašifrování mažou bez dotazu |
| #309 | občas visící test `note62d` s pojmenovanou rourou (oprava čtení sloučená v #319) |
| #242 | nevyřízené nálezy review ze sloučených PR |
| #135, #132 | připomínky vlastníka k vzhledu a chování Macu |
| #69 | přehled zbytku fáze 5 (iOS a iPadOS) |

## Jen v návrhu (v kódu nic)

Podle číslovaných dokumentů `docs/`, ověřeno hledáním v kódu:

- **Synchronizace:** adaptér CloudKit (`docs/06`, zmíněný jen v komentářích `SyncAdapter.swift`); `note62d` jako klient jiného serveru (`docs/13`); nastavitelný limit velikosti souboru a průběh nebo pozastavení velkého nahrávání (`docs/06`); synchronizace na pozadí na iOS (`BGAppRefreshTask`).
- **Systémové integrace** (`docs/10`): rozšíření pro sdílení a web clipper, widgety, Zkratky (App Intents), Spotlight, Připomínky a Kalendář (EventKit). `Apps/` žádné rozšíření nemá a kód tyto frameworky nepoužívá.
- **Editor** (`docs/03`): barvení kódových bloků podle jazyka, sbalování sekcí, hledání v poznámce s nahrazením (⌘F; rozpracované v #326), vložení HTML jako Markdown, vložení URL nad výběrem jako odkaz.
- **Náhled a export** (`docs/04`): export „Markdown pro sdílení“, záložní PlantUML server, volba vzdálených obrázků (výchozí je vypnuto a nastavení v UI není), export na iOS.
- **Témata** (`docs/14`): editor témat, použití vlastního `preview.css` a `.note62/snippets/*.css`, `cssclasses` v náhledu, import `.note62theme` z aplikace (API v ThemeKit existuje), téma pro vault, alternativní ikona.
- **AI** (`docs/17`): přeformulování textu, hlasové poznámky a jejich přepis, kresby Apple Pencil.
- **Agent** (`docs/08`): úprava návrhu před schválením v UI (API `ProposalStore.approve(id:editedText:)` existuje), obecný OpenAI-kompatibilní poskytovatel s vlastní adresou, `session/resume`, `terminal/*` v ACP.
- **MCP** (`docs/13`): zdroje `note62://note/<cesta>`.
- **Zamčené poznámky** (`docs/16`): QR kód klíče pro obnovení, vypršení schránky u textu, hledání v odemčených poznámkách přes dočasný index, odstranění nebo zašifrování starých verzí v historii při zamčení, ověření otisku veřejného klíče.
- **Provoz `note62d`** (`docs/13`): noční snímek zálohy do S3.
- **Nápady** z `docs/19-napady.md` (sdílený vault, import, publikace) – mimo plán.
