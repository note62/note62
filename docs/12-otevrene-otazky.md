# 12 – Otevřené otázky

## K rozhodnutí

| # | Otázka | Návrh |
| --- | --- | --- |
| 1 | Cenový model: zdarma / jednorázová platba / předplatné / zdarma + placené funkce (sync, agent) – **rozhodnuto (#739):** vše zdarma, Mac jen přímá distribuce, dobrovolná podpora bez placených výhod, viz [23](23-podpora.md); otevřené: posouzení DPH a podmínek platební brány | Note62 nemá serverové náklady (sync jde přes iCloud nebo vlastní úložiště uživatele), takže dává smysl jednorázová platba nebo zdarma |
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
| 12 | Vzdálený agent pro iOS: vlastní kopie vaultu na serveru, nebo vše přes ACP `fs` a MCP v telefonu | rozhodne prototyp; MCP je v každém případě jen lokální (aplikace nebo `note62d` uživatele), bez cloudového prostředníka – **rozhodnuto** |
| 13 | Stejné bundle ID pro obě Mac verze? | ověřit dopad na CloudKit a App Group |
| 14 | ~~Headless: jak se dostane k vaultu?~~ | **rozhodnuto:** `note62d` je WebDAV sync server, sync přes WebDAV je primární ([06](06-sync.md), [13](13-headless.md)) |
| 15 | Headless: smí agent přes MCP zapisovat rovnou, nebo jen návrhy do Inboxu? | rovnou, s historií verzí a auditním logem; tokeny read/write |
| 16 | Headless: připomínky úkolů přes push služby, e-mail nebo webhook? | ano, volitelně |
| 17 | Headless: webové rozhraní jen pro čtení? | později |
| 18 | Témata: volba tématu na zařízení, nebo sdílená přes vault? | na zařízení, volitelně sdílená |
| 19 | Témata: galerie komunitních témat? | později; zatím import souboru `.note62theme` |
| 20 | Zamčené poznámky: skrývat i název souboru? | ne, název zůstává viditelný (odkazy fungují); volitelně později |
| 21 | Zamčené poznámky: odemknutí pro všechny najednou, nebo každou zvlášť? | všechny na dobu relace, volba „každou zvlášť“ |
| 22 | KDF hesla (zamčené poznámky i šifrování vaultu): Argon2id (knihovna) nebo PBKDF2 (systém)? | **rozhodnuto:** Argon2id (vendorovaná referenční implementace v C, [ADR 0012](adr/0012-argon2id.md)) |
| 23 | Nezávislá kontrola kryptografie před vydáním – kdo? | otevřené |
| 24 | Kanban: ruční pořadí karet (ukládat mimo Markdown)? | ne, řazení podle termínu a priority |

## K ověření (fáze 0)

| Co | Jak |
| --- | --- |
| @plantuml/core ve WKWebView | prototyp náhledu s vlastním URL schématem; velikost bundlu, rychlost |
| Chování běžných WebDAV serverů (ETag, `If-Match`, `Depth`, ETag složek) | prototyp proti Nextcloudu, Apache, nginx, `rclone` |
| CloudKit s vypnutým iCloud Drive (až s adaptérem CloudKit) | testovací aplikace na spravovaném Macu |
| ~~Mac App Store sandbox a spuštění CLI agenta~~ | odpadlo: Mac App Store se ruší ([11](11-distribuce.md)); platí jen pro iOS |
| Copilot v ACP a `request_permission` | GitHub issue #845, ruční test |
| TextKit 2: výkon zvýraznění v dlouhé poznámce, popover u kurzoru | prototyp editoru, 1 MB soubor |
| Podmíněné zápisy (`If-Match`) u S3-kompatibilních služeb (Garage aj.) | integrační test |
| Velikost záznamu CloudKit pro malé soubory v `encryptedValues` | prototyp sync |
| Siri / App Shortcuts v češtině | test na zařízení |
| Čeština v Apple Foundation Models (`supportsLocale(cs)` je na macOS 27.2 `false`, ověřit i na jiných verzích), v rozpoznávání textu Vision a v přepisu řeči v zařízení | test na zařízení s aktuálním systémem |
| Kvalita rychlých akcí AI v zařízení (limit vstupu 4 000 znaků je odhad, kontext modelu je řádově 4 096 tokenů) | test na Macu s Apple Intelligence, kde je model stažený |
| Embeddingy pro češtinu: `NLContextualEmbedding` vs. malý model v Core ML | kvalita hledání na testovacím vaultu, velikost, rychlost |
| Kresba PencilKit uložená uvnitř PNG | prototyp: velikost, zachování dat při kopírování a synchronizaci |
| Swift na Linuxu arm64: GRDB, Hummingbird, paměť v kontejneru | build v Dockeru, měření v CI (`note62d measure`) |

## Fáze

Pořadí fází a co do které patří je v [15 – Plán prací](15-plan-praci.md).
