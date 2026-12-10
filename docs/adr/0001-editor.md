# ADR 0001 – Editor na TextKit 2 (výsledek prototypu P1)

Stav: návrh k potvrzení. Issue #9, kód v `Prototypes/Editor/`.

## Kontext

`docs/03-editor.md` předpokládá `NSTextView` / `UITextView` s TextKit 2 (`NSTextLayoutManager`), společnou logiku v `EditorKit` a „chipy“ pro `@datum` a `#tag`, které se kreslí jako chip, dokud v nich není kurzor. Soubor má vždy obsahovat přesně to, co je vidět. Prototyp měl ověřit, že to jde postavit na Macu i iOS, jak se to chová v poznámce o 1 MB a co obejít.

## Co se zkoušelo

Samostatný projekt `Prototypes/Editor/` (XcodeGen, macOS 15 + iOS 17, bez podpisu, Swift 5 režim, mimo `Packages/` a hlavní `project.yml`).

- `Shared/Tokenizer.swift` – minimální řádkový tokenizér: frontmatter, kódové bloky, nadpisy, `**`/`*`/`~~`/`==`, inline kód, `[[odkazy]]`, `#tagy` (včetně pravidla o hex barvách), `@datum [čas]` (včetně pravidla o hranici tokenu), `!`/`!!`/`!!!`, seznamy, úkoly `[ ] [@] [x] [-]`, citace, callouty, `%% %%` na řádku. Není to náhrada MarkdownKitu.
- `Shared/HighlightEngine.swift` – inkrementální zvýraznění nad `NSTextStorage`: pole počátků řádků + blokový stav na začátku každého řádku. Po úpravě se přetokenizují dotčené řádky a pokračuje se, dokud se blokový stav nesejde s uloženým. Při otevření se synchronně zvýrazní prvních 120 řádků a zbytek po 6ms dávkách na hlavní frontě.
- `Shared/ChipLayoutFragment.swift` – vlastní `NSTextLayoutFragment` (vydává ho `NSTextLayoutManagerDelegate`), který kreslí chipy a kroužky úkolů. Text v dokumentu se nemění.
- `Shared/EditorLogic.swift` – Enter v seznamu/úkolu, přepnutí úkolu, převod `@datum` ↔ `Date`.
- macOS: `NSTextView(usingTextLayoutManager: true)` v `NSScrollView`, popover `NSPopover` + `NSDatePicker` (grafický + pole času). iOS: `UITextView(usingTextLayoutManager: true)`, popover s `UIDatePicker`.
- `--selftest` (obě platformy) a `--bench-out` (benchmark), měření v `results/`, screenshoty v `screenshots/`.

## Naměřená čísla

Poznámka 1 016 645 B, 35 836 řádků (spojené poznámky z `gen-vault`, `Scripts/make-big-note.sh`; návrh počítá s ~20 000 řádky, tohle je tedy přísnější). Release build, Apple M1 Max, macOS 27.2; iOS Simulator 18.5 (iPhone 16 Pro) na stejném stroji – **simulátor není reprezentativní pro zařízení**. Plná čísla: `results/`.

| Měření | macOS | iOS Simulator |
| --- | --- | --- |
| Otevření (nastavení textu + zvýraznění prvních řádků + první layout + vykreslení) | 14–41 ms (opakované běhy) | ~42 ms |
| Zvýraznění zbytku na pozadí (6ms dávky, UI zůstává živé) | 215–240 ms | ~320 ms |
| Zvýraznění celé poznámky synchronně (referenčně) | ~620–680 ms | ~725 ms |
| Psaní, celková latence znaku (úprava + layout + kreslení), medián / p95 | 2,8 / 3,6 ms | ~21 / 24 ms, z toho ~11 ms je režie měření (viz níže) |
| Z toho zvýraznění po úpravě | 0,01–0,09 ms | 0,03–0,13 ms |
| Nejhorší případ: napsání řádku ` ``` ` doprostřed (změní stav ~17 650 řádků) | ~150 ms (z toho zvýraznění 140 ms) | ~190 ms (165 ms) |
| Smazání téhož řádku | ~175 ms | ~255 ms |
| Posun přes celou poznámku, 300 kroků, medián / p95 / max na krok | 3,9 / 6,8 / 30 ms | 23 / 292 / 326 ms |
| Skok na náhodné místo (studený viewport), medián / p95 | 6,7 / 14 ms | 88 / 354 ms |
| Odhad výšky obsahu při otevření vs. po projetí celé poznámky | 706 656 → 762 360 pt (+7,9 %) | 893 062 → 1 061 734 pt (+18,9 %) |

- Debug build macOS je zhruba 2× pomalejší u zvýraznění a 10× u otevření (154 ms), takže měřit se musí v Release.
- Na iOS je v každém kroku měření `drawHierarchy` (vynucené vykreslení), jeho základní cena je ~11 ms (řádek „harness baseline“ v `results/bench-ios-sim-release.txt`). Skutečná latence psaní tam tedy bude blíž 10 ms. Skoky při posunu (p95 ~290 ms) jsou ale mnohem víc než tato režie – může jít o specifikum simulátoru (CPU rasterizace), **neověřeno na zařízení**.
- Měřeno v jednom stroji a jednom běhu na iOS, bez fyzického iPhonu.

## Co funguje

- **Zvýraznění inkrementálně**: psaní v poznámce 1 MB je plynulé (macOS ~3 ms na znak, zvýraznění zanedbatelné). Cena úpravy je O(počet řádků) jen kvůli posunu pole počátků řádků (přibližně 4 ms v Debug, v Release neměřitelné). Zvýraznění celé poznámky na pozadí neblokuje UI díky dávkám.
- **Chipy bez změny textu**: `NSTextLayoutFragment` vydaný přes `NSTextLayoutManagerDelegate` funguje na `NSTextView` i `UITextView` (obojí ověřeno, screenshoty). Chip se vykreslí jako zaoblené pozadí pod nezměněným textem, po termínu červený, dnes oranžový. Chip pokračující přes zalomení řádku se vykreslí po částech. Odhalení surového textu při kurzoru uvnitř chipu: stav v `EditorChrome` + `invalidateLayout` řádku při změně výběru; funguje na obou platformách.
- **Kroužky úkolů**: znaky `[ ]` mají průhlednou barvu a fragment přes ně kreslí kroužek (4 stavy). Klik přepne `[ ]` ↔ `[x]` (macOS přes `mouseDown` v podtřídě `NSTextView`, iOS přes `UITapGestureRecognizer`). Hotový/zrušený text šedě / přeškrtnutě.
- **Odsazené pokračování odrážek**: `headIndent` v `NSParagraphStyle` počítaný z délky prefixu.
- **Enter v seznamu/úkolu**: pokračuje typem odrážky (`-`, `1.` → `2.`, `- [ ]`, i v citaci), Enter na prázdné položce ji ukončí. macOS přes `textView(_:doCommandBy:)`, iOS přes `shouldChangeTextIn`.
- **Popover s datem**: `@` po mezeře/začátku řádku otevře popover u kurzoru (rect z `NSTextLayoutManager.enumerateTextSegments`, na iOS `firstRect(for:)`). Rychlé volby Dnes / Zítra / Za týden / Příští pondělí / Bez času / Zrušit, kalendář, volitelný čas. Změna se okamžitě přepisuje do textu (undo přes `shouldChangeText`/`replace(_:withText:)`). Klik na chip otevře popover předvyplněný hodnotou a přepíše text.
- Automatické testy (`--selftest`, výpis PASS/FAIL, obě platformy): Enter, ukončení seznamu, přepnutí úkolu, klik na chip (předvyplnění + přepis), psaní `@`, odhalení chipu u kurzoru.

## Co nefunguje / úskalí a obejití

1. **Výška obsahu je odhad.** TextKit 2 počítá výšku neprojetých částí odhadem; po projetí poznámky se výška změnila o +7,9 % (macOS) a +18,9 % (iOS), tedy posuvník a pozice při skoku „plavou“. Obejití nemáme; pro EditorKit je to riziko (viz doporučení).
2. **iOS: skoky při posunu a skok na vzdálené místo** (p95 ~290–350 ms v simulátoru). Neověřeno na zařízení; musí se změřit na reálném iPhonu před rozhodnutím.
3. **iOS: `UITextView.closestPosition(to:)` vracel vždy konec dokumentu** (v TextKit 2 režimu s mým rozložením). Obejito vlastním hit-testem přes `textLayoutFragment(for:)` a `NSTextLineFragment.characterIndex(for:)`. Příčina není ověřená.
4. **iOS: `UIDatePicker` ve stylu `.inline` se v popoveru sevřeném mezi kurzorem a klávesnicí zacyklil v layoutu (100 % CPU, popover se nezobrazí).** Obejito: na iPhonu kolečka (`.wheels`) a obsah ve `UIScrollView`, na iPadu `.inline`.
5. **Programatický `insertText`/`replace` na iOS nevolá delegáta** (`shouldChangeTextIn`), jen vstup z klávesnice. V testech se delegát volá ručně; klávesnicový vstup jsem v simulátoru reálně nezkoušel (nemá se jak, bez UI testů) – **neověřeno**.
6. **`NSTextView`: zpětné volání `popoverDidClose` staršího popoveru** přišlo po otevření nového a smazalo novou session. Obejito porovnáním `notification.object`.
7. **Nested `RunLoop.run` v bloku GCD** nevykonává další bloky hlavní fronty (kvůli benchmarku/testům); spouštět z `Timer`.
8. **Nejhorší případ blokové změny**: napsání/smazání ` ``` ` přetokenizuje ~17 650 řádků synchronně (150–250 ms), což je znatelný záškub. V prototypu se to nedělá po dávkách.
9. Písmo JetBrains Mono jsem nepřibalil; prototyp používá systémové monospace (`monospacedSystemFont`). Volba proporcionálního písma (Inter) a šířka řádku 72 znaků se neověřovaly.

## Doporučení pro EditorKit

**Architektura**
- Zůstat na TextKit 2 pro obě platformy (`NSTextView`/`UITextView` s `usingTextLayoutManager: true`). Prototyp na něm zvládl vše požadované bez přechodu na TextKit 1; nic z toho jsem nezkoušel na TextKit 1, takže srovnání je jen z dokumentace a zkušenosti (**neověřené tvrzení**: TK1 má předvídatelnější výšku a posun u velkých dokumentů, ale ztratí viewport layout).
- Společné jádro bez závislosti na AppKit/UIKit: tokenizér (MarkdownKit) → tokeny; `HighlightEngine` (stav bloku na řádek, konvergence) → atributy; příkazy jako čisté funkce `(text, výběr) → TextEdit` (Enter, přepnutí úkolu, obalení výběru, …). Platformní obal drží jen text view, delegáty, popovery a hit-testy. Tak je to v prototypu a testuje se to dobře (`ListContinuation`, `TaskToggle` jsou testovatelné bez UI).
- Změny textu z příkazů vždy přes cestu, která registruje undo (`shouldChangeText`+`didChangeText` na macOS, `replace(_:withText:)` na iOS).
- Zvýraznění provádět v `NSTextStorageDelegate.didProcessEditing` (jen atributy); načtení dokumentu a blokové změny dávkovat po časových řezech. Pro nejhorší případ (změna stavu bloku) zvýraznit nejdřív viditelnou část synchronně a zbytek po dávkách, nebo tokenizovat na pozadí nad snapshotem a atributy aplikovat po částech.

**Chipy**
- Nedělat je jako `NSTextAttachment`. Attachment nahradí znaky jedním znakem U+FFFC, rozbije shodu text ↔ soubor, kurzor, hledání a výběr a vyžaduje zrcadlení. Doporučení: ponechat text, označit rozsah vlastním atributem a kreslit ve vlastním `NSTextLayoutFragment` (pozadí pod textem, případně ikona přes průhlednou část textu), tak jak je to v prototypu. Ikonu kalendáře v chipu jsem nezkoušel (**neověřené**: nejjednodušší je nechat `@` průhlednou a přes ni kreslit symbol; `NSTextAttachmentViewProvider` jsem nezkoušel).
- Stav „kurzor uvnitř“ držet mimo atributy (`EditorChrome`) a při změně výběru invalidovat jen dotčené odstavce.
- Klikání řešit hit-testem přes layout fragmenty (na iOS nepoužívat `closestPosition(to:)`, viz výše), na macOS stačí `characterIndexForInsertion(at:)`.

**Popover**
- macOS: `NSPopover` s `NSDatePicker` ukotvený na rect z `enumerateTextSegments` funguje přesně u znaku. iOS: popover u kurzoru funguje i s viditelnou klávesnicí; v malém prostoru používat kolečka, ne `.inline` styl. Alternativa pro iPhone, kterou jsem nezkoušel: list nad klávesnicí (`inputAccessoryView`) – vyhne se popoveru stlačenému mezi kurzorem a klávesnicí.

**Rizika**
1. Odhad výšky obsahu v TextKit 2 (posuvník, skoky) u poznámek ≥ 1 MB, hlavně na iOS. Doporučuji před implementací změřit na zařízení; případně omezit na velké poznámky jiný režim (např. bez živého posuvníku).
2. Nejhorší případ blokové změny (150–250 ms) – řešit dávkováním.
3. Gesta na iOS: tap na chip/kroužek běží souběžně s vlastním gestem `UITextView` a posune kurzor; prototyp to řeší obnovením výběru po tapu. Reálné doteky jsem nezkoušel (jen volání handleru), takže chování gest je **neověřené**.
4. Nasazení vlastního `NSTextLayoutManagerDelegate` na `UITextView` fungovalo na iOS 18.5, ale je to nepodporovaný zásah do systémového objektu; sledovat při změnách iOS.
5. Měření na iOS jen v simulátoru.

## Co se nestihlo / neověřilo

- Fyzický iPhone, ProMotion, plynulost posunu v reálném čase (jen čas na krok).
- Reálné doteky a klávesnice na iOS (testováno voláním handlerů).
- `screencapture` v build prostředí nemá oprávnění, macOS screenshoty vznikly vykreslením obsahu okna do PNG (kalendář v popoveru je vykreslený obsah popoveru, bez rámečku okna); iOS screenshoty jsou skutečné (`simctl`).
- Tmavý režim (barvy jsou dynamické, chipy mají pevné průhledné barvy; nezkoušeno).
- Zvýraznění kódu podle jazyka (tree-sitter vs. regexy), tabulky, vícerádkové `%% %%`, šířka řádku, JetBrains Mono, hledání, našeptávání `[[`/`#`/`every`, texty `@zítra`.

## Jak spustit

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
cd Prototypes/Editor && xcodegen generate
Scripts/make-big-note.sh          # Sample/big-note.md (~1 MB, není v gitu)
xcodebuild -project EditorProto.xcodeproj -scheme EditorProto-macOS -configuration Release -destination 'platform=macOS' -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
build/Build/Products/Release/EditorProto-macOS.app/Contents/MacOS/EditorProto-macOS --file Sample/big-note.md --bench-out /tmp/bench.txt
build/Build/Products/Release/EditorProto-macOS.app/Contents/MacOS/EditorProto-macOS --selftest
```

iOS: stejně se schématem `EditorProto-iOS` a cílem `iPhone 16 Pro, OS=18.5`, přepínače `--bench-out`, `--selftest`, `--demo-popover`, `--demo-at` přes `xcrun simctl launch`.
