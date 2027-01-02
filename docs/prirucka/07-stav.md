# 07 – Stav

Stav `main` k 29. 12. 2026 (commit `05cd56ab`). Stránka říká, co v kódu je a co není. Co se právě dělá, ukazuje GitHub: [otevřené PR](https://github.com/note62/note62/pulls) a [otevřená issue](https://github.com/note62/note62/issues) (`gh pr list`, `gh issue list`).

„Hotovo“ znamená, že kód je na `main`. Neznamená to, že ho někdo vyzkoušel na skutečném zařízení; co čeká na takové ověření, je v části [Neověřeno na zařízení](#neověřeno-na-zařízení).

## Hotovo (na `main`)

### Mac

| Oblast | Co funguje | Hlavní kód |
| --- | --- | --- |
| Vault | výběr nebo založení vaultu (volitelně struktura PARA), víc vaultů v oknech, nedávné vaulty, role složek, sledování změn na disku | `VaultKit`, `SharedUI/VaultLibrary.swift`, `Apps/Note62-macOS/WelcomeView.swift` |
| Okno | ribbon, postranní panel (Soubory, Oblíbené, Nedávné, Úkoly, Pohledy, Tagy), karty, pravý panel, stavový pruh, paleta příkazů, rychlé otevření | `Apps/Note62-macOS/MainWindowView.swift` a sousední |
| Okno z lišty menu | ikona v horní liště s odznakem, okno s hledáním, rychlou poznámkou, novým úkolem, úkoly na dnes, oblíbenými a nedávnými poznámkami, globální zkratky | `Apps/Note62-macOS/MenuBarController.swift`, `MenuWindowView.swift`, `SharedUI/MenuWindow*.swift` |
| Poznámky | vytvoření, přejmenování a přesun s přepisem odkazů a vrácením, Archivovat, přílohy, šablony, denní poznámky, stálé ID a odkazy `note62://` | `SharedUI/VaultSession+Refactor.swift`, `+Archive`, `+Attachments`, `+Daily`, `IndexKit/Links/` |
| Editor | zvýraznění, chipy, našeptávání `[[`, `#`, `@`, `/`, `every`, klávesové příkazy, hledání a nahrazení v poznámce (⌘F, ⌥⌘F), automatické ukládání, řešení změn na disku | `EditorKit` |
| Soubory | diagramy (Mermaid, PlantUML), CSV, JSON, YAML, XML a HTML v editoru s náhledem, soubory otevřené z Finderu | `VaultKit/DiagramFile.swift`, `DataFile.swift`, `CSVFile.swift`, `Apps/Note62-macOS/ExternalFileView.swift` |
| Náhled a export | markdown-it, callouty, úkoly, pohledy, KaTeX, Mermaid, PlantUML, Graphviz, Markmap, vložení poznámek, obrázky z internetu až po kliknutí, synchronizace posunu, export HTML, PDF a Word, tisk | `PreviewKit`, `Web/`, `SharedUI/NoteExporting.swift` |
| Hledání | fulltext s operátory `tag:`, `path:` a frází; hledání podle významu a text obrázků a PDF v zařízení | `IndexKit`, `SharedUI/SearchQuery.swift` |
| Úkoly | gramatika, pevné pohledy, bloky `tasks`, opakování, seskupení podle oblasti a projektu, notifikace s akcemi, odznak v Docku | `TasksKit`, `SharedUI/Task*.swift` |
| Návyky | poznámka s klíčem `habit`: cíl, záznam dní, stavy a statistiky, seznam, Dnes, pruh nad poznámkou a detail s přehledem a kalendářem | `TasksKit` (`Habit*.swift`), `SharedUI/Habit*.swift`, `Apps/Note62-macOS/HabitRows.swift` |
| Pohledy | tabulka, kanban, kalendář, uložené pohledy, vizuální editor definice, bloky `view` | `ViewsKit`, `Apps/Note62-macOS/View*.swift` |
| Zamčené poznámky | ochrana poznámky a celé složky včetně příloh, Touch ID, heslo, klíč pro obnovení, automatické zamčení, žurnál přechodů v synchronizaci; nový pár klíčů je hybridní postkvantový (X-Wing), heslo jde přes Argon2id | `LockKit`, `SharedUI/VaultSession+Lock*.swift`, `Apps/Note62-macOS/Lock*.swift` |
| Synchronizace | WebDAV a S3, rozšíření `note62d`, konflikty s oknem řešení, historie verzí s obnovením, šifrování vaultu, převod existujícího vaultu na šifrovaný a zpět, volitelné sdílení klíče přes iCloud Keychain | `SyncKit`, `SharedUI/Sync/` |
| Git | stav repozitáře a verze poznámky z Gitu, jen čtení | `GitKit`, `Apps/Note62-macOS/Git*.swift` |
| Koš | přesun do koše s vrácením, vysypání po 30 dnech, prohlížeč koše s obnovou | `VaultKit/TrashLedger.swift`, `Apps/Note62-macOS/ItemTrashing.swift`, `TrashViews.swift` |
| Agent | panel s historií konverzací, přímé API (Anthropic, OpenAI, Gemini, Ollama), lokální ACP agenti (jen přímá verze), vzdálení ACP agenti přes `note62d`, zápisy agenta bez schvalování, návrhy úprav ke schválení u rychlých akcí AI | `AgentKit`, `IntelligenceKit`, `SharedUI/AgentPanelModel*.swift` |
| MCP | server na `127.0.0.1` s tokenem (čtení i zápis, zápis jde vypnout), nástroje pro poznámky, úkoly, návyky, složky, přílohy, koš a verze | `MCPKit`, `Apps/Note62-macOS/McpSettingsView.swift` |
| Sdílení | položka Note62 v systémovém menu Sdílet uloží webovou adresu do WebClips | `Apps/Note62-ShareExtension`, `SharedUI/ShareClipIntake.swift` |
| Vzhled | témata Výchozí, Vysoký kontrast, Berlin, Boston, Copenhagen, Kyoto, Lisbon, Marrakesh, Prague, Reykjavik a Rio, barva akcentu, volby témat, import `.note62theme`, `preview.css` tématu, úryvky CSS vaultu, ikona v Docku | `ThemeKit`, `SharedUI/AppearanceModel.swift`, `CSSSnippets.swift` |
| Distribuce | jen přímá verze s aktualizacemi Sparkle (notarizovaný DMG). Mac App Store se ruší, sandboxový cíl `Note62-macOS` v projektu zatím zůstává | `project.yml`, `Makefile` (`release-direct`) |

### iOS a iPadOS

Aplikace `Apps/Note62-iOS` sdílí s Macem modely ze `SharedUI`, vlastní má jen obrazovky.

| Oblast | Co funguje | Hlavní kód |
| --- | --- | --- |
| Rozložení | iPhone se spodní lištou míst (jde nastavit) a položkou More na jejím konci; iPad s lištou ikon, sloupcem, poznámkou a panelem vedle ní | `PlaceBar.swift`, `MoreSheet.swift`, `TabletRail.swift`, `TabletColumns.swift` |
| Okna a klávesnice | víc oken na iPadu (Split View, Stage Manager), editor vedle náhledu, zkratky hardwarové klávesnice s nabídkou ⌘ | `SceneState.swift`, `TabletCommands.swift`, `SharedUI/TabletShortcuts.swift` |
| Vault | vault v zařízení, složka odjinud (Soubory), připojení vaultu ze serveru, role složek | `NewVaultSheet.swift`, `ConnectServerVaultSheet.swift` |
| Poznámky | editor s lištou nad klávesnicí, náhled, hledání a nahrazení v poznámce, šablony, denní poznámky, výběr víc poznámek, přetahování, přejmenování a přesun s vrácením, archiv, koš, oblíbené, tagy, odkazy a osnova, vlastnosti, historie verzí s obnovením, export HTML, PDF a Word, tisk | `VaultView.swift`, `NotesTree.swift`, `NoteColumn.swift`, `NoteExportSupport.swift` |
| Soubory | diagramy, CSV, JSON a YAML v editoru; XML, HTML, obrázky, PDF a ostatní v Quick Look | `SharedUI/PlatformAbilities.swift` |
| Rychlé zachycení | do Inboxu, úkol, fotka, sken dokumentu do PDF, hlasová poznámka s přepisem v zařízení, kresba (Apple Pencil), akce ikony na ploše | `QuickCaptureMenu.swift`, `VoiceNoteSheet.swift`, `DrawingCanvas.swift`, `HomeScreenShortcuts.swift` |
| Úkoly a návyky | pohledy, notifikace s akcemi, odznak ikony, seznam a detail návyků, nový návyk | `TasksView.swift`, `HabitList.swift`, `TaskNotificationSupport.swift` |
| Pohledy | uložené pohledy, kanban a kalendář; měnit jde jen přesunem karty nebo úkolu | `ViewScreen.swift`, `ViewBoard.swift`, `ViewCalendar.swift` |
| Synchronizace | WebDAV, S3 a `note62d`, konflikty, šifrování vaultu a jeho převod, sdílení klíče přes iCloud Keychain, odeslání změn po odchodu z aplikace, obnova na pozadí (`BGAppRefreshTask`) | `SyncSheet.swift`, `SyncSettingsView.swift`, `SyncBackgroundRefresh.swift` |
| Zamčené poznámky | Face ID nebo Touch ID, heslo, klíč pro obnovení, ochrana poznámky i složky, šifrované fotky, soubory a kresby, zamčení na pozadí, zakrytí v přepínači aplikací | `LockViews.swift`, `ProtectedNotesPage.swift`, `PrivacyCover.swift` |
| Agent | přímé API (Anthropic, OpenAI, Gemini) a vzdálení ACP agenti, historie konverzací, rychlé akce AI, návrhy úprav; bez lokálních agentů, Ollamy a serveru MCP | `AgentSheet.swift`, `SharedUI/AgentPlatformPolicy.swift` |
| Sdílení do Note62 | webová adresa, text, fotky, videa, PDF a soubory; místo, tagy a komentář | `Apps/Note62-iOS-ShareExtension`, `ShareTakeover.swift` |
| Widgety | Dnes, Návyky, Rychlá tlačítka a zamykací obrazovka; odškrtnutí úkolu a návyku přímo ve widgetu | `Apps/Note62-iOS-Widgets`, `TaskCheckTakeover.swift` ([ADR 0013](../adr/0013-widget-checking.md)) |
| Zkratky a Spotlight | záměry Nová poznámka, Přidat do Inboxu, Přidat úkol, Připsat do poznámky, Otevřít denní poznámku, Otevřít poznámku, Najít poznámky, Dnešní úkoly, Odškrtnout návyk a Nový zápis do deníku (aplikaci otevřou jen ty, které ukazují poznámku); ovládací prvky Nová poznámka a Nový úkol pro Control Center; poznámky ve Spotlightu | `Apps/Note62-Intents/`, `QuickCaptureControls.swift`, `CoreSpotlightIndexer.swift` |
| Vzhled | stejná témata jako na Macu, import tématu, ikona aplikace | `ThemeSettingsSections.swift`, `AppIconSection.swift` |

Sdílení a widgety potřebují App Group. Ve výchozím stavu je vypnutá (`NOTE62_IOS_SHARING = NO`), zapíná ji vlastník při podepisování ([11](../11-distribuce.md#sharing-to-note62-owner-once)); bez ní okno sdílení i widgety jen řeknou, co chybí.

**Proti Macu chybí:** karty, hledání podle významu, úryvky CSS, zakládání a úprava pohledů, Git a přehled odložených zámků po synchronizaci. Text příloh se na iPhonu a iPadu prohledává, jen když se to zapne v nastavení.

### Deníky

Deník je složka se značkou v `.note62/journals/` ([ADR 0015](../adr/0015-journals.md), [#1289](https://github.com/note62/note62/issues/1289)). Popis pro uživatele je v [průvodci](../pruvodce/mac.md#deníky).

| Oblast | Co funguje | Hlavní kód |
| --- | --- | --- |
| Značky | nastavení deníku, jejich synchronizace včetně `note62d`, přesun, přejmenování a koš se složkou | `VaultKit/Journals/`, `SyncKit` |
| Zámek | chráněný deník se otvírá zvlášť a zavře se sám po odchodu | `SharedUI/Journals/JournalGate.swift`, `VaultSession+JournalLock.swift`, `+JournalTiming.swift` |
| Mac | seznam, nový deník, nastavení, časová osa, nový zápis | `SharedUI/Journals/`, `Apps/Note62-macOS/JournalViews.swift` |
| iPhone a iPad | totéž, místo podle polohy a návrhy pro nový zápis (jen v aplikaci podepsané pro Journaling Suggestions, [11](../11-distribuce.md#journaling-suggestions-owner-once)) | `SharedUI/Journals/`, `Apps/Note62-iOS/Journals/` |
| Export | celý deník do jednoho PDF, chráněný jen otevřený a po potvrzení | `SharedUI/Journals/`, `PreviewKit` |
| Úkoly a agenti | úkoly zápisů nejsou v přehledech a počtech, agenti a MCP do zavřeného deníku nevidí | `VaultKit/Journals/JournalAgentAccess.swift` |

Neověřeno na skutečném zařízení: Touch ID a Face ID u zavřeného deníku.

### Server a nástroje

- `note62d`: MCP (čtení i zápis s audit logem a historií, návyky, nahrání souboru přes jednorázovou adresu), iCal kanály, WebDAV server s logem změn a oznámeními, víc vaultů v jedné instanci, vzdálení agenti ACP přes WebSocket nad pracovní kopií vaultu, tokeny s oprávněními a rozsahy, správa tokenů s otisky, metriky, omezení požadavků, šifrovaný přenos, image pro `amd64` a `arm64` s vlastní SQLite.
- `n62`, `note62-mcp`, `note62-mcp-bridge`, `gen-vault`.

## Neověřeno na zařízení

Kód je na `main`, ale tohle nejde potvrdit testy ani sestavením bez podpisu:

- **Zamykání:** Face ID, zakrytí v přepínači aplikací a zamčení spolu se zařízením ([16](../16-zamcene-poznamky.md#stav-na-iphonu-a-ipadu-f5-8)).
- **Sdílení:** Note62 v nabídce sdílení jiných aplikací, velké soubory a paměť rozšíření, schránka při zamčeném zařízení, převzetí na pozadí.
- **Widgety:** odškrtnutí, když aplikace neběží, změna o půlnoci, četnost obnovy, skrytí textu na zamčené obrazovce. Zápis rovnou do poznámky umí až iOS 27 a jen sestavení s Xcode 27.
- **Pozadí:** jak často systém pustí synchronizaci, doručení notifikací.
- **Vstup:** skener dokumentů, přepis češtiny v zařízení, Apple Pencil, fráze Siri v češtině, hardwarová klávesnice.
- **TestFlight:** archiv připraví `make archive-ios`, nahrání dělá vlastník; z repozitáře není poznat, jestli proběhlo.

## Jen v návrhu (v kódu nic)

Podle číslovaných dokumentů `docs/`, ověřeno hledáním v kódu:

- **Synchronizace** (`docs/06`, `docs/13`): adaptér CloudKit; `note62d` jako klient jiného serveru; nastavitelný limit velikosti souboru (pevně 100 MiB); průběh a pozastavení velkého nahrávání v aplikaci; synchronizace uložených pohledů a oblíbených.
- **Systémové integrace** (`docs/10`): web clipper a rozšíření Safari ([#1047](https://github.com/note62/note62/issues/1047), odloženo); widgety na Macu; ovládací prvky pro Control Center na Macu; Připomínky a Kalendář (EventKit); Handoff.
- **Editor** (`docs/03`): barvení kódových bloků podle jazyka, sbalování sekcí, vložení HTML jako Markdown, vložení URL nad výběrem jako odkaz, kalendář denních poznámek.
- **Náhled a export** (`docs/04`): export „Markdown pro sdílení“, záložní PlantUML server.
- **Přílohy** (`docs/05`): příkaz „Nepoužité přílohy“, odstranění polohy z fotek.
- **Témata** (`docs/14`): editor témat, export tématu z aplikace (API v ThemeKit existuje), `cssclasses` v náhledu, téma pro vault.
- **Pohledy** (`docs/18`): týdenní kalendář.
- **AI** (`docs/17`): přeformulování textu, vyčištění přepisu, hlasové poznámky na Macu, rozpoznání rukopisu v kresbách.
- **Agent** (`docs/08`): úprava návrhu před schválením v UI (API `ProposalStore.approve(id:editedText:)` existuje), poskytovatel s vlastní adresou kromě Ollamy, `session/resume` (`session/load` hotové je), `terminal/*` v ACP.
- **MCP** (`docs/13`): zdroje `note62://note/<cesta>`.
- **Zamčené poznámky** (`docs/16`): převod starého klasického páru klíčů v aplikaci (jádro v `LockKeyUpgrade.swift` existuje), QR kód klíče pro obnovení, vypršení schránky u zkopírovaného textu, hledání v odemčených poznámkách přes dočasný index, ověření otisku veřejného klíče.
- **Provoz `note62d`** (`docs/13`): noční snímek zálohy do S3.
- **Nápady** z `docs/19-napady.md` (sdílený vault, import, publikace) – mimo plán.
