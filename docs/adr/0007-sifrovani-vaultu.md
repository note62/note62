# ADR 0007: Šifrování vaultu na straně klienta – formát, klíče a model hrozeb

- Stav: návrh, k potvrzení vlastníkem (issue #198, část 1: jádro v `SyncKit`; část 2: zapojení do aplikace, Keychain a nastavení na Macu)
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
- Zkrácení nebo změna kteréhokoli bajtu (hlavička, sůl, obsah, tag) zruší tag. Soubor se nezpracuje, cesta skončí v `SyncReport.failed` s chybou (`rejected`, text `corrupted`), běh pokračuje a lokální soubor zůstane. Soubor kratší než režie (53 B) se v listingu hlásí s velikostí 0 a odmítne se při čtení; skrýt ho by vypadalo jako smazání jiným zařízením a engine by lokální soubor smazal.
- Soubor se šifruje celý jedním voláním. Adaptéry čtou a zapisují celé soubory do paměti (limit 100 MB), takže dělení na části nic nepřináší; formát jako první bajt za magií nese verzi a dělení po částech (STREAM) lze přidat s verzí 2. Zkrácení proti tomu chrání tag celého souboru.
- Režie je pevných 53 B, takže velikost obsahu je velikost souboru minus 53.

### 3. Názvy cest (deterministické šifrování)

Každá složka cesty se šifruje zvlášť (složky, výpis, `MOVE` a kurzory změn serveru zůstávají funkční, server vidí strukturu stromu). Název složky je Base64URL (bez výplně) z `šifrový text | tag (16 B)`:

- **AES-256-GCM-SIV** (RFC 8452, `AES.GCM._SIV` z `_CryptoExtras` swift-crypto, BoringSSL na Apple i Linuxu) s konstantním nonce (samé nuly) a klíčem odvozeným z klíče vaultu přes HKDF s vlastním popiskem. GCM-SIV odolává opakování nonce: stejný vstup dá stejný výstup a prozradí jen, že je stejný, takže determinismus je vlastností schématu, ne křehkým předpokladem o unikátnosti nonce. Žádné vlastní primitivum ani složení.
- **AAD je `"N62N 1\n" + cesta rodiče`** (čistá cesta). Token zkopírovaný do jiné složky se neotevře, a stejný název ve dvou složkách má dva různé tokeny.
- **K POTVRZENÍ:** token je nejvýš 255 znaků, nejdelší název tedy má **175 bajtů UTF-8** (`SyncEncryptionLimits.maximumNameBytes`; 175 B + 16 B tagu = 191 B, což je v Base64URL bez výplně právě 255 znaků; kolem 87 českých znaků s diakritikou, protože písmeno s diakritikou má 2 bajty). Delší název skončí u své cesty jako chyba jedné cesty (`SyncAdapterError.rejected`), ostatní soubory se synchronizují. S3 klíč je navíc omezen na 1024 B celkem, což se u dlouhých názvů ve čtyřech a více úrovních složek může překročit; i to je chyba jedné cesty.
- Dešifrovaný název `.`, `..`, prázdný nebo s `/` či NUL se odmítne (podepsaný název není záruka bezpečné složky cesty).
- Cesta, která není v NFC, se odmítne (engine používá NFC; název z jiného zápisu by se ve vlastním výpisu nikdy neobjevil).
- Hlavička vaultu je na serveru jako `n62-vault.json` v kořeni. Token nikdy neobsahuje tečku, takže se s žádným šifrovaným názvem nemůže srazit.
- **Velikost písmen:** tokeny rozlišují velikost písmen. Server nebo proxy, která ji mění, nejde použít (výpis se pak pozná jako názvy, které se neotevřou, viz bod 5). `Poznámka.md` a `poznámka.md` jsou na serveru dva různé soubory s různými tokeny; kolize na souborových systémech bez rozlišení velikosti písmen řeší engine lokálně (viz [06](../06-sync.md), velikost písmen).

**Konstrukci jsem změnil proti první verzi** (HMAC-SHA256 jako syntetický nonce pro AES-GCM, tedy vlastní složení SIV): ta stála na unikátnosti 96bitového nonce pro různé vstupy, kolize má pravděpodobnost ~n²/2^97 (2^20 názvů ≈ 2^-57, 2^32 ≈ 2^-33), ne „zanedbatelnou pod 2^48“. S GCM-SIV tento předpoklad odpadá.

**K POTVRZENÍ (odchylka od návrhu):** návrh píše AES-SIV (RFC 5297); swift-crypto má jen AES-GCM-SIV (RFC 8452) se stejnými vlastnostmi (deterministické autentizované šifrování odolné vůči opakování nonce). Jiná cesta by byla nová závislost, nebo náhodné názvy s šifrovaným rejstříkem na serveru.

**Co deterministické šifrování názvů prozrazuje serveru** (známé úniky, přijaté):

- Že dva zápisy téže cesty jsou ten samý název (cesta se v čase nemění). Server tedy ví, které změny patří k témuž souboru.
- Struktura stromu: hloubku, počet souborů a složek v každé složce.
- **Délku každého názvu přesně na bajt** (token = délka názvu + 16 B, Base64): odhad „Poznámka.md“ proti „Seznam nákupu.md“.
- Že se soubor přejmenoval nebo přesunul, jako dvojici (smazání starého tokenu, vytvoření nového) v krátkém čase s podobnou velikostí.
- Nepřímo: že název vrácený do dřívější podoby (přejmenovat zpět) je znovu ten dřívější token.
- Neprozrazuje: že dvě složky obsahují stejný název (AAD s cestou rodiče), ani žádný znak názvu.

### 4. Klíče a hlavička

- **Klíč vaultu**: 256 náhodných bitů. Všechno ostatní (klíč souboru, názvů, ověření) je z něj odvozené přes HKDF-SHA256. Změna hesla proto **nepřešifrovává data**, jen znovu zabalí klíč.
- **Hlavička** `n62-vault.json` (**K POTVRZENÍ:** název místo `vault.json` z návrhu; JSON, čitelná, nic tajného): `format`, `version` (1), `vaultID` (16 náhodných B), `cipher`, `keyCheck` (HMAC ID vaultu pod odvozeným klíčem; umožní ověřit klíč z Keychainu bez hesla), `kdf` (`Argon2id`, `iterations` = počet průchodů `t`, `memoryKiB`, `parallelism`, sůl), `passwordWrap` (nonce a klíč vaultu zabalený AES-256-GCM) a volitelně `recoveryWrap`.
- **KDF**: Argon2id (RFC 9106, verze 1.3), výchozí 64 MiB, 3 průchody, 1 lane, sůl 16 B, heslo v NFC, stejně jako zamčené poznámky ([16](../16-zamcene-poznamky.md)). Implementace je jedna, sdílená s LockKitem (`LockKit.Argon2id`, viz [ADR 0012](0012-argon2id.md)). Přijímají se meze `LockPolicy.standard` (paměť 19 až 256 MiB, 2 až 6 průchodů, 1 až 4 lane, sůl 16 až 64 B; `VaultEncryptionPolicy`): server, který hlavičku ovládá, tak nemůže ochranu hesla zeslabit ani aplikaci zdržet nebo vyčerpat paměť. Parametry (`alg`, `t`, `m`, `p`, sůl) jsou součást AAD zabalení, jejich úprava na serveru rozbije zabalení místo aby ho zeslabila. Dřívější verze (před #621) používala PBKDF2-HMAC-SHA256 (600 000 iterací). Rozhodnutím vlastníka se PBKDF2 odstranilo úplně, i ze čtení: šifrovaný vault nikdo neměl, zpětná kompatibilita se nedrží. Hlavička s jiným `alg` než `Argon2id` skončí chybou `unsupportedKDF` (vault vytvořený starší verzí je třeba založit znovu).
- **AAD obou zabalení** obsahuje účel, `vaultID`, šifru a (u hesla) parametry KDF: zabalení nejde přenést do jiného vaultu ani změnit parametry.
- **Klíč pro obnovení**: 24 slov BIP-39 (`RecoveryKey` z `LockKit`, 256 bitů entropie), který zabalí klíč vaultu přes `HKDF(entropie, sůl = vaultID)` bez pomalé KDF. Nastavuje se při založení (výchozí) nebo později z odemčeného vaultu; po zapomenutém heslu nastaví heslo nové (`resetPassword`).
- **Špatné heslo** a poškozené zabalení se nedají rozlišit (`wrongPassword`). Špatné heslo nic nezapíše: ani soubor, ani hlavičku.
- **Změna hesla** zapíše hlavičku podmíněně (`If-Match`). Souběžná změna z druhého zařízení skončí `headerChanged`, nic se neztratí. Na úložišti bez podmíněných zápisů (`If-Match` se ignoruje) vrstva hlavičku těsně před zápisem znovu ověří přes `stat` a při jiné verzi vrátí `headerChanged`; mezi ověřením a zápisem ale zůstává krátké okno, ve kterém zastaralá kopie může novější hlavičku přepsat. Zařízení, která drží klíč (Keychain), změnou hesla nejsou dotčena.
- **K POTVRZENÍ:** **změna hesla neodvolá klíč vaultu.** Klíč zůstává stejný, jen se zabalí novým heslem. Server (zálohy, historie verzí souborů, útočník) má starou hlavičku a může ji vrátit; kdo zná staré heslo nebo starý klíč pro obnovení, otevře vault dál. Po úniku hesla je jediná náprava **nový vault** (nové úložiště, nahrání znovu). Totéž platí pro vrácení hlavičky serverem (rollback se týká i hlavičky). UI musí tohle říct.
- **Založení hlavičky na serveru bez podmíněných zápisů:** `create` zapisuje `createOnly`; server, který podmínky nedodržuje (viz capability `conditionalWrite`), nezabrání tomu, aby dvě zařízení založila vault současně. Druhá hlavička přepíše první, zařízení s první hlavičkou pak dostane `vaultChanged` a data jím zapsaná se neotevřou. Zakládat vault jen z jednoho zařízení.
- Uložení klíče: `VaultKeyStore` (protokol, `InMemoryVaultKeyStore` pro testy). V aplikaci `KeychainVaultKeyStore` (viz „Zapojení do aplikace“ níže).
- **K POTVRZENÍ:** `LockKit` je závislost jen pro `RecoveryKey` a `LockRandom` (zdroj náhody, který se ve zkouškách nahrazuje); KDF a zabalení jsou v `SyncKit`, protože `LockKit` je nevystavuje. Závislost vede stranou mezi dvěma nízkoúrovňovými balíčky, cyklus nevzniká.

**K POTVRZENÍ (odchylka od návrhu):** [06](../06-sync.md) a [16](../16-zamcene-poznamky.md) říkají, že šifrování vaultu používá „stejný formát a stejné klíče jako zamčené poznámky". Formát `.n62lock` (HPKE, `kid`, bez vazby na cestu a s příponou) se pro celý vault nehodí: nechrání před záměnou souborů mezi cestami, název by zůstal čitelný a klíče zamčených poznámek leží ve vaultu, který by se tak šifroval klíčem uloženým v sobě. Sdílí se proto jen kryptografické prvky (Argon2id se stejnými parametry a mezemi, klíč pro obnovení, styl AEAD s AAD), ne soubory. Zamčené poznámky (`*.n62lock`) cestují vaultem jako obyčejné soubory a jsou při šifrování vaultu zašifrované dvakrát.

### 5. Režimy se nesmějí míchat

- Klient bez šifrování proti šifrovanému úložišti: `PlaintextGuardAdapter` odmítne výpis, který obsahuje hlavičku, chybou `remoteIsEncrypted` dřív, než se cokoli stáhne nebo nahraje.
- Klient se šifrováním proti úložišti bez hlavičky: `remoteNotEncrypted` (úložiště obsahuje soubory) nebo prázdné úložiště, které se nastaví (`create`). **K POTVRZENÍ:** zapnout šifrování na úložišti, kde už něco je, nejde (`remoteNotEmpty`): „pozdější zapnutí = znovu nahrát vše" znamená založit prázdné úložiště. Hotový vault se převede na nové prázdné místo (viz „Převod na nové místo“); na místě se nikdy nepřešifrovává.
- Soubory, které nejsou šifrovaným názvem tohoto vaultu (soubor jiného klienta s tečkou nebo krátkým názvem), se ve výpisu vynechají (`listingIssues()`), nikdy se nepřepíšou a nikdy se nestáhnou. Název, který **má tvar našeho tokenu, ale neotevře se** (proxy změnila velikost písmen, složka přesunutá serverem, budoucí formát), se také vynechá, ale úplný výpis se pak vrací jako **neúplný** (`isComplete = false`): engine maže jen to, co server výslovně hlásí jako smazané, takže poznámky nezmizí z disku jako „smazané na serveru“. Problém je vidět v `listingIssues()`. Stejně se zachází s **přírůstkovým** výpisem (kurzor změn, kde je `isComplete` vždy `false`): ten maže podle `deleted` a `completeFolders`, takže při takovém názvu (například složka přesunutá serverem: stará cesta se dešifruje a je ve `deleted`, nová ne) vrstva vrátí `deleted` i `completeFolders` prázdné a **bez kurzoru** (`token: nil`). Engine posune kurzor jen na token výpisu, takže další běh udělá úplný výpis a ke ztraceným názvům se vrátí.
- Přírůstkový výpis (kurzor změn), který hlásí hlavičku jako smazanou, je stejné `headerMissing`; vrstva ho odmítne dřív, než se enginu vrátí cokoli, takže se kurzor neposune.
- Úplný výpis bez hlavičky je `headerMissing`, hlavička s jiným `vaultID` je `vaultChanged`: engine nedostane nic, z čeho by udělal mazání.
- **Chyby jedné cesty zůstávají chybami jedné cesty:** vrstva převádí své chyby (název moc dlouhý, nepoužitelná cesta, poškozená vzdálená verze) ve všech operacích včetně `move` na `SyncAdapterError.rejected`. Engine je pak hlásí u cesty (`failed`) a běh pokračuje; jiná chyba z adaptéru by zastavila každý další běh.

### 6. Přesun

Obsah je svázaný s cestou, takže `MOVE` na serveru by vytvořil soubor, který se neotevře. Vrstva přesun provede jako čtení, zápis pod novou cestou (`createOnly`) a smazání staré verze (jen když je to verze, která se četla). Přenáší se tedy obsah, ne jen název. Na úložišti bez podmíněných zápisů (smazání ignoruje `ifVersion`) vrstva těsně před smazáním zkontroluje verzi zdroje přes `stat` (best effort jako engine); když se mezitím změnila, nesmaže nic, nechá obě cesty a vrátí `preconditionFailed`. Když smazání po zápisu selže, existují obě cesty a engine je při dalším běhu zpracuje jako nový soubor (stejný obsah) a změněný starý, nic se neztratí.

## Model hrozeb

**Chráněno proti** serveru, který čte data (provozovatel, záloha, útočník s přístupem k úložišti) i proti serveru, který data mění: obsah souborů a jejich názvy jsou důvěrné a každá změna, zkrácení, záměna souborů nebo hlavičky se pozná a odmítne, lokální data zůstanou.

**Server vidí:** počet souborů, velikosti (obsah plus 53 B), časy zápisů a ETagy, strukturu složek a délky názvů (přesně na bajt), vzor změn (co se mění společně a kdy), které zápisy patří k téže cestě, a že jde o vault Note62 (hlavička). Zná parametry KDF a zabalený klíč, takže může útočit na heslo offline; proti tomu pomáhá jen silné heslo a paměťová náročnost Argon2id.

**Server nevidí:** obsah souborů, text názvů, rovnost obsahu dvou souborů (nová sůl při každém zápisu), rovnost názvů v různých složkách, heslo, klíč vaultu ani klíč pro obnovení.

**Nechráněno** (přijaté, mimo zadání):

- **K POTVRZENÍ:** **vrácení starší verze:** server může soubor vrátit na dřívější platnou verzi téže cesty, nebo smazat soubory. Vrstva nemá žádný trvalý stav a nepozná je. Engine to vidí jako změnu na straně serveru: starší verze přijde jako vzdálená změna a lokální stav se při neměnné lokální kopii přepíše, přepisovaný obsah jde ale do historie verzí a koše vaultu (viz [06](../06-sync.md)), takže se neztratí. Mazání hlídá pojistka `suspiciousRemoteDeletion`. Úplná ochrana by vyžadovala podepsaný čítač verzí na zařízeních (stav v klientovi nebo podepsaný manifest se sekvenčním číslem); je to rozšíření formátu (verze 2), ne součást části 1. **K POTVRZENÍ:** přijmout toto omezení pro první verzi.
- Zařízení, které ovládá útočník, a odemčená relace.
- Metadata mimo obsah (viz výše), časování a objem provozu.
- Kopie čitelných dat mimo vault (zálohy disku, Spotlight, historie verzí lokálního souboru).
- Zapomenuté heslo bez klíče pro obnovení: data na serveru jsou ztracená, lokální kopie zůstávají.
- **Hrubá síla offline proti heslu:** hlavička je pro server veřejná (sůl, parametry Argon2id, zabalený klíč), ani paměťově náročný Argon2id slabé heslo neochrání. Aplikace vynucuje nejméně 12 znaků a 5 různých (viz „Zapojení do aplikace“); generovaná fráze se nenabízí.
- **Starší verze aplikace** nemají `PlaintextGuardAdapter`: proti šifrovanému úložišti by nahrály čitelné poznámky vedle zašifrovaných. Před zapnutím šifrování je třeba aktualizovat všechna zařízení (nastavení to říká). Tato verze má guard povinný: účet bez šifrování nikdy nedostane adaptér bez něj (`AdapterPreparation`).

## Rozhodnutí k potvrzení vlastníkem (shrnutí)

Vše označeno **K POTVRZENÍ**; do potvrzení platí zvolená konzervativní varianta.

1. **AES-GCM-SIV místo AES-SIV** pro názvy cest (bod 3).
2. ~~PBKDF2-HMAC-SHA256 místo Argon2id/scrypt~~ Nahrazeno: od #621 Argon2id jako u zamčených poznámek (bod 4, [ADR 0012](0012-argon2id.md)).
3. **Vlastní formát souboru místo `.n62lock`** a nepřebírání „stejných klíčů“ (bod 4).
4. **Vrácení starší verze a smazání serverem se nepozná** (rollback neřešen, model hrozeb; ochrana = podepsaný čítač verzí ve verzi 2 formátu).
5. **Název hlavičky `n62-vault.json`** místo `vault.json` (bod 3 a 4): neshodne se s žádným tokenem ani s čitelným souborem uživatele.
6. **Závislost `SyncKit` → `LockKit`** (`RecoveryKey`, `LockRandom`; bod 4).
7. **Limit názvu 175 B UTF-8** a S3 klíč do 1024 B (bod 3).
8. **Zapnutí jen na prázdném úložišti** (bod 5), pozdější zapnutí = nové úložiště.
9. **Změna hesla neodvolá klíč** (nový vault po úniku; bod 4).
10. **Klíč v Keychainu** je ve výchozím stavu jen na tomto zařízení (`AfterFirstUnlockThisDeviceOnly`, bez iCloud Keychain a zálohy): nové zařízení chce heslo (nebo klíč pro obnovení). Uživatel může klíč volitelně sdílet přes iCloud Keychain (bod 18, issue #306).
11. **Síla hesla:** nejméně 12 znaků a 5 různých, bez generované fráze; hranici lze zpřísnit.
12. **Vypnutí šifrování je převod na nové prázdné čitelné místo** (od #631, dřív nešlo): vyžaduje heslo a výslovné potvrzení, po přepnutí smaže klíč a příznak, staré místo zůstane beze změny. Na místě se nikdy nepřešifrovává.
13. **Synchronizace po založení vaultu čeká na potvrzení uloženého klíče pro obnovení** a nepotvrzený klíč se při dalším zapnutí vytvoří a ukáže znovu (trvalý příznak).
14. **Šifrování nejde zapnout za běhu nešifrované synchronizace** při zakládání účtu (nejdřív vypnout). Vault, který už na serveru je, se zašifruje převodem na nové místo (bod 19), který synchronizaci sám zastaví.
15. **Nový klíč pro obnovení** vyžaduje potvrzení, protože starý hned přestane platit.
16. **Příznak `isEncrypted` je v `account.json`** (nejde o tajemství) a přežije změnu adresy serveru, klíč starého vaultu při ní mizí.
17. **Oznámení `note62d`, dotaz na kurzor a zkouška spojení** jdou mimo vrstvu, protože nenesou data vaultu (tabulka v „Zapojení do aplikace“).
18. **Sdílení klíče přes iCloud Keychain** je volba v nastavení, výchozí vypnuto (issue #306, oddíl „Sdílení klíče přes iCloud Keychain“ níže). Sdílená kopie je přidaná položka pod ID z hlavičky, položka zařízení zůstává. Zapnutí vyžaduje potvrzený klíč pro obnovení. Vypnutí smaže sdílenou kopii i na ostatních zařízeních účtu Apple, ale zařízení, která klíč už převzala, si ho nechají.
19. **Zapnutí a vypnutí šifrování u existujícího vaultu = převod na nové prázdné místo** (#631, varianta A): nahrání místního vaultu, ověření výpisu a vzorku, přepnutí účtu až po ověření, původní místo nikdy nezměněno (oddíl „Převod na nové místo“ níže).

## Důsledky

- Šifrovaný vault se **nedá číst serverem**, když je šifrovaný celý (plné šifrování); režim, kdy server klíč drží a serverové funkce fungují, je [ADR 0008](0008-sifrovany-prenos-note62d.md). Headless `note62d` (index, MCP, iCal nad vaultem; [13](../13-headless.md)) s ním nepracuje, protože obsah nepřečte. To je jediné, co se vylučuje. Jako úložiště pro synchronizaci `note62d` funguje dál: vrstva je nad adaptérem, změnový kurzor adaptéru se předává a engine ho používá, jen server o obsahu nic neví.
- Každý zápis i přesun jsou o 53 B větší, přesun přenáší obsah. Při přejmenování velké složky se přenese všechno, co je v ní.
- Názvy souborů delší než 175 B (UTF-8) se na šifrovaném úložišti nesynchronizují (`failed` u cesty).
- Hesla ani klíče se nikdy nevypisují: `VaultKey` má pevný popis, chyby nenesou tajemství, v hlavičce je jen zabalený klíč.

## Ověření

- Testovací vektory formátu (soubor, názvy, hlavička s heslem a klíčem pro obnovení) mají očekávané hodnoty spočítané nezávislou implementací (Python `cryptography`), takže změna formátu omylem selže (`EncryptionFormatTests`).
- Dvě zařízení přes server v paměti, server nevidí čitelný text ani názvy, přejmenování a mazání, poškozený/zkrácený/zaměněný soubor, hlavička vyměněná nebo chybějící, režimy šifrovaný/nešifrovaný, špatné heslo, změna hesla, klíč pro obnovení (`EncryptedSyncTests`, `VaultKeysTests`).
- Fuzz test enginu běží i přes šifrovací vrstvu (`EncryptedFuzzTests`).
- Skript, kterým jsou spočítané očekávané hodnoty (`Packages/SyncKit/Tests/SyncKitTests/Vectors/vectors.py`), se spouští `python3 -I` a je popsaný v záhlaví.
- Aplikace: dva klienti přes nastavení (`SyncEncryptionTests` v `SharedUI`): zapnutí na prázdném serveru, připojení druhého zařízení heslem, špatné heslo bez zásahu do dat, klient bez šifrování proti šifrovanému serveru, změna hesla a obnova klíčem, nic tajného v souborech, `UserDefaults` ani popisech stavu.
- Neověřeno: reálné servery (WebDAV, S3, `note62d`) přes vrstvu, Linux (CI), velké soubory (100 MB) a výkon KDF na iOS.

## Zapojení do aplikace (část 2)

Šifrování je vlastnost **účtu synchronizace** vaultu (`account.json`, pole `isEncrypted`, bez tajemství) a běží přes něj všechno, co jde na server.

### Kudy jde provoz na server

Adaptér vzniká jen v `SyncBackend` (`LiveSyncBackend`, `MemorySyncBackend`) a engine ho dostane **jen přes `AdapterPreparation`**: protokol `SyncBackend` nemá metodu, která by z účtu postavila engine bez ní. Šifrovaný účet dostane `EncryptedSyncAdapter` (`VaultEncryption.unlock` s klíčem ze zařízení), nešifrovaný `PlaintextGuardAdapter` (odmítne šifrované úložiště dřív, než se cokoli stáhne nebo nahraje). Surový adaptér (`makeAdapter`) používá jen `SyncService` na samotnou hlavičku (co je na serveru, založení, otevření heslem, změna hesla, klíč pro obnovení), nikdy na soubory vaultu.

| Místo | Co se děje se šifrováním |
|---|---|
| Běh synchronizace (úvodní sken, výpisy, čtení, zápisy, přesuny, mazání) | Přes vrstvu; engine ji nevidí. Bez klíče v Keychainu běh skončí `passwordRequired` a na server se nezapíše nic. |
| Změny od kurzoru (rozšíření `note62d`) | Kurzor je neprůhledný řetězec serveru a vrstva ho předává dál; přírůstkový výpis jde přes vrstvu (rozbor v bodu 5 výše). Server tak vidí totéž, co při úplném výpisu. |
| Oznámení `note62d` (WebSocket) a dotaz na aktuální kurzor | Mimo vrstvu. Oznámení nenese data („něco se změnilo“), dotaz posílá a dostává jen kurzor; nic z vaultu (cesta, název, obsah) tudy neprojde. Běh, který oznámení spustí, jde přes vrstvu. |
| Zkouška spojení (capability probe) | Mimo vrstvu. Zapisuje do dočasné složky vlastní zjevně syntetické objekty (náhodné názvy, bajty bez významu) a po sobě je maže; z vaultu nic. Funguje stejně na prázdném, nešifrovaném i šifrovaném serveru. |
| Žurnál zámků, vlastní soubory aplikace | Aplikace žádný žurnál zámků na serveru nemá. Zamčené poznámky (`*.n62lock`) jdou jako obyčejné soubory a jsou při šifrování vaultu zašifrované dvakrát. `.note62/` a `.trash/` se nesynchronizují. |
| Historie verzí, konflikty, obnova verze | Lokální; do konfliktu a historie jde čitelný obsah vaultu na zařízení, jako dosud. |

### Klíč, heslo, klíč pro obnovení

- **Keychain** (**K POTVRZENÍ:** ve výchozím stavu jen toto zařízení, bez iCloud Keychain; volitelné sdílení viz níže) (`KeychainVaultKeyStore`): jedna položka obecného hesla na vault (`com.note62.sync.key`, účet = UUID vaultu), data protection keychain, `AfterFirstUnlockThisDeviceOnly` (bez iCloud Keychain a bez zálohy), stejný vzor jako ostatní tajemství synchronizace. Klíč se nikdy nepíše do souboru ani do `UserDefaults`; synchronizace nic nelogguje.
- **Zapnutí** při zakládání účtu: u účtu, který šifrovat nechce, se synchronizace zapne hned jako dřív (guard nepustí nic na šifrovaný server; šifrovaný server si vyžádá heslo tlačítkem „Odemknout“, špatné heslo nic nezapíše). U účtu, který šifrovat chce (nebo už šifrovaný je), se účet uloží s vypnutou synchronizací a zjistí se, co server obsahuje (`VaultEncryption.inspect`): prázdný server → `create` (heslo dvakrát, potvrzení rizika ztráty); šifrovaný server → heslo (`unlock`); server se soubory bez hlavičky → odmítnuto (`serverNotEmpty`). Server, na který se nedá dosáhnout, nechá šifrovaný účet vypnutý: dokud se neví, co na serveru je, nic se nenahrává.
- **Šifrování nejde zapnout za běhu nešifrované synchronizace** (**K POTVRZENÍ**): běžící nešifrovaná synchronizace by po změně adresy nahrála vault čitelně na nový server dřív, než by se stihlo zašifrovat. Volba „Šifrovat“ je při zapnuté synchronizaci zakázaná a „Použít změny“ i vypínač to odmítnou (`turnOffFirst`): nejdřív synchronizaci vypnout, pak nastavit nový prázdný server se šifrováním. Vault, který už na serveru je, se zašifruje tlačítkem „Zašifrovat existující vault…“ (převod na nové místo, viz níže), které synchronizaci samo zastaví na dobu převodu.
- **Synchronizace se po založení vaultu zapne až po potvrzení klíče pro obnovení** (**K POTVRZENÍ**) („Uložil(a) jsem si ho“): do té doby je hlavička na serveru, klíč v Keychainu a nic se nenahrává. Příznak `recoveryKeyPending` v `account.json` se nastaví **před** zápisem hlavičky (a před výměnou klíče pro obnovení) a smaže ho až potvrzení. Příznak se shodí hned, když je jisté, že hlavička nevznikla (jiný vault tam už je – prohraný souběh, server není prázdný, slabé heslo, odmítnuté přihlášení), když se ukáže, že na serveru žádný vault není, a při změně adresy serveru (příznak patří vaultu na konkrétním serveru). Při nejasném selhání (síť před zápisem nebo po něm) zůstane. Důkaz „hlavička nevznikla“ u `alreadyEncrypted` platí jen tehdy, když se `PUT` s `createOnly` neopakuje: prostředník (například reverzní proxy), který po ztracené odpovědi `PUT` zopakuje, by nad vlastní hlavičkou dostal 412 a příznak by se mylně shodil. Je to přijaté omezení; důsledkem je jen to, že se u takového vaultu na nepotvrzený klíč nezeptáme. Dokud je nastavený, **službě se nedá synchronizace zapnout** (`setEnabled(true)` a uložení zapnutého účtu vrátí `recoveryKeyNotConfirmed`; kontrola je ve `SyncService`, ne ve formuláři) a otevření vaultu heslem drží synchronizaci vypnutou. Uživatele se pak zeptá („Máte klíč pro obnovení tohoto vaultu?“): **„Mám uložený klíč“** příznak jen smaže a nic na serveru nemění, **„Vytvořit nový klíč“** starý nahradí (ten přestane platit) a nový ukáže k potvrzení. Klíč pro obnovení uložený u jiného vaultu (jiné zařízení, prohraný souběh) se tak nikdy nevymění tiše. Obnova klíčem pro obnovení příznak maže (uživatel klíč prokazatelně má). **Výjimka:** příznak nastavený za běhu zapnuté synchronizace (výměna klíče pro obnovení z nastavení, uživatel zavřel okno před potvrzením) běh nezastaví, data jsou šifrovaná a nic se tím neohrozí; zastaví až pozdější uložení účtu se zapnutou synchronizací (`recoveryKeyNotConfirmed`), které otevře otázku o klíči, a v nastavení je u vaultu trvalý řádek s tlačítkem „Rozhodnout o klíči pro obnovení…“. Zavřená otázka se ztratí jen z obrazovky, ne z účtu.
- **Síla hesla** (**K POTVRZENÍ**): nejméně 12 znaků (po normalizaci do NFC) a nejméně 5 různých znaků; kontroluje se jen u nového hesla. Hlavička je pro server veřejná, takže slabé heslo chrání jen KDF.
- **Změna hesla** vyžaduje staré heslo, zapíše jen hlavičku (`changePassword`), ostatní zařízení s klíčem pokračují. **Zapomenuté heslo:** 24 slov otevře vault, nastaví nové heslo (`resetPassword`) a klíč uloží do Keychainu.
- **Změna adresy serveru** u šifrovaného účtu příznak zachová (nic se tiše nestane nešifrovaným) a smaže klíč starého vaultu; na novém serveru se postupuje znovu: šifrovaný server chce heslo, **prázdný server nabídne nový vault** („Založit šifrovaný vault“, nové heslo a potvrzení, nový klíč pro obnovení; krok `needsNewVault`), server se soubory se odmítne. Totéž nabídne „Odemknout“, když server hlášený jako šifrovaný žádný vault nemá.
- **Vypnutí šifrování** (**K POTVRZENÍ**; návrh o něm mlčel, od #631 viz „Převod na nové místo“): tlačítko „Vypnout šifrování…“ převede vault na nové prázdné čitelné místo a po přepnutí smaže klíč i příznak účtu. „Odebrat přihlašovací údaje“ dál smaže klíč i příznak účtu bez převodu; synchronizace se pak nastaví znovu jako nový účet (nešifrovaný jen na prázdném nebo nešifrovaném serveru), data na serveru zůstanou zašifrovaná.
- **Prohraný souběh při zakládání** (`alreadyEncrypted`): formulář vyzve k heslu vaultu, který je na serveru, a nové heslo vymaže.
- **Chyby:** `SyncFailure.Kind.passwordRequired` (server je šifrovaný a zařízení nemá klíč, **nebo na serveru leží jiný vault** (`vaultChanged`, prohraný souběh při zakládání `alreadyEncrypted`): nezkouší se znovu a starý engine se zahodí, čeká na heslo nového vaultu) a `.encryption` (hlavička chybí, poškozená data: zkouší se znovu s odkladem s novým engine, nic se nemaže). Chyby jedné cesty zůstávají v `failedFiles`. Odmítnuté přihlášení k serveru při práci s hlavičkou je „zadejte údaje“, ne chyba šifrování.

### Sdílení klíče přes iCloud Keychain (issue #306)

Volba „Sdílet klíč mezi mými zařízeními přes iCloud Keychain“ v Nastavení › Synchronizace › Šifrování (u šifrovaného účtu), **výchozí vypnuto**. Rozhodnutí (**K POTVRZENÍ**):

- **Dvě položky, ne jedna.** Položka zařízení (`com.note62.sync.key`, účet = místní UUID vaultu, `AfterFirstUnlockThisDeviceOnly`) se nemění a zůstává tou, se kterou zařízení pracuje. Sdílení přidá druhou, **synchronizovanou** položku (`com.note62.sync.key.shared`, `kSecAttrSynchronizable`, `AfterFirstUnlock`, data protection keychain). Důvod: synchronizovaná položka nemůže být `ThisDeviceOnly`; a hlavně místní UUID vaultu se mezi zařízeními nemusí shodovat, takže ji nelze použít jako adresu. Sdílená položka má účet = `vaultID` z veřejné hlavičky `n62-vault.json`, který zná každé zařízení, co se k serveru připojí. Z toho plyne, že přepnutí čte hlavičku ze serveru (bez serveru jde stav zjistit jen jako „neznámý“ a vypnout nejde).
- **Zapnutí** zkontroluje klíč zařízení proti hlavičce (`keyCheck`, zastaralý klíč se nesdílí) a uloží sdílenou kopii. **Odmítne se, dokud je klíč pro obnovení nepotvrzený** (`recoveryKeyNotConfirmed`, otevře se stejná otázka jako jinde): jinak by se další zařízení připojila bez hesla dřív, než o klíči pro obnovení někdo rozhodl. Naopak výměna klíče pro obnovení za běhu sdílení neruší.
- **Vypnutí** nejdřív zajistí, že klíč je na tomto zařízení (když tu chybí, vezme ho ze sdílené kopie), a potom sdílenou kopii smaže; iCloud Keychain smazání přenese na ostatní zařízení. Zařízení, které si klíč už zkopírovalo do své položky, dál funguje: klíč se zpětně odvolat nedá (stejně jako u změny hesla, bod 4).
- **Nové zařízení** po otestovaném spojení a rozpoznání šifrovaného serveru (`hasUsableKey`) hledá sdílenou kopii pod ID z hlavičky. Našla-li se, ověří se proti hlavičce (`keyCheck`), uloží se jako položka zařízení a vault se otevře bez hesla. Cizí nebo zastaralý klíč se nepoužije a zeptá se na heslo; sdílená kopie, kterou Keychain nepustí přečíst, také (heslo vždy funguje).
- **Chyby Keychainu** při zapnutí a vypnutí vrátí `keychain(text)` a stav zůstane, jaký byl (zapnutí selhalo = vypnuto, vypnutí selhalo = zapnuto).
- **Model hrozeb:** bezpečnost vaultu pak stojí i na účtu Apple a na kódech všech zařízení, která jsou v něm přihlášená (kdo je odemkne a má přístup k iCloud Keychain, má klíč, bez hesla). Text u volby to říká. Server dál klíč nevidí.
- **Odebrání přihlašovacích údajů** smaže jen položku zařízení; sdílená kopie zůstává, dokud ji uživatel nevypne přepínačem (jinak by smazání na jednom zařízení odebralo klíč všem).
- **Přepínač je na Macu i na iOS** (stejná logika v `SyncSettingsModel`, na iOS řádek `SyncKeySharingRow` v sekci Šifrování). Entitlements se nemění: položky jsou v data protection keychain pod skupinou aplikace, kterou doplní podepisování (`application-identifier`); do repa se žádné Team ID nedává.
- **Neověřeno testy:** skutečné chování iCloud Keychainu (doba doručení na druhé zařízení, vypnutá synchronizace Keychainu u uživatele, podpis a `keychain-access-groups` pro synchronizované položky) je třeba ověřit v podepsaném buildu na macOS i iOS.

### Doplnění (issue #304)

- **Klíč pro obnovení jde zrušit bez náhrady** (`VaultEncryption.removeRecoveryKey`, `SyncService.removeRecoveryKey()`, Nastavení › Synchronizace › Šifrování › „Odebrat klíč pro obnovení…“ na Macu i iOS). Z hlavičky na serveru zmizí `recoveryWrap`, zapisuje se podmíněně jako změna hesla (souběh skončí `headerChanged`); důkazem přístupu je klíč vaultu na zařízení (heslo není třeba), cizí klíč se odmítne (`keyDoesNotMatch`). Data ani ostatní zařízení se nemění. Příznak nepotvrzeného klíče se smaže (není co potvrzovat) a synchronizace, která na rozhodnutí čekala, se zapne. Po zrušení je jedinou cestou do vaultu heslo a zapomenuté heslo je konečné; nový klíč jde kdykoli vytvořit („Nový klíč pro obnovení…“). Akce chce potvrzení se zněním o tomto důsledku. **Stará hlavička:** server, jeho zálohy nebo historie verzí ji mohou mít dál, takže stará slova tam otevřou vault dál (stejné omezení jako u změny hesla, bod 4); UI to říká. Klíč pro obnovení se zruší jen u šifrovaného účtu a UI zjišťuje ze serveru, zda hlavička klíč má (`hasRecoveryKey`), aby nabídlo „Odebrat“ jen tehdy. **Na serveru `note62d` se akce nenabízí** (`canRemoveRecoveryKey`): `TransportHeader.replace()` odebrání zabalení odmítá záměrně ([ADR 0008](0008-sifrovany-prenos-note62d.md)), aby držitel samotného přístupového tokenu nemohl klíč pro obnovení odstranit, a server nepozná legitimní odebrání od útoku; klíč tam spravuje majitel serveru (`note62d encryption`).
- **Potíže výpisu v aplikaci.** Mac i iOS ukazují `listingIssues()` stejným `ListingIssueRows` (SharedUI): nečitelné názvy na serveru i pozastavené mazání (viz [06](../06-sync.md)).
- **Přepsání vzdálené verze lokální** (`SyncEngine.replaceRemoteName`, `SyncService.replaceRemoteVersion(named:)`, tlačítko „Nahradit kopii na serveru…“ u jména v jiné podobě Unicode) smaže ze serveru objekt, který leží pod jménem v NFD (`SyncAdapter.removeUnaddressableName`: WebDAV i S3 ho adresují přesně tak, jak ho server vypsal, bez normalizace), a běh pak nahraje soubor z vaultu pod jménem v NFC. Rozhodnutí: (1) **jen s lokálním souborem** téhož jména (po normalizaci), jinak se nic nesmaže (`cannotReplaceRemoteName`, v UI „soubor není ve vaultu“): kopie na serveru může být jediná; (2) **jen `nameNotNFC`** – jméno v NFD je adresovatelné přesně, kdežto druhé jméno u `duplicateName` surovou podobu nemá a u šifrovaného úložiště se jména nečitelných souborů (`unopenableName`) nedají přiřadit k lokálnímu souboru; (3) **jen u nešifrovaného účtu** (šifrovaná vrstva operaci odmítne); (4) **jen při zapnuté synchronizaci**, protože engine drží stav (po opravě zapomene potíž a vyžádá úplný výpis, aby nezůstal kurzor, který ji už nezmíní); (5) vždy po výslovném potvrzení, že kopii na serveru nejde obnovit.

### Převod na nové místo (issue #631)

Rozhodnutí vlastníka (varianta A z popisu PR #620): vault, který už na serveru je, se **nikdy nepřešifrovává na místě**. Zapnutí i vypnutí šifrování je převod na **nové prázdné místo** a účet se na něj přepne až po ověření. Původní místo se nikdy nemění ani nemaže (čte se jen kvůli ověření hesla při vypnutí a kontrole, že se na něm neobjevilo nic z nového místa): dokud se účet nepřepne, platí staré nastavení, a převod je tak vratný. Důvody proti přešifrování na místě (varianta B): přerušení by nechalo smíšený server (část čitelná, část šifrovaná), který dnešní ochrana proti míchání režimů odmítne, a všechna zařízení by musela být zavřená.

- **Jádro** (`VaultConversion` v `SyncKit`): místní vault (úplná kopie) se nahraje přes `destination`, což je šifrovací vrstva nového vaultu, nebo `PlaintextGuardAdapter` nového čitelného místa, během běhu synchronizačního enginu s prázdným stavem proti prázdnému místu (stejná pravidla a limity jako první synchronizace: filtr, limit 100 MiB, délka šifrovaného jména 175 B, žurnál zámků). Místní vault se jen čte (`UploadOnlyLocalStore`: zápis, přesun, smazání a vymazání selžou). Nic se nenahraje, dokud nejsou všechna jména použitelná (`namesTooLong`). Pak se **ověří**: výpis nového místa je úplný a odpovídá souborům, která engine zapsal (jména i velikosti), a vzorek až 25 souborů rovnoměrně rozložený přes seřazené cesty se stáhne, rozšifruje a porovná s nahraným obsahem. Stav synchronizace, který běh zanechá, se po přepnutí účtu stane stavem synchronizace nového místa, takže se nic nestahuje znovu.
- **Předpoklad:** synchronizace tohoto Macu musí být zapnutá a doběhnout bez chyby, bez selhaných souborů, konfliktů a nesynchronizovaných jmen (`conversionBlocker`). Služba ji před převodem spustí (`syncNow`), takže se do kopie dostane i to, co zapsala ostatní zařízení. Jinak se převod nespustí a řekne proč. Soubory nad limit velikosti se nepřevádějí (zůstanou jen na starém místě; výsledek je počítá a ukáže).
- **Nové místo musí být prázdné**, ověřuje se dvakrát (při přípravě a těsně před zápisem): server se soubory nebo s cizím vaultem se odmítne (`targetNotEmpty`), vault se nikdy „nepřipojí“. Nové místo nesmí být totéž místo, ani uvnitř starého, ani nad ním (`samePlace`: stejná složka, předek nebo potomek u WebDAV; stejný bucket s vnořenými předponami u S3): místo uvnitř starého by se ukázalo ve výpisu starého a staré místo uvnitř nového by nebylo prázdné. U `note62d` je „nové prázdné místo“ jiný vault téhož serveru (jiná adresa `/v/<jméno>/dav/`), který správce serveru založí v konfiguraci (`[[vaults]]`); klient jen zadá jeho adresu a žádná změna serveru není potřeba.
- **Zapnutí šifrování** (čitelný server → šifrovaný): heslo (aspoň 12 znaků, dvakrát) a potvrzení, že ztracené heslo nejde obnovit. Vault a klíč pro obnovení se vytvoří **bez zápisu na server** (`VaultEncryption.makeVault`) a klíč pro obnovení se ukáže a potvrdí ještě před prvním zápisem: kdo převod zruší dřív, nezanechá na serveru nic. Teprve pak se zapíše hlavička (`VaultEncryption.create(on:vault:)`, `createOnly`, stejná cesta jako založení nového vaultu) a nahraje se vault.
- **Vypnutí šifrování** (šifrovaný server → čitelný): data se zveřejní, proto je třeba **heslo vaultu** (ověří se proti hlavičce na starém serveru) a **výslovné potvrzení**, že data budou na novém místě čitelná. Po úspěšném přepnutí se smaže klíč vaultu z Keychainu zařízení, sdílená kopie v iCloud Keychain (pod ID z hlavičky starého vaultu) a příznak šifrování účtu; neúspěšné smazání klíče se ohlásí, převod se kvůli němu nevrací (klíč novému místu nepatří a nic s ním nejde).
- **Přepnutí je atomické** (pravidlo 4 `SyncService`): klíč nového vaultu (jen při zapnutí), přihlašovací údaje a `account.json` se mění společně, a selže-li kterýkoli krok, vrátí se zpět to, co už se změnilo. Účet zůstává zapnutý, příznak `isEncrypted` se přepne, `recoveryKeyPending` je `false` (klíč se potvrdil před zápisem).
- **Selhání a zrušení:** cokoli před přepnutím (chyba sítě, selhání jednoho souboru, neprošlé ověření, zrušení uživatelem, selhání přepnutí) nechá účet na starém místě, zahodí stav převodu a **uklidí nové místo**: smaže **jen objekty, které sám zapsal**: nové místo se obalí adaptérem (`ConversionPlace`), který si pamatuje cestu a verzi každého úspěšného zápisu (u zápisu, jehož odpověď se ztratila, jen cestu) a úklid maže právě tyto objekty, každý jen v zapsané verzi (hlavičku nakonec). Co mezitím zapsal někdo jiný nebo změnil, zůstane. Když se ukáže, že nové místo není prázdné (jiný Mac tam převedl dřív), nezapsalo se nic a neuklízí se vůbec. Co se smazat nepodaří, se spočítá a ohlásí (uživatel to na novém místě smaže sám). Prázdné složky po souborech na WebDAV mohou zůstat. Úklid běží i po zrušení úlohy.
- **Aliasy místa:** `samePlace` pozná jen shodnou nebo vnořenou adresu. Jiné jméno téže složky (Nextcloud `webdav` a `dav/files`, IP místo jména, jiný endpoint S3) se zachytí tím, že nové místo je u starého neprázdné; navíc se po zápisu hlavičky a po nahrání ověří přes `stat` na starém místě, že se tam nic z toho, co převod zapsal, neobjevilo, a jinak se převod zastaví a zapsané se uklidí. Uživateli to říká i text ve formuláři.
- **Tajemství jdou jen na týž server:** uložené přihlašovací údaje starého místa a vlastní HTTP hlavičky (tokeny) se převezmou jen pro stejný host a port; pro jiný server je nutné zadat nové přihlašovací údaje (`credentialsRequired`) a hlavičky se nepřebírají.
- **Pád a ukončení uprostřed:** před prvním zápisem se uloží malý záznam bez tajemství (směr, adresa nového místa, čas) vedle stavu synchronizace; po úspěšném i neúspěšném konci se smaže. Najde-li ho služba při startu, smaže rozpracovaný stav převodu, ukáže upozornění (účet je na starém místě beze změny, na novém mohlo něco zůstat a uživatel to tam smaže) a záznam zmizí po zavření upozornění. Zapsané objekty se po pádu samy neuklízejí, protože se nezaznamenávají na disk (u šifrovaného cíle by to byly jen tokeny, u čitelného jména poznámek). Ukončení aplikace (⌘Q) během převodu se zeptá, zda ho zrušit.
- **Souběh:** po dobu převodu je synchronizace zastavená (`quiesce`) a změny účtu čekají (`exclusive`); po převodu (úspěšném i neúspěšném) pokračuje: s novým místem, nebo se starým.
- **Co uživatel dostane na konci:** původní data na starém místě zůstala (čitelná při zapnutí šifrování, šifrovaná při vypnutí) a smaže je uživatel sám; ostatní zařízení je třeba přepnout na novou adresu (a při zapnutí šifrování zadat heslo) a do té doby nesmějí synchronizovat se starým místem, jinak se jejich změny na nový server nedostanou. Klient bez šifrování (i starší verze) nový šifrovaný server odmítne jako šifrovaný (`remoteIsEncrypted`), takže se nic nesmíchá.
- **Neřeší se:** automatické přepnutí ostatních zařízení, mazání starého místa, převod za běhu synchronizace jiného zařízení (změna, kterou jiné zařízení zapsalo na starý server po poslední synchronizaci tohoto Macu, se do nového místa nedostane sama; zařízení, které ji zapsalo, ji po přepnutí na novou adresu nahraje z místní kopie).

### Mimo rozsah části 2

- iOS: nastavení a běh jsou hotové (F5-6, #312), viz [06](../06-sync.md); chování šifrování je stejné jako na Macu (od #304 včetně zrušení klíče pro obnovení a potíží výpisu).
- Zapnutí šifrování na serveru, kde už něco je, a vypnutí šifrování: hotovo jako převod na nové prázdné místo (#631, viz „Převod na nové místo“), nikdy přešifrování na místě.
- Přepsání vzdálené verze u `duplicateName`, `unopenableName` a u šifrovaného účtu (viz Doplnění).
- Zobrazení stavu iCloud Keychainu a dohledání osiřelých sdílených položek.
