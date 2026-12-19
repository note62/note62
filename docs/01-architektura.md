# 01 – Architektura

## Cílové systémy

**Návrh:** minimum macOS 26 a iOS/iPadOS 18, sestavení vždy s aktuálním SDK, aby standardní ovládací prvky měly vzhled aktuálního systému.

- `CKSyncEngine` (volitelný adaptér CloudKit) vyžaduje macOS 14 / iOS 17.
- TextKit 2 v `UITextView` / `NSTextView` je použitelný od iOS 16 / macOS 13, s verzí 15/18 je ale méně obcházení chyb (neověřeno, posoudí prototyp editoru).
- Swift 6 se striktní souběžností a framework Observation.

## Moduly (Swift packages)

```
Note62/
├── Apps/
│   ├── Note62-macOS/          # AppKit + SwiftUI shell, menu, okna
│   ├── Note62-iOS/            # SwiftUI shell, iPhone + iPad
│   └── Extensions/            # Share, Widget, App Intents
└── Packages/
    ├── VaultKit/              # vault, soubory, sledování změn, bookmarky
    ├── MarkdownKit/           # tokenizér pro zvýraznění, parser rozšíření, odkazy
    ├── IndexKit/              # SQLite index (GRDB) + FTS5
    ├── EditorKit/             # obal NSTextView / UITextView, zvýraznění, našeptávání
    ├── PreviewKit/            # WKWebView, URL scheme handler, JS bundle
    ├── SyncKit/               # sync engine + adaptéry WebDAV (primární) / S3 / CloudKit
    ├── TasksKit/              # parser úkolů, opakování, notifikace, pohledy
    ├── AgentKit/              # ACP klient, přímá API, zápisy agenta
    ├── MCPKit/                # MCP server: JSON-RPC, protokol, stdio, čtecí nástroje (nad VaultKit, IndexKit, TasksKit; běží i na Linuxu)
    ├── IconKit/               # ikony Lucide: výčet `AppIcon` (běží i na Linuxu) a vektorové assety s kreslením (`IconKitUI`)
    ├── ThemeKit/              # témata: tokeny, volby, výstup pro UI, editor a CSS náhledu
    ├── LockKit/               # zamčené poznámky a šifrování: formát .n62lock, klíče, Keychain + biometrie
    ├── IntelligenceKit/       # rychlé akce AI přes poskytovatele z nastavení, přepis řeči; embeddingy, sémantické hledání a OCR jsou v IndexKit (úložiště je index)
    ├── GitKit/                # jen macOS: čtení stavu Git repozitáře (větev, změny, historie souboru, obsah ve verzi) přes libgit2 za protokolem, bez zápisu
    ├── ViewsKit/              # pohledy: tabulka, kanban, kalendář (nad IndexKit a TasksKit)
    └── SharedUI/              # společné view modely (okno, strom vaultu, otevřená poznámka, rychlé otevření, hledání, paleta příkazů), SwiftUI komponenty, barvy, písma
```

Závislosti vedou jen dolů: `EditorKit` → `MarkdownKit` + `TasksKit` (opakované úkoly v editoru) + `ThemeKit` (barvy; jen pro AppKit/UIKit část, logika se bez něj staví i na Linuxu) + `IconKit` (výčet ikon `AppIcon` pro logiku, kreslení `IconKitUI` jen pro AppKit/UIKit část), `PreviewKit` → `IconKit` (`IconKitUI`: ikona zámku v zástupném obrázku chráněné přílohy), `IndexKit` → `VaultKit` + `MarkdownKit` + `TasksKit` (identita úkolů a pohledy), `ViewsKit` → `IndexKit` + `TasksKit` + `VaultKit` + `MarkdownKit`, `SyncKit` → `VaultKit` + `LockKit` (záznamy žurnálu přechodů zámku, klíč pro obnovení a zdroj náhody pro šifrování vaultu), `SharedUI` → `VaultKit` (+ `IconKit`, který aplikacím předává dál, `EditorKit`, `PreviewKit`, `ViewsKit`, `TasksKit`, `ThemeKit`, `IndexKit`; `ViewsKit` a `PreviewKit` na `SharedUI` ani `EditorKit` nezávisí, takže cyklus nevzniká), `IntelligenceKit` → `AgentKit` + `MarkdownKit` + `TasksKit` (poskytovatelé a návrhy úprav; tagy z front matteru a ověření úkolů), `MCPKit` → `VaultKit` + `IndexKit` + `TasksKit` (`AgentKit` a `note62d` ho jen spouštějí, neimplementuje se v něm). `GitKit` nemá závislost na jiném balíčku Note62 (jen na přeložené libgit2, viz [11](11-distribuce.md#libgit2-čtení-stavu-gitu-jen-macos)); závisejí na něm jen macOS aplikace, iOS ne, a na Linuxu se nestaví. Aplikace skládají moduly dohromady. Rozšíření (Widget) používají jen `VaultKit`, `IndexKit` a `TasksKit` kvůli limitům paměti. Rozšíření Share (`Note62 Share.appex`) závisí jen na `VaultKit`, `ThemeKit` a `IconKit` (`IconKitUI`), nikdy na `SharedUI`: ten by do něj staticky přibalil téměř celou aplikaci a druhou kopii webových zdrojů `PreviewKit` (+18 MB, #869). Barvy okna si bere z tokenů `ThemeKit` (`SharePalette`).

Mimo `Apps/` a `Packages/` leží `Tools/`: samostatné Swift balíčky s příkazy (`n62`, `note62-mcp`, `gen-vault`) a **headless server `Tools/note62d`** ([13](13-headless.md)). Ten je spustitelný target (`note62d`) a knihovna `Note62dKit` (konfigurace, HTTP trasy, MCP přes Streamable HTTP, iCal), kterou testy volají bez socketu. Závisí na `MCPKit`, `VaultKit`, `IndexKit`, `TasksKit` a na Hummingbirdu; žádná z knihoven v `Packages/` na něm nezávisí. Je to balíček v `Tools/` a ne v `Packages/`, protože je to spustitelná služba s vlastním `Dockerfile`, ne sdílená knihovna; `make test` (jen `Packages/`) ho proto nespouští, testuje ho Linux job v CI.

## Vault

- Vault je obyčejná složka. Aplikace ukládá jen soubory, které uživatel vidí, a skrytou složku `.note62/`.
- **macOS:** uživatel vybere složku v `NSOpenPanel` a aplikace si uloží security-scoped bookmark (`bookmarkData(options: .withSecurityScope)`). Funguje v sandboxu i v přímé verzi.
- **iOS:** výchozí vault je v kontejneru aplikace („Na mém iPhonu / Note62“), viditelný v aplikaci Soubory (`UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`). Volitelně jde otevřít složku od jiného poskytovatele přes `UIDocumentPickerViewController` (bookmark). Synchronizaci ale zajišťuje Note62, ne poskytovatel souborů.
- Více vaultů najednou, přepínání v levém panelu. Každý vault má stabilní `vaultID` (UUID) v `.note62/vault.json`.

### Složka `.note62/`

| Soubor | Obsah | Synchronizuje se |
| --- | --- | --- |
| `vault.json` | `vaultID`, verze formátu, název, volitelně `folderRoles` (role složek, viz níže) | ano |
| `settings.json` | nastavení vaultu (složka denních poznámek, šablony, ignorované cesty); klíče `dailyFolder`, `dailyFormat`, `dailyTemplate`, `templatesFolder`, `ignore`, viz [03](03-editor.md). Aplikace ho jen čte. Čas notifikací úkolů je nastavení aplikace, ne vaultu ([07](07-ukoly.md)) | ano |
| `themes/` | vlastní témata | ano |
| `lock-keys/`, `locked.json`, `locked-folders/` | klíče a seznam zamčených poznámek a složek ([16](16-zamcene-poznamky.md)); soubory `*.lock` jsou jen dočasné zámky `flock` | zatím ne (.note62/ se nesynchronizuje, viz [06](06-sync.md)) |
| `lock-journal/` | žurnál přechodů zámku: záznamy `<čas>-<zařízení>-<UUID>.json` a `acks/<zařízení>.json`, viz [16](16-zamcene-poznamky.md) | ano (jen tato složka a její `acks/`) |
| `lock-pending/` | rozepsané přechody zámku tohoto zařízení | ne |
| `favorites.json` | oblíbené poznámky: verze formátu a pole cest od kořene vaultu (NFC) ve vlastním pořadí ([09](09-gui.md)); neplatný nebo neznámý soubor se nepřepisuje | zatím ne (jako celá `.note62/`; oblíbené jsou zatím na zařízení s vaultem a připojí se, až se bude synchronizovat `.note62/`, stejně jako uložené pohledy) |
| `views/` | uložené pohledy ([18](18-pohledy.md)) | zatím ne (jako celá `.note62/`) |
| `encryption-required` | značka povinného šifrovaného přenosu (`note62d`, [ADR 0008](adr/0008-sifrovany-prenos-note62d.md)) | ne |

Stav oken (karty, rozbalené složky) není ve vaultu, ale v UserDefaults (`workspace.<vaultID>`). Šablony jsou ve viditelné složce `Templates` vaultu (klíč `templatesFolder`). Soubory `workspace-<zařízení>.json`, `snippets/` a `templates/` kód nevytváří. Podrobný soupis je v [příručce](prirucka/03-data.md#složka-note62).

### Role složek

Strukturu vaultu Note62 nevynucuje. Uživatel může složkám přiřadit **role**, podle kterých se pak seskupují úkoly ([07](07-ukoly.md)). Role jsou v `vault.json` pod klíčem `folderRoles`:

```json
{
  "vaultID": "…",
  "formatVersion": 1,
  "name": "Moje poznámky",
  "folderRoles": { "inbox": "Inbox", "projects": "Projekty", "areas": "Oblasti", "resources": "Zdroje", "archive": "Archiv", "journal": "Deník" },
  "unusedRoles": ["journal"]
}
```

- Role jsou `inbox`, `projects`, `areas`, `resources`, `archive`, `journal` (Deník). Každá role má nejvýš jednu složku a každá složka nejvýš jednu roli. Žádná role není povinná. Když soubor přiřadí jednu složku dvěma rolím, nechá si ji role, která je dřív v pořadí `inbox`, `projects`, `areas`, `resources`, `archive`, `journal`. Neznámý klíč role se při čtení ignoruje a při zápisu zachová (novější verze aplikace).
- Role je vázaná na **cestu složky** od kořene vaultu (ne na její název). Hodnota musí být cesta existující složky bez `.`, `..` a skrytých částí; neplatná hodnota ve vlastním souboru se při čtení vynechá. Složka s rolí smí ležet i hlouběji (`Para/Oblasti`).
- **Deník (`journal`):** složka s rolí je složka denních poznámek (nahrazuje `dailyFolder` z `.note62/settings`; ten zůstává jako záloha pro starší verze a vault s vlastním `dailyFolder` bez role dostane roli na tuto složku, pokud existuje a nemá jinou). Bez role platí výchozí složka `Journal`. Role Deník jako jediná smí být **„Nepoužívat“**: klíč `unusedRoles` v `vault.json` (pole klíčů rolí; role, která má složku, v něm být nemůže). Odlišuje „nepoužívat“ od „role nepřiřazena“ (použije se výchozí složka). Při „Nepoužívat“ jsou denní poznámky vypnuté: z ribbonu zmizí ikona denní poznámky, z menu Přejít a z palety příkazy Dnes / Předchozí den / Další den a jejich zkratky; existující soubory se nemění. Přiřazení složky „Nepoužívat“ zruší a naopak. Složka denních poznámek se čte z rolí při každém použití (přejmenování, přesun a koš složky Deníku ji tedy přenastaví, stejně jako změna `vault.json` zvenku). Šablona PARA roli Deník nepřepisuje: „Nepoužívat“ i už přiřazenou složku nechá, a jinak roli dá existující složce denních poznámek (`dailyFolder`, výchozí `Journal`) místo založení nové.
- **Úkoly jen v poznámkách (`localTaskFolders`, #577):** další, odlišná role: na rozdíl od ostatních smí mít **libovolný počet složek** (revize, deník, …), proto má v `vault.json` vlastní klíč `localTaskFolders` (pole cest), ne `folderRoles`. Úkoly ze všech poznámek ve složce a v jejích podsložkách se nezobrazí v přehledech, počtech, kalendáři ani upozorněních, jako by měla každá poznámka `task_scope: local` ([07](07-ukoly.md), „Lokální úkoly“). Složka s rolí smí mít i jinou roli (třeba Archiv). Role se zapíná a vypíná v kontextové nabídce složky ve stromu (Mac, „Úkoly jen v poznámkách“ / „Zobrazit úkoly v přehledech“) a složka s rolí má u názvu malou ikonu (`list-x`); čtou a zapisují ji `Vault.localTaskFolders` a `Vault.setLocalTasks(_:enabled:)` pod stejným zámkem jako role. Cesta se přejmenováním a přesunem složky (nebo nadřazené) přepisuje stejně jako u ostatních rolí, přesun do koše roli odebere a Zpět po smazání ji nevrací. Starší build klíč neumí a při vlastním zápisu rolí ho zachová jako neznámý klíč.
- **Sdílení mezi okny:** role jednoho vaultu jsou v procesu jedno úložiště pro všechna okna téže složky (`Vault.open` se při otevření stejné složky napojí na existující a vezme z něj čerstvě načtené role). Změna role (nebo přesun složky) v jednom okně je tak hned vidět v ostatních; ta si přehledy a nastavení obnoví při nejbližším sledování `vault.json` (každé 2 s). Změna z jiného procesu nebo zařízení přijde přes soubor stejnou cestou.
- **Přejmenování a přesun:** `Vault.move(from:to:)` při přesunu složky (nebo jejího nadřazeného) přepíše cesty rolí pod ní, takže role přežije. Přesun do koše roli odebere; `Vault.restoreFromTrash(_:to:roles:)` (Zpět po smazání) ji vrátí, jen když role nemá jinou složku, není vypnutá a složku nemá jiná role. Změna mimo aplikaci (Finder, jiné zařízení bez Note62) role neopraví; cesta pak ukazuje na neexistující složku a nastavení vaultu to ukáže (role je „bez složky“), úkoly se seskupí, jako by role nebyla.
- **Archiv (`archive`):** akce Archivovat u poznámky a složky ([09](09-gui.md#archivovat-298)) je přesun do kořene složky s touto rolí (`VaultSession.archiveFolder`) přes stejný plán jako každý přesun, tedy s přepisem odkazů a s vrácením. Bez složky role (nepřiřazená, nebo složka už neexistuje; „Nepoužívat“ smí být jen role Deník) se akce nenabízí k provedení, ale vysvětlí, jak roli nastavit. Složka, která má roli, nebo obsahuje složku s rolí, se nearchivuje: role by se přesunem přenesly do archivu. Uživatel nejdřív roli přiřadí jiné složce.
- **Kompatibilita:** soubor bez `folderRoles` (starší vault) se čte jako „žádné role“ a nezmění se, dokud uživatel roli nenastaví. Formát se kvůli tomu nezvyšuje (`formatVersion` zůstává 1): starší build klíč při čtení ignoruje, ale při vlastním zápisu rolí `unusedRoles` ze souboru **zahodí** (jeho model `vault.json` ho nezná), takže se „Nepoužívat“ ztratí a denní poznámky se tam zapnou. Tato verze při zápisu rolí zachová všechny neznámé klíče nejvyšší úrovně, aby novější verze o data nepřišly.
- **Sync:** `vault.json` se synchronizuje jako ostatní soubory ve vaultu; souběžná změna rolí na dvou zařízeních jde běžným řešením konfliktů ([06](06-sync.md)).
- **Úvodní stránka (`homePage`):** nepovinný klíč `vault.json`, nastavení vaultu vedle rolí: `{"kind": "note", "path": "Cesta/Poznámka.md"}` (jedna poznámka) nebo `{"kind": "daily"}` (dnešní denní poznámka); bez klíče nebo s hodnotou, kterou nejde použít (neznámý druh, cesta absolutní, skrytá nebo mimo vault), není úvodní stránka žádná. Čte a zapisuje ji `Vault.loadHomePage()` a `Vault.setHomePage(_:)` (`HomePage` ve `VaultKit`) pod stejným zámkem jako role, takže zápis nezmění role ani neznámé klíče. Cesta poznámky se při přejmenování a přesunu poznámky nebo její složky přepisuje (`Vault.followHomePage(_:)`, volá ji `VaultSession.remapPaths` v každém okně vaultu). Poznámka, která zmizela (smazaná, v koši), zůstane v souboru jmenovaná a úvodní stránka se chová jako žádná; vrácení z koše na stejné místo ji znovu zapne. Chování v aplikaci viz [09](09-gui.md).
- **Poznámka rychlé poznámky (`quickNote`, #846):** nepovinný klíč `vault.json`, role poznámky vedle rolí složek: cesta jedné poznámky (`"Inbox/Zápisník.md"`), do které píše okno z ikony v liště menu. Uložená je odkazem na soubor, ne pevným názvem; cesta bez možného použití (absolutní, skrytá, `..`) se bere jako žádná. Čte a zapisuje ji `Vault.loadQuickNote()`, `Vault.setQuickNote(_:)` a `Vault.adoptQuickNote(_:)` (`QuickNote` ve `VaultKit`) pod stejným zámkem jako role, takže zápis nezmění role ani neznámé klíče. `adoptQuickNote` roli jen doplní, nikdy nepřepíše volbu, kterou mezitím uložilo jiné zařízení. Cestu přepisuje `Vault.move` při přejmenování a přesunu poznámky nebo její složky, takže ji sleduje i přesun, který dělá agent přes server, ne jen okno. Poznámka, která zmizela (smazaná, v koši), zůstane jmenovaná a okno ji znovu založí pod stejným názvem. Výchozí název a chování v aplikaci viz [09](09-gui.md#ikona-v-menubaru-mac-718).
- **Šablona PARA** (volitelná při zakládání vaultu): vytvoří složky a rovnou jim přiřadí role. Názvy složek jsou v jazyce aplikace: en `Inbox`, `Projects`, `Areas`, `Resources`, `Archive`, `Journal`; cs `Inbox`, `Projekty`, `Oblasti`, `Zdroje`, `Archiv`, `Deník`. Jazyk volí aplikace, VaultKit dostane názvy parametrem. Existující složka se stejným názvem se použije (nic se nepřepisuje), jméno obsazené souborem je chyba. Lokalizují se jen názvy rolí v rozhraní a názvy složek šablony.

### Koš `.trash/`

Koš leží v kořeni vaultu vedle `.note62/`, je místní pro zařízení a nesynchronizuje se (strom, sledování ani index ho nevidí). Přesun do koše zachová relativní cestu (`Notes/a.md` → `.trash/Notes/a.md`), při kolizi přidá číslo. Kdy položka do koše přišla, drží rejstřík `.trash/.trash-times.json` s připisovaným logem `.trash-times.log`; podle něj se koš po 30 dnech vysype. Podrobnosti jsou v [příručce](prirucka/03-data.md#koš-trash-a-jeho-rejstřík), chování při synchronizaci v [06](06-sync.md).

Index, stav synchronizace, historie verzí a cache náhledu **nejsou ve vaultu**. Leží v `Application Support/Note62/<vaultID>/` (`<vaultID>` je UUID vaultu malými písmeny, jedno místo ho skládá: `VaultSupportFolder` ve `VaultKit`; složka s velkými písmeny z dřívějších verzí se při prvním použití přejmenuje; index ve vlastní podsložce `index/`, aby ho šlo přestavět, aniž by se dotklo ostatních dat), aby je nepřenášela synchronizace. Liší se tím, co se smí smazat:

| Data | Smazání |
| --- | --- |
| index, cache náhledu | kdykoli, znovu se postaví ze souborů |
| stav synchronizace | jen přes „Reset synchronizace“ (příští sync porovná vše podle hashe, nic se neztratí) |
| identity úkolů (viz [07](07-ukoly.md)) | jen s indexem; po smazání dostanou úkoly nové ID a exporty (iCal, Připomínky) je založí znovu |
| **historie verzí** | **nikdy automaticky** – jsou to jediné kopie starších verzí. Mazání jen podle pravidel udržování (06) nebo výslovnou akcí „Smazat historii“ s potvrzením. Leží v podsložce `history/`, kterou úklid cache ani přestavění indexu nikdy nemaže; na iOS mimo `Caches/`, aby ji nesmazal systém. |

## Sledování změn souborů

- macOS: `FSEventStream` na kořen vaultu (s `kFSEventStreamCreateFlagFileEvents`). iOS: `NSFilePresenter` se nepoužívá; sledování je dotazování (polling) každé 2 s a při návratu do popředí porovnání s indexem podle mtime a velikosti.
- Linux (`note62d`): inotify, všude jinde záloha polling. Za protokolem `VaultWatcher` (VaultKit); `makeWatcher(.automatic)` zvolí nativní implementaci a při selhání (např. vyčerpaný limit inotify) přejde na polling.
- Událost říká jen, **kam se podívat**: `changed(cesta)` (znovu zjisti stav jedné cesty), `subtreeChanged(cesta)` (složka vznikla, zanikla nebo se přesunula/přejmenovala, projdi podstrom; při přejmenování přijde stará i nová cesta) a `rescan` (události mohly přijít o část: přetečení fronty, `MustScanSubDirs`, `UserDropped`, `KernelDropped` – porovnej celý vault, nikdy neignoruj). Sledování se zakládá dřív než úvodní průchod, aby se za startu nic neztratilo.
- **Hromadné změny zvenku** (`git pull`, `checkout`, `rebase`, `stash`: stovky souborů změněných, přidaných, smazaných a přejmenovaných během okamžiku). Session (`VaultSession`) bere proud změn přes `AsyncStream.settled(_:)` (VaultKit, `ChangeSettlingPolicy.standard`): malá dávka (pod 20 změn, typicky uložení jedné poznámky) projde hned. Větší dávka se drží, dokud 300 ms nepřijde nic nového, nejdéle 2 s (strom nezamrzne, ani když něco píše dál). Čekající dávky se sloučí do jedné: duplicity se odstraní, `rescan` pohltí vše ostatní a víc než 400 různých změn se doručí jako jediný `rescan` (jeden průchod vaultu je levnější než stat a průchod složky pro každou cestu; událost říká jen, kam se podívat, takže je to vždy správně). Tuhle jedinou dávku zpracuje strom, editor, index i synchronizace, takže stovky událostí neznamenají stovky průchodů stromem ani indexací; index navíc dál slučuje dávky, které přijdou během běhu (`follow`). Zpracování běží mimo hlavní vlákno (`OffMain`), hlavní vlákno dostane jen výsledný strom. Chování otevřené poznámky je v [03](03-editor.md). Testy: `ChangeSettlingTests` (VaultKit), `BulkChangeTests` (IndexKit, stovky změn včetně smazání a přejmenování, výsledek shodný s čerstvým indexem), `BulkExternalChangeTests` (SharedUI, FSEvents i polling).
- Symbolické odkazy se nesledují ani neprocházejí (strom je hlásí jako problém, ne jako poznámku). Složky se hlídají podle identity (zařízení + inode). Nečitelné soubory a soubory, které nejsou platné UTF-8, se nahlásí v `VaultTree.issues`, průchod kvůli nim nespadne. Cesty se porovnávají po Unicode skalárech v NFC, ne po grafémech.
- `NSFileCoordinator` se zatím nepoužívá; zápisy jsou atomické (viz Ukládání) a před přepsáním se ověřuje, že se soubor mezitím nezměnil. Koordinace s jinými procesy (Share extension, jiné aplikace) zatím není.
- Změna souboru otevřeného v editoru bez lokálních neuložených úprav se tiše načte znovu. Pokud uživatel zrovna píše, zobrazí se lišta „Soubor se změnil na disku“ s volbami Načíst / Ponechat moje / Porovnat.

## Ukládání

- Automaticky, 1 s po poslední úpravě a při ztrátě fokusu nebo přepnutí poznámky. Ruční ⌘S jen vynutí okamžitý zápis.
- Atomický zápis: dočasný soubor `.n62tmp-<UUID>` ve stejné složce, `fsync` a `renameat` relativně k deskriptoru složky (ne `replaceItemAt`). **Nová poznámka** vzniká v UTF-8 bez BOM, s konci řádků `\n` a na konci souboru s jedním `\n`. **Existující poznámka si ponechá podobu, kterou má** (rozhodnutí vlastníka, #252): BOM a konce řádků (`\n`, `\r\n`, osamocené `\r`) se při uložení nemění, aplikace mění jen to, co uživatel upravil. Pravidla (`NoteText.stored(_:like:)`, VaultKit):
  - Soubor s jedním druhem konce řádku (třeba CRLF) ho má na každém řádku, i na nově vložených.
  - Smíšené konce řádků se zachovají po řádcích: řádek, který se nezměnil, má svůj konec jako dřív (řádky se párují podle obsahu, ne podle čísla); upravený řádek si svůj konec nechá; nově vložený řádek (a poslední řádek, který konec neměl) dostane konec, který má většina řádků souboru, při shodě ten, který je v souboru první.
  - BOM se zachová, když ho soubor má. Nový soubor ho nemá nikdy.
  - Konec souboru: neprázdná poznámka končí právě jedním koncem řádku (v podobě souboru, u CRLF tedy `\r\n`), prázdné řádky na konci se odstraní. Výjimka: poznámka, jejíž poslední řádek konec neměl, ho nedostane ani po uložení, dokud ho nepřidá uživatel (stisk Enteru na konci je jeho změna a zůstane); soubor z jiného editoru tak nedostane v gitu diff „No newline at end of file“. Nová poznámka končí jedním `\n`.
  - Smíšené konce a opakované stejné řádky: řádky se párují podle obsahu, takže u více stejných řádků (prázdné řádky, `---`) se konec může přiřadit sousednímu stejnému řádku. U velké smíšené poznámky (součet řádků nově napsané a původní prostřední části na druhou přes 4 000 000) se místo diffu použije levné párování: řádky se hladově párují podle shodného obsahu ve stejném pořadí a řádky mezi shodami podle pozice, takže nezměněné řádky si konec zachovají i v dlouhém souboru. Prázdná strana se nepáruje vůbec.
  - Jedno pravidlo pro nové řádky (`NoteText.dominantLineEnding(of:)`, VaultKit) používá uložení i zápisové nástroje MCP: převažující konec (`\r\n`, `\n`, osamocené `\r`), při shodě ten, který je v textu první, bez konce `\n`.
  - Editor pracuje jen s `\n`: text při otevření i každé čtení souboru (`NoteText.withLineFeeds`, `OpenNote`) převede `\r\n` a `\r` na `\n` a odstraní BOM; podobu souboru vrací uložení. Díky tomu platí porovnání se souborem (ozvěna vlastního zápisu, sloučení změny z jiné části aplikace) stejně pro LF i CRLF poznámky.
  - Podobu bere zápis z bajtů souboru, který nahrazuje (`Vault.writeNote`, `Vault.replaceNoteKeepingForm`; u podmíněného nahrazení ze stejného čtení, které kontroluje obsah), takže se nikdy neřídí starším čtením. Uložení zamčené poznámky si pamatuje bajty prostého textu, které naposledy přečetlo nebo zapsalo (klíč k souboru zápis nemá), a řídí se jimi. Zamčená poznámka si pamatuje bajty jen tehdy, když je co zachovat (BOM, `\r`, chybějící poslední konec řádku). Zamknutí a odemknutí (aplikace i `n62 lock` / `n62 unlock`) přenášejí bajty beze změny. Synchronizace přenáší bajty a trojcestné slučování textu (`Diff3`) pracuje po řádcích včetně jejich konců, takže BOM a konce řádků zachová.
  - Zápisy, které mění jen vybrané bajty (přepis odkazů, převod zmínky na odkaz, akce úkolů z notifikací, zápisové nástroje MCP, které běží i v `note62d`), podobu zachovávají samy (`Vault.replaceNote`, bez normalizace). Zápisy celé poznámky (editor, pohledy, schválené návrhy agenta) jdou přes `NoteText.stored`.
- **Podmíněné uložení z editoru** (`Vault.writeNote(_:to:ifUnchangedFrom:)`): normalizovaný zápis jako `writeNote(_:to:)` (v podobě existujícího souboru, viz výše), ale jen když je soubor stále to, co editor naposledy načetl nebo zapsal (porovnání jako u podmíněného nahrazení níže, takže BOM a CRLF na disku změna nejsou). Neshoda je `VaultError.conflict` a nic se nezapíše. Chybějící soubor se vytvoří znovu (rozepsaný text smazané nebo přejmenované poznámky se neztratí), ale nikdy přes soubor, který mezitím vznikl. Složka nebo odkaz místo poznámky je `invalidPath`. Čtení bajtů s BOM pro úpravy, které BOM zachovávají samy, je `Vault.readNoteKeepingBOM`; úprava celé poznámky, která má jen zachovat podobu souboru, použije `Vault.replaceNoteKeepingForm(_:at:ifUnchangedFrom:)` (normalizovaný text, podoba z nahrazovaného souboru).
- **Podmíněné nahrazení** (`Vault.replaceNote(_:at:ifUnchangedFrom:)`): nahradí existující poznámku, jen když má stále obsah, který volající viděl (porovnává se po `NoteText.normalized` po bajtech UTF-8, takže konce řádků a poslední `\n` nejsou změna, ale přeskládání znaků NFC/NFD ano); jinak `VaultError.conflict` a nic se nezapíše. Používá ho (přímo, nebo přes `replaceNoteKeepingForm`) uložení z editoru (03), schvalování návrhů agenta (08), zápisy `ViewEditor` (18), přepis odkazů v `LinkRefactor`, převod zmínky na odkaz a akce úkolů z notifikací (07). Kontrola není samostatný krok před zápisem, protože jádro nemá „nahraď, jen když se nezměnilo“. Nový soubor se proto vymění s poznámkou jedním atomickým krokem (macOS a iOS `renameatx_np` s `RENAME_SWAP`, Linux `renameat2` s `RENAME_EXCHANGE`) a pak se zkontroluje, co se vyměnilo ven. Je-li to jiný obsah (někdo zapsal po první kontrole), výměna se zopakuje a jeho soubor se vrátí celý. Nejde-li vrátit (poznámka mezitím zmizela, nebo ji někdo podruhé nahradil), zůstane jeho soubor pod dočasným jménem `.n62tmp-…` místo smazání a chyba na to upozorní. Zbytkové riziko: (1) na souborovém systému nebo jádře bez výměny (FAT, exFAT, některé síťové svazky, Linux před 3.15) se obsah znovu zkontroluje těsně před obyčejným `renameat` a okno zůstává jen mezi touto kontrolou a `renameat` (mikrosekundy), úplně se zavřít nedá; (2) kdo drží starý soubor otevřený a zapíše do něj na místě až po poslední kontrole, o tom nevíme (platí u každého přejmenování); (3) při výměně zpět na zlomek okamžiku vidí čtenář nový obsah. Poznámka zamčená (`.n62lock`) obyčejný soubor nemá, takže nahrazení skončí `notFound`.

## Index (IndexKit)

SQLite přes GRDB, jedna databáze na vault (`Application Support/Note62/<vaultID>/index/index.sqlite`, režim WAL: jeden zapisovatel, libovolně čtenářů). Index je jen cache a dá se kdykoli znovu postavit ze souborů. Čtení je ve třídě `VaultIndex`, soubory čte a databázi zapisuje `VaultIndexer` (`actor`, jeden na vault a proces).

| Tabulka | Sloupce (výběr) |
| --- | --- |
| `notes` | id, **uid** (stabilní UUID poznámky), path, title, mtime, size, hash (SHA-256 textu), frontmatter (JSON) |
| `aliases` | note_id, alias (pro rozlišení odkazů) |
| `notes_fts` | FTS5 nad title + body, tokenizer `unicode61 remove_diacritics 2` (hledání „ukol“ najde „úkol“); text i dotaz v NFC |
| `headings` | note_id, level, text, line |
| `links` | from_note, target_raw, target_note (NULL = nevyřešený), target_attachment, ambiguous, kind (wikilink / markdown / embed / image), line; externí URL se neindexují |
| `tags` | note_id, tag (klíč: NFC, malá písmena), name (jak je zapsán), line; i tagy z frontmatteru |
| `tasks` | task_id (identita úkolu, viz [07](07-ukoly.md)), note_id, line, status, text, due, has_time, priority, recurrence, done_date, tags, block_id, source (řádek), parent_line |
| `attachments` | path, name, size, mtime, hash (zatím NULL), kind |
| `chunks`, `chunk_vectors` | úseky poznámek pro sémantické hledání (note_id, ordinal, line, heading, text, text_hash) a jejich vektory (BLOB, `chunk_id`); bez vektoru úsek čeká na práci na pozadí. Model vektorů je v `meta.embeddingModel`. Viz [17](17-hledani-a-ai.md) |
| `attachment_text`, `attachment_fts` | text rozpoznaný v obrázcích a přečtený z PDF (path_key přílohy, mtime, size, source, text) a FTS5 nad ním. Viz [17](17-hledani-a-ai.md) |
| `issues` | path, kind (symbolicLink / unreadable / notUTF8 / duplicateDirectory / invalidFrontmatter), message |
| `orphan_tasks`, `pending_tasks`, `pending_hints`, `removed_notes` | krátkodobá paměť identit smazaných úkolů a poznámek (1 hodina) a úkolů s novým ID čekajících na sladění na konci běhu (přežijí zrušený běh), aby přesun, který přijde jako smazání a pozdější vytvoření, zachoval identitu (klíč pro shodu je otisk SHA-256 textu a značek úkolu, ne text); `pending_hints` drží nápovědy identity od aplikace (ID, které ještě vlastní jiná poznámka) do konce běhu |

- **Aktuálnost:** při startu (`sync`) se porovná disk s indexem podle mtime a velikosti, u změněných souborů se počítá hash a poznámka se znovu zpracuje, jen když se obsah opravdu změnil. Události z `VaultWatcher` (`changed`, `subtreeChanged`, `rescan`) určují jen, kam se podívat; index vždy porovná skutečný stav disku. `sync(deep: true)` čte a hashuje všechny poznámky (zachytí i úpravu se stejnou velikostí a mtime).
- **Transakce:** mazání a soubory jsou v jedné transakci, poznámky po dávkách (výchozí 200). Každá dávka včetně přepočtu odkazů je jedna transakce, takže čtenář vidí vždy konzistentní stav; zrušená nebo selhaná indexace se zastaví mezi dávkami a další běh naváže. Parsování poznámek běží souběžně (nejvýš `activeProcessorCount`, max. 8 úloh).
- **Průběh a chyby jednotlivých souborů:** `sync` i `apply` berou `progress`, který indexer volá po skenu a po každé dávce (`IndexProgress`: fáze, zpracováno, celkem, počet vadných souborů). Každá poznámka se v dávce zapisuje ve vlastním savepointu: soubor, který databáze odmítne (omezení, příliš velká hodnota), se zapíše jako `IndexIssue` (`unreadable`) a zbytek dávky pokračuje; chyba databáze jako celku (plný disk, poškozený soubor) běh dál zastaví. Nečitelné soubory a soubory, které nejsou UTF-8, jsou `IndexIssue` už dnes a nezastaví nic. `follow` slučuje dávky událostí watcheru, které přijdou během běhu, do jednoho dalšího běhu (zkopírovaná složka přichází jako stovky událostí a každá by jinak znamenala nové porovnání regionu s diskem). Čtení z indexu se při `SQLITE_BUSY` zopakuje, takže hledání neselže kvůli zápisu indexeru. `IndexError` je `LocalizedError` s lokalizovaným textem, detail databáze je v `failureReason`. Naměřené časy a postup: PR k #534 (`LargeVaultTests`).
- **Identita poznámky:** `uid` přežije přejmenování a přesun (i celé složky). Index ji pozná podle shodného hashe obsahu u zmizelého a nově objeveného souboru, aplikace ji předá přímo přes `recordMove(from:to:)` (i při změněném obsahu). Soubor, který se po smazání objeví s jiným obsahem, je nová poznámka.
- **Poškození a verze:** databáze, kterou nejde otevřít, nesplňuje kontrolu integrity, má schéma novější verze, jinou verzi obsahu (`contentVersion`) nebo patří jinému vaultu, se smaže (jen `index.sqlite`, `-wal`, `-shm` v podsložce `index/`) a postaví znovu. Na SQLite se při otevření ověří FTS5 s `remove_diacritics 2` (na Linuxu je to systémová SQLite, viz [ADR 0005](adr/0005-linux.md)); chybějící schopnost je chyba s jasnou zprávou.
- **Migrace schématu:** přidání tabulek je migrace (`v2` přidala `chunks`, `chunk_vectors`, `attachment_text`, `attachment_fts`), ne nová `contentVersion`, aby se při aktualizaci neztratily identity poznámek a úkolů. Index po migraci nemá úseky, proto migrace zapíše `meta.chunksPending` a první běh `sync` přečte všechny poznámky znovu (bez ohledu na mtime) a značku smaže. Nový index značku nemá.
- **Nečitelné soubory:** poznámka, kterou nejde přečíst nebo není UTF-8, se neindexuje a je v `issues`; neměnný nevalidní soubor se znovu nečte. Neplatný frontmatter je jen upozornění, poznámka se indexuje.
- Vault s 10 000 poznámkami (`Tools/gen-vault --count 10000 --seed 1`) se zaindexuje za zhruba 6,5 s (macOS, Apple Silicon, release); změna jedné poznámky trvá jednotky ms, fulltext dotaz jednotky až nízké desítky ms (měření v PR F1-6).
- **Rozlišení odkazů, přejmenování a přesun:** pravidla rozlišení z [02](02-format.md) jsou jedna implementace (`LinkResolver`) se dvěma zdroji kandidátů: databází při indexaci a snímkem vaultu v paměti (`LinkSnapshot`: cesty poznámek s aliasy a cesty příloh). Nad snímkem staví `LinkRefactor` plán přejmenování a přesunu (poznámka, příloha, složka). Žije v IndexKit, protože potřebuje stejná pravidla a index (kdo na co odkazuje); soubory zapisuje přes VaultKit. `planMove` nic nezapíše a vrátí `LinkChangePlan`: přesuny a nový text každé dotčené poznámky. `apply` je jedna operace (nejdřív zápisy poznámek, potom přesuny; selže-li krok, vrátí se vše před ním) a vrací stvrzenku pro `undo`. Zápis jde přes `Vault.replaceNote`, který nemění nic mimo odkazy (konce řádků, BOM). Index má být před plánem aktuální; po `apply` (i po `undo`, které vrací stvrzenku vrácení) aplikace zavolá `recordRewrites(receipt)` (úkoly v přepsaných poznámkách si drží ID; nápovědy platí jen pro poznámku s přesně tím textem, který přepis zapsal, jinak se zahodí) a `recordMove` a pak indexaci. `recordMove` samo ID podle řádků nepřiřazuje. `apply` i `undo` ověřují SHA-256 obsahu poznámek, které se jen přesouvají (stejná funkce `noteContentHash` jako index), a odmítnou změněnou poznámku.
- Index slouží pro rychlé otevření (⌘O), hledání, našeptávání odkazů a tagů, zpětné odkazy, pohledy na úkoly, widgety a Spotlight.


## Souběžnost a stav aplikace

- `VaultStore` (`@Observable`, `@MainActor`) drží strom souborů a otevřené dokumenty.
- `Document` = jedna otevřená poznámka: text, stav uložení, verze na disku (hash), počet otevřených editorů. Jedna poznámka otevřená ve dvou kartách sdílí jeden `Document`.
- Těžká práce (indexování, sync, parsování pro náhled) běží v aktorech mimo hlavní vlákno.

## Chyby a diagnostika

- `os.Logger` s podsystémy `vault`, `index`, `sync`, `agent`.
- V Nastavení položka „Diagnostika“: export logů do zipu, přestavění indexu, reset stavu synchronizace.
- **Rozdíl indexu a disku:** `VaultIndex.compareNotes(with:)` (IndexKit) porovná poznámky v indexu s čerstvým průchodem vaultem a ke každému rozdílu dá důvod (řádek navíc v indexu: na cestě nic není, jiné psaní jména, ignorováno, symbolický odkaz, složka místo souboru, nedosažený soubor; poznámka na disku bez řádku: zatím neindexována, přeskočena s problémem, jiné psaní). Nic nemění a vrací jen cesty, ne obsah. V CLI `n62 index <vault> --check`, v aplikaci v Nastavení › Diagnostika (Mac, viz [09](09-gui.md#diagnostika-indexu-mac-575)). Za poznámku se počítá soubor s příponou `.md` v libovolné velikosti písmen v kterékoli složce vaultu včetně skrytých (`.obsidian` apod.); `.markdown`, `.md.n62lock`, `.trash`, `.git`, `.note62/`, ignorované vzory a symbolické odkazy se nepočítají. Výsledek hlásí i počet poznámek ve skrytých složkách, protože ruční počítání souborů (Finder, `find` bez tečkových složek) je vynechá, ale index je počítá.
- Bez analytiky a bez odesílání dat třetím stranám. Pády přes standardní hlášení Apple (App Store Connect u iOS / Xcode Organizer).
