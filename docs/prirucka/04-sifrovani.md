# 04 – Šifrování

Note62 má tři na sobě nezávislé mechanismy:

| Mechanismus | Chrání | Kde je klíč | Stav na `main` |
| --- | --- | --- | --- |
| **Zamčené poznámky** (`.n62lock`) | obsah vybraných poznámek na disku, na serveru i v zálohách | klíčový pár vaultu; soukromý klíč zabalený heslem, v Keychainu zařízení s Touch ID nebo Face ID | Hotovo na Macu, iPhonu a iPadu včetně příloh a žurnálu zámků (LockKit, aplikace); `n62` zamyká a odemyká jednotlivé soubory. Nové páry klíčů hybridní postkvantové (X-Wing) na macOS / iOS 26, jinak klasické (ADR 0009, #322); převod stávajících párů bez UI (#307). |
| **Šifrování vaultu** (ADR 0007) | názvy i obsah všech souborů na synchronizačním serveru | symetrický klíč vaultu, zabalený heslem v hlavičce `n62-vault.json`; v Keychainu zařízení | Hotovo: jádro v SyncKit, nastavení na Macu i iOS, převod existujícího vaultu na šifrovaný a zpět. |
| **Šifrovaný přenos `note62d`** (ADR 0008) | synchronizaci mezi aplikací a `note62d` přes nedůvěryhodnou cestu (TLS inspekce, cizí proxy) | klíč vaultu drží server | Hotovo: server (#310) i aplikace (#314). Ověření v provozu zbývá (#311). |

Všechny tři používají CryptoKit na Applu a swift-crypto (`Crypto`, `_CryptoExtras`, `4.0.0..<5.0.0`) na Linuxu. Hybridní sada X-Wing je v CryptoKitu od macOS / iOS 26 a ve swift-crypto od 4.0, takže jde na Macu i na Linuxu (ADR 0009, #603). Vlastní kryptografické primitivy kód nemá, jen skládá standardní (AES-GCM, AES-GCM-SIV, HPKE, HKDF, HMAC) a referenční implementaci Argon2id (RFC 9106; v CryptoKitu ani swift-crypto není). PBKDF2 se nepoužívá.

## Zamčené poznámky

Kód: `Packages/LockKit/Sources/LockKit/`, aplikace `Apps/Note62-macOS/LockViews.swift`, `LockUnlockViews.swift`, `Apps/Note62-iOS/LockViews.swift`, `Packages/SharedUI/Sources/SharedUI/DeviceLockServices.swift`, `Packages/SharedUI/Sources/SharedUI/VaultLockModel.swift`, `VaultSession+Locks.swift`, CLI `Tools/n62/Sources/N62CLI/LockCommands.swift`. Popis formátu i v `Packages/LockKit/README.md`.

### Hierarchie klíčů

```mermaid
flowchart TB
    pw["Heslo uživatele<br/>(NFC)"] -->|"Argon2id<br/>64 MiB, 3 průchody, sůl 16 B"| kek1["klíč zabalení"]
    rk["Klíč pro obnovení<br/>(24 slov BIP-39, 256 bitů)"] -->|"HKDF-SHA256<br/>salt = kid"| kek2["klíč zabalení"]
    kek1 -->|AES-256-GCM| sk["Soukromý klíč páru (kid), 32 B:<br/>X25519, nebo seed X-Wing"]
    kek2 -->|AES-256-GCM| sk
    kc["Keychain zařízení<br/>(Touch ID)"] -.->|"uložený soukromý klíč"| sk
    pk["Veřejný klíč páru<br/>(X25519 32 B / X-Wing 1216 B)"] -->|"HPKE (zamknout jde bez hesla)"| dk["Datový klíč souboru 32 B"]
    sk -->|"HPKE otevření"| dk
    dk -->|"AES-256-GCM"| file["Obsah Note.md.n62lock"]
```

- **Sady** (`LockKeySuite`, `LockSuite.swift`, ADR 0009): **klasická** X25519 (HPKE DHKEM(X25519, HKDF-SHA256)) a **hybridní** X-Wing (ML-KEM-768 + X25519, HPKE sada `XWingMLKEM768X25519_SHA256_AES_GCM_256` z CryptoKitu). Hybridní zabalení drží, i kdyby padl X25519 (kvantový počítač) nebo ML-KEM. Pár má jednu sadu po celou dobu života. Hybridní sadu umí zařízení s macOS / iOS 26 a Linux (`n62`, `note62d`) se swift-crypto 4 (`HybridBackend.isAvailable`); formát je bajtově shodný, testy čtou soubory vytvořené oběma implementacemi.
- **Volba sady:** `LockKeyFile.create` má výchozí sadu hybridní a na zařízení bez ní selže. Aplikace (`VaultLockModel.setUp`) a `n62 lock` při prvním nastavení volí `LockKeySuite.preferredForNewPairs`: hybridní, kde to systém umí, jinak klasickou. Nastavení › Zabezpečení › „Ochrana klíčů“ ukáže, kterou (`Apps/Note62-macOS/SecuritySettingsView.swift`).
- **Bez tiché degradace:** hybridní pár nikdy nezapíše klasický soubor; přebalení nebo vyřazení hybridního páru na klasický vrací `downgradeRefused`. Zařízení bez X-Wing hybridní pár neodemkne, nezašifruje do něj a nezaloží ho (`hybridUnsupported`, v aplikaci „Tento vault používá novější ochranu klíčů, kterou tento systém neumí…“); strukturu souboru i soubor páru ale přečte.
- **Převod** klasického páru na hybridní připravuje `LockKeyFile.upgradingToHybrid` (`LockKeyUpgrade.swift`): uloží hybridní pár, přepne `locked.json`, vyřadí starý pár (soukromý klíč zapečetěný na nástupce) a přebalí soubory (`LockSession.migrate` mění jen `kid`, `wrap`, `encKey`). Aplikace ani `n62` převod zatím nenabízejí (#307). Kopie souborů mimo zařízení (server, záloha, historie verzí) zůstávají se starým zabalením.
- Na vault je jeden aktivní klíčový pár (`kid`, `primaryKid` v `locked.json`). Každý soubor má vlastní náhodný 32B datový klíč zabalený HPKE na veřejný klíč – **zamknout jde bez hesla**, odemknout jen se soukromým klíčem.
- Soukromý klíč je ve `.note62/lock-keys/<kid>.json` zabalený heslem (`passwordWrap`) a volitelně klíčem pro obnovení (`recoveryWrap`).
- `LockKit` umí i vyřazení páru s nástupcem (`retired`) a přebalení (`LockSession.migrate`, `retiring`, `adding`), ale **aplikace ani `n62` je nevolají**. Heslo jde v aplikaci změnit (`changingPassword`, [16](../16-zamcene-poznamky.md#changing-the-password)) nebo obnovit klíčem pro obnovení.

### Formát `.n62lock`

`LockedFile` (`LockFormat.swift`). Přesně tři řádky oddělené `LF` (plus nepovinné `\n` na konci):

```
N62LOCK 1
{"alg":"AES-256-GCM","kid":"<kid>","wrap":"HPKE-X25519|HPKE-XWING","encKey":"<b64>","nonce":"<b64>"}
<base64(šifrový text || tag 16 B)>
```

| Pole | Hodnota |
| --- | --- |
| řádek 1 | `N62LOCK 1` (magie `N62LOCK`, verze `1`) |
| metadata | JSON s klíči přesně `alg`, `kid`, `wrap`, `encKey`, `nonce` v tomto pořadí, jen ASCII, bajtově shodný s kanonickou podobou, nejvýš 4096 B (`maximumMetadataBytes`; hybridní `encKey` má 1560 znaků Base64); neznámé nebo chybějící klíče se odmítnou, Base64 musí být kanonické |
| `alg` | `AES-256-GCM` |
| `kid` | `[A-Za-z0-9_-]{1,64}`; nové jsou 16 náhodných bajtů jako 32 hex znaků |
| `wrap` | `HPKE-X25519`: HPKE (RFC 9180) v režimu base, DHKEM(X25519, HKDF-SHA256), HKDF-SHA256, AES-256-GCM. `HPKE-XWING`: HPKE s KEM X-Wing (ML-KEM-768 + X25519), HKDF-SHA256, AES-256-GCM. `info = "N62LOCK 1\n<wrap>\n<kid>"`, takže sadu ani `kid` nejde v souboru vyměnit. Sada souboru musí odpovídat sadě páru. |
| `encKey` | `enc` HPKE + zabalený datový klíč (32 + 16 B): klasicky 80 B (`enc` 32 B), hybridně 1168 B (`enc` 1120 B); délka musí sedět k `wrap` |
| `nonce` | 12 B náhodně |
| tělo | AES-256-GCM, AAD `"N62LOCK 1\nAES-256-GCM\n<nonce b64>"` (stejné AAD dostává i HPKE); aspoň 16 B |

Soubor `Note.md` se zamčením stane `Note.md.n62lock`. Chyby jsou typované (`LockError`) a dešifrování nikdy nevrátí částečný text.

### Soubory klíčů

`.note62/lock-keys/<kid>.json` (`LockKeyFile`; verze 1 = klasický pár, verze 2 = hybridní pár s polem `suite`; JSON s odsazením, seřazenými klíči, data ISO 8601, binární data Base64):

| Pole | Význam |
| --- | --- |
| `version` | `1` (klasický), `2` (hybridní); verze a sada se musí shodovat, starší sestavení verzi 2 odmítne |
| `suite` | jen ve verzi 2: `XWING-MLKEM768-X25519` |
| `kid` | ID páru |
| `createdAt` | čas vytvoření (celé sekundy) |
| `publicKey` | veřejný klíč: X25519 32 B, X-Wing 1216 B |
| `passwordWrap` | `{kdf: {alg: "Argon2id", iterations, memoryKiB, parallelism, salt}, wrap: {nonce (12 B), ciphertext (32 + 16 B)}}` |
| `recoveryWrap` | `{nonce, ciphertext}`, nepovinné |
| `retired` | `{at, successor, sealedPrivateKey}`, nepovinné (soukromý klíč zapečetěný HPKE na nástupce) |

AAD zabalení: `"N62LOCK-KEY 1\n<účel>\n<kid>\n<veřejný klíč b64>\n<navíc>"`, kde účel je `password`, `recovery` nebo `retired`; u hesla „navíc“ = `"<alg>\n<iterations>\n<salt b64>"` a u Argon2id ještě `"\n<memoryKiB>\n<parallelism>"`, takže změna parametrů KDF v souboru zabalení rozbije.

Další soubory: `.note62/locked.json` = `{"version":1,"primaryKid":"<kid>"}`, `.note62/locked-folders/<id>.json` = `{"version":1,"path":"<čitelná cesta>"}`. První nastavení serializuje `flock` na `.note62/locked.json.lock` (aplikace i `n62`), stejně změnu hesla a zápis souboru s klíči synchronizací. Zápis přes dočasný soubor `0600`, `fsync`, `rename` a `fsync` složky.

### Heslo, KDF a klíč pro obnovení

- **KDF zamčených poznámek:** Argon2id (RFC 9106, verze 1.3, vendorovaná referenční implementace `CArgon2`, `Argon2id.swift`), výchozí 64 MiB, 3 průchody (`iterations`), 1 lane, sůl 16 B, výstup 32 B; parametry jsou v souboru páru (`memoryKiB`, `parallelism`) a v AAD. Přijímá se paměť 19 až 256 MiB, 2 až 6 průchodů, 1 až 4 lane a sůl 16 až 64 B, jinak `kdfParametersOutOfRange` dřív, než se cokoli spočítá (`LockPolicy.standard`). Soubor s jiným `alg` (včetně dřívějšího PBKDF2-HMAC-SHA256) se odmítne chybou `unsupportedKDF`. Heslo se před odvozením normalizuje na NFC. **Šifrování vaultu** (`n62-vault.json`) používá tentýž Argon2id (`LockKit.Argon2id`) se stejnými výchozími parametry a mezemi (`VaultEncryptionPolicy`).
- **Heslo k zamčeným poznámkám:** aplikace kontroluje jen, že není prázdné a je dvakrát stejné (`LockViews.swift`). Minimální délku nemá.
- **Klíč pro obnovení** (`RecoveryKey.swift`): 32 B entropie jako 24 anglických slov BIP-39 (kontrolní součet = první bajt SHA-256, 264 bitů = 24 × 11). Při čtení se ignoruje velikost písmen a druh mezer, kontrolní součet se porovnává v konstantním čase. Klíč zabalení = HKDF-SHA256(entropie, salt = `kid`, info = `"N62LOCK-KEY 1 recovery"`). Do vaultu se nikdy nezapíše. Aplikace ho po zobrazení nabídne zkopírovat a schránku po 120 s vymaže, pokud se nezměnila.

### Keychain, Touch ID a Face ID

`KeychainLockKeyStore` (`Packages/SharedUI/Sources/SharedUI/DeviceLockServices.swift`, společné pro Mac i iOS):

- Obecné heslo, služba `com.note62.lock-key`, účet `<kid>`, Data Protection Keychain.
- Řízení přístupu `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` + `.biometryCurrentSet`: nový otisk prstu položku zneplatní a jednou je třeba heslo. Nesynchronizuje se.
- Hodnota je surový 32B soukromý klíč (u hybridního páru 32B seed X-Wing). Položku pro pár, jehož sadu systém neumí, aplikace nepoužije ani nesmaže. Po načtení se porovná s veřejným klíčem v souboru klíče (v konstantním čase); zastaralá položka se smaže.
- Když uložení selže (třeba nepodepsaný build bez oprávnění Keychainu), odemyká se heslem.

**Automatické zamčení na Macu:** po nečinnosti (`lockIdleMinutes`, výchozí 5 min, 0 = nikdy), při uspání Macu, uspání displeje, zamčení obrazovky a zavření okna; ručně ⌘L. Zamčení zahodí `LockSession`, takže i opožděné čtení selže.

### Zacházení s otevřeným textem

- **Zamčení:** `X.md.n62lock` se zapíše výlučně (nikdy přes existující soubor), přečte zpět, ověří se, že se zdroj mezitím nezměnil, a pak se otevřený soubor **smaže** (`removeItem`), ne přepíše nulami a ne do koše (`VaultSession+Locks.swift`).
- **Uložení odemčené poznámky:** zašifruje se znovu a atomicky nahradí, jen když SHA-256 souboru odpovídá tomu, co editor naposledy četl nebo zapsal. Žádný dočasný otevřený soubor ani mezipaměť.
- **Paměť:** mazání tajemství je nejlepší snaha (`LockBytes.wipe` na `Data` a `[UInt8]`); `SymmetricKey`, `PrivateKey` a řetězce hesel se nemažou, `mlock` se nepoužívá.
- **Index:** obsah zamčené poznámky se neindexuje (IndexKit bere jako poznámku jen `.md`); při zamčení aplikace volá `scrub()` indexu (`secure_delete`, FTS `optimize`, checkpoint WAL). Hledání v odemčených poznámkách přes dočasný index v paměti (návrh v `docs/16`) v kódu není – obsah zamčených poznámek se tedy nehledá vůbec (neověřeno spuštěním).
- **Agenti a MCP:** zamčené poznámky vidí jen jménem (`type: "locked"`); obsah začínající `N62LOCK` se bere jako zamčený a zápis takového obsahu se odmítne (`MCPKit/NoteAccess.swift`, `NoteWriteSupport.swift`). Konverzace agenta, která se zamčené poznámky týkala, se ukládá zašifrovaná jako `<id>.json.n62lock`.
- **Notifikace:** úkoly ze zamčených poznámek nikdy notifikaci nevyvolají (text v nastavení Úkoly).

### Co zůstává čitelné

Názvy souborů (`X.md.n62lock`), velikosti, časy, struktura složek, cesty zamčených složek v `.note62/locked-folders/`, veřejný klíč a parametry KDF v souboru klíče. Přílohy zamčených poznámek se šifrují jako `<název>.n62lock`; čitelná zůstane příloha nad 50 MB a sdílená příloha, u které uživatel zvolí ponechat ji čitelnou ([16](../16-zamcene-poznamky.md#stav-žurnálu-a-příloh-f2-5)).

### Co se synchronizuje

Soubory `.n62lock` se synchronizují jako běžné neprůhledné soubory. Ze složky `.note62/` se se zámky synchronizují `lock-keys/`, `locked.json`, `locked-folders/` a žurnál `lock-journal/` (`SyncKit/LockPaths.swift`), takže druhé zařízení dostane i klíč zabalený heslem a zamčené poznámky na něm otevře stejné heslo. Klíč v Keychainu (Touch ID, Face ID) zůstává na zařízení.

## Šifrování vaultu (ADR 0007)

Kód: `Packages/SyncKit/Sources/SyncKit/Encryption/` (`VaultHeader.swift`, `VaultKey.swift`, `VaultCrypto.swift`, `NameSIV.swift`, `EncryptedSyncAdapter.swift`, `VaultEncryption.swift`), aplikace `Packages/SharedUI/Sources/SharedUI/Sync/SyncEncryption.swift`, `Apps/Note62-macOS/SyncEncryptionViews.swift`.

Šifruje se na zařízení před odesláním: server vidí jen šifrované názvy a obsah. Vrstva `EncryptedSyncAdapter` obalí libovolný adaptér (WebDAV, S3), engine synchronizace o šifrování neví.

### Hlavička `n62-vault.json`

V kořeni vzdáleného úložiště, čitelný JSON (odsazený, seřazené klíče), **bez tajemství** (`VaultHeader.swift`):

| Pole | Hodnota a kontrola |
| --- | --- |
| `format` | `"note62-vault"` |
| `version` | `1`; vyšší = `unsupportedVersion` |
| `vaultID` | 16 náhodných bajtů, Base64URL bez zarovnání |
| `cipher` | `"AES-256-GCM"` |
| `keyCheck` | 32 B: HMAC-SHA256(klíč = HKDF(kořenový klíč, info `"N62 key check v1"`), zpráva = `vaultID`) |
| `kdf` | `{alg: "Argon2id", iterations (= t), memoryKiB, parallelism, salt}`; při vytvoření t = 3, 64 MiB, 1 lane, sůl 16 B; přijímá 2–6 průchodů, 19–256 MiB, 1–4 lane, sůl 16–64 B; jiný `alg` = `unsupportedKDF`, mimo meze nebo chybějící pole = `kdfParametersOutOfRange` |
| `passwordWrap` | `{nonce (12 B), sealed (32 + 16 B)}`, AES-256-GCM, AAD `"N62VAULT 1\npassword\n<vaultID>\n<cipher>\n<alg>\n<iterations>\n<salt b64>\n<memoryKiB>\n<parallelism>"` |
| `recoveryWrap` | nepovinné, stejný tvar; klíč = HKDF-SHA256(entropie klíče pro obnovení, salt = `vaultID`, info `"N62VAULT 1 recovery wrap"`), AAD `"N62VAULT 1\nrecovery\n<vaultID>\n<cipher>"` |

Po rozbalení se klíč ještě ověří proti `keyCheck`.

### Klíče

`VaultKey.swift`: kořenový klíč vaultu je 32 náhodných bajtů. Z něj HKDF-SHA256 (prázdná sůl): klíč názvů (`"N62 name encryption key v1"`) a klíč kontroly (`"N62 key check v1"`). Klíč obsahu se odvozuje pro každý zápis zvlášť: HKDF(kořen, salt = 32 náhodných bajtů, `"N62 file key v1"`).

### Formát souboru na serveru

`VaultCrypto.swift`:

```
"N62E" | verze 0x01 | sůl 32 B | šifrový text AES-256-GCM | tag 16 B
```

- Hlavička 37 B, celková režie **53 B**.
- Nonce GCM je konstantních 12 nulových bajtů – bezpečné, protože klíč je pro každý zápis nový (náhodná sůl).
- AAD = `"N62E 1\n" + cesta`: soubor přesunutý serverem na jinou cestu se neotevře.
- Bez dělení na bloky a bez zarovnání velikosti; celý soubor v paměti, nejvýš 100 MiB (`SyncOptions.maximumFileSize`).

### Názvy

`NameSIV.swift`, `VaultCrypto.encryptComponent`: každá část cesty se šifruje zvlášť **AES-256-GCM-SIV** (RFC 8452, `AES.GCM._SIV` z `_CryptoExtras`) s nulovým nonce a AAD `"N62N 1\n" + čitelná cesta rodiče`. Token = Base64URL bez zarovnání ze `šifrový text || tag`. Deterministické: stejný název ve stejné složce dá stejný token (potřebné pro hledání cesty bez stahování výpisu). Název nejvýš 175 B UTF-8; názvy mimo NFC a názvy, které se rozšifrují na `.`, `..`, prázdný řetězec, `/` nebo NUL, se odmítnou.

### Chování adaptéru

- Identifikátor úložiště `"<vnitřní>#n62enc:<vaultID>"`.
- Odebere schopnosti `contentHash` a `serverSideMove`; přesun je čtení + zápis `createOnly` + smazání (obsah je svázaný s cestou).
- Hlavička se znovu ověří při každé změně její verze; cizí `vaultID` nebo `keyCheck` = `vaultChanged`. Úplný výpis bez hlavičky = `headerMissing`.
- `PlaintextGuardAdapter` odmítne šifrované úložiště u nešifrovaného účtu a naopak.

### Založení, heslo, obnova

`VaultEncryption.swift`:

- `create` jen na prázdném úložišti; hlavička se zapíše `createOnly`.
- `changePassword` a `resetPassword` (klíčem pro obnovení) zapíší novou sůl a nonce a přebalí **týž** klíč, podmíněně podle verze hlavičky. Změna hesla tedy neodvolá staré hlavičky (kdo má starou hlavičku a staré heslo, klíč dál otevře).
- `setRecoveryKey` nahradí klíč pro obnovení, `removeRecoveryKey` ho zruší bez náhrady (z hlavičky zmizí `recoveryWrap`, data se nemění).
- Zapnutí a vypnutí u existujícího vaultu je převod na nové prázdné místo (`VaultConversion` v `SyncKit`, `SyncService.prepareConversion` a `runConversion` v SharedUI, #631), viz níže; na místě se nikdy nepřešifrovává.
- **Síla hesla** (aplikace): aspoň 12 znaků a 5 různých po NFC (`SyncEncryptionPassword`, `SyncEncryption.swift`).
- **Keychain:** služba `com.note62.sync.key`, účet = UUID vaultu malými písmeny, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, bez biometrie, nesynchronizuje se. Nové zařízení vždy chce heslo nebo klíč pro obnovení.

### Převod na nové místo (zapnutí a vypnutí šifrování)

Kód: `Packages/SyncKit/Sources/SyncKit/Conversion/`, `Packages/SharedUI/Sources/SharedUI/Sync/SyncConversion.swift`, `SyncConversionModel.swift`, Mac `Apps/Note62-macOS/SyncConversionViews.swift`.

- **Princip:** vault se nikdy nepřešifrovává na místě. Místní vault (úplná kopie, synchronizace musela doběhnout bez chyb a konfliktů) se nahraje na **nové prázdné místo** a účet se na ně přepne až po ověření. Původní místo se nikdy nemění ani nemaže, takže převod je vratný.
- **Zapnutí:** nové heslo a klíč pro obnovení se vytvoří bez zápisu na server a klíč se ukáže a potvrdí před prvním zápisem. Pak se zapíše hlavička (`createOnly`) a nahraje se vše zašifrovaně se stavem od nuly.
- **Vypnutí:** vyžaduje heslo vaultu a výslovné potvrzení (data se zveřejní). Po přepnutí se smaže klíč z Keychainu, sdílená kopie z iCloud Keychain a příznak šifrování.
- **Ověření:** výpis nového místa musí odpovídat tomu, co engine nahrál (jména, velikosti), a vzorek 25 souborů se stáhne, rozšifruje a porovná.
- **Chyba nebo zrušení:** účet zůstane na starém místě a uklidí se jen objekty, které převod sám zapsal (`ConversionPlace`, s verzí zápisu); cizí data na novém místě zůstanou, co se nesmaže, se ohlásí. Pád uprostřed se při dalším startu oznámí (záznam bez tajemství vedle stavu synchronizace).
- **Tajemství:** uložené přihlašovací údaje a vlastní hlavičky starého místa se předají jen na týž host; jinak se zadávají znovu.
- **Po převodu:** původní data na starém místě smaže uživatel sám; ostatní zařízení je třeba přepnout na novou adresu (s heslem), do té doby nesmějí synchronizovat se starým místem.

### Co server vidí

Počet souborů, jejich velikosti (obsah + 53 B), časy a ETagy, strukturu složek a přesné délky názvů (token = název + 16 B), které zápisy patří k téže cestě a vzorce změn, parametry KDF a zabalený klíč (umožňuje hádat heslo offline). Vrácení starší verze nebo smazání souboru serverem se nepozná.

## Šifrovaný přenos `note62d` (ADR 0008)

Kód: `Tools/note62d/Sources/Note62dKit/TransportEncryption.swift`, `DAVEndpoint+Encrypted.swift`, `EncryptionCommands.swift`, `ServerConfiguration+Encryption.swift`, `TransportLimits.swift`, `TransportGuards.swift`; v SyncKit `VaultTransportCipher` (`Encryption/VaultTransport.swift`).

**Model.** Žádný zvláštní handshake ani párování: „šifrovaný přenos“ znamená, že `note62d` klientům na WebDAV ukazuje **šifrované úložiště ve formátu ADR 0007**, zatímco na disku drží vault čitelně. Server má klíč vaultu (ne heslo), takže MCP, index a iCal dál fungují. Aplikace se k takovému serveru připojí stejně jako k jakémukoli šifrovanému úložišti (`EncryptedSyncAdapter` nad `WebDAVAdapter`) a zadá heslo.

```mermaid
sequenceDiagram
    participant A as Aplikace (EncryptedSyncAdapter)
    participant P as Prostředník (TLS inspekce)
    participant D as note62d
    participant V as Vault na disku (čitelně)
    A->>P: GET /dav/n62-vault.json
    P->>D: GET /dav/n62-vault.json
    D-->>A: hlavička (zabalený klíč)
    Note over A: heslo → klíč vaultu
    A->>P: PUT /dav/<token názvu> (N62E…)
    P->>D: PUT (šifrovaně)
    D->>D: rozšifrovat klíčem vaultu
    D->>V: zapsat čitelný soubor
    Note over D,V: MCP, index a iCal pracují s čitelným vaultem
```

- **Nastavení na serveru:** `note62d encryption init` (heslo ze stdin nebo `--password-file`, aspoň 12 znaků) vytvoří klíč vaultu a hlavičku (Argon2id 64 MiB, klíč pro obnovení 24 slov vypíše jen na konzoli) a zapíše značku `.note62/encryption-required`. Dále `password`, `status`, `disable`. Příkazy běží jen pod vlastníkem stavové složky.
- **Soubory:** `<state>/encryption/vault.key` (Base64 + LF, `0600`; přesunutelný přes `[encryption] key_file`, absolutní cesta mimo vaulty), `n62-vault.json`, `n62-vault.json.original` (nikdy se nepřepíše), `headers/` (posledních 20 nahrazených hlaviček), `headers.seen` (otisky všech, jen připisování), `header.lock`, `probe/`.
- **Povinnost:** `[encryption] required` nebo zadaný `key_file` nebo značka ve vaultu. Chybí-li pak hlavička, klíč nebo stavová složka, server je **zamčený** (`503`), nikdy tiše nešifrovaný.
- **Omezení protokolu:** `MOVE` vrací `405` a `Allow` ho nenabízí; náhrada hlavičky vyžaduje `If-Match` (jinak `428`) a má nejvýš 64 KiB (`DAVEndpoint+Encrypted.swift`); klientům se nevypisují `.git` a `.trash`. Šifrování a nahrávání nejvýš 4 souběžně (`TransportLimits.swift`), pak `503` s `Retry-After`.
- **Změna hesla z klienta:** `[encryption] header_writes` (výchozí `true`) povolí klientovi přepsat hlavičku; server ověří jen, že patří k témuž vaultu, odmítne starou hlavičku (replay, `409`) a odebrání zabalení pro obnovení.
- **Co nechrání:** jen cestu mezi klientem a serverem. Server a token chráněné nejsou; MCP a iCal jdou dál jen přes TLS. Spojení se vzdáleným agentem na stejném serveru se šifruje klíčem vaultu ([ADR 0014](../adr/0014-agent-channel-encryption.md)).
- **Aplikace:** k takovému serveru se připojí heslem. Účet, který se synchronizoval bez šifrování, server po `init` odmítne jako šifrovaný a nastavení hlásí „Server teď vyžaduje šifrování“; po zadání hesla zůstanou adresa i přihlašovací údaje a engine převezme uložený stav (`SyncEngine.carriesOver`, `SyncEngine+CarriedState.swift`), takže se přenese jen to, co se změnilo, bez konfliktních kopií. Po `note62d encryption disable` šifrovaný účet nic čitelně nenahraje (`serverNotEncrypted`); na čitelný přenos se přejde jen ručně. U vzdáleného agenta nastavení říká, jestli je spojení šifrované klíčem vaultu (agent na serveru šifrovaného účtu), nebo ho chrání jen TLS (`SharedUI/RemoteAgentTransportNotice.swift`).

## Přehled algoritmů a parametrů

| Položka | Hodnota | Zdroj |
| --- | --- | --- |
| Obsah zamčené poznámky | AES-256-GCM, klíč 32 B na soubor, nonce 12 B náhodně, tag 16 B | `LockKit/LockFormat.swift` |
| Zabalení datového klíče | HPKE base: DHKEM(X25519, HKDF-SHA256) nebo X-Wing (ML-KEM-768 + X25519), HKDF-SHA256, AES-256-GCM | `LockKit/LockFormat.swift`, `LockSuite.swift` |
| Asymetrický klíč vaultu (zámky) | X25519, nebo X-Wing (seed 32 B, veřejný klíč 1216 B) od macOS / iOS 26 | `LockKit/LockKeys.swift`, `LockSuite.swift` |
| KDF hesla, zamčené poznámky | Argon2id, 64 MiB, 3 průchody, 1 lane, sůl 16 B; přijímá 19–256 MiB, 2–6 průchodů, 1–4 lane; NFC | `LockKit/LockKeys.swift`, `LockSupport.swift`, `Argon2id.swift`, `CArgon2` |
| KDF hesla, šifrování vaultu | Argon2id, 64 MiB, 3 průchody, 1 lane, sůl 16 B; přijímá 19–256 MiB, 2–6 průchodů, 1–4 lane, sůl 16–64 B; NFC | `SyncKit/Encryption/VaultHeader.swift` |
| Zabalení soukromého klíče | AES-256-GCM, nonce 12 B, AAD `N62LOCK-KEY 1\n…` | `LockKit/LockKeys.swift` |
| Klíč pro obnovení | 256 bitů, 24 slov BIP-39, 8bitový kontrolní součet SHA-256 | `LockKit/RecoveryKey.swift` |
| KEK z klíče pro obnovení | HKDF-SHA256 (salt `kid`, resp. `vaultID`) | `LockKeys.swift`, `VaultHeader.swift` |
| Klíč vaultu | 32 B náhodně | `SyncKit/Encryption/VaultKey.swift` |
| Klíč souboru vaultu | HKDF-SHA256(kořen, sůl 32 B, `"N62 file key v1"`) | `VaultKey.swift` |
| Soubor vaultu | AES-256-GCM, nulové nonce, AAD `"N62E 1\n"+cesta`, režie 53 B | `VaultCrypto.swift` |
| Názvy | AES-256-GCM-SIV, nulové nonce, AAD `"N62N 1\n"+rodič`, max. 175 B | `NameSIV.swift` |
| Kontrola klíče | HMAC-SHA256(`vaultID`) klíčem z HKDF `"N62 key check v1"` | `VaultKey.swift` |
| ID zamčené složky | prvních 16 B SHA-256(cesta) hex | `LockKit/LockedFolders.swift` |
| Otisk veřejného klíče | prvních 16 B SHA-256(`kid` ‖ 0x00 ‖ klíč), hex po čtveřicích | `LockKit/LockFormat.swift` (`LockPublicKey.fingerprint`) |

## Model hrozeb

**Proti čemu mechanismy chrání** (podle `docs/16-zamcene-poznamky.md`, ADR 0007 a 0008, ověřeno proti kódu):

- Zamčené poznámky: někdo s přístupem k disku, záloze nebo serveru bez hesla; náhodný pohled na odemčený Mac po automatickém zamčení.
- Šifrování vaultu: server, který čte, i server, který mění obsah (změna se pozná díky AEAD a AAD s cestou).
- Šifrovaný přenos: prostředník mezi aplikací a `note62d`, který vidí a mění provoz.

**Co šifrování nechrání:**

- Útočníka na odemčeném zařízení během odemčené relace (malware, přístup k Macu); paměť procesu (bez `mlock`, mazání jen nejlepší snahou).
- Metadata: názvy zamčených souborů, velikosti, časy, strukturu; u šifrování vaultu délky názvů a vzorce změn.
- Vrácení starší verze nebo smazání souborů serverem (ochrana podepsaným čítačem je plánovaná pro verzi 2 formátu, ADR 0007).
- Slabé heslo: hlavička a soubory klíčů umožňují hádání offline (paměťově náročný Argon2id u zamčených poznámek i šifrování vaultu).
- Kopie mimo vault: smazaný otevřený text po zamčení (není přepsán), snímky APFS, Time Machine, odkládací soubor. Skutečnou ochranu disku dává FileVault.
- Schránku: text zkopírovaný z odemčené poznámky se ze schránky nemaže (maže se jen zkopírovaný klíč pro obnovení po 120 s).
- Místní historii verzí synchronizace (`Application Support/…/history/`): verze z doby před zamčením zašifruje až následující synchronizace (`SyncEngine+LockHistory.swift`), do té doby jsou čitelné. Historie na serveru `note62d` se nešifruje.
- Podvržení veřejného klíče: kdo může zapsat `lock-keys/<kid>.json`, může podstrčit svůj klíč pro nově zamykané poznámky. Ověření otisku doporučené v `Packages/LockKit/README.md` aplikace nedělá (`n62` otisk jen vypisuje).
- U `note62d` v režimu šifrovaného přenosu samotný server: drží klíč i čitelný vault.

## Známá omezení a otevřené body

- **Postkvantová odolnost (ADR 0009, #322, #307):** nové páry jsou hybridní (X-Wing) na Macu i iOS (minimum macOS 26, #601, a iOS 26, #1108) i na Linuxu (`n62`, `note62d`). Starší klasické páry X25519, zranitelné strategií „sesbírej teď, rozšifruj později“, se dál čtou a aplikace na to v nastavení upozorní. Vault s hybridním párem starší verze aplikace neotevřou. Převod stávajících klasických párů a souborů v aplikaci a v `n62` chybí. Staré kopie na serveru, v zálohách a v historii zůstávají se starým zabalením i po převodu. Šifrování vaultu je čistě symetrické (AES-256), tohoto se netýká.
- **iCloud Keychain (#306):** klíč vaultu je v Keychainu zařízení; sdílení mezi zařízeními přes iCloud Keychain je volitelné a ve výchozím stavu vypnuté (`SharedUI/Sync/VaultKeySharing.swift`). Klíče zamčených poznámek se takto nesdílejí.
- **KDF:** Argon2id pro zamčené poznámky i šifrování vaultu (ADR 0012, #621); PBKDF2 se nečte ani nezapisuje.
- Souběžné první nastavení na dvou zařízeních (dva páry) se neřeší migrací.
- **Nezávislý kryptografický audit** zatím neproběhl (`docs/16`).
- **QR kód klíče pro obnovení** z návrhu není.
