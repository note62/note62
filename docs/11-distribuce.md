# 11 – Distribuce a vývoj

## Sestavení

| Sestavení | Kanál | Sandbox | Agent |
| --- | --- | --- | --- |
| **iOS / iPadOS** | App Store (zdarma, bez výzev a plateb), TestFlight | ano | přímá API, vzdálený ACP |
| **Mac přímá verze** | note62.com, notarizovaná (Developer ID) | ne (Hardened Runtime) | vše včetně lokálních CLI agentů přes stdio |

**Mac App Store se ruší** (rozhodnutí vlastníka, #739). Mac se distribuuje jen přímo (Developer ID, Sparkle); App Store je jen pro iOS a bude zdarma. Požadavky Mac App Store (sandbox, `NSUserUnixTask`, review) tím odpadají. Kód a entitlements zatím zůstávají, jak jsou; cíl `Note62-macOS` se případně odstraní zvlášť.

- Sandbox (iOS) potřebuje pro přímé API entitlement `com.apple.security.network.client` (viz [ADR 0004](adr/0004-sandbox-agent.md)); přímá verze bez sandboxu ho nepotřebuje. Klíč API je jen v Keychainu.
- Sandbox v Macu navíc potřebuje `com.apple.security.network.server` pro lokální MCP server na `127.0.0.1` (viz [08](08-agent.md), „MCP server v aplikaci“); jen target macOS, iOS ho nemá. Přímá verze bez sandboxu ho nepotřebuje.
- Jeden Xcode projekt; produktová je jen přímá verze, sandboxový macOS target v kódu zatím zůstává (viz výše).
- Přímá verze se aktualizuje přes Sparkle 2 (EdDSA podpis, appcast a DMG v GitHub Releases repa `note62/releases`), viz [Přímá verze: vydání a aktualizace](#přímá-verze-vydání-a-aktualizace-sparkle) níže.
- CloudKit funguje v obou Mac verzích (stejný kontejner `iCloud.com.note62.app`, Developer ID aplikace může CloudKit používat s provisioning profilem – ověřit).
- Dobrovolná podpora vývoje (příspěvky): viz [23](23-podpora.md).

## Cenový model

Rozhodnuto (vlastník, #739): Note62 je zdarma, všechny funkce poznámek (včetně agenta a synchronizace) jsou dostupné bez placení a offline. Mac se distribuuje jen z webu (DMG, Sparkle), iOS jen přes App Store, zdarma, bez výzev, plateb a nákupů v aplikaci. Vývoj lze dobrovolně podpořit příspěvkem na webu, bez placených výhod a bez rozpoznávání přispěvatele v aplikaci; podrobně v [23](23-podpora.md).

Otevřené otázky (DPH, oprávnění iCloud) jsou v [23](23-podpora.md#otevřené-otázky). Navazuje otázka 1 v [12](12-otevrene-otazky.md).

## Identifikátory (návrh)

- Bundle ID: `com.note62.app` (iOS a původní sandboxový Mac target), `com.note62.app.direct` (přímá verze). **Rozhodnuto (F7-7a):** přímá verze má vlastní ID. Sdílet ID mezi sandboxovým a Developer ID buildem by znamenalo sdílet i kontejner v `~/Library/Containers` a CloudKit/App Group, které se u sandboxové a nesandboxové aplikace liší (jiné podpisové profily, jiná cesta k datům), a bez ověření na podepsaných buildech to není bezpečné. Nastavení se proto mezi verzemi nesdílí (vault i poznámky jsou v souborech, takže se nic neztrácí). Otevřené: ověřit na podepsaných buildech, zda jde sdílet CloudKit kontejner a App Group a případně ID sjednotit.
- Cíle v `project.yml`: `Note62-macOS` (původně pro Mac App Store, App Sandbox; po zrušení Mac App Store už jen vývojový) a `Note62-macOS-Direct` (Developer ID, Hardened Runtime, bez App Sandboxu). Sdílejí zdroje z `Apps/Note62-macOS` a liší se jen entitlements (`Apps/Note62-macOS-Direct/`), bundle ID a podmínkou kompilace `NOTE62_DIRECT`. Sestavení: `make build-macos-direct` (ve výchozím stavu bez podpisu). V přímé verzi fungují lokální ACP agenti přes stdio; sandboxová verze hlásí, že je nespustí (ADR 0004). Sparkle, notarizace, DMG a appcast řeší F7-7b, viz níže.
- Entitlements přímé verze jsou prázdné (bez sandboxu netřeba soubory ani síť, Hardened Runtime je v nastavení targetu). **Otevřené pro F7-7b:** aplikace používá Keychain s `kSecUseDataProtectionKeychain`, který u nesandboxové aplikace vyžaduje `keychain-access-groups` (a `com.apple.application-identifier`) z Developer ID provisioning profilu; bez něj podepsaný build hlásí `errSecMissingEntitlement` (-34018) a nejde uložit klíče API, token MCP ani klíč zámku. Bez Team ID to nejde ověřit ani doplnit, proto je to až při podepisování.
- Oba targety dávají `Note62.app`, proto `make build-macos-direct` sestavuje do vlastní složky `.build/xcode-direct` (jinak by se produkty v jedné DerivedData přepisovaly).
- Doplněk pro Dock `Note62DockTile.docktileplugin` (#934, [docs/09](09-gui.md)) je vložený (`Contents/PlugIns`) do obou macOS targetů. Nemá entitlements ani App Group: volbu ikony čte přes CFPreferences z domény aplikace. Nepodepsaný build (`make build-macos`, CI) ho obsahuje nepodepsaný, podepsaný (`SIGNING=`) ho podepíše Xcode stejným týmem jako aplikaci a `make release-direct` ho podepíše Developer ID s Hardened Runtime samostatně před aplikací (chybějící doplněk ostré vydání zastaví).
- App Group: `group.com.note62.app` (widgety). **Share extension (v menu Sdílet „Note62“, okno „Přidat do WebClips“; #803, #836, [docs/10](10-integrace.md#mac-přidat-do-webclips-803)):** App Group pro schránku je build nastavení `NOTE62_APP_GROUP`, v podepsaném buildu `<Team ID>.group.com.note62.app` (prefix týmu je součástí hodnoty v necommitovaném `Config/Local.xcconfig`, v repu není). Aplikace ho čte z klíče `Note62AppGroup` v `Info.plist`, rozšíření z vlastního `Info.plist`.
- Target `Note62-ShareExtension` (`app-extension`, `com.note62.app.direct.share`) je vložený (`PlugIns/Note62 Share.appex`) **jen do přímé verze** (`Note62-macOS-Direct`); Mac App Store se ruší (#739), takže sandboxový vývojový target `Note62-macOS` rozšíření nemá (nemá ani klíč `Note62AppGroup`, schránka by tam nebyla). Entitlements rozšíření (`Apps/Note62-ShareExtension/Note62-Share.entitlements`, generuje je XcodeGen z `project.yml`): `com.apple.security.app-sandbox` (rozšíření Sdílet musí být v sandboxu) a `com.apple.security.application-groups` = `$(NOTE62_APP_GROUP)`. Přímá aplikace žádné nové entitlements nepotřebuje: je mimo sandbox a skupina s prefixem týmu je pro podepsanou aplikaci stejného týmu dostupná. Nepodepsaný build (`make build-macos-direct`, CI) projde, rozšíření v něm nemá App Group a okno to řekne.
- CloudKit kontejner: `iCloud.com.note62.app`.

## Repo a vývoj

- GitHub `note62/note62`, workflow: větev → PR → review Codexu → squash-merge.
- Struktura: `Apps/`, `Packages/` (viz [01](01-architektura.md)), `Web/` (JS bundle náhledu, npm + esbuild), `Tools/` (CLI `n62`, headless server `note62d`, `note62-bridge`), `docs/`.
- Swift 6, SwiftLint + swift-format v CI.
- Závislosti (návrh, malý počet): GRDB, Yams (YAML frontmatter v MarkdownKit, MIT), swift-crypto (LockKit na Linuxu, SyncKit a `_CryptoExtras` pro AES-GCM-SIV názvů, Apache 2.0; na Apple platformách CryptoKit), referenční implementace Argon2 v C (vendorovaná jako C target `CArgon2` v LockKitu, CC0 1.0 nebo Apache 2.0 podle volby, viz [ADR 0012](adr/0012-argon2id.md)), Sparkle (jen přímá verze), libgit2 (jen macOS, čtení stavu Gitu, GPLv2 s výjimkou pro linkování, viz [libgit2](#libgit2-čtení-stavu-gitu-jen-macos)), ZIPFoundation (zip pro `.note62theme` v ThemeKit, viz níže), Hummingbird 2 (HTTP server `note62d`, Apache 2.0, s tranzitivními závislostmi swift-nio, swift-log a dalšími od Apple a swift-server) a hummingbird-websocket (WebSocket `notify` v `note62d`, Apache 2.0; přidává swift-websocket), vlastní SQLite pro `note62d` (public domain, jen jako zdroj stažený při sestavení image, viz níže). TOML konfiguraci `note62d` čte vlastní malý parser, bez závislosti. Markdown parsuje vlastní MarkdownKit, swift-markdown ani tree-sitter se nepoužívají. Seznam slov BIP-39 pro klíč obnovení (MIT) je součástí LockKit. Ikony: Lucide (ISC, s ikonami z Feather pod MIT), viz níže. JS: markdown-it + pluginy, mermaid, KaTeX, DOMPurify, morphdom, Readability, Turndown, @plantuml/core, @viz-js/viz, markmap-view (a markmap-common). Licence JS závislostí diagramů: `@viz-js/viz` 3.32.0 MIT (balíček nemá soubor LICENSE, jen pole `license` v `package.json`), `markmap-view` 0.18.13 a `markmap-common` 0.18.9 MIT, d3 a jeho moduly ISC (`d3-ease` a `rw` BSD-3-Clause, `robust-predicates` Unlicense). Zkompilovaný Graphviz 16.1.3 uvnitř `@viz-js/viz` je pod Eclipse Public License 2.0 a Expat 2.11.0 pod MIT (viz [ADR 0010](adr/0010-graphviz-markmap.md), kde je i povinnost uvést zdroj). Přibalená data, ne závislost: C4-PlantUML (MIT, viz níže).

### Licence projektu: Note62 License

Repo je veřejné, ale ne open source: kód je k nahlédnutí, nikdo ale nesmí dělat klony ani vlastní verze (placené ani zdarma). Žádná hotová licence tohle přesně nepokrývá, proto má projekt vlastní **Note62 License 1.0** (soubor `LICENSE` v kořeni). Vychází z PolyForm Strict 1.0.0, jehož text se smí upravovat, pokud se odstraní zmínky o PolyForm a polyformproject.org. Rozdíl proti vzoru: oficiální aplikaci smí kdokoli používat k čemukoli, i v práci. Zdroj a dokumentaci (včetně příručky a průvodce) smí číst, sestavit a spustit vlastní build jen pro osobní studium, testování a bezpečnostní kontrolu; šířit, upravovat ani použít v jiném produktu nesmí bez písemného svolení. Jméno, logo a ikony licence nezahrnuje.

- **Závislosti:** licence se týká jen kódu projektu. Součásti třetích stran si nechávají vlastní licence (`THIRD_PARTY_NOTICES.md`). Všechny závislosti výše jsou permisivní (MIT, ISC, Apache 2.0, BSD, CC0, public domain) nebo, jako libgit2 (GPLv2), s výjimkou pro linkování, takže s vlastní licencí projektu nejsou v rozporu; Eclipse Public License 2.0 u Graphviz se týká jen jeho přibaleného zdroje (viz [ADR 0010](adr/0010-graphviz-markmap.md)).
- **V aplikaci:** `LICENSE` je zdroj (`resources` všech tří aplikací v `project.yml`). Okno licencí (Mac: O aplikaci › Licence, iOS: menu vaultu › Licence…) ukazuje na začátku licenci Note62 a pod ní licence třetích stran.

### Zip knihovna: ZIPFoundation

Import a export `.note62theme` ([14](14-temata.md)) je zip složky tématu. Rozhodnuto: závislost **ZIPFoundation** (`weichsel/ZIPFoundation`, licence MIT, aktuální verze 0.9.21).

- Funguje na macOS, iOS i Linuxu (na Apple platformách přes `Compression`, na Linuxu přes systémový zlib), takže ji může použít i `note62d`. Má manifest pro Swift 6.4.
- Čte i zapisuje archivy a vystačí si bez dalších závislostí; psát vlastní čtečku zipu by bylo víc kódu a rizik (cesty mimo složku, zip bomby), které stejně musíme ošetřit.
- Použití v PreviewKitu: zápis `.docx` ([04](04-nahled.md#export-a-tisk)), který je také zip.
- Použití v ThemeKitu: `ThemePackage` ([14](14-temata.md)). Verze v `Package.swift` je `.upToNextMinor(from: "0.9.21")`: záplaty ano, nová minor verze až vědomě.

### C4-PlantUML (přibalená knihovna)

Diagramy PlantUML mohou `!include`ovat knihovnu C4 offline ([04](04-nahled.md)). Soubory jsou v balíčku PreviewKit (`Packages/PreviewKit/Sources/PreviewKit/Resources/plantuml-c4/`) a jsou **bez úprav** ze souborů oficiálního repozitáře:

- **Zdroj:** <https://github.com/plantuml-stdlib/C4-PlantUML>, **tag `v2.14.0`** (commit `a84b4cce09bdf1d98c342bd90e1d732c2dbcb26c`). Soubory `C4.puml`, `C4_Context.puml`, `C4_Container.puml`, `C4_Component.puml`, `C4_Deployment.puml`, `C4_Dynamic.puml`, `C4_Sequence.puml`. Verzi pinuje `PlantUMLIncludeLibrary.c4Version`; aktualizace = nový tag, výměna souborů a tohoto odstavce.
- **Licence:** **MIT**, ověřeno ze souboru `LICENSE` ve stejném tagu (`(c) 2018-2020 Ricardo Niepel, 2021-2026 Ricardo Niepel, kirchsth and contributors`). Text licence je v repu vedle souborů (`plantuml-c4/LICENSE`) a přibalí se do aplikace s nimi, čímž je splněná podmínka MIT o zachování oznámení o autorských právech. Do přehledu licencí třetích stran (řádek se závislostmi výše a tabulka v [prirucka/01-architektura.md](prirucka/01-architektura.md)) patří stejně jako `@plantuml/core`.
- **Za běhu se nic nestahuje:** adresy `raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/…` se obslouží z přibalené kopie, CSP náhledu se nemění.
- Velikost: 130 kB textu; čte se líně, při prvním diagramu, který C4 vkládá.

### Ikony: Lucide (přibalená závislost)

Všechny ikony aplikace jsou z [Lucide](https://lucide.dev) ([ADR 0011](adr/0011-ikony-lucide.md), issue #504). Do aplikace jdou jako **vektorové assety** (SVG, Preserve Vector Data, šablona), nic se za běhu ani při sestavení nestahuje.

- **Zdroj a verze:** oficiální npm balíček `lucide-static`, pevná verze v `Packages/IconKit/LUCIDE_VERSION` (**1.91.0**). Do repa jdou jen SVG použitých ikon (případy výčtu `AppIcon`), v `Packages/IconKit/Sources/IconKitUI/Icons` a pro iOS tytéž soubory v `Resources/Icons.xcassets`. Převzetí opakuje `scripts/import-lucide.py` (`--check` ověří, že ikony odpovídají výčtu); jediné úpravy SVG jsou pevná barva místo `currentColor` (aby je systém mohl obarvit) a výplň u `favoriteFilled` a `pinFilled`.
- **Licence:** Lucide je pod **ISC**, část ikon pochází z Feather (**MIT**). Obě dovolují komerční použití a vyžadují přibalit copyright a text licence. Plné texty (spolu s C4-PlantUML výše) jsou v `THIRD_PARTY_NOTICES.md` v kořeni repa; soubor je zdroj (`resources` všech tří aplikací v `project.yml`), aplikace ho ukazuje (Mac: O aplikaci › Licence, iOS: menu vaultu › Licence…). Při změně verze Lucide skript upozorní, když se text licence liší od souboru.
- **Žádná jiná sada:** SF Symbols ani jiné ikonové sady se nepřidávají; test v `IconKit` hlídá, že v `Apps/` a `Packages/` nezůstal `systemName:` ani `systemImage:`.

### Readability and Turndown (bundled in the Share extension, #1560)

- **What for:** the whole article of a page shared from Safari on the iPhone and the iPad ([10](10-integrace.md)).
- **Versions:** npm `@mozilla/readability` **0.6.0** (Apache-2.0) and `turndown` **7.2.5** (MIT), pinned in `Web/package.json`. `npm run bundle` in `Web/` builds them with our code from `Web/clipper` into `Apps/Note62-iOS-ShareExtension/ArticlePreprocessing.js`; `npm run bundle:check` and a test say when the committed file is old. Nothing is downloaded at run time.
- **Licences:** both texts are in `THIRD_PARTY_NOTICES.md`; the script names them in its first lines.

### Písma

Aplikace **nepřibaluje žádné písmo**. Rozhraní používá systémové písmo, editor výchozí neproporcionální písmo prostředí (na Macu SF Mono přes `NSFont.monospacedSystemFont`, na iOS `UIFont.monospacedSystemFont`) a logo je vektor (`Brand/`, [09](09-gui.md)). Jiné písmo si volí téma (`fonts.ui`, `fonts.editor`, `fonts.preview`, [14](14-temata.md)); není-li v systému, použije se výchozí. Díky tomu odpadají licence písem (OFL) i jejich registrace.

### SQLite v `note62d`

Rozhodnuto: `note62d` **přibalí vlastní SQLite**, aby FTS5 a chování indexu byly na všech platformách stejné. Systémová SQLite na Linuxu se liší podle distribuce a s GRDB dělá potíže ([ADR 0005](adr/0005-linux.md)). Aplikace pro Mac a iOS zůstávají na systémové SQLite.

**Jak (issue F6-6).** GRDB v SwiftPM nemá přepínač ani trait pro vlastní SQLite: jeho systémová knihovna `GRDBSQLite` čte `<sqlite3.h>` a linkuje `-lsqlite3`. Dokumentovaný postup „Custom SQLite builds“ (`GRDBCustomSQLite`) SwiftPM nepodporuje a SQLCipher vyžaduje fork GRDB (viz `Documentation/CustomSQLiteBuilds.md` a komentáře v `Package.swift` GRDB). Proto se **nemění ani GRDB, ani sdílené balíčky**: při sestavení image se SQLite přeloží do statické knihovny a `swift build` dostane `-Xcc -I<prefix>/include -Xlinker -L<prefix>/lib`, takže GRDB (a s ním `IndexKit`) vezme tuto hlavičku a knihovnu místo systémových. Výsledná binárka nepotřebuje `libsqlite3.so` a v runtime image žádná SQLite systému není.

- **Zdroj:** oficiální amalgamation z <https://sqlite.org> (`sqlite-amalgamation-<verze>.zip`), **public domain** ([sqlite.org/copyright.html](https://sqlite.org/copyright.html)), proto nevzniká licenční povinnost. Do repa se **nepřibaluje**: stahuje se při sestavení image.
- **Verze a kontrolní součet** jsou v `Tools/note62d/sqlite/sqlite.env` (teď 3.55.0). Součet je SHA3-256, jak ho sqlite.org zveřejňuje na stránce stahování; `build.sh` ho před sestavením porovná a při neshodě selže.
- **Příznaky:** `SQLITE_ENABLE_FTS5` (fulltext), `SQLITE_THREADSAFE=1` (GRDB používá víc spojení), `SQLITE_OMIT_LOAD_EXTENSION` (nikdo je nepotřebuje, menší plocha útoku); jinak výchozí nastavení SQLite. GRDB si pro Linux sám nastavuje `SQLITE_ENABLE_FTS5` a `SQLITE_DISABLE_SNAPSHOT`.
- **Aktualizace:** `Tools/note62d/sqlite/update.sh [verze]` přečte nejnovější vydání z <https://sqlite.org/download.html>, stáhne ho, porovná s tam zveřejněným součtem a přepíše `sqlite.env`. Pak PR se sestavením image (CI ho na PR sestaví a spustí kouřový test).
- **Kontrola:** build image selže, když výsledná binárka potřebuje sdílenou SQLite nebo hlásí jinou verzi, než je v `sqlite.env`. Při každém startu `note62d` ověří verzi (nejméně 3.38.0), FTS5 a tokenizer `unicode61 remove_diacritics 2` včetně skládání diakritiky a velikosti písmen; při selhání skončí s jasnou chybou a kódem 2. `note62d --check-sqlite` vypíše použitou SQLite a provede tutéž kontrolu.
- **Mimo image:** `swift build` a `swift test` `note62d` na Linuxu (CI job „Linux (core)“) a na Macu používají systémovou SQLite, proto je ta kontrola při startu. Chce-li někdo pevnou SQLite i pro samostatný binár na Linuxu: `Tools/note62d/sqlite/build.sh <prefix>` a tytéž dva příznaky u `swift build`. Na Macu GRDB bere SQLite ze systému vždy.

### libgit2 (čtení stavu Gitu, jen macOS)

Rozhodnuto (#592, část 2): aplikace na Macu čte stav Git repozitáře vaultu (větev, změněné soubory, historii souboru, obsah ve verzi) knihovnou [libgit2](https://github.com/libgit2/libgit2). Jen čte, do repozitáře nikdy nezapisuje (ani do indexu). Na iOS knihovna není a nebude.

- **Verze a licence:** libgit2 **1.9.8** (tag `v1.9.8`), GPLv2 **s výjimkou pro linkování** (smí se přilinkovat k programu s jinou licencí bez dalších podmínek; text je v `THIRD_PARTY_NOTICES.md`, které aplikace zobrazuje). Součástí jsou zdrojově přibalené zlib, xdiff, llhttp a PCRE2 pod vlastními licencemi (viz `COPYING` vydání).
- **Překlad:** `scripts/build-libgit2.sh` (v Makefile `make libgit2`) stáhne zdrojový archiv tagu z oficiálního repozitáře projektu (`github.com/libgit2/libgit2`), ověří jeho **SHA-256** (pevně ve skriptu; při neshodě skončí chybou a archiv smaže) a přeloží ho přes CMake jako **statickou knihovnu bez sítě**: `USE_HTTPS=OFF`, `USE_SSH=OFF`, `USE_NTLMCLIENT=OFF`, `USE_GSSAPI=OFF`, SHA-256 vestavěné (bez OpenSSL), vlastní zlib a regex. Výsledek je univerzální (arm64 + x86_64) `Packages/GitKit/Vendor/Clibgit2.xcframework` (necommituje se). Překlad je hermetický: CMake nesmí brát nic z `/opt/local`, `/opt/homebrew` ani `/usr/local` a skript po sestavení zkontroluje, že knihovna nevolá symboly OpenSSL, libssh2, GSSAPI ani cizí libiconv. Systémová je jen `libiconv`.
- **Kde se staví:** `make build-macos`, `make build-macos-direct`, `make build-ios` a `make test` pro GitKit (`TEST_PACKAGES` obsahuje GitKit) knihovnu sestaví, pokud chybí nebo je recept (verze, hash, skript, modulemap) jiný; jinak se jen vypíše „up to date“. První překlad trvá asi minutu. Balíček `GitKit` je v CI označený `// ci: apple-only`, na Linuxu se nestaví. Targety `Note62-macOS` a `Note62-macOS-Direct` na GitKit závisejí, `Note62-iOS` ne (a nesmí).
- **CI:** job macOS drží `Packages/GitKit/Vendor` a `.build/libgit2` v cache s klíčem podle `scripts/build-libgit2.sh` a modulemapy, takže se knihovna překládá jen po změně receptu. CMake je v obrazu GitHub runneru, jinak ho doinstaluje krok „Install tools“.
- **Jak aktualizovat:** ve skriptu změnit `VERSION` a `SHA256` (hash archivu tagu spočítat ze staženého souboru a porovnat podruhé nezávisle), spustit `scripts/build-libgit2.sh --force`, projít testy `swift test --package-path Packages/GitKit`, upravit verzi v tomto oddílu a v `THIRD_PARTY_NOTICES.md`. Verze je připnutá, nová se zvedá vědomě. Zdrojový archiv se nikdy nestahuje odjinud.
- **Za protokolem:** `GitKit` vystavuje jen `GitStateReading` a `GitRepositoryLocating` (Swift typy, žádný typ z libgit2), takže jde knihovna vyměnit; viz [01](01-architektura.md).

#### Sandbox: přístup k nadřazené složce s `.git`

V sandboxu (původní sandboxový Mac target; Mac App Store se ruší, platí i pro iOS) smí aplikace číst jen to, co uživatel vybral, a drží na to security-scoped bookmark vaultu. Když vault leží jako **podsložka repozitáře**, `.git` je ve **nadřazené složce**, kam bookmark vaultu nesahá: libgit2 pak repozitář nenajde (`LibGit2Locator` vrátí `nil`) nebo ho nepřečte. Postup (UI je od části 2b #592 hotové):

1. Hledání `.git` nahoru po stromu je jen kontrola existence složky nebo souboru `.git` (viz část 1), bez čtení obsahu. Sandbox obvykle dovolí metadata cest mimo výběr, ne čtení obsahu; chování se musí ověřit při implementaci UI. Kde kontrola selže na oprávnění, bere se, že repozitář není.
2. Když se `.git` v nadřazené složce nalezne, ale přečíst ho nejde, aplikace **jednou na vault** požádá uživatele o výběr kořene repozitáře (`NSOpenPanel` s předvybranou nadřazenou složkou a vysvětlením) a uloží druhý security-scoped bookmark vedle bookmarku vaultu.
3. Při čtení stavu aplikace otevře oba bookmarky (`startAccessingSecurityScopedResource`) po dobu práce s repozitářem a předá `LibGit2Locator` URL vaultu; libgit2 dostane přístup k celé pracovní složce i k `.git` přes tento bookmark.
4. Odmítnutí výběru Git funkce pro vault vypne bez opakovaného dotazu (nastavení vaultu v `.note62/` ho neukládá, je to věc zařízení). Implementace: `GitStateModel` (GitKit) hledá `.git` nahoru jen kontrolou existence (`GitRepositoryFolder.above`); když libgit2 repozitář nepřečte, ukáže se ve stavovém řádku tlačítko „Povolit přístup ke Gitu…“, které otevře `NSOpenPanel`. Bookmark a odmítnutí drží `GitAccessBookmarks` v `UserDefaults` zařízení, klíč je hash cesty vaultu.

Přímá verze není sandboxovaná a nadřazené složky čte rovnou, bez dotazu.

## Sestavení a podepisování

- Repo je veřejné, proto v něm **nesmí být Team ID** ani jiné podpisové údaje.
- `project.yml` načítá `Config/Shared.xcconfig`, ten volitelně (`#include?`) vloží necommitovaný soubor `Config/Local.xcconfig`. Ten je v `.gitignore`.
- Vývojář s účtem Apple Developer: `cp Config/Local.xcconfig.example Config/Local.xcconfig`, doplní vlastní `DEVELOPMENT_TEAM`, spustí `make generate` a sestaví s `SIGNING=` (prázdné), např. `make build-macos SIGNING=`.
- Bez `Local.xcconfig` (CI, noví přispěvatelé) se sestavuje jako dosud bez podpisu: `Makefile` předává `CODE_SIGNING_ALLOWED=NO`. Přímá verze se vydává lokálně přes `make release-direct` (viz [Přímá verze: vydání a aktualizace](#přímá-verze-vydání-a-aktualizace-sparkle)). The owner signs the iOS build for TestFlight on their Mac with the same file (see [iOS and iPadOS: TestFlight](#ios-and-ipados-testflight)).

## iOS and iPadOS: TestFlight

The owner signs and uploads from their own Mac. CI neither archives nor uploads. No Team ID or other account data belongs in the repository.

### Check without an account

`make archive-ios` generates the project, archives `Note62-iOS` for a device without signing and runs `scripts/check-ios-archive.sh` on the result: `Info.plist` (identifier, version, build number, orientations: three on iPhone, all four on iPad), the privacy manifest of the app and of the third-party packages, the app icon and the usage texts with their Czech translation. It uploads nothing and does not run in CI. The archive is `.build/ios-archive/Note62.xcarchive`.

### Version and build number

The same source as for the Mac release (`scripts/release-lib.sh`): the **version** (`CFBundleShortVersionString`) is the `vN` tag, the **build number** (`CFBundleVersion`) is the commit count. `make archive-ios` passes both to Xcode; the values in `project.yml` are placeholders for development builds, so do not archive for upload with Product › Archive in Xcode. App Store Connect accepts a build number only once, so every upload needs a new commit.

### One-time setup (owner)

1. Membership in the Apple Developer Program, and the Apple ID added in Xcode › Settings › Accounts. Accept any pending agreements on [developer.apple.com](https://developer.apple.com/account) and in App Store Connect.
2. Certificates, Identifiers & Profiles › Identifiers: register the App ID `com.note62.app` (platform iOS). No capability has to be switched on. The Keychain access groups of the app (its own and `com.note62.app.direct`, for the vault key shared with the Mac, [ADR 0007](adr/0007-sifrovani-vaultu.md)) need nothing either: provisioning profiles allow every group of the team, and automatic signing fills in the prefix. The Mac release must be signed by the same team, with `<team>.com.note62.app.direct` as its Keychain group.
3. Register at least one iPhone or iPad in the account (connecting it to Xcode does it). Automatic signing of an archive needs it.
4. App Store Connect › Apps › New App: platform iOS, name, primary language, bundle ID `com.note62.app`, any SKU.
5. App Store Connect › App Privacy: “Data Not Collected”, and the URL of the privacy policy.
6. `cp Config/Local.xcconfig.example Config/Local.xcconfig` and fill in your own `DEVELOPMENT_TEAM` (the file is not committed).

### Sharing to Note62 (owner, once)

The Share extension (`com.note62.app.share`, [docs/10](10-integrace.md#iphone-and-ipad-share-to-note62-1353)) is embedded in every iOS build. It hands records to the app through the App Group `group.com.note62.app`, which is off until you do this. The widgets (`com.note62.app.widgets`, [docs/10](10-integrace.md#widget-today-on-the-iphone-and-the-ipad-1354-part-1)) read the data of the app through the same group and the same switch:

1. Certificates, Identifiers & Profiles › Identifiers › App Groups: register `group.com.note62.app`.
2. Identifiers: register the App IDs `com.note62.app.share` and `com.note62.app.widgets` (platform iOS), and switch the capability App Groups on for them and for `com.note62.app`, all with that group. Automatic signing in Xcode can do steps 1 and 2 itself (`-allowProvisioningUpdates`).
3. In `Config/Local.xcconfig` set `NOTE62_IOS_SHARING = YES`. It signs the app and the extension with the group and writes its identifier into their `Info.plist` (`Note62AppGroup`). Another group name: `NOTE62_IOS_APP_GROUP_YES`.
4. Archive or run as usual. To check: share a page from Safari to Note62, save, open Note62; the note is in WebClips.

Without step 3 the builds are signed as before, and the window of the extension says that sharing is not set up.

### Journaling Suggestions (owner, once)

New Entry of a journal can offer the suggestions of the system ([docs/09](09-gui.md#journals-on-iphone-and-ipad-1289)). They need the entitlement `com.apple.developer.journal.allow`, which is off until you do this:

1. Certificates, Identifiers & Profiles › Identifiers › `com.note62.app` › Capabilities: switch on **Journaling Suggestions**, Save. The documentation of Apple does not say whether the capability has to be approved first.
2. In `Config/Local.xcconfig` set `NOTE62_IOS_JOURNAL_SUGGESTIONS = YES`. It signs the app with the entitlement and tells the app so in its `Info.plist` (`Note62JournalSuggestions`). It is independent of `NOTE62_IOS_SHARING`.
3. Archive or run as usual, on a device: the simulator has no suggestions. On the iPhone they need iOS 17.2, on the iPad iPadOS 26, where they come from the iPhone over iCloud.

Without step 2 the builds are signed as before and the app does not mention the suggestions. An app without the entitlement cannot find out that the window of the system does not open, so the build has to say it.

### Every upload

1. `git checkout main && git pull`, a clean working tree.
2. The release tag `vN` is on this commit or an earlier one (`git describe --tags --match 'v[0-9]*'`). The version must not be lower than the one uploaded before.
3. `make archive-ios SIGNING=-allowProvisioningUpdates`: a signed archive, checked the same way as the unsigned one.
4. `open .build/ios-archive/Note62.xcarchive` opens the Organizer: Distribute App › TestFlight & App Store (or “App Store Connect”) › Upload, with automatic signing.
5. Answer the export compliance question (below), in the Organizer or later in App Store Connect next to the build.
6. When the build is processed, App Store Connect › TestFlight: add it to a group of internal testers (no review). External testers need the test information and a Beta App Review.

### Privacy manifest

No tracking, no tracking domains, no collected data. Required-reason APIs of the app and of the packages of this repository:

| Category | Reason | What uses it |
| --- | --- | --- |
| File timestamp | `C617.1` | `stat`, `lstat`, `fstat`, `fstatat` and file attributes of vaults and support files in the app container |
| File timestamp | `3B52.1` | the same for vaults and files in folders the person picked |
| File timestamp | `DDA9.1` | dates shown to the person (note and attachment information, conflicts) |
| System boot time | `35F9.1` | `ProcessInfo.systemUptime` for elapsed time in the agent history |
| User defaults | `CA92.1` | settings and state of the app |

Disk space and active keyboard APIs are not used. GRDB, swift-crypto and ZIPFoundation bring their own manifests (ZIPFoundation declares file timestamps, `0A2A.1`); Yams and swift-asn1 have none, and the app does not ship Sparkle or libgit2 on iOS.

### Export compliance

Not decided: `ITSAppUsesNonExemptEncryption` is not set, so App Store Connect asks with every build. Facts for the decision:

| Use | Algorithms | Implementation |
| --- | --- | --- |
| Locked (protected) notes and attachments | AES-256-GCM; key wrapping with HPKE, X-Wing (ML-KEM-768 + X25519) on iOS 26, X25519 for older keys and systems; HKDF-SHA256; Argon2id for the password | CryptoKit; Argon2id is the reference C code built into the app |
| Encrypted synchronization | AES-256-GCM for contents, AES-256-GCM-SIV for names, HKDF-SHA256, HMAC-SHA256, Argon2id | CryptoKit / swift-crypto; GCM-SIV comes from BoringSSL built into the app (`_CryptoExtras`) |
| Network | TLS (HTTPS); HMAC-SHA256 signing of S3 requests | URLSession; CryptoKit |
| Integrity | SHA-256 hashes | CryptoKit |

So the app encrypts user data, and part of the implementation (Argon2id, AES-GCM-SIV) is not the one built into the operating system. All are published algorithms (X-Wing is still an IETF draft), none is proprietary. See Apple's [Complying with encryption export regulations](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations).

## Přímá verze: vydání a aktualizace (Sparkle)

Rozhodnuto (F7-7b): přímá verze se pro interní zkušební provoz distribuuje jako **notarizovaný DMG v GitHub Releases** repa `note62/releases` (veřejné, jen README, bez zdrojů; zdrojový kód zůstává v `note62/note62`) a aktualizuje se přes **Sparkle 2**. Žádný TestFlight.

### Co je kde

- **Závislost:** Sparkle (`https://github.com/sparkle-project/Sparkle`, `exactVersion: 2.10.1`, verze je připnutá, nová se zvedá vědomě) je v `project.yml` jen u targetu `Note62-macOS-Direct`. Target `Note62-macOS` (Mac App Store) i iOS ho nemají. Zdroj `Apps/Note62-macOS/AppUpdater.swift` je sdílený, ale `import Sparkle` i všechno, co ho používá, je za `#if NOTE62_DIRECT`; sestavení pro App Store tak Sparkle neobsahuje ani v kódu, ani v balíčku `Frameworks/`.
- **Menu:** Note62 → „Zkontrolovat aktualizace…“ (`Check for Updates…` v katalogu, cs/en) pod „O aplikaci Note62“; vidět je jen v přímé verzi. Automatická kontrola běží přes standardní `SPUStandardUpdaterController` (`SUEnableAutomaticChecks`). Sparkle si okno aktualizace lokalizuje sám.
- **Info.plist** (`Apps/Note62-macOS-Direct/Info.plist`, sloučí se do generovaného): `SUFeedURL` = `https://github.com/note62/releases/releases/latest/download/appcast.xml` (stejný vzor `<repo>/releases/latest/download/appcast.xml` jako dřív, jen s jiným repem; název repa je ve skriptu vydání v jediné proměnné `REPO_SLUG`, musí s ním souhlasit), `SUPublicEDKey` = `$(SPARKLE_PUBLIC_ED_KEY)`, `SUVerifyUpdateBeforeExtraction` a `SURequireSignedFeed` (obojí YES, Sparkle 2.9+; druhý klíč vyžaduje první). Sparkle pak ověří EdDSA podpis aktualizace před rozbalením a přijme jen podepsaný appcast; `generate_appcast` podle klíčů v Info.plist aplikace v DMG appcast podepíše sám (blok `<!-- sparkle-signatures: -->` na konci) a skript to kontroluje.
- **Veřejný klíč** `SPARKLE_PUBLIC_ED_KEY`: v `Config/Shared.xcconfig` je prázdný, skutečnou hodnotu dá vlastník do `Config/Local.xcconfig` (viz `Local.xcconfig.example`). Veřejný klíč tajný není, ale zatím žádný není. Je to 44 znaků base64 (32 bajtů); skript to ověří. **Pozor na `//`:** v souboru `.xcconfig` začíná `//` komentář a uřízl by klíč. Každé `//` v klíči zapiš jako `/$()/` (prázdné `$()` se odstraní až po oříznutí komentáře), např. `AB/$()/CD…`; skript čte `Local.xcconfig` stejně jako Xcode. V proměnné prostředí se nic neescapuje. **Prázdný klíč = aktualizace vypnuté:** updater se nevytvoří a položka menu je neaktivní (`UpdaterPolicy` v SharedUI, s testy). Sparkle by bez klíče nemohl ověřit žádnou aktualizaci.
- **Soukromý EdDSA klíč** je jen v Klíčence přihlášeného uživatele (vytvoří ho `generate_keys`), nikdy v repu ani v souboru.
- **Sandbox:** přímá verze **není sandboxovaná** (`ENABLE_APP_SANDBOX: NO`, prázdné entitlements). Podle [dokumentace Sparkle](https://sparkle-project.org/documentation/sandboxing/) proto nepotřebuje XPC služby (`SUEnableInstallerLauncherService`, `SUEnableDownloaderService`) ani výjimku `mach-lookup`. Kdyby se přímá verze někdy sandboxovala, je nutné tuto dokumentaci projít znovu.

### Jednorázové nastavení (vlastník)

1. **Klíč Sparkle.** Po prvním sestavení přímé verze jsou nástroje Sparkle v `.build/xcode-direct/SourcePackages/artifacts/sparkle/Sparkle/bin/` (nebo v `.build/release/derived/…` po `make release-direct`). Spusť `generate_keys` (uloží soukromý klíč do Klíčenky, účet `ed25519`) a `generate_keys -p` (vypíše veřejný klíč). Zálohuj soukromý klíč (`generate_keys -x soubor`) mimo repo; bez něj nejdou vydat aktualizace stávajícím instalacím.
2. **Certifikát Developer ID Application** v Klíčence. Název: `security find-identity -v -p codesigning`.
3. **Profil notarizace:** `xcrun notarytool store-credentials "<název-profilu>"` (Apple ID s heslem pro aplikace, nebo klíč API). Profil je v Klíčence.
4. **Keychain aplikace (provisioning profile).** Aplikace používá Keychain s `kSecUseDataProtectionKeychain`; u nesandboxové aplikace to vyžaduje entitlements `com.apple.application-identifier` a `keychain-access-groups` s Team ID a **Developer ID provisioning profile** pro `com.note62.app.direct`. Bez nich podepsaný build hlásí `errSecMissingEntitlement` (-34018) a neuloží klíče API, token MCP ani klíč zámku. Entitlements se Team ID i profil drž **mimo repo**: soubor entitlements (`RELEASE_ENTITLEMENTS`) a profil (`RELEASE_PROVISIONING_PROFILE`). Soubor entitlements se předává přímo `codesign`u, proto v něm musí být identifikátory napsané **doslova** (proměnné jako `$(TeamIdentifierPrefix)` se nerozvinou). Ostré vydání bez obou souborů skript odmítne; výjimka je výslovný přepínač `--allow-no-keychain` (aplikace pak neuloží klíče API, token MCP ani klíč zámku). Entitlements s `keychain-access-groups` bez profilu jsou vždy chyba, aplikace by se po podpisu nespustila.
5. **`Config/Local.xcconfig`** (necommituje se), podle `Config/Local.xcconfig.example`:
   - `SPARKLE_PUBLIC_ED_KEY` (hodnota z `generate_keys -p`),
   - `DEVELOPER_ID_IDENTITY`, `NOTARY_PROFILE`, případně `RELEASE_ENTITLEMENTS`, `RELEASE_PROVISIONING_PROFILE`, `SPARKLE_KEYCHAIN_ACCOUNT`,
   - `NOTE62_APP_GROUP` (`<Team ID>.group.com.note62.app`, sdílení do WebClips): skript ji předá sestavení (klíč `Note62AppGroup` v `Info.plist`) a dosadí do entitlements rozšíření `PlugIns/Note62 Share.appex`, které podepíše samostatně před aplikací (`codesign` bere entitlements doslova). Bez ní se rozšíření podepíše bez App Group a sdílení je vypnuté (skript to oznámí). Sandboxové rozšíření s `application-groups` může u Developer ID vyžadovat vlastní provisioning profile pro `com.note62.app.direct.share`; drž ho mimo repo a uveď ho jako `RELEASE_SHARE_PROVISIONING_PROFILE` (skript ho vloží do rozšíření). Ověření vlastníkem na podepsaném buildu.

   Totéž jde předat proměnnými prostředí (mají přednost).

### Vydání krok za krokem

1. Merge změn do `main`, `git checkout main && git pull`.
2. Označ commit tagem s jediným rostoucím číslem `vN`, např. `git tag v33` (po `v0.0.32` následuje `v33`, pak `v34`; číslo bez nul na začátku; zatím nepushuj). Starší tagy `vMAJOR.MINOR.PATCH` skript pořád rozpozná. **Verze** (`CFBundleShortVersionString`) je z tagu, **číslo buildu** (`CFBundleVersion`) je počet commitů (`git rev-list --count HEAD`), takže roste s každým commitem a Sparkle podle něj pozná novější vydání. Skript odmítne vydání z commitu za tagem, ze stromu s jakoukoli změnou (včetně nesledovaných souborů) a z mělkého klonu (číslo buildu by bylo chybné).
3. `make release-direct`. Skript postupně:
   1. vygeneruje projekt (`xcodegen`) a sestaví Release přímé verze bez podpisu Xcode (`.build/release/derived`) a ověří, že aplikace má ikonu se světlou i tmavou variantou (`scripts/check-app-icon.sh`, viz [09](09-gui.md)),
   2. podepíše Developer ID s Hardened Runtime **zevnitř ven** podle dokumentace Sparkle: XPC služby (pokud existují), `Autoupdate`, `Updater.app`, `Sparkle.framework`, nakonec aplikaci s entitlements (bez `--deep`) a ověří `codesign --verify --deep --strict`,
   3. notarizuje a „staplne“ aplikaci (`notarytool submit --wait`, `stapler staple`),
   4. vyrobí `Note62-<verze>.dmg` (s odkazem na `/Applications`), podepíše ho, notarizuje a „staplne“,
   5. spustí `generate_appcast`, který podepíše DMG klíčem z Klíčenky (EdDSA), podepíše i appcast a vytvoří `appcast.xml` s odkazem na `https://github.com/note62/releases/releases/download/v<verze>/Note62-<verze>.dmg`.
4. Výsledek je v `.build/release/` (`Note62-<verze>.dmg`, `appcast.xml`). Skript **nic nenahrává**, jen vypíše příkazy. Tag už existuje lokálně; vlastník pushne tag zdrojů (`git push origin v33`) a vytvoří release v repu `note62/releases`: `gh release create v33 --repo note62/releases --target main .build/release/Note62-33.dmg .build/release/appcast.xml` (repo nemá zdroje, tag v něm vznikne na větvi `main`).
5. Ověření: stáhni DMG z release, přetáhni aplikaci do Aplikací, spusť (bez varování Gatekeeperu), pak ověř aktualizaci z nižší verze přes Note62 → Zkontrolovat aktualizace….

Přepínače skriptu: `--dry-run` vypíše všechny kroky (tajné hodnoty jsou zakryté) a nahlásí chybějící konfiguraci, nic nesestaví; `--skip-notarize` a `--adhoc` jsou **lokální běhy**: bez notarizace, bez appcastu a bez pokynů k publikaci, výsledek není k distribuci (`--skip-notarize` podepisuje Developer ID, `--adhoc` ad hoc bez certifikátu a ověří sestavení, pořadí podpisů a DMG bez přihlašovacích údajů); `--allow-no-keychain` viz výše; `--legacy-feed` přidá k pokynům k publikaci i příkaz pro přechod ze starého repa (viz „Přechod ze starého repa“). Při chybějící konfiguraci skript skončí s hláškou, co doplnit. Pomocné funkce (odvození verze a čísla buildu, čtení `Local.xcconfig`) testuje `make test-scripts`.

### Přechod ze starého repa

Dosud se přímá verze aktualizovala z `note62/note62`. Už nainstalované verze mají v sobě starý `SUFeedURL` (`https://github.com/note62/note62/releases/latest/download/appcast.xml`) a nový adresu `note62/releases` nepoznají. Proto:

1. **První vydání s novým `SUFeedURL`** se nahraje do obou repozitářů: do `note62/releases` (DMG i `appcast.xml`) a do původního `note62/note62` (release s týmž `appcast.xml`, jehož odkaz na DMG vede do `note62/releases`; DMG stačí mít jednou). Stará instalace přečte starý appcast, nabídne aktualizaci, stáhne DMG z nového repa a po instalaci už čte nový `SUFeedURL`. Pokyny pro obě repa vypíše `scripts/release-direct.sh --legacy-feed` (název starého repa je v proměnné `LEGACY_REPO_SLUG`).
2. **Starý appcast zůstává**: release s ním musí být v `note62/note62` nejnovější (`releases/latest`), dokud se nepřevedou všechny zkušební instalace. Dokud se tak nestane, každé další vydání se nahrává do obou repozitářů (`--legacy-feed`).
3. Až jsou všechny instalace převedené, stačí vydávat jen do `note62/releases` a starý release v `note62/note62` jde ponechat, nebo odstranit.

Skript nic nenahrává, nahrání dělá vlastník ručně.

### Jak funguje appcast a aktualizace

- Aplikace (po spuštění a pak v intervalu, nebo z menu) stáhne `SUFeedURL`, tj. `appcast.xml` z **nejnovějšího** release (`releases/latest/download/…` v `note62/releases`). Appcast je proto vždy přílohou posledního release a obsahuje právě to vydání (`sparkle:version` = číslo buildu, `sparkle:shortVersionString`, URL DMG, `sparkle:edSignature`, délka).
- Je-li číslo buildu v appcastu vyšší než v běžící aplikaci, nabídne Sparkle aktualizaci. Stáhne DMG, **ověří EdDSA podpis veřejným klíčem v aplikaci** (`SUPublicEDKey`) ještě před rozbalením (stejně tak musí být podepsaný appcast), ověří i podpis kódu Developer ID, nainstaluje a spustí novou verzi.
- Aktualizace je tedy bezpečná i bez důvěry v hosting: podvržený DMG bez soukromého klíče neprojde. Ztráta soukromého klíče znamená, že stávající instalace už nepůjdou aktualizovat (je nutné stáhnout novou verzi ručně), proto záloha.
- Aktualizace se instaluje po potvrzení uživatele. Plně tichou aktualizaci zapíná klíč `SUAutomaticallyUpdate` v `Info.plist`; zatím není zapnutá.

## CI/CD

- GitHub Actions: macOS runner (lint, `swift test` balíčků, build aplikací macOS a iOS, testy JS bundlu), Linux (jádro a nástroje), integrační testy WebDAV a S3.
- **Na PR se plný macOS job nespouští** (macOS runnery jsou vzácné). Na PR běží Linux (jádro a nástroje), integrační testy sync, sestavení image `note62d` a rychlá kompilace na macOS (další bod); lint, testy balíčků jen pro Apple platformy (`// ci: apple-only`) a testy JS bundlu se na PR **neověřují**. Plný běh včetně macOS jobu je na push do `main` po sloučení a ručně (`workflow_dispatch`); rozbitý `main` se opraví hned. Před PR proto vývojář sám spustí build dotčených targetů, testy dotčených balíčků a lint lokálně ([AGENTS.md](../AGENTS.md)) a výstup přiloží do popisu PR; u změn jen pro Apple platformy nebo `Web/` je to kromě kompilace jediná kontrola před mergem.
- **Quick macOS compile of a pull request**, two jobs side by side, without tests. `Compile packages (macOS)` runs `swift build --build-tests` for the changed packages and for those that depend on them (`make compile TEST_PACKAGES=...`). `Compile apps (macOS)` builds the apps when their own code, an extension or helper inside them, `SharedUI` or `project.yml` changed; a change deeper down does not build the apps here, the full run does. Both use the Xcode and the cache of the full job (the cache is only read) and stop after 30 minutes. The outputs `compile*` of `scripts/packages.py plan` decide what is built; only Swift files, `project.yml` and `ci.yml` count, and a change of `ci.yml` compiles everything. At most two compile jobs run at a time over all pull requests (two concurrency groups, chosen by the parity of the number of the pull request), so the full runs keep their Macs. What to do with the result is in [20](20-plan-vyvoje.md).
- **Ruční běh a plná sada:** `workflow_dispatch` na větvi se porovnává s `origin/main` jako PR, takže macOS job testuje jen dotčené balíčky a balíčky, které na nich závisejí (kromě změny `ci.yml`, `scripts/`, `Makefile` a dalších globálních cest, které spustí všechno). Všechno spustí vstup `full: true`, ruční běh na `main` a push do `main`.
- **The iOS build is on** (`BUILD_IOS: "true"` at the top of `ci.yml`, #1107): the step "Build iOS (simulator)" runs when a change concerns the iOS app. Setting it to `"false"` turns the step off and saves about 4.5 minutes of a macOS runner (the plan then never reports `build_ios=true`, `scripts/packages.py plan --skip-ios`).
- **Co se spouští, rozhoduje skript `scripts/packages.py`** (job `Changes`). Na push do `main` běží všechno, kromě pushe jen **lehkých souborů** (dokumentace a `*.md` mimo testovací data ve `Fixtures/`, `Web/`, `Tests/` a `Resources/`, `Brand/`, `Prototypes/`, obrázkové katalogy aplikací `*.xcassets`): ten nespustí nic (`--all-unless-light`, porovnání s předchozím stavem `main`; force push, první commit nebo diff, který nejde udělat, spustí všechno). Logo nebo drobná obrázková úprava tak nečeká na plný build; rozbitý katalog obrázků odhalí nejbližší push kódu. Na PR jen to, čeho se změna týká (u kroků macOS jobu platí níže uvedené podmínky pro běh na `main` a ručně):
  - Balíčky se hledají automaticky (`Packages/*`, `Tools/*` s `Package.swift`), závislosti se čtou z `.package(path:)`. Testují se změněné balíčky a všechny, které na nich závisí. Nový balíček se přidá bez úpravy `ci.yml`.
  - Linux staví a testuje všechny balíčky a nástroje, které nemají v `Package.swift` řádek `// ci: apple-only` (teď PreviewKit, SharedUI, ThemeKit). Seznam se nevede ve skriptu, značku nese sám balíček. Balíček závislý na AppKit/UIKit/WebKit/SwiftUI bez `#if canImport` značku dostane, jinak selže Linux build. Opačná chyba (zapomenutá značka u Linux-ready balíčku) nevzniká: bez značky se balíček na Linuxu testuje.
  - Aplikace macOS a iOS se staví při změně jejich zdrojů (`Apps/…`), `project.yml`, `Config/`, `Brand/` nebo balíčku, na kterém závisí (čte se z `project.yml`).
  - **iOS-only code:** when every changed file of a package of the iOS app is an iOS-only source file, only the iOS build and lint are planned for that package, not the Mac apps, the Mac package tests, Linux or the web and sync tests. A file is iOS-only when it is under `Sources/`, is named `*+iOS.swift` and all its code is inside `#if os(iOS)` or `#if canImport(UIKit) && !canImport(AppKit)`, both before and after the change (a file with a block comment or a multiline string does not count: the script cannot prove it). Test files are not covered. Tests that read the sources of other packages (`IconKit`, `SharedUI`) then check such a change only in the full run on `main`, which still builds everything.
  - Lint při změně `.swift`, testy JS bundlu při změně `Web/` nebo `PreviewKit`, integrační sync při změně SyncKit (a balíčků pod ním) nebo `Prototypes/WebDAV/`.
  - Změna `ci.yml`, `scripts/`, `Makefile`, `Fixtures/`, `.swiftlint.yml`, `.swift-format` nebo neznámého souboru spustí všechno. Nejde-li změnu porovnat s base větví, spustí se také všechno. Změna jen v `docs/` nespustí nic. Při přejmenování nebo přesunu souboru se počítá zdrojová i cílová cesta, takže se otestuje i balíček, ze kterého soubor odešel.
  - Přeskočený job (`if` na úrovni jobu) se v ochraně větve počítá jako splněný, názvy jobů se proto nemění. Selže-li samotné plánování, joby neskončí přeskočením (to by prošlo), ale selháním.
- **Docker image `note62d`** ([13](13-headless.md), „Nasazení“): na PR ho job `note62d image` jen **sestaví** (amd64 a arm64, každé na vlastním runneru, bez emulace; cache vrstev z GitHub Actions jen čte) a udělá kouřový test (verze SQLite, chybějící knihovny, start a `healthcheck` na prázdné složce). Plánuje se jen při změně `Tools/note62d` nebo balíčku, na kterém závisí (`scripts/packages.py`, výstup `build_note62d_image`). **Publikace** do `ghcr.io/note62/note62d` je samostatný workflow `note62d-image.yml`, který se spouští **jen ručně** (`workflow_dispatch`) nebo tagem `note62d-v<verze>`, nikdy z `main` ani z PR automaticky. Odmítne ruční běh mimo `main` a tag, jehož commit není na `main`, a před nahráním spustí kouřový test (`scripts/note62d-image-smoke.sh`). Před úpravou workflow někým s právem zápisu ho nechrání; to řeší nastavení repa (environment, ruleset na tagy), viz [13](13-headless.md), „Publikace image“. Oprávnění `packages: write` má jen jeho publikační job, jediné tajemství je `GITHUB_TOKEN`, akce jsou připnuté na commit. Cache vrstev zapisuje jen publikace, PR ji čtou. Postup pro první publikaci a viditelnost balíčku je v [13](13-headless.md), „Publikace image“.
- Balíčky se testují postupně v jedné sdílené build složce (`.build/spm`, `scripts/test-packages.sh`), závislosti první, SharedUI (časově citlivé testy) poslední a samostatně. Lokálně totéž dělá `make test`, jde zúžit: `make test TEST_PACKAGES="Packages/VaultKit"`. Na macOS runneru (pomalý, málo jader) běží PreviewKit (WebKit) a SharedUI (hlavní aktor, sledování souborů) po jednom testu (`NO_PARALLEL`, `swift test --no-parallel`), protože v paralelním běhu padají jen na čase, který jim berou ostatní testy. Balíček, který se zasekne, se zastaví po `PACKAGE_TIMEOUT` sekundách (v CI 900) a skript ho jmenuje v řádku `FAILED:`; krok „Package tests“ má navíc vlastní limit 35 minut, hluboko pod limitem jobu.
- macOS runnerů je málo, takže je nesmí držet běh, který už nic nerozhoduje (`concurrency`). Nový push do PR zruší předchozí běh a nový ruční běh (plné CI před sloučením, `workflow_dispatch`) zruší starší ruční běh téže větve. Běhy na `main` sdílí jednu skupinu: běžící doběhne a ve frontě čeká jen nejnovější commit; commity mezi nimi prošly plným CI už jako PR.
- Cache (stažené závislosti a build složky) čtou PR, zapisuje ji jen push do `main` při změně `Package.swift`, `project.yml` nebo verze Xcode.
- TestFlight: manual upload by the owner ([iOS and iPadOS: TestFlight](#ios-and-ipados-testflight)); Xcode Cloud or fastlane are a possible later step.
- Přímá verze: zatím lokálně `make release-direct` (podpis Developer ID → notarizace → DMG → appcast), nahrání do GitHub Releases dělá vlastník ručně. CI varianta je možný krok navíc.

## Testování

| Úroveň | Co |
| --- | --- |
| Jednotkové | tokenizér, parser úkolů (gramatika, opakování, přestupné roky, konce měsíců), rozlišení odkazů, přejmenování, sync rozhodovací tabulka, diff3 |
| Snapshot | výstup náhledu (HTML) pro sadu testovacích poznámek |
| Integrační sync | WebDAV (Nextcloud v Dockeru) a S3 (Garage v Dockeru) v CI; CloudKit ručně ve vývojovém prostředí |
| Fuzz | náhodné souběžné změny na dvou „zařízeních“ proti jednomu úložišti, kontrola, že se nic neztratí |
| Výkon | otevření 1 MB poznámky, indexace 10 000 poznámek, psaní v dlouhé poznámce |
| Ruční | TestFlight, velký generovaný testovací vault |

## Soukromí a App Store (iOS)

- Privacy manifest (`Apps/Note62-iOS/PrivacyInfo.xcprivacy`): no tracking, no collected data, see [Privacy manifest](#privacy-manifest). Data goes to model APIs only on the person’s action; App Privacy says “Data Not Collected” (check whether sending to a third-party API on the person’s request requires anything).
- Encryption: the export compliance answer is the owner’s decision, the facts are in [Export compliance](#export-compliance).
- Recenze App Store: přímá API vyžadují klíč uživatele – připravit testovací režim nebo popis pro recenzenta.

## Web note62.com

- Jednoduchý web: co aplikace umí, odkaz do App Store (iOS), stažení přímé verze (Mac), stránka s vysvětlením dobrovolné podpory ([23](23-podpora.md)), dokumentace formátu, zásady ochrany soukromí (povinné pro App Store), podpora.
- Statický hosting webu a souborů ke stažení (DMG, appcast).
