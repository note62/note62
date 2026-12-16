# ADR 0012: Argon2id jako KDF hesla zamčených poznámek

- Stav: rozhodnuto vlastníkem a provedeno (issue #600 pro zamčené poznámky, #621 pro šifrování vaultu synchronizace a odstranění PBKDF2; nahrazuje bod 5 ADR 0009)
- Datum: 2026-12-16

## Kontext

Soukromý klíč zamčených poznámek ([16](../16-zamcene-poznamky.md)) je v souboru páru zabalený klíčem odvozeným z hesla. Dosud to dělal PBKDF2-HMAC-SHA256 (600 000 iterací), protože Argon2id nebyl v systémové kryptografii a nová závislost se nechtěla přidávat (ADR 0009, bod 5). Soubor páru leží na serveru, v záloze i v historii verzí, takže kdo ho získá, může heslo hádat offline. PBKDF2 se na GPU a ASIC zrychluje skoro lineárně, Argon2id je paměťově náročný a hádání zdražuje. Vlastník rozhodl přejít na Argon2id hned. Zamčené poznámky zatím nikdo nemá, proto se nic nepřevádí. Totéž platí o heslu šifrovaného vaultu synchronizace (#621): tam PBKDF2 zůstal jen do té doby, než se Argon2id dostal do společné knihovny; šifrovaný vault zatím také nikdo nemá.

## Ověřená fakta

- **CryptoKit** (SDK MacOSX27.3 z Xcode, `CryptoKit.swiftinterface`): žádný symbol `Argon`, žádná KDF kromě HKDF.
- **swift-crypto 4.5.2** (vyřešeno `swift package resolve` v `Packages/LockKit`, `"4.0.0"..<"5.0.0"`): v `Sources/` není `Argon` ani `scrypt`; `_CryptoExtras` má jen PBKDF2 (`KDF.Insecure.PBKDF2`, v projektu už nepoužité) a HKDF. BoringSSL uvnitř balíčku Argon2 nemá.
- Argon2id tedy bez nové závislosti dostupný není.

## Rozhodnutí

### 1. Vendorovaná referenční implementace v C

Do `Packages/LockKit/Sources/CArgon2/` se zkopírovala referenční implementace Argon2 (P-H-C/phc-winner-argon2, commit `f57e61e`) beze změn: `argon2.c`, `core.c`, `encoding.c`, `ref.c`, `thread.c`, `blake2/blake2b.c` a hlavičky. Sestavuje se jako C target SwiftPM:

- **Licence:** CC0 1.0 nebo Apache 2.0 podle volby. Používáme CC0, takže nevznikají žádné podmínky; autoři a text licence jsou v `THIRD_PARTY_NOTICES.md` a v `CArgon2/LICENSE`.
- **Přenositelnost:** jen přenositelná varianta `ref.c` (ne `opt.c` se SSE), takže stejný kód jde na arm64, x86_64 i Linux bez podmínek na CPU. Bez vláken (`ARGON2_NO_THREADS`), takže žádné `pthread` ani rozdíly mezi platformami; lane se počítají postupně.
- **Proč ne jinak:** libsodium by přinesla velkou nativní závislost s vlastním sestavením pro macOS, iOS i Linux (to byl důvod odkladu v ADR 0009); malý Swift balíček třetí strany by kryptografii nesl bez nezávislé kontroly a bez záruky údržby. Referenční implementace je autory algoritmu, má testovací vektory a je to asi 2 000 řádků C, které se nemění.
- Závislosti se tím mění jen o vendorovaný zdroj uvnitř LockKitu (viz [11](../11-distribuce.md)); `Package.swift` nepřibyl žádný `.package`.

Swift obal je `Argon2id.swift` (od #621 veřejný, aby ho používal i `SyncKit`; C kód se nekopíruje): volá `argon2_ctx`, heslo a tajné kopie nechává knihovnu přepsat (`ARGON2_FLAG_CLEAR_PASSWORD`) a vlastní kopie nuluje; paměť knihovna při uvolnění maže.

### 2. Parametry

Výchozí: **Argon2id verze 1.3, paměť 64 MiB (`m` = 65 536 KiB), 3 průchody (`t`), 1 lane (`p`), sůl 16 B, výstup 32 B.**

- RFC 9106 oddíl 4 doporučuje jako druhou volbu (méně paměti) t = 3, m = 64 MiB, p = 4; první volba (t = 1, m = 2 GiB) se na iPhonu neunese. OWASP (Password Storage Cheat Sheet) uvádí rovnocenné konfigurace od 19 MiB / t = 2 po 46 MiB / t = 1, vždy s p = 1. 64 MiB / t = 3 je bezpečně nad nimi.
- **p = 1:** naše sestavení lane počítá postupně, víc lane by uživateli nedalo žádné zrychlení, jen útočníkovi s mnoha jádry. OWASP také p = 1.
- Cena: zhruba půl sekundy v ladicím sestavení testů, v release rychleji; 64 MiB se vejde do paměti každého podporovaného iPhonu i do omezení rozšíření. Odemykání je interaktivní a jednorázové za relaci.
- Parametry jsou v souboru páru (`kdf.alg` = `Argon2id`, `iterations` = `t`, `memoryKiB`, `parallelism`, `salt`) a v AAD obalu soukromého klíče. Jdou tedy později zvýšit (nový obal při změně hesla) bez změny formátu a jejich podvržení obal neotevře. Verze Argon2 je pevně 1.3; jiná by dostala jiný název `alg`.
- **Meze při otevření (`LockPolicy.standard`):** paměť 19 456 až 262 144 KiB, 2 až 6 průchodů, 1 až 4 lane, `m` >= 8 x `p`, sůl 16 až 64 B. Soubor mimo meze (obří paměť, miliardy průchodů, chybějící pole) se odmítne s `kdfParametersOutOfRange` dřív, než se něco spočítá nebo alokuje. Nejhorší přijatý soubor stojí 256 MiB x 6 průchodů, tedy pár sekund, ne minuty ani gigabajty. Dolní mez (19 MiB, 2 průchody) je nejslabší konfigurace OWASP; slabší soubor nepřijmeme, aby ho server nemohl podstrčit.

### 3. Formát a starší soubory

- `kdf` má pole `memoryKiB` a `parallelism`, pro Argon2id povinná; popis KDF v AAD je `alg`, `t`, sůl, `m`, `p`.
- **PBKDF2 se od #621 nečte ani nezapisuje** (rozhodnutí vlastníka, zpětná kompatibilita se nedrží). Soubor páru s `alg` = `PBKDF2-HMAC-SHA256` nebo jakýmkoli jiným než `Argon2id` skončí chybou `unsupportedKDF` (soubor ani nic jiného se nepřepíše); pár je třeba založit znovu. Žádný převod dat.
- Starší sestavení bez Argon2id nový soubor čistě odmítne (`unsupportedKDF`), nic nepřepíše.

### 4. Co se nemění

- **Šifrování vaultu (ADR 0007, `n62-vault.json`):** od #621 používá stejný Argon2id (`LockKit.Argon2id`, výchozí 64 MiB, 3 průchody, 1 lane, sůl 16 B) a meze `LockPolicy.standard` (`VaultEncryptionPolicy`); `alg`, `t`, `m`, `p` a sůl jsou v AAD zabalení klíče vaultu. Hlavičku čte a kontroluje i `note62d` (také na Linuxu, `CArgon2` je přenositelný). Formát obsahu souborů a HKDF klíčů z klíče vaultu se nemění.
- **Klíč pro obnovení** (HKDF z 256 bitů entropie) pomalé KDF nepotřebuje.
- `note62d` a `n62` se sestavují s novým targetem (ověřeno na macOS; Linux ověří CI), kód jim měnit netřeba: vytvářejí páry přes `LockKeyFile.create` s výchozími parametry, tedy Argon2id.

## Ověření

- Test vektor RFC 9106 oddíl 5.3 (Argon2id se `secret` a `ad`, t = 3, m = 32 KiB, p = 4).
- Tři hodnoty z nezávislé implementace (OpenSSL 3.4 `kdf ARGON2ID`), včetně výchozích parametrů, dolní meze a 4 lane.
- Odmítnutí nesmyslných parametrů, kompatibilita formátu, odmítnutí PBKDF2 a neznámého `alg` typovanou chybou, vazba parametrů do AAD (`Argon2idTests`). Hlavička vaultu: vektor spočtený nezávisle (`Vectors/vectors.py`, tag z OpenSSL), meze, PBKDF2, založení, změna hesla a obnova klíčem pro obnovení (`SyncKit`).

## Zvažované alternativy

- **libsodium:** viz výše, velká nativní závislost s vlastním sestavením.
- **scrypt:** je v BoringSSL, ale ne ve swift-crypto a je slabší proti kompromisům času a paměti než Argon2id; RFC 9106 a OWASP doporučují Argon2id.
- **Ponechat PBKDF2 a zvednout iterace:** neřeší GPU / ASIC.
- **Ponechat čtení PBKDF2 pro staré soubory:** zamítnuto vlastníkem (#621), nikdo staré soubory nemá a větev navíc znamená `_CryptoExtras` v LockKitu.
- **Optimalizovaná varianta `opt.c` (SSE):** rychlejší, ale vázaná na x86 a na detekci CPU; interaktivní odemykání jedno heslo za relaci ji nepotřebuje.

## Důsledky

- Hádání hesla z uniklého souboru páru je řádově dražší než u PBKDF2.
- Odemknutí stojí asi půl sekundy a 64 MiB paměti po dobu odvození.
- LockKit nese vendorovaný C kód; při změně verze se kopíruje z upstreamu a ověří vektory.
- Veřejné API: `KDFParameters` má `memoryKiB`, `parallelism`, `argon2id(...)`; `LockPolicy` má meze Argon2id (inicializátor je veřejný, bez mezí PBKDF2) a `accepts(timeCost:memoryKiB:parallelism:)`; `Argon2id.derive` je veřejné. `KDFParameters` už nemá `pbkdf2` a jeho výchozí `alg` je Argon2id. Závislost LockKitu na `_CryptoExtras` odpadla (`SyncKit` ji dál potřebuje pro AES-GCM-SIV).
