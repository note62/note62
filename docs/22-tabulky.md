# 22 – Tabulky: pokyny a CSV

Návrh rozšíření Markdown tabulek: skryté pokyny v HTML komentáři (typy a formáty sloupců, řazení, souhrnný řádek) a tabulky ze souborů CSV ve vaultu. Celý návrh je níže, na konci je rozdělení na dílčí issues.

**Stav: ve vývoji, dílčí issues v #570.**

Obyčejná Markdown tabulka (GFM s rozšířeními z [02](02-format.md#tabulky)) dostane skryté pokyny: typ a formát sloupců, řazení a souhrnný řádek. Data tabulky mohou být i v souboru CSV ve vaultu. Pokyny jsou v HTML komentáři, takže je jiné aplikace (GitHub, VS Code, Obsidian) neukážou a tabulku vykreslí jako obvykle, jen bez formátování, řazení a součtů.

Vše se děje jen v náhledu. Soubor se nemění: řazení nepřeskládá řádky, součty se nezapíšou. V náhledu se nic neupravuje; jedinou výjimkou v celém náhledu zůstávají zaškrtávátka úkolů ([07](07-ukoly.md)).

**Zásada: blbuvzdornost.** Chybný pokyn nikdy nerozbije tabulku ani ostatní pokyny. Co nejde použít, se vynechá (souhrn, který pro typ sloupce nedává smysl, se nespočítá; neznámá položka se přeskočí) a zbytek platí. Drobné chyby ukazuje jen editor u řádku pokynu ([Editor](#editor)). Když nesedí něco podstatného, ukáže náhled nad tabulkou nenápadné varování, jako u chybného diagramu (PlantUML): víc řádků pokynů, než má tabulka sloupců, chybějící nebo nečitelný soubor CSV. Tabulka se i pak vykreslí.

## Zápis

Komentář `<!-- table` stojí **těsně nad tabulkou** (bez prázdného řádku mezi). Každý další řádek komentáře patří jednomu sloupci, v pořadí sloupců zleva. Komentář končí řádkem `-->`.

```markdown
<!-- table
-
date
number(0), avg
money(CZK), sum, sort 1:desc
bool
-->
| Název | Datum      | Počet | Cena   | Hotovo |
|-------|------------|------:|--------|--------|
| Šroub | 2026-12-01 | 12    | 1234.5 | y      |
| Matka | 2026-11-20 | 40    | 310    | n      |
```

- `-` znamená sloupec bez pokynů. Prázdný řádek se nepoužívá: snadno se ztratí nebo přidá a všechno pod ním by se posunulo.
- Řádky `-` na konci komentáře se smějí vynechat: méně řádků než sloupců je v pořádku.
- Řádky navíc (víc řádků, než má tabulka sloupců) se nepoužijí; editor je označí a náhled ukáže varování (pokyny se nejspíš posunuly proti sloupcům).
- Řádek je výčet položek oddělených čárkou, na pořadí nezáleží: typ, řazení, souhrn. Velikost písmen nerozhoduje. Neznámá položka se přeskočí; je-li některá položka uvedena víckrát, platí první.
- Komentář, který nestojí těsně nad tabulkou ani nad vloženým CSV, je obyčejný komentář a nic nedělá.
- Počet sloupců určuje oddělovací řádek tabulky (spojené buňky `||` a `^^` počet sloupců nemění).

**Zarovnání** se nepíše do pokynů, patří do oddělovacího řádku GFM (`:---` vlevo, `:---:` na střed, `---:` vpravo), který funguje i mimo Note62. Sloupec typu `number`, `money` a `percent` bez vlastního zarovnání se zarovná vpravo. Záhlaví se zarovná vždy stejně jako buňky svého sloupce: sloupec bez zarovnání a bez typu má buňky i záhlaví vlevo (na začátek řádku), ne na střed jako výchozí styl prohlížeče pro `<th>`.

## Typy a formáty

Typ sloupce určují jen pokyny. **Z obsahu buněk se nic neodvozuje**: sloupec bez typu je text a ukáže se přesně tak, jak je napsaný (roky, čísla objednávek, kódy).

Hodnoty v souboru jsou ve strojovém tvaru, nezávisle na jazyce: čísla s desetinnou tečkou, bez oddělovače tisíců, se znaménkem `-`; data podle ISO. Zobrazení řídí locale uživatele (`labels.locale`, stejně jako termíny úkolů, [04](04-nahled.md)): desetinná čárka či tečka, oddělovač tisíců, znaménko, poloha měny, 12/24 h.

| Typ | Zápis v buňce | Zobrazení (cs) |
| --- | --- | --- |
| `number` | `1234.5` | „1 234,5“, desetinná místa jako v souboru |
| `number(n)` | `1234.5` | `number(2)` → „1 234,50“ (zaokrouhlí) |
| `number(raw)` | `2026` | „2026“ beze změny; řadí a počítá se jako číslo |
| `money(KÓD)` | `1234.5` | `money(CZK)` → „1 234,50 Kč“; desetinná místa podle měny (ISO 4217) |
| `money(KÓD, n)` | `1234.5` | `money(CZK, 0)` → „1 235 Kč“ |
| `percent`, `percent(n)` | `15` nebo `15%` | „15 %“; v buňce je počet procent, ne zlomek |
| `date` | `2026-12-01`, `2026-12-01 09:30`, `2026-12-01T09:30` | datum, nebo datum a čas, podle locale; pásmo za časem se ignoruje (jako v [18](18-pohledy.md)) |
| `bool` | ano: `1`, `t`, `y`, `yes`, `true`; ne: `0`, `f`, `n`, `no`, `false`, `-`, prázdná buňka | zaškrtávátko, jen zobrazení (klik nic nezapíše) |

Hodnoty `bool` nerozlišují velikost písmen. Cokoli jiného ve sloupci `bool` je „ne“ (nezaškrtnuto) a nečitelná hodnota se u `bool` neoznačuje. Názvy typů `number`, `date` a `bool` odpovídají typům sloupců v pohledech ([18](18-pohledy.md)). Neznámý typ nebo chybný parametr (`money(KČ)`, `number(x)`) se přeskočí a sloupec je text.

**Hodnota, kterou nejde přečíst** podle typu sloupce (`12 ks`, `1,5` v číselném sloupci, `31. 12.` v datu), se ukáže tak, jak je napsaná, s nenápadným označením (tečkované podtržení, popisek s důvodem). Do souhrnu se nepočítá a při řazení jde za čitelné hodnoty. Prázdná buňka je prázdná hodnota, ne chyba.

Obsah buňky se nejdřív vykreslí jako Markdown (odkazy, zvýraznění zůstanou); typ se čte z textu buňky bez formátování. Buňka, která je odkazem nebo obsahuje víc než hodnotu, je nečitelná hodnota.

## Šířka sloupců

**Oddělovací řádek přestane určovat šířku sloupců.** Dosud (do #731) náhled bral poměr z počtu pomlček (`|---|------|` = 1 : 2, #556, `Web/src/plugins/tablewidths.js`, [02](02-format.md#tabulky)). Kdo pomlčky v editoru používá jen k vizuálnímu zarovnání zdroje (příkaz „Zarovnat tabulku“ je dělá tak dlouhé jako obsah), dostane jako vedlejší efekt nechtěné šířky v náhledu a exportu. Rozhodnutí vlastníka (16. 12. 2026): pomlčky šířku neovlivňují, tabulka má automatické rozložení podle obsahu.

Šířka se nově zadává **položkou v pokynech** sloupce:
- `width(n)`: doporučený **podíl** sloupce, `width(1)` a `width(2)` = 1 : 2 (stejně jako dosud z pomlček). Sloupce bez `width` dostanou podíl 1, pokud má `width` aspoň jeden sloupec; když ho nemá žádný, rozložení je automatické.
- Chování v náhledu jako dnes: `<colgroup>` s procenty, tabulka vyplní šířku textu, v úzkém okně se sloupce zmenší ve stejném poměru a obsah se zalamuje. Platí i pro export do HTML a PDF a pro vložené CSV.
- `width` jde kombinovat s ostatními položkami (`money(CZK), sum, width(2)`), na pořadí nezáleží. Neplatná hodnota (`width(0)`, `width(x)`) se přeskočí a editor ji označí.

```markdown
<!-- table
width(3)
date, width(1)
-->
| Název | Datum |
|---|---|
```

**Pořadí prací:** zrušení vlivu pomlček nemusí čekat na celé #570. Šířka přes komentář ale potřebuje blokový komentář `<!-- -->` v `MarkdownKit` (bod 1 rozdělení). Návrh: zrušení vlivu pomlček a `width(n)` udělat spolu jako jedno dílčí issue hned po bodu 1, aby mezitím nevznikla doba, kdy šířky nejdou nastavit vůbec. Upravit [02](02-format.md#tabulky) (odstavec „Šířka sloupců“).

**Provedení (#732).** Plugin `Web/src/plugins/tabletypes.js` čte řádky pokynů z tokenu komentáře těsně nad tabulkou a při vykreslení hodnotu v buňce přečte do strojového tvaru (`data-n62-type`, `data-n62-value`, `data-n62-digits`, `data-n62-currency`, `data-n62-time`). Text buňky zůstane, jak je napsaný; do podoby podle locale ho přepíše `hydrate.js` (`labels.locale`, `labels.hourCycle`) stejně jako data úkolů. Nečitelná hodnota dostane třídu `n62-unreadable` a popisek s důvodem (`table.unreadable.*`). `bool` se kreslí hned jako prázdný nebo zaškrtnutý čtvereček (`n62-bool`, jen zobrazení). Tabulka se spojením řádků (`^^`) se zatím netypuje (sloupce by se posunuly), limit 1 000 řádků a 100 sloupců platí i pro ni. Upozornění (víc řádků pokynů než sloupců, zkrácená tabulka) jsou prázdné odstavce `n62-table-notice`, text jim dá stránka z lokalizace (`table.noticeExtra`, `table.noticeLimit`). Počet sloupců je počet buněk prvního řádku tabulky.

## Řazení

`sort n:asc` nebo `sort n:desc`, kde `n` je **priorita** (1 = řadí se nejdřív, při shodě podle sloupce s 2 atd.). Rozhoduje pořadí čísel, mezera v číslování (1, 3) nevadí. Dva sloupce se stejnou prioritou: první zleva má přednost. `sort n` bez směru je `asc`.

- Text se řadí podle locale (`Intl.Collator`, bez ohledu na velikost písmen), čísla, měny, procenta a data podle hodnoty, `bool` ne před ano.
- Prázdné a nečitelné hodnoty jdou vždy na konec, bez ohledu na směr.
- Řazení je stabilní: při úplné shodě zůstane pořadí ze souboru.
- Tabulka se spojenými buňkami přes řádky (`^^`) se neřadí (řádky k sobě patří).

**Provedení (#733).** Řazení a souhrn dělá `Web/src/plugins/tablecalc.js` v `tabletypes.js` po přečtení hodnot, **před** limitem řádků: řadí se a počítá ze všech řádků. Text se řadí přes `Intl.Collator` s citlivostí na diakritiku, ne na velikost písmen (locale prohlížeče stránky); čísla se porovnávají a sčítají jako desetinný text přes `BigInt` (`0.1 + 0.2` je `0.3`), takže součet nemá chybu zaokrouhlení. Řádky tabulky s `^^` se neřadí a nemají souhrn. Pokyny `sort` a souhrn mají jen sloupce do limitu 100.

## Souhrnný řádek

Souhrn sloupce: `sum`, `avg`, `count`, `min`, `max`. Je-li v tabulce aspoň jeden použitelný, vznikne pod tabulkou řádek souhrnu (`<tfoot>`), vizuálně oddělený.

- `sum`, `avg` jen pro `number`, `money`, `percent`; `min`, `max` i pro `date`; `count` pro jakýkoli sloupec. Jiná kombinace (`sum` u data, `avg` u textu) se nespočítá a buňka souhrnu zůstane prázdná.
- Počítá se jen z čitelných hodnot; `count` počítá neprázdné buňky.
- Výsledek má formát sloupce (`avg` u `number(0)` je zaokrouhlený na celé číslo); `count` je celé číslo podle locale.
- V buňce souhrnu je u hodnoty malý popisek funkce (součet, průměr, počet, minimum, maximum) přes lokalizaci (`table.summary.*`).
- `avg` má aspoň dvě desetinná místa (u sloupce s `number(n)` či `money(KÓD, n)` podle `n`); `sum` je 0 i bez čitelné hodnoty, `avg`, `min`, `max` bez čitelné hodnoty nechají buňku prázdnou. `count` sloupce `bool` počítá neprázdné buňky, ne zaškrtnuté. Prázdná buňka `bool` se při řazení řadí na konec, jako každá prázdná hodnota.
- Souhrn a řazení pracují se všemi řádky, i s těmi, které se kvůli limitu nezobrazí.

## Limit velikosti

Náhled ukáže nejvýš **1 000 řádků a 100 sloupců** (po seřazení); pod tabulkou řekne, kolik řádků a sloupců je celkem. Platí pro tabulku v textu i z CSV. Sloupce nad limit nemají pokyny ani souhrn.

## Data ze souboru CSV

Tabulka ze souboru CSV se do poznámky **vloží** stejně jako diagram ze souboru ([05](05-prilohy.md#soubory-diagramů)): `![[data/prodeje.csv]]` nebo `![](data/prodeje.csv)`. Komentář s pokyny může stát těsně nad vložením:

```markdown
<!-- table decimal: ,
-
date
number(0), avg
money(CZK), sum, sort 1:desc
-->
![[data/prodeje.csv]]
```

- Vložení funguje i bez komentáře (pak platí pokyny ze souboru, viz níže, a bez nich jsou všechny sloupce text). Řádky pokynů platí stejně jako u tabulky v textu; záhlaví je první řádek CSV.
- Vložení je obyčejný odkaz na přílohu: index ho zná (CSV má zpětný odkaz na poznámku), přejmenování a přesun souboru ho přepíšou, chybějící soubor je nenalezené vložení. Žádná výjimka pro odkazy v komentářích není potřeba.
- Mimo Note62 je vidět vložení: GitHub ukáže `![[…]]` jako text a `![](…)` jako nenačtený obrázek s odkazem; pokyny zůstanou skryté.
- **Jen ke čtení.** Klik na tabulku (mimo odkaz v buňce) otevře CSV v editoru Note62 (viz níže). Po změně souboru se náhled překreslí, jako u vložených diagramů.
- **Formát CSV:** RFC 4180 (uvozovky, `""` uvnitř hodnoty, nový řádek v uvozovkách), kódování UTF-8 jako všude v aplikaci (BOM se přeskočí). Oddělovač (`,`, `;`, tabulátor) se pozná z prvního řádku (mimo uvozovky). Řádek s menším počtem hodnot než záhlaví se doplní prázdnými hodnotami, nadbytečné hodnoty se zahodí.
- **`decimal: ,`** v hlavičce komentáře je deklarace pro celý soubor (český Excel ukládá `1234,5` a oddělovač `;`). Platí jen pro sloupce typu `number`, `money`, `percent`; oddělovač tisíců se ani pak nepřijímá. Bez deklarace platí tečka. U tabulky v textu se `decimal` nepoužije.
- **Odkud data:** soubor čte Swift (`PreviewKit`, stejná pravidla přístupu jako vložené soubory) a posílá ho stránce v prostředí náhledu podobně jako `diagramIncludes`; stránka nic nečte sama.

**Stav:** hotové na Macu (část 6). Host (`PreviewHost`) přečte soubory CSV, které poznámka vkládá (`![[…csv]]` i `![](…csv)`, stejná pravidla přístupu a limit velikosti jako u souborů diagramů, chráněný soubor jen v odemčené relaci), a stránce je předá jako text poznámky na cestě `<soubor>.n62csv.md` (tabulka z `VaultKit.CSVFile`) v `embeddedNotes`. Stránka vložení vykreslí jako vloženou poznámku, takže tabulku kreslí stejný kód jako tabulku v poznámce; komentář `<!-- table` těsně nad vložením (bez prázdného řádku) se přidá před tabulku a platí jako pokyny. `decimal: ,` se čte jen u CSV a jen pro sloupce `number`, `money` a `percent` (čárka je desetinný oddělovač, tečka ani oddělovač tisíců se nepřijímá). Klik na tabulku (mimo odkaz v buňce a mimo výběr textu) otevře soubor; po změně souboru se náhled překreslí (`diagramRevision`). Chybějící nebo příliš velký soubor je nenalezené vložení.

## Pokyny v souboru CSV

Pokyny mohou být i přímo v CSV, na začátku souboru před záhlavím. Hodí se pro CSV psané a udržované ručně (třeba v editoru Note62): soubor má pak plný náhled i sám o sobě a každé vložení ho bez dalšího ukáže stejně.

```csv
# table decimal: ,
# -
# date
# money(CZK), sum, sort 1:desc
Název;Datum;Cena
Šroub;2026-12-01;1234,5
```

- Tvar je stejný jako komentář v poznámce, jen každý řádek začíná `# ` (mezera za `#` je volitelná) a konec se nepíše: pokyny končí prvním řádkem, který nezačíná `#`, a ten je záhlaví.
- Pokyny se poznají **jen tehdy, když první řádek souboru je `# table`** (volitelně s `decimal: ,`). Soubor, který začíná jinak, nemá pokyny, i když jeho záhlaví začíná `#` (`#,Název`). Řádek dat, který začíná `#`, se tak nikdy nesplete s pokynem.
- Řádky pokynů nejsou data: nepočítají se do řádků tabulky ani do limitu a oddělovač se pozná až ze záhlaví.
- **Pozor na Excel:** standard CSV komentáře nezná. Excel ukáže řádky `#` jako data a nový export z Excelu je přepíše. Pro CSV, které se opakovaně exportuje z Excelu, patří pokyny do poznámky (komentář nad vložením).
- **Přednost:** má-li vložení komentář s pokyny v poznámce, jeho řádky sloupců nahradí pokyny ze souboru celé (nemíchají se po sloupcích). `decimal` platí z poznámky, a když tam není, ze souboru.

**Stav:** hotové na Macu (část 7). `VaultKit.CSVFile.instructions(of:)` pozná pokyny (první řádek `# table`, mezera za `#` volitelná, velikost písmen nerozhoduje, BOM se přeskočí), `parse` a `recordLines` je přeskočí (čísla řádků zůstanou čísly řádků souboru, oddělovač se čte ze záhlaví) a `previewMarkdown` je dá před tabulku jako komentář `<!-- table … -->` poznámky, takže je čte stejný kód stránky jako pokyny v poznámce (`-->` na řádku pokynu se rozdělí, aby komentář neskončil dřív). Soubor otevřený v záložce bere `decimal: ,` z pokynů, protože cesta poznámky končí `.csv`. U vložení stránka (`wikilinks.js`) sloučí komentář nad vložením s komentářem souboru: řádky sloupců z poznámky nahradí ty ze souboru celé, `decimal` je z poznámky a bez něj ze souboru.

## Soubor CSV ve vaultu

Soubory `.csv` se chovají jako soubory diagramů ([05](05-prilohy.md#soubory-diagramů)): pro vault, index a synchronizaci jsou to přílohy, ale **otevřou se v záložce v textovém editoru Note62** jako prostý text a náhled je vykreslí jako tabulku podle pokynů v souboru (bez nich všechny sloupce jako text), s limitem výše. Přepínač Editor / Vedle sebe / Náhled funguje jako u poznámky. Úprava v buňkách tabulky není a nebude; CSV se upravuje jako text v editoru (nebo v jiné aplikaci).

Zamčená složka: CSV zůstane nešifrované jako každá příloha. iPhone and iPad open a CSV file like the Mac, in the editor with the coloring of its columns and in the preview as a table ([09](09-gui.md#diagrams-and-data-files-on-iphone-and-ipad-1164)); there is no grid editing.

**Stav:** hotové na Macu (část 5). Náhled dostane soubor jako tabulku v Markdownu (`VaultKit.CSVFile`: parser RFC 4180, oddělovač z prvního řádku, doplnění a ořez řádků podle záhlaví; hodnoty jsou text, interpunkce se escapuje a zalomení řádku v hodnotě je `<br>`), takže ji kreslí stejný kód jako tabulku v poznámce a platí stejný limit řádků a sloupců. Pokyny `# table` v souboru jsou hotové (část 7, viz „Pokyny v souboru CSV“), nápověda v editoru patří do části 8.

## Editor

- **Nápověda sloupce:** na konci každého řádku pokynů je šedě a needitovatelně název sloupce ze záhlaví (`money(CZK), sum, sort 1:desc   ← Cena`); do souboru se nezapíše. U vloženého CSV se záhlaví čte ze souboru.
- **Chyby:** položka, která se nepoužije (neznámá, opakovaná, `sum` u data), je podtržená s popiskem důvodu; řádek navíc dostane místo názvu sloupce poznámku „sloupec neexistuje“.
- Příkazy editoru, které mění sloupce tabulky (vložit, smazat, přesunout sloupec), upraví i řádky pokynů: vložení přidá řádek `-`, smazání odebere řádek sloupce, přesun řádky prohodí; řádky `-` na konci komentáře se smějí vynechat (viz [03](03-editor.md)).
- Doplňování na řádku pokynů nabízí typy, `sort`, souhrny a `width`.
- V CSV otevřeném v editoru platí totéž pro řádky `#` pokynů na začátku souboru (zvýraznění, nápověda názvu sloupce ze záhlaví, označení chyb, doplňování).
- **Stav (část 8, první díl):** hotová je nápověda názvu sloupce a označení nepoužitých položek v poznámce (`EditorKit`: `TableDirectiveLine` a `TableDirectiveBlock`). Pravidla položek (rozdělení po čárkách mimo závorky, platí první platná položka daného druhu, přeskočení neplatné) jsou stejná jako v pluginech stránky. Název sloupce se kreslí šedě za koncem řádku a není součástí textu. Podtržená položka (neznámá, chybný parametr, opakovaná, souhrn, který se pro typ nespočítá) má popisek důvodu. Zbývá doplnit v dalších dílech (viz níže).
- **Stav (část 8, druhý díl):** záhlaví vloženého CSV se čte ze souboru (`VaultSession.csvHeader`, stejná pravidla přístupu jako u náhledu), takže řádky komentáře nad `![[…csv]]` mají nápovědu názvu sloupce. Řádky `#` na začátku souboru CSV otevřeného v záložce (`EditorConfiguration.isCSV`, `TableDirectiveBlock.csv`) mají nápovědu sloupce ze záhlaví souboru (oddělovač se pozná jako v `CSVFile`) a označení nepoužitých položek, a to i po úpravě. Doplňování na řádku pokynů (`TableDirectiveCompletion`) nabízí podle začátku položky typy, `sort`, souhrny a `width`; nenabízí druh, který řádek už má, a souhrn, který se pro typ sloupce nespočítá. V CSV se nabízí jen na řádcích pokynů. Úprava pokynů při změně sloupců je hotová (část 8, třetí díl, #775: `TableColumns`, příkazy vložit, smazat a přesunout sloupec v paletě, pravém kliknutí a jako zkratky; pokyny ve vloženém CSV a v souboru CSV se nemění).
- **Předpoklad:** `MarkdownKit` dnes HTML bloky ani víceřádkové `<!-- -->` nezná ([03](03-editor.md)), takže by řádky komentáře četl jako text (řádek `-` pod textem i jako podtržení nadpisu nebo položku seznamu). Komentář `<!-- … -->` se musí stát blokovou konstrukcí v `MarkdownKit` i `TasksKit` (bez tagů, odkazů a úkolů uvnitř), se stejnými pravidly jako markdown-it a s testy shody ([02](02-format.md)).

## Náhled a export

- Pokyny čte stránka (plugin nad markdown-it: HTML blok `<!-- table` následovaný tabulkou nebo vložením CSV).
- Export do HTML a PDF a tisk převezmou vykreslenou tabulku: formát, seřazené řádky, souhrn, data z CSV (do limitu).
- Mimo Note62 (GitHub, VS Code) je tabulka v textu obyčejná tabulka v pořadí ze souboru; místo tabulky z CSV je vidět vložení.

## Mimo rozsah

- Vzorce v buňkách (`=SUM(B2:B4)`), odkazy na buňky.
- Úprava čehokoli v náhledu, včetně klikání na `bool`.
- Filtrování řádků, dočasné řazení klikem na záhlaví (viz otázky).
- Soubory `.tsv` a `.xlsx`.

## Otevřené otázky

1. Dočasné řazení klikem na záhlaví v náhledu (bez zápisu)? Bylo by to jediné interaktivní chování tabulky.

## Rozdělení na issues (návrh)

1. `MarkdownKit` / `TasksKit`: blokový HTML komentář `<!-- -->`, testy shody s markdown-it.
2. Náhled: šířka sloupců jen z `width(n)` v pokynech, oddělovací řádek šířku neovlivňuje (zrušit plugin `tablewidths.js`).
3. Náhled: pokyny tabulky, typy a formáty, nečitelné hodnoty, limit.
4. Náhled: řazení a souhrnný řádek.
5. Soubor CSV ve vaultu: záložka v editoru a náhled jako tabulka.
6. Vložení CSV do poznámky (`![[…csv]]`): čtení souboru ve Swiftu, `decimal`, pokyny nad vložením.
7. Pokyny v souboru CSV (`# table`) a jejich přednost před pokyny v poznámce.
8. Editor: nápověda názvu sloupce, označení chyb, doplňování, úprava pokynů při změně sloupců.



