# 11 – Distribuce a vývoj

## Sestavení

| Sestavení | Kanál | Sandbox | Agent |
| --- | --- | --- | --- |
| **iOS / iPadOS** | App Store, TestFlight | ano | přímá API, vzdálený ACP |
| **Mac App Store** | App Store, TestFlight | ano | přímá API, vzdálený ACP; lokální CLI jen pokud to sandbox dovolí (fáze 0) |
| **Mac přímá verze** | note62.com, notarizovaná (Developer ID) | ne (Hardened Runtime) | vše včetně lokálních CLI agentů přes stdio |

- Sandbox (iOS, Mac App Store) potřebuje pro přímé API entitlement `com.apple.security.network.client` (viz [ADR 0004](adr/0004-sandbox-agent.md)); přímá verze bez sandboxu ho nepotřebuje. Klíč API je jen v Keychainu.
- Sandbox v Macu navíc potřebuje `com.apple.security.network.server` pro lokální MCP server na `127.0.0.1` (viz [08](08-agent.md), „MCP server v aplikaci“); jen target macOS, iOS ho nemá. Přímá verze bez sandboxu ho nepotřebuje.
- Jeden Xcode projekt, dva macOS targety, které se liší jen entitlements a příznakem `NOTE62_DIRECT` v kódu.
- Přímá verze se aktualizuje přes Sparkle 2 (EdDSA podpis, appcast na note62.com).
- CloudKit funguje v obou Mac verzích (stejný kontejner `iCloud.com.note62.app`, Developer ID aplikace může CloudKit používat s provisioning profilem – ověřit).
- Licence přímé verze vs. App Store: viz Cenový model níže a otevřené otázky.

## Cenový model (směr, podrobnosti otevřené)

Směr od vlastníka:

- **Základní verze zdarma:** ke stažení z webu i z Mac App Store. Nemá agentní okno ani synchronizaci.
- **Pro verze:** ke stažení z webu s předplatným. Má agentní okno a synchronizaci.

Otevřené:

- iOS: prodávat tam jde jen přes App Store (In-App Purchase).
- Licencování mimo App Store: prodejce a ověření licence.
- Pravidla App Store pro odkazy z bezplatné verze na placenou mimo store.
- Co patří pod „synchronizaci“: iCloud/CloudKit, nebo jen vlastní WebDAV / `note62d`.

Navazuje otázka 1 v [12](12-otevrene-otazky.md).

## Identifikátory (návrh)

- Bundle ID: `com.note62.app` (iOS i Mac App Store), `com.note62.app.direct` (přímá verze). **Rozhodnuto (F7-7a):** přímá verze má vlastní ID. Sdílet ID mezi Mac App Store a Developer ID buildem by znamenalo sdílet i kontejner v `~/Library/Containers` a CloudKit/App Group, které se u sandboxové a nesandboxové aplikace liší (jiné podpisové profily, jiná cesta k datům), a bez ověření na podepsaných buildech to není bezpečné. Nastavení se proto mezi verzemi nesdílí (vault i poznámky jsou v souborech, takže se nic neztrácí). Otevřené: ověřit na podepsaných buildech, zda jde sdílet CloudKit kontejner a App Group a případně ID sjednotit.
- Cíle v `project.yml`: `Note62-macOS` (Mac App Store, App Sandbox) a `Note62-macOS-Direct` (Developer ID, Hardened Runtime, bez App Sandboxu). Sdílejí zdroje z `Apps/Note62-macOS` a liší se jen entitlements (`Apps/Note62-macOS-Direct/`), bundle ID a podmínkou kompilace `NOTE62_DIRECT`. Sestavení: `make build-macos-direct` (ve výchozím stavu bez podpisu). V přímé verzi fungují lokální ACP agenti přes stdio; sandboxová verze hlásí, že je nespustí (ADR 0004). Sparkle, notarizace, DMG a appcast jsou mimo (F7-7b).
- Entitlements přímé verze jsou prázdné (bez sandboxu netřeba soubory ani síť, Hardened Runtime je v nastavení targetu). **Otevřené pro F7-7b:** aplikace používá Keychain s `kSecUseDataProtectionKeychain`, který u nesandboxové aplikace vyžaduje `keychain-access-groups` (a `com.apple.application-identifier`) z Developer ID provisioning profilu; bez něj podepsaný build hlásí `errSecMissingEntitlement` (-34018) a nejde uložit klíče API, token MCP ani klíč zámku. Bez Team ID to nejde ověřit ani doplnit, proto je to až při podepisování.
- Oba targety dávají `Note62.app`, proto `make build-macos-direct` sestavuje do vlastní složky `.build/xcode-direct` (jinak by se produkty v jedné DerivedData přepisovaly).
- App Group: `group.com.note62.app` (widgety, Share extension).
- CloudKit kontejner: `iCloud.com.note62.app`.

## Repo a vývoj

- GitHub `note62/note62`, workflow: větev → PR → review Codexu → squash-merge.
- Struktura: `Apps/`, `Packages/` (viz [01](01-architektura.md)), `Web/` (JS bundle náhledu, npm + esbuild), `Tools/` (CLI `n62`, headless server `note62d`, `note62-bridge`), `docs/`.
- Swift 6, SwiftLint + swift-format v CI.
- Závislosti (návrh, malý počet): GRDB, Yams (YAML frontmatter v MarkdownKit, MIT), swift-crypto (LockKit na Linuxu a `_CryptoExtras`, Apache 2.0; na Apple platformách CryptoKit), Sparkle (jen přímá verze), ZIPFoundation (zip pro `.note62theme` v ThemeKit, viz níže), Hummingbird 2 (HTTP server `note62d`, Apache 2.0, s tranzitivními závislostmi swift-nio, swift-log a dalšími od Apple a swift-server) a hummingbird-websocket (WebSocket `notify` v `note62d`, Apache 2.0; přidává swift-websocket), vlastní SQLite pro `note62d` (viz níže). TOML konfiguraci `note62d` čte vlastní malý parser, bez závislosti. Markdown parsuje vlastní MarkdownKit, swift-markdown ani tree-sitter se nepoužívají. Seznam slov BIP-39 pro klíč obnovení (MIT) je součástí LockKit. JS: markdown-it + pluginy, mermaid, KaTeX, DOMPurify, morphdom, Readability, Turndown, @plantuml/core.

### Zip knihovna: ZIPFoundation

Import a export `.note62theme` ([14](14-temata.md)) je zip složky tématu. Rozhodnuto: závislost **ZIPFoundation** (`weichsel/ZIPFoundation`, licence MIT, aktuální verze 0.9.21).

- Funguje na macOS, iOS i Linuxu (na Apple platformách přes `Compression`, na Linuxu přes systémový zlib), takže ji může použít i `note62d`. Má manifest pro Swift 6.4.
- Čte i zapisuje archivy a vystačí si bez dalších závislostí; psát vlastní čtečku zipu by bylo víc kódu a rizik (cesty mimo složku, zip bomby), které stejně musíme ošetřit.
- Použití v ThemeKitu: `ThemePackage` ([14](14-temata.md)). Verze v `Package.swift` je `.upToNextMinor(from: "0.9.21")`: záplaty ano, nová minor verze až vědomě.

### Písma

Aplikace **nepřibaluje žádné písmo**. Rozhraní používá systémové písmo, editor výchozí neproporcionální písmo prostředí (na Macu SF Mono přes `NSFont.monospacedSystemFont`, na iOS `UIFont.monospacedSystemFont`) a logo je vektor (`Brand/`, [09](09-gui.md)). Jiné písmo si volí téma (`fonts.ui`, `fonts.editor`, `fonts.preview`, [14](14-temata.md)); není-li v systému, použije se výchozí. Díky tomu odpadají licence písem (OFL) i jejich registrace.

### SQLite v `note62d`

Rozhodnuto: `note62d` **přibalí vlastní SQLite** (GRDB sestavený s vlastní SQLite místo systémové), aby FTS5 a chování indexu byly na všech platformách stejné. Systémová SQLite na Linuxu se liší podle distribuce a s GRDB dělá potíže ([ADR 0005](adr/0005-linux.md)). Aplikace pro Mac a iOS zůstávají na systémové SQLite. Při startu se i tak ověří schopnosti SQLite (FTS5, `remove_diacritics 2`). Konkrétní způsob sestavení (GRDB s vlastní SQLite, verze, příznaky) určí issue pro `note62d`.

## Sestavení a podepisování

- Repo je veřejné, proto v něm **nesmí být Team ID** ani jiné podpisové údaje.
- `project.yml` načítá `Config/Shared.xcconfig`, ten volitelně (`#include?`) vloží necommitovaný soubor `Config/Local.xcconfig`. Ten je v `.gitignore`.
- Vývojář s účtem Apple Developer: `cp Config/Local.xcconfig.example Config/Local.xcconfig`, doplní vlastní `DEVELOPMENT_TEAM`, spustí `make generate` a sestaví s `SIGNING=` (prázdné), např. `make build-macos SIGNING=`.
- Bez `Local.xcconfig` (CI, noví přispěvatelé) se sestavuje jako dosud bez podpisu: `Makefile` předává `CODE_SIGNING_ALLOWED=NO`. Přímá verze a TestFlight se podepisují v CI z tajemství repa (viz CI/CD), ne z tohoto souboru.

## CI/CD

- GitHub Actions: macOS runner (lint, `swift test` balíčků, build aplikací macOS a iOS, testy JS bundlu), Linux (jádro a nástroje), integrační testy WebDAV a S3.
- **Co se spouští, rozhoduje skript `scripts/packages.py`** (job `Changes`). Na push do `main` běží všechno. Na PR jen to, čeho se změna týká:
  - Balíčky se hledají automaticky (`Packages/*`, `Tools/*` s `Package.swift`), závislosti se čtou z `.package(path:)`. Testují se změněné balíčky a všechny, které na nich závisí. Nový balíček se přidá bez úpravy `ci.yml`.
  - Linux staví a testuje všechny balíčky a nástroje, které nemají v `Package.swift` řádek `// ci: apple-only` (teď PreviewKit, SharedUI, ThemeKit). Seznam se nevede ve skriptu, značku nese sám balíček. Balíček závislý na AppKit/UIKit/WebKit/SwiftUI bez `#if canImport` značku dostane, jinak selže Linux build. Opačná chyba (zapomenutá značka u Linux-ready balíčku) nevzniká: bez značky se balíček na Linuxu testuje.
  - Aplikace macOS a iOS se staví při změně jejich zdrojů (`Apps/…`), `project.yml`, `Config/`, `Brand/` nebo balíčku, na kterém závisí (čte se z `project.yml`).
  - Lint při změně `.swift`, testy JS bundlu při změně `Web/` nebo `PreviewKit`, integrační sync při změně SyncKit (a balíčků pod ním) nebo `Prototypes/WebDAV/`.
  - Změna `ci.yml`, `scripts/`, `Makefile`, `Fixtures/`, `.swiftlint.yml`, `.swift-format` nebo neznámého souboru spustí všechno. Nejde-li změnu porovnat s base větví, spustí se také všechno. Změna jen v `docs/` nespustí nic.
  - Přeskočený job (`if` na úrovni jobu) se v ochraně větve počítá jako splněný, názvy jobů se proto nemění. Selže-li samotné plánování, joby neskončí přeskočením (to by prošlo), ale selháním.
- Balíčky se testují postupně v jedné sdílené build složce (`.build/spm`, `scripts/test-packages.sh`), závislosti první, SharedUI (časově citlivé testy) poslední a samostatně. Lokálně totéž dělá `make test`, jde zúžit: `make test TEST_PACKAGES="Packages/VaultKit"`.
- Nový push do PR zruší předchozí běh (`concurrency`). Každý běh na `main` má vlastní skupinu (podle commitu), takže se nezruší ani nenahradí ve frontě.
- Cache (stažené závislosti a build složky) čtou PR, zapisuje ji jen push do `main` při změně `Package.swift`, `project.yml` nebo verze Xcode.
- TestFlight: Xcode Cloud nebo fastlane z GitHub Actions (návrh: Xcode Cloud – jednodušší podpisy).
- Přímá verze: GitHub Actions → podpis Developer ID → notarizace (`notarytool`) → DMG → appcast → nahrání na note62.com.

## Testování

| Úroveň | Co |
| --- | --- |
| Jednotkové | tokenizér, parser úkolů (gramatika, opakování, přestupné roky, konce měsíců), rozlišení odkazů, přejmenování, sync rozhodovací tabulka, diff3 |
| Snapshot | výstup náhledu (HTML) pro sadu testovacích poznámek |
| Integrační sync | WebDAV (Nextcloud v Dockeru) a S3 (Garage v Dockeru) v CI; CloudKit ručně ve vývojovém prostředí |
| Fuzz | náhodné souběžné změny na dvou „zařízeních“ proti jednomu úložišti, kontrola, že se nic neztratí |
| Výkon | otevření 1 MB poznámky, indexace 10 000 poznámek, psaní v dlouhé poznámce |
| Ruční | TestFlight, velký generovaný testovací vault |

## Soukromí a App Store

- Privacy manifest (`PrivacyInfo.xcprivacy`): žádné sledování, žádná analytika. Data na API modelů jen na akci uživatele – uvést v App Privacy jako „data se neshromažďují“ (ověřit, zda posílání do API třetí strany na pokyn uživatele něco vyžaduje).
- Šifrování: CryptoKit pro šifrování vaultu = standardní šifrování, v App Store Connect odpovídající prohlášení o exportu.
- Recenze App Store: přímá API vyžadují klíč uživatele – připravit testovací režim nebo popis pro recenzenta.

## Web note62.com

- Jednoduchý web: co aplikace umí, odkaz do App Store, stažení přímé verze, dokumentace formátu, zásady ochrany soukromí (povinné pro App Store), podpora.
- Statický hosting webu a souborů ke stažení (DMG, appcast).
