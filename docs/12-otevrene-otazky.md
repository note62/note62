# 12 – Otevřené otázky

## K rozhodnutí

| # | Otázka | Návrh |
| --- | --- | --- |
| 1 | Cenový model: zdarma / jednorázová platba / předplatné / zdarma + placené funkce (sync, agent) | Note62 nemá serverové náklady (sync jde přes iCloud nebo vlastní úložiště uživatele), takže dává smysl jednorázová platba nebo zdarma |
| 2 | Úkoly: přidat „kdy začít“ (odložení do určitého dne)? | zatím ne |
| 3 | Opakování od dokončení (`every 2 weeks!`)? | ano, hodí se pro údržbu (výměna filtru, zálivka) |
| 4 | Historie verzí jen lokálně, nebo synchronizovaná? | jen lokálně |
| 5 | Zpětný zápis z Připomínek: jen odškrtnutí, nebo i termín? | jen odškrtnutí |
| 6 | Příkazy přes `/` na začátku řádku | ano, ale vypnutelné |
| 7 | Vim režim | ne v první verzi |
| 8 | Obrázky z internetu v náhledu | povolené, vypnutelné |
| 9 | Písmo UI: Inter, nebo systémové SF Pro | SF Pro pro UI (nativní vzhled), Inter jen na webu a v logu – ke zvážení proti GUI návrhu |
| 10 | Export celé složky jako statický web | později |
| 11 | Apple Watch | později |
| 12 | Vzdálený agent pro iOS: vlastní kopie vaultu na serveru, nebo vše přes ACP `fs` a MCP v telefonu | rozhodne prototyp |
| 13 | Stejné bundle ID pro obě Mac verze? | ověřit dopad na CloudKit a App Group |
| 14 | ~~Headless: jak se dostane k vaultu?~~ | **rozhodnuto:** `note62d` je WebDAV sync server, sync přes WebDAV je primární ([06](06-sync.md), [13](13-headless.md)) |
| 15 | Headless: smí agent přes MCP zapisovat rovnou, nebo jen návrhy do Inboxu? | rovnou, s historií verzí a auditním logem; tokeny read/write |
| 16 | Headless: připomínky úkolů přes push služby, e-mail nebo webhook? | ano, volitelně |
| 17 | Headless: webové rozhraní jen pro čtení? | později |
| 18 | Témata: volba tématu na zařízení, nebo sdílená přes vault? | na zařízení, volitelně sdílená |
| 19 | Témata: galerie komunitních témat? | později; zatím import souboru `.note62theme` |

## K ověření (fáze 0)

| Co | Jak |
| --- | --- |
| @plantuml/core ve WKWebView | prototyp náhledu s vlastním URL schématem; velikost bundlu, rychlost |
| Chování běžných WebDAV serverů (ETag, `If-Match`, `Depth`, ETag složek) | prototyp proti Nextcloudu, Apache, nginx, `rclone` |
| CloudKit s vypnutým iCloud Drive (až s adaptérem CloudKit) | testovací aplikace na spravovaném Macu |
| Mac App Store sandbox a spuštění CLI agenta | testovací aplikace se sandboxem, `Process` na `claude-code-acp` |
| Copilot v ACP a `request_permission` | GitHub issue #845, ruční test |
| TextKit 2: výkon zvýraznění v dlouhé poznámce, popover u kurzoru | prototyp editoru, 1 MB soubor |
| Podmíněné zápisy (`If-Match`) u S3-kompatibilních služeb (MinIO aj.) | integrační test |
| Velikost záznamu CloudKit pro malé soubory v `encryptedValues` | prototyp sync |
| Siri / App Shortcuts v češtině | test na zařízení |
| Swift na Linuxu arm64: GRDB, Hummingbird, paměť na Raspberry Pi | build v Dockeru, běh na Pi |

## Fáze

Pořadí fází a co do které patří je v [15 – Plán prací](15-plan-praci.md).
