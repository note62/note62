# ADR 0009: Zamčené poznámky – hybridní postkvantové zabalení datového klíče

- Stav: navrženo (issue #307; swift-crypto 4.x pro Linux potvrzeno vlastníkem a provedeno v #603; tento PR dodává jádro a výchozí volbu sady při zakládání páru, UI přechodu stávajících poznámek zůstává)
- Datum: 2026-12-13
- Aktualizace (#1108): minimum je macOS 26 i iOS / iPadOS 26, takže hybridní sadu umí každý podporovaný systém. Body níže o zařízeních bez X-Wing popisují chování, které dnes vyvolá jen testovací háček `LockTesting`; klasické páry a soubory se dál čtou.

## Kontext

Zamčená poznámka (`.md.n62lock`, [16](../16-zamcene-poznamky.md)) má obsah v AES-256-GCM a náhodný datový klíč každého souboru zabalený veřejným klíčem vaultu (HPKE, RFC 9180, DHKEM X25519). Obsah odolný je, zabalení klíče ne: kvantový počítač by z X25519 odvodí soukromý klíč a tím datové klíče. Kdo dnes získá zamčené soubory (server, záloha, historie verzí), je může v budoucnu otevřít („sesbírej teď, rozšifruj později“). Cíl: nové soubory zabalovat hybridně, aby klíč držel, i kdyby padl X25519 nebo (méně pravděpodobně) ML-KEM. Šifrování vaultu (ADR 0007) je čistě symetrické a tohoto se netýká.

## Ověřená fakta

Žádný údaj není z paměti; zdroje jsou uvedené.

- **Deployment targety (v době rozhodnutí, dnes macOS 26 a iOS 26):** macOS 15 a iOS 18 (`project.yml`, `deploymentTarget: "15.0"` u macOS aplikace; `Package.swift` LockKitu `.macOS(.v15), .iOS(.v18)`, `Tools/n62` `.macOS(.v15)`).
- **CryptoKit (Xcode 27.2, SDK MacOSX27.2 a iPhoneOS27.2):** v rozhraní `CryptoKit.swiftinterface` je `HPKE.KEM.XWingMLKEM768X25519` a `HPKE.Ciphersuite.XWingMLKEM768X25519_SHA256_AES_GCM_256` označené `@available(iOS 26.0, macOS 26.0, …)`, stejně tak typ `XWingMLKEM768X25519` (`PublicKey` 1216 B, `PrivateKey` ze 32B seedu, HPKE `Sender`/`Recipient` pro `HPKEKEMPublicKey`/`HPKEKEMPrivateKey` od 26.0). `MLKEM768`/`MLKEM1024` jsou taky od 26.0. **Minimum aplikace (15/18) hybridní sadu nepokrývá.**
- **swift-crypto:** repo mělo rozsah `"3.10.0"..<"4.0.0"` v `Packages/LockKit`, `Packages/SyncKit` a `Packages/IndexKit` (verze 3.15.1); od #603 je `"4.0.0"..<"5.0.0"` (vyřešeno 4.5.2, vyžaduje swift-tools-version 6.0, což CI image `swift:6.2-noble` splňují). Ve 3.15.1 je v Swift API jen `HPKE.KEM` s P-256/384/521 a Curve25519; BoringSSL v balíčku má C kód ML-KEM a X-Wing, ale Swift rozhraní ne. `XWingMLKEM768X25519` a `HPKE.KEM.XWingMLKEM768X25519` přidala až verze 4.0.0 (ověřeno v tagech 4.0.0, 4.1.0, 5.0.0 a 5.2.0; API odpovídá CryptoKitu 26). Na Apple platformách `Crypto` jen přeposílá CryptoKit, takže tam platí tabulka výše.
- **Linux:** CI (`ubuntu-24.04`, `ubuntu-24.04-arm`) a `note62d` / `n62` sestavují LockKit proti swift-crypto 4, které má stejné API jako CryptoKit 26 (`XWingMLKEM768X25519`, `HPKE.Ciphersuite.XWingMLKEM768X25519_SHA256_AES_GCM_256`, `PrivateKey(seedRepresentation:publicKey:)`); hybridní sada tam je bez omezení verze systému. Formát je bajtově shodný: testy čtou na obou implementacích uložený soubor vytvořený CryptoKitem i soubor vytvořený swift-crypto a odvozený veřejný klíč a soubor páru se shodují bajt po bajtu.
- **Kontrola implementace:** seed `7f9c2ba4…ef26` dává veřejný klíč začínající `e2236b35a8c24b39b10aa1323a96a919a2ced88400633a7b…`, což je hodnota z testovacích vektorů draftu X-Wing; velikosti `enc` 1120 B a veřejného klíče 1216 B odpovídají specifikaci.

## Rozhodnutí

### 1. Sada: X-Wing přes standardní HPKE, nic vlastního

Použije se hotová HPKE sada `XWingMLKEM768X25519` / HKDF-SHA256 / AES-256-GCM z CryptoKitu (draft-connolly-cfrg-xwing-kem, HPKE s hybridním KEM). Skládání ML-KEM-768 a X25519 dělá knihovna, Note62 nepřidává žádný vlastní kombinátor ani vlastní kryptografii. Důvod: X-Wing je zavedené schéma právě pro tento účel (jeden hybridní KEM, bezpečný, když drží aspoň jeden ze dvou základů), je v systémové knihovně a má stejnou HPKE podobu jako dnešní zabalení, takže `info`, `aad` a struktura souboru se nemění.

### 2. Formát, verze

- Obsahový kontejner zůstane `N62LOCK 1`. Sada se volí polem `wrap`, které je k tomu určené: `HPKE-X25519` (čte se dál) a nová hodnota `HPKE-XWING`. Starší sestavení taková hodnota zastaví čistou chybou `unsupportedAlgorithm`, žádný soubor se nepřepíše.
- Sada je svázána s každým souborem třikrát: parsuje se z `wrap`, délka `encKey` musí sedět (80 B / 1168 B) a `wrap` je v HPKE `info` (`"N62LOCK 1\n<wrap>\n<kid>"`), takže přepsání pole znamená selhání otevření. Metadata mohou být až 4096 B (hybridní `encKey` je 1560 znaků Base64); původních 2048 B by nestačilo.
- Soubor páru klíčů: klasický zůstává `version` 1 bez změny; hybridní je `version` 2 s polem `suite` (`XWING-MLKEM768-X25519`). Verze a sada se musí shodovat. AAD obalů soukromého klíče, odvození klíče obnovy a `info` vyřazení nesou verzi, takže obal hybridního páru nejde přenést do klasického souboru. Starší sestavení zastaví „unsupported version 2“.
- Soukromý klíč hybridního páru je 32B seed X-Wing (formát `seedRepresentation`), stejná velikost jako klasický klíč, takže obaly hesla, obnovy i cache v Keychainu (32 B) se nemění.

### 3. Bez tiché degradace, jasná chyba na zařízení bez sady

- Zapisuje se vždy sadou páru, ke kterému se šifruje. Hybridní pár nikdy nezapíše klasický soubor. Přebalení hybridního souboru na klasický pár (`LockedFile.rewrap`, `LockSession.migrate`) i vyřazení hybridního páru pod klasický vrací `downgradeRefused`.
- Zařízení bez X-Wing (macOS 15–25, iOS 18–25): hybridní pár neodemkne, nezašifruje do něj a nezaloží ho, vždy `hybridUnsupported`. Nic se nepřepíše. Strukturu souboru (`kid`, sada) a soubor páru jde i tam přečíst, takže soubor jde rozpoznat a vypsat a klasické páry vedle hybridního se načtou.
- Knihovna sama sadu nevolí: `LockKeyFile.create` má výchozí sadu hybridní a na zařízení bez ní selže, klasickou je třeba výslovně žádat. Volbu podle schopností zařízení dělají jen volající, kteří ji uživateli oznámí (`LockKeySuite.preferredForNewPairs`): **aplikace** při zakládání zámku (`VaultLockModel.setUp`: hybridní, kde to systém umí, jinde klasická) a **`n62 lock`** při prvním použití. Model vystavuje `suite` primárního páru a `hybridSupported`; Nastavení › Zabezpečení u klasického páru ukáže upozornění (cs i en), u hybridního stav. Důvod (v době rozhodnutí): minimum aplikace (macOS 15 / iOS 18) se nemění a zámek musí jít založit i na starších systémech; jinak by `n62` na Linuxu a aplikace na macOS 15–25 zámek nezaložily vůbec.
- Existující hybridní pár se nikdy nepřebalí na klasický a hybridní soubor se nikdy nezapíše klasicky (`downgradeRefused`, `hybridUnsupported`). Klasický pár na novém systému zůstane klasický, dokud ho uživatel nepřevede (UI převodu zatím není).
- Aplikace má pro `hybridUnsupported` a `downgradeRefused` lokalizovaný text („tento vault používá novější ochranu klíčů, kterou tento systém neumí; otevřete ho na macOS nebo iOS 26 či novějších“).

### 4. Přechod stávajících zamčených poznámek

`LockKeyFile.upgradingToHybrid(using:password:…)` po odemknutí vytvoří hybridní pár a starý klasický vyřadí stávajícím mechanismem (soukromý klíč zapečetěný veřejným klíčem nástupce, `retiring`; pár se nikdy nemaže). Jedno heslo otevře nový pár a přes něj i starý. Soubory přebalí `LockSession.migrate`: mění se jen `kid`, `wrap`, `encKey`, šifrový text zůstane. Pořadí zápisu vrací `Upgrade.steps`: soubor hybridního páru, přepnutí indexu, teprve potom vyřazení starého páru, nakonec přebalení souborů (podrobně v [16](../16-zamcene-poznamky.md)); po přerušení za kterýmkoli krokem žádný klíč nechybí a test to ověřuje po každém kroku. Kopie souborů mimo zařízení (server, záloha, historie verzí) zůstávají se starým zabalením a jejich datové klíče zůstávají vystavené budoucímu kvantovému útočníkovi; to se říká výslovně v dokumentaci.

Do tohoto PR nepatří a zůstává samostatná práce: UI (nabídka přechodu, text a lokalizace), průchod všemi zamčenými soubory vaultu včetně příloh a konfliktů se synchronizací, příkaz `n62`.

### 5. Argon2id místo PBKDF2

Původně nezměněno (nová nativní závislost, rozhodnutí F1-8). Nahrazeno [ADR 0012](0012-argon2id.md): Argon2id je od #600 výchozí KDF zamčených poznámek, PBKDF2 se od #621 nečte. Postkvantové zabalení klíče tím není ovlivněno: heslo chrání jen soukromý klíč, a to symetricky.

## Zvažované alternativy

- **Vlastní složení ML-KEM-768 a X25519 (dvojí HPKE nebo vlastní KDF):** odmítnuto. Vlastní kombinátor je přesně to, co se nemá dělat bez nezávislé kontroly; X-Wing je hotové, zveřejněné schéma s důkazem.
- **Samostatný ML-KEM-768 bez X25519:** odmítnuto, ztratilo by se krytí pro případ chyby v mladším ML-KEM.
- **Zvednout minimum aplikace na macOS / iOS 26:** vyřešilo by Apple platformy, ale ne Linux, a vyřadilo by uživatele; tehdy nerozhodnuto, později rozhodnuto (#601, #1108).
- **Zvednout swift-crypto na 4.x hned:** dává X-Wing i na Linuxu, ale měnilo by rozsah verzí v `SyncKit` a `IndexKit`. V původním PR (#322) se to odložilo; vlastník to později rozhodl a provedlo se to v #603.
- **Tichý návrat ke klasické sadě na zařízení bez X-Wing:** odmítnuto (požadavek issue: žádná tichá degradace; „nic neříkající“ klasické soubory by znehodnotily celé zabalení).

## K potvrzení vlastníkem

1. **swift-crypto 4.x: POTVRZENO vlastníkem (#603), provedeno.** Rozsah verzí je `"4.0.0"..<"5.0.0"` v `LockKit`, `SyncKit` a `IndexKit`, takže hybridní sada jde i na Linuxu (`note62d`, `n62`, CI) a nové páry tam vznikají hybridní (`preferredForNewPairs`).
2. **Klasické páry:** starší systémy už nejsou podporované (#601, #1108), takže aplikace i `n62` zakládají jen hybridní pár. Zbývá převod existujících klasických párů (UI zatím není).
3. **Oznámení nekompatibility starších verzí aplikace:** starší verze hybridní vault neotevřou (viz bod 2 Rozhodnutí). Je potřeba to oznámit uživatelům; zkušební provoz je jen Mac.

## Důsledky

- Zamčené soubory nové a přebalené jsou odolné vůči „sesbírej teď, rozšifruj později“ na úrovni zabalení klíče; staré kopie mimo zařízení ne.
- Přibývá `LockKeySuite`, `LockError.hybridUnsupported` a `downgradeRefused`, `LockKeyFile.upgradingToHybrid`. Veřejné API LockKitu zůstává zdrojově kompatibilní kromě nového parametru `suite` u `LockKeyFile.create` s výchozí hybridní sadou.
- `LockPublicKey` a `UnlockedKey` mají pole `suite`; odemčený klíč drží jen 32 tajných bajtů a objekt knihovny se z nich staví při použití (swift-crypto je nedeklaruje jako `Sendable`).
