# 06 – Přehled rozhodnutí (ADR)

Záznamy rozhodnutí jsou v [`docs/adr/`](../adr/). Tabulka shrnuje jejich stav, jak ho uvádí samotný dokument, a jak se k němu má kód na `main`. U ADR ve stavu návrhu rozhoduje vlastník.

| ADR | Téma | Stav v dokumentu | Kód na `main` |
| --- | --- | --- | --- |
| [0001](../adr/0001-editor.md) | Editor na TextKit 2 (prototyp P1) | návrh k potvrzení (issue #9) | Přijato v praxi: `EditorKit` stojí na TextKit 2 na Macu i iOS. Odchylky od doporučení: výběr data je SwiftUI panel místo `NSDatePicker`, zvýraznění na začátku 20 000 jednotek UTF-16 místo 120 řádků, kroužky úkolů v editoru nejsou. |
| [0002](../adr/0002-nahled.md) | Náhled ve `WKWebView` (prototyp P2) | návrh k potvrzení (issue #10) | Přijato v praxi: `PreviewKit` + `Web/`. Verze knihoven odpovídají `Web/package.json`. Posun náhled → editor a export, které ADR uvádí jako nezapojené, už existují. |
| [0003](../adr/0003-webdav.md) | WebDAV: chování serverů a minimální požadavky (prototyp P3) | návrh (issue #11) | Implementováno: `WebDAVAdapter` se sondou schopností. CI testuje Apache a rclone (oddíl „Otevřené otázky“ to ještě uvádí jako nepřidané). Nahrávání ze souboru (doporučení 10) není: tělo je v paměti. |
| [0004](../adr/0004-sandbox-agent.md) | Sandbox Mac App Store a spuštění CLI agenta (prototyp P4) | návrh k potvrzení (issue #12) | Částečně: přímá verze bez sandboxu existuje (`Note62-macOS-Direct`) a spouští agenty přes `Process`. Volitelná cesta přes `NSUserUnixTask` v App Store verzi implementovaná není a po zrušení Mac App Store už nebude (#739); sandboxovaný build lokální agenty odmítne. MCP pro agenta řeší smyčkový HTTP server (otevřená otázka ADR). |
| [0005](../adr/0005-linux.md) | Swift na Linuxu: GRDB, Hummingbird, inotify (prototyp P5) | navrženo (issue #13); bod 6 „rozhodnuto vlastníkem“ (vlastní SQLite) | Implementováno: `note62d` na Hummingbird 2, vlastní SQLite 3.55.0 v image, `InotifyWatcher`, Linux job v CI. |
| [0006](../adr/0006-s3.md) | S3 adaptér: podpis, podmíněné zápisy, přesun | návrh (issue #50) | Implementováno: `S3Adapter`, vlastní SigV4, sonda; CI proti Garage. AWS S3 a další služby neověřené. |
| [0007](../adr/0007-sifrovani-vaultu.md) | Šifrování vaultu na straně klienta | návrh, k potvrzení vlastníkem (issue #198) | Implementováno: jádro v SyncKit (#274), nastavení na Macu (#305) i iOS a volitelné sdílení klíče přes iCloud Keychain. |
| [0008](../adr/0008-sifrovany-prenos-note62d.md) | `note62d` v režimu šifrovaného přenosu | návrh, k potvrzení vlastníkem (issue #308) | Implementováno: server (#310) a převod zařízení, výzva k heslu a upozornění u vzdáleného agenta v aplikaci (#314). Ověření v provozu zbývá (#311). |
| [0009](../adr/0009-postkvantove-baleni-klice.md) | Zamčené poznámky – hybridní postkvantové zabalení datového klíče (X-Wing) | navrženo; swift-crypto 4 pro Linux potvrzeno (issue #307, #603) | Implementováno jádro (#322): sada `HPKE-XWING` v LockKit, nové páry hybridní (minimum macOS 26 / iOS 26), starší klasické páry se dál čtou a nastavení na ně upozorní, `n62 lock` totéž. Převod stávajících párů (`LockKeyFile.upgradingToHybrid`) existuje jen v knihovně, UI ani `n62` ho nevolají. Na Linuxu je hybridní sada přes swift-crypto 4 (#603). |
| [0010](../adr/0010-graphviz-markmap.md) | Graphviz a Markmap v náhledu, WebAssembly a CSP | přijato (issue #401) | Implementováno: `Web/` a `PreviewKit`. |
| [0011](../adr/0011-ikony-lucide.md) | Ikony jen z Lucide | přijato (rozhodnutí vlastníka, issue #504) | Implementováno: ikony kreslí `IconKit` podle výčtu `AppIcon`, SF Symbols kód nepoužívá. |
| [0012](../adr/0012-argon2id.md) | Argon2id jako KDF hesla zamčených poznámek | rozhodnuto vlastníkem a provedeno (issue #600, #621) | Implementováno: `LockKit/Argon2id.swift`, používá ho i šifrování vaultu; PBKDF2 se nečte. |
| [0013](../adr/0013-widget-checking.md) | Odškrtnutí úkolu a návyku ve widgetu | přijato (issue #1354) | Implementováno: `Apps/Note62-iOS-Widgets`, `Apps/Note62-iOS/TaskCheckTakeover.swift`. |
| [0014](../adr/0014-agent-channel-encryption.md) | Šifrování spojení se vzdáleným agentem | přijato (issue #1090) | Implementováno: `AgentChannel` v SyncKit, `note62d` i aplikace. |
| [0015](../adr/0015-journals.md) | Deníky | přijato (rozhodnutí vlastníka, issue #1289) | Implementováno: značky a jejich synchronizace, zámek jednoho deníku, agenti a úkoly, obrazovky na Macu, iPhonu a iPadu, návrhy pro nový zápis (iPhone a iPad, jen s oprávněním Journaling Suggestions) a export deníku do PDF. |

## Body čekající na potvrzení vlastníkem

### Obecně

- **ADR 0001, 0002, 0004:** potvrdit celé rozhodnutí („návrh k potvrzení“). U 0001 a 0002 jde fakticky o schválení stavu, který už v kódu je.
- **ADR 0003, 0006:** stav „návrh“, přestože adaptéry jsou hotové a testované; rozhodnout o přijetí.
- **ADR 0004:** odpadlo, Mac App Store se ruší (#739); Mac je jen přímá verze s lokálními agenty přes `Process`.
- **ADR 0005:** stav „navrženo“; rozhodnutý je jen bod o přibalené SQLite.

### ADR 0007 – šifrování vaultu

Oddíl „Rozhodnutí k potvrzení vlastníkem“ v ADR uvádí 17 bodů; do potvrzení platí konzervativní varianta, která je v kódu:

1. AES-GCM-SIV místo AES-SIV pro názvy cest.
2. (nahrazeno #621) Argon2id místo PBKDF2-HMAC-SHA256.
3. Vlastní formát souboru (`N62E`) místo `.n62lock` a oddělené klíče od zamčených poznámek.
4. Vrácení starší verze a smazání serverem se nepozná (ochrana až ve verzi 2 formátu).
5. Název hlavičky `n62-vault.json` místo `vault.json`.
6. Závislost `SyncKit` → `LockKit`.
7. Limit názvu 175 B UTF-8 (S3 klíč do 1024 B).
8. Zapnutí jen na prázdném úložišti.
9. Změna hesla neodvolá klíč vaultu.
10. Klíč v Keychainu ve výchozím stavu jen na zařízení; sdílení přes iCloud Keychain je volba uživatele (#306).
11. Síla hesla aspoň 12 znaků a 5 různých.
12. Šifrování nejde vypnout.
13. Synchronizace po založení čeká na potvrzení uloženého klíče pro obnovení.
14. Šifrování nejde zapnout za běhu nešifrované synchronizace.
15. Nový klíč pro obnovení vyžaduje potvrzení.
16. Příznak `isEncrypted` v `account.json`.
17. Oznámení `note62d`, dotaz na kurzor a zkouška spojení jdou mimo šifrovací vrstvu.

### ADR 0008 – šifrovaný přenos `note62d`

Body označené **K POTVRZENÍ** v textu ADR:

1. Čitelný soubor `n62-vault.json` v kořeni vaultu se v tomto režimu nesynchronizuje (kolidoval by s hlavičkou).
2. Obecný WebDAV klient bez šifrování (Finder, rclone) takový server nepřečte; `MOVE` vrací `405`.
3. Heslo pro `init` aspoň 12 znaků (víc server neověří).
4. `init` zapisuje klíč do `key_file`, cíl musí být zapisovatelný (tajemství kontejneru jen ke čtení se použije zkopírováním).
5. Výchozí `required = false`; povinnost po `init` drží značka `.note62/encryption-required`.
6. Strop paměti při souběhu (až zhruba 12 × `max_request_bytes`); pro slabší stroj snížit `max_request_bytes`.
7. Výchozí `header_writes = true` (změna hesla z klienta funguje, ale prostředník může hlavičku znehodnotit).
8. Server nemůže ověřit zabalení klíče v nové hlavičce, jen že patří k témuž vaultu.
9. Převzetí stavu synchronizace platí jen pro přechod z nešifrovaného účtu na šifrovanou vrstvu téhož úložiště; smazání na serveru mezi zapnutím a převodem se nepřenese (soubor se vrátí).
10. Aplikace nikdy sama nepřejde na čitelný přenos, ani když server šifrování vypne; uživatel musí odebrat přihlašovací údaje a nastavit synchronizaci znovu.

### ADR 0009 – postkvantové zabalení klíče

Oddíl „K potvrzení vlastníkem“ v ADR:

1. **swift-crypto 4.x: potvrzeno vlastníkem (#603), provedeno.** Rozsah verzí je `"4.0.0"..<"5.0.0"` v `LockKit`, `SyncKit` a `IndexKit`; hybridní sada jde i na Linuxu (`note62d`, `n62`, CI).
2. **Klasické páry na starších systémech:** zda je později (až bude UI převodu) zakázat a nechat jen hybridní pár s minimem macOS / iOS 26. Rozhodnuto minimem: macOS 26 (#601) a iOS 26 (#1108), aplikace zakládají jen hybridní pár.
3. **Oznámení nekompatibility:** starší verze aplikace vault s hybridním párem neotevřou; je potřeba to oznámit uživatelům.

Bod 5 ADR (Argon2id odložen) přebírá [ADR 0012](../adr/0012-argon2id.md): Argon2id je od #600 hotové. ADR 0009 dál výslovně ponechává jako samostatnou práci UI převodu, průchod všemi zamčenými soubory včetně příloh a příkaz `n62` pro převod.

### Otevřené otázky mimo ADR

Seznam rozhodnutí a ověření, která nejsou ADR, je v [`docs/12-otevrene-otazky.md`](../12-otevrene-otazky.md).
