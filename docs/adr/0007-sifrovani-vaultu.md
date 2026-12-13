# ADR 0007: Šifrování vaultu na straně klienta – formát, klíče a model hrozeb

- Stav: návrh, k potvrzení vlastníkem (issue #198, část 1: jádro v `SyncKit`; UI a Keychain jsou část 2)
- Datum: 2026-12-13

## Kontext

Návrh ([06-sync.md](../06-sync.md), oddíl Šifrování na straně klienta) chce, aby na serveru (WebDAV, S3, `note62d`) ležel jen zašifrovaný obsah i zašifrované názvy cest, zatímco lokální vault zůstane čitelný Markdown. Šifrování je volitelné, zapíná se při založení synchronizace, bez hesla jsou data na serveru ztracená. Engine má zůstat beze změny: o šifrování neví nic, vidí adaptér.

Návrh si na třech místech odporuje s tím, co jde postavit jen ze systémové kryptografie, nebo s požadavky tohoto issue. Zvolená řešení jsou níže a jsou označená **K POTVRZENÍ**.

## Rozhodnutí

### 1. Vrstva je adaptér nad adaptérem

`EncryptedSyncAdapter` obalí libovolný `SyncAdapter`. Engine vidí čisté cesty, velikosti a obsah, adaptér pod ním jen šifrované názvy a soubory. Vrstva nehlásí `contentHash` (byl by to hash šifrového textu) ani `serverSideMove` (viz bod 6), ostatní schopnosti (`conditionalWrite`, `changeToken`, `folderVersions`) předává. Chyby adaptéru pod ní dostávají čisté cesty. Identifikátor úložiště je identifikátor adaptéru pod ní plus ID vaultu z hlavičky: stav synchronizace plain vaultu se na šifrovaný nepřenáší a naopak, a znovu založený šifrovaný vault na stejném místě je jiné úložiště.

### 2. Obsah souboru

```
"N62E" | verze (1 B) | sůl (32 B) | AES-256-GCM šifrový text | tag (16 B)
```

- Klíč souboru je `HKDF-SHA256(klíč vaultu, sůl, "N62 file key v1")` s novou náhodnou solí při každém zápisu. Klíč se tedy nepoužije dvakrát a nonce GCM je konstantní (samé nuly) bez rizika jeho opakování.
- AAD je `"N62E 1\n" + cesta` (NFC). Soubor přesunutý serverem na jinou cestu se neotevře (**odolnost proti záměně**).
- Zkrácení nebo změna kteréhokoli bajtu (hlavička, sůl, obsah, tag) zruší tag. Soubor se nezpracuje, cesta skončí v `SyncReport.failed` s chybou `corrupted(path:)`, běh pokračuje a lokální soubor zůstane. Soubor kratší než režie (53 B) se v listingu hlásí s velikostí 0 a odmítne se při čtení; skrýt ho by vypadalo jako smazání jiným zařízením a engine by lokální soubor smazal.
- Soubor se šifruje celý jedním voláním. Adaptéry čtou a zapisují celé soubory do paměti (limit 100 MB), takže dělení na části nic nepřináší; formát jako první bajt za magií nese verzi a dělení po částech (STREAM) lze přidat s verzí 2. Zkrácení proti tomu chrání tag celého souboru.
- Režie je pevných 53 B, takže velikost obsahu je velikost souboru minus 53.

### 3. Názvy cest (deterministické šifrování)

Každá složka cesty se šifruje zvlášť (složky, výpis, `MOVE` a kurzory změn serveru zůstávají funkční, server vidí strukturu stromu). Název složky je Base64URL (bez výplně) z `nonce (12 B) | AES-256-GCM šifrový text | tag (16 B)`:

- **Nonce je syntetický**: prvních 12 B `HMAC-SHA256(klíč pro autentizaci názvů, AAD || 0x00 || název)`. Stejný název ve stejné složce dá vždy stejný token, jiný název nebo jiná složka jiný nonce.
- **AAD je `"N62N 1\n" + cesta rodiče`** (čistá cesta). Token zkopírovaný do jiné složky se neotevře, a stejný název ve dvou složkách má dva různé tokeny.
- Při dešifrování se ověří i to, že nonce odpovídá HMAC názvu (jediný platný zápis).
- Klíče pro názvy a ověření jsou odvozené z klíče vaultu přes HKDF s vlastním popiskem.
- Token je nejvýš 255 znaků, nejdelší název tedy má **163 bajtů UTF-8** (`SyncEncryptionLimits.maximumNameBytes`). Delší název skončí u své cesty jako `nameTooLong`, ostatní soubory se synchronizují.
- Hlavička vaultu je na serveru jako `n62-vault.json` v kořeni. Token nikdy neobsahuje tečku, takže se s žádným šifrovaným názvem nemůže srazit.

**K POTVRZENÍ (odchylka od návrhu):** návrh píše AES-SIV. CryptoKit ani swift-crypto AES-SIV nemají a vlastní implementace primitiva i závislost na jiné knihovně jsou mimo zadání. Zvolil jsem **kompozici standardních primitiv podle schématu SIV** (HMAC-SHA256 jako PRF nad vstupem pro nonce, AES-256-GCM jako šifra a autentizace), bez vlastního primitiva. Bezpečnost stojí na stejných předpokladech jako SIV (PRF a AEAD s unikátním nonce na unikátní vstup); kolize 96bitového nonce pro různé vstupy je zanedbatelná pod ~2^48 názvů a prozradila by jen součet dvou názvů. Alternativa: AES-SIV přes novou závislost, nebo náhodné názvy s šifrovaným rejstříkem na serveru (neprozrazují rovnost názvů, ale vyžadují sdílený stav a konflikty rejstříku).

**Co deterministické šifrování názvů prozrazuje serveru** (známé úniky, přijaté):

- Že dva zápisy téže cesty jsou ten samý název (cesta se v čase nemění). Server tedy ví, které změny patří k témuž souboru.
- Struktura stromu: hloubku, počet souborů a složek v každé složce.
- Délku každého názvu (s přesností na 28 B režie a Base64): odhad „Poznámka.md" proti „Seznam nákupu.md".
- Že se soubor přejmenoval nebo přesunul, jako dvojici (smazání starého tokenu, vytvoření nového) v krátkém čase s podobnou velikostí.
- Nepřímo: že název vrácený do dřívější podoby (přejmenovat zpět) je znovu ten dřívější token.
- Neprozrazuje: že dvě složky obsahují stejný název (AAD s cestou rodiče), ani žádný znak názvu.

### 4. Klíče a hlavička

- **Klíč vaultu**: 256 náhodných bitů. Všechno ostatní (klíč souboru, názvů, ověření) je z něj odvozené přes HKDF-SHA256. Změna hesla proto **nepřešifrovává data**, jen znovu zabalí klíč.
- **Hlavička** `n62-vault.json` (JSON, čitelná, nic tajného): `format`, `version` (1), `vaultID` (16 náhodných B), `cipher`, `keyCheck` (HMAC ID vaultu pod odvozeným klíčem; umožní ověřit klíč z Keychainu bez hesla), `kdf` (`PBKDF2-HMAC-SHA256`, počet iterací, sůl), `passwordWrap` (nonce a klíč vaultu zabalený AES-256-GCM) a volitelně `recoveryWrap`.
- **KDF**: PBKDF2-HMAC-SHA256, 600 000 iterací, sůl 16 B, heslo v NFC, stejně jako zamčené poznámky ([16](../16-zamcene-poznamky.md)). Přijímá se 210 000 až 10 000 000 iterací: server, který hlavičku ovládá, tak nemůže ochranu hesla zeslabit ani aplikaci zdržet. Parametry jsou součást AAD zabalení, jejich úprava na serveru rozbije zabalení místo aby ho zeslabila. **K POTVRZENÍ (odchylka od návrhu):** návrh uvádí Argon2id nebo scrypt; žádný z nich není v CryptoKitu ani swift-crypto a [16](../16-zamcene-poznamky.md) z téhož důvodu rozhodlo pro PBKDF2. Pole `kdf.alg` umožní Argon2id přidat bez změny formátu.
- **AAD obou zabalení** obsahuje účel, `vaultID`, šifru a (u hesla) parametry KDF: zabalení nejde přenést do jiného vaultu ani změnit parametry.
- **Klíč pro obnovení**: 24 slov BIP-39 (`RecoveryKey` z `LockKit`, 256 bitů entropie), který zabalí klíč vaultu přes `HKDF(entropie, sůl = vaultID)` bez pomalé KDF. Nastavuje se při založení (výchozí) nebo později z odemčeného vaultu; po zapomenutém heslu nastaví heslo nové (`resetPassword`).
- **Špatné heslo** a poškozené zabalení se nedají rozlišit (`wrongPassword`). Špatné heslo nic nezapíše: ani soubor, ani hlavičku.
- **Změna hesla** zapíše hlavičku podmíněně (`If-Match`). Souběžná změna z druhého zařízení skončí `headerChanged`, nic se neztratí. Zařízení, která drží klíč (Keychain), změnou hesla nejsou dotčena.
- Uložení klíče: `VaultKeyStore` (protokol, `InMemoryVaultKeyStore` pro testy). Keychain implementace a vazba na účet je část 2.
- `LockKit` je závislost jen pro `RecoveryKey` a `LockRandom` (zdroj náhody, který se ve zkouškách nahrazuje); KDF a zabalení jsou v `SyncKit`, protože `LockKit` je nevystavuje. Závislost vede stranou mezi dvěma nízkoúrovňovými balíčky, cyklus nevzniká.

**K POTVRZENÍ (odchylka od návrhu):** [06](../06-sync.md) a [16](../16-zamcene-poznamky.md) říkají, že šifrování vaultu používá „stejný formát a stejné klíče jako zamčené poznámky". Formát `.n62lock` (HPKE, `kid`, bez vazby na cestu a s příponou) se pro celý vault nehodí: nechrání před záměnou souborů mezi cestami, název by zůstal čitelný a klíče zamčených poznámek leží ve vaultu, který by se tak šifroval klíčem uloženým v sobě. Sdílí se proto jen kryptografické prvky (PBKDF2 se stejnými parametry a mezemi, klíč pro obnovení, styl AEAD s AAD), ne soubory. Zamčené poznámky (`*.n62lock`) cestují vaultem jako obyčejné soubory a jsou při šifrování vaultu zašifrované dvakrát.

### 5. Režimy se nesmějí míchat

- Klient bez šifrování proti šifrovanému úložišti: `PlaintextGuardAdapter` odmítne výpis, který obsahuje hlavičku, chybou `remoteIsEncrypted` dřív, než se cokoli stáhne nebo nahraje.
- Klient se šifrováním proti úložišti bez hlavičky: `remoteNotEncrypted` (úložiště obsahuje soubory) nebo prázdné úložiště, které se nastaví (`create`). Zapnout šifrování na úložišti, kde už něco je, nejde (`remoteNotEmpty`): „pozdější zapnutí = znovu nahrát vše" znamená založit prázdné úložiště.
- Soubory, které nejsou šifrovaným názvem tohoto vaultu (soubor jiného klienta, složka přesunutá serverem), se ve výpisu vynechají (`listingIssues()`), nikdy se nepřepíšou a nikdy se nestáhnou.
- Úplný výpis bez hlavičky je `headerMissing`, hlavička s jiným `vaultID` je `vaultChanged`: engine nedostane nic, z čeho by udělal mazání.

### 6. Přesun

Obsah je svázaný s cestou, takže `MOVE` na serveru by vytvořil soubor, který se neotevře. Vrstva přesun provede jako čtení, zápis pod novou cestou (`createOnly`) a smazání staré verze (jen když je to verze, která se četla). Přenáší se tedy obsah, ne jen název. Když smazání po zápisu selže, existují obě cesty a engine je při dalším běhu zpracuje jako nový soubor (stejný obsah) a změněný starý, nic se neztratí.

## Model hrozeb

**Chráněno proti** serveru, který čte data (provozovatel, záloha, útočník s přístupem k úložišti) i proti serveru, který data mění: obsah souborů a jejich názvy jsou důvěrné a každá změna, zkrácení, záměna souborů nebo hlavičky se pozná a odmítne, lokální data zůstanou.

**Server vidí:** počet souborů, velikosti (obsah plus 53 B), časy zápisů a ETagy, strukturu složek a délky názvů, vzor změn (co se mění společně a kdy), které zápisy patří k téže cestě, a že jde o vault Note62 (hlavička). Zná parametry KDF a zabalený klíč, takže může útočit na heslo offline; proti tomu pomáhá jen silné heslo a počet iterací.

**Server nevidí:** obsah souborů, text názvů, rovnost obsahu dvou souborů (nová sůl při každém zápisu), rovnost názvů v různých složkách, heslo, klíč vaultu ani klíč pro obnovení.

**Nechráněno** (přijaté, mimo zadání):

- **Vrácení starší verze:** server může soubor vrátit na dřívější platnou verzi téže cesty, nebo smazat soubory. Vrstva nemá žádný trvalý stav a nepozná je. Engine to vidí jako změnu na straně serveru: starší verze přijde jako vzdálená změna a lokální stav se při neměnné lokální kopii přepíše, přepisovaný obsah jde ale do historie verzí a koše vaultu (viz [06](../06-sync.md)), takže se neztratí. Mazání hlídá pojistka `suspiciousRemoteDeletion`. Úplná ochrana by vyžadovala podepsaný čítač verzí na zařízeních (stav v klientovi nebo podepsaný manifest se sekvenčním číslem); je to rozšíření formátu (verze 2), ne součást části 1. **K POTVRZENÍ:** přijmout toto omezení pro první verzi.
- Zařízení, které ovládá útočník, a odemčená relace.
- Metadata mimo obsah (viz výše), časování a objem provozu.
- Kopie čitelných dat mimo vault (zálohy disku, Spotlight, historie verzí lokálního souboru).
- Zapomenuté heslo bez klíče pro obnovení: data na serveru jsou ztracená, lokální kopie zůstávají.

## Důsledky

- Šifrovaný vault a `note62d` se vylučují ([13](../13-headless.md)): server obsah nepřečte, takže nemůže dělat index ani MCP. Změnový kurzor adaptéru (`note62d`, CloudKit) se předává beze změny a funguje.
- Každý zápis i přesun jsou o 53 B větší, přesun přenáší obsah. Při přejmenování velké složky se přenese všechno, co je v ní.
- Názvy souborů delší než 163 B (UTF-8) se na šifrovaném úložišti nesynchronizují (`failed` u cesty).
- Hesla ani klíče se nikdy nevypisují: `VaultKey` má pevný popis, chyby nenesou tajemství, v hlavičce je jen zabalený klíč.

## Ověření

- Testovací vektory formátu (soubor, názvy, hlavička s heslem a klíčem pro obnovení) mají očekávané hodnoty spočítané nezávislou implementací (Python `cryptography`), takže změna formátu omylem selže (`EncryptionFormatTests`).
- Dvě zařízení přes server v paměti, server nevidí čitelný text ani názvy, přejmenování a mazání, poškozený/zkrácený/zaměněný soubor, hlavička vyměněná nebo chybějící, režimy šifrovaný/nešifrovaný, špatné heslo, změna hesla, klíč pro obnovení (`EncryptedSyncTests`, `VaultKeysTests`).
- Fuzz test enginu běží i přes šifrovací vrstvu (`EncryptedFuzzTests`).
- Neověřeno: reálné servery (WebDAV, S3, `note62d`) přes vrstvu, Linux (CI), velké soubory (100 MB) a výkon KDF na iOS.
