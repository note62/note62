# 21 – Ověření před zkušebním provozem

Výsledek ověření z issue #182: bezpečnost dat (změny souborů zvenku, věrnost bajtů, zamčené poznámky) jako automatické testy a výkon na velkém vaultu jako opakovatelné měření. Dokument je přehled, ne duplikát testů. Kde už test existoval, je jen odkaz.

Testy čekají přes `eventually` / `waitUntil`, nikde není pevné `sleep`, a v testovacích bězích byly stabilní. Varianty přes skutečné FSEvents závisejí na souborovém systému stroje (čekají na hlášení sledování s časovým limitem), ostatní scénáře používají polling. Tvrzení „nic se nestalo“ se ověřuje tak, že se po cizí změně založí a smaže značkovací soubor, počká se, až se objeví ve stromu, a pak se dočká zpracování poznámky (`settle` v `ScenarioSupport.swift`).

## Nalezené problémy

Chyby #223 a #224 jsou opravené a jejich testy procházejí bez `withKnownIssue`. Zbývají #225 a #226 (výkon).

| Issue | Problém | Závažnost | Test |
| --- | --- | --- | --- |
| #223 | **Opraveno.** Uložení z editoru bylo nepodmíněné (`Vault.writeNote`) a cizí změnu, kterou sledování souborů ještě nehlásilo (okno FSEvents ~0,1 s), tiše přepsalo. Teď se soubor ověří v okamžiku nahrazení (`Vault.writeNote(_:to:ifUnchangedFrom:)`, 01, 03) a při neshodě vznikne konflikt. | nižší až střední | `ExternalChangeScenarioTests.aSaveBeforeTheWatcherReportsDoesNotOverwriteTheOtherProgramsChange`, `ConditionalSaveTests` |
| #224 | **Opraveno.** Akce z notifikace četla poznámku přes `readNote` (zahodí BOM) a zapisovala ji celou nepodmíněně. Teď čte bajty včetně BOM (`Vault.readNoteKeepingBOM`), změní jen řádek úkolu a zapíše podmíněně (`replaceNote(_:at:ifUnchangedFrom:)`); změněnou poznámku načte a zkusí znovu (nejvýš 4×), jinak ohlásí chybu a nic nepřepíše. | nízká | `ByteFidelityTests.aTaskCompletedFromANotificationChangesOnlyItsLine`, `TaskNotificationWriteTests` |
| #225 | Hledání jednoho písmene (`s`) na vaultu s 5 000 poznámkami trvá ~2,2 s, na 20 000 jen 42 ms. Plán dotazu je v obou případech stejný (viz níže). Zpomalení způsobuje `snippet()` nad poznámkou 1 MB, která se dostane mezi 50 nejlepších výsledků (v 5 000 poznámkách ano, ve 20 000 už ne). Bez ní trvá dotaz 12 ms. | střední (pomalé psaní do hledání) | **Opraveno:** úryvek z poznámky nad 16 KB se počítá vlastním kódem (`SnippetBuilder`) nad okolím první shody, `s` na 5 000 poznámkách trvá ~16 ms (bylo 2 332 ms), viz „Oprava #225“ níže. `scripts/bench-vault.sh` |
| #226 | Strom se zobrazí až po skenu složky: celkem 896 ms (5 000) a 3 507 ms (20 000), z toho samotný sken (VaultKit, bez okna) 828 ms a 3 478 ms. Hodnoty jsou při teplé cache souborového systému (opakovaná měření po sobě); po startu systému bude první sken pomalejší. Spolu s tím roste paměť okna po indexaci (viz níže, #257). | střední | `scripts/bench-vault.sh` |

Pozorování bez čísla issue:

- Plán dotazu hledání (#225): `EXPLAIN QUERY PLAN` stejného dotazu jako `VaultIndex.search("s")` nad čerstvým indexem po prvním indexování (bez předchozích změn), pro 5 000 i 20 000 poznámek:

  ```text
  SCAN notes_fts VIRTUAL TABLE INDEX 0:M2
  SEARCH n USING INTEGER PRIMARY KEY (rowid=?)
  USE TEMP B-TREE FOR ORDER BY
  ```

  Měření na čerstvém indexu dává stejné hodnoty jako po úpravách (`s`: 2 180 ms při 5 000, 42 ms při 20 000). `snippet()` jen nad `Bench/Large note.md` (1 MB) trvá ~2,3 s v obou vaultech. Dotaz bez té poznámky nebo bez `snippet()` trvá 12 ms. V 5 000 poznámkách se velká poznámka dostane mezi 50 vrácených výsledků, ve 20 000 už ne. Pomalé je tedy hledání, jehož výsledky obsahují obří poznámku. Plán jsem zjišťoval nástrojem `sqlite3` systému, ne vestavěným SQLite aplikace.
- Různá normalizace. Uložení z editoru a úpravy z pohledů (úkoly, vlastnosti) normalizují celý soubor: UTF-8 bez BOM, LF, jeden koncový `\n` (popsáno v [01](01-architektura.md) a [03](03-editor.md)). Přepis odkazů, převod zmínky na odkaz a zápisové nástroje MCP zachovávají bajty včetně BOM a CRLF. Testy pinují současné chování. Uživatel s CRLF z gitu uvidí při první úpravě změnu každého řádku. Je to rozhodnutí návrhu, ne chyba, ale stojí za rozmyšlení.
- Po přejmenování souboru zvenku vytvoří poznámka s rozepsaným textem při uložení znovu původní název (duplicitní soubor). Nic se neztratí.
- Paměť okna po sestavení indexu (#226) naroste z ~16 MiB na 50–70 MiB (5 000 poznámek) a ~100 MiB (20 000). Příčina (#257): po každé změně indexu okno znovu načte všechny úkoly pro čísla v postranním panelu a pro seznam štítků úkolů. Vlastní data okna jsou jednotky MiB, zbytek je paměť, kterou po těch dotazech systém nevrátí (podrobně v části „Paměť okna po indexaci“ níže). Rozhodnutí: pro zkušební provoz v pořádku, zmenšení je zapsané jako možná úprava.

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
| Uložení dřív, než sledování cizí změnu ohlásí | `aSaveBeforeTheWatcherReportsDoesNotOverwriteTheOtherProgramsChange` | nový | prochází (opraveno, #223) |
| Totéž při zavření poznámky a ukončení (synchronní cesta): rozepsaný text skončí v `… (local copy).md`, soubor zůstane | `ConditionalSaveTests.closingNeverOverwritesAChangeTheWatcherHasNotReportedAndKeepsTheTypedText`, `stoppingTheSessionKeepsTheTypedTextWhenTheFileChangedUnnoticed` | nový | prochází |
| Soubor mezitím smazán: uložení ho vytvoří znovu pod původním názvem, bez konfliktu (dnešní chování zůstává) | `ConditionalSaveTests.aNoteThatWasRemovedIsWrittenAgainWithoutAConflict` | nový | prochází |
| Soubor nahrazen složkou nebo odkazem: nepřepíše se, text zůstane v editoru | `aFolderInPlaceOfTheNoteIsNotReplacedAndTheTextStaysInTheEditor`, `aLinkInPlaceOfTheNoteIsNotFollowed` | nový | prochází |
| Vlastní zápisy za sebou a pomalý zápis nevyvolají falešný konflikt | `savesInARowDoNotConflictWithEachOther`, `aSaveAfterALongWriteIsNoConflictWithTheWriteBefore` | nový | prochází |
| Zápis jiné části aplikace před hlášením sledování se sloučí; starou vlastní verzi, která se vrátila, bere jako cizí změnu | `aWriteOfAnotherPartOfTheAppIsMergedWhenTheSaveFindsIt`, `anOldVersionThatComesBackIsAConflictNotAnEcho` | nový | prochází |
| Zamčená poznámka změněná jiným zařízením se nepřepíše | `LockedNotesTests.aLockedNoteThatChangedOnDiskUnnoticedIsNotOverwrittenBySavingIt` | nový | prochází |
| Zamknutí a trvalé odemknutí poznámky s nenahlášenou změnou se odmítne, nevznikne čitelná kopie; zavřená poznámka s neshodou při zamykání složky také | `LockedNotesConflictTests` (`lockingANote…`, `unlockingANoteForGood…`, `lockingAFolderRefusesAClosedNote…AndKeepsTheOpenNote`) | nový | prochází |
| Zavření zamčené poznámky s konfliktem: text v zašifrované kopii; složka nebo obyčejná poznámka na místě zamčené se nepřepíše | `closingALockedNoteWithAConflict…`, `anOrdinaryNoteInThePlaceOfALockedOne…`, `aFolderInThePlaceOfALockedNote…` | nový | prochází |
| Zamčená poznámka, kterou jiné zařízení trvale odemklo: konflikt s obyčejnou poznámkou, nečitelný soubor pozastaví ukládání; po ukončení je text v zašifrované kopii, nikdy v čitelné | `LockedNotesConflictTests.aNoteUnlockedElsewhereIsAConflict…`, `aLockedFileThatCannotBeRead…` | nový | prochází |
| Složka, odkaz nebo obyčejná poznámka na místě zamčené (i s jinou velikostí písmen přípony) se nepřepíše; po opětovném dešifrování si poznámka vezme nový soubor jen po skutečné změně | `aLinkOrAFolderInThePlace…`, `anOrdinaryNoteBesideALockedName…`, `readingALockedNoteAgainTakesTheNewFileOnlyAfterARealChange` | nový | prochází |
| Opožděný výsledek staršího zápisu po `flushNow()` nevyvolá falešný konflikt | `ConditionalSaveTests.theLateResultOfAnOlderWriteDoesNotMakeTheNextSaveConflict` | nový | prochází |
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
| Splnění úkolu z notifikace | jen jeho řádek | `aTaskCompletedFromANotificationChangesOnlyItsLine` | prochází (opraveno, #224) |
| Splnění úkolu v zavřené poznámce | celá poznámka se normalizuje | `aTaskCompletedInAClosedNote…StoresTheNoteNormalized` | pinuje chování |
| Splnění úkolu v otevřené poznámce | normalizuje se | `aTaskCompletedInTheOpenNoteIsSavedNormalized` | pinuje chování |
| Vlastnost nastavená z pohledu | normalizuje se | `aPropertySetInAView…StoresTheNoteNormalized` | pinuje chování |
| Psaní v editoru | normalizuje se | `typingInTheEditorSavesTheNoteNormalized` | pinuje chování |

Zápisové nástroje MCP (`Packages/MCPKit/Tests/MCPKitTests/ByteFidelityTests.swift`) zachovávají CRLF i BOM: `update_task`, `add_task` i `move_note` (přepisuje odkazy na přesouvanou poznámku a nic víc).

## Zamčené poznámky

Kanárkový text (`kanarek-…`) je v titulku, aliasu, tagu, vlastnosti, nadpisu, těle i ve všech druzích úkolů (dnes, po termínu, nadcházející, bez data, hotový) zamčené poznámky a testy ověřují, že se nikde neobjeví. Veřejná poznámka má úkol pro každý pohled, a testy proto u volání, která mají projít, ověřují i to, že neskončila chybou a ukázala veřejný úkol (prázdná odpověď nebo chyba by nic nedokázala). Pohledy úkolů běží vůči pevnému dni (argument `today` u MCP, hodiny `config.clock` u agenta), ne vůči hodinám stroje.

| Kde | Test | Výsledek |
| --- | --- | --- |
| Tabulky indexu, soubory indexu a vaultu, rychlé otevření | `LockedNoteIndexExposureTests` | prochází |
| MCP: 25 čtecích a 12 zápisových volání (zamčená i odemčená relace) | `LockedNoteMCPExposureTests` | prochází |
| Nástroje agenta: `create_note` nad zamčeným názvem a `propose_edit` zamčené poznámky jsou odmítnuty, nic se nezapíše | `LockedNoteAgentExposureTests` | prochází |
| MCP zápisové nástroje v režimu návrhů (`proposalsOnly`): zamčená poznámka je odmítnuta a v inboxu nevznikne soubor | `LockedNoteMCPExposureTests` | prochází |
| Zamykání, odemykání, scrub indexu | `LockedNotesTests`, `LockedNotesAutoLockAndIndexTests` (existující) | prochází |

Spotlight: aplikace žádnou položku do Spotlightu nevkládá. V kódu není žádné použití CoreSpotlight (jen plán v [10](10-integrace.md)), takže zamčená poznámka není ve Spotlightu ani v nepřímé podobě. Na disku je jen šifrovaný soubor `.md.n62lock` a v indexu jen název. Systémový Spotlight indexuje běžné `.md` soubory ve vaultu, zamčený soubor nemá čitelný obsah. Ani v odemčené relaci se na disk nezapisuje čitelný text: soubor zůstává šifrovaný a čitelný text je jen v paměti aplikace.

## Výkon

Měří `scripts/bench-vault.sh` (Release, každé měření ve vlastním procesu, medián ze 3 běhů, vault z `Tools/gen-vault` s pevným seedem 1). Nic se nezapisuje do repozitáře, vygenerované vaulty zůstávají v pracovní složce mimo něj.

Stroj: Apple Silicon, 64 GB RAM. Hash stromu `gen-vault`: 5 000 poznámek `8a215ae8092c423b`, 20 000 poznámek `bceee6084243668b`.

### Postup opakování

Potřeba je `python3` (z nástrojů příkazové řádky macOS, skládá výslednou tabulku).

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
scripts/bench-vault.sh --sizes "5000 20000" --runs 3 --with-editor
```

Volby: `--sizes`, `--runs`, `--seed`, `--work DIR` (absolutní cesta, výchozí `$TMPDIR/note62-bench`), `--with-editor` (benchmark editoru na poznámce 1 MB). Skript postaví Release do `.build/bench`, vygeneruje vaulty do `base-<počet>-seed<seed>` (nejdřív do dočasné složky, přejmenuje se až po úspěchu), přidá poznámky `Bench/Large note.md` (~1 MB) a `Bench/Small note.md`, před každým během zkopíruje čerstvý vault a vypíše tabulku s mediánem a rozsahem. Selhání kteréhokoli kroku skript zastaví. Nástroje: `index-bench` (IndexKit, index a hledání; hledání se měří hned po prvním indexování), `shared-ui-bench` (SharedUI, model okna `VaultSession`). Paměť je `phys_footprint` procesu (`task_info`), špička z `ledger_phys_footprint_peak`. Ruční klikání v GUI se nepoužívá.

Co se měří a co ne: `shared-ui-bench` je proces příkazové řádky bez AppKitu a WebKitu, nekreslí okno. „Načtení poznámky do modelu“ je čas od výběru poznámky do chvíle, kdy je text v modelu (čtení souboru, `OpenNote`); neobsahuje vytvoření textového pohledu, zvýraznění ani vykreslení náhledu. „Paměť modelu“ je paměť tohoto procesu, ne paměť skutečné aplikace s oknem, editorem a náhledem. Skutečnou cenu otevření velké poznámky v editoru ukazuje benchmark editoru (tokenizace 1 MB) níže.

### Výsledky (medián ze 3 běhů)

| Měření | 5 000 poznámek | 20 000 poznámek |
| --- | ---: | ---: |
| Start: otevření vaultu až strom zobrazen | 896 ms | 3 507 ms |
| z toho samotný sken složky (VaultKit, bez okna, teplá cache souborového systému) | 828 ms | 3 478 ms |
| Start, další spuštění (index už je) | 861 ms | 3 452 ms |
| První indexace (`index-bench`) | 3 890 ms | 17 780 ms |
| První indexace v modelu okna, po zobrazení stromu | 3 818 ms | 17 413 ms |
| Kontrola indexu bez změn (sken a porovnání) | 916 ms | 3 643 ms |
| Kontrola bez změn, důkladná (čte a hashuje vše) | 1 370 ms | 5 783 ms |
| Hledání typické (`ukol`, `zahrada kolo`, `servis`, `"plán"`) | 0,95–5,9 ms | 2,4–17,2 ms |
| Hledání nejhorší (`viz`, `souhrn do na`, `se`, `ser`) | 6,0–10,3 ms | 17,0–32,4 ms |
| Hledání jednoho písmene `s` (#225) | **2 180 ms** (po opravě ~16 ms, viz „Oprava #225“) | 42 ms |
| Načtení malé poznámky do modelu | 0,90 ms | 0,79 ms |
| Načtení poznámky 1 MB do modelu (medián / nejpomalejší) | 1,3 / 3,4 ms | 1,2 / 1,5 ms |
| Editor: tokenizace poznámky 1 MB při otevření | ~78 ms (55–83 ms) | – |
| Editor: výpočet stylů celé poznámky 1 MB | ~5 ms | – |
| Paměť, špička při indexaci (`index-bench`) | 62,0 MiB | 85,9 MiB |
| Paměť po indexaci (`index-bench`) | 14,3 MiB | 34,8 MiB |
| Paměť modelu, špička při indexaci | 65,9 MiB | 91,6 MiB |
| Paměť modelu v klidu, 2 s po indexaci | 50,0 MiB | 101 MiB |
| Paměť modelu s otevřenou poznámkou 1 MB (první spuštění, index se staví) | 54,7 MiB | 109 MiB |
| Velikost databáze indexu | 22,2 MiB | 77,1 MiB |

Úplné tabulky (včetně rozsahů min–max a pohledů úkolů, zpětných odkazů a tagů) vypíše skript.

Paměť s poznámkou 1 MB se čte těsně po výběru `Bench/Large note.md` (v modelu je opravdu otevřená právě ta), po sérii přepnutí mezi malými poznámkami a velkou, 2 s po dokončení indexace (první spuštění, index se staví). Ostatní řádky tabulky pocházejí z předchozího běhu stejného postupu; nový běh (3 běhy, stejný stroj a seed) je potvrdil v rámci rozptylu.

### Závěry

- Hledání je rychlé (jednotky až desítky ms). Případ, kdy výsledky obsahují obří poznámku (#225), je opravený, viz „Oprava #225“.
- Načtení poznámky 1 MB do modelu je pod 4 ms. To je jen datová část; skutečné otevření v editoru stojí navíc tokenizaci (~78 ms) a vytvoření textového pohledu, které tento benchmark neměří.
- Start roste lineárně s počtem poznámek: samotný sken složky tvoří téměř celou dobu (#226). Index se staví na pozadí, strom je dřív.
- Oprava #226 (sken složky): čas se netrávil čtením adresářů (`contentsOfDirectory` + `lstat` všech 20 905 položek ~165 ms), ale v `FileManager.attributesOfItem` (slovník atributů na položku) a v kontrole ignorovaných položek (`isExcluded` skládal a normalizoval Unicode řetězce pro každého předka každé položky a čtyřikrát za položku). Sken teď volá `lstat` přímo, ptá se na ignorování jen u samotné položky (ignorované složky se nevstupují, `.note62/` je jen v kořeni), hledací řetězce skládá jednou na položku, ASCII jména obejdou Unicode normalizaci a řazení složky počítá klíče jednou. Měřeno jednorázově nad vaultem `gen-vault` s 20 000 poznámkami (20 905 položek, 741 složek, teplá cache, Release, sken `Vault.scan` bez okna): před 5 340–6 430 ms, po ~490–530 ms (převod na `TreeItem` navíc ~35 ms). Stejné měření v době zápisu dávalo před opravou víc než hodnota 3 478 ms z tabulky výše (stroj byl zatížený), proto se porovnávají hodnoty ze stejného běhu, ne s tabulkou. Tabulku výše přepíše další běh `scripts/bench-vault.sh`.
- První indexace 20 000 poznámek trvá ~17 s na pozadí, špička paměti je 86–92 MiB.
- Paměť modelu v klidu po indexaci je výrazně vyšší než hned po ní (50 MiB proti 17 MiB při 5 000 poznámkách). Příčina je načítání úkolů po změně indexu, ne data okna (#257, viz níže). Paměť 50 MiB (5 000 poznámek) a ~100 MiB (20 000) je pro zkušební provoz v pořádku.

### Oprava #225: úryvek z velmi dlouhé poznámky

Příčina: `snippet()` v FTS5 prochází všechna slova sloupce a pro každou shodu zkouší okno. U poznámky 1 MB a dotazu, který odpovídá tisícům slov (jedno písmeno jako začátek posledního slova), to trvá sekundy. SQLite ho počítá jen pro vrácené řádky (po `LIMIT`), takže stačilo, aby se obří poznámka dostala mezi 50 výsledků.

Řešení: poznámky, jejichž soubor má přes 16 KB (`VaultIndex.longNoteBytes`), dostanou úryvek z `SnippetBuilder`. Ten čte text slovo po slově stejně jako index (písmena a číslice; velikost písmen a diakritika latinky nehrají roli jako u `unicode61 remove_diacritics 2`, diakritika jiných písem se nesloučí, `ß` není `ss`; poslední slovo je předpona), zastaví se u první shody, vezme okno 16 slov (5 před shodou) a označí všechny shody v okně. Úryvek je tedy okolí první shody, ne nejlepší okno jako u `snippet()`. Kratší poznámky mají úryvek z `snippet()` beze změny. Schéma indexu se nemění (verze schématu zůstává), které poznámky se najdou a v jakém pořadí, určuje pořád jen FTS5 (test porovnává s původním dotazem). Zamčené poznámky se neindexují, takže se do úryvku nedostanou; sémantické hledání a hledání v přílohách se nemění (hybridní hledání bere úryvek z `search`).

Měření: `index-bench` (Release) nad vaultem `gen-vault --count 5000 --seed 1` (hash stromu `8a215ae8092c423b`, po `--prepare` s `Bench/Large note.md` 1 MB), čerstvý index, medián z 20 dotazů, Apple M1 Max, 64 GB RAM; stroj byl při měření zatížený jinými procesy, proto berte rozdíly v řádu desítek procent jako šum.

Sloupec „Po“ je jedno měření s konečnou verzí (hranice 16 KB, skládání jako `unicode61`, hledání víc slov v okně); dřívější měření s hranicí 64 KB dalo pro `s` 13,5–14,0 ms.

| Dotaz | Před | Po |
| --- | ---: | ---: |
| `s` | 2 331,6 ms | 15,8 ms |
| `se` | 26,7 ms | 11,0 ms |
| `souhrn do na` | 11,5 ms | 10,9 ms |
| `viz` | 10,1 ms | 8,3 ms |
| `servis` | 7,6 ms | 5,8 ms |

Vault s 20 000 poznámkami se po opravě neměřil (velká poznámka se tam do 50 výsledků nedostane a plán dotazu se nezměnil).

Doměření po kontrole (stejný stroj, vault a metodika, jedno měření na případ, medián z 20 dotazů). `index-bench --long-notes` zapisuje přímo do zadané složky (spouští se nad kopií vaultu), přidá `Bench/Late match.md` 1 MB se slovem jen na konci, `Bench/Titulkovyvyraz.md` 1 MB, kde slovo je jen v názvu souboru (titulek bez nadpisu a frontmatteru, text ho neobsahuje, takže builder projde celé tělo) a 50 poznámek po 60 KB v `Bench/Medium`. Stroj byl při měření zatížený jinými procesy (load average 30–150), čísla jsou horní odhad.

| Případ | Dotaz | Medián z 20 |
| --- | --- | ---: |
| shoda jen na konci poznámky 1 MB | `zvlastnislovo` | 16,2 ms |
| shoda jen v titulku poznámky 1 MB (tělo se projde celé) | `titulkovyvyraz` | 15,3 ms |
| 50 poznámek po 60 KB, hranice 64 KB (úryvek ze `snippet()`, dřívější měření) | `s` | 275–286 ms |
| 50 poznámek po 60 KB, hranice 16 KB | `s` | 18,2 ms |
| totéž | `servis` | 10,7 ms |

Z toho plyne hranice 16 KB: pod 64 KB byl `snippet()` nad 50 poznámkami po 60 KB sám pomalý (~280 ms), proto úryvek z `SnippetBuilder` začíná už u poznámek nad 16 KB. Builder nevytváří `String` pro slova, která nezačínají písmenem z dotazu. U dotazu s více termíny hledá okno 16 slov s nejvíc termíny (jako `snippet()`), čte nejvýš 10 000 slov, než vezme první nalezenou shodu.

### Paměť okna po indexaci (#257)

Měřeno `shared-ui-bench` (Release, model okna bez kreslení, vault z `gen-vault` se seedem 1, nový index, 5 000 poznámek s 14 471 úkoly a 20 000 poznámek s 46 399 úkoly). Číslo „v klidu“ je paměť procesu (`phys_footprint`) 2 s po dokončení indexace; „živá halda“ je velikost bloků, které proces opravdu drží (`malloc_zone_statistics`, `size_in_use`). Každá hodnota je jedno měření, takže berte rozptyl několika MiB mezi běhy (hodnoty hned po indexaci kolísají víc, dotazy na úkoly běží souběžně s čekáním na konec indexace).

| | 5 000 poznámek | 20 000 poznámek |
| --- | ---: | ---: |
| Strom bez indexu | 6,5 MiB | 12,8 MiB |
| V klidu po indexaci | 46–58 MiB | 104,7 MiB |
| z toho živá halda | 5,9 MiB | 16,4 MiB |
| V klidu po indexaci, s vypnutým načítáním úkolů | 18,9 MiB | 39,1 MiB |
| Špička při indexaci | 66–68 MiB | 140,5 MiB (s úkoly), 83,6 MiB (bez) |

Závěry:

- Data, která okno drží (strom, `indexedNotes` se jmény a aliasy, štítky, počty úkolů), jsou 6 MiB při 5 000 a 16 MiB při 20 000 poznámkách. Index sám (SQLite) paměť okna nezvětšuje, jeho stránky jsou mapované a nejsou vidět v rezidentní paměti.
- Většinu rozdílu dělá načítání úkolů po změně indexu: `refreshTaskCounts` (`VaultSession+TaskCounts.swift`, čtyři dotazy) a `refreshTaskTags` (`VaultSession+TaskViews.swift`, další čtyři) volá `indexDidChange` (`VaultSession+Links.swift`). Dotaz zpracuje každý vyhovující úkol (zdroj řádku se parsuje na `TaskItem`), třeba dotaz „bez data“ skoro všechny. Výsledky se po spočtení zahodí, ale paměť, kterou si na to proces vzal, mu zůstane: při vypnutém načítání je paměť v klidu o ~28 MiB (5 000) a ~66 MiB (20 000) menší. `malloc_zone_pressure_relief` po dokončení dotazů paměť nevrátil (ověřeno u 5 000 poznámek: 46,0 MiB před i po).
- Index se staví na pozadí a paměť neroste dál: po načtení poznámky 1 MB je nárůst ~1 MiB.

Rozhodnutí: pro zkušební provoz je to v pořádku (46–58 MiB u 5 000 poznámek, ~100 MiB u 20 000, vault takové velikosti je okrajový případ). Zmenšení bylo provedeno v #265, viz níže.

### Počty a štítky úkolů v SQL (#265)

Co se změnilo: `VaultIndex.taskCounts(context:)` spočte čtyři čísla postranního panelu jedním dotazem (dotazy `today` a `overdue` se tedy neprovádějí dvakrát) a `VaultIndex.taskTagCounts(excludingPathSuffix:)` spočte štítky přes `json_each`. Žádný řádek úkolu se nenačítá ani neparsuje. Štítky se čtou jen tehdy, když je na obrazovce panel „Štítky“ (`VaultSession.setTaskTagsShown(_:)`, volá ho panel při zobrazení a skrytí). Chování pohledů se nemění: `TaskCountsTests` (IndexKit) porovnává počty, časy dnešních úkolů a štítky se `TaskQuery.evaluate` nad náhodně generovaným vaultem (úkoly bez data, s časem, po termínu, dnešní, hotové, zrušené, opakované, ve vnořených blocích a komentářích, štítky s diakritikou v NFC i NFD a vnořené štítky, poznámka se jménem zamčené) v 5 časových pásmech kolem přelomu dne a v kontextech bez času i s časem.

Měření stejným postupem jako #257 (`scripts/bench-vault.sh --sizes "5000 20000" --runs 1`, Apple M1 Max, 64 GB, vault `gen-vault` se seedem 1). Před: `origin/main` před změnou, po: tato větev, každé jen **jedno** měření (ne medián ze tří), takže rozptyl několika MiB je možný. Paměť modelu okna (`phys_footprint`) 2 s po dokončení indexace:

| | 5 000 před | 5 000 po | 20 000 před | 20 000 po |
| --- | ---: | ---: | ---: | ---: |
| první spuštění (index se staví), v klidu | 50,1 MiB | 19,2 MiB | 98,1 MiB | 48,9 MiB |
| další spuštění (index už je), v klidu | 61,9 MiB | 16,9 MiB | 92,5 MiB | 22,1 MiB |
| první spuštění, špička do konce indexace | 66,1 MiB | 67,7 MiB | 98,7 MiB | 85,1 MiB |

Špička při první indexaci se nezměnila (tu dělá indexace, ne úkoly). V měření „po“ se štítky úkolů nepočítaly vůbec, protože benchmark panel „Štítky“ nezobrazuje; číslo „po“ je tedy stav se zavřeným panelem. Při otevřeném panelu se štítky čtou po každé změně indexu (jedním dotazem v SQL, bez načítání úkolů), jejich cena nebyla měřena. Neměřeno: čas procesoru jedné obnovy počtů (benchmark ho nevypisuje; měří jen časy pohledů, které se touto změnou nemění) a skutečná aplikace s oknem.


Nevyzkoušeno: skutečná aplikace s oknem, editorem a náhledem (AppKit, WebKit), vliv `IndexEnrichment.system` (vektory a text příloh; benchmark ho má vypnutý). Vypnutí načítání úkolů bylo dočasné nastavení měřicího programu a do repozitáře se nedostalo.
