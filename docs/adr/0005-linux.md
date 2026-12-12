# ADR 0005 – Swift na Linuxu: GRDB, Hummingbird, inotify

Stav: navrženo (výsledek prototypu P5, issue #13)

## Kontext

Headless verze `note62d` ([13 – Headless](../13-headless.md)) má sdílet Swift balíčky (`IndexKit` …) s aplikací a běžet na Linuxu arm64 a x86_64. Bylo potřeba ověřit, že na Linuxu jdou použít GRDB s FTS5 (index, viz [01 – Architektura](../01-architektura.md)), Hummingbird jako HTTP server a inotify pro sledování změn, a kolik stojí indexace vaultu s 10 000 poznámkami.

## Co se měřilo a jak

Prototyp je v `Prototypes/Linux/` (Swift package, Swift 6 jazykový režim, GRDB 7.12.1, Hummingbird 2.29.0):

- `VaultIndex` – zjednodušený `IndexKit`: tabulky `notes`, `headings` a `notes_fts` (FTS5, `tokenize = 'unicode61 remove_diacritics 2'`), indexace po dávkách po 500 souborech v jedné transakci, `DatabasePool` (WAL),
- `InotifyWatcher` – rekurzivní inotify (`IN_CLOSE_WRITE | IN_MOVED_TO | IN_MOVED_FROM | IN_DELETE | IN_CREATE`), po změně přeindexuje soubor, nové složky přidá do sledování,
- Hummingbird: `GET /search?q=` (JSON, 20 nejlepších výsledků se snippetem, poslední token jako prefix) a `GET /health`.

Měření běželo ve workflow `.github/workflows/linux-prototype.yml` (běhy 48581441114 a 48588293333, kontejner `swift:6.4`, Swift 6.4.3) na dvou runnerech GitHub Actions: `ubuntu-24.04-arm` (aarch64, cílová platforma) a `ubuntu-24.04` (x86_64, pro srovnání). Vault: `Tools/gen-vault --count 10000 --seed 1` (10 000 poznámek, 89 příloh, 21 111 úkolů, 46 087 odkazů, 42 MB). Čas a špičková paměť indexace: `/usr/bin/time -v` (Maximum resident set size) a `VmHWM` z `/proc/self/status`. Poznámka k lokálnímu pokusu: Podman VM (QEMU, 1 CPU, 2 GB RAM) při buildu spadla a byla vypnuta, takže prototyp se v Podmanu lokálně nepodařilo sestavit; `Containerfile` je proto **jen neověřená dokumentace** (build v kontejneru ale prakticky odpovídá kroku workflow, který běží ve stejném image `swift:6.4`).

## Výsledky

| | Linux arm64 (`ubuntu-24.04-arm`) | Linux x86_64 (`ubuntu-24.04`) |
| --- | --- | --- |
| Indexace 10 000 poznámek | **5,2–6,8 s** (1 470–1 940 poznámek/s; 2 běhy) | 2,3–5,5 s (1 810–4 420 poznámek/s; 2 běhy) |
| Špičková paměť při indexaci (RSS) | **32 MB** (`time -v`: 31–32 MB) | 33–34 MB |
| Velikost indexu (SQLite) | 15,7 MB | 15,6 MB |
| RSS běžícího serveru po indexaci a dotazech (`VmHWM`) | 54–56 MB | 44 MB |
| 100 dotazů `/search` přes `curl` (včetně spuštění `curl`) | 1,25 s | 0,82 s |
| `swift build -c release` (čisté, vč. stažení závislostí) | 3 min 41 s | 3 min 57 s |

- **FTS5 funguje**: `PRAGMA compile_options` na Ubuntu 24.04 (`libsqlite3` 3.46.1) obsahuje `ENABLE_FTS5`.
- **Tokenizer `unicode61 remove_diacritics 2` funguje**: dotazy `ukol`, `úkol` i `ÚKOL` vrátí stejných 20 výsledků (limit), snippet zvýrazní „úkolu“.
- **Hummingbird** na Linuxu bez problémů, endpoint odpovídá.
- **inotify**: nově vytvořená poznámka je do ~2 s dohledatelná (test čekal 2 s, skutečná prodleva je jistě kratší, neměřeno přesněji), po smazání souboru z výsledků zmizí.
- **Paměť**: vault s 10 000 poznámkami se do cíle 100 MB RAM z [13 – Headless](../13-headless.md) vejde s velkou rezervou (do 55 MB včetně HTTP serveru). Platí pro tento zjednodušený index (bez `links`, `tags`, `tasks`) a pro soubory, které se čtou celé; plný `IndexKit` bude paměťově o něco náročnější (neověřeno). Měření v kontejneru v CI je popsané v [13 – Headless](../13-headless.md).
- **Čas**: „do pár sekund“ z [01 – Architektura](../01-architektura.md) vychází (2–5 s). Hodnoty z arm64 runneru Actions (sdílený virtualizovaný stroj, studená cache disku) je třeba brát orientačně. Čas mezi dvěma běhy kolísal (x86_64 2,3 vs. 5,5 s), takže rozdíl arm64 vs. x86_64 nelze z těchto měření vyvozovat (sdílené runnery, málo běhů).
- **Velikost image**: neměřeno (lokální build neproběhl). Odhad pro runtime image `ubuntu:24.04` + `libsqlite3-0` + binárka se statickými Swift knihovnami: desítky MB (neověřeno).

## Problémy

- Lokální Podman VM (QEMU, 1 CPU, 2 GB) na Apple Silicon na Swift buildu s NIO a GRDB nestačí; VM spadla. Pro CI i vývojáře počítat s ≥ 4 GB RAM nebo build mimo VM.
- Čistý build trvá téměř 4 minuty, hlavně kvůli závislostem Hummingbirdu (NIO, async-http-client …) a GRDB; v CI cachovat `.build`.
- `swift build` v `swift:6.4` image potřebuje `libsqlite3-dev` (v image není) a pro `/usr/bin/time` a `curl` další balíčky; v runtime image stačí `libsqlite3-0`.
- GRDB na Linuxu používá **systémový** SQLite, ne ten, který je v systému Apple. Funkce závisí na distribuci (FTS5 a `remove_diacritics 2` jsou v Ubuntu 24.04 v pořádku; `remove_diacritics 2` vyžaduje SQLite ≥ 3.27). Jiné distribuce (Alpine, RHEL, Debian stable) neověřeny.
- `Foundation` na Linuxu je `swift-corelibs-foundation`: `FileManager.enumerator` a `attributesOfItem` fungují, ale nemá `NSFileCoordinator` ani FSEvents (viz doporučení).
- Swift 6 striktní souběžnost: `InotifyWatcher` je `@unchecked Sendable` s ručním zámkem a vlastním vláknem, protože čte blokující `read()` na deskriptoru inotify.

## Doporučení

1. **`IndexKit` jde sdílet** s `note62d`: GRDB + FTS5 + `unicode61 remove_diacritics 2` je na Linuxu ověřeno. Při startu serveru ověřit schopnosti SQLite (`PRAGMA compile_options` obsahuje `ENABLE_FTS5`, zkušební `CREATE VIRTUAL TABLE … fts5`) a při selhání skončit s jasnou chybou.
2. **HTTP server: Hummingbird 2** se osvědčil, zůstává návrhem pro `note62d`. Cena je dlouhý build (cachovat).
3. **Sledování souborů za protokolem** (např. `VaultWatcher`): FSEvents na macOS, inotify na Linuxu. Prototypová implementace `InotifyWatcher` je výchozí bod; chybí řešení limitu `fs.inotify.max_user_watches` (vault s 395 složkami potřebuje zhruba 395 watchů (neměřeno přesně); velké vaulty vyžadují zvýšení limitu a zalogování chyby `ENOSPC`), slučování (debounce) událostí a rozlišení vlastních zápisů od cizích.
4. **Balíčky jádra bez Apple-only závislostí**: `VaultKit`, `MarkdownKit`, `IndexKit`, `TasksKit` a `SyncKit` nesmí importovat `AppKit`, `UIKit`, `os` (`os.Logger`), `CryptoKit` apod. bez `#if canImport`. Neověřeno pro balíčky, které ještě nevznikly; v CI přidat Linux build jejich testů (`swift test` v kontejneru `swift:6.x`).
5. **Logování** přes `swift-log` nebo vlastní tenký protokol místo přímého `os.Logger` v sdílených balíčcích (v architektuře je `os.Logger` s podsystémy; na Linuxu neexistuje).
6. **Distribuce**: statické linkování Swift stdlib (`--static-swift-stdlib`) a runtime image jen s `libsqlite3-0`; alternativně přibalit vlastní SQLite (GRDB umí buildovat s vlastním SQLite), aby chování FTS5 nezáviselo na distribuci. **Rozhodnuto vlastníkem:** přibalí se vlastní SQLite ([11](../11-distribuce.md), [13](../13-headless.md)).
7. **Dál ověřit**: paměť a doba indexace v kontejneru (workflow `note62d measure`), velikost image a build `Containerfile` mimo slabou VM, plný `IndexKit` (`links`, `tags`, `tasks`), souběh indexace a dotazů, `max_user_watches`.

## Dodatek: opravy po revizi

- **CRLF**: `\r\n` je ve Swiftu jeden `Character`, dělení podle `"\n"` nefunguje. Parser nejdřív normalizuje konce řádků (a odstraní BOM); čísla řádků zůstávají. Workflow to hlídá na `Fixtures/SampleVault/format/CRLF.md` (titul „Konce řádků CRLF“, nadpis na řádku 5) i na CRLF poznámce začínající přímo H1.
- **Přesuny složek**: složka přesunutá do vaultu se rekurzivně zaindexuje (inotify jinak hlásí jen událost samotné složky); při přejmenování nebo přesunu ven se z indexu odstraní celý podstrom a zruší se jeho watche (wd zůstává vázaný na inode a hlásil by starou cestu). Workflow ověřuje přesun dovnitř, přejmenování (včetně nové poznámky pod novou cestou) i přesun ven. Přejmenování je tedy řešeno jako odstranění starého podstromu a nové zaindexování, ne jako přesun záznamů.
- **Symbolické odkazy**: ve vaultu se nesledují. Rekurzivní procházení přeskakuje symlinky (`lstat`), každou složku navštíví jednou podle dev+inode a cestu existujícího watche nikdy nepřepíše; indexace ignoruje i symlinky na soubory. Bez toho `loop -> .` zacyklí cesty a přepíše cestu původní složky. Workflow to ověřuje (`loop -> .` ve vaultu, úprava `note.md` se hlásí pod správnou cestou). **Doporučení pro VaultKit**: symlinky nenásledovat, případně je ve vaultu zobrazit jako nepodporované; stejné pravidlo musí platit pro FSEvents i inotify.
- **Přetečení fronty inotify (`IN_Q_OVERFLOW`)**: jádro má omezenou frontu (`fs.inotify.max_queued_events`, výchozí 16 384) a při hromadném zápisu (Syncthing, `git checkout`, první synchronizace) události zahodí; takové přetečení přijde jako událost s `wd = -1`. Prototyp proto čte události ve vlákně, které je jen ukládá do paměti, a zpracovává je v druhém vlákně po dávkách (jedna transakce na dávku). Při přetečení znovu nastaví watche všech složek a provede úplné srovnání vaultu s indexem (přidá chybějící, odstraní zmizelé, přeindexuje změněné podle mtime a velikosti; úprava, která zachová velikost i mtime, se nezachytí). Workflow to ověřuje záměrným přetečením (čtecí vlákno uspané 25 s, 12 000 poznámek): index pak obsahuje všech 12 000 poznámek, smazaná poznámka zmizí a watche dál fungují. **Požadavek pro VaultKit**: watcher musí mít událost „ztracené události“ a každý konzument (index, sync) musí umět úplné srovnání se stavem na disku; platí i pro FSEvents (`kFSEventStreamEventFlagMustScanSubDirs`).
- **Kódové bloky `~~~`**: ohrazený blok začíná plotem ze 3 a více backticků nebo vlnovek (odsazení nejvýš 3 mezery) a končí plotem stejného znaku, stejné nebo větší délky; obsah bloku nejsou nadpisy. Totéž ověřuje workflow (`~~~markdown` s `# Example` před `# Actual title`, vnořené ploty různé délky a znaku, backtickový plot s backtickem v info řetězci není plot). **Požadavek pro MarkdownKit**: jeden parser s pravidly CommonMark pro ploty, který sdílí index, úkoly i náhled; žádné vlastní regulární výrazy na „je v bloku kódu“.
