# 07 – Úkoly

Úkol je řádek seznamu se zaškrtávacím polem kdekoli ve vaultu. Formát je vlastní, píše se z klávesnice a bez emoji.

```markdown
- [ ] Zavolat do servisu @2026-12-11 09:30 !!
- [@] Rozpracovaný úkol @2026-12-12
- [ ] Promazat řetěz @2026-12-13 every week #kolo
- [x] Odeslat fakturu @2026-12-10 done:2026-12-10
- [-] Zrušený úkol
- [~] Odložený úkol @2026-12-20 #kolo
```

## Gramatika

```
úkol      = odsazení ("-" | "*" | "+" | číslo ("." | ")")) " [" stav "]" [ " " text { " " token } ]
stav      = " " | "@" | "x" | "X" | "-" | "~"
token     = termín | priorita | opakování | tag | hotovo
termín    = "@" YYYY "-" MM "-" DD [ " " HH ":" MM ]
priorita  = "!" | "!!" | "!!!"
opakování = "every" " " pravidlo [ " after done" ] [ " until " YYYY "-" MM "-" DD | " " počet "x" ]
pravidlo  = [ počet " " ] ( "day" | "week" | "month" | "year" ) [ "s" ]
            | [ počet " " ] "week" [ "s" ] " on " dny            ; every 2 weeks on mon,thu
            | dny                                                ; every mon,thu
            | "weekday"                                          ; pondělí až pátek
dny       = den_v_týdnu { "," den_v_týdnu }
počet     = 1 až 4 číslice, hodnota alespoň 1                    ; every 99999 days neplatí
den_v_týdnu = "mon" | "tue" | "wed" | "thu" | "fri" | "sat" | "sun"
            | "monday" … "sunday"                                ; jen anglicky, česká jména ne
tag       = "#" písmeno { písmeno | číslice | "-" | "_" | "/" }
hotovo    = "done:" YYYY "-" MM "-" DD
```

- Tokeny se hledají kdekoli v textu úkolu, pořadí je libovolné. Text úkolu je zbytek bez tokenů.
- `@` se bere jako termín, jen když za ním následuje platné datum. Takže `napsat @petrovi` je obyčejný text a e-maily nevadí.
- `!` se bere jako priorita, jen když je samostatné slovo (`!!`), takže „Hurá!“ prioritu nemá. Za vykřičníky musí následovat mezera nebo konec řádku: `!!,` priorita není.
- **Úkol v citaci nebo calloutu** (`> - [ ] …`) je úkol (objeví se v pohledech). Úkol v kódovém bloku nebo v komentáři `%% %%` úkol není.
- **Více termínů** v jednom úkolu: platí první, další jsou obyčejný text (editor je označí varováním).
- **Čas** musí následovat po datu přesně jednou mezerou. Hodina může být bez úvodní nuly (`9:30`); když aplikace řádek upravuje, zapíše `09:30`. Dvě a více mezer = čas k termínu nepatří.
- **Termín slepený s textem** (`@2026-12-11x`) termín není – token musí končit mezerou, koncem řádku nebo interpunkcí `,;.)`.
- **Priorita** jsou jen samostatná slova `!`, `!!`, `!!!`. `!!!!` a vykřičníky uvnitř slova nebo URL prioritou nejsou.
- **Opakování** nerozlišuje velikost písmen (`Every Week` = `every week`). Číslo bez jednotky (`every 2`) opakování není (obyčejný text, editor varuje). Přípony jdou v pevném pořadí `on …`, `after done`, pak `until …` nebo `<N>x` (ne obojí). Přípona, která gramatice neodpovídá (`every week until 2027-13-01`, `every week 0x`, `every week 3x after done`), je obyčejný text a opakování platí bez ní. `every week on mon,thu` je totéž co `every mon,thu` (aplikace zapíše kratší tvar).
- **Bloky v poznámce** (podmnožina CommonMark, plnohodnotný parser přijde v MarkdownKit): citace a položky seznamu se drží na zásobníku kontejnerů, řádek musí pokračovat všechny otevřené kontejnery, jinak je zavře. Fence (i za značkou seznamu, `- ```) končí uzavírací fence nebo koncem svého kontejneru (konec citace, odsazení pod položkou). Odsazený kód: 4+ sloupce nad obsahem kontejneru po prázdném řádku nebo po jiném kódu; po odstavci je to jeho pokračování. Setext nadpis (podtržení `===` nebo `---` pod prostým textem), předěl, tabulka (záhlaví a oddělovací řádek) a blok `$$ … $$` (uzavřený, i přes řádky) se čtou stejně jako v `MarkdownKit`: řádky bloku `$$` nejsou úkoly ani tagy a neuzavřené `$$` je obyčejný text. Text pod úkolem patří k nejbližšímu úkolu nad ním. Setext podtržení a předěl odstavec ukončí, takže za nimi číslovaná položka jiná než 1 znovu začíná seznam. Tabulka se od GFM liší: její řádky se počítají jako otevřený odstavec, takže číslovaná položka jiná než 1 hned za tabulkou seznam nezačne (stejně v editoru i v indexu); řádek bez odsazení za tabulkou ale není líné pokračování. Řádek, který je text odstavce nad ním a nezačíná žádný blok, ale nepokračuje všechny kontejnery (líné pokračování, `> a` + `b`), kontejnery nezavírá a patří k nejbližšímu úkolu. Značka položky je `-`, `*`, `+` nebo číslo s `.` či `)`; číslovaná položka, která nezačíná číslem 1, nepřeruší odstavec. Odsazení obsahu položky se počítá od obsahu kontejneru kolem ní, takže sedí i za citacemi různé šířky (`> > 1.  a` a pod ním `>>     b`). **Frontmatter** (`---` na prvním řádku, případně za BOM, a konec `---` nebo `...`) se přeskakuje jako v `MarkdownKit`: úkol zapsaný v YAML hlavičce není úkol a čísla řádků dalších úkolů se nemění; neuzavřený frontmatter je obyčejný text. Definice (`[a]: /url`, `[^1]: …`) se čtou jen na první úrovni seznamu a `${toc}` i poznámka pod čarou odsazená o 4 a více mezer jsou pokračováním odstavce, stejně v editoru i v indexu. **HTML komentář** `<!-- … -->` začínající řádek (nejvýš 3 mezery) je blok jako v CommonMark: končí řádkem s `-->` (i prvním), jinak koncem dokumentu nebo kontejneru, a nic v něm se nečte, ani úkoly. **Nepodporuje se:** jiné HTML bloky, úkol, který není hned za značkou položky (`- - [ ] a`).
- **Tagy:** písmena, číslice, kombinující znaky (rozložené `e` + U+0301) a `- _ /`; zapisují se v normalizaci NFC.
- **Opakované tokeny:** u priority, opakování a `done:` platí první výskyt, další jsou obyčejný text (stejně jako u více termínů). Tagů může být víc.
- **Kde se tokeny nehledají:** uvnitř inline kódu (`` `…` `` i s více zpětnými apostrofy), odkazů `[text](url)` a referenčních odkazů (`[text][štítek]`, `[štítek][]`, `[štítek]`, i obrázků), jejichž štítek je v poznámce definovaný (`[štítek]: /url`, stejně jako v editoru, viz [02](02-format.md)), `[[wikilinků]]`, `<autolinků>`, holých URL a inline komentářů `%% … %%`. Token musí začínat na začátku textu nebo za mezerou.
- **Odrážka:** `-`, `*`, `+` nebo číslo s tečkou či závorkou (`1.`, `1)`; nejvýš 9 číslic). Za `]` musí následovat mezera nebo konec řádku (`- [ ]` bez textu je platný úkol). Blokové ID `^id` na konci řádku není součást textu a `done:` i nové tokeny se vkládají před něj.
- **Úprava řádku** mění jen dotčený token (stav, termín, priorita, opakování, `done:`; opakování se nastaví, změní i odebere funkcí `TaskItem.setRecurrence`, nabídky používají předvolby `TaskRecurrence.presets`: každý den, týden, měsíc, rok); zbytek řádku včetně konce řádku (`\n`, `\r\n`) zůstane beze změny. Nový token se přidá na konec textu.
- **Podúkoly a text pod úkolem:** podúkol je úkol s větším odsazením než nejbližší předchozí úkol; počet hotových se počítá z přímých podúkolů (stav `[x]`). Odsazené řádky bez checkboxu (a prázdné řádky mezi nimi) patří k nejbližšímu předchozímu úkolu s menším odsazením.
- Podúkoly = odsazené úkoly pod úkolem. Rodič se nezavírá automaticky, v pohledech se ukáže počet hotových podúkolů (2/5).
- Text pod úkolem (odsazené odrážky bez checkboxu) patří k úkolu a v pohledech se zobrazí po rozbalení.

## Stavy

| Zápis | Stav | Náhled | Editor (text, podle makety) |
| --- | --- | --- | --- |
| `[ ]` | otevřený | prázdný kroužek | `[ ]` šedě tlumeně (`#9AA1AD`, jako ostatní syntaxe) |
| `[@]` | rozpracovaný | napůl vyplněný kroužek | `[@]` modře tučně (akcent) |
| `[x]` | hotový | vyplněný kroužek s fajfkou, text šedě | `[x]` i text šedě (`#8A919C`) přeškrtnutě |
| `[-]` | zrušený | přeškrtnutý kroužek, text přeškrtnutý | `[-]` i text šedě přeškrtnutě |
| `[~]` | odložený | kroužek s vlnovkou, text šedě, nepřeškrtnutý | `[~]` šedě tlumeně (jako `[ ]`), text běžně |

Klikací čtverečky jsou **jen v náhledu**; editor ukazuje značky jako text a stav se v něm mění zkratkami (⌘Enter, ⌘⇧., ⌘⇧- a ⌘⇧,, viz [03](03-editor.md)).

- Klik v náhledu: otevřený ↔ hotový, rozpracovaný → hotový, odložený → otevřený. Podržení (dlouhý stisk, pravé tlačítko) nabídne všechny stavy.
- **Odložený úkol** (`[~]`) není hotový ani zrušený, jen se na něj teď nepracuje. Nepočítá se mezi aktivní: nepatří do pohledů Dnes, Po termínu, Rozpracované, Nadcházející a Bez termínu ani do jejich počtů a do počtu otevřených úkolů ve stavovém pruhu, nedostává notifikace termínu a v náhledu a v pohledech se nezobrazuje jako po termínu. Termín i ostatní tokeny zůstávají beze změny a po návratu do otevřeného stavu (klik v náhledu, nabídka stavů) platí jako dřív. Vlastní pohled **Odložené** je v postranním panelu. Odložení opakovaného úkolu nevytváří další výskyt, ten vzniká jen dokončením. Dokončení odloženého úkolu se chová jako dokončení otevřeného: u opakovaného úkolu vznikne další výskyt. Index se po aktualizaci na verzi s odloženým stavem přestaví (`Schema.contentVersion`), takže se `[~]` z existujících poznámek objeví hned.
- Při označení jako hotový se doplní `done:YYYY-MM-DD`, při znovuotevření se odstraní.

## Identita úkolu

Exporty (iCal, Připomínky, Kalendář) a notifikace potřebují stabilní ID úkolu, které přežije změnu termínu, ale liší se mezi dvěma úkoly se stejným textem i mezi výskyty opakovaného úkolu.

- Každá poznámka má v indexu stabilní ID (UUID), které přežije přejmenování i přesun (index přesun pozná podle obsahu, z aplikace se předává přímo).
- Pokud má úkol na konci blokové ID `^id` (formát 02), identita úkolu je `ID poznámky + ^id`. Bloková ID nemusí být unikátní v celém vaultu, jen v rámci poznámky (stejně jako odkaz `[[Poznámka#^id]]`), takže dvě poznámky se stejným `^id` mají různé identity. Jinak ID přidělí index (UUID) při prvním výskytu úkolu a uloží ho v databázi, **ne do souboru** (Markdown zůstává čistý).
- Po změně souboru se staré úkoly přiřadí novým postupně: (1) blokové ID (`ID poznámky + ^id`), (2) nápověda od aplikace (ID předané přímo), (3) dokončení opakovaného úkolu na jiném zařízení (viz Opakování), (4) stejný text i tokeny, (5) stejný text bez tokenů (změnil se termín, stav, priorita), (6) stejný řádek a podobný text (úprava textu), (7) stejné pořadí a podobný text (řádek se posunul, protože se nad něj něco vložilo). Texty jsou podobné, když je alespoň polovina slov kratšího z nich i v druhém (`TaskIdentity.swift`). Při více shodách rozhoduje pořadí v souboru, takže dva úkoly se stejným textem mají vždy různá ID. Nepřiřazený úkol = nové ID.
- Přesun úkolu do jiné poznámky (vyjmout / vložit) se přiřadí v rámci jednoho běhu indexace podle textu a tokenů napříč soubory.
- **Opakování:** hotový výskyt si ponechá původní ID, nově vložený výskyt dostane nové ID. Na zařízení, kde se úkol odškrtl, to zařídí rovnou `TasksKit`. Na ostatních zařízeních (změna přišla synchronizací) index pozná dokončení opakovaného úkolu podle vzoru: starý otevřený úkol s opakováním → dva řádky se stejným textem, jeden s `done:` a **stejným termínem** jako starý úkol, druhý otevřený s posunutým termínem. Původní ID pak dostane hotový výskyt (shoda termínu má přednost před pořadím v souboru) a otevřený výskyt nové ID. Totéž platí pro opakovaný úkol odškrtnutý v jiném editoru. Opakování se u otevřeného výskytu může lišit počtem (`10x` → `9x`), vzor proto porovnává řadu bez počtu (i u znovuotevření).
- Úpravy z aplikace (editor, pohledy, notifikace, widget) ID předávají přímo, odhad se uplatní jen u změn mimo aplikaci (jiný editor, synchronizace).
- Identity jsou lokální na zařízení. Export do Připomínek běží jen na jednom zařízení a headless má vlastní, takže se ID mezi zařízeními sdílet nemusí.

## Opakování

- **Zobrazení:** v řádku úkolu, v bloku `tasks` a ve výběru data se opakování ukazuje lokalizovaně (`Každý týden`, `Každé 2 týdny`, `Každý týden: po, čt`, `Každé 2 týdny: po, čt, do 30. 6. 2027`, `Každé 3 měsíce po dokončení`, `Každý pracovní den, zbývá 10 opakování`; anglicky `Every week`, `Every 2 weeks`, `Every week: Mon, Thu`, `Every 2 weeks on Mon, Thu, until Jun 30, 2027`, `Every 3 months after completion`, `Every weekday, 10 times left`; `RecurrenceLabel`). V souboru zůstává token `every …`, je to syntaxe a nepřekládá se.
- Po označení opakovaného úkolu jako hotového aplikace:
  1. nechá hotový řádek s `done:` (historie),
  2. **nad něj** vloží nový otevřený řádek se stejným textem, tagy a prioritou a s posunutým termínem.
- Nový termín se počítá **od původního termínu** (návrh). Když je i tak v minulosti, posune se na první výskyt, který není před dneškem (dnešek se počítá), aby nevznikla řada zmeškaných úkolů.
- Měsíční opakování z 31. jde na poslední den kratšího měsíce.
- Čas termínu se zachová.
- Opakovaný úkol bez termínu: termín se dopočítá od data dokončení.
- **Upřesnění (TasksKit):**
  - Termín není nikdy dřív než dnešek: výskyt dnes se bere (úkol s termínem před týdnem a `every week` dokončený přesně o týden později dostane termín dnes). „Dnes“ je datum dokončení v časovém pásmu zařízení; datum a čas v souboru jsou „plovoucí“ (bez pásma), takže změna pásma ani přechod letního času termín neposune. Čas, který v daný den neexistuje (02:30 při přechodu na letní čas), se zapíše tak, jak je.
  - Měsíce a roky se počítají vždy od původního termínu, ne od předchozího výsledku: `every month` z 31. 1. dává 28. 2., při zmeškaných měsících se ale 31. vrátí (31. 3.). 29. 2. + 1 rok je 28. 2.
  - `every mon,thu` (výčet dnů): první uvedený den po původním termínu, ne dřív než dnes; bez termínu první takový den po dni dokončení. `every weekday` je totéž s pondělím až pátkem.
  - `every N weeks on mon,thu`: stejně, ale jen v týdnech (pondělí až neděle), které jsou násobkem `N` týdnů od týdne původního termínu. Když je řada pozadu, přeskočí se i týden dneška, pokud do řady nepatří.
  - **Od dokončení** (`after done`, např. `every 3 months after done`): termín se počítá od dne dokončení, ne od původního termínu (výměna filtru tři měsíce po té poslední). Při znovuotevření se počítá od `done:` hotového řádku.
  - **Konec řady:** `until YYYY-MM-DD` je poslední možný den (výskyt přesně v ten den ještě vznikne), `<N>x` je počet zbývajících výskytů včetně tohoto. Nový řádek dostane počet o jedna nižší (`10x` → `9x`), hotový řádek si ponechá svůj. Dokončení výskytu, po kterém už řada nepokračuje (další termín je po `until`, nebo `1x`), nový řádek nevloží: úkol se jen označí jako hotový (`TaskItem.completeRecurring` vrátí nil a všechny cesty použijí obyčejné dokončení, akce z notifikace podle `TaskItem.nextDue(completedOn:)`). Náhledy dalších výskytů v kalendáři se u konce řady zastaví.
  - Hotový řádek dostane `done:` s dnešním datem (starý `done:` na otevřeném řádku se přepíše). Nový řádek nemá `done:` ani blokové ID (to zůstává u hotového řádku, který si ponechává identitu), má stejné odsazení, odrážku, prefix citace a konec řádku. Podúkoly a text pod úkolem zůstávají pod hotovým řádkem. Dokončit jde jen otevřený, rozpracovaný nebo odložený úkol s opakováním; jinak se text nemění. Index pozná dokončení i u odloženého úkolu dokončeného na jiném zařízení, takže ID zůstane hotovému řádku.
  - **Znovuotevření je vrácením dokončení** (`TaskItem.reopenRecurring`): hotový opakovaný úkol (`[x]` → `[ ]` nebo `[@]`) ztratí `done:` a zároveň se odstraní výskyt, který dokončení vložilo, tedy řádek těsně nad ním se stejným odsazením, prefixem citace, textem a tokeny, otevřený, bez `done:` a blokového ID a s termínem, který by úkolu dalo dokončení (počítá se od `done:` hotového řádku, bez něj od dneška). Řádek, který uživatel mezitím upravil, přesunul nebo dokončil, se neodstraní a změní se jen stav. Úkol si ponechá své ID: index pozná, že z hotového řádku a výskytu nad ním vznikl jediný otevřený řádek s termínem hotového, a ID dostane hotový řádek (výskyt zaniká).
  - **Pojistka při dokončení:** je-li těsně nad dokončovaným úkolem už otevřený výskyt přesně shodný s tím, který by dokončení vložilo, další se nevloží (řádek se jen označí jako hotový). Odškrtávání a vracení tak nezanechá víc než jeden následující výskyt. Vrácení pak neumí rozeznat výskyt, který tu byl dřív, od vloženého, a odstraní ho; takový už existující následující výskyt tedy po dokončení a vrácení zmizí.
  - Stejnou logiku používají všechny cesty, které stav mění: náhled (klik i kontextové menu přes editor), editor (⌘Enter, ⌘⇧., ⌘⇧- a ⌘⇧,), pohledy úkolů a blok `tasks` (`ViewsKit`, `TaskLineEditor`), akce z notifikace (`TaskReminderAction`, jen dokončení), iOS (sdílí `EditorKit` a `SharedUI`) a MCP (`update_task`; vrácení dokončeného opakovaného úkolu spolu se změnou `due` nebo `priority` v jednom volání odmítne, protože by úkol přišel o identitu).
- Opakování „od dokončení“ se zapisuje příponou `after done` (rozhodnuto v #1031, místo dříve zvažovaného `every 2 weeks!`).

## Termín a notifikace

- Jediný údaj `@YYYY-MM-DD` s volitelným časem.
- S časem: notifikace v daný čas. Bez času: notifikace ve výchozí čas (8:00, v Nastavení se mění), lze vypnout („bez času = bez notifikace“). Výchozí čas a vypnutí jsou nastavení aplikace, ne vaultu.
- Lokální notifikace `UNUserNotificationCenter`, každé zařízení si je plánuje samo z indexu. Plánuje je čistá funkce `TaskReminderPlanner` (`TasksKit`), takže jde testovat bez systému; `SharedUI` (`TaskNotificationService`) jí dává úkoly z indexu a výsledek předává systému přes protokol `TaskNotificationCenter`.
- Plánují se jen otevřené a rozpracované úkoly s termínem. Úkol s termínem, jehož čas už minul, upozornění nedostane (kromě opakovaného, viz níže). Úkoly ze zamčených poznámek se neplánují a jejich text se do notifikace nikdy nedostane ([16](16-zamcene-poznamky.md)).
- **Opakované úkoly:** upozornění je jen na nejbližší výskyt. Je-li termín v poznámce ještě před námi, platí on. Jinak se vezme první výskyt, který není před dneškem a ještě nenastal, tedy ten, který by úkolu dalo dokončení (konce měsíců a přestupný rok řeší `nextOccurrence`, viz Opakování; u `after done` se počítá od dneška). Výskyt za koncem řady (`until`, `<N>x`) upozornění nedostane.
- **Časové pásmo:** termín je „plovoucí“ (datum a čas bez pásma), upozornění přijde v daný čas v pásmu zařízení. Po změně pásma (`NSSystemTimeZoneDidChange`), hodin, dne nebo po probuzení se plán spočítá znovu.
- iOS dovoluje nejvýš 64 naplánovaných notifikací na aplikaci (macOS drží stejný strop). Plánuje se tedy 60 nejbližších a seznam se obnoví při každé změně indexu a při spuštění na pozadí. Dokud index vaultu není hotový, zůstává starý plán, aby částečný index nesmazal správné notifikace. Vault, jehož index selhal, se z plánování vynechá, ostatní se plánují dál a to, co je pro vynechaný vault už naplánované, zůstane (do doby, kdy má upozornění přijít).
- O oprávnění se aplikace ptá až ve chvíli, kdy je co plánovat. Odmítnuté oprávnění Nastavení ukáže s odkazem do Nastavení systému. Přepínač notifikací je v Nastavení, pane Úkoly.
- Akce v notifikaci: **Hotovo**, **Odložit o 1 h** (délka je v Nastavení: 15 min, 30 min, 1 h, 2 h), **Zítra**. Akce upraví řádek v souboru stejnými funkcemi `TasksKit` jako ⌘Enter a změna se synchronizuje:
  - **Hotovo:** `[x]` a `done:` s dneškem; opakovaný úkol dostane další výskyt (viz Opakování).
  - **Odložit:** termín se posune na teď + délka odložení (datum i čas, po půlnoci i datum). U opakovaného úkolu se tím posune jen tento výskyt, další se počítají od nového termínu.
  - **Zítra:** datum termínu je zítřejší den v pásmu zařízení, čas se nemění (úkol bez času zůstane bez času).
  - Úkol se hledá podle řádku z notifikace. Když se poznámka mezitím změnila, vezme se jediný otevřený úkol s přesně stejným řádkem; jinak se nic nezmění (nikdy se nesáhne na jiný úkol). Index slouží jen k nalezení poznámky a řádku (přesun, přejmenování); řádek úkolu se porovnává s tím z notifikace, takže upravený úkol akce nezmění. Neuložený text v editoru se před akcí zapíše do souboru; nejde-li zapsat (nevyřešený konflikt), soubor se nezmění. Úkol v zamčené poznámce akce nemění. Když akce nic nezmění (úkol už není na místě, úkol je v zamčené poznámce, poznámka má neuložené změny, které nejdou zapsat, soubor se opakovaně mění, poznámka se právě zamyká nebo zápis selže), `TaskNotificationService` si důvod (lokalizovaný text) uloží do fronty `actionFailures` podle vaultu. Akce běží na pozadí, takže selhání zůstane, dokud ho uživatel nepotvrdí: další akce, ani úspěšná, ho nesmaže. Okno vaultu ukáže nejstarší čekající selhání svého vaultu v upozornění „Úkol se nezměnil“ (po OK další); je-li vault otevřený ve více oknech, ukáže ho jen to, které se k němu připojilo první (`failureToShow(in:)`). Zavře-li se poslední okno vaultu, jeho čekající selhání se zahodí a nezobrazí se později.
  - Zápis mění jen bajty řádku úkolu: poznámka se čte i s BOM (`Vault.readNoteKeepingBOM`), BOM, konce řádků a koncový řádek zůstávají a soubor se nahradí podmíněně (`Vault.replaceNote(_:at:ifUnchangedFrom:)`, 01). Změní-li se poznámka mezi čtením a zápisem, akce ji načte znovu a zkusí to znovu (nejvýš 4×); jinak ohlásí chybu a nic nepřepíše.
  - Klik na notifikaci otevře poznámku na řádku úkolu (podle ID úkolu v indexu, takže najde i přejmenovanou nebo přesunutou poznámku).
- Duplicitní notifikace na Macu a iPhonu: návrh je nechat obě, protože nevíme, u kterého zařízení uživatel je. Po označení hotovo na jednom zařízení se na druhém doručená notifikace po synchronizaci stáhne (`removeDeliveredNotifications`, při dalším přepočtu plánu).
- **Odznak na ikoně v Docku (Mac, #702):** ukazuje počet úkolů otevřeného vaultu, které nejsou hotové ani zrušené (ani odložené) a mají termín dnes nebo dřív, tedy počet úkolů pohledu Dnes (Po termínu + Dnes, `TaskDockBadge` v `TasksKit`; aplikace ho skládá z počtů indexu `today + overdue`, které dávají totéž). „Dnes“ je v pásmu zařízení. Při nule nebo bez otevřeného vaultu odznak zmizí. Počty obnovuje `VaultSession` po každé změně indexu, o půlnoci, po probuzení a při změně pásma či hodin; odznak je jen sleduje (`DockBadgeController`). S více okny sleduje vault okna, ve kterém uživatel byl naposledy. Odznak aplikace na macOS řídí oprávnění oznámení (přepínač „Odznak na ikoně aplikace“ v Nastavení systému › Oznámení; bez něj se přepínač ani nenabídne), proto si aplikace o ně řekne (#744): jen `[.badge]`, bez upozornění a zvuků, až když je poprvé co ukázat (počet > 0), ne při startu, a jen jednou (příznak v `UserDefaults`). Odmítnutí nebo vypnutý přepínač se respektuje a odznak se nenastavuje. Počet se nastaví přes `UNUserNotificationCenter.setBadgeCount` i `dockTile.badgeLabel`, při nule se smaže. Rozhodování je čistá funkce `DockBadgePolicy` v `TasksKit` (testovaná bez systému), systémová volání jsou v `DockBadgeController`. Pokud už aplikace o upozornění požádala dřív než o odznak, oprávnění je „určeno“, ale odznak není nabídnut; ptá se se proto na `[.badge]` i tehdy. Žádost jen o odznak nesmí zablokovat pozdější žádost o upozornění připomínek: `UserNotificationsCenter` bere stav bez povolených upozornění jako nezodpovězený. Stejný počet, v červené (aspoň jeden úkol po termínu) nebo modré barvě, ukazuje i ikona v liště menu pod stejným přepínačem ([09](09-gui.md), „Ikona v menubaru“, #930). Odznak jde vypnout přepínačem „Odznak na ikoně v Docku“ v Nastavení › Úkoly (#952, výchozí zapnuto; vypnutý odznak se smaže a aplikace o oprávnění nežádá, `DockBadgePolicy` s `enabled: false`; výjimka: je-li zapnutý odznak v liště menu a ikona je zobrazená, požádá se o oprávnění stejně, jen jednou a jen když je co ukázat, `menuBarWantsPermission`, a odznak v Docku zůstane prázdný); klíče a výchozí hodnoty jsou v `TaskBadgeSettings` (`SharedUI`). Odznak v liště menu má vlastní přepínač, viz [09](09-gui.md).
- Kritické nebo časově citlivé notifikace (`.timeSensitive`) pro `!!!` – návrh, zatím neděláme.

## Pohledy

Pevné pohledy místo dotazovacího jazyka:

| Pohled | Obsah |
| --- | --- |
| **Dnes** | otevřené a rozpracované s termínem dnes nebo dříve; seskupené Po termínu / Dnes (úkol s dnešním časem, který už nastal, je v Po termínu) |
| **Po termínu** | termín v minulosti, nebo dnes s časem, který už nastal (úkol s termínem jen s datem je „dnes“ celý den; od času platí `čas ≤ teď` na minuty v pásmu zařízení) |
| **Nadcházející** | termín v příštích 14 dnech, seskupené po dnech |
| **Rozpracované** | stav `[@]` |
| **Odložené** | stav `[~]`, s termínem i bez |
| **Bez termínu** | otevřené bez termínu (volitelně skryté) |
| **Podle priority** | otevřené a rozpracované s prioritou `!`, `!!` nebo `!!!` (s termínem i bez), úkoly bez priority v pohledu nejsou; skupiny Vysoká (`!!!`), Střední (`!!`), Nízká (`!`), prázdná se neukáže; uvnitř skupiny termín (bez termínu nakonec), cesta poznámky, řádek. Úkol, kterému se priorita odebere, z pohledu odejde, změněná priorita ho přesune do jiné skupiny. Jen na Macu |
| **Podle tagu** | výběr tagu v postranním panelu |
| **Hotové** | dokončené za posledních 7/30 dnů podle `done:` |

V postranním panelu na Macu jdou pohledy v pořadí Dnes, Podle oblasti, Podle priority, Po termínu, Rozpracované, Nadcházející, Bez termínu, Odložené, Hotové a každý má počet úkolů, které po otevření ukáže. Počty se počítají v indexu (`VaultIndex.taskCounts`): Podle oblasti = všechny otevřené a rozpracované úkoly (sjednocení otevřených pohledů), Podle priority = z nich jen úkoly s prioritou `!`, `!!` nebo `!!!`, Bez termínu = stav `[ ]` bez termínu, Odložené = stav `[~]`, Hotové = stav `[x]` s `done:` v posledních 7 dnech.

- Řazení: termín, potom priorita, potom poznámka. Filtry nad pohledem: složka, tag, priorita.
- **Upřesnění (TasksKit):**
  - Pohledy jsou čisté funkce nad kolekcí úkolů (úkol + cesta poznámky) s parametrem „dnes“ (`TaskViewContext`: přímo datum, nebo okamžik + časové pásmo, z nichž se vezme kalendářní den). Termíny se porovnávají po dnech, čas termínu jen řadí (bez času před časem téhož dne), takže přechod letního času na pohledy nemá vliv.
  - Řazení: termín (bez termínu nakonec), priorita (`!!!` první, bez priority nakonec), cesta poznámky, řádek. Pohled Hotové řadí nejdřív podle `done:` sestupně.
  - **Dnes**: seskupeno Po termínu / Dnes. **Nadcházející**: dny po dnešku až `dnes + 14` včetně, seskupeno po dnech. **Bez termínu**: jen stav `[ ]` (rozpracované jsou v pohledu Rozpracované). **Podle tagu**: otevřené a rozpracované s tímto tagem (`TagKey`: NFC, bez ohledu na velikost písmen, diakritika se zachovává, vnořený tag `a/b` je jiný tag než `a`; `#Home` a `#home` jsou tedy jeden tag; stejné porovnání má filtr Tag v pohledech, export do iCalendar a seznam tagů vlevo, takže číslo u tagu je počet úkolů pohledu).
  - **Hotové**: `done:` v posledních N kalendářních dnech včetně dneška (7 dnů = od dneška o 6 dnů zpět); `done:` po dnešku (např. po změně pásma) v pohledu zůstává. Hotový úkol bez `done:` v pohledu není.
  - Filtr `folder` platí pro složku a její podsložky (cesta od kořene vaultu, rozlišuje velikost, porovnání v NFC); filtr `priority` je přesná shoda. `include: done|cancelled` přidá do pohledu další stavy, ostatní podmínky pohledu (termín, tag) platí dál. `limit` ořízne seřazený seznam.
- Každý úkol v pohledu ukazuje odkaz na zdrojovou poznámku ve tvaru `Složka/Název` (jen bezprostředně nadřazená složka, poznámka v kořeni vaultu má jen název; `TaskNoteLink` v SharedUI, `TaskViewRow.noteLink`), vždy, ve všech pohledech a seskupeních a při každé šířce okna. Text úkolu zabere všechno místo, které zdroj nepotřebuje. Při nedostatku místa se nejdřív zkracuje začátek složky (zdroj má minimum: ikona a celý název poznámky) a až potom text úkolu; datum, priorita a štítky se zkracují jako poslední (`TaskRowWidths` v SharedUI). Tooltip a popisek pro VoiceOver mají celou cestu. Klik otevře poznámku na řádku úkolu.
- Úpravy přímo v pohledu: stav, termín (popover), priorita, text a z kontextového menu řádku i opakování (Žádné, Každý den, Každý týden, Každý měsíc, Každý rok; opakování zapsané ručně, např. `every 2 weeks`, je v nabídce navíc zatržené). Vždy se zapisuje do zdrojového souboru.
- **Dokončení v pohledu (Mac):** klik na kolečko zapíše změnu do souboru hned, ale dokončený úkol zůstane v pohledu ještě 5 sekund jako hotový, aby šel klik potvrdit a vzít zpět. **Druhý klik** na něj během té doby úkol znovu otevře a ten zůstane na svém místě; další klik ho opět dokončí. Dokončený úkol z pohledu odejde, až uplyne 5 sekund, nebo hned, když pohled ztratí pozornost (jiný pohled či poznámka, okno přejde do pozadí). Úkol s opakováním tuto výjimku nemá: odejde okamžitě a nahradí ho další výskyt. Jakákoli jiná úprava téhož úkolu (termín, priorita, text) řádek podržený po dokončení zahodí a pohled se načte podle souboru.
- **Implementace (SharedUI, Mac):** `VaultSession.editTask(inNote:line:source:change:)` je jediná cesta zápisu. Otevřená poznámka se mění v editoru (`applyTextChange`, jedna úprava s možností zpět, neuložený text zůstane a uloží se hned, aby index a pohled změnu viděly), jiná zápisem přes `ViewEditor`. Řádek se hledá podle `source`, který pohled viděl; když ho nejde najít jednoznačně, nic se nezapíše a pohled se načte znovu. Dokončení opakovaného úkolu funguje jako ⌘Enter. Změna textu (`TaskChange.setText`) mění jen text: datum, prioritu a opakování text obsahovat nesmí (změna se odmítne), `#tag` v novém textu přidá tag. Text úkolu s tokenem uprostřed (`Koupit @2026-12-24 mléko`) se v pohledu upravit nedá. Zamčené poznámky se nezobrazují a nezapisuje se do nich. Poznámka, která se právě zamyká (`Vault.lockGate`, viz [16](16-zamcene-poznamky.md)), se také nemění (změna by se smazala spolu s prostým souborem, aniž by byla v šifrované kopii): panel hlásí „Poznámka se právě zamyká, proto se nic nezapsalo.“ a načte se znovu. Stejně se chrání zápisy z pohledů (tabulka, kanban, kalendář: `ViewPanelModel.isBeingLocked`), akce z notifikace a přepis odkazů při přejmenování a přesunu (`RefactorError.noteBeingLocked`). Rozhodující kontrola je ve `Vault` při samotném zápisu (platí pro všechny cesty i všechna okna vaultu); kontroly v okně jen dřív ukážou srozumitelnou chybu. Selže-li zápis otevřené poznámky nebo poznámky zavřené po neúspěšném zápisu (plný disk, soubor jen pro čtení), změna zůstane jen v editoru a panel úkolů to hlásí (`TaskEditFailure.unavailable`), protože ukazatel uložení je při pohledu skrytý.

### Archiv a koš v přehledech (#546)

Úkoly z poznámek ve složce s rolí **Archiv** (`FolderRole.archive`, [01](01-architektura.md), včetně všech podsložek) a z koše (`.trash/`) se v přehledech úkolů neukazují ani nepočítají: v pohledech (Dnes, Podle oblasti, Podle priority, Po termínu, Rozpracované, Nadcházející, Bez termínu, Odložené, Hotové a Podle tagu), v kanbanu a kalendáři úkolů, v počtech postranního panelu a stavového řádku, v tazích úkolů, v notifikacích termínů, v exportu a v blocích `tasks`. Úkol v poznámce, která se z archivu vrátí, se v přehledech znovu objeví.

- **Jedno místo v indexu:** všechny dotazy na úkoly (`VaultIndex.tasks(_:context:)`, `taskCounts`, `taskTagCounts`, `allTasks`) berou podmínku z `VaultIndex.overviewConditions(folder:notes:)`. Další důvod vyřadit poznámku z přehledů (například vlastnost poznámky) je v ní jedna podmínka navíc, pohledy se neopravují po jednom.
- **Role se čte při každém dotazu** (z `Vault.folderRoles`, ne z uložených řádků), takže změna role Archiv (jiná složka, zrušení, přesun složky) se projeví bez restartu a bez přeindexování; okno po změně role načte pohledy a počty znovu (`VaultSession.applyFolderRoles` zvýší `indexRevision`). Index sdílený více okny téhož vaultu (jedna instance na soubor databáze v procesu) čte roli ze sdíleného úložiště rolí vaultu (`ArchiveRoleSource`, drží ho jen slabě; úložiště rolí je jedno na složku vaultu v procesu, [01](01-architektura.md#role-složek)), takže změna role v kterémkoli okně je hned vidět všude a zavření okna index nenechá u zastaralé role. Ostatní okna si přehledy načtou znovu při nejbližším čtení rolí (sledování `vault.json`, do 2 s).
- **Výslovný dotaz na archiv:** pohled nebo blok `tasks` s `folder`, který je složkou archivu nebo leží v ní, úkoly z archivu ukáže (`folder: Archiv`); `folder` mimo archiv, nebo bez `folder`, ne.
- **Nástroje agenta a MCP** (`list_tasks`) archiv ve výchozím stavu nenabízejí, stejně jako bloky `tasks`; nabídnou ho jen na dotaz s `folder` v archivu.
- **Nevyřazuje se:** úkoly jedné poznámky (`tasks(inNote:)`, pohledy nad poznámkami, panel poznámky) a hledání úkolu podle identity (`task(id:)`), protože nejde o přehled.
- **Koš:** index `.trash/` neindexuje (skenování ho ignoruje v každé hloubce, událost ze sledování také), poznámky z koše tedy nejsou ani ve vyhledávání. Podmínka přehledů koš vyřazuje i tak, kdyby v indexu z dřívějšího sestavení nějaký řádek zůstal.

### Oblasti, projekty a seskupení

Struktura vaultu se nevynucuje; seskupení funguje bez nastavení a s nastavením se zpřesní.

- **Odkazy v textu úkolu** (Mac, #518): v pohledu úkolů se wikiodkaz a Markdown odkaz ukáže svým popiskem (`[[Poznámka|alias]]` jako „alias“, `[[Poznámka#Nadpis]]` jako „Poznámka › Nadpis“, `.md` se vynechá), ne syntaxí. Odkaz, který někam vede, je barevný a klik ho otevře stejně jako ⌘-klik v poznámce; adresa (`https://…`) se otevře v prohlížeči. Odkaz, který nikam nevede, je jen jeho popisek, neklikací (`TaskTextParts` v SharedUI).
- **Seskupit podle** v pohledech úkolů: **složka nejvyšší úrovně** (funguje bez nastavení), **oblast**, **projekt**. Pohled **Úkoly → Podle oblastí** seskupí podle oblastí a uvnitř podle projektů.
- **Role složek** ([01](01-architektura.md), „Role složek“): oblastí je každá **podsložka** složky s rolí `areas`, projektem každá podsložka složky s rolí `projects`. Poznámka přímo ve složce s rolí (ne v podsložce) do žádné oblasti ani projektu nepatří. Hlubší vnoření se počítá k podsložce první úrovně (`Oblasti/Zdraví/Běh/a.md` je oblast „Zdraví“).
- **Deník:** složka s rolí `journal` (denní poznámky, [01](01-architektura.md)) není oblast ani projekt, úkoly v denních poznámkách jsou tedy bez oblasti a projektu, pokud je nenesou ve vlastnostech (`task_area`). Role `journal` na seskupení úkolů nic nemění. Při „Nepoužívat“ se denní poznámky nezakládají, úkoly v existujících souborech zůstávají a zobrazují se jako dřív.
- **Vlastnost `task_area`** ve frontmatteru poznámky přiřadí poznámku (a všechny její úkoly) k oblasti nezávisle na složce a **má přednost před složkou**. Hodnota je název oblasti (text; prázdná hodnota, seznam a jiné typy se ignorují). Název se porovnává s názvy podsložek oblastí bez ohledu na velikost písmen a NFC; při shodě se použije název složky. Neexistující oblast (překlep, složka zatím není) se **nezahodí**: úkoly se seskupí pod zapsaným názvem a skupina je označená jako „bez složky“, aby šlo překlep opravit.
- **Vlastnost `task_scope: local`** (#548) ve frontmatteru poznámky vyřadí její úkoly ze všech přehledů (kontrolní seznam jen pro poznámku, například týdenní revize vaultu). Hodnota `local` se porovnává bez ohledu na velikost písmen a bez okolních mezer; jiná hodnota, chybějící vlastnost i jiný typ než text (seznam, číslo) se ignorují a platí běžné chování. V poznámce samotné úkoly fungují normálně (zvýraznění v editoru, kroužky v náhledu, odškrtnutí, ⌘Enter, `tasks(inNote:)`). Mimo přehledy jsou počty v postranním panelu a ve stavovém řádku, všechny pohledy včetně Kanbanu a kalendáře, tagy úkolů, notifikace termínů, bloky `tasks` v jiných poznámkách a nástroje agenta a MCP. Příznak se ukládá s poznámkou v indexu (`notes.local_tasks`, `contentVersion` 12) a bere se ze stejné společné podmínky přehledů `VaultIndex.overviewConditions` jako archiv a koš; po změně nebo odebrání vlastnosti se projeví po přeindexování poznámky, bez restartu. Na rozdíl od archivu nemá výslovný dotaz (`folder`) jak lokální úkoly zobrazit.
- **Role složky „Úkoly jen v poznámkách“** (#577, `localTaskFolders` ve `vault.json`, [01](01-architektura.md), „Role složek“) dělá totéž pro celou složku: všechny poznámky v ní a v podsložkách se chovají, jako by měly `task_scope: local`. Složek s rolí může být libovolně mnoho. Index ji čte stejnou podmínkou `VaultIndex.overviewConditions` jako archiv (cesta se testuje na podstrom složky; `VaultIndex` dostává seznam složek z `Vault.folderRoles` při každém dotazu), takže se změna role, přejmenování i přesun složky projeví hned bez restartu a bez přeindexování. V poznámkách úkoly fungují dál. Výslovný dotaz `folder` na složku s rolí nevrátí nic (na rozdíl od archivu).
- **Projekt** se bere jen ze složky (role `projects`); samostatná vlastnost pro projekt zatím není. Oblast úkolu v projektu tedy určí `task_area`, nebo složka, pokud projekt leží i v oblasti.
- **Pořadí a prázdné skupiny:** skupiny jsou podle názvu (bez ohledu na velikost písmen, NFC), skupina „Bez oblasti“ (resp. „Bez projektu“, „Mimo složky“ pro poznámky v kořeni) je vždy poslední. Prázdné skupiny se netvoří, pořadí úkolů ve skupině je pořadí pohledu. Texty skupin jdou přes lokalizaci rozhraní.
- **Implementace (TasksKit):** `TaskAreaResolver` (čisté funkce, žádné I/O) dostane složky rolí `areas` a `projects` a názvy existujících oblastí (`Vault.subfolderNames(of:)`). `placement(ofNote:taskArea:)` určí oblast, projekt a složku nejvyšší úrovně poznámky, `group(_:by:projectsWithinAreas:taskArea:)` seskupí úkoly (`TaskGrouping`: `.topLevelFolder`, `.area`, `.project`) a vrátí `TaskBucket` (klíč, úkoly, podskupiny podle projektu, příznak „oblast má složku“). `task_area` poznámky se předává closure. Názvy oblastí, které se liší jen velikostí písmen, tvoří jednu skupinu (platí první zápis).

### Blok `tasks` v poznámce

````markdown
```tasks
view: today
```

```tasks
view: tag
tag: kolo
folder: Projects
include: done
```
````

- `view`: `today`, `overdue`, `upcoming`, `in-progress`, `no-date`, `tag`, `done`.
- Volitelně `folder`, `tag`, `priority`, `include: done|cancelled`, `limit`.
- Úkoly z archivu a z koše blok neukáže, pokud `folder` nemíří do archivu (viz „Archiv a koš v přehledech“). Úkoly z poznámek s `task_scope: local` a ze složek s rolí „Úkoly jen v poznámkách“ neukáže nikdy.
- Je to omezená sada klíčů, ne jazyk. Neznámý klíč = chyba zobrazená v náhledu.
- **Upřesnění (TasksKit):** řádky `klíč: hodnota`, prázdné řádky se přeskakují, konce řádků `\n`, `\r\n` i `\r`. Klíče jsou jen malými písmeny a každý nejvýš jednou. Chyba (neznámý klíč, opakovaný klíč, prázdná nebo neplatná hodnota, řádek bez `:`, chybějící `view`, `view: tag` bez `tag`) nese řádek a sloupec, parsování končí první chybou. `priority` je `!`, `!!`, `!!!` (nebo `low`, `medium`, `high`, `1`–`3`), `include` je `done`, `cancelled` nebo obojí po čárce, `limit` je kladné celé číslo, `tag` s `#` nebo bez. Blok je ohraničený plotem z aspoň tří zpětných apostrofů nebo vlnovek (odsazení nejvýš 3 mezery) s info řetězcem přesně `tasks`; zavírací plot je stejného znaku a aspoň stejně dlouhý, takže ukázkový blok uvnitř delšího plotu se nehledá. Nezavřený blok trvá do konce poznámky. Ploty uvnitř citací, položek seznamu a komentářů `%% %%` zatím nejsou podporované (převezme MarkdownKit).
- V editoru zůstává jako text, v náhledu interaktivní seznam.
- **Implementace (PreviewKit, SharedUI):** `VaultSession.taskBlockViews(in:)` vyhodnotí každý blok nad indexem stejnou funkcí jako pohledy v panelu a výsledek předá náhledu pod klíčem bloku (neprázdné řádky bez odsazení, spojené `\n`). Řádek úkolu ukazuje termín (po termínu červeně), prioritu, opakování, počet podúkolů a odkaz na poznámku; seskupení Po termínu / Dnes / dny podle pohledu. Neplatný dotaz ukáže v bloku chybu. Kroužek úkolu v bloku změní stav ve zdrojové poznámce (`VaultSession.toggleTask(inNote:line:source:)`, stejně jako klik v poznámce včetně opakování); otevřená poznámka se mění v editoru, jiná zápisem přes `ViewEditor`. Změna na zastaralém řádku (poznámka se mezitím změnila a řádek nejde najít jednoznačně) se odmítne. Blok se v exportu HTML/PDF zatím nevykresluje (zůstane zástupný text).

## Rychlé zadání úkolu (Mac)

Okno **Přidat úkol…** z menu ikony v menubaru (`QuickTaskView`, `CaptureDesk.size(for:)`) je kompaktní: jeden řádek textu a pod ním řádek čipů, výška podle obsahu. Po otevření je fokus v poli.

- **Čipy** Termín (popover jako u úkolu v pohledu, `DuePopover`: rychlé volby, kalendář, odebrání), Priorita (Žádná, `!`, `!!`, `!!!`), Opakování (předvolby `TaskRecurrence.presets`) a Tagy (přidat, odebrat). Všechny ovládací prvky pod polem (čipy a volba cíle) jsou stejné čipy: ikona 12 pt, písmo a výška 24 pt jako ostatní malá tlačítka, menu bez systémového vzhledu odkazu (`.menuStyle(.button)` s `.plain`). Datum v čipu je ve formátu podle jazyka a regionu (`pá 20. 12.`, `Fri, 12/20`; `QuickTaskFormat.dueLabel`).
- **Tokeny v textu:** `@2026-12-20`, `!!`, `every week`, `#tag` čte gramatika výše (`QuickTaskDraft` nad `TaskItem`, žádný vlastní parser) a čipy je hned ukážou. Čip zapíše token na konec řádku nebo ho nahradí; zbytek textu se nemění. Řádek jen z tokenů (bez vlastního textu) se nepřidá.
- **Přirozený termín:** výraz napsaný do textu čte `NaturalDue` (TasksKit, čistá funkce nad textem, dnešním dnem a jazykem aplikace). Každý jazyk je jedna tabulka (`NaturalDue.tables`: cs, en; jazyk bez tabulky použije angličtinu, další jazyk = další tabulka). Rozpozná dnes/today, zítra/tomorrow, pozítří, příští týden/next week, za týden/in a week, dny v týdnu (nejbližší následující, tedy ne dnešek; `v pátek`, `on friday`), `za N dní|týdnů` / `in N days|weeks` a datum ve formátu locale (`20. 12.`, `12/20`, volitelně s rokem; prošlé datum bez roku patří do příštího roku, `1.5` datum není). Slovo před výrazem (`v`, `ve`, `na` / `on`) se nahradí spolu s ním. Nečte se uvnitř `#tagu`, `@tokenu`, kódu a odkazu, a když řádek už má `@datum`, nic se nemění. Čip termínu ukáže, co aplikace pochopila (tooltip „Rozpoznáno z textu“); při přidání se první výraz nahradí tokenem `@YYYY-MM-DD` (`QuickTaskDraft.resolvingNaturalDue`), volba v čipu ho nahradí také.
- **Tagy z vaultu:** po `#` na konci řádku se pod polem nabídnou tagy vaultu začínající napsaným (bez ohledu na velikost a diakritiku, nejpoužívanější první; bez tagů, které řádek už má; `TagCompletion`). Klik nebo Tab doplní první nabídku jako `#tag ` (Tab ji doplní, jen když nabídka je).
- **Kam úkol přijde:** Dnešní poznámka (výchozí; bez denních poznámek Inbox), Inbox (`Tasks.md`) nebo Poslední poznámka (poznámka otevřená ve vaultu, bez ní dnešní). Volba se pamatuje (`QuickTaskTarget`). Vault je jako u rychlé poznámky. Zápis jde stejnou cestou jako dřív (zámky, otevřená poznámka v editoru).
- **Klávesy:** Return úkol přidá a okno krátce po potvrzení „Přidáno do: …“ zavře a poznámku, do které úkol šel (Inbox, dnešní, poslední), otevře v aplikaci: v aktivním okně jejího vaultu (záložka se otevře nebo přepne, seznam Po termínu ji nezakryje), jinak v okně, které vault otevře (`QuickTaskKey.opensNote`), ⌘Return úkol přidá a nechá okno otevřené s prázdným polem a nic neotevírá, Esc okno zavře.

## Výběr data a času v editoru

**Jedna sdílená komponenta (Mac):** `DatePickerPanel` z `EditorKit` je výběr data jak v editoru (po `@` a po kliku na datum, volba „Vložit“), tak v popoveru chipu termínu úkolu v pohledech (`DuePopover`, tlačítka „Odebrat datum“, „Zrušit“, „Nastavit“). Panel je tak široký jako kalendář (248 pt), rychlé volby jsou v mřížce 2×2, kalendář má víkendy stejné jako ostatní dny (tlumené jsou jen dny jiných měsíců), dnešek je barevné číslo bez rámečku, vybraný den plný zaoblený čtverec v akcentu, dole formulář se sloupcem popisků (Čas, Opakování) a prvky stejné výšky v jednom stylu (`AppButtonStyle` z `ThemeKit`, stejný jako filtry pohledů úkolů). Pozadí je plné v barvě chrome, bez průsvitných materiálů.

- Po napsání `@` se otevře popover (Mac vlastní mřížka měsíce přes celou šířku + pole času, iOS `UIDatePicker` inline v listu nad klávesnicí).
- Rychlé volby: **Dnes**, **Zítra**, **Za týden**, **Příští pondělí** (kompaktní řada nad kalendářem); **Bez času** je odkaz u pole času, dole **Zrušit** a **Vložit**.
- Psaní pokračuje i bez popoveru: `@zítra`, `@po` se po potvrzení převede na datum (návrh, česky i anglicky).
- Klik na existující `@datum` (chip) otevře popover s předvyplněnou hodnotou a přepíše text.
- Ve stejném duchu našeptávání pro `every …` a `#tag`.
- **Upřesnění (EditorKit, Mac):**
  - Popover se otevře po napsání `@` na začátku slova (za mezerou, tabulátorem nebo na začátku řádku; za `(` ne, parser tam termín nebere), dokud napsané slovo může ještě být datem (`@zít`, `@2026-1`). `@petrovi` a e-mail popover nemají. Napsané slovo posouvá datum v popoveru (`@zítra` = zítřek); den týdne je nejbližší následující (`@po` v pondělí je za týden).
  - Klik na existující `@datum` (i s časem) otevře popover s jeho hodnotou, časem a opakováním úkolu; pouhý pohyb kurzoru ho neotevírá.
  - Rychlé volby: Dnes, Zítra, Za týden, Příští pondělí vloží datum hned (čas a opakování z popoveru zůstanou), Bez času vymaže čas, Zrušit zavře popover. Klik na den v mřížce den jen vybere, vloží ho **Vložit** nebo Enter. Mřížka měsíce (`MonthGrid`) má vždy šest týdnů, dnešek je orámovaný, vybraný den vyplněný akcentem, víkendy a dny okolních měsíců tlumeně. Nápověda zkratek je jen tooltip tlačítka Zrušit. Čas se píše podle locale (`TaskTime.parse(localized:locale:)`): `9`, `9:30`, `09:30`, `0930`, `9.30` a při 12hodinovém zápisu i `3:05 PM`; pole ho ukazuje v locale uživatele (`15:05`, `3:05 PM`; `TaskTime.formatted(locale:)`) a do poznámky se zapíše vždy `HH:MM`; neplatný čas vložení zablokuje. Dny v mřížce čte VoiceOver celým lokalizovaným datem (`TaskDate.fullText(locale:)`), ne ISO řetězcem.
  - Opakování (jen na řádku úkolu): žádné, každý den, týden, měsíc, rok a současné opakování úkolu, pokud je jiné. Zapíše se za text úkolu před blokové ID jako `every week` (`TaskItem.setRecurrence`), existující se přepíše nebo odstraní.
  - Vložený text vždy odpovídá gramatice výše (test načte výsledek přes `TaskItem.parse`). Celá úprava včetně opakování je jedna změna textu, tedy jeden krok ⌘Z (po něm zůstane napsané `@`).
  - Popover je podview textového pohledu (jako seznam návrhů), ne `NSPopover`: pohybuje se s textem, nechává fokus v editoru, takže klávesy zpracuje editor, a je vidět na snímku okna. iOS zatím nemá popover ani seznam, jen sdílenou logiku.

## Export do Připomínek a Kalendáře (volitelné)

Synchronizace je **jednosměrná z Note62** a zdrojem pravdy zůstává Markdown.

- Zapíná se v nastavení vaultu, oprávnění přes EventKit: `requestFullAccessToReminders` a `requestFullAccessToEvents`. Přístup jen pro zápis (`requestWriteOnlyAccessToEvents`) nestačí – nedovolí číst ani události, které aplikace sama vytvořila, ani pracovat s vlastním kalendářem „Note62“, takže by nešlo měnit termíny a mazat dokončené úkoly. Aplikace při žádosti vysvětlí, proč plný přístup potřebuje, a čte jen kalendář „Note62“.
- **Připomínky:** úkoly s termínem (volitelně jen s tagem nebo ze složky) se zapisují do seznamu „Note62“. Termín, čas, priorita a odkaz `note62://open?…` zpět do poznámky (ve tvaru s `id` vaultu, #1008, aby fungoval i na Macu, kde se vault jmenuje jinak) (do vlastnosti `url` připomínky, pokud ji EventKit pro seznam umí, jinak do poznámky). Odkaz aplikace pro Mac otevře ([10 – URL schéma](10-integrace.md#url-schéma-a-handoff)). Export do EventKit zatím v aplikaci není; stejný odkaz je v odebíraném kalendáři z `note62d` (vlastnost `URL` v `VEVENT` i `VTODO`, viz [13 – iCal](13-headless.md)).
- **Kalendář:** jen úkoly s časem jako 15minutové události v kalendáři „Note62“ (návrh). Hodí se pro přehled dne v kalendáři.
- Odškrtnutí v Připomínkách se **zpětně propíše** do Markdownu (EventKit oznámí změnu, aplikace najde úkol podle uloženého ID). Je to jediný zpětný směr, ostatní změny v Připomínkách se při další synchronizaci přepíšou (návrh, otevřená otázka).
- Mapování úkol ↔ připomínka přes identitu úkolu (viz níže). Při velkých úpravách poznámky může identita selhat – proto jen jednosměrně.
- Export běží jen na jednom zařízení, které si uživatel zvolí (jinak by Mac i iPhone vytvářely duplicitní připomínky, protože se Připomínky synchronizují přes iCloud samy).

**Po termínu a čas.** Jedna funkce `TaskViewContext.isOverdue` rozhoduje v pohledech, počtech v postranním panelu, blocích `tasks` v náhledu (chip má `data-date` a `data-time`, stránka dostává od Swiftu den i minutu) i v chipu `@datum` v editoru. Sezení se probudí v nejbližší minutě, kdy nějaký dnešní úkol s časem přejde po termínu (a o půlnoci), a pohledy a počty vyhodnotí znovu; editor překresluje chipy každou minutu. Odložení při opakované hodině při změně na zimní čas (02:30 dvakrát) posune termín za ni, aby upozornění nezaniklo.
