# 02 – Komponenty

Kapitola na každý balíček v `Packages/` a každý nástroj v `Tools/`. U každého: účel, hlavní typy a veřejné rozhraní, závislosti, testy. Typy jsou anglicky tak, jak jsou v kódu. Formáty dat jsou podrobně v [03 – Data](03-data.md), kryptografie v [04 – Šifrování](04-sifrovani.md), protokoly v [05 – Komunikace](05-komunikace.md).

Testy všech balíčků používají Swift Testing (`@Test`) a spouští je `make test` nebo `swift test --package-path Packages/<Balíček>`.

## Obsah

- Jádro: [VaultKit](#vaultkit), [MarkdownKit](#markdownkit), [TasksKit](#taskskit), [LockKit](#lockkit)
- Služby: [IndexKit](#indexkit), [SyncKit](#synckit), [ViewsKit](#viewskit), [MCPKit](#mcpkit), [AgentKit](#agentkit), [IntelligenceKit](#intelligencekit), [GitKit](#gitkit)
- UI: [EditorKit](#editorkit), [PreviewKit](#previewkit), [ThemeKit](#themekit), [IconKit](#iconkit), [SharedUI](#sharedui)
- Nástroje: [note62d](#note62d), [n62](#n62), [note62-mcp](#note62-mcp), [gen-vault](#gen-vault)

---

## VaultKit

**Účel.** Souborová vrstva vaultu: otevření složky jako vaultu, procházení stromu, bezpečné čtení a zápis poznámek (atomicky, podmíněně, se zachováním BOM a konců řádků), přesuny a přejmenování, koš a obnova, role složek (PARA), denní poznámky, šablony a sledování změn. Jen Foundation a POSIX, běží na macOS, iOS i Linuxu.

**Hlavní typy** (`Packages/VaultKit/Sources/VaultKit/`):

| Typ | Popis |
| --- | --- |
| `Vault` (struct, `Sendable`) | Otevřený vault; všechny operace jsou synchronní. Otevření `open(at:ignore:)`, čtení `readNote(at:maxBytes:)`, zápis `writeNote(_:to:)`, `writeNote(_:to:ifUnchangedFrom:)`, `createFile(_:at:)` (nikdy nepřepíše), `replaceNote(_:at:ifUnchangedFrom:)`, přesun `move(from:to:)`, koš `moveToTrash(_:at:)`, `restoreFromTrash(_:to:roles:)`, `listTrash(now:)`, `deleteFromTrash(...)`, role `setFolderRole`, `applyParaTemplate(names:)`, sledování `makeWatcher(backend:)`. Konstanty `metadataFolderName = ".note62"`, `trashFolderName = ".trash"`, `lockedSuffix = ".n62lock"` (`Vault.swift`). |
| `VaultManifest`, `VaultSettings` | Obsah `.note62/vault.json` a `.note62/settings.json` ([03](03-data.md#složka-note62)). |
| `IgnoreRules` | Vestavěné vzory (`.git`, `.DS_Store`, `.trash`, `.n62tmp-*`) a vzory uživatele (`IgnoreRules.swift`). |
| `VaultNode`, `VaultTree`, `VaultIssue` | Výsledek procházení; problémy `symbolicLink`, `unreadable`, `notUTF8`, `duplicateDirectory`. |
| `VaultPath` | Normalizace cest (NFC) a „složení“ pro porovnání bez velikosti písmen (`folded`). |
| `NoteText` | Kódování textu poznámky: UTF-8, BOM, převažující konec řádku (`NoteText+Stored.swift`). |
| `OwnWrites` | Pamatuje si SHA-256 vlastních zápisů aplikace 30 s, aby se ozvěna ze sledování nebrala jako cizí změna (`OwnWrites.swift`). |
| `FolderRole`, `FolderRoles`, `ParaFolderNames` | Role `inbox`, `projects`, `areas`, `resources`, `archive`, `journal`; české a anglické názvy struktury PARA. |
| `DailyNote`, `NoteTemplate`, `NoteDates` | Denní poznámky a šablony s proměnnými `{{title}}`, `{{date}}`, `{{date:FMT}}`, `{{time}}`, `{{yesterday}}`, `{{tomorrow}}`, `{{cursor}}`. |
| `TrashEntry`, `TrashDeletion` | Položka koše a výsledek mazání ([03](03-data.md#koš-trash-a-jeho-rejstřík)). |
| `VaultWatcher`, `VaultChange` | Sledování: FSEvents (macOS), inotify (Linux), jinde dotazování po 2 s (`Watching/`). Události `changed`, `subtreeChanged`, `rescan`. |
| `VaultBookmark` | Záložka s bezpečnostním rozsahem (macOS) nebo běžná záložka (iOS). |
| `VaultError` | `invalidPath`, `notFound`, `alreadyExists`, `symbolicLink`, `notUTF8`, `fileTooLarge`, `invalidManifest`, `unsupportedFormatVersion`, `conflict`, `vaultRootChanged`, `trashUnavailable`, `noFreeName`, `io`. |

**Souběžnost.** Hodnotové typy jsou `Sendable`, sdílený stav chrání `NSLock`; mezi procesy se vylučuje přes `flock` na zámkových souborech v `.note62/`. Žádné aktory.

**Závislosti.** Žádné.

**Testy.** `Packages/VaultKit/Tests/VaultKitTests/`: atomický přesun a podmíněný zápis, koš a rejstřík, role a PARA, denní poznámky, vlastní zápisy, bezpečnost cest (symbolické odkazy, `..`), zachování BOM a CRLF, sledování (FSEvents, dotazování, zahozené události), změna kořene.

## MarkdownKit

**Účel.** Inkrementální řádkový tokenizér Markdownu pro editor a sémantický model dokumentu (`MarkdownDocument`) pro index. Podmnožina CommonMark/GFM s rozšířeními (wikiodkazy, tagy, callouty, úkoly, `@datum`, štítky, ID bloků, komentáře `%% %%`, matematika). Nikdy nehlásí chybu; frontmatter čte přes Yams.

**Hlavní typy** (`Packages/MarkdownKit/Sources/MarkdownKit/`):

| Typ | Popis |
| --- | --- |
| `MarkdownTokenizer` | `init(text)`, `replace(range, with:)` vrátí `Update` (rozsah, tokeny, `contextChanged`, `isComplete`), `continueRecompute`. Po úpravě se přeskenují jen řádky, dokud se stav bloku neustálí; výsledek se musí rovnat novému parsování. |
| `Token`, `TokenKind` | Asi 50 druhů tokenů (`Token.swift`). |
| `MarkdownDocument` | `text`, `tokens`, `frontmatter`, `headings`, `links`, `tags`, `blockIDs`, `callouts`, `comments`, `codeBlocks`, `mathBlocks`, `taskLines`. |
| `Link`, `Tag`, `Heading`, `Callout`, `CodeBlock`, `BlockID`, `TaskLine`, `SourceSpan` | Prvky modelu (`DocumentModel.swift`). |
| `Frontmatter`, `FrontmatterValue` | YAML frontmatter s typovanými hodnotami, limity 512 KiB, hloubka 32, 20 000 uzlů (`Frontmatter.swift`). |

Podporovaná syntaxe je v [03 – Data](03-data.md#formát-poznámky).

**Závislosti.** Yams `from: 6.0.0`.

**Testy.** `Packages/MarkdownKit/Tests/MarkdownKitTests/`: bloky, kontejnery, inline prvky, odkazy, frontmatter, inkrementalita. Shoda se specifikací CommonMark 0.31.2 a GFM 0.29 (`SpecConformanceTests`) a rozdílové testy proti markdown-it (`MarkdownItDifferentialTests`) se seznamem známých rozdílů (`ConformanceKnownDifferences.swift`); vstupy jsou v `Fixtures/Conformance`.

## TasksKit

**Účel.** Čistá gramatika úkolů bez závislostí: parsování a úprava řádků úkolů, hledání úkolů v poznámce (stejná podmnožina bloků jako MarkdownKit), dokončení opakovaných úkolů, pevné pohledy a bloky `tasks`, seskupení podle oblasti a projektu, plán připomínek a export iCal. Na MarkdownKit nezávisí, aby šel použít i v rozšířeních a na Linuxu.

**Hlavní typy** (`Packages/TasksKit/Sources/TasksKit/`):

| Typ | Popis |
| --- | --- |
| `TaskItem` | `parse(line:)`, `parseAll(in:)`, `edit(in:line:_:)`, `completeRecurring(in:line:today:)`, nastavovače `setState`, `setDue`, `setPriority`, `setRecurrence`, `setDone`. |
| `TaskState`, `TaskDue`, `TaskDate`, `TaskTime`, `TaskPriority`, `TaskRecurrence` | Hodnoty úkolu (`TaskValues.swift`, `TaskCalendar.swift`). |
| `TaskView`, `TaskViewContext`, `TaskQuery`, `TaskQueryBlock` | Pevné pohledy (`today`, `overdue`, `upcoming`, `in-progress`, `no-date`, `tag`, `done`) a kódové bloky `tasks` (`TaskViews.swift`, `TaskQueryParser.swift`). |
| `TaskAreaResolver`, `TaskGrouping` | Seskupení podle oblasti a projektu (rolí složek a `task_area` ve frontmatteru, `TaskAreas.swift`). |
| `TaskReminderPlanner`, `TaskReminderAction` | Plán notifikací (výchozí čas 08:00) a akce Hotovo / Odložit / Zítra. |
| `ICalExport`, `ICalConfiguration` | Export do iCal (`VEVENT` nebo `VTODO`), používá `note62d`. |

Gramatika je v [03 – Data](03-data.md#úkoly).

**Závislosti.** Žádné.

**Testy.** `Packages/TasksKit/Tests/TasksKitTests/`: gramatika, opakování, pohledy, bloky `tasks`, oblasti, připomínky (i přechody letního času), iCal.

## LockKit

**Účel.** Formát a kryptografie zamčených poznámek (`.n62lock`): šifrování souboru, klíčový pár vaultu, zabalení soukromého klíče heslem a klíčem pro obnovení, uložení klíčů ve `.note62/`, zamčené složky. Nemá UI ani Keychain; ty dodává aplikace přes protokoly.

**Hlavní typy** (`Packages/LockKit/Sources/LockKit/`):

| Typ | Popis |
| --- | --- |
| `LockedFile` | Formát `.n62lock`: `encrypt`, `decrypt`, přebalení klíče bez přešifrování obsahu (`LockFormat.swift`). |
| `LockKeyFile`, `LockKeyStorage`, `LockedIndex` | Soubor klíče `.note62/lock-keys/<kid>.json` a `.note62/locked.json` (`LockKeys.swift`, `LockStorage.swift`). |
| `LockSession`, `UnlockedKey` | Odemčená relace: soukromý klíč v paměti, dešifrování a šifrování souborů (`LockSession.swift`). |
| `KDFParameters`, `LockPolicy` | Argon2id (64 MiB, 3 průchody, 1 lane; vendorovaný C target `CArgon2`, veřejné `Argon2id.swift`, sdílené se `SyncKit`), PBKDF2 se nečte; meze v `LockPolicy` (`LockKeys.swift`, `LockSupport.swift`, ADR 0012). |
| `RecoveryKey` | Klíč pro obnovení: 24 slov BIP-39 (`RecoveryKey.swift`, `BIP39WordList.swift`). Používá ho i šifrování vaultu v SyncKit. |
| `LockKeySuite`, `HybridBackend`, `LockKeyWrap` | Sada zabalení klíčů: klasická X25519 nebo hybridní X-Wing (ML-KEM-768 + X25519, jen CryptoKit od macOS / iOS 26), `preferredForNewPairs` (`LockSuite.swift`, ADR 0009). |
| `LockKeyFile.Upgrade` | Převod klasického páru na hybridní v pořadí bezpečném proti přerušení (`LockKeyUpgrade.swift`); zatím ho nic nevolá. |
| `LockJournalRecord`, `LockJournalAcks` | Žurnál přechodů zámku `.note62/lock-journal/` (`LockJournal.swift`, [03](03-data.md#žurnál-zámků)). |
| `LockedAttachment` | Názvy a limit (50 MB) šifrovaných příloh `<název>.n62lock` (`LockedAttachment.swift`). |
| `LockedFolderStorage` | Značky zamčených složek `.note62/locked-folders/<id>.json` (`LockedFolders.swift`). |
| `LockDeviceKeyStore`, `LockBiometricAuthenticator`, `LockRandom` | Protokoly pro Keychain, biometrii a zdroj náhody; implementace pro Mac i iOS je `Packages/SharedUI/Sources/SharedUI/DeviceLockServices.swift`. |
| `LockPublicKey` | Veřejný klíč a jeho otisk. |
| `LockError` | Typované chyby; nikdy nevrátí částečný otevřený text. |

Podrobnosti v [04 – Šifrování](04-sifrovani.md#zamčené-poznámky). Balíček má vlastní `Packages/LockKit/README.md` s popisem formátu.

**Závislosti.** swift-crypto `4.0.0..<5.0.0` (`Crypto`).

**Testy.** `Packages/LockKit/Tests/LockKitTests/`: formát kontejneru, klíče, úložiště, zamčené složky, validace vstupů a testovací vektory (`VectorTests`), hybridní sada, kompatibilita a převod (`Hybrid*Tests`).

## IndexKit

**Účel.** Index vaultu v SQLite (GRDB, FTS5) jako mezipaměť, kterou jde kdykoli přestavět ze souborů. Obsahuje poznámky, aliasy, nadpisy, odkazy a zpětné odkazy, tagy, úkoly se stabilní identitou, přílohy, problémy, fulltext, sémantické úseky a vektory a text příloh (OCR, PDF). Umí přejmenování a přesun s přepisem odkazů (`LinkRefactor`).

**Hlavní typy** (`Packages/IndexKit/Sources/IndexKit/`):

| Typ | Popis |
| --- | --- |
| `VaultIndex` (final class, `Sendable`) | Čtení: `open(vault:directory:mode:)`, `defaultDirectory(for:)`, `search(_:limit:offset:folder:prefixLast:allow:)`, `hybridSearch(...)`, `backlinks(to:)`, `links(fromNote:)`, `unresolvedLinks`, `tags()`, `notes(taggedWith:includeSubtags:)`, `tasks(_:context:)`, `taskCounts`, `issues()`, `stats()`, `erase()`, `scrub()` (`VaultIndex.swift`, `VaultIndex+Queries.swift`). |
| `VaultIndexer` (actor) | Jediný zapisovatel, jeden na vault a proces: `sync(deep:)`, `apply([VaultChange])`, `follow(stream, onReport:)`, `recordMove(from:to:)`, `recordRewrites`, `expect([TaskIdentityHint])` (`VaultIndexer.swift`). Dávky po 200 poznámkách, souběžně až min(jádra, 8). |
| `IndexEnricher` (actor) | Na pozadí počítá vektory úseků a text příloh (`Semantic/IndexEnricher.swift`). |
| `SystemTextEmbedder`, `SystemAttachmentTextExtractor` | `NLContextualEmbedding` pro latinku; Vision (OCR) a PDFKit (`Semantic/`). Jen na Applu. |
| `LinkRefactor` | `planRename`, `planMove` → `LinkChangePlan`, `apply` → `LinkChangeReceipt`, `undo` (`Links/`). |
| `LinkResolver` | Pravidla rozlišení odkazů ([03](03-data.md#rozlišení-odkazů)). |
| Modely | `IndexedNote`, `IndexedLink`, `Backlink`, `IndexedTask`, `IndexedAttachment`, `SearchHit`, `SearchMode` (`hybrid`, `exact`, `semantic`), `IndexIssue`, `IndexError` (`unavailable`, `corrupted`, `missingCapability`, `database`). |

Schéma databáze je v [03 – Data](03-data.md#index).

**Závislosti.** VaultKit, MarkdownKit, TasksKit; GRDB `7.0.0..<8.0.0`; swift-crypto (SHA-256).

**Testy.** `Packages/IndexKit/Tests/IndexKitTests/`: inkrementální synchronizace indexu, rozlišení odkazů, `LinkRefactor`, identita úkolů (i vlastnostní testy), shoda úkolů s editorem, úryvky dlouhých poznámek, poškozená databáze, `scrub`, sémantické hledání, dělení na úseky, text příloh.

## SyncKit

**Účel.** Synchronizační engine: porovná místní soubory, vzdálené soubory a uloženou „základní“ verzi každé cesty a rozhodnutí provede přes vyměnitelné adaptéry (WebDAV, S3). Dále historie verzí, pomocník pro koš vaultu a šifrování vaultu na straně klienta.

**Hlavní typy** (`Packages/SyncKit/Sources/SyncKit/`):

| Typ | Popis |
| --- | --- |
| `SyncEngine` (actor) | `sync() async throws -> SyncReport`; konflikty `conflicts(includeResolved:)`, `detail(of:)`, `resolve(_:with:)` (`keepMine`, `keepRemote`, `keepBoth`, `custom(Data)`), `undoResolution(of:)` (`SyncEngine*.swift`). |
| `SyncAdapter` (protokol) | `identifier`, `capabilities`, `list(since:)`, `stat`, `read`, `write(_:data:condition:)`, `move(from:to:)`, `delete(_:ifVersion:)` (`SyncAdapter.swift`). |
| `SyncCapabilities` | `conditionalWrite`, `changeToken`, `folderVersions`, `serverSideMove`, `contentHash`. |
| `decideSync` | Rozhodovací tabulka třícestného porovnání (`DecisionTable.swift`). |
| `Diff3` | Řádkové třícestné sloučení textu (`Diff3.swift`). |
| `FileSyncStateStorage`, `SyncState` | Stav synchronizace na disku ([03](03-data.md#stav-synchronizace)). |
| `WebDAVAdapter`, `WebDAVServerProfile`, `ChangeNotifier` | WebDAV a rozšíření `note62d` (`WebDAV/`). |
| `S3Adapter`, `S3Configuration`, `SigV4` | S3 s vlastním podpisem SigV4 (`S3/`). |
| `StoredVersionHistory`, `VersionRestorer` | Místní historie verzí (`History/`). |
| `VaultTrash` | Procházení a vysypání koše po 30 dnech (`History/VaultTrash.swift`). |
| `EncryptedSyncAdapter`, `VaultEncryption`, `VaultHeader`, `VaultKey`, `VaultCrypto`, `VaultTransportCipher` | Šifrování vaultu (ADR 0007) a jeho použití v `note62d` (ADR 0008) (`Encryption/`). |
| `InMemorySyncAdapter`, `FaultInjectingAdapter` | Testovací dvojníci, veřejně ve `Sources/SyncKit/Testing/`. |

CloudKit ani adaptér na místní složku neexistují.

**Závislosti.** VaultKit, LockKit (`RecoveryKey`, náhoda), swift-crypto (`Crypto`, `_CryptoExtras`).

**Testy.** `Packages/SyncKit/Tests/SyncKitTests/`: rozhodovací tabulka, Diff3, engine (souběhy, změny typu, rozsah, ignorované cesty), konflikty, fuzz se 2–3 zařízeními (`SYNCKIT_FUZZ_*`), WebDAV proti serveru v procesu i skutečným serverům (`SYNCKIT_WEBDAV_URL`), S3 proti serveru v procesu, který přepočítává podpis, i proti Garage (`SYNCKIT_S3_*`), vektory SigV4 od AWS, historie, koš, šifrování (vektory v `Vectors/`).

## ViewsKit

**Účel.** Engine pohledů nezávislý na UI: tabulka, kanban a kalendář nad indexem a zápis úprav zpět do Markdownu (frontmatter nebo řádek úkolu). SwiftUI pohledy nemá; ty jsou v `Apps/Note62-macOS/View*View.swift`.

**Hlavní typy** (`Packages/ViewsKit/Sources/ViewsKit/`):

| Typ | Popis |
| --- | --- |
| `ViewDefinition`, `ViewDefinitionParser`, `ViewFilterParser` | Textová definice pohledu (`type`, `source`, `subfolders`, `filter`, `sort`, `limit`, `columns`, `group`, `totals`, `items`, `by`, `lanes`, `wip`, `daily`). |
| `ViewEngine` | `evaluate(_:calendarRange:)` → `TableResult`, `KanbanBoard`, `CalendarModel`. |
| `ViewEditor`, `FrontmatterEditor`, `TaskLineEditor` | Minimální úprava frontmatteru nebo řádku úkolu po přetažení karty nebo úpravě buňky. |
| `ViewBlock` | Kódové bloky `view` v poznámce. |
| `SavedView`, `SavedViewStore` | Uložené pohledy `.note62/views/<název>.json` ([03](03-data.md#složka-note62)). |

**Závislosti.** VaultKit, MarkdownKit, IndexKit, TasksKit.

**Testy.** `Packages/ViewsKit/Tests/ViewsKitTests/`: definice a filtry, tabulka, kanban, kalendář, úpravy frontmatteru (zlaté soubory `Golden/*.input.md` / `*.expected.md`), úpravy úkolů, uložené pohledy, převod definice tam a zpět.

## MCPKit

**Účel.** Jádro protokolu MCP a nástroje nad vaultem; smyčkový HTTP server pro aplikaci na Macu. UI nemá.

**Hlavní typy** (`Packages/MCPKit/Sources/MCPKit/`):

| Typ | Popis |
| --- | --- |
| `MCPServer` (actor) | JSON-RPC 2.0: `initialize`, `ping`, `server/discover`, `tools/list`, `tools/call`, `notifications/cancelled` (`MCPServer.swift`). |
| `MCPVersion` | Moderní revize `2026-07-28` (bezstavová) a starší `2025-11-25`, `2025-06-18` (`Protocol.swift`). |
| `MCPTool`, `ToolArguments`, `ToolOutput` | Definice nástroje (`Tool.swift`). |
| `readOnlyNoteTools(_:)`, `noteWriteTools(_:actor:)` | Sady nástrojů pro čtení a zápis ([05](05-komunikace.md#mcp)). |
| `NoteAccess`, `NoteToolsConfiguration` | Co nástroj smí vidět (bez `.note62/`, koše, vyloučených složek a obsahu zamčených poznámek). |
| `NoteWriter`, `WritePolicy`, `WriteGuard`, `WriteActor` | Zápisová cesta: audit, historie, podmíněný zápis, režim jen návrhů (`NoteWriter.swift`, `NoteWriteSupport.swift`). |
| `StdioTransport`, `MCPHTTPEndpoint`, `LoopbackHTTPListener`, `LocalMCPServer` | Transporty: stdio a Streamable HTTP (jen `POST`, bez SSE). |
| `MCPToken`, `KeychainMCPTokenStore` | Token serveru v aplikaci (Keychain `com.note62.mcp`). |
| `keepIndexFresh` | Pro dlouho běžící hostitele: `indexer.sync()` každých 5 s (`IndexRefresh.swift`). |

**Závislosti.** VaultKit, IndexKit, TasksKit.

**Testy.** `Packages/MCPKit/Tests/MCPKitTests/`: protokol, stdio, HTTP (Host, Origin, token, relace), nástroje pro čtení, sémantické hledání, zápisové nástroje a jejich zabezpečení, věrnost bajtů, zamčený obsah.

## AgentKit

**Účel.** Agentní smyčka nad přímým API poskytovatelů modelů a její nástroje, návrhy úprav ke schválení a klient protokolu ACP (lokální agent přes stdio a klient vzdáleného agenta přes WebSocket).

**Hlavní typy** (`Packages/AgentKit/Sources/AgentKit/`):

| Typ | Popis |
| --- | --- |
| `AgentSession` (actor) | Smyčka s nástroji: limity `maxToolRounds` 12, kontext 400 000 znaků, výstup 4096 tokenů (`AgentSession.swift`). |
| `vaultTools()` | Nástroje přímého API: `read_note`, `search_notes`, `list_tasks`, `propose_edit`, `create_note` (`Tools.swift`). |
| `EditProposal`, `ProposalStore` | Návrh úpravy a jeho schválení podmíněným zápisem; při souběžné změně výsledek `conflicted` (`EditProposal.swift`). |
| `AgentProvider`, `ProviderKind`, `ProviderCatalog` | Poskytovatelé `anthropic`, `openai`, `gemini`, `ollama` (`ProviderCatalog.swift`, `ClaudeProvider.swift`, `OpenAICompatibleProvider.swift`, `GeminiProvider.swift`). |
| `SecretStore`, `KeychainSecretStore` | Klíče API v Keychainu (služba `com.note62.agent`). |
| `ACPClient`, `ACPConnection`, `PipeTransport` | Klient ACP verze 1 (`ACP/`). |
| `ACPAgentProcess`, `ACPAgentCommand` | Spuštění lokálního agenta jako procesu (jen macOS, ne v sandboxu). |
| `ACPRemoteEndpoint`, `ACPRemoteLink`, `ACPRemoteProbe` | Klient vzdáleného agenta přes `wss://` (`ACP/Remote/`). Používá ho panel agenta na Macu i iOS (`SharedUI/AgentPanelModel+Remote.swift`). |

**Závislosti.** VaultKit, IndexKit, TasksKit.

**Testy.** `Packages/AgentKit/Tests/AgentKitTests/`: ACP (klient, spojení, souborový systém, spuštění, `session/load`, transport), vzdálené ACP (endpoint, spojení, souběhy), poskytovatelé (Claude, OpenAI-kompatibilní, Gemini), smyčka, nástroje, návrhy, úroveň úsilí, systémový prompt.

## IntelligenceKit

**Účel.** Rychlé akce AI nad poznámkou přes poskytovatele z nastavení agenta (model Apple Intelligence v zařízení byl odstraněn v #823).

**Hlavní typy** (`Packages/IntelligenceKit/Sources/IntelligenceKit/`):

| Typ | Popis |
| --- | --- |
| `QuickAction`, `QuickActionRunner` | Akce `summarize`, `translate`, `fixSpelling`, `convertToTasks`, `explain`, `suggestTags`, `suggestTitle`. Odpoví poskytovatel z nastavení (bez něj chyba `noProvider`, vstup do 100 000 znaků). Výsledek je vždy návrh úpravy ke schválení (kromě návrhu názvu). |
| `GeneratedTasks` | Validace úkolů z textové odpovědi (nejvýš 50, text do 300 znaků). |
| `NoteSuggestions`, `NoteTagEditor` | Validace navržených tagů a názvu, minimální úprava frontmatteru. |

Sémantické hledání a OCR nejsou tady, ale v IndexKit.

**Závislosti.** AgentKit, MarkdownKit, TasksKit.

**Testy.** `Packages/IntelligenceKit/Tests/IntelligenceKitTests/`: `QuickActionTests`, `SuggestionTests` (proti skriptovanému poskytovateli).

## GitKit

**Účel.** Čtení stavu Git repozitáře vaultu, jen macOS a jen čtení: větev, stav souborů, historie poznámky a obsah verze (`GitStateReading`, `GitRepositoryLocating`, implementace `LibGit2Repository`, model `GitStateModel`). UI je v `Apps/Note62-macOS/Git*.swift`.

**Závislosti.** libgit2, sestavená příkazem `make libgit2` (`Packages/GitKit/README.md`).

**Testy.** `Packages/GitKit/Tests/GitKitTests/`.

## EditorKit

**Účel.** Editor zdrojového Markdownu: inkrementální zvýraznění syntaxe a „chipy“ (tag, datum, štítek), klávesové příkazy jako čisté funkce, našeptávání (odkazy, tagy, opakování, menu `/`, výběr data) a model relace pro automatické ukládání a konflikty s diskem. Soubory sám nezapisuje.

**Hlavní typy** (`Packages/EditorKit/Sources/EditorKit/`):

| Typ | Popis |
| --- | --- |
| `EditorSession` (`@MainActor`) | Model jedné otevřené poznámky: `open(text:)`, `flush()`, `didSave`, `externalChange(_:)`, `resolveConflict(_:)`, `toggleTask(atLine:)`, `reveal(line:)`; události `dirtyChanged`, `saveRequested`, `externalChangeMerged`, `conflictDetected`. Automatické uložení po 1 s, nejpozději po 10 s (`Session/EditorSession.swift`). |
| `EditorView`, `EditorConfiguration` | `NSViewRepresentable` / `UIViewRepresentable` nad `NSTextView` / `UITextView` na TextKit 2 (`Platform/`). |
| `EditorCommands`, `EditorKeyMap` | Příkazy a jejich klávesy (`Logic/EditorKeyMap.swift`); tabulka je v [průvodci](../pruvodce/zkratky.md#editor). |
| `LinkCompletion`, `TokenCompletion`, `SlashMenu`, `DatePicking` | Našeptávání `[[`, `#`, `every`, `/`, `@` (`Logic/`). |
| `SyntaxModel`, `StylePlanner`, `HighlightController` | Zvýraznění: na začátku prvních 20 000 jednotek UTF-16 najednou, zbytek po 6 ms dávkách na hlavním vlákně (`Highlight/`, `Platform/HighlightController.swift`). |

Kódové bloky se podle jazyka nebarví. Našeptávání má seznam na macOS (`CompletionPopup+macOS.swift`) i na iOS (`SuggestionPanel+iOS.swift`); na iOS je navíc lišta nad klávesnicí (`AccessoryBar`).

**Závislosti.** MarkdownKit, TasksKit, ThemeKit (jen macOS a iOS).

**Testy.** `Packages/EditorKit/Tests/EditorKitTests/`: příkazy, našeptávání, data a opakování, zvýraznění, stavový automat relace a pořadí událostí, lišta iOS, výkon nad poznámkou o 1 MB.

## PreviewKit

**Účel.** Vykreslený náhled poznámky ve `WKWebView` s přibalenou JS aplikací a export do HTML, PDF a tisk. Swift řeší odkazy, bloky úkolů a pohledů a most se stránkou; vykresluje JS.

**Hlavní typy** (`Packages/PreviewKit/Sources/PreviewKit/`):

| Typ | Popis |
| --- | --- |
| `PreviewController` (`@MainActor`) | `setDocument(text:notePath:)` (s prodlevou 150 ms), `renderNow`, `scroll(toLine:)`, `firstVisibleLine()`, `setTheme`. Nad 2048 znaků posílá rozdíl (`TextPatch`) místo celého textu. Neperzistentní úložiště dat webu. |
| `PreviewControllerDelegate` | Zpětná volání ze stránky: přepnutí úkolu, otevření poznámky nebo URL, úprava řádku, posun. |
| `PreviewSchemeHandler` | Schéma `note62://app/…` (bundle) a `note62://vault/…` (soubory vaultu), přísná CSP; vzdálené obrázky ve výchozím stavu vypnuté (`allowsRemoteImages = false`). |
| `BridgeMessage` | Ověřené zprávy ze stránky. |
| `PreviewExporter` | HTML bez skriptů, PDF, Word (`Docx/`) a tisk na macOS i iOS (`PreviewExport.swift`, `PreviewExporter+UIKit.swift`). |

JS strana (`Web/src/`): markdown-it s pluginy pro wikiodkazy, tagy, callouty, úkoly, pohledy, štítky a ID bloků, KaTeX, Mermaid, PlantUML, Graphviz a Markmap (načtené až při potřebě, vykreslené v prohlížeči), DOMPurify a morphdom.

**Závislosti.** Žádné Swift balíčky; prostředky `Resources/web/` z `Web/`.

**Testy.** `Packages/PreviewKit/Tests/PreviewKitTests/`: most a zprávy, schéma, stránka v testovacím postroji, inkrementální vykreslení, přepnutí poznámky, export, zotavení po pádu procesu webu. JS má vlastní testy `Web/test/*.test.js` (vitest).

## ThemeKit

**Účel.** Témata vzhledu: načtení a validace `theme.json`, výpočet výrazů tokenů (odkazy, míchání v OKLCH, průhlednost), nativní barvy a CSS proměnné náhledu (`--n62-*`), kontrola kontrastu, balíček `.note62theme` (zip).

**Hlavní typy** (`Packages/ThemeKit/Sources/ThemeKit/`):

| Typ | Popis |
| --- | --- |
| `Theme`, `ColorToken`, `TokenExpression`, `ThemeOption` | Model tématu a jeho voleb (`Theme.swift`, `Tokens.swift`, `ThemeOption.swift`). |
| `ThemeParser`, `TokenResolver`, `ThemeCSS` | Parsování, výpočet tokenů, CSS. |
| `ThemeLoader`, `LoadedTheme` | Načtení složky `<id>/theme.json` (+ volitelně `preview.css`, max. 512 KiB), bez symbolických odkazů. |
| `ThemePackage` | Import a export `.note62theme` (max. 1 MiB, 8 položek). Import je v aplikaci (`SharedUI/ThemeInstaller.swift`), export zatím UI nemá. |
| `Theme.builtIn` | Vestavěná témata Výchozí (`note62`), Vysoký kontrast, Berlin (`studio`), Boston (`boston`), Copenhagen (`copenhagen`), Kyoto (`paper`), Lisbon (`ocean`), Marrakesh (`marrakesh`), Prague (`prague`), Reykjavik (`reykjavik`) a Rio (`rio`) (`BuiltInThemes.swift`). |

Vlastní `preview.css` tématu použije náhled (`SharedUI/AppearanceModel.swift`, `PreviewHost.swift`).

**Závislosti.** ZIPFoundation `upToNextMinor(from: 0.9.21)`.

**Testy.** `Packages/ThemeKit/Tests/ThemeKitTests/`: vestavěná témata, barvy, lokalizace, CSS se snímky (`Snapshots/*.css`), fuzz parseru, načítání, balíčky, validace.

## IconKit

**Účel.** Jediný zdroj ikon aplikace: výčet `AppIcon` (Lucide, [ADR 0011](../adr/0011-ikony-lucide.md)) a pohled `AppIconView` v produktu `IconKitUI`.

**Závislosti.** Žádné.

**Testy.** `Packages/IconKit/Tests/`.

## SharedUI

**Účel.** Sdílené modely obrazovek a služby obou aplikací (hlavně `@Observable` modely). Spojuje balíčky dohromady: otevřený vault, strom, karty, editor a náhled, hledání, úkoly, pohledy, zámky, koš, synchronizace, agenti, MCP, vzhled. Ze SwiftUI pohledů je tu `NoteWorkspace` a menší části společné oběma aplikacím.

**Oblasti** (`Packages/SharedUI/Sources/SharedUI/`):

| Oblast | Soubory |
| --- | --- |
| Aplikace a seznam vaultů | `AppModel.swift`, `VaultLibrary.swift` (záložky, nedávné vaulty), `ActiveVaultPolicy.swift` |
| Relace vaultu | `VaultSession.swift` a rozšíření `+Items`, `+Scan`, `+Index`, `+Tabs`, `+Links`, `+Backlinks`, `+Refactor`, `+Daily`, `+Attachments`, `+Conflicts`, `+Changes`, `+NoteLoading`, `+Task*`, `+ViewBlocks`, `+Views`, `+Locks`, `+Trash` |
| Otevřená poznámka | `OpenNote.swift` (EditorSession + zápisy VaultKit, sloučení přes `Diff3`), `NoteWorkspace.swift`, `PreviewHost.swift`, `ViewMode.swift`, `Attachments.swift`, `OutlineModel.swift`, `NavigationHistory.swift` |
| Hledání a paleta | `VaultSearchModel.swift`, `SearchQuery.swift` (`tag:`, `path:`, fráze), `QuickOpenModel.swift`, `CommandPaletteModel.swift`, `FuzzyMatcher.swift` |
| Úkoly | `TaskViewModel.swift`, `TaskNotificationService.swift` a související |
| Pohledy | `ViewPanelModel.swift`, `ViewQueryEditorModel.swift` |
| Zámky | `VaultLockModel.swift` (`LockServices`, `KeySetupLock`), `VaultSession+Locks.swift` |
| Koš | `TrashModel.swift`, `VaultSession+Trash.swift` |
| Synchronizace | `Sync/` (`SyncService`, `SyncAccount`, `SyncBackend`, `SyncEncryption`, `KeychainSyncCredentialStore`, `ConflictsModel`, `SyncSettingsModel`) |
| Agent | `AgentPanelModel*.swift`, `AgentHistory/`, `AgentSettings*.swift`, `ACP*.swift`, `RemoteAgent*.swift` |
| MCP | `McpServerModel.swift` |
| Vzhled | `AppearanceModel.swift`, `ThemePalette.swift` |
| Ostatní | `UpdaterPolicy.swift` (rozhodování Sparkle), `IndexState.swift`, `WorkspaceState.swift`, `AppStrings.swift` |

Co SharedUI ukládá (UserDefaults, soubory mimo vault, Keychain) je v [03 – Data](03-data.md#data-mimo-vault).

**Závislosti.** Všechny ostatní balíčky kromě GitKit.

**Testy.** `Packages/SharedUI/Tests/SharedUITests/`: panel a historie agenta, synchronizace (služba, konflikty, šifrování), zamčené poznámky (i únik do indexu, MCP a agenta), otevřená poznámka (podmíněné ukládání, vlastní zápisy, cizí změny, věrnost bajtů, CRLF), úkoly a notifikace, pohledy, karty, hledání, koš, refaktoring, vzhled, politika aktualizací.

---

## note62d

**Účel.** Server bez GUI nad jedním nebo více vaulty: MCP přes Streamable HTTP (nástroje pro čtení i zápis s tokeny a oprávněními), iCal kanály úkolů, WebDAV server pro synchronizaci aplikace s rozšířením „změny od kurzoru“ a oznámeními přes WebSocket, režim šifrovaného přenosu (ADR 0008), vzdálení agenti ACP přes WebSocket nad pracovní kopií vaultu, metriky Prometheus, omezení počtu požadavků. TLS nedělá, patří za reverzní proxy.

**Struktura** (`Tools/note62d/Sources/`):

| Oblast | Soubory v `Note62dKit/` |
| --- | --- |
| Směrování | `NoteServer.swift`, `NoteServer+Operations.swift`, `NoteServer+Notify.swift`, `NoteServer+Isolation.swift` |
| Vault | `VaultService.swift` (index, sledování, nástroje MCP) |
| WebDAV | `DAVEndpoint.swift`, `DAVEndpoint+Encrypted.swift`, `DAVStore*.swift`, `ChangeLog.swift`, `NotifyEndpoint.swift`, `IgnoredPathsMonitor.swift` |
| MCP, iCal | `MCPEndpoint.swift`, `CalendarEndpoint.swift` |
| Zápisy agentů | `AgentWrites.swift` (historie verzí, zámky), `AuditLog.swift` |
| Přihlášení a limity | `Authentication.swift`, `SecretDigest.swift`, `TokenStore.swift`, `RateLimit.swift`, `Metrics.swift` |
| Konfigurace | `ServerConfiguration*.swift`, `TOML.swift` |
| Vzdálení agenti ACP | `NoteServer+ACP.swift`, `ACPConfiguration.swift`, `ACPHost.swift`, `ACPRelay.swift`, `ACPSession.swift`, `ACPWorkingCopy*.swift`, `ACPWriteBack.swift` |
| Šifrovaný přenos | `TransportEncryption.swift`, `TransportGuards.swift`, `TransportLimits.swift`, `EncryptionCommands.swift` |
| Ostatní | `SQLiteCapabilities.swift`, `WatchLimit.swift`, `SecretFile.swift` |

Spustitelný soubor `Sources/note62d/main.swift` obsahuje příkazy:

```
note62d [--config <soubor>]
note62d --check-sqlite | --version | --help
note62d history <cesta> [--vault <název>]
note62d restore <cesta> [--version <id>] [--vault <název>]
note62d tokens list | add <název> [--permission read|write|propose] [--vault <název>]... [--scope mcp|dav|acp]... | revoke <název>
note62d encryption init|password [--password-file <soubor>] [--vault <název>]
note62d encryption status|disable [--vault <název>]
```

Konfigurační soubor: `--config`, jinak `$NOTE62D_CONFIG`, jinak `./note62d.toml`. Verze `NoteServer.version = "0.1.0"`. Konfigurace pole po poli je v [03 – Data](03-data.md#konfigurace-note62d), HTTP rozhraní v [05 – Komunikace](05-komunikace.md#http-rozhraní-note62d), provoz v [průvodci](../pruvodce/note62d.md).

**Balení.** `Tools/note62d/Dockerfile` (třístupňový: vlastní SQLite 3.55.0 z `sqlite/sqlite.env`, build v `swift:6.2-noble` se statickou knihovnou Swiftu, běh v `ubuntu:24.04` pod uživatelem `ubuntu`, svazky `/data/vault`, `/data/index`, `/data/state`, port 8062, `HEALTHCHECK` přes `docker-healthcheck.sh`), `note62d@.service` (šablona systemd se zpevněním), `note62d.example.toml`.

**Závislosti.** Hummingbird 2, hummingbird-websocket 2, GRDB 7, MCPKit, VaultKit, IndexKit, TasksKit, SyncKit.

**Testy.** `Tools/note62d/Tests/Note62dKitTests/`: server a konfigurace (TOML), více vaultů, WebDAV (bezpečnost, úložiště), log změn a oznámení, synchronizace klienta SyncKit proti serveru, iCal, zápisy agentů a jejich zabezpečení, limity, monitoring, šifrovaný přenos (příkazy, značka, server, synchronizace), vzdálení agenti ACP (konfigurace, spojení, pracovní kopie, procesy, zápis zpět a konflikty), schopnosti SQLite.

## n62

**Účel.** Nástroj pro příkazovou řádku nad vaultem (`Tools/n62/Sources/N62CLI/`, popis a schéma JSON výstupu v `Tools/n62/README.md`).

| Příkaz | Co dělá |
| --- | --- |
| `n62 index <vault> [--deep] [--rebuild] [--check]` | aktualizuje nebo přestaví index; `--check` index nemění a vypíše rozdíl oproti čerstvému průchodu vaultem |
| `n62 search <vault> <dotaz> [--limit] [--folder] [--whole-words]` | fulltext |
| `n62 tasks <vault> <today\|overdue\|upcoming\|in-progress\|no-date\|tag\|done> [...]` | pohledy úkolů |
| `n62 links <vault> --broken` | rozbité odkazy |
| `n62 lock <soubor> [--vault] [--keep]` | zamkne poznámku (`.n62lock`); při prvním použití založí pár klíčů (hybridní, kde to sestavení umí, jinak klasický s upozorněním; na Linuxu vždy klasický) |
| `n62 unlock <soubor.n62lock> [--vault] [--keep]` | odemkne |

Společné volby `--json`, `--index-dir`, `--no-sync`. Heslo jen z `N62_PASSWORD`, terminálu bez ozvěny nebo řádku na stdin, nikdy z argumentu. Návratové kódy 0 (OK), 1 (chyba), 2 (použití). Verze 0.1.0.

**Závislosti.** swift-argument-parser `1.5.0..<2.0.0`, VaultKit, IndexKit, TasksKit, LockKit. **Testy:** `Tools/n62/Tests/N62CLITests/`.

## note62-mcp

**Účel.** MCP server **jen pro čtení přes stdio** pro klienty, kteří si server spouštějí jako proces (`Tools/note62-mcp/Sources/note62-mcp/main.swift`). Při startu zaindexuje vault, index pak obnovuje (`keepIndexFresh`) a nabízí `readOnlyNoteTools` bez modelu pro vektory (režim `semantic` hledání odmítne).

Volby: `--vault <složka>` (povinná), `--exclude <složka>` (opakovatelná), `--index-dir`, `--no-sync`, `--allow-init`, `--help`. Složku bez `.note62/vault.json` odmítne, pokud není `--allow-init`.

**Závislosti.** MCPKit, VaultKit, IndexKit. Testy nemá.

## gen-vault

**Účel.** Deterministický generátor testovacího vaultu pro měření výkonu (`Tools/gen-vault/`): `gen-vault [--count N] [--seed S] [--force] <cíl>`, výchozí 10 000 poznámek a semínko 1. Vypíše počty poznámek, příloh, úkolů a odkazů a otisk stromu. Používá ho workflow `note62d-measure.yml` a `docs/21-overeni-pred-zkusebnim-provozem.md`.

**Testy.** `Tools/gen-vault/Tests/GenVaultCoreTests/` (`DeterminismTests`).
