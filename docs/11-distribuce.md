# 11 – Distribuce a vývoj

## Sestavení

| Sestavení | Kanál | Sandbox | Agent |
| --- | --- | --- | --- |
| **iOS / iPadOS** | App Store, TestFlight | ano | přímá API, vzdálený ACP |
| **Mac App Store** | App Store, TestFlight | ano | přímá API, vzdálený ACP; lokální CLI jen pokud to sandbox dovolí (fáze 0) |
| **Mac přímá verze** | note62.com, notarizovaná (Developer ID) | ne (Hardened Runtime) | vše včetně lokálních CLI agentů přes stdio |

- Jeden Xcode projekt, dva macOS targety, které se liší jen entitlements a příznakem `NOTE62_DIRECT` v kódu.
- Přímá verze se aktualizuje přes Sparkle 2 (EdDSA podpis, appcast na note62.com).
- CloudKit funguje v obou Mac verzích (stejný kontejner `iCloud.com.note62.app`, Developer ID aplikace může CloudKit používat s provisioning profilem – ověřit).
- Licence přímé verze vs. App Store: viz otevřené otázky (cenový model).

## Identifikátory (návrh)

- Bundle ID: `com.note62.app` (iOS i Mac App Store), `com.note62.app.direct` (přímá verze) – nebo stejné ID pro obě Mac verze, aby sdílely nastavení. Ověřit dopad na CloudKit a App Group.
- App Group: `group.com.note62.app` (widgety, Share extension).
- CloudKit kontejner: `iCloud.com.note62.app`.

## Repo a vývoj

- GitHub `note62/note62`, workflow: větev → PR → review Codexu → squash-merge.
- Struktura: `Apps/`, `Packages/` (viz [01](01-architektura.md)), `Web/` (JS bundle náhledu, npm + esbuild), `Tools/` (CLI `n62`, `note62-bridge`), `docs/`.
- Swift 6, SwiftLint + swift-format v CI.
- Závislosti (návrh, malý počet): GRDB, Yams (YAML frontmatter v MarkdownKit, MIT), swift-crypto (LockKit na Linuxu a `_CryptoExtras`, Apache 2.0; na Apple platformách CryptoKit), Sparkle (jen přímá verze). Markdown parsuje vlastní MarkdownKit, swift-markdown ani tree-sitter se nepoužívají. Seznam slov BIP-39 pro klíč obnovení (MIT) je součástí LockKit. JS: markdown-it + pluginy, mermaid, KaTeX, DOMPurify, morphdom, Readability, Turndown, @plantuml/core.

## CI/CD

- GitHub Actions na macOS runneru: build všech targetů, `swift test` pro balíčky, testy JS bundlu, lint.
- TestFlight: Xcode Cloud nebo fastlane z GitHub Actions (návrh: Xcode Cloud – jednodušší podpisy).
- Přímá verze: GitHub Actions → podpis Developer ID → notarizace (`notarytool`) → DMG → appcast → nahrání na note62.com.

## Testování

| Úroveň | Co |
| --- | --- |
| Jednotkové | tokenizér, parser úkolů (gramatika, opakování, přestupné roky, konce měsíců), rozlišení odkazů, přejmenování, sync rozhodovací tabulka, diff3 |
| Snapshot | výstup náhledu (HTML) pro sadu testovacích poznámek |
| Integrační sync | WebDAV (Nextcloud v Dockeru) a S3 (MinIO v Dockeru) v CI; CloudKit ručně ve vývojovém prostředí |
| Fuzz | náhodné souběžné změny na dvou „zařízeních“ proti jednomu úložišti, kontrola, že se nic neztratí |
| Výkon | otevření 1 MB poznámky, indexace 10 000 poznámek, psaní v dlouhé poznámce |
| Ruční | TestFlight, velký generovaný testovací vault |

## Soukromí a App Store

- Privacy manifest (`PrivacyInfo.xcprivacy`): žádné sledování, žádná analytika. Data na API modelů jen na akci uživatele – uvést v App Privacy jako „data se neshromažďují“ (ověřit, zda posílání do API třetí strany na pokyn uživatele něco vyžaduje).
- Šifrování: CryptoKit pro šifrování vaultu = standardní šifrování, v App Store Connect odpovídající prohlášení o exportu.
- Recenze App Store: přímá API vyžadují klíč uživatele – připravit testovací režim nebo popis pro recenzenta.

## Web note62.com

- Jednoduchý web: co aplikace umí, odkaz do App Store, stažení přímé verze, dokumentace formátu, zásady ochrany soukromí (povinné pro App Store), podpora.
- Statický hosting webu a souborů ke stažení (DMG, appcast).
