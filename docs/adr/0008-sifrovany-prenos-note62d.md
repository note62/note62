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

- **Složky sondy** klienta (`.note62-probe-*`, `WebDAVAdapter.probe`) procházejí čitelně a nikdy se nevypisují: klient podle nich měří chování serveru (podmíněné zápisy, ETagy) a neobsahují nic z vaultu. Bez nich by sonda selhala a klient by tiše ztratil ochranu podmíněných zápisů.
- **Skryté složky:** `.git` a `.trash` (klient je u nešifrovaného WebDAV vynechává sám podle názvu; po zašifrování už název nepozná) a čitelný soubor pojmenovaný `n62-vault.json` v kořeni vaultu (kolidoval by s hlavičkou) se klientům nevypisují a nejdou číst ani zapsat. **K POTVRZENÍ:** soubor `n62-vault.json` v kořeni vaultu se v tomto režimu nesynchronizuje.
- Název delší než 175 B (UTF-8) nebo takový, který se nedá zašifrovat, se nevypíše (jako u ADR 0007 chyba jedné cesty, ostatní se synchronizují). Na souborovém systému, který drží bajty názvu (Linux), se nevypíše ani název, který není v NFC (klient by ho nedokázal oslovit); na macOS se normalizuje.
- `MOVE` se v tomto režimu neprovádí (`405`): obsah je svázaný s cestou a klient ho kvůli tomu nepoužívá (`EncryptedSyncAdapter` hlásí přesun jako čtení, zápis a smazání). **K POTVRZENÍ:** obecný WebDAV klient bez šifrování (Finder, rclone) takový server nepřečte, což je záměr.

### 4. Klíč a hlavička na serveru

- **Nastavení jen u serveru, mimo síť.** `note62d encryption init|status|disable` (`--vault <jméno>`, `--config`). Žádné nastavování hesla ani klíče přes HTTP.
- `init` bere heslo ze standardního vstupu (na terminálu dvakrát, bez ozvěny) nebo z `--password-file`, vytvoří klíč vaultu a hlavičku (`VaultEncryption.makeVault`: PBKDF2-HMAC-SHA256, 600 000 iterací, klíč pro obnovení 24 slov) a **klíč pro obnovení vypíše jen na konzoli**. Jde i na serveru, kde už data jsou: zůstávají čitelně na disku, mění se jen, co vidí klienti (ale klienti, kteří se synchronizovali bez šifrování, musí se nastavit znovu, viz bod 7). **K POTVRZENÍ:** heslo musí mít aspoň 12 znaků. Hlavička je pro prostředníka veřejná (to je důvod šifrování), takže slabé heslo se uhodne offline; délka je jediné, co server ověří. Aplikace v části 2 ADR 0007 vynutí sílu hesla sama.
- Server ukládá **klíč vaultu, ne heslo**. Složka `encryption/` ve stavové složce vaultu (mimo vault: [13](../13-headless.md) už vyžaduje, aby stavová složka ležela mimo každý vault): `n62-vault.json` (hlavička), `n62-vault.json.previous` (hlavička před poslední výměnou) a `vault.key` (klíč, Base64, práva `0600` od vzniku, zápis přes dočasný soubor a `link`, nikdy nepřepíše existující soubor). Cestu ke klíči jde přesunout: `[encryption] key_file` (`NOTE62D_ENCRYPTION_KEY_FILE`, u `[[vaults]]` `encryption_key_file`), například na soubor tajemství kontejneru; konfigurace odmítne soubor uvnitř jakéhokoli obsluhovaného vaultu. **K POTVRZENÍ:** `init` klíč do `key_file` zapisuje, takže cíl musí být zapisovatelný; tajemství kontejneru, které se připojuje jen ke čtení, se dá použít tak, že se soubor, který `init` vytvořil, do tajemství zkopíruje a pak se nastaví `key_file`.
- Soubor s klíčem a hlavička jsou mimo vault, takže je nevidí MCP, agenti ani synchronizovaný strom (kromě hlavičky jako `n62-vault.json`). Test ověřuje, že nejsou ve vaultu a že MCP klíč neukáže.
- **Start:** server načte hlavičku (pokud existuje) a klíč a ověří klíč proti hlavičce (`keyCheck`). Bez hlavičky je režim vypnutý (nešifrovaný server jako dosud). S hlavičkou, ale bez použitelného klíče (soubor chybí, nečitelný, cizí klíč, poškozená hlavička) je server **zamčený**: celé synchronizační rozhraní (WebDAV, `changes`, `notify`) odpovídá `503` a nikdy nespadne na nešifrovaný provoz (klient, který šifrování očekává, by prostředníkovi poslal čitelné soubory). MCP a iCal na tom nezávisejí, běží dál (čtou čitelný vault). Zamčení se loguje při startu. Soubor s klíčem čitelný pro ostatní uživatele se jen oznámí (tajemství kontejneru bývají `0444`), neodmítne.
- Režim se čte **při startu**: po `init` nebo `disable` je potřeba server restartovat. **K POTVRZENÍ:** `init` na běžícím serveru se projeví až po restartu, `disable` také; do té doby server drží starý režim (což je pro šifrovaný režim bezpečná strana).
- `disable` smaže hlavičku (i její předchozí kopii) a pokud jde, soubor s klíčem. Data se nemění. Klienti nastavení s heslem pak vidí nešifrovaný server (`remoteNotEncrypted`) a musí se nastavit znovu.

### 5. Změna hesla a klíče pro obnovení z klienta

Klient mění jen hlavičku (`changePassword`, `resetPassword`, `setRecoveryKey`); klíč vaultu zůstává, server nic nepotřebuje. Server přijme `PUT` hlavičky (`SyncKit`: `VaultTransportCipher.acceptedReplacement`), jen když:

- je podmíněný (`If-Match` s verzí, kterou klient viděl; jinak `428`, nepodmíněný zápis ani `If-None-Match: *` neprojde, hlavička existuje vždy); jiná verze je `412` (dva klienti, jeden uspěje; vyhodnocení a zápis jsou pod jedním zámkem),
- je to platná hlavička (formát ADR 0007), má **stejné `vaultID`** a **platný `keyCheck`** klíče, který server drží (tedy cizí hlavička, hlavička jiného vaultu ani pokus o odebrání hlavičky neprojdou), KDF je PBKDF2 v mezích ADR 0007 (210 000 až 10 000 000 iterací, sůl 16 až 64 B) a velikost nejvýš 64 KiB (`400`),
- hlavičku nelze smazat ani přesunout (`403`).

Předchozí hlavička se před výměnou uloží jako `n62-vault.json.previous`. **K POTVRZENÍ:** server **nemůže ověřit zabalení klíče** v nové hlavičce (nemá heslo ani klíč pro obnovení), jen že hlavička patří k témuž vaultu. Prostředník, který cestou změní zabalení v hlavičce, kterou klient posílá, ji tedy může znehodnotit (nikdo se pak nepřihlásí heslem; zařízení s uloženým klíčem dál synchronizují). Mazání a vracení starších verzí prostředník dělat může tak jako tak (viz níže); předchozí kopie hlavičky dává majiteli cestu zpět (ruční výměna souboru, restart).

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
- změna hesla z klienta: starší zařízení pokračuje, nové potřebuje nové heslo, předchozí hlavička je uložená,
- `init` na serveru s daty (data čitelná, práva `0600`, heslo ani klíč nikde ve výpisu), `init` dvakrát, krátké heslo, soubor na místě klíče, `disable`, konfigurace `key_file`,
- MCP a index nad daty nahranými přes šifrovaný přenos vidí čitelný obsah a klíč ne.
