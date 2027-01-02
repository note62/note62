# 18 – Pohledy: tabulka, kanban, kalendář

Pohledy zobrazují poznámky a úkoly jinak než jako seznam. Zdrojem pravdy jsou vždy soubory: úprava v pohledu se zapíše do Markdownu (frontmatter nebo řádek úkolu). Pohledy nemají dotazovací jazyk, jen pevnou sadu nastavení.

## Kde pohledy žijí

- **V okně (Mac)** jako Kanban úkolů a Kalendář úkolů z ribbonu (karta s pohledem a trvalou lištou Filtr / Řazení / Seskupení / Vlastnosti nad ním; text definice je jen pokročilá volba; uložené pohledy mají v okně sekci „Pohledy“ s ukládáním, přejmenováním a mazáním, viz [09](09-gui.md)).
- **V poznámce** jako blok, který se v náhledu vykreslí jako pohled (stejně jako ` ```tasks ` v 07, viz „Blok `view` v náhledu“ níže):

````markdown
```view
type: table
source: folder:Projects
columns: [title, status, area, modified]
filter: status != done
sort: modified desc
```
````

- Uložené pohledy jsou soubory `.note62/views/<název>.json` (zatím se nesynchronizují, protože se nesynchronizuje celá `.note62/`, viz [06](06-sync.md); návrh: vidí je všechna zařízení). Soubor má `formatVersion`, `name` (shodné s názvem souboru) a `definition`: text definice stejný jako tělo bloku ` ```view `, takže blok a uložený pohled se parsují jedním kódem a ruční úprava souboru je čitelná. Název nesmí být prázdný, začínat tečkou ani obsahovat `/` a `\`, mít na krajích mezeru ani řídicí znak, být delší než 200 bajtů UTF-8 (po složení do NFC) ani se lišit od jiného uloženého pohledu jen velikostí písmen. Novější `formatVersion`, než zná aplikace, se ukáže jako nečitelný pohled, nikdy se nepřepíše. `definition` se ukládá tak, jak ho uživatel napsal (včetně komentářů `#` a pořadí klíčů), jen když je platný; starší soubory, kde je text zapsaný kanonicky, se čtou beze změny. Přejmenování pohledu přepíše soubor a `name` v něm; bloky `view: <název>` v poznámkách se nepřepisují, takže po přejmenování ukážou chybu „pohled neexistuje“, dokud se název v poznámce neopraví.

## Blok `view` v náhledu

Blok se v náhledu poznámky (04) vyhodnotí nad indexem stejným kódem jako pohled v okně (`ViewEngine`) a vykreslí se jako statické HTML: tabulka, kanban nebo měsíční kalendář (měsíc dnešního dne, týdny po–ne). Texty, formát hodnot, název měsíce a dnů jdou v jazyce aplikace.

- **Definice** je buď text bloku, nebo jediný řádek `view: <název>` (volitelně v uvozovkách), který odkazuje na uložený pohled; pohled se čte při každém vyhodnocení, takže změna uloženého pohledu se v poznámkách projeví. Chybějící nebo nečitelný uložený pohled ukáže chybu.
- **Chyba** definice (řádek a sloupec v těle bloku, jako v okně) se ukáže v bloku místo pohledu.
- **Náhled je jen čtení.** Klik na název poznámky nebo karty a na den s denní poznámkou ji otevře; tlačítko „Otevřít jako pohled“ otevře týž pohled v okně, kde jde upravovat (buňky, přetažení karet a úkolů) přes `ViewEditor`. Z náhledu se nic nezapisuje. Stránka při kliku neposílá žádná data z DOM: poznámky se v datech od Swiftu odkazují indexem a stránka cestu najde v tom, co dodal Swift (blok napsaný v poznámce jako surové HTML nemůže otevřít cizí poznámku).
- **Znovu se vyhodnotí** po každé změně indexu, textu poznámky a při změně dne, jen když se výsledek liší, překreslí se náhled.
- **Zamčené poznámky** v indexu nejsou (jen jako název přílohy, 16), takže se v žádném pohledu neobjeví, ani jejich úkoly.
- **Velikost:** nejvýš 500 řádků nebo karet na blok, zbytek se jen spočítá („N dalších se nezobrazuje“).
- **Export** HTML, PDF a Word kreslí blok, jak ho ukazuje náhled, bez tlačítka a odkazů; blok, který se v náhledu ještě nevyhodnotil, je v exportu zástupný text s prvním řádkem definice (jako `tasks`). Bez indexu je blok zástupný text i v náhledu.

![Tabulka v bloku view](screenshots/f3-2b-blok-view-tabulka.jpg)
![Kanban a chyba definice v bloku view](screenshots/f3-2b-blok-view-kanban-chyba.jpg)
![Kalendář v bloku view](screenshots/f3-2b-blok-view-kalendar.jpg)

## Definice pohledu (blok ` ```view `)

Na Macu se definice upravuje klikáním na liště pohledu (Filtr, Řazení, Seskupení, Vlastnosti; co kterému tlačítku patří, je v [09](09-gui.md)). Text níže je tentýž zápis, který lišta mění; je za tlačítkem „Pokročilé“ (pod polem je výčet klíčů platných pro typ pohledu a odkaz na průvodce) a hodí se na to, co lišta neumí vyjádřit (komentáře, sloupce s typem, `totals`).

Řádky `klíč: hodnota`, prázdné řádky a řádky začínající `#` se přeskočí. Seznamy jdou v hranatých závorkách nebo bez nich, oddělené čárkami; hodnotu s čárkou nebo mezerami na kraji dej do uvozovek (`"…"`, v nich `\"` a `\\`). `type` je povinný, klíč, který pro daný typ nepatří, je chyba (nic se tiše neignoruje). Chyba má řádek a sloupec v těle bloku a v náhledu se ukáže místo pohledu.

| Klíč | Typy | Význam |
| --- | --- | --- |
| `type` | všechny | `table`, `kanban`, `calendar` |
| `source` | všechny | `folder:<cesta>`, `tag:<tag>`, i obojí (`[folder:Projects, tag:kolo]`): poznámka musí splnit všechno. Bez `source` celý vault. Tag najde i podtagy (`#oblast` i `#oblast/dilna`). Úvodní `#` se u tagu ignoruje (`tag:#kolo` je `tag:kolo`); tag, který sám začíná `#`, se píše `tag:##x`. Notes of the templates folder ([03](03-editor.md#denní-poznámky-a-šablony)) are left out of every view (tables, boards, the daily notes of a calendar; #1535), unless `folder:` is that folder or a folder in it. |
| `subfolders` | všechny | `yes` (výchozí) / `no`: jen poznámky přímo ve složce. Platí i `ano`/`ne`. |
| `filter` | všechny | podmínky spojené `and` (nebo `a zároveň`); klíč jde opakovat, podmínky se sčítají |
| `sort` | table, kanban | `sloupec [asc\|desc], …` |
| `limit` | table, kanban | nejvýš tolik řádků / karet po seřazení |
| `columns` | table | `[title, status, price:number]`; `:typ` (`text`, `number`, `date`, `bool`, `list`, `link`) nastaví typ sloupce |
| `group` | table | `sloupec [asc\|desc]` |
| `totals` | table | `sloupec sum\|avg\|count`, jen pro sloupce tabulky |
| `items` | kanban | `notes` (výchozí) nebo `tasks` |
| `by` | kanban | poznámky: název vlastnosti (povinné); úkoly: `state` (výchozí) nebo `tag` |
| `lanes` | kanban | pořadí sloupců; u `by: tag` povinné, u `by: state` jen z `open`, `in-progress`, `done`, `cancelled`, `postponed` |
| `wip` | kanban | limit karet ve sloupci |
| `daily` | calendar | složka denních poznámek (tečka u dne); bez ní se hledají poznámky `YYYY-MM-DD.md` kdekoli |

**Filtry.** `vlastnost operátor hodnota`; operátory `=`, `!=`, `<`, `<=`, `>`, `>=`, `contains` (`obsahuje`), `is empty` (`je prázdné`), `not empty` (`není prázdné`), `in last N days` (`za posledních N dní`). Hodnota se čte podle typu hodnoty, se kterou se porovnává (číslo, datum, ano/ne); datum může být `today` / `dnes`. Pravidla, která nejsou z nadpisu zřejmá:

- Text se porovnává v NFC bez ohledu na velikost písmen; `č` a `c` se liší.
- **Prázdná hodnota** (chybějící klíč, `key:`, prázdný řetězec) se nerovná ničemu kromě prázdného textu, není menší ani větší a `!=` pro ni platí: `status != done` ukáže i poznámky bez `status`.
- U seznamu stačí jeden prvek (`tags = kolo`); `!=` platí, když se mu nerovná žádný prvek.
- `in last N days` bere dnešek a N − 1 dní zpět (jako `done` u úkolů v 07), budoucí data ne.
- Hodnota, kterou nejde přečíst jako typ porovnávané hodnoty (`price > abc`), nevyhoví; `!=` jí vyhoví.
- Chybějící `or`, závorky a funkce jsou záměr: kdo potřebuje víc, napíše víc podmínek nebo dva pohledy.

**Typy hodnot.** Z frontmatteru podle zápisu v YAML: číslo, `true`/`false`, seznam. Text, který je datum (`2026-12-10`, `2026-12-10T09:30:00`, `2026-12-10 09:30`; pásmo za časem se ignoruje, čas je hodinový údaj bez pásma jako u úkolů) nebo `[[odkaz]]`, je datum a odkaz; v cílovém tvaru jde `[[Cíl|text]]` na `Cíl`. Vnořená mapa je prázdná hodnota (pohled ji neumí ukázat ani upravit). Typ sloupce bez `:typ` je typ všech neprázdných hodnot, při rozdílu (číslo mezi texty) text.

**Vestavěné sloupce.** `title`, `path`, `modified` (datum a čas v pásmu uživatele), `size`, `tags` (seznam, frontmatter i text), `links` (počet poznámek, které na ni odkazují), `tasks` (počet otevřených a rozpracovaných) a `tasks-total` (všech); „otevřené / celkem“ složí UI ze dvou čísel, aby šlo řadit a sčítat. `created` je klíč `created` z frontmatteru: index nezná čas vzniku souboru. Vestavěný sloupec přebíjí stejně pojmenovanou vlastnost.

**Zobrazení podle locale.** Data a čísla se na obrazovce píšou podle locale uživatele (jazyk, region, 12/24 h), uložená hodnota se nemění. `ViewValue.displayText` zůstává stabilní text (ISO datum, číslo s tečkou) pro řazení, filtry a názvy sloupců kanbanu; pro zobrazení je `localizedText(locale:)` (datum `10. 12. 2026 15:05` v `cs_CZ`, `12/10/2026, 3:05 PM` v `en_US`, `10/12/2026, 15:05` v `en_GB`; číslo `1 234,5` nebo `1,234.5`; sekundy jen když nejsou nulové). Buňka tabulky nabízí k úpravě `editText(locale:)` (číslo bez oddělovačů tisíců) a přijímá lokalizovaný zápis (`ViewValue.parse(_:as:locale:)`: pořadí dne, měsíce a roku podle locale, rok čtyřmístně, čas i s `AM`/`PM`, desetinná čárka i tečka) nebo uložený tvar; do frontmatteru jde vždy původní tvar (`2026-12-24T09:30:00`, `1234.5`). Čtení nejdřív zkusí přesný zpětný parse stejným stylem Foundation, kterým se píše (stejná locale, kalendář a pevná časová zóna), a výsledek přijme jen tehdy, když ho styl napíše zpět na stejný text; tím se čte i čas před datem, `p. m.` s nezlomitelnou mezerou, `下午`, `中午` nebo seskupení `12,34,567.125`. Až když to selže, čte tolerantní ruční parser (`9.30`, `0930`, `1,5`, ISO); ten nerozpoznané slovo před časem nebo za ním nezahodí, je-li hodina 1–12 (raději nil než posun o 12 h). Stejný zápis používá náhled (`ViewBlockRenderer`, buňky tabulek). Čas položek kalendáře se v Macu píše přes `TaskTime.formatted(locale:)`; náhled dostane `HH:MM` a píše ho přes `Intl.DateTimeFormat` s locale a s 12/24 h, které mu app předá (`labels.locale`, `labels.hourCycle`).

**Řazení.** Stabilní: řádky stejné ve všech klíčích zůstanou v pořadí cest. Prázdné hodnoty jsou vždy na konci, i při `desc`. Text se řadí bez ohledu na velikost písmen a diakritiku, čísla v textu jako čísla (`2` před `10`), při shodě podle znaků (velká písmena první). Není to řazení podle locale: pořadí je stejné na všech platformách. Typy v jednom sloupci: čísla, data, ano/ne, text, seznamy.

**Seskupení.** Skupiny podle hodnoty sloupce (text bez ohledu na velikost písmen), ve skupině pořadí z `sort`; skupina bez hodnoty je poslední. Seznam se seskupuje podle celého seznamu jako textu. Součty se počítají za skupinu i za celou tabulku; `sum` a `avg` berou jen čísla (`avg` bez čísel je prázdný), `count` neprázdné hodnoty.

## Tabulkový pohled

Složka nebo tag jako tabulka podle vlastností z frontmatteru.

- **Zdroj:** `folder:<cesta>` (volitelně i podsložky), `tag:<tag>`, nebo kombinace.
- **Sloupce:** libovolné klíče z frontmatteru + vestavěné: `title`, `path`, `created`, `modified`, `size`, `tags`, `tasks` (otevřené / celkem), `links` (počet zpětných odkazů).
- **Typy hodnot:** text, číslo, datum, ano/ne, seznam, odkaz `[[…]]`. Typ se odvodí z hodnot, jde ho nastavit ve sloupci.
- **Filtry:** jednoduché podmínky spojené „a zároveň“: `=`, `!=`, `obsahuje`, `je prázdné`, `<`, `>`, pro data i relativně (`za posledních 7 dní`). Žádné výrazy ani funkce.
- **Řazení** podle sloupců, **seskupení** podle jednoho sloupce, **součty** pro čísla (součet, průměr, počet).
- **Úpravy přímo v tabulce:** změna hodnoty se zapíše do frontmatteru poznámky (zachová se pořadí klíčů a formátování YAML, mění se jen daná hodnota). Nový řádek = nová poznámka ve zdrojové složce (volitelně ze šablony).
  - Mění se jen řádky dotčeného klíče: ostatní klíče, komentáře, prázdné řádky a tělo poznámky zůstanou znak po znaku stejné. Mezery za dvojtečkou a komentář na řádku se zachovají (`status: active   # pozn` → `status: done   # pozn`), blokový seznam zůstane blokový se stejným odsazením, jinak se píše `[a, b]`. Chybí-li klíč, přidá se na konec frontmatteru; poznámka bez frontmatteru ho dostane. Prázdná hodnota (`key:`) i odebrání klíče jsou povolené.
  - Zápis se po sestavení přečte znovu: klíč musí mít novou hodnotu a všechny ostatní klíče tu, kterou měly. Text, který by YAML přečetl jako jiný typ (`"007"`, `"true"`, `"2026-12-10"` jako text), se zapíše v uvozovkách. Co se nedá zapsat tak, aby se četlo stejně, se odmítne a soubor se nezmění.
  - Odmítne se také neplatný YAML (chyba má řádek a sloupec) a vnořená hodnota (mapa, seznam map). Úprava nese hodnotu, kterou buňka měla, když ji uživatel začal měnit; když se mezitím soubor změnil, úprava se odmítne místo přepsání cizí změny.
  - Soubor se zapisuje přes `Vault.replaceNoteKeepingForm(_:at:ifUnchangedFrom:)` (atomicky a jen když se poznámka mezi čtením a zápisem nezměnila, jinak `VaultError.conflict`, 01): BOM a konce řádků poznámky zůstanou (CRLF zůstane CRLF, smíšené konce po řádcích; nově vložený řádek, třeba nový klíč ve frontmatteru, dostane převažující konec poznámky), mění se jen dotčené řádky. Konec souboru: poznámka končí právě jedním koncem řádku, kromě poznámky, která konec posledního řádku neměla (01).
- Hromadná úprava: výběr více řádků → nastavit hodnotu.
- Výkon: hodnoty se čtou z indexu (frontmatter je v tabulce `notes` jako JSON), ne ze souborů.

## Kanban

- **Úkoly:** sloupce podle stavu (Otevřené / Rozpracované / Hotové) nebo podle tagu (`#k-udělání`, `#čeká` …). Přetažení karty změní stav nebo tag v řádku úkolu.
- **Poznámky:** sloupce podle hodnoty vlastnosti z frontmatteru (např. `status: idea | active | done`). Přetažení změní hodnotu ve frontmatteru. Hodí se pro projekty, články, nápady.
- Karta ukazuje text / název, termín (chip), prioritu, tagy, odkaz na zdrojovou poznámku. Klik otevře poznámku na místě.
- Limit počtu karet ve sloupci (WIP) volitelně s upozorněním.
- Pořadí karet ve sloupci: podle termínu a priority (návrh). Ruční pořadí by vyžadovalo ukládat pořadí mimo Markdown – otevřená otázka. Karty poznámek: `due` (datum) a `priority` (1–3) z frontmatteru, pak název a cesta; `sort:` pořadí nahradí.
- **Sloupce.** `lanes` určují pořadí a ukážou se i prázdné; hodnoty, které v `lanes` nejsou, dostanou vlastní sloupce za nimi (podle textu) a poznámky bez hodnoty sloupec „bez hodnoty“ úplně vpravo (jen když má karty). Při přetažení do něj se klíč odebere. Seznam jako hodnota sloupec neurčí. Hodnota sloupce, která je celé číslo, se píše jako číslo.
- **Úkoly podle stavu** mají výchozí sloupce `open`, `in-progress`, `done`; zrušené (`[-]`) a odložené (`[~]`) se ukážou jen, když je `lanes` obsahují. Přetažení do `done` doplní `done:` dnešním datem a opakovaný úkol se dokončí jako v 07 (nový otevřený řádek s dalším termínem). **Podle tagu**: úkol je ve sloupci prvního tagu z `lanes`, který má; úkol bez takového tagu na tabuli není. Přetažení odebere všechny sloupcové tagy a přidá cílový (na konec textu úkolu, před blokové ID, takže identita úkolu zůstane). Filtry úkolů: `state` (`open`, `in-progress`, `done`, `cancelled`, `postponed`), `text`, `due`, `priority` (1–3), `tags`, `done`, `path`, `note` (název poznámky), `line`.
- Karta se při přetažení nese s řádkem úkolu tak, jak ho pohled viděl; když se řádky mezitím posunuly, úkol se najde podle textu, a není-li jednoznačný nebo se změnil, úprava se odmítne.

## Kalendář úkolů

- **Měsíc** v celých týdnech (týdenní pohled zatím není), na iPhonu dny měsíce a seznam zvoleného dne. Úkoly podle `@datum`, v buňce dne nejdřív bez času, potom podle času.
- **Přetažení** úkolu na jiný den přepíše `@datum` v řádku úkolu (čas zůstane). Přetažení z pohledu „Bez termínu“ termín přidá.
- Opakované úkoly: zobrazí se nejbližší výskyt a další budoucí výskyty šedě (jen náhled, v souboru je jeden řádek).
- V kalendáři jsou vidět i dny s denní poznámkou (tečka), klik otevře denní poznámku.
- **Text úkolu (#897):** v kalendáři, ve sloupci „Bez termínu“ i na kartách Kanbanu úkolů je text vykreslený jako v poznámce, jedním společným kódem (`TaskLineMarkdown`, `SharedUI`): `[[cíl]]` a `[[cíl|popis]]` je jen text odkazu (popis, jinak název cíle) bez závorek, markdown odkaz `[text](url)` je jeho text, nic z toho není klikací; `**tučně**`, `*kurzíva*`, `` `kód` `` a `~~přeškrtnutí~~` se vykreslí, i kombinované. Neuzavřený `[[` nebo `**` zůstane tak, jak je napsaný. Tagy, termín a priorita se zobrazují jako dosud. Celý text bez značek je v bublině při najetí myší.
- **Barvy podle stavu, ne textem (#897):** text všech úkolů je v běžné barvě (v tmavém režimu bílý). Otevřený nebo rozpracovaný úkol má vlevo proužek v barvě tématu; budoucí výskyt opakovaného úkolu je ztlumený, má ikonu opakování a přerušovaný okraj a nejde přetáhnout; hotový nebo zrušený úkol je přeškrtnutý a ztlumený (`TaskEntryAppearance`).
- **Hotové úkoly (#897):** kalendář je ve výchozím stavu skrývá. Přepínač „Zobrazit hotové“ v liště kalendáře je ukáže (hotové i zrušené), volba je výchozí vypnuto a pamatuje se globálně pro celou aplikaci (`ViewPanelModel.showsFinishedTasks`, `UserDefaults` klíč `calendarShowsFinished`). Skrývá se až při zobrazení (`CalendarModel.hidingFinished()`), definice pohledu se nemění. Kanban hotové ukazuje dál.
- **Sloupec „Bez termínu“ (#897):** zůstává vpravo, jen otevřené a rozpracované úkoly. Šířku lze měnit tažením za jeho levý okraj (160 až 480 pt, výchozí 220 pt) a sloupec lze sbalit tlačítkem v hlavičce (a zase rozbalit); šířka i sbalení se pamatují (`UndatedColumn`).
- Kalendář ukáže všechny stavy (hotové a zrušené jde skrýt `filter: state != done and state != cancelled`, nebo se skryjí přepínačem výše); „Bez termínu“ jen otevřené a rozpracované úkoly. Přetažení na jiný den zachová čas, na čas přepíše oba. Budoucí výskyty opakovaného úkolu jsou náhled od dneška do konce zobrazeného rozsahu a z kalendáře se přesunout nedají (v souboru je jeden řádek). Kalendář nemá `sort` ani `limit`; rozsah dní (týden, měsíc) určuje UI, výchozí je měsíc dnešního dne.
- Volitelně překrytí událostmi ze systémového kalendáře (EventKit, jen čtení) – aby šlo plánovat úkoly kolem schůzek.

## iPhone and iPad (#1163)

iPhone and iPad show views read-only, apart from moving cards of a board and tasks of the calendar. The evaluation, the texts and the writing are the shared ones (`ViewEngine`, `ViewEditor`, `ViewPanelModel`), so a move that no longer fits the file is refused with the same message as on the Mac; a change can be taken back through the history of the note, as on the Mac.

- **Where:** the saved views are in the place **Views** of the iPad and, on the iPhone, in Notes under the icon **Views** of the strip (#1725; it can also be put into the bottom bar), the board and the calendar of tasks (**Kanban**, **Calendar**) and the saved views over tasks are also in the list of Tasks under **Task Views** (#1722; on the iPhone they open inside Tasks, on the iPad beside the column), and **Open as View** in the preview works too. A view takes the place of the note; there are no tabs, so it goes into the history and **Back** returns (also from a note opened from the view).
- **Board:** lanes are scrolled sideways, on the iPhone one lane is nearly as wide as the screen. Cards, order, limits and empty lanes are those of the Mac. A tap opens the note at its place. A card moves by a long press and drag, by **Move to** in its menu and by an accessibility action.
- **Table:** a list of cards with the chosen columns, on a wide window of the iPad a table. Sorting is that of the definition, a tap opens the note. Cells cannot be edited.
- **Calendar** (#1173): the month of the calendar of the region, weeks from its first day of the week. On a window of the iPad at least 700 points wide (and not at the accessibility sizes of the text) the days hold their tasks as on the Mac and **No due date** stands beside them. Otherwise, always on the iPhone, the days are chosen from a grid (a dot for tasks, a ring for a daily note) and the chosen day is listed below: tasks without a time first, then by time, followed by **No due date**. The daily note opens from the day. **Show Done** is the switch and the key of the Mac; later occurrences of a repeated task are dimmed and cannot be moved. A task moves by a long press and drag onto a day, by **Move to Date…** in its menu and by an accessibility action (the date picker of the tasks, without the repeat row); the time stays unless it is changed in the picker. A move that no longer fits the file is refused with the message of the Mac.
- A saved view that is deleted while shown stays as **Not saved**, as on the Mac. An unreadable view or a wrong definition gets the same message as on the Mac. Locked notes never appear.
- **Not yet:** a week view of the calendar (the Mac has none either), editing cells, making, editing, saving, renaming and deleting views, synchronization of saved views.

## Jádro (ViewsKit)

- `ViewsKit` závisí na `IndexKit`, `TasksKit`, `MarkdownKit` a `VaultKit` a běží i na Linuxu (`note62d`). Čte z indexu: poznámky s frontmatterem jako JSON, úkoly po poznámkách (`tasks(inNote:)`). Dotaz na všechny úkoly vaultu najednou index zatím nemá, takže zdroj s mnoha poznámkami dělá jeden dotaz na poznámku; pro desetitisíce poznámek bude potřeba hromadný dotaz v `IndexKit`.
- Vyhodnocení je čistá funkce nad načtenými daty (`ViewDefinition.evaluateTable`, `evaluateKanban`, `evaluateCalendar`), takže se testuje bez databáze; `ViewEngine` jen načte data z indexu.
- Úpravy jsou data (`ViewEdit`), ne přímé zápisy: kanban a kalendář vrací úpravu (`KanbanBoard.edit(movingCard:toLane:)`, `CalendarModel.edit(movingEntry:…)`) a zapisuje ji `ViewEditor`. Hromadná úprava zapíše každou poznámku jednou a výsledek je za každou úpravu zvlášť.
- Cesty `.note62/` zná `VaultKit` zatím jen pro manifest, proto `SavedViewStore` zapisuje `.note62/views/*.json` sám (atomicky, odmítne symbolické odkazy).
