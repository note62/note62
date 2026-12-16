# LockKit

Šifrovací jádro zamčených poznámek (`docs/16-zamcene-poznamky.md`): formát `.n62lock`, páry klíčů, heslo, klíč pro obnovení.
Bez UI a bez Apple-only API: na Apple používá CryptoKit, na Linuxu swift-crypto (stejné API, `#if canImport(CryptoKit)`).
Zabalení datového klíče je hybridní postkvantové (X-Wing: ML-KEM-768 + X25519) tam, kde ho knihovna má (macOS / iOS 26 a Linux se swift-crypto 4), a klasické X25519 pro starší páry a soubory; viz „Sady zabalení klíče“ níže a `docs/adr/0009-postkvantove-baleni-klice.md`.
Keychain a biometrie jsou jen protokoly (`LockDeviceKeyStore`, `LockBiometricAuthenticator`), implementace přijde s aplikací.

## Použití (shrnutí API)

```swift
// Nastavení zámku: nový pár klíčů chráněný heslem (+ volitelně klíč pro obnovení)
let created = try LockKeyFile.create(password: "heslo", withRecovery: true)
try LockKeyStorage(vaultRoot: root).save(created.file)            // .note62/lock-keys/<kid>.json
try LockKeyStorage(vaultRoot: root).save(LockedIndex(primaryKid: created.file.kid))  // .note62/locked.json
created.recoveryKey?.words                                        // 24 slov, ukázat uživateli jednou

// Zamknout (stačí veřejný klíč, heslo není potřeba)
let locked = try LockedFile.encrypt(markdownData, to: created.file.lockPublicKey)

// Odemknout
let key = try created.file.unlock(password: "heslo")              // nebo unlock(recoveryKey:)
let session = LockSession(primary: key, keyFiles: try storage.loadKeyFiles())
let plain = try session.decrypt(locked)

// Změna hesla: přebalí jen soukromý klíč, zamčené soubory se nemění
let changed = try created.file.changingPassword(from: "heslo", to: "nové")

// Vyřazení páru (souběžné první nastavení): soukromý klíč se zapečetí veřejným klíčem hlavního páru, soubor se nemaže
let retired = try oldFile.retiring(using: oldKey, successor: primaryPublicKey)
let migrated = try session.migrate(lockedWithOldKid)               // přebalí datový klíč, obsah se nešifruje znovu
```

Všechny chyby jsou `LockError`; poškozený, zkrácený nebo podvržený soubor nikdy nevrátí část plaintextu ani nespadne.

## Formát `.md.n62lock`

```
N62LOCK 1
{"alg":"AES-256-GCM","kid":"<kid>","wrap":"HPKE-XWING","encKey":"<base64>","nonce":"<base64>"}
<base64(šifrový text || 16B GCM tag)>
```

`wrap` je `HPKE-XWING` (nové soubory) nebo `HPKE-X25519` (původní, čtou se dál).

- Každý soubor: náhodný 256bitový datový klíč a náhodné 96bitové nonce (klíč se nepoužije dvakrát, nonce se tedy neopakuje).
- `encKey` = `enc || HPKE seal datového klíče (32 B + 16 B tag)`. HPKE podle RFC 9180, režim base, HKDF-SHA256, AES-256-GCM;
  KEM je X-Wing (`enc` 1120 B, `HPKE-XWING`) nebo DHKEM(X25519) (`enc` 32 B, `HPKE-X25519`).
  `info` = `"N62LOCK 1\n<wrap>\n<kid>"`, `aad` = AAD obsahu.
- AAD obsahu = `"N62LOCK 1\nAES-256-GCM\n<nonce base64>"`. Díky tomu je autentizované všechno: `alg` a `nonce` značkou obsahu,
  `kid` a `encKey` otevřením HPKE. Přebalení datového klíče (změna `kid`/`encKey`) nemění šifrový text.
- Parser je přísný: kanonický JSON (pevné pořadí klíčů, bez mezer, žádná neznámá pole), kanonické Base64, přesně tři řádky
  (volitelně s koncovým `\n`), metadata nejvýše 4 KiB, délka `encKey` odpovídá sadě z `wrap`. Tím nevznikají dvě různé reprezentace téhož obsahu.
- Neznámá verze (`N62LOCK 2`), algoritmus nebo `wrap` = typovaná chyba (`unsupportedVersion`, `unsupportedAlgorithm`).
  Starší sestavení tak hybridní soubor odmítne s `unsupportedAlgorithm("HPKE-XWING")` a nic nepřepíše.

## Sady zabalení klíče

| | `LockKeySuite.classical` | `LockKeySuite.hybrid` |
| --- | --- | --- |
| `wrap` | `HPKE-X25519` | `HPKE-XWING` |
| veřejný klíč / `enc` / `encKey` | 32 B / 32 B / 80 B | 1216 B / 1120 B / 1168 B |
| soukromý klíč | 32 B | 32B seed X-Wing |
| soubor páru | `version` 1, bez `suite` | `version` 2, `"suite":"XWING-MLKEM768-X25519"` |
| dostupnost | všude | macOS / iOS 26+ (`LockKeySuite.isSupportedHere`) |

- `LockKeyFile.create(password:suite:…)` má výchozí sadu `.hybrid`; na zařízení bez ní vrací `LockError.hybridUnsupported`,
  klasickou sadu je třeba výslovně žádat. Šifrování do hybridního klíče nikdy nepadá zpět na klasickou sadu.
- `LockedFile.rewrap`, `LockSession.migrate` a `LockKeyFile.retiring` odmítnou přesun z hybridní sady na klasickou (`downgradeRefused`).
- `LockedFile.suite(of:)` a načtení souborů párů fungují i na zařízení bez hybridní sady (jde rozpoznat, co je co).
- Přechod: `LockKeyFile.upgradingToHybrid(using:password:…)` vytvoří hybridní pár a vyřadí klasický (pořadí zápisu je v dokumentaci
  funkce), `LockSession.migrate` přebalí soubory beze změny šifrového textu. Kopie mimo zařízení zůstávají se starým zabalením.

## Soubor páru klíčů `.note62/lock-keys/<kid>.json`

JSON s `version`, `kid` (`[A-Za-z0-9_-]{1,64}`, generuje se 32 hex znaků), `createdAt`, `publicKey` (X25519, Base64),
`passwordWrap` (`kdf` {`alg`, `iterations`, `memoryKiB`, `parallelism`, `salt`} + AES-256-GCM obal soukromého klíče), volitelně `recoveryWrap`
a u vyřazeného páru `retired` {`at`, `successor`, `sealedPrivateKey` (HPKE na veřejný klíč nástupce)}.
AAD obalů váže `kid`, veřejný klíč, účel a u hesla parametry KDF; podvržený veřejný klíč nebo změna parametrů = selhání otevření.
`.note62/locked.json` = `{"version":1,"primaryKid":"<kid>"}`.

## Volba KDF

Argon2id (RFC 9106, verze 1.3) přes vendorovanou referenční implementaci v C (`Sources/CArgon2`, CC0 / Apache 2.0, bez vláken a bez SSE,
takže se sestaví stejně na macOS, iOS i Linuxu). Výchozí 64 MiB, 3 průchody, 1 lane, sůl 16 B, výstup 32 B (RFC 9106 oddíl 4, druhá
doporučená volba, s jednou lane, protože naše sestavení lane počítá postupně). `kdf` v souboru páru nese `alg` (`Argon2id`), `iterations`
(počet průchodů), `memoryKiB`, `parallelism` a `salt`; všechno je v AAD obalu. Při otevření se odmítne paměť mimo 19 až 256 MiB, počet průchodů
mimo 2 až 6, lane mimo 1 až 4 a sůl mimo 16 až 64 B (nepřátelský soubor nezablokuje ani nevyčerpá aplikaci). Starší soubory
s `alg` = `PBKDF2-HMAC-SHA256` (210 000 až 10 M iterací) se čtou dál, nové se tak nezapisují. Heslo se před použitím normalizuje do NFC.
Zdůvodnění a ověření: `docs/adr/0012-argon2id.md`.

## Klíč pro obnovení

256 bitů entropie jako 24 slov BIP-39 (anglický seznam, licence MIT, SHA-256 souboru
`2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda`), 24. slovo nese kontrolní součet (první bajt SHA-256 entropie).
Obalový klíč = HKDF-SHA256(entropie, sůl = `kid`, info = `"N62LOCK-KEY 1 recovery"`); entropie je plná, pomalé KDF netřeba.

## Bezpečnostní poznámky a omezení

- Nulování tajných dat je „best effort“ (`Data` a pole, která vlastníme); `SymmetricKey`/`PrivateKey` z CryptoKit ani `String` s heslem
  Swift nulovat neumí. Odemčený klíč patří jen do paměti a po zamknutí se zahazuje.
- Veřejný klíč leží v synchronizovaném souboru. Server by jej mohl podvrhnout, aby se nové poznámky šifrovaly pro útočníka. Aplikace má po
  odemknutí uložit `LockPublicKey.fingerprint` na zařízení a před zamykáním bez hesla ho porovnat.
- HPKE efemérní klíč bere knihovna z interního RNG, proto jsou testovací vektory pro HPKE obal „uložený soubor + dešifrace“,
  ne reprodukce bajt po bajtu. Ostatní vrstvy (obsah, obaly klíčů) jsou deterministické při vstřikovaném zdroji náhody.
- Podmíněný zápis (`If-Match`) souboru páru řeší synchronizace; `LockKeyStorage` zapisuje atomicky (tmp + fsync + rename).
- Soubory pár klíčů se nemažou. Nezávislá kontrola kryptografického návrhu před vydáním zůstává otevřená (`docs/16`).

## Testovací vektory

Testy `Tests/LockKitTests/VectorTests.swift`. Hodnoty byly nezávisle spočítány v Pythonu (`hashlib`, `cryptography`; HPKE přepsané
z RFC 9180 jen s primitivy) a HPKE obal uloženého souboru byl otevřen touto nezávislou implementací. U hybridní sady je nezávislý jen veřejný klíč ze seedu
(vektor z draftu X-Wing a otisk spočítaný `hashlib`); uložený hybridní soubor a soubor páru vznikly touto implementací
(CryptoKit na macOS 27) a čte je i swift-crypto 4 (BoringSSL, Linux); vedle toho je uložený soubor vytvořený swift-crypto, který čte CryptoKit (`HybridFixtures.swiftCryptoLockedFile`). Implementace se tedy navzájem čtou, ale nezávislá kontrola návrhu zůstává otevřená.

| Vektor | Vstup | Očekávaný výstup |
| --- | --- | --- |
| Veřejný klíč | soukromý X25519 `01 02 … 20` | `B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=` |
| Obsah souboru | datový klíč `00 … 1f`, nonce `a0 … ab`, plaintext `"Note62 test vector\n"`, `kid` `n62-test-vector` | nonce `oKGio6Slpqeoqaqr`, třetí řádek `qHcISHP5IssHFvPzcR+jqh/eU5s/xC+X07McawI9oVtZlVM=` |
| Uložený soubor | celý soubor `.n62lock` ve `VectorTests.lockedFile` | dešifruje na `"Note62 test vector\n"` |
| X-Wing veřejný klíč | seed `7f9c2ba4e88f827d616045507605853ed73b8093f6efbc88eb1a6eacfa66ef26` (testovací vektor draftu X-Wing) | začíná `e2236b35a8c24b39b10aa1323a96a919a2ced88400633a7b…`, 1216 B |
| Uložený hybridní soubor | celý soubor `.n62lock` v `HybridFixtures.lockedFile` (kid `404142…4f`, seed výše) | dešifruje na `"Note62 hybrid vector\n"` |
| Soubor páru (hybridní) | `HybridFixtures.keyFileJSON`, heslo `pw`, 5 iterací, pevný seed, `kid`, sůl, nonce a čas | je reprodukovatelný bajt po bajtu; otisk veřejného klíče spočítaný nezávisle v Pythonu (`hashlib`) |
| PBKDF2 | `password`, sůl `saltsaltsaltsalt`, 1 iterace | `b13d6697e99cd6d1745da097ee03e4be501341e76fe9161a788de3d4cd0be219` |
| PBKDF2 | `correct horse battery staple`, sůl `NaClNaClNaClNaCl`, 210 000 iterací | `4c8b361c0bb36f0f297dea21a741ec574d0f655415ae8c870d422645da91dcea` |
| Obal hesla | soukromý klíč jako výše, heslo `pw`, 5 iterací, sůl `10 … 1f`, nonce `b0 … bb` | klíč `90b33197…c9df82`, šifrový text `3DkQm16nuG3H8F9qypvcEB6fpc7uZJDbRENYu3gqYPvFMZAC8yNBIDfBNL/NXNAu` |
| Obal obnovy | entropie 32× `00`, stejný soukromý klíč a nonce | `Z+0xnWBhGcB6r48JA+LinknDQFCc7EG+wxJyEHeXphqWwkASf1XH29eUXVwAuR7M` |
| BIP-39 | entropie 32× `00` / 32× `ff` / 32× `7f` | `abandon ×23 art` / `zoo ×23 vote` / `legal winner thank … title` (oficiální vektory) |

## Testy

`swift test --package-path Packages/LockKit` (Apple i Linux). Pokrývají round-trip (poznámka, binární příloha, prázdný a 8 MiB soubor),
špatné heslo, změnu hesla, obnovu, vyřazení a řetězení párů, poškození každého bajtu hlavičky a obsahu, každé zkrácení,
záměnu metadat mezi soubory, neplatné `kid`, vektory.
