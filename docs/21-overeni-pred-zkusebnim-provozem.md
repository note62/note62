# 21 – Ověření před zkušebním provozem

Výsledek ověření z issue #182: bezpečnost dat (změny souborů zvenku, věrnost bajtů, zamčené poznámky) jako automatické testy a výkon na velkém vaultu jako opakovatelné měření. Dokument je přehled, ne duplikát testů. Kde už test existoval, je jen odkaz.

Všechny testy jsou deterministické: čekají přes `eventually` / `waitUntil`, nikde není pevné `sleep`. Tvrzení „nic se nestalo“ se ověřuje tak, že se po cizí změně založí a smaže značkovací soubor, počká se, až se objeví ve stromu, a pak se dočká zpracování poznámky (`settle` v `ScenarioSupport.swift`).

## Známé problémy (placeholdery)

Dva testy jsou označené jako známý problém (`withKnownIssue`) a v kódu mají komentář `KNOWN-ISSUE(number pending, filed by the orchestrator)`. Číslo issue doplní orchestrátor. Jde o body 1 a 2 níže.

| # | Problém | Závažnost | Test |
| --- | --- | --- | --- |
| 1 | Uložení z editoru je nepodmíněné (`Vault.writeNote`). Cizí změna, kterou sledování souborů ještě nehlásilo (okno FSEvents ~0,1 s), se tiše přepíše. | nižší až střední | `ExternalChangeScenarioTests.aSaveBeforeTheWatcherReportsDoesNotOverwriteTheOtherProgramsChange` |
| 2 | Akce z notifikace (splnění úkolu) čte poznámku přes `readNote` (zahodí BOM) a zapisuje nepodmíněně `replaceNote`. Poznámka s BOM přijde o BOM. | nízká | `ByteFidelityTests.aTaskCompletedFromANotificationChangesOnlyItsLine` |
| 3 | Hledání jednoho písmene (`s`) na vaultu s 5 000 poznámkami trvá ~2,2 s, na 20 000 jen 43 ms. Nemonotónní chování ukazuje na jiný plán dotazu v SQLite pro menší databázi. Nezkoumáno do hloubky. | střední (pomalé psaní do hledání) | `scripts/bench-vault.sh` |
| 4 | Úvodní sken složky před zobrazením stromu trvá 0,87 s (5 000) a 3,5 s (20 000). Tvar stromu se zobrazí až po něm. | střední | `scripts/bench-vault.sh` |

Pozorování bez čísla issue:

- Různá normalizace. Uložení z editoru a úpravy z pohledů (úkoly, vlastnosti) normalizují celý soubor: UTF-8 bez BOM, LF, jeden koncový `\n` (popsáno v [01](01-architektura.md) a [03](03-editor.md)). Přepis odkazů, převod zmínky na odkaz a zápisové nástroje MCP zachovávají bajty včetně BOM a CRLF. Testy pinují současné chování. Uživatel s CRLF z gitu uvidí při první úpravě změnu každého řádku. Je to rozhodnutí návrhu, ne chyba, ale stojí za rozmyšlení.
- Po přejmenování souboru zvenku vytvoří poznámka s rozepsaným textem při uložení znovu původní název (duplicitní soubor). Nic se neztratí.
- Paměť okna po sestavení indexu naroste z ~16 MiB na 50–70 MiB (5 000 poznámek) a ~100 MiB (20 000). Nezkoumáno, kam jde.

## Změny souborů zvenku

Čtyři způsoby, jak jiný program soubor mění: přejmenování přes dočasný soubor (`rename(2)`, jak ukládá většina editorů), smazání a znovuvytvoření (git), `replaceItemAt` (Finder) a zápis na místě. Každý scénář běží přes polling i přes FSEvents.

| Scénář | Test | Zdroj | Výsledek |
| --- | --- | --- | --- |
| Otevřená čistá poznámka, změna zvenku, načte se nová verze | `ExternalChangeScenarioTests.aChangeByAnotherProgramIsLoadedWhenNothingIsTyped` (4 programy × polling/FSEvents) | nový | prochází |
| Několik změn za sebou, zůstane poslední | `severalChangesInARowEndWithTheLastOne` | nový | prochází |
| Rozepsaná poznámka, změna zvenku: konflikt, soubor se nepřepíše | `aChangeByAnotherProgramWhileTypingIsAConflictAndTheFileIsLeftAlone` (4 × 2) | nový | prochází |
| Zavření okna s nevyřešeným konfliktem uloží obě verze (`… (local copy).md`) | `closingTheSessionWithAnUnsettledConflictKeepsBothVersions` | nový | prochází |
| „Ponechat moje“ zapíše jen text z editoru | `keepingMineAfterAConflictWritesTheEditorTextAndNothingElse` | nový | prochází |
| „Načíst jejich“ nechá soubor, jak ho napsali | `loadingTheirsAfterAConflictLeavesTheFileAsTheyWroteIt` | nový | prochází |
| Uložení dřív, než sledování cizí změnu ohlásí | `aSaveBeforeTheWatcherReportsDoesNotOverwriteTheOtherProgramsChange` | nový | **známý problém 1** |
| `git checkout` mění víc souborů, poznámka čistá | `ExternalMultiFileScenarioTests.aCheckoutWhileANoteIsOpenAndCleanLoadsEverythingAndWritesNothing` (skutečný `git`) | nový | prochází |
| `git checkout`, rozepsaná poznámka | `aCheckoutWhileTheOpenNoteHasTypedTextIsAConflictAndOverwritesNothing` | nový | prochází |
| `git checkout` odstraní otevřenou poznámku | `aCheckoutThatRemovesTheOpenNoteKeepsTheTypedTextAndLeavesTheRestAlone` | nový | prochází |
| Finder: duplikace, přesun do složky a zpět, koš, nahrazení | `FinderScenarioTests` (4 testy) | nový | prochází |
| Přejmenování čisté poznámky zvenku | `ExternalRenameScenarioTests.aCleanNoteThatIsRenamedLeavesTheEditorAndTheNewNameOpensNormally` | nový | prochází |
| Přejmenování rozepsané poznámky, text se neztratí | `typedTextOfARenamedNoteIsNotLostAndTheRenamedFileIsNotTouched` | nový | prochází (pozorování o duplicitním souboru výše) |
| Přesun složky s rozepsanou poznámkou | `aFolderThatIsMovedWhileANoteInsideIsTypedInKeepsEverything` | nový | prochází |
| Dvě poznámky si vymění jména | `twoNotesThatSwapNamesAreLoadedAsTheyAreNow` | nový | prochází |
| Záložka přejmenované poznámky | `aTabWhoseNoteWasRenamedShowsThatItIsGoneAndWritesNothing` | nový | prochází |
| Přejmenování zvenku nepřepíše žádný odkaz a zachová identitu poznámky | `aRenameOutsideTheAppRewritesNoLinkAndKeepsTheIdentityOfTheNote` | nový | prochází |

Dříve existující testy sledování a konfliktů zůstávají (`VaultKit` – sledování, `SharedUI` – `OpenNote`/`EditorSession`). Tento dokument je nekopíruje.

## Věrnost bajtů

Sedm variant poznámky: LF, CRLF, BOM + LF, BOM + CRLF, bez koncového newline, prázdné řádky na konci, smíšené konce řádků. Test porovnává bajty před a po.

| Operace | Co se změní | Test (SharedUI) | Výsledek |
| --- | --- | --- | --- |
| Otevření a zavření bez úprav | nic | `openingAndClosingANoteChangesNoByte` | prochází |
| Přejmenování poznámky | jen odkazy na ni | `renamingANoteRewritesOnlyTheLinksToIt` | prochází |
| Přesun poznámky | jen odkazy na ni | `movingANoteRewritesOnlyTheLinksToIt` | prochází |
| Převod zmínky na odkaz | jen zmínka | `linkingAMentionChangesOnlyTheMention` | prochází |
| Splnění úkolu z notifikace | jen jeho řádek | `aTaskCompletedFromANotificationChangesOnlyItsLine` | **známý problém 2** (BOM) |
| Splnění úkolu v zavřené poznámce | celá poznámka se normalizuje | `aTaskCompletedInAClosedNote…StoresTheNoteNormalized` | pinuje chování |
| Splnění úkolu v otevřené poznámce | normalizuje se | `aTaskCompletedInTheOpenNoteIsSavedNormalized` | pinuje chování |
| Vlastnost nastavená z pohledu | normalizuje se | `aPropertySetInAView…StoresTheNoteNormalized` | pinuje chování |
| Psaní v editoru | normalizuje se | `typingInTheEditorSavesTheNoteNormalized` | pinuje chování |

Zápisové nástroje MCP (`Packages/MCPKit/Tests/MCPKitTests/ByteFidelityTests.swift`) zachovávají CRLF i BOM: `update_task`, `add_task` i `move_note` (přepisuje jen `[[wikilink]]`, odkaz v Markdownu s mezerou v cestě se nepřepisuje).

## Zamčené poznámky

Kanárkový text (`kanarek-…`) je v těle, nadpisu, tagu, úkolu i vlastnosti zamčené poznámky a testy ověřují, že se nikde neobjeví.

| Kde | Test | Výsledek |
| --- | --- | --- |
| Tabulky indexu, soubory indexu a vaultu, rychlé otevření | `LockedNoteIndexExposureTests` | prochází |
| MCP: 19 čtecích a 12 zápisových volání (zamčená i odemčená dvojice) | `LockedNoteMCPExposureTests` | prochází |
| Nástroje agenta: `create_note` nad zamčeným názvem lze navrhnout, ale schválení selže; `propose_edit` je odmítnut | `LockedNoteAgentExposureTests` | prochází |
| Zamykání, odemykání, scrub indexu | `LockedNotesTests`, `LockedNotesAutoLockAndIndexTests` (existující) | prochází |

Spotlight: aplikace žádnou položku do Spotlightu nevkládá. V kódu není žádné použití CoreSpotlight (jen plán v [10](10-integrace.md)), takže zamčená poznámka není ve Spotlightu ani v nepřímé podobě. Na disku je jen šifrovaný soubor `.md.n62lock` a v indexu jen název. Systémový Spotlight indexuje běžné `.md` soubory ve vaultu, zamčený soubor nemá čitelný obsah. Odemčená poznámka je obyčejný soubor.

## Výkon

Měří `scripts/bench-vault.sh` (Release, každé měření ve vlastním procesu, medián ze 3 běhů; vault z `Tools/gen-vault` s pevným seedem 1). Nic se nezapisuje do repozitáře, vygenerované vaulty zůstávají v pracovní složce.

Stroj: Apple M1 Max, 64 GB RAM, macOS 27.2. Hash stromu `gen-vault`: 5 000 poznámek `8a215ae8092c423b`, 20 000 poznámek `bceee6084243668b`.

### Postup opakování

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
scripts/bench-vault.sh --sizes "5000 20000" --runs 3 --with-editor
```

Volby: `--sizes`, `--runs`, `--seed`, `--work DIR` (výchozí `$TMPDIR/note62-bench`), `--with-editor` (benchmark editoru na poznámce 1 MB). Skript postaví Release do `.build/bench`, vygeneruje vaulty, přidá poznámky `Bench/Large note.md` (~1 MB) a `Bench/Small note.md`, před každým během zkopíruje čerstvý vault a vypíše tabulku s mediánem a rozsahem. Nástroje: `index-bench` (IndexKit, index a hledání), `shared-ui-bench` (SharedUI, okno: start, přepínání poznámek, paměť). Paměť je `phys_footprint` procesu (`task_info`), špička z `ledger_phys_footprint_peak`. Ruční klikání v GUI se nepoužívá.

### Výsledky (medián ze 3 běhů)

| Měření | 5 000 poznámek | 20 000 poznámek |
| --- | ---: | ---: |
| Start: otevření vaultu až strom zobrazen | 886 ms | 3 522 ms |
| Start, další spuštění (index už je) | 876 ms | 3 493 ms |
| První indexace (`index-bench`) | 3 851 ms | 17 658 ms |
| První indexace v okně, po zobrazení stromu | 3 803 ms | 17 330 ms |
| Kontrola indexu bez změn (sken a porovnání) | 938 ms | 3 703 ms |
| Kontrola bez změn, důkladná (čte a hashuje vše) | 1 395 ms | 5 729 ms |
| Změna jedné poznámky v indexu | 5,0 ms | 10,3 ms |
| Hledání typické (`ukol`, `zahrada kolo`, `servis`, `"plán"`) | 0,95–6,6 ms | 2,6–17,3 ms |
| Hledání nejhorší (`viz`, `souhrn do na`, `se`, `ser`) | 6,4–10,7 ms | 17,5–32,2 ms |
| Hledání jednoho písmene `s` | **2 181 ms** | 43,0 ms |
| Přepnutí na malou poznámku | 0,90 ms | 0,81 ms |
| Přepnutí na poznámku 1 MB (medián / nejpomalejší) | 1,6 / 5,7 ms | 1,2 / 1,5 ms |
| Paměť, špička při indexaci (`index-bench`) | 61,6 MiB | 87,3 MiB |
| Paměť, špička při indexaci (okno) | 63,5 MiB | 92,7 MiB |
| Paměť po indexaci (`index-bench`) | 14,2 MiB | 34,9 MiB |
| Paměť okna v klidu, 2 s po indexaci | 52,5 MiB | 107 MiB |
| Paměť okna s otevřenou poznámkou 1 MB | 55,6 MiB | 108 MiB |
| Velikost databáze indexu | 22,2 MiB | 77,1 MiB |
| Editor: tokenizace poznámky 1 MB | ~78 ms (55–80 ms) | – |

Úplné tabulky (včetně rozsahů min–max a pohledů úkolů, zpětných odkazů a tagů) vypíše skript.

### Závěry

- Hledání je rychlé (jednotky až desítky ms), kromě jednoho písmene na 5 000 poznámkách (problém 3).
- Přepínání poznámek je pod 6 ms i u poznámky 1 MB.
- Start roste lineárně s počtem poznámek: samotný sken složky tvoří téměř celou dobu (problém 4). Index se staví na pozadí, strom je dřív.
- První indexace 20 000 poznámek trvá ~17 s na pozadí, špička paměti je 87–93 MiB.
