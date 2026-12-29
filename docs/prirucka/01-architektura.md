# 01 – Architektura

Note62 je sada Swift balíčků (`Packages/`), nad kterými stojí tři cíle aplikace (`Apps/`, definované v `project.yml`) a pět nástrojů pro příkazovou řádku a server (`Tools/`). Náhled poznámky je JavaScriptová aplikace (`Web/`), která se sestaví do prostředků balíčku `PreviewKit`.

## Vrstvy

```mermaid
flowchart TB
    subgraph apps["Aplikace (Apps/)"]
        mac["Note62-macOS<br/>(sandbox, Mac App Store zrušen)"]
        direct["Note62-macOS-Direct<br/>(bez sandboxu, Sparkle)"]
        ios["Note62-iOS<br/>(iPhone a iPad)"]
    end
    subgraph tools["Nástroje (Tools/)"]
        d["note62d<br/>(server, Linux/kontejner)"]
        n62["n62 (CLI)"]
        mcp["note62-mcp (MCP přes stdio)"]
        bridge["note62-mcp-bridge<br/>(most stdio → MCP aplikace)"]
        gen["gen-vault (testovací vault)"]
    end
    subgraph ui["UI a modely obrazovek"]
        shared["SharedUI"]
        editor["EditorKit"]
        preview["PreviewKit"]
        theme["ThemeKit"]
        icon["IconKit"]
    end
    subgraph services["Služby"]
        sync["SyncKit"]
        agent["AgentKit"]
        intel["IntelligenceKit"]
        mcpkit["MCPKit"]
        views["ViewsKit"]
        index["IndexKit"]
        git["GitKit (jen Mac)"]
    end
    subgraph core["Jádro"]
        vault["VaultKit"]
        md["MarkdownKit"]
        tasks["TasksKit"]
        lock["LockKit"]
    end
    apps --> ui
    apps --> services
    ui --> services
    services --> core
    tools --> services
    tools --> core
```

- **Jádro** pracuje se soubory a textem a nemá UI: vault na disku (`VaultKit`), Markdown (`MarkdownKit`), úkoly (`TasksKit`), kryptografie zamčených poznámek (`LockKit`).
- **Služby** stojí nad jádrem: index a hledání (`IndexKit`), synchronizace a šifrování vaultu (`SyncKit`), pohledy (`ViewsKit`), MCP server (`MCPKit`), agenti (`AgentKit`), rychlé akce AI (`IntelligenceKit`), čtení stavu Gitu (`GitKit`, jen Mac).
- **UI**: editor (`EditorKit`), náhled ve `WKWebView` (`PreviewKit`), témata (`ThemeKit`), ikony Lucide (`IconKit`) a sdílené modely obrazovek obou aplikací (`SharedUI`). Samotné obrazovky (SwiftUI `View`) jsou v `Apps/`; `SharedUI` obsahuje hlavně `@Observable` modely a sdílené pohledy, hlavně `NoteWorkspace` (editor a náhled jedné poznámky).
- **Nástroje** používají jen balíčky jádra a služeb, nikdy UI.

## Balíčky a směr závislostí

Závislosti vedou jen dolů (pravidlo z `AGENTS.md`). Graf je přepsaný z `Package.swift` jednotlivých balíčků (`.target(... dependencies:)`, ne jen deklarované `.package`):

```mermaid
flowchart BT
    VaultKit
    TasksKit
    MarkdownKit --> Yams[(Yams)]
    LockKit --> SC[(swift-crypto)]
    ThemeKit --> ZIP[(ZIPFoundation)]
    PreviewKit
    IconKit
    GitKit --> LG[(libgit2)]
    IndexKit --> VaultKit & MarkdownKit & TasksKit
    IndexKit --> GRDB[(GRDB)] & SC
    SyncKit --> VaultKit & LockKit & SC
    EditorKit --> MarkdownKit & TasksKit & ThemeKit
    ViewsKit --> VaultKit & MarkdownKit & IndexKit & TasksKit
    MCPKit --> VaultKit & IndexKit & TasksKit
    AgentKit --> VaultKit & IndexKit & TasksKit
    IntelligenceKit --> AgentKit & MarkdownKit & TasksKit
    SharedUI --> VaultKit & EditorKit & IndexKit & MarkdownKit & PreviewKit & TasksKit & ViewsKit & LockKit & MCPKit & ThemeKit & SyncKit & AgentKit & IntelligenceKit & IconKit
```

| Balíček | Lokální závislosti cíle | Externí | Platformy | Linux v CI |
| --- | --- | --- | --- | --- |
| `VaultKit` | – | – | macOS 26, iOS 26 | ano |
| `TasksKit` | – | – | macOS 26, iOS 26 | ano |
| `MarkdownKit` | – | Yams `from: 6.0.0` | macOS 26, iOS 26 | ano |
| `LockKit` | – | swift-crypto `4.0.0..<5.0.0` (`Crypto`), vendorovaný C target `CArgon2` | macOS 26, iOS 26 | ano |
| `ThemeKit` | – | ZIPFoundation `upToNextMinor(0.9.21)` | macOS 26, iOS 26 | ne (`// ci: apple-only`) |
| `PreviewKit` | – | – (JS bundle z `Web/`) | macOS 26, iOS 26 | ne (`apple-only`) |
| `IndexKit` | VaultKit, MarkdownKit, TasksKit | GRDB `7.0.0..<8.0.0`, swift-crypto | macOS 26, iOS 26 | ano |
| `SyncKit` | VaultKit, LockKit | swift-crypto (`Crypto`, `_CryptoExtras`) | macOS 26, iOS 26 | ano |
| `EditorKit` | MarkdownKit, TasksKit, ThemeKit (jen na macOS/iOS) | – | macOS 26, iOS 26 | ano (jen logika) |
| `ViewsKit` | VaultKit, MarkdownKit, IndexKit, TasksKit | – | macOS 26, iOS 26 | ano |
| `MCPKit` | VaultKit, IndexKit, TasksKit | – | macOS 26, iOS 26 | ano |
| `AgentKit` | VaultKit, IndexKit, TasksKit | – | macOS 26, iOS 26 | ano |
| `IntelligenceKit` | AgentKit, MarkdownKit, TasksKit | – | macOS 26, iOS 26 | ano |
| `IconKit` | – | – (ikony Lucide v prostředcích) | macOS 26, iOS 26 | ano (jen výčet `AppIcon`) |
| `GitKit` | – | libgit2 (`make libgit2`, `docs/11-distribuce.md`) | macOS 26 | ne (`apple-only`) |
| `SharedUI` | všechny ostatní kromě `GitKit` | – | macOS 26, iOS 26 | ne (`apple-only`) |

Sloupec „Linux v CI“ je výstup `python3 scripts/packages.py list --platform linux`: na Linuxu se sestavují a testují všechny balíčky bez značky `// ci: apple-only` v `Package.swift` a všechny nástroje.

Poznámky:

- `IntelligenceKit/Package.swift` deklaruje i balíček `VaultKit`, ale cíl knihovny ho nepoužívá; potřebuje ho jen testovací cíl.
- `IndexKit` má navíc spustitelný produkt `index-bench` a `SharedUI` produkt `shared-ui-bench` (měření výkonu, `docs/21-overeni-pred-zkusebnim-provozem.md`).
- Všechny manifesty jsou `swift-tools-version: 6.0`. `Package.resolved` se necommituje (`.gitignore`), takže přesné verze externích balíčků určuje až řešení rozsahů při buildu.

## Aplikace

Projekt Xcode se generuje XcodeGenem z `project.yml` (`make generate`) a do repa se necommituje. Společné nastavení: `bundleIdPrefix: com.note62`, `SWIFT_VERSION: "6.0"`, `SWIFT_STRICT_CONCURRENCY: complete`, konfigurace `Config/Shared.xcconfig`.

| Cíl | Platforma | Bundle ID | Balíčky | Zvláštnosti |
| --- | --- | --- | --- | --- |
| `Note62-macOS` | macOS 26.0 | `com.note62.app` | všech 16 | App Sandbox (`Apps/Note62-macOS/Note62.entitlements`): soubory vybrané uživatelem, záložky v rozsahu aplikace, síť klient i server. Lokální ACP agenty spustit nejde (viz [05](05-komunikace.md#acp-agenti)). |
| `Note62-macOS-Direct` | macOS 26.0 | `com.note62.app.direct` | všech 16 + Sparkle `exactVersion: 2.10.1` | `ENABLE_APP_SANDBOX: NO`, příznak kompilace `NOTE62_DIRECT`, prázdné entitlements (`Apps/Note62-macOS-Direct/Note62-Direct.entitlements`), aktualizace přes Sparkle (`Apps/Note62-macOS-Direct/Info.plist`, `Apps/Note62-macOS/AppUpdater.swift`). Zdrojáky sdílí s `Note62-macOS`. |
| `Note62-iOS` | iOS 26.0, iPhone a iPad (`TARGETED_DEVICE_FAMILY: "1,2"`) | `com.note62.app` | všechny kromě `MCPKit` a `GitKit` | Bez lokálních ACP agentů a serveru MCP. Co umí, je v [07 – Stav](07-stav.md#ios-a-ipados). |

Vedle aplikací má `project.yml` rozšíření: `Note62-ShareExtension` a `Note62-DockTile` pro Mac, `Note62-iOS-ShareExtension` a `Note62-iOS-Widgets` pro iPhone a iPad, a pomocný program `Note62-MCPBridge`.

Podepisování je ve výchozím stavu vypnuté (`make` předává `CODE_SIGNING_ALLOWED=NO`); podepsaný build bere tým z necommitovaného `Config/Local.xcconfig` (postup v `AGENTS.md`).

## Nástroje

| Nástroj | Co dělá | Závislosti | Podrobně |
| --- | --- | --- | --- |
| `Tools/note62d` | Server bez GUI: MCP přes HTTP (čtení i zápis), iCal kanály úkolů, WebDAV server pro synchronizaci aplikace, režim šifrovaného přenosu. Běží v kontejneru (Linux, `amd64` i `arm64`) nebo jako služba systemd. | Hummingbird `2.0.0..<3.0.0`, hummingbird-websocket `2.0.0..<3.0.0`, GRDB 7, MCPKit, VaultKit, IndexKit, TasksKit, SyncKit | [02](02-komponenty.md#note62d), [05](05-komunikace.md#http-rozhraní-note62d), [průvodce provozem](../pruvodce/note62d.md) |
| `Tools/n62` | CLI: indexace, hledání, úkoly, rozbité odkazy, zamčení a odemčení souboru | swift-argument-parser `1.5.0..<2.0.0`, VaultKit, IndexKit, TasksKit, LockKit | [02](02-komponenty.md#n62), `Tools/n62/README.md` |
| `Tools/note62-mcp` | MCP server jen pro čtení přes stdio (pro klienty, kteří spouštějí server jako proces) | MCPKit, VaultKit, IndexKit | [02](02-komponenty.md#note62-mcp) |
| `Tools/note62-mcp-bridge` | Most pro agenty, kteří spouštějí MCP server jako proces: předává zprávy ze stdio serveru MCP v aplikaci (přibalený v přímé verzi jako `Note62-MCPBridge`) | MCPKit | [08](../08-agent.md) |
| `Tools/gen-vault` | Deterministický generátor testovacího vaultu (měření výkonu) | – | [02](02-komponenty.md#gen-vault) |

Nástroje kromě `note62-mcp-bridge` (staví se jen z `project.yml`) mají v manifestu `platforms: [.macOS(.v15)]` a na Linuxu se sestavují v CI.

## Technologie

| Oblast | Technologie | Kde |
| --- | --- | --- |
| Jazyk | Swift 6 (tools 6.0, striktní souběžnost) | `project.yml`, `Package.swift` |
| UI | SwiftUI; editor AppKit `NSTextView` / UIKit `UITextView` na TextKit 2 | `Apps/`, `Packages/EditorKit/Sources/EditorKit/Platform/` |
| Náhled | `WKWebView` s vlastním schématem `note62://`, JS aplikace na markdown-it | `Packages/PreviewKit/`, `Web/` |
| Databáze indexu | SQLite přes GRDB, režim WAL, FTS5 s `unicode61 remove_diacritics 2` | `Packages/IndexKit/Sources/IndexKit/Schema.swift` |
| Sémantické hledání, OCR | NaturalLanguage (`NLContextualEmbedding`), Vision, PDFKit – jen v zařízení | `Packages/IndexKit/Sources/IndexKit/Semantic/` |
| Rychlé akce AI | poskytovatel z nastavení agenta (Foundation Models se nepoužívají, #823) | `Packages/IntelligenceKit/` |
| Kryptografie | CryptoKit na Applu, swift-crypto (`Crypto`, `_CryptoExtras`) | `Packages/LockKit/`, `Packages/SyncKit/Sources/SyncKit/Encryption/` |
| Sledování souborů | FSEvents (macOS), inotify (Linux), dotazování po 2 s (iOS) | `Packages/VaultKit/Sources/VaultKit/Watching/` |
| HTTP server | Hummingbird 2 + WebSocket (note62d), vlastní smyčkový HTTP listener (MCP v aplikaci) | `Tools/note62d/`, `Packages/MCPKit/Sources/MCPKit/LoopbackHTTPListener.swift` |
| Aktualizace přímé verze | Sparkle 2.10.1 | `project.yml` |
| Kontejner | Docker/Podman, vlastní staticky přibalená SQLite | `Tools/note62d/Dockerfile`, `Tools/note62d/sqlite/` |

### JavaScript náhledu

Verze jsou přesně připnuté v `Web/package.json` (a shodují se s `Web/package-lock.json`):

| Knihovna | Verze | Účel |
| --- | --- | --- |
| `markdown-it` | 15.0.3 | parser Markdownu |
| `markdown-it-anchor`, `markdown-it-toc-done-right` | 10.1.0, 4.2.0 | kotvy nadpisů, `${toc}` |
| `markdown-it-footnote`, `markdown-it-mark`, `markdown-it-bracketed-spans`, `markdown-it-multimd-table` | 4.0.0, 4.0.0, 1.0.3, 4.2.3 | poznámky pod čarou, `==zvýraznění==`, `[text]{.třída}`, tabulky |
| `@vscode/markdown-it-katex` + `katex` | 1.1.2 + 0.19.1 | matematika |
| `mermaid` | 12.4.1 | diagramy |
| `@plantuml/core` | 1.2026.10 | diagramy PlantUML v prohlížeči (bez serveru) |
| C4-PlantUML (přibalené soubory, ne npm, MIT) | v2.14.0 | `!include <C4/…>` v diagramech PlantUML offline (`PreviewKit/Resources/plantuml-c4`, [11](../11-distribuce.md)) |
| `@viz-js/viz` | 3.32.0 | diagramy Graphviz (DOT), WebAssembly, líný chunk |
| `markmap-view`, `markmap-common` | 0.18.13, 0.18.9 | myšlenkové mapy (d3), líný chunk |
| `dompurify`, `morphdom` | 3.5.1, 2.7.8 | sanitizace HTML, inkrementální aktualizace DOM |
| `esbuild`, `vitest`, `jsdom` (vývoj) | 0.28.2, 5.1.2, 31.1.0 | sestavení bundle, testy |

Bundle se sestaví příkazem `npm run bundle` (`Web/scripts/bundle.mjs`) do `Packages/PreviewKit/Sources/PreviewKit/Resources/web/` a jeho manifest (`bundle-manifest.json`, hash vstupů a SHA-256 souborů) kontroluje CI (`npm run bundle:check`). Zvýraznění syntaxe kódu podle jazyka (highlight.js, Shiki, tree-sitter) v projektu není.

## Build, testy a CI

`Makefile` (Xcode se vybírá proměnnou `DEVELOPER_DIR`, viz `AGENTS.md`):

| Cíl | Co dělá |
| --- | --- |
| `make generate` | vygeneruje Xcode projekt z `project.yml` |
| `make build-macos`, `make build-macos-direct`, `make build-ios` | build cílů (iOS pro simulátor) |
| `make test` | testy balíčků (`scripts/test-packages.sh`) |
| `make test-scripts` | testy pomocných skriptů vydání |
| `make release-direct` | notarizovaný DMG a appcast přímé verze |
| `make clean` | smaže výstupy buildu |

`.github/workflows/`:

| Workflow / job | Kdy | Co |
| --- | --- | --- |
| `ci.yml` › `changes` | u PR, push do `main`, ručně | `scripts/packages.py` naplánuje, co běží: u PR jen zasažené balíčky a ty, které na nich závisí, na `main` vše |
| `ci.yml` › `macos` | na `main` a ručně, **ne u PR** | SwiftLint a swift-format (`--strict`), testy balíčků, build všech tří cílů, kontrola bundle náhledu |
| `ci.yml` › `linux` | i u PR (podle plánu) | kontejner `swift:6.2-noble` na `ubuntu-24.04-arm`, testy balíčků bez `apple-only` a nástrojů |
| `ci.yml` › `note62d-image` | u PR a ručně, když plán žádá build image | build image pro `amd64` a `arm64` a kouřový test |
| `ci.yml` › `webdav` | když změna zasáhne synchronizaci | integrační testy SyncKit proti Apache `mod_dav` a rclone |
| `ci.yml` › `s3` | když změna zasáhne synchronizaci | integrační testy SyncKit proti Garage v2.6.0 (připnuté digestem) |
| `note62d-image.yml` | ruční běh z `main` nebo tag `note62d-v*` | publikace multi-arch image do GitHub Container Registry projektu |
| `note62d-measure.yml` | ručně | měření paměti a doby indexace image nad vygenerovanými vaulty |
| `linux-prototype.yml` | ručně nebo push do `proto/13-linux` | prototyp P5 (ADR 0005) |
