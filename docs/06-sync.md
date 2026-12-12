# 06 – Synchronizace

Vault je vždy lokální složka a synchronizace je volitelná vrstva. Engine je jeden, úložiště se připojují přes adaptéry.

## Principy

- Jednotka synchronizace je soubor (cesta relativní ke kořeni vaultu).
- Synchronizuje se vše kromě `.note62/workspace-*.json`, `.DS_Store`, `.git/`, `.trash/` (volitelně) a vzorů z nastavení (obdoba `.gitignore`).
- Žádná data se neztratí tiše. Při pochybnosti vznikne kopie, nikdy se nepřepisuje.

## Stav

Stav (`SyncState`, balíček `SyncKit`) leží mimo vault v `Application Support/Note62/<vaultID>/sync/state-<otisk>/`, kde otisk je hash typu serveru a přihlášeného uživatele (jméno, access key ID): jiný uživatel téhož serveru může vidět jiné soubory, proto začíná s prázdným stavem; změna hesla stav zachová. Stav je verzovaný JSON (`state.json`, `formatVersion` 1; novější verzi starší aplikace odmítne, nečitelný nebo cizí stav = jako „Reset synchronizace“). Pro velké vaulty se může později přejít na SQLite za stejným protokolem `SyncStateStorage`. Na každý soubor jeden záznam „posledního synchronizovaného stavu“ (base):

| Pole | Význam |
| --- | --- |
| cesta (klíč) | cesta v NFC |
| hash | SHA-256 obsahu při poslední synchronizaci |
| size, modified | rychlá kontrola změny bez čtení souboru |
| remoteVersion | ETag (WebDAV, S3) nebo change tag záznamu (CloudKit) |
| recordedAt | kdy byl záznam zapsán; soubor s `modified` blíž než 2 s k němu se vždy znovu hashuje (jako „racy“ záznamy v Gitu), aby editace ve stejné vteřině neunikla |

Mimo záznamy stav drží `remoteIdentifier` (jiný server = reset stavu) a `remoteToken` (změnový token adaptéru). **Tombstony se nepoužívají:** soubor smazaný na obou stranách nemá záznam a rozhodovací tabulka s tím vystačí (smazání se po pádu dokončí znovu, protože chybějící záznam + chybějící soubor = nic).

U Markdown souborů se navíc ukládá **obsah base verze** (`base/<hash>` vedle stavu; zatím bez komprese). Umožňuje třícestné sloučení textu a je to zároveň základ historie verzí.

## Algoritmus

1. **Lokální změny:** sledování souborů (viz 01) označí změněné cesty. Při startu se porovnají mtime a velikost se stavem a u rozdílu se spočítá hash.
2. **Vzdálené změny:** adaptér vrátí seznam změn od posledního tokenu (CloudKit), nebo celý výpis s ETagy (WebDAV, S3), který se porovná se stavem.
3. **Rozhodnutí pro každý soubor** (L = lokální, R = vzdálený, B = base):

| L vs B | R vs B | Akce |
| --- | --- | --- |
| beze změny | beze změny | nic |
| změněn | beze změny | nahrát (podmíněně, `If-Match: remoteVersion`) |
| beze změny | změněn | stáhnout |
| změněn | změněn, stejný hash | jen aktualizovat base |
| změněn | změněn | **konflikt** |
| smazán | beze změny | smazat vzdáleně |
| beze změny | smazán | smazat lokálně (do koše vaultu) |
| smazán | změněn | obnovit vzdálenou verzi (změna vyhrává nad smazáním) |
| změněn | smazán | nahrát znovu (změna vyhrává nad smazáním) |

4. **Konflikt:**
   - `.md`: třícestné sloučení po řádcích (diff3 proti base). Když se změny nepřekrývají, sloučí se automaticky a uživatel uvidí jen nenápadné oznámení. Když se překrývají (nebo chybí obsah base, nebo je text příliš velký na porovnání), lokální verze zůstane a vzdálená se uloží jako `Poznámka (konflikt MacBook 2026-12-10 1530).md` (název zařízení je zařízení, které konflikt řeší; při kolizi názvu přibude číslo). Vzdálená verze se přitom zapíše do base, takže lokální verze se následně nahraje jako obyčejná změna.
   - Ostatní soubory: vždy kopie s příponou konfliktu.
   - Seznam konfliktů v okně Synchronizace, u každého porovnání verzí vedle sebe a tlačítka Ponechat moje / Ponechat vzdálené / Ponechat obě.
   - Jádro (`SyncKit`, bez UI): otevřené konflikty jsou ve stavu synchronizace (`SyncConflict`: cesta, cesta kopie, hashe základní, lokální a vzdálené verze, zařízení, čas). `SyncEngine.conflicts()` je vypíše, `detail(of:)` vrátí tři verze vedle sebe (základní jen u textu) a aktuální obsah souboru a kopie. `resolve(_:with:)` umí Ponechat moje (kopie do koše), Ponechat vzdálené (vzdálená verze nahradí lokální, kopie do koše), vlastní výsledek (`custom`) a Ponechat obě (nic se nemění, kopie je dál obyčejná poznámka). Cokoli se přepisuje nebo ruší, jde nejdřív do historie, přepis kontroluje, že se soubor mezitím nezměnil. `undoResolution(of:)` vyřešení vrátí (jen dokud má soubor to, co z něj vyřešení udělalo). Vyřešený konflikt zůstává v seznamu 30 dní spolu s obsahem verzí, potom zmizí. Konflikt vidí jen zařízení, které ho našlo; kopii dostanou ostatní jako obyčejný soubor.
5. **Přejmenování:** smazání + vytvoření se stejným hashem v jednom běhu se považuje za přesun. Vzdáleně se provede jako přesun (WebDAV `MOVE`, S3 copy + delete, CloudKit změna pole `path`), takže se znovu nenahrává obsah; platí jen když je starý soubor vzdáleně beze změny a nový vzdáleně neexistuje, prázdné soubory se za přesun nepovažují a selhání přesunu spadne zpět na smazání + vytvoření. Obráceně: pokud adaptér hlásí hash obsahu ve výpisu (`contentHash`), vzdálený přesun se na druhém zařízení provede jako lokální přesun bez stahování.
6. Podmíněné zápisy (`If-Match`, `If-None-Match: *`) zajistí, že dvě zařízení nepřepíšou stejný soubor naslepo. Selhaný podmíněný zápis = vzdálená změna, soubor jde znovu bodem 3 (nejvýš 5 pokusů, potom se cesta odloží na další běh). Adaptér bez podmíněných zápisů (capability `conditionalWrite` chybí) se před přepsáním nebo smazáním ptá `stat` (best effort).
7. **Obnova po chybě:** běh lze přerušit kdekoli (síť, pád). Stav se ukládá průběžně a po chybě; co se zapsalo, ale nezaznamenalo (např. ztracená odpověď na `PUT`), pozná další běh podle obsahu: obě strany změněné a stejný hash = jen se aktualizuje base. Změnový token se posune, jen když žádná cesta nezůstala nedokončená.
8. **Pojistka:** úplný výpis, ze kterého chybí aspoň 10 známých souborů a polovina všech, se bere za chybu serveru (`suspiciousRemoteDeletion`), nic se nesmaže, dokud to uživatel nepotvrdí. Symetricky pro lokální stranu: sken, ze kterého chybí aspoň 10 známých souborů a polovina všech (po odečtení nových souborů, tedy přejmenování), je `suspiciousLocalDeletion` (potvrzení `allowMassLocalDeletion`). Neúplný lokální sken (nečitelná složka) je chyba `LocalScanError.incomplete`, ne smazání.
   **Velikost písmen:** cesty lišící se jen velikostí písmen (`a.md`, `A.md`) jsou na case-insensitive svazku jeden soubor. Přejmenování jen velikostí písmen se na druhé straně provede jako přesun; jiná dvojice se nechá být (nic se nestáhne, nenahraje ani nesmaže) a nahlásí se v `SyncReport.collisions`. Rozhodovací tabulka bere známý vzdálený hash před verzí v obou směrech: změněná verze se shodným hashem není změna.
   **Chyby jednoho požadavku:** odmítnutí 400, 403, 409, 423 a podobně (`SyncAdapterError.rejected`) postihne jen danou cestu (`failed`), běh pokračuje; síť, 5xx, 429 a přihlášení běh ukončí.
9. **Nespolehlivé ETagy („racy“ vzdálená verze):** ETag z velikosti a času po sekundách (Apache na některých souborových systémech, Nextcloud) může zůstat stejný, když někdo v téže sekundě přepíše soubor jiným obsahem stejné velikosti. Záznam stavu proto nese `remoteRacy`, adaptér označuje čerstvé soubory (`isRacy`, viz [ADR 0003](adr/0003-webdav.md)), a dokud příznak platí, engine před rozhodnutím ověří obsah vzdáleného souboru hashem a na takový soubor nezapisuje, ani ho nemaže (cesta se odloží na další běh). Rozhodovací tabulka bere známý vzdálený hash před verzí: stejná verze, ale jiný hash = vzdálená změna.

## Engine v `SyncKit`

- `SyncEngine` (actor) pracuje jen přes protokoly: `SyncAdapter` (výpis `list(since:)` s tokenem nebo kompletní, `stat`, `read`, podmíněný `write`, `move` bez přepisu, `delete`; schopnosti `conditionalWrite`, `changeToken`, `folderVersions`, `serverSideMove`, `contentHash`), `SyncLocalStore` (implementace `VaultLocalStore` nad VaultKitem a `InMemoryLocalStore`), `SyncStateStorage` a `SyncHistory`. Adaptéry mají jména v NFC a složky skrývají.
- Rozhodovací tabulka je čistá funkce `decideSync(base:local:remote:)`, třícestné sloučení `Diff3.merge` (po řádcích, po bajtech, nad limit velikosti porovnání vrací konflikt).
- Soubory v `.note62/` (např. `settings.json`) se zatím nesynchronizují: VaultKit je přes `Vault` nevystavuje. Řeší se zvlášť, až bude potřeba.
- Testy: tabulka případů, diff3, přesuny, chyby sítě uprostřed běhu, 412 a náhodný (fuzz) test 2 až 3 zařízení se serverem v paměti. Seed je vidět ve výstupu při selhání; delší běh: `SYNCKIT_FUZZ_SEEDS=3000 SYNCKIT_FUZZ_STEPS=150 swift test --package-path Packages/SyncKit --filter fuzz`, jeden seed: `SYNCKIT_FUZZ_SEED=<seed> SYNCKIT_FUZZ_SEEDS=1`.

## Kdy se synchronizuje

- Po lokální změně s prodlevou 3 s, po návratu aplikace do popředí, pravidelně každých 5 min v popředí.
- WebDAV s `note62d`: okamžitě po oznámení přes WebSocket. CloudKit: po push notifikaci (CKSyncEngine to dělá sám).
- iOS na pozadí: `BGAppRefreshTask` (systém rozhoduje kdy), u CloudKitu navíc tiché push notifikace.
- Ukazatel stavu v horní liště: vypnuto / synchronizováno / probíhá / chyba / konflikty (viz [09](09-gui.md)).

### Napojení v aplikaci

`SyncService` (`SharedUI`, view model nad jedním `SyncEngine`) patří k `VaultSession` a startuje i končí s ní. Skutečné chování:

- **Kdy běží:** hned po otevření vaultu (je-li synchronizace zapnutá), po změnách ve vaultu s prodlevou 3 s (každá další změna prodlevu restartuje, nejpozději ale 30 s po první nezpracované změně, aby psaní nezdrželo běh donekonečna), po návratu aplikace do popředí (prodleva 3 s), periodicky po 5 minutách a na požádání („Synchronizovat teď“). Změny v `.note62/` a `.trash/` běh nespouštějí. Změny během běhu naplánují další běh. Watcher vaultu hlásí i změny, které vyvolala sama synchronizace, takže po stažení souborů následuje jeden běh navíc, který nic nenajde.
- **Chyba:** síť, 5xx a ostatní chyby běh odloží s exponenciálním odstupem 30 s, 60 s, … nejvýš 15 min (změny ve vaultu odstup neskracují). Chyba přihlášení a podezřelé hromadné smazání automatické opakování zastaví, dál čeká na uživatele (oprava přihlášení v Nastavení a „Synchronizovat teď“, u smazání „Přesto synchronizovat“, což jednorázově zapne `allowMassRemoteDeletion` a `allowMassLocalDeletion`). „Synchronizovat teď“ odstup přeskočí. Úspěšný běh odstup vynuluje.
- **Otevřená poznámka:** služba editor nikdy neobchází. Stažený soubor se zapíše do vaultu jako každá změna zvenku, watcher ho nahlásí a otevřená poznámka ho zpracuje stávajícím mechanismem (`OpenNote.diskDidChange`): bez neuložených změn ukáže nový text, s neuloženými změnami editor zachová napsaný text a nabídne dialog konfliktu (viz [03](03-editor.md)). Vlastní uložení editoru se nevrací jako změna. Na disk se přitom nic nezapisuje z editoru za jeho zády; neuložený text se nahraje až po uložení jako obyčejná lokální změna.
- **Zamčené poznámky** (`*.n62lock`) jsou pro engine obyčejné soubory, takže cestují jen zašifrované; čitelný text na disku ani na serveru nevzniká (test).
- **Účet a tajemství:** `SyncAccount` (adaptér, adresa, region, bucket, prefix, výsledek capability probe, příznak zapnuto) je soubor `account.json` vedle stavu synchronizace, tedy mimo vault a bez tajemství. Jméno a heslo (nebo access key a secret) jsou jen v Keychainu (`KeychainSyncCredentialStore`, jedna položka na vault), adaptér je čte před každým požadavkem (`WebDAVCredentialProvider`, `S3CredentialProvider`). Změna adresy zahodí výsledek probe a synchronizaci vypne, dokud se spojení znovu neotestuje; zapnout lze jen otestované spojení s uloženým přihlášením.
- **Testy** (`SharedUI`, `SyncServiceTests`, `SyncSettingsModelTests`) běží proti serveru v paměti (`MemorySyncBackend`): stavy, prodleva a její maximum, odstup, zastavení při chybě přihlášení, vypnutí a zapnutí, otevřená poznámka bez a s neuloženými změnami, `.n62lock`, žádné tajemství v souborech.
- **Okno konfliktů (Mac, F4-6):** logika je v `ConflictsModel` (`SharedUI`), v aplikaci je jen UI (`ConflictsWindow.swift`); porovnání po řádcích používá `LineDiff` z `AgentKit`, stejný diff jako návrh úpravy agenta. Model stojí na `SyncEngine` (`conflicts(includeResolved:)`, `detail(of:)`, `resolve(_:with:)`, `undoResolution(of:)`) a sám žádný soubor nezapisuje. Akce okna (seznam, náhled, vyřešení, vrácení) běží přes `SyncService.withConflictEngine`: čekají na běh synchronizace (nezruší ho), jdou jedna po druhé a během nich žádný běh nezačne (naplánovaný se spustí po nich), takže běh nikdy nedostane `alreadyRunning` a nevzniká druhý engine nad stejným stavem; změna účtu (`quiesce`) počká i na rozběhnutou akci. Engine se bere znovu při každé akci a každém opakování, nikdy se nedrží přes pauzu. Ponechat moje a Ponechat vzdálené pošlou kopii do koše vaultu a do historie, přepsaná lokální verze jde do historie, Ponechat obě nemění žádný soubor. Vyřešený konflikt zůstává v seznamu 30 dní a jde vrátit.
  - **Otevřená poznámka:** okno ji nepřepisuje za zády editoru. Před Ponechat vzdálené (a před odstraněním kopie) model nechá editor zapsat neuložené změny (`OpenNote.flushNow()`); uložený text se tak dostane do historie (`beforeConflictResolution`) a soubor, který pak engine nahradí, dojde do editoru jako každá změna zvenku (`diskDidChange`). Když se neuložené změny zapsat nepodaří nebo má editor vlastní nevyřešený konflikt, vyřešení se neprovede a okno to vysvětlí.
  - **Zamčená poznámka:** bez odemčených klíčů okno obsah žádné verze neukazuje (ani začátek zašifrovaných bajtů) a nic nečte, jen že je poznámka zamčená. Po odemčení se verze dešifrují jen v paměti. Model sleduje zámek vaultu (`VaultSession.followLock`, sledování se obnoví dřív, než model zareaguje, takže změna zámku neunikne ani během načítání): při zamknutí (⌘L, automaticky) okamžitě zahodí dešifrovaný náhled a ukáže „zamčeno“. Klíče si načítání náhledu nepamatuje, ptá se na ně až po práci enginu a stav zámku se ověří znovu před zobrazením. Při zavření okna se náhled zahodí a rozběhnuté načítání už nic neuloží (docs/16). Konflikt jde vyřešit i bez odemčení, vyřešení pracuje s bajty souboru.
  - **Konflikt vyřešený mezitím jinde** (jiné okno, běh synchronizace): akce skončí hláškou, seznam se načte znovu a nic se nezmění. Lokální soubor změněný po nalezení konfliktu se ukáže v aktuální podobě s upozorněním. Soubory, které nejsou text (obrázky, přílohy), a texty nad 1 MB nebo 20 000 řádků se nečtou ani neporovnávají (velikost uložených verzí zjistí `SyncEngine.versionSizes(of:)` bez načtení): okno ukáže jen velikost a čas každé verze a volbu (vzdálená verze podle uložené, kterou Ponechat vzdálené skutečně nainstaluje, ne podle kopie na disku; když se kopie liší nebo chybí, okno to řekne); diff se počítá mimo hlavní vlákno. Chyba uprostřed vyřešení (například kopie změněná při ukládání do historie po nahrazení souboru) vždy znovu načte seznam i náhled a hláška říká, že konflikt zůstal otevřený a nahrazená verze je v historii. Chybějící strana (poznámka smazaná nebo přesunutá na tomto Macu, i u vyřešeného konfliktu) se porovná s ničím, takže se dochovaná strana vykreslí a chybějící je označená; Ponechat moje pak nechá poznámku smazanou a vzdálenou kopii přesune do koše, Ponechat vzdálené ji vrátí. Do kontroly neuložených změn patří i editory poznámek zavřených po neúspěšném zápisu (`unsavedClosedNotes`): dokud některý zůstává neuložený, vyřešení i vrácení se odmítne s vysvětlením, protože by jeho pozdější zápis volbu přepsal. Limit velikosti a řádků platí i pro soubory na disku (aktuální kopie, lokální soubor) a pro jednostranný náhled. Vrácení vyřešení s otevřenou poznámkou ji nejdřív uloží stejně jako vyřešení.
  - Testy: `ConflictsModelTests` (`SharedUI`), `SyncServiceConflictTests` (fronta akcí okna a běhů, odložený běh, zamčený a zamykaný vault) a `ConflictTests` (`SyncKit`, velikosti verzí) proti `SyncEngine` s adaptérem a úložištěm v paměti (tři volby vyřešení, vrácení, otevřená poznámka s neuloženými změnami, zamčená poznámka, konflikt vyřešený jinde).
- **Zatím chybí:** šifrování vaultu na straně klienta, iOS (`BGAppRefreshTask`). Oznámení `note62d` přes WebSocket používají jen aplikace na platformách Apple (klient je nad `URLSession`); na Linuxu `SyncKit` klienta WebSocketu nemá a zůstává dotazování na kurzor.

## Adaptéry

### WebDAV (primární)

Implementace: `WebDAVAdapter` v `SyncKit` (`Sources/SyncKit/WebDAV/`). HTTP přes `URLSession` (na Linuxu `FoundationNetworking`) za protokolem `WebDAVTransport`, XML přes `XMLParser`, bez nové závislosti. Přihlášení Basic nebo Bearer přes `WebDAVCredentialProvider` (Keychain je na straně aplikace; heslo ani token se nikdy nevypisují). Výsledek capability probe (`WebDAVServerProfile`, JSON) se ukládá u účtu. Nezměněné podsložky adaptér přeskakuje jen tehdy, když to probe u serveru dokázal (viz níže); `note62d` rozpozná a používá jeho rozšíření (viz [13](13-headless.md)).

WebDAV je hlavní a první implementovaný způsob synchronizace. Funguje s běžnými servery (Nextcloud, ownCloud, Synology, Apache `mod_dav`, nginx s modulem dav, `rclone serve webdav`) i s headless `note62d`, který je referenčním WebDAV serverem pro Note62 (viz [13](13-headless.md)).

- Nastavení: URL, uživatel, heslo nebo app password (Keychain), kořenová složka.
- Výpis přes `PROPFIND` s `Depth: 1` rekurzivně (mnoho serverů `Depth: infinity` zakazuje), ETag a `getlastmodified`. Hlavička `Depth` se posílá vždy explicitně (bez ní se servery chovají různě).
- Nahrání `PUT` s `If-Match`, přesun `MOVE` s `Overwrite: F`. `MKCOL` a `MOVE` složek vždy s koncovým `/`.
- Optimalizace: nezměněná podsložka se přeskočí jen tehdy, když probe **prokázal**, že server mění ETag složky při změně kdekoli v jejím podstromu (`folderETagsDeep`). Probe v dočasné složce ověří, že ETag složky je stabilní, a že se změní po přepsání souboru, po vytvoření a po smazání na hloubce 2. Tři změny musí proběhnout za méně než sekundu: ETag z času v celých sekundách by se změnil i při změnách rozložených na delší dobu a nic by neprokázal, takže pomalé spojení znamená „neprokázáno“ (jen se nepřeskakuje). Podle jména serveru se nehádá a server, který ETag složky nevrací nebo jen mění mělce (běžné u souborových systémů), se prochází celý. Přeskočené složky se berou z uloženého snímku předchozího výpisu a jednou za deset běhů se projde všechno, aby případná chyba v ETagu složky nezůstala navždy. Výsledek probe se ukládá u účtu, starší záznam bez něj se bere jako „neprokázáno“. Server se může po otestování změnit (nová verze `note62d`, jiná proxy), proto se u účtu WebDAV měří znovu, když je poslední test starší než týden (`SyncSchedule.reprobeAfter`; kontrola při startu a při návratu do popředí). Měří se až po skončení běhu při startu. Selhání (offline, odmítnuté přihlášení, neočekávaný stav jako 429 nebo 5xx u zkušebního zápisu) ponechá uložený profil a horší výsledek ochrany před souběžnými zápisy se uloží až tehdy, když ho potvrdí i další měření. Zkušební složka `.note62-probe-<id>/` na serveru se při výpisu ani při změnách nikdy nebere za část vaultu a úklid proběhne i při zrušeném testu.
- **Jména souborů v NFC:** adaptér posílá i porovnává jména v NFC (macOS a iOS často vrací NFD). Jména z výpisu se normalizují, dvě jména shodná po normalizaci se hlásí jako konflikt.
- **Capability probe a minimální požadavky:** při nastavení účtu adaptér zkusí dočasný soubor a zjistí, zda server vrací a mění ETag a zda podmíněný `PUT` vrací 412. Výsledek je vidět v nastavení („ochrana proti souběžným zápisům: ano / jen částečná“). Servery bez `If-Match` nebo bez ETagu (např. `rclone serve webdav`, nginx) se podporují v omezeném režimu: před přepsáním kontrola `PROPFIND Depth: 0` a záloha předchozí vzdálené verze do historie, uživatel vidí varování. Podrobnosti, naměřené chování serverů a známá rizika (včetně kolize ETagu u Nextcloudu při dvou zápisech v téže sekundě) jsou v [ADR 0003](adr/0003-webdav.md).
- **Okamžitost:** obecný WebDAV neumí oznámit změnu. Aplikace se ptá po lokální změně, při návratu do popředí a v popředí každou minutu (nastavitelné); levný dotaz je `PROPFIND` `Depth: 0` na kořen, pokud server mění ETag kořene při změně uvnitř (Nextcloud ano), jinak plný výpis.
- **S `note62d`:** navíc endpoint „změny od kurzoru“ (bez procházení celého stromu) a WebSocket s oznámením o změně, takže se zařízení synchronizují během pár sekund. Aplikace rozšíření pozná automaticky (hlavička v odpovědi `OPTIONS`) a jinak se chová jako k obecnému WebDAV.
  - **Změny od kurzoru:** kurzor je token výpisu a ukládá se ve stavu synchronizace účtu spolu s ostatními. Engine ho posune až po úspěšném běhu, takže neúspěšný běh se opakuje od stejného místa. Adaptér pro cesty ze seznamu změn zjistí aktuální stav (`PROPFIND Depth: 0`, u složky podstrom) a smazané cesty hlásí jako smazané. Kurzor je navázaný na rozsah synchronizace (vestavěné a vlastní vzory filtru a limit velikosti souboru): po jeho změně se nepoužije a čte se vše, aby se nepřehlédla změna, která byla dřív vynechána. Soubor nad limitem nebo pravidlo `ignore` proto už nebrání uložení kurzoru. Změna druhu cesty (soubor se stal složkou a naopak) se v přírůstkovém výpisu zpracuje jako smazání původního. Odpověď serveru o jiné cestě, než na kterou se ptáme (server nerozlišující velikost písmen), se nebere jako stav té cesty a čte se vše. Nepoužitelný kurzor (server ho nezná, je starší než log, server se restartoval nebo log přetočil, `reset: true`), příliš dlouhý seznam změn nebo nepoužitelná cesta znamená **plný výpis**, a nový kurzor se vždy zjistí **před** plným výpisem, takže změna během výpisu se při dalším běhu doběhne. Chybějící endpoint (starší server) znamená totéž. Engine navíc u přírůstkového výpisu hlídá hromadné mazání stejně jako u plného.
  - **Oznámení (`ChangeNotifier`):** WebSocket na `<dav>/.note62d/notify` se stejným přihlášením jako WebDAV. Drží spojení pomocí ping (30 s), při přerušení se obnovuje s exponenciálním čekáním (1 s až 120 s) s náhodným rozptylem, a dokud spojení není, dotazuje se v intervalu (60 s) na kurzor, i uvnitř dlouhého čekání mezi pokusy (čekání se dělí na kroky nejvýš po 60 s). Oznámení nenese data: jen „něco se změnilo“. Spojení se počítá za funkční až poté, co vydrželo jeden interval pingu: server, který spojení hned zavře, tak nezpůsobí smyčku běhů po půl sekundě, ale pomalejší, rostoucí čekání. Zavře se i soket, jehož čtení nereaguje na zrušení úlohy, a to dřív, než se na něj čeká. Proud oznámení neodsouvá běh: prodleva se počítá od první změny a nepřeplánovává dřívější plánovaný běh. Ozvěna vlastního zápisu (server oznámí i změnu, kterou zařízení právě nahrálo) vyvolá jeden prázdný přírůstkový běh navíc. Spustí běh v `SyncService` (po krátké prodlevě, která sloučí dávku oznámení) a běží i během opakovaných pokusů po chybě sítě, kdy obnovené spojení běh urychlí. Neřeší nic, co vyžaduje zásah uživatele (špatné heslo). Výpadek spojení nic neztratí: po obnovení spojení se zeptá na kurzor a změny doběhne běžným během.
  - **Vlastní hlavičky:** účet WebDAV může mít pro reverzní proxy s vlastním ověřením pojmenované HTTP hlavičky (nastavení synchronizace, sekce „Vlastní hlavičky“). **Názvy** jsou v konfiguraci účtu (`account.json`), **hodnoty** v Klíčence (samostatná položka vaultu), nikdy v souboru ani v logu. Posílají se s každým požadavkem WebDAV i s WebSocketem. Zakázané jsou hlavičky protokolu a spojení a přihlášení (`Authorization`, `Host`, `Content-Length`, `If-Match`, `Depth`, `Upgrade`, `Sec-WebSocket-*` a podobné), neplatný název nebo hodnota s řídicím znakem se odmítne už při zadání; nejvýš 8 hlaviček. Test spojení i uložení účtu je posílají, takže špatná hodnota se pozná hned.
- **iOS na pozadí:** `BGAppRefreshTask`, bez push notifikací (ty by vyžadovaly server Note62). Po otevření aplikace se synchronizuje okamžitě.
- **Testy kompatibility** proti Nextcloudu, Apache, nginx a `rclone` v CI (Docker); seznam ověřených serverů v dokumentaci.

### S3 (AWS S3, Garage a další S3-kompatibilní služby)

Implementace: `S3Adapter` v `SyncKit` (`Sources/SyncKit/S3/`). HTTP přes `URLSession` (na Linuxu `FoundationNetworking`) za stejným protokolem `WebDAVTransport` jako WebDAV, XML přes `XMLParser`, podpis AWS Signature V4 vlastní implementací (`SigV4`) nad HMAC-SHA256 z CryptoKitu / swift-crypto (jako `ContentHash`). Bez AWS SDK a bez nové závislosti. Podpis je otestovaný oficiálními vektory z dokumentace AWS (`SigV4Tests`). Přihlašovací údaje (access key, secret, případně session token) přes `S3CredentialProvider` stejně jako u WebDAV: dotaz před každým požadavkem, Keychain je na straně aplikace, tajemství se nikdy nevypisují do popisů, logů ani chybových zpráv (chyba nese jen kód S3 a stavový kód, nikdy tělo odpovědi). Výsledek capability probe (`S3ServerProfile`, JSON) se ukládá u účtu.

- Nastavení: endpoint, region, bucket, prefix vaultu v bucketu, access key + secret (Keychain), adresování path-style (`https://endpoint/bucket/klíč`, Garage a většina vlastních serverů) nebo virtual-host (`https://bucket.endpoint/klíč`, AWS). Vlastní endpoint umožňuje Garage, Cloudflare R2 (`region: auto`), Backblaze B2 a další.
- Výpis: `ListObjectsV2` s prefixem `<prefix>/` (lomítko na konci, aby sourozenecká složka `vault2/` nepatřila k `vault/`) a `encoding-type=url`, strana po straně přes `NextContinuationToken`. S3 je plochý, složky se nevytvářejí ani neprocházejí. Zástupné objekty složek (klíč končí `/`), `.git`, `.trash` a dočasné objekty probe se nevypisují.
- Verze souboru je ETag (MD5 obsahu, u multipart nahrání jiný tvar; porovnává se jako neprůhledný řetězec). Sleduje obsah, takže vzdálená verze není nikdy „racy“. Obsahový hash (SHA-256) adaptér zapisuje do metadat `x-amz-meta-sha256` a vrací ho `stat`, `read` i `write`; výpis metadata nenese, proto se capability `contentHash` nenastavuje.
- Zápis `PutObject` s `If-None-Match: *` a `If-Match: <ETag>` (AWS S3 je podporuje od listopadu 2024), selhání = 412 nebo 409 (`ConditionalRequestConflict`) = `preconditionFailed`. Podporu změří probe, bez ní se adaptér chová jako omezený režim WebDAV (před přepsáním kontrola `stat` v enginu).
- Přesun: S3 nemá přejmenování, adaptér udělá `CopyObject` + `DeleteObject`. Cíl se nepřepisuje: je-li probe-ověřený `If-None-Match` na `CopyObject`, posílá se; jinak se cíl před kopií zjistí `HeadObject` (okno mezi kontrolou a kopií zůstává). Odpověď 200 s `<Error>` v těle se bere jako chyba.
- Smazání: `DeleteObject` s `If-Match`, pokud to služba umí (AWS S3 od roku 2025, probe to změří); jinak `HeadObject` a porovnání verze těsně před smazáním (okno zůstává, engine se v omezeném režimu ptá `stat` sám).
- **Jména souborů v NFC:** klíč se vždy posílá v NFC, objekt s klíčem v NFD se nevypisuje (neodpovídá žádné cestě vaultu) a hlásí se v `listingIssues()`.
- **Capability probe:** při nastavení účtu adaptér zapíše do dočasné složky v prefixu dva objekty a změří, zda ETag závisí na obsahu, zda `If-None-Match`/`If-Match` na `PutObject` vrací 412 (a s platným ETagem zapíše), zda `CopyObject` a `DeleteObject` podmínky respektují. Skončí asi 15 požadavky a objekty smaže. Selže-li, hlásí chybu účtu (špatný bucket = `notFound("bucket")`, 401/403 = `unauthorized`).
- Chyby: 403 (`AccessDenied`, `SignatureDoesNotMatch`, `InvalidAccessKeyId`, také příliš velký rozdíl hodin, `RequestTimeTooSkewed`) = `unauthorized` a běh končí; 404 `NoSuchKey` = `notFound`; 404 u `If-Match` na zmizelý objekt = `preconditionFailed`; 413 = `tooLarge`; ostatní = `server`. Podrobnosti a naměřené chování v [ADR 0006](adr/0006-s3.md).
- Testy: vektory SigV4, parsování výpisu, stránkování, chyby 412/404/403, kontrakt adaptéru stejný jako u WebDAV, fuzz se 2 až 3 zařízeními proti S3 serveru v procesu a v CI proti Garage (job „S3 (integration)“, v2.6.0; Garage podmíněné zápisy neumí, takže tam běží omezený režim). AWS S3 samotné se v CI netestuje (účet a náklady), ověřuje se ručně před vydáním.

### CloudKit (volitelný, později)

Pro uživatele, kteří nechtějí žádný vlastní server. Implementuje se až po WebDAV a S3. Nejde dohromady s headless na Linuxu (viz [13](13-headless.md)).

- Soukromá databáze uživatele, vlastní zóna `Vault-<vaultID>`, `CKSyncEngine`.
- Typ záznamu `VaultFile`: `path` (String), `hash` (String), `size`, `mtime`, `content` (CKAsset), `deleted` (Bool). Název záznamu = UUID souboru (stabilní přes přejmenování).
- Malé soubory (do 64 kB, většina poznámek) se mohou ukládat přímo v poli `encryptedValues` místo CKAsset – rychlejší. Hranici ověří prototyp (limit velikosti záznamu je 1 MB).
- Data se počítají do úložiště iCloudu uživatele, ne vývojáře.
- **Neověřeno:** zda CloudKit funguje při vypnutém iCloud Drive (např. spravovaný firemní Mac s omezeným iCloudem). Je to úkol ve fázi 0.

## Šifrování na straně klienta (volitelné)

Používá stejný formát a stejné klíče jako zamčené poznámky ([16](16-zamcene-poznamky.md)) – šifrování celého vaultu je technicky „všechny soubory zamčené“. Zamčené poznámky jdou používat i bez něj.

- Zapíná se při vytvoření synchronizace vaultu, pozdější zapnutí = znovu nahrát vše.
- Klíč vaultu: 256 bit, odvozený z hesla vaultu (Argon2id nebo scrypt, parametry ve `vault.json` na serveru), uložený v Keychainu se synchronizací přes iCloud Keychain.
- Obsah: AES-GCM (CryptoKit) po souborech. Cesty: deterministicky šifrované (AES-SIV), aby šlo hledat podle cesty bez dešifrování všeho.
- U CloudKitu je obsah šifrovaný už v `encryptedValues` a CKAsset. Vlastní šifrování navíc chrání i proti přístupu Applu bez zapnuté Advanced Data Protection.
- Zapomenuté heslo = data na serveru jsou ztracená (lokální kopie zůstávají). Aplikace to při zapnutí jasně řekne a nabídne uložit klíč pro obnovení.

## Historie verzí

- Při každém uložení `.md` souboru (nejvýš jednou za 10 min na soubor) a před každým přepsáním synchronizací se uloží snímek do `Application Support/Note62/<vaultID>/history/` (obsah deduplikovaný podle hashe, komprimovaný).
- Udržování: všechny verze 7 dní, potom 1 denně do 30 dnů, potom 1 týdně do 1 roku (návrh, nastavitelné).
- Okno Historie: seznam verzí s časem a zařízením, rozdíl proti aktuální verzi, Obnovit / Kopírovat text.
- Historie není cache: přestavění indexu ani reset synchronizace ji nemažou, smazat ji jde jen výslovnou akcí „Smazat historii“ s potvrzením (viz [01](01-architektura.md)).
- Implementace (`SyncKit`): `StoredVersionHistory` nad `FileVersionHistoryStorage` v `Application Support/Note62/<vaultID>/history/` (`index.json` ve verzi 1 a `blobs/<hash>`; obsah se ukládá jednou pro stejný hash, zatím nekomprimovaný). Snímek při uložení `recordSave` (nejvýš jednou za 10 min na soubor), snímek před přepsáním nebo smazáním synchronizací, před obnovou verze a před vyřešením konfliktu (`SyncHistoryReason`). Retence běží při zápisu nejvýš jednou za hodinu a podle nastavení `HistoryRetention` (výchozí 7 / 30 / 365 dní). Poškozený nebo novější index je chyba, nikdy se nenahrazuje prázdným.
- Obnova (`VersionRestorer`): přepsání souboru, nebo kopie vedle něj (`název (verze 2026-12-10 1530).md`). Zápis je atomický přes `SyncLocalStore` (VaultKit), přepisovaná verze se nejdřív uloží do historie a zápis selže, když se soubor mezitím změnil. Obnovený soubor je obyčejná lokální změna, příští synchronizace ji nahraje.
- Historie je **jen lokální na každém zařízení** (návrh). Synchronizovaná historie by násobila objem dat. Otevřená otázka.
- Koš vaultu: smazané soubory jdou do `.trash/` ve vaultu, automatické vysypání po 30 dnech. **Koš se nesynchronizuje** (`VaultTrash` v `SyncKit`: výpis, obnova bez přepsání existujícího souboru (`název (obnoveno).md`), vysypání po 30 dnech podle času přesunu do koše) (VaultKit `.trash` vždy ignoruje; každé zařízení má vlastní koš, vzdálené smazání pošle lokální soubor do koše a do historie). Dřívější věta „synchronizuje se“ byla v rozporu s oddílem Principy.

## Limity a chyby

- Soubor nad 100 MB se nesynchronizuje, uživatel dostane varování (limit nastavitelný).
- Při opakované chybě (síť, 5xx) exponenciální odklad. Při chybě autentizace zastavení a oznámení.
- Velké první nahrání: průběh, pauza, pokračování po přerušení.
