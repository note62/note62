# LockKit

Šifrovací jádro zamčených poznámek (`docs/16-zamcene-poznamky.md`): formát `.n62lock`, páry klíčů, heslo, klíč pro obnovení.
Bez UI a bez Apple-only API: na Apple používá CryptoKit, na Linuxu swift-crypto (stejné API, `#if canImport(CryptoKit)`).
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
{"alg":"AES-256-GCM","kid":"<kid>","wrap":"HPKE-X25519","encKey":"<base64>","nonce":"<base64>"}
<base64(šifrový text || 16B GCM tag)>
```

- Každý soubor: náhodný 256bitový datový klíč a náhodné 96bitové nonce (klíč se nepoužije dvakrát, nonce se tedy neopakuje).
- `encKey` = `enc (32 B) || HPKE seal datového klíče (32 B + 16 B tag)`. HPKE podle RFC 9180, režim base,
  DHKEM(X25519, HKDF-SHA256), HKDF-SHA256, AES-256-GCM. `info` = `"N62LOCK 1\nHPKE-X25519\n<kid>"`, `aad` = AAD obsahu.
- AAD obsahu = `"N62LOCK 1\nAES-256-GCM\n<nonce base64>"`. Díky tomu je autentizované všechno: `alg` a `nonce` značkou obsahu,
  `kid` a `encKey` otevřením HPKE. Přebalení datového klíče (změna `kid`/`encKey`) nemění šifrový text.
- Parser je přísný: kanonický JSON (pevné pořadí klíčů, bez mezer, žádná neznámá pole), kanonické Base64, přesně tři řádky
  (volitelně s koncovým `\n`), metadata nejvýše 2 KiB. Tím nevznikají dvě různé reprezentace téhož obsahu.
- Neznámá verze (`N62LOCK 2`), algoritmus nebo `wrap` = typovaná chyba (`unsupportedVersion`, `unsupportedAlgorithm`).

## Soubor páru klíčů `.note62/lock-keys/<kid>.json`

JSON s `version`, `kid` (`[A-Za-z0-9_-]{1,64}`, generuje se 32 hex znaků), `createdAt`, `publicKey` (X25519, Base64),
`passwordWrap` (`kdf` {`alg`, `iterations`, `salt`} + AES-256-GCM obal soukromého klíče), volitelně `recoveryWrap`
a u vyřazeného páru `retired` {`at`, `successor`, `sealedPrivateKey` (HPKE na veřejný klíč nástupce)}.
AAD obalů váže `kid`, veřejný klíč, účel a u hesla parametry KDF; podvržený veřejný klíč nebo změna parametrů = selhání otevření.
`.note62/locked.json` = `{"version":1,"primaryKid":"<kid>"}`.

## Volba KDF

PBKDF2-HMAC-SHA256, výchozí 600 000 iterací (OWASP), sůl 16 B, nejméně 210 000 (spodní mez swift-crypto) a nejvýše 10 M iterací
při otevírání (nepřátelský soubor nezablokuje aplikaci). Zdůvodnění: Argon2id není v CryptoKit ani swift-crypto a ověřená knihovna
(libsodium) by přidala nativní závislost, kterou nelze ověřit na všech cílech (macOS, iOS, Linux CI) bez dalšího sestavování.
PBKDF2 je v swift-crypto (`_CryptoExtras`: CommonCrypto na Apple, BoringSSL na Linuxu), tedy bez nové závislosti mimo swift-crypto.
Pole `kdf.alg` umožní později přidat Argon2id nebo scrypt bez změny formátu. Heslo se před použitím normalizuje do NFC.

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
z RFC 9180 jen s primitivy) a HPKE obal uloženého souboru byl otevřen touto nezávislou implementací.

| Vektor | Vstup | Očekávaný výstup |
| --- | --- | --- |
| Veřejný klíč | soukromý X25519 `01 02 … 20` | `B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=` |
| Obsah souboru | datový klíč `00 … 1f`, nonce `a0 … ab`, plaintext `"Note62 test vector\n"`, `kid` `n62-test-vector` | nonce `oKGio6Slpqeoqaqr`, třetí řádek `qHcISHP5IssHFvPzcR+jqh/eU5s/xC+X07McawI9oVtZlVM=` |
| Uložený soubor | celý soubor `.n62lock` ve `VectorTests.lockedFile` | dešifruje na `"Note62 test vector\n"` |
| PBKDF2 | `password`, sůl `saltsaltsaltsalt`, 1 iterace | `b13d6697e99cd6d1745da097ee03e4be501341e76fe9161a788de3d4cd0be219` |
| PBKDF2 | `correct horse battery staple`, sůl `NaClNaClNaClNaCl`, 210 000 iterací | `4c8b361c0bb36f0f297dea21a741ec574d0f655415ae8c870d422645da91dcea` |
| Obal hesla | soukromý klíč jako výše, heslo `pw`, 5 iterací, sůl `10 … 1f`, nonce `b0 … bb` | klíč `90b33197…c9df82`, šifrový text `3DkQm16nuG3H8F9qypvcEB6fpc7uZJDbRENYu3gqYPvFMZAC8yNBIDfBNL/NXNAu` |
| Obal obnovy | entropie 32× `00`, stejný soukromý klíč a nonce | `Z+0xnWBhGcB6r48JA+LinknDQFCc7EG+wxJyEHeXphqWwkASf1XH29eUXVwAuR7M` |
| BIP-39 | entropie 32× `00` / 32× `ff` / 32× `7f` | `abandon ×23 art` / `zoo ×23 vote` / `legal winner thank … title` (oficiální vektory) |

## Testy

`swift test --package-path Packages/LockKit` (Apple i Linux). Pokrývají round-trip (poznámka, binární příloha, prázdný a 8 MiB soubor),
špatné heslo, změnu hesla, obnovu, vyřazení a řetězení párů, poškození každého bajtu hlavičky a obsahu, každé zkrácení,
záměnu metadat mezi soubory, neplatné `kid`, vektory.
