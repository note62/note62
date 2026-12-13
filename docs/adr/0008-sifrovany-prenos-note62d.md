# ADR 0008: `note62d` v režimu šifrovaného přenosu (server drží klíč, MCP funguje)

- Stav: návrh, k potvrzení vlastníkem (issue #308; navazuje na [ADR 0007](0007-sifrovani-vaultu.md), issue #198)
- Datum: 2026-12-13

## Kontext

Šifrování vaultu na straně klienta (ADR 0007) a serverové funkce `note62d` (index, MCP, iCal, vzdálení agenti; [13](../13-headless.md)) se vylučují: server, který obsah nepřečte, nad ním nemůže nic dělat. Chybí režim pro případ, kdy uživatel serveru věří, ale cestě k němu ne: mezi klientem a serverem stojí prostředník, který TLS ukončuje a obsah vidí (TLS inspekce v síti, reverzní proxy cizího provozovatele).

Rozhodnutí níže označená **K POTVRZENÍ** jsou místa, kde jsem při čtení kódu zvolil konzervativní variantu; do potvrzení platí.

## Rozhodnutí

### 1. Tři režimy

| Režim | Co jde po síti | Co vidí server | Serverové funkce |
| --- | --- | --- | --- |
| **Bez šifrování** (výchozí) | čitelné, jen TLS | všechno | ano |
| **Šifrovaný přenos** (tento ADR) | šifrované klíčem vaultu (formát ADR 0007) | všechno (drží klíč, data ukládá čitelně) | ano, MCP/iCal/agenti jen přes TLS |
| **Plné šifrování** (ADR 0007) | šifrované | jen šifrovaný obsah a metadata | ne (server je slepý) |

Režim je vlastnost vaultu na serveru, ne klienta: klient se jen připojí k serveru, který se mu jeví jako šifrované úložiště.

### 2. Server se jeví jako šifrované úložiště podle ADR 0007

Synchronizační rozhraní (WebDAV `/dav/` a rozšíření `.note62d/changes`) navenek:

- vrací v kořeni hlavičku `n62-vault.json` (obsah ze souboru serveru, čitelná, bez tajemství),
- vrací názvy jako tokeny (`VaultCrypto.encryptPath`, AES-256-GCM-SIV vázané na cestu rodiče) a obsah ve formátu souboru ADR 0007 (`N62E`, čerstvá sůl při každé odpovědi, AAD s cestou),
- při zápisu název dešifruje, obsah otevře a uloží čitelně přes stejnou vrstvu úložiště (`DAVStore`), jakou používá nešifrovaný WebDAV; soubor, který se pro svou cestu neotevře (jiná cesta, jiný klíč, poškozený), se nezapíše (`400`).

Klient je beze změny: `EncryptedSyncAdapter` nad `WebDAVAdapter` se připojí stávající cestou „server je šifrovaný → heslo“ (`VaultEncryption.unlock`). Kryptografie je ze `SyncKit` (`VaultTransportCipher`, veřejné rozhraní nad týmiž funkcemi, které používá `EncryptedSyncAdapter`); nic se neduplikuje.

**Verze a ETag** jsou verze serveru (velikost, čas změny a inode čitelného souboru), nezávisí na náhodné soli. Podmíněné zápisy (`If-Match`, `If-None-Match`) se tedy vyhodnocují nad čitelným souborem beze změny. Velikost ve výpisu je velikost čitelného souboru plus 53 B režie, klient odečte totéž. **Token téhož souboru je pořád stejný** (názvy se šifrují deterministicky z klíče vaultu), takže výpis, kurzor změn i `If-Match` na klientovi souhlasí; náhodná je jen sůl v obsahu, která se do verze nepromítá.

Kurzor změn a oznámení (`notify`) fungují dál. Log změn zůstává v čitelných cestách, ven jde jako tokeny; oznámení nenese cesty, takže se nemění.

Hlavička se v log změn zapisuje jako `n62-vault.json`, takže klient po změně hesla na jiném zařízení hlavičku znovu ověří.

### 3. Co klient po cestě nikdy neuvidí a co je výjimka

- **Sonda klienta** (`.note62-probe-<uuid>`, `WebDAVAdapter.probe`) se obslouží **mimo vault**: v dočasné složce `encryption/probe/` ve stavové složce (server ji při startu vyprázdní), vlastním `DAVStore` a vlastním logem změn, takže z ní nic neskončí ve vaultu ani v kurzoru změn. Projde jen přesný tvar sondy (složka s malým UUID, `probe.txt`, `sub`, `sub/deep.txt`, `sub/new.txt`) s tělem do 1 KiB. Složek sondy je najednou nejvýš 16 a starší než 10 minut se mažou při příchodu nové (jinak by klient, který je dělá bez konce, zaplnil disk); další dostane `503`; cokoli jiného pod `.note62-probe-` (jiná hloubka, jiný název, velké tělo, velká písmena v UUID) je odmítnuto a čitelný obsah z vaultu pod takovým názvem se neotevře. Sondu klient potřebuje, aby změřil chování serveru (podmíněné zápisy, ETagy); bez ní by tiše ztratil ochranu podmíněných zápisů.
- **Skryté složky:** `.git` a `.trash` (klient je u nešifrovaného WebDAV vynechává sám podle názvu; po zašifrování už název nepozná) a čitelný soubor pojmenovaný `n62-vault.json` v kořeni vaultu (kolidoval by s hlavičkou) se klientům nevypisují a nejdou číst ani zapsat. **K POTVRZENÍ:** soubor `n62-vault.json` v kořeni vaultu se v tomto režimu nesynchronizuje.
- Název delší než 175 B (UTF-8) nebo takový, který se nedá zašifrovat, se nevypíše (jako u ADR 0007 chyba jedné cesty, ostatní se synchronizují). Na souborovém systému, který drží bajty názvu (Linux), se nevypíše ani název, který není v NFC (klient by ho nedokázal oslovit); na macOS se normalizuje. **Nevypsaný název se nehlásí mlčky**: server o něm jednou za běh zapíše varování do logu (cesta, ne obsah), počet je v `/metrics` (`note62d_encryption_unlistable_names`, jen u vaultu v tomto režimu) a `note62d encryption status` je vypíše (prvních 20) i s počtem. Takový soubor se nesynchronizuje, dokud se nepřejmenuje; kdo ho má jen na serveru (agent, jiný program), by si jinak nevšiml, že ho zařízení nemají.
- `MOVE` se v tomto režimu neprovádí (`405`) a `Allow` v odpovědi na `OPTIONS` ho nenabízí: obsah je svázaný s cestou a klient ho kvůli tomu nepoužívá (`EncryptedSyncAdapter` hlásí přesun jako čtení, zápis a smazání). **K POTVRZENÍ:** obecný WebDAV klient bez šifrování (Finder, rclone) takový server nepřečte, což je záměr.

### 4. Klíč a hlavička na serveru

- **Nastavení jen u serveru, mimo síť.** `note62d encryption init|status|password|disable` (`--vault <jméno>`, `--config`). Žádné nastavování klíče přes HTTP; heslo jde z klienta měnit jen hlavičkou (bod 5) a majitel to může zakázat.
- `init` bere heslo ze standardního vstupu (na terminálu dvakrát, bez ozvěny) nebo z `--password-file`, vytvoří klíč vaultu a hlavičku (`VaultEncryption.makeVault`: PBKDF2-HMAC-SHA256, 600 000 iterací, klíč pro obnovení 24 slov) a **klíč pro obnovení vypíše jen na konzoli**. Jde i na serveru, kde už data jsou: zůstávají čitelně na disku, mění se jen, co vidí klienti (ale klienti, kteří se synchronizovali bez šifrování, musí se nastavit znovu, viz bod 7). **K POTVRZENÍ:** heslo musí mít aspoň 12 znaků. Hlavička je pro prostředníka veřejná (to je důvod šifrování), takže slabé heslo se uhodne offline; délka je jediné, co server ověří. Aplikace v části 2 ADR 0007 vynutí sílu hesla sama.
- Server ukládá **klíč vaultu, ne heslo**. Složka `encryption/` ve stavové složce vaultu (mimo vault: [13](../13-headless.md) už vyžaduje, aby stavová složka ležela mimo každý vault): `n62-vault.json` (hlavička, kterou klienti dostávají), `n62-vault.json.original` (hlavička, kterou udělal `init`; **nikdy se nepřepíše**, ani zápisem z klienta), `headers/` (každá hlavička, kterou klient nahradil, posledních 20), `headers.seen` (otisky všech uložených hlaviček bez omezení, bod 5), `header.lock`, `probe/` (bod 3) a `vault.key` (klíč, Base64, práva `0600` od vzniku, zápis přes dočasný soubor a `link`, nikdy nepřepíše existující soubor). Cestu ke klíči jde přesunout: `[encryption] key_file` (`NOTE62D_ENCRYPTION_KEY_FILE`, u `[[vaults]]` `encryption_key_file`), například na soubor tajemství kontejneru; musí to být **absolutní cesta** (relativní by znamenala jiný soubor podle toho, odkud se server nebo příkaz spustí; konfigurace ji odmítne) a konfigurace odmítne soubor uvnitř jakéhokoli obsluhovaného vaultu. **K POTVRZENÍ:** `init` klíč do `key_file` zapisuje, takže cíl musí být zapisovatelný; tajemství kontejneru, které se připojuje jen ke čtení, se dá použít tak, že se soubor, který `init` vytvořil, do tajemství zkopíruje a pak se nastaví `key_file`.
- Soubor s klíčem a hlavička jsou mimo vault, takže je nevidí MCP, agenti ani synchronizovaný strom (kromě hlavičky jako `n62-vault.json`). Test ověřuje, že nejsou ve vaultu a že MCP klíč neukáže.
- **Povinné šifrování (`required`).** Režim se **nesmí** odvozovat jen z toho, že soubor s hlavičkou existuje: když se stavová složka nepřipojí (svazek, práva), hlavička „není“ a server by tiše běžel nešifrovaně, přestože klienti čekají šifrování. **Značka ve vaultu.** Samotná konfigurace nestačí (správce ji po `init` nemusí doplnit a stavová složka se při aktualizaci kontejneru nemusí připojit), proto `init` zapíše do vaultu značku `.note62/encryption-required` (obsah jen ID vaultu, nic tajného) a server její existenci bere jako `required`; `disable` ji smaže. Značka ve vaultu přežije ztrátu stavové složky, takže server po ní naběhne zamčený, ne nešifrovaný, i bez zásahu do konfigurace. Značka nesmí mít cestu `.note62d/…`, jak se navrhovalo: složku `.note62d` odmítá jen `DAVStore`, ale strom vaultu, index a nástroje MCP s ní nic nedělají, kdežto `.note62/` je složka metadat vaultu, kterou vynechává strom, watcher a index, API vaultu (MCP, agenti) každou cestu v ní odmítá a `DAVStore` ji skrývá (tedy i log změn). Test ověřuje, že ji nevypíše ani nezmění WebDAV, MCP, index ani strom a že ji agent nepřečte, nepřepíše, nepřesune ani nesmaže. Značka, kterou nejde prozkoumat, se bere jako přítomná. Značka se šíří s kopií vaultu (git s commitnutou `.note62/`, záloha, jiná synchronizace souborů): server nad takovou kopií bez stavové složky je zamčený a `disable` značku umí smazat. Ruční smazání značky (kdo má přístup k vaultu, ten má přístup i k serveru) vypne povinnost; `disable` je správná cesta. Proto `[encryption] required = true` (`NOTE62D_ENCRYPTION_REQUIRED`, u `[[vaults]]` `encryption_required`) a **zadaný `key_file` to znamená také**. Je-li šifrování povinné a chybí hlavička, klíč nebo stavová složka, je server **zamčený**, nikdy ne vypnutý. `init` na to majitele upozorní výpisem a `status` ukáže, zda je povinnost z konfigurace, nebo ze značky. Chyba `stat` jiná než „neexistuje“ (práva, nepřipojený svazek) znamená vždy zamčeno, i když šifrování povinné není; hlavička, která existuje, ale nejde použít, je zamčení. **K POTVRZENÍ:** výchozí hodnota v konfiguraci je `required = false`, aby server bez `init` zůstal nešifrovaný jako dosud; po `init` je povinnost ve vaultu (značka). Bez `required` a bez značky platí: chybějící hlavička znamená nešifrovaný server. Klient, jehož účet už byl šifrovaný (drží klíč), takový server odmítne (`remoteNotEncrypted`, test), takže čitelná data se mu nepošlou; **nové zařízení** ale heslo nikdy nezadá a tuto ochranu nemá. Proto dokumentace říká: povinnost po `init` drží značka, a nové zařízení má při připojení k takovému serveru **čekat výzvu k heslu**; nevyzve-li, je server nešifrovaný, a nic se tam nezapisuje.
- **Start:** server načte hlavičku a klíč a ověří klíč proti hlavičce (`keyCheck`). Bez použitelného klíče nebo hlavičky (soubor chybí, nečitelný, cizí klíč, poškozená hlavička, složka stavu není) je server **zamčený**: celé synchronizační rozhraní (WebDAV, `changes`, `notify`) odpovídá `503` a nikdy nespadne na nešifrovaný provoz (klient, který šifrování očekává, by prostředníkovi poslal čitelné soubory). **Tělo odpovědi je obecné** („The encrypted transport is locked.“): prostředník, který cesty serveru vidí, se z ní o nich nic nedozví; důvod a cesty jsou jen v logu při startu. MCP a iCal na tom nezávisejí, běží dál (čtou čitelný vault). Soubor s klíčem čitelný pro ostatní uživatele se jen oznámí (tajemství kontejneru bývají `0444`), neodmítne.
- **Klíč se čte při startu, hlavička při každém požadavku.** Po `init` je potřeba server restartovat (klíč se načte). Hlavička se čte ze souboru při každém `GET`, `PROPFIND` i `PUT` hlavičky, takže `note62d encryption password` a `disable` se projeví hned a **zápis z klienta hlavičku nikdy nevytvoří znovu**: zmizí-li soubor (majitel dal `disable`), `PUT` i `GET` hlavičky dostanou `503` a nic se nezapíše. Samotné soubory vaultu se po `disable` až do restartu obsluhují klíčem v paměti (bezpečná strana); `disable` vypíše, že je potřeba restart.
- Příkazy `init`, `password` a `disable` zapisují soubory, které server čte a přepisuje, a proto se spouštějí **jen pod uživatelem, kterému patří stavová složka** (uživatel serveru; když ještě neexistuje, rozhoduje vlastník složky vaultu, aby první spuštění pod rootem nevytvořilo vše pod rootem); jiný uživatel (typicky root) dostane chybu, protože by soubory vlastnil on a server by je nepřečetl. `status` nic nevytváří ani nemaže (nešahá ani na složku sondy) a prochází vault bez složek vyloučených konfigurací.
- `disable` smaže značku ve vaultu, hlavičku, původní hlavičku, historii hlaviček, otisky a pokud jde, soubor s klíčem. Data se nemění. Klienti nastavení s heslem pak vidí nešifrovaný server (`remoteNotEncrypted`) a musí se nastavit znovu.
- **Souběh.** Každý `GET` a `PUT` souboru drží v paměti čitelnou i šifrovanou kopii. Platí dva stropy, oba s krátkým čekáním (až 5 s na místo, pak `503` s `Retry-After`): **šifrování a dešifrování** nejvýš 4 soubory najednou a **nahrávání** (`PUT`, od začátku čtení těla po uložení) nejvýš 4 najednou. Místo semaforu je lístek, který se vrací při uvolnění i při zániku: u `GET` ho drží odpověď do odeslání zašifrovaného souboru (pomalý čtenář drží paměť, takže drží i místo), a když klient spojení zavře dřív, než se odpověď začne zapisovat, lístek zanikne s ní a místo se vrátí (test). Strop paměti je tedy zhruba 4 × `max_request_bytes` pro těla nahrávání plus 4 × 2 × `max_request_bytes` pro šifrování a čtení, v nejhorším asi 12 × `max_request_bytes` (při výchozích 100 MiB asi 1,2 GiB). Cena: čtyři pomalá nahrávání zdrží ostatní zápisy, ty po lhůtě dostanou `503` a klient (`WebDAVSession`) `503` s `Retry-After` zopakuje nejvýš dvakrát po pauze z hlavičky (nejvýš 5 s), pak je to chyba běhu synchronizace. **K POTVRZENÍ:** pro slabší stroj snížit `max_request_bytes`.

### 5. Změna hesla a klíče pro obnovení z klienta

Klient mění jen hlavičku (`changePassword`, `resetPassword`, `setRecoveryKey`); klíč vaultu zůstává, server nic nepotřebuje. Server přijme `PUT` hlavičky (`SyncKit`: `VaultTransportCipher.acceptedReplacement`), jen když:

- je podmíněný (`If-Match` s verzí, kterou klient viděl; jinak `428`, nepodmíněný zápis, `If-None-Match: *` ani `If-Match: *` neprojde, hlavička existuje vždy); jiná verze je `412` (dva klienti, jeden uspěje; vyhodnocení a zápis jsou pod jedním zámkem),
- je to platná hlavička (formát ADR 0007), má **stejné `vaultID`** a **platný `keyCheck`** klíče, který server drží (tedy cizí hlavička, hlavička jiného vaultu ani pokus o odebrání hlavičky neprojdou), KDF je PBKDF2 v mezích ADR 0007 (210 000 až 10 000 000 iterací, sůl 16 až 64 B) a velikost nejvýš 64 KiB (`400`),
- hlavičku nelze smazat ani přesunout (`403`).

**Co brání tomu, aby prostředník (který vidí token) hlavičku zničil nebo vrátil:**

- Hlavička, kterou udělal `init`, se uchovává odděleně (`n62-vault.json.original`) a žádný zápis z klienta ji nepřepíše. Každá nahrazená hlavička jde do historie (`headers/`, posledních 20), takže dva `PUT` za sebou ji nezničí (dřívější jediná kopie `.previous` ano).
- **Část hlavičky, která už byla uložena, se znovu nepřijme** (`409`). Hlavička má dvě části, které klient obnovuje každou zvlášť: zabalení heslem (sůl KDF a nonce zabalení) a zabalení klíčem pro obnovení (jeho nonce). Nová hlavička se přijme, jen když je **každá část buď nová, nebo shodná se současnou hlavičkou**, a aspoň jedna se liší. `changePassword` mění první část, `setRecoveryKey` druhou. Stará hlavička s přepsaným nonce zabalení pro obnovení tedy neprojde (vrátila by staré heslo), stejně jako hlavička bez zabalení pro obnovení: **odebrání klíče pro obnovení server odmítá** (`409`; žádná funkce klienta ho neodebírá, jen ho nahrazuje novým). Porovnává se podle soli a nonce, ne podle bajtů, takže jiné mezery nebo pořadí klíčů nic nezískají. Otisky částí všech uložených hlaviček (včetně původní) zůstávají v `headers.seen` **bez omezení** a přidávají se na konec souboru (`O_APPEND`, `fsync`; asi 130 bajtů na výměnu, nic se nepřepisuje), nezávisle na historii 20 hlaviček. Výměn hlavičky přes síť je nejvýš `[limits] writes_per_minute` za minutu (výchozí 60, `429`). Ukládá se kódování rozebrané hlavičky, ne tělo, které přišlo. Co server nepozná: hlavičku s novou solí a libovolným obsahem zabalení (obsah zabalení neověří), tedy prostředník, který hlavičku **změní** (ne vrátí), ji může znehodnotit; majitele zachrání `password` a původní hlavička.
- **`[encryption] header_writes = false`** (`NOTE62D_ENCRYPTION_HEADER_WRITES`, u `[[vaults]]` `encryption_header_writes`): `PUT` hlavičky z klienta dostane `403`; heslo se pak mění jen na serveru. **K POTVRZENÍ:** výchozí je `true`. Zadání (#308) výslovně chce, aby změna hesla z klienta fungovala beze změny klienta, a klient to v ADR 0007 umí jen zápisem hlavičky. Kdyby výchozí bylo `false`, klientská „Změnit heslo“ by u každého serveru v tomto režimu selhala a majitel by ji hledal; kdo se prostředníka obává víc než nepohodlí, hodnotu přepne. Rozhodnutí patří vlastníkovi.
- **`note62d encryption password`** (nové heslo ze standardního vstupu nebo `--password-file`, stejné minimum 12 znaků) zabalí klíč z `key_file` znovu: nová sůl, nový nonce, nový klíč pro obnovení, který se vypíše jednou. Hlavička se vymění přes tentýž zámek, takže běžící server ji vydává hned. Je to cesta zpět, když někdo hlavičku v síti vyměnil (nepotřebuje staré heslo ani starý klíč pro obnovení; stačí soubor s klíčem, tedy přístup k serveru).

**K POTVRZENÍ:** server **nemůže ověřit zabalení klíče** v nové hlavičce (nemá heslo ani klíč pro obnovení), jen že hlavička patří k témuž vaultu. Prostředník, který cestou změní zabalení v hlavičce, kterou klient posílá, ji tedy může znehodnotit (nikdo se pak nepřihlásí heslem; zařízení s uloženým klíčem dál synchronizují). Majitel se dostane zpět příkazem `password`, původní hlavičku má uloženou. Mazání a vracení starších verzí souborů prostředník dělat může tak jako tak (viz níže).

### 6. Co režim chrání a co ne

**Chrání:** obsah a názvy synchronizovaných souborů před prostředníkem na cestě mezi klientem a serverem (každá změna, zkrácení, záměna souborů nebo hlavičky se pozná; prostředník nemůže obsah ani přečíst, ani podvrhnout).

**Nechrání:**

- data na serveru (ukradený disk, záloha, kompromitovaný server, správce serveru): server drží klíč i čitelná data,
- **MCP, iCal a spojení vzdálených agentů nejsou šifrované tímto režimem**, jdou jen přes TLS: z nedůvěryhodné sítě je nepoužívat. Klient by na to měl u vzdáleného agenta upozornit (úkol aplikace, tento ADR to nedělá),
- přístupový token k serveru: prostředník ho vidí. Obsah číst ani podvrhnout nemůže (AEAD), ale může mazat soubory nebo vracet staré verze (stejně jako v ADR 0007 se to nepozná). Zmírňuje to koš a historie verzí na serveru a pojistka `suspiciousRemoteDeletion` na klientovi; token je nutné po podezření odvolat (`note62d tokens revoke`),
- zařízení v nedůvěryhodné síti má čitelnou kopii vaultu a klíč,
- metadata jako v ADR 0007 (struktura stromu, počet souborů, velikosti plus 53 B, časy, délky názvů přesně na bajt); navíc server sám vidí vše,
- časování a objem provozu.

### 7. Přechod mezi režimy

Klient, který se synchronizoval bez šifrování, má stav synchronizace vázaný na identifikátor úložiště (ADR 0007 bod 1: identifikátor adaptéru plus ID vaultu). Po zapnutí šifrovaného přenosu se server klientovi bez šifrování jeví jako šifrovaný (`remoteIsEncrypted`, `PlaintextGuardAdapter`): klient odmítne, nic nestáhne ani nenahraje. Je to záměr. Zařízení je nutné nastavit znovu s heslem: stáhne se čitelný vault ze serveru (nebo se po `disable` vrátí na nešifrovaný režim). Aplikace (část 2 ADR 0007) k tomu musí nabídnout postup; tento ADR mění jen server.

## Důsledky

- Servery s tímto režimem a bez něj se klientovi jeví stejně jako úložiště šifrované klientem a nešifrované: `inspect` podle hlavičky.
- ADR 0007 říká, že šifrovaný vault a headless se vylučují; to platí jen pro plné šifrování. Šifrovaný přenos je volitelná cesta, kdy server klíč drží.
- Čtení souboru, který je větší než `max_request_bytes`, `GET` v tomto režimu odmítne (`413`): soubor se šifruje celý jednou zprávou, takže se musí vejít do paměti (nešifrovaný `GET` se streamuje). Limit zápisu je stejný, takže jde jen o soubor, který vznikl mimo synchronizaci.
- Každý `GET` a `PUT` souboru se šifruje a dešifruje celý v paměti: server potřebuje paměť na největší soubor krát počet souběžných požadavků.
- Neověřeno: reálný provoz za reverzní proxy a TLS inspekcí, velké soubory (100 MB) a souběžná zátěž, Linux (CI), chování s Finderem a jinými WebDAV klienty (záměrně nečtou).

## Ověření

Testy `Tools/note62d/Tests/Note62dKitTests/EncryptedTransport*Tests.swift`:

- engine a `EncryptedSyncAdapter` přes `WebDAVAdapter` proti serveru v tomto režimu: dva klienti, přejmenování, mazání, konflikt; čitelný soubor na disku,
- zachycený provoz (adresy, hlavičky a těla všech požadavků) neobsahuje čitelný obsah ani názvy a adresy jsou tokeny, hlavička, sonda nebo rozšíření,
- stabilní ETag a stabilní token při proměnlivé soli,
- server bez klíče, s cizím klíčem a s poškozenou hlavičkou odmítá vše `503` a MCP funguje dál,
- cizí hlavička, hlavička s cizím `keyCheck`, hlavička s KDF mimo meze, nepodmíněný zápis, zastaralá verze, smazání hlavičky; obsah napsaný pro jinou cestu, čitelný text a poškozený obsah se nezapíše,
- změna hesla z klienta: starší zařízení pokračuje, nové potřebuje nové heslo, předchozí hlavička je v historii a původní je uložená; historie je omezená; vrácená stará hlavička se odmítne (`409`); `header_writes = false` dá `403`; `If-Match: *` dá `428`,
- `note62d encryption password` za běhu serveru bez restartu: staré heslo přestane platit, nové platí, data zůstávají,
- značka ve vaultu: `init` ji zapíše, po ztrátě stavové složky je server zamčený i bez konfigurace, nevypíše ji ani nezmění WebDAV, log změn, strom, index ani MCP, agent ji nepřečte, nepřepíše, nepřesune ani nesmaže, `disable` ji smaže,
- stará hlavička v jiných bajtech, vytlačená z historie, se změněným nebo odebraným zabalením pro obnovení se odmítne a legitimní `setRecoveryKey` a `changePassword` projdou, otisky se přidávají na konec souboru, výměn hlavičky je za minutu omezeně, lístek semaforu se vrací i nepoužitý a dvakrát uvolněný jen jednou, uložená hlavička je kódování rozebrané, příkazy jen pod vlastníkem, `status` nic nevytvoří, složky sondy mají strop a stárnou, semafor čeká a po lhůtě odmítne (bez skutečného času), klient `503` s `Retry-After` zopakuje,
- povinné šifrování: chybějící hlavička nebo stavová složka zamkne server (`503`, nikdy čitelné), nepovinné s chybějící hlavičkou je nešifrovaný server a klient s uloženým klíčem ho odmítne (`remoteNotEncrypted`), hlavička, která existuje a nejde použít, zamkne vždy; tělo `503` bez cest, cesty v logu,
- sonda: funguje a nic nenechá ve vaultu; jiný tvar pod `.note62-probe-` (hloubka, název, velikost, velká písmena) se odmítne; čitelný obsah pod takovým názvem ve vaultu se neotevře,
- nevypsané názvy: jedno varování, počet v `/metrics`, výpis ve `status`,
- `disable` za běhu: `GET` i `PUT` hlavičky `503` a hlavička ani historie se znovu nevytvoří; `OPTIONS` bez `MOVE`; relativní `key_file` se odmítne; limit souběžného šifrování,
- `init` na serveru s daty (data čitelná, práva `0600`, heslo ani klíč nikde ve výpisu), `init` dvakrát, krátké heslo, soubor na místě klíče, `disable`, konfigurace `key_file`,
- MCP a index nad daty nahranými přes šifrovaný přenos vidí čitelný obsah a klíč ne.
