# 01 – Architektura

## Cílové systémy

**Návrh:** minimum macOS 15 a iOS/iPadOS 18, sestavení vždy s aktuálním SDK, aby standardní ovládací prvky měly vzhled aktuálního systému.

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
    ├── AgentKit/              # ACP klient, přímá API, schvalování změn
    ├── ThemeKit/              # témata: tokeny, volby, výstup pro UI, editor a CSS náhledu
    ├── LockKit/               # zamčené poznámky a šifrování: formát .n62lock, klíče, Keychain + biometrie
    ├── IntelligenceKit/       # AI v zařízení, embeddingy a sémantické hledání, OCR, přepis řeči
    ├── ViewsKit/              # pohledy: tabulka, kanban, kalendář (nad IndexKit a TasksKit)
    └── SharedUI/              # společné view modely (okno, strom vaultu, otevřená poznámka), SwiftUI komponenty, barvy, písma
```

Závislosti vedou jen dolů: `EditorKit` → `MarkdownKit` + `ThemeKit` (barvy; jen pro AppKit/UIKit část, logika se bez něj staví i na Linuxu), `IndexKit` → `VaultKit` + `MarkdownKit`, `SyncKit` → `VaultKit`, `SharedUI` → `VaultKit` (+ `EditorKit`, `PreviewKit`, `ThemeKit`). Aplikace skládají moduly dohromady. Rozšíření (Share, Widget) používají jen `VaultKit`, `IndexKit` a `TasksKit` kvůli limitům paměti.

## Vault

- Vault je obyčejná složka. Aplikace ukládá jen soubory, které uživatel vidí, a skrytou složku `.note62/`.
- **macOS:** uživatel vybere složku v `NSOpenPanel` a aplikace si uloží security-scoped bookmark (`bookmarkData(options: .withSecurityScope)`). Funguje v sandboxu i v přímé verzi.
- **iOS:** výchozí vault je v kontejneru aplikace („Na mém iPhonu / Note62“), viditelný v aplikaci Soubory (`UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`). Volitelně jde otevřít složku od jiného poskytovatele přes `UIDocumentPickerViewController` (bookmark). Synchronizaci ale zajišťuje Note62, ne poskytovatel souborů.
- Více vaultů najednou, přepínání v levém panelu. Každý vault má stabilní `vaultID` (UUID) v `.note62/vault.json`.

### Složka `.note62/`

| Soubor | Obsah | Synchronizuje se |
| --- | --- | --- |
| `vault.json` | `vaultID`, verze formátu, název | ano |
| `settings.json` | nastavení vaultu (složka denních poznámek, šablony, výchozí čas notifikací) | ano |
| `themes/`, `snippets/` | vlastní témata a CSS úryvky pro náhled | ano |
| `templates/` | jen pokud uživatel nechce šablony ve viditelné složce | ano |
| `workspace-<zařízení>.json` | otevřené karty, rozbalené složky | ne |

Index, stav synchronizace, historie verzí a cache náhledu **nejsou ve vaultu**. Leží v `Application Support/Note62/<vaultID>/`, aby je nepřenášela synchronizace. Liší se tím, co se smí smazat:

| Data | Smazání |
| --- | --- |
| index, cache náhledu | kdykoli, znovu se postaví ze souborů |
| stav synchronizace | jen přes „Reset synchronizace“ (příští sync porovná vše podle hashe, nic se neztratí) |
| identity úkolů (viz [07](07-ukoly.md)) | jen s indexem; po smazání dostanou úkoly nové ID a exporty (iCal, Připomínky) je založí znovu |
| **historie verzí** | **nikdy automaticky** – jsou to jediné kopie starších verzí. Mazání jen podle pravidel udržování (06) nebo výslovnou akcí „Smazat historii“ s potvrzením. Leží v podsložce `history/`, kterou úklid cache ani přestavění indexu nikdy nemaže; na iOS mimo `Caches/`, aby ji nesmazal systém. |

## Sledování změn souborů

- macOS: `FSEventStream` na kořen vaultu (s `kFSEventStreamCreateFlagFileEvents`). iOS: `NSFilePresenter` na složku a při návratu do popředí porovnání s indexem podle mtime a velikosti.
- Linux (`note62d`): inotify, všude jinde záloha polling. Za protokolem `VaultWatcher` (VaultKit); `makeWatcher(.automatic)` zvolí nativní implementaci a při selhání (např. vyčerpaný limit inotify) přejde na polling.
- Událost říká jen, **kam se podívat**: `changed(cesta)` (znovu zjisti stav jedné cesty), `subtreeChanged(cesta)` (složka vznikla, zanikla nebo se přesunula/přejmenovala, projdi podstrom; při přejmenování přijde stará i nová cesta) a `rescan` (události mohly přijít o část: přetečení fronty, `MustScanSubDirs`, `UserDropped`, `KernelDropped` – porovnej celý vault, nikdy neignoruj). Sledování se zakládá dřív než úvodní průchod, aby se za startu nic neztratilo.
- Symbolické odkazy se nesledují ani neprocházejí (strom je hlásí jako problém, ne jako poznámku). Složky se hlídají podle identity (zařízení + inode). Nečitelné soubory a soubory, které nejsou platné UTF-8, se nahlásí v `VaultTree.issues`, průchod kvůli nim nespadne. Cesty se porovnávají po Unicode skalárech v NFC, ne po grafémech.
- Zápisy z aplikace jdou přes `NSFileCoordinator`, aby se nehádaly s jinými procesy (Share extension, jiné aplikace).
- Změna souboru otevřeného v editoru bez lokálních neuložených úprav se tiše načte znovu. Pokud uživatel zrovna píše, zobrazí se lišta „Soubor se změnil na disku“ s volbami Načíst / Ponechat moje / Porovnat.

## Ukládání

- Automaticky, 1 s po poslední úpravě a při ztrátě fokusu nebo přepnutí poznámky. Ruční ⌘S jen vynutí okamžitý zápis.
- Atomický zápis (dočasný soubor + `replaceItemAt`). Konce řádků `\n`, kódování UTF-8 bez BOM, na konci souboru jeden `\n`.

## Index (IndexKit)

SQLite přes GRDB, jedna databáze na vault. Index je jen cache a dá se kdykoli znovu postavit ze souborů.

| Tabulka | Sloupce (výběr) |
| --- | --- |
| `notes` | id, path, title, mtime, size, hash, frontmatter (JSON) |
| `notes_fts` | FTS5 nad title + body, tokenizer `unicode61 remove_diacritics 2` (hledání „ukol“ najde „úkol“) |
| `headings` | note_id, level, text, line |
| `links` | from_note, target_raw, target_note (NULL = nevyřešený), kind (wikilink / md / embed), line |
| `tags` | note_id, tag, line |
| `tasks` | note_id, line, status, text, due, has_time, priority, recurrence, done_date, tags |
| `attachments` | path, name, size, hash, kind |

- Při startu se porovnají mtime a velikost, přeindexují se jen změněné soubory.
- Parsování běží na pozadí v `actor` s omezenou souběžností. Vault s 10 000 poznámkami by se měl poprvé zaindexovat do pár sekund (neověřeno).
- Index slouží pro rychlé otevření (⌘O), hledání, našeptávání odkazů a tagů, zpětné odkazy, pohledy na úkoly, widgety a Spotlight.

## Souběžnost a stav aplikace

- `VaultStore` (`@Observable`, `@MainActor`) drží strom souborů a otevřené dokumenty.
- `Document` = jedna otevřená poznámka: text, stav uložení, verze na disku (hash), počet otevřených editorů. Jedna poznámka otevřená ve dvou kartách sdílí jeden `Document`.
- Těžká práce (indexování, sync, parsování pro náhled) běží v aktorech mimo hlavní vlákno.

## Chyby a diagnostika

- `os.Logger` s podsystémy `vault`, `index`, `sync`, `agent`.
- V Nastavení položka „Diagnostika“: export logů do zipu, přestavění indexu, reset stavu synchronizace.
- Bez analytiky a bez odesílání dat třetím stranám. Pády přes standardní hlášení Apple (App Store Connect / Xcode Organizer).
