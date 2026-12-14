# 03 – Editor

Editor zobrazuje čistý Markdown se zvýrazněnou syntaxí. Nic neskrývá a nepřepisuje, jediná výjimka jsou „chipy“ (datum, badge), které se vykreslí jako chip, dokud v nich není kurzor. Soubor obsahuje vždy přesně to, co je vidět.

## Základ

- macOS `NSTextView`, iOS `UITextView`, obojí s TextKit 2 (`NSTextLayoutManager`). Společná logika (zvýraznění, příkazy, našeptávání) je v `EditorKit` nad protokolem, platformní je jen tenký obal.
- Výchozí neproporcionální písmo prostředí (SF Mono na Macu, systémový monospace na iOS; aplikace žádné písmo nepřibaluje). Rodinu nastavuje téma (`fonts.editor`, [14](14-temata.md)), velikost je nastavení aplikace (Nastavení › Editor, 11 až 20 pt, ⌘+ / ⌘− / ⌘0), výchozí 13 pt na Macu s řádkem 23 pt a okrajem 48 pt (výška řádku a okraj se odvozují poměrem, náhled má 15 px při 13 pt a sleduje stejné nastavení) a 16 pt na iOS. Volitelně proporcionální písmo pro text a monospace jen pro kód – rozhodne prototyp.
- Šířka řádku omezená na čitelnou míru (výchozí 72 znaků, nastavitelné, nebo přes celou šířku). Sloupec textu začíná vždy u levého okraje s běžným vnitřním odsazením, nikdy se nevycentruje (na Macu je řádek přes celou šířku, `lineWidth` jen omezuje zalamování).
- **Čísla řádků (macOS):** v levém okraji editoru (`LineNumberRulerView`, `NSRulerView` nad TextKit 2). Šedá, o stupeň menší než text (82 % velikosti písma) a zarovnaná vpravo k textu; číslo řádku s kurzorem je o stupeň výraznější. Počítají se logické řádky (po `\n`): zalomené pokračování číslo nemá, protože se číslo kreslí jednou za layout fragment (odstavec), u jeho prvního řádku. Kreslí se jen fragmenty ve výřezu, takže cena nezávisí na velikosti poznámky. Řádek fragmentu se hledá půlením v `LineIndex`, který se při úpravě textu neskenuje znovu, jen upraví dotčené záznamy a posune ty za nimi (vektorově, 500 tisíc řádků bez znatelného zpoždění psaní). Barvy z tokenů `gutter.fg` a `gutter.current` ([14](14-temata.md)), světlý i tmavý režim. Zapnuté ve výchozím stavu, vypíná se v Nastavení › Editor nebo příkazem „Skrýt čísla řádků“ v paletě (`EditorConfiguration.showsLineNumbers`). Číslo posledního prázdného řádku (za koncovým `\n`) drží místo, i když kurzor přejde z posledního řádku výš: prázdný řádek za posledním znakem (extra line fragment) si TextKit při novém rozvržení posledního odstavce bere styl odstavce z `defaultParagraphStyle` textového pohledu, proto ho editor nastavuje na styl řádku s minimální výškou řádku, jinak by byl řádek nižší a číslo by se kreslilo přes číslo předchozího řádku. Sbalování sekcí zatím není; až bude, číslo se bere ze skutečného posunu v textu, takže zůstane správné.
- Měkké zalamování, odsazené pokračování odrážek (pokračující řádek odrážky začíná pod textem, ne pod `-`).

## Soubory diagramů (prostý text)

Soubor `.mermaid`, `.mmd`, `.puml` nebo `.plantuml` ([05](05-prilohy.md)) se otevře ve stejném editoru jako poznámka, ale jako **prostý text bez Markdownu** (`EditorConfiguration.isPlainText`, jen macOS): bez zvýraznění Markdownu, bez lomítkového menu a našeptávání `[[`, `#` a `@`, bez čipů a data, úkolů, frontmatteru, automatického párování znaků, klávesových zkratek formátování (⌘B, ⌘/ a další) a vkládání příloh (Return, Tab a psaní dělají jen to, co textové pole). Ukládání, zpět a znovu, hledání v editoru, čísla řádků a řešení změn na disku (konflikty synchronizace) jsou stejné jako u poznámky. Zdroj diagramu se zvýrazní podle jazyka souboru (`EditorConfiguration.diagramLanguage`, viz „Zvýraznění diagramů“ níže).

## Zvýraznění syntaxe

- Vlastní inkrementální tokenizér v `MarkdownKit`. Nejdřív se klasifikují řádky (blokový kontext: frontmatter, kódový blok, tabulka, citace, seznam), potom inline prvky v řádku.
- Po úpravě se přepočítá jen dotčený blok. Pokud se změní blokový kontext (napíšu ` ``` `), přepočítá se zbytek dokumentu na pozadí po viditelných částech.
- **API (`MarkdownTokenizer`):** `replace(range, with:)` bere UTF-16 offsety (jako `NSTextStorage`) a vrátí přepočítaný rozsah a nové tokeny (typ + rozsah v UTF-16). Přepočítá řádky kolem úpravy a pak další řádky, dokud blokový kontext za řádkem není stejný jako předtím; výsledek je vždy stejný jako plný průchod. `Update.contextChanged` říká, že se kontext změnil a přepočítal se i zbytek. S parametrem `budget` se přepočítá jen daný počet řádků navíc a zbytek (`needsRecompute`) dokončí `continueRecompute` na pozadí.
- **Rozsah rozpoznávání:** bloky jsou stejná podmnožina CommonMark jako v `TasksKit` (zásobník citací a položek seznamu, fence i za značkou seznamu a v citaci, odsazený kód, tabulky); líné pokračování citace či položky (řádek bez značky, který je text odstavce nad ním) kontejnery nezavírá, ale nemá v editoru styl citace ani calloutu (tokeny `.quote` a `.callout` vznikají jen ze značek `>`), zatímco model ho do calloutu počítá; `> a` a pod tím `<div>` je líný text, protože HTML bloky nejsou podporované; značka položky je i `1)` a číslovaná položka, která nezačíná číslem 1, nepřeruší odstavec; nepodporují se HTML bloky a víceřádkové `<!-- -->`; setext nadpisy (i víceřádkové) a blokový `$$` jsou podporované, `$$` bez uzavření (do konce poznámky nebo konce citace či položky) je obyčejný text. Odkaz přes referenci (`[a][b]`, `[b]`) je odkaz, jen když je štítek někde v poznámce definovaný; když se množina štítků změní, přeskenují se jen řádky, které štítek používají (v rámci rozpočtu přepočtu na pozadí). Odkazy přes referenci zatím nejsou v `MarkdownDocument.links`, tedy ani ve zpětných odkazech. Inline prvky (zvýraznění, kód, odkazy) se hledají jen v rámci řádku. Řádky delší než 10 000 znaků dostanou jen blokové tokeny.
- **Neuzavřené `%%`, frontmatter a blok `$$`** jsou podle [02](02-format.md) obyčejný text. To závisí na konci dokumentu (u `$$` na konci poznámky, citace nebo položky), takže dokument, který takový prvek obsahuje, se po každé úpravě tokenizuje celý (rozsah je pak celý dokument). Ostatní řádky, které jen čekají na štítek odkazu (`[a]`, `[a][b]`), se po změně množiny štítků přeskenují po souvislých úsecích: `replace` hned jen ty u úpravy a zbytek vrací `continueRecompute` (po `maxLines` řádcích, každý úsek jako samostatná `Update`), takže editor nepřebarvuje úsek poznámky, který se nezměnil.
- **Priorita `!`** se zvýrazní jen v úkolu (v běžném textu by zvýraznila každý samostatný vykřičník); datum `@…` a tag jen na začátku textu nebo za mezerou, nikdy v kódu, odkazu, URL ani komentáři.
- Kód v kódových blocích se neobarvuje podle jazyka, výjimkou jsou diagramy `mermaid`, `plantuml` a `dot` / `graphviz` (viz „Zvýraznění diagramů“). Ostatní jazyky mají jednotný styl kódu; tree-sitter se nepoužívá ([11](11-distribuce.md)).
- Barevné téma odvozené z loga: světlé a tmavé, akcent `#1F6FEB`.

| Prvek | Vzhled |
| --- | --- |
| Nadpisy | tučně, velikost podle úrovně (H1 1,3×, H2 1,11×, H3 1,05×), barva běžného textu (ne akcentová), značky `#` šedé |
| `**tučně**`, `*kurzíva*`, `~~přeškrtnutí~~`, `==zvýraznění==` | styl aplikovaný na text, značky šedé |
| `[[odkaz]]` | celý odkaz včetně závorek v barvě odkazu, nevyřešený odkaz čárkovaně podtržený, nejednoznačný oranžově |
| `#tag` | fialový text (chip bez pozadí) |
| `@2026-12-11 09:30` | chip (modrý text na světle modrém pozadí), po termínu červený (i dnes, když čas termínu už nastal), dnes oranžový |
| `!`, `!!`, `!!!` | oranžová až červená |
| `- [ ]`, `- [@]`, `- [x]`, `- [-]`, `- [~]` | značka zůstává viditelným textem: `[ ]` a `[~]` šedě tlumeně, `[@]` modře tučně, `[x]` a `[-]` šedě přeškrtnutě, text hotového a zrušeného úkolu stejně; klikací čtverečky jsou jen v [náhledu](04-nahled.md) |
| callout `> [!warning]` | značka `[!warning]` a `>` v akcentové barvě, text běžný |
| kód | monospace, blok bez pozadí; inline kód s jemným pozadím |
| frontmatter | bez pozadí, šedé hodnoty, klíče fialově |
| `%% komentář %%` | šedě kurzívou |

### Zvýraznění diagramů

Zdroj Mermaid, PlantUML a Graphviz (DOT) se barví v souboru diagramu (`.mermaid`, `.mmd`, `.puml`, `.plantuml`; jazyk určí přípona, `DiagramLanguage` v `EditorKit`) a v kódovém bloku poznámky, jehož info řetězec (první slovo za ohradou, na velikosti písmen nezáleží) je `mermaid`, `plantuml` (`puml`) nebo `dot` (`graphviz`, `gv`). Jiný blok kódu zůstává beze změny.

- **Druhy tokenů** (stejné pro všechny jazyky, `DiagramTokenKind`): klíčové slovo (druh diagramu a směr `flowchart TD`, příkazy `participant`, `class`, `subgraph`, `digraph`, direktivy `@startuml` / `@enduml`, `!include`, `!theme`, `skinparam`, `%%{init: …}%%`), šipka nebo hrana (`-->`, `-.->`, `==>`, `->>`, `<|--`, `..>`, `--`, `->`), text (v uvozovkách, popisek uzlu v závorkách `[…]`, `(…)`, `{…}` u Mermaidu, `[…]` a `(…)` u PlantUML, popisek hrany `|text|`, text zprávy za `:` za šipkou), číslo a komentář (`%%` u Mermaidu; `'` na začátku řádku a `/' … '/` u PlantUML; `//`, `/* */` a `#` na začátku řádku u DOT).
- **Tokenizér** je lehký a po řádcích (`DiagramLineScanner`), není to parser: neznámá konstrukce zůstane v základní barvě a nerozbije zbytek řádku, neuzavřený řetězec končí s řádkem. Jediný stav mezi řádky je víceřádkový blokový komentář; token takového komentáře je po řádcích a značí `continues`.
- **Soubor diagramu:** `DiagramSyntaxModel` drží tokeny celého souboru. Po úpravě přeskenuje řádek s úpravou a dál jen dokud se stav blokového komentáře na začátku řádku nerovná stavu před úpravou (psaní uvnitř souboru stojí řádek, otevřený `/'` přebarví zbytek souboru). Obarvuje se stejným mechanismem jako Markdown (`HighlightController`: první obrazovky hned, zbytek po dávkách, přebarvení jen změněného rozsahu; rozsah větší než 40 000 znaků jen kolem kurzoru a zbytek po dávkách).
- **Kódový blok v poznámce:** tokenizér Markdownu jen říká, kde blok je (`MarkdownTokenizer.codeBlockExtent`: řádky bloku a slovo jazyka), řádky mezi ohradami se prohlédnou tokenizérem diagramu a jeho barvy se přidají přes styl kódu. Při přebarvení části poznámky se blok najde i uprostřed (zpět k otevírací ohradě), změna slova jazyka přebarví celý blok. Obsah se čte od značek citace a položky seznamu, takže bloky v citaci a seznamu fungují.
- **Barvy:** tokeny motivu `syntax.keyword` (tučně), `syntax.operator`, `syntax.string`, `syntax.number`, komentáře `syntax.comment` (kurzívou); viz [14](14-temata.md).

## Chování kláves

| Akce | Chování |
| --- | --- |
| Enter v seznamu | pokračuje stejným typem odrážky (`-`, `1.`, `- [ ]`); Enter na prázdné odrážce ji ukončí |
| Tab / ⇧Tab v seznamu | odsadí / předsadí položku; v tabulce přeskakuje buňky |
| ⌥↑ / ⌥↓ | přesune řádek nebo blok (položku seznamu i s podpoložkami) |
| ⌘Enter | přepne úkol otevřený ↔ hotový (doplní `done:`) |
| ⌘⇧. / ⌘⇧- / ⌘⇧, | úkol rozpracovaný / zrušený / odložený (návrh; ⌘⇧` by kolidovalo s přepínáním oken v systému) |
| ⌘B, ⌘I, ⌘⇧X, ⌘⇧H | tučně, kurzíva, přeškrtnutí, zvýraznění – obalí výběr |
| ⇧⌘K | vloží odkaz (⌘K je hledání ve vaultu, viz [09](09-gui.md)); nad výběrem s URL ze schránky rovnou `[výběr](url)` |
| ⌘1–⌘6 | nastaví úroveň nadpisu |
| ⌘/ | přepne komentář `%% %%` |
| Párování | `(`, `[`, `` ` ``, `"`, `*`, `_`, `=` obalí výběr; bez výběru doplní párový znak jen u závorek a `` ` `` |
| ⌘-klik / klik s ⌘ na iOS klávesnici | otevře odkaz, ⌘⌥-klik do nové karty |

Podrobnosti, které tabulka neříká (implementace v `EditorKit`, `Logic/`):

- **Příkazy jsou čisté funkce** `(text, výběr, kontext) → TextEdit?` (`EditorCommands`), `nil` znamená „klávesa nemá zvláštní význam, udělá se výchozí“. Kontext (obyčejný řádek, kód, frontmatter, tabulka) se bere z tokenů `MarkdownKit`; v kódovém bloku a ve frontmatteru se Enter, Tab ani párování neuplatní. Tabulka kláves (`EditorKeyMap`) je jedna pro macOS i pro hardwarovou klávesnici iOS.
- **Enter** pokračuje i v položce uvnitř citace (`> - a` → `> - `), očísluje další položku (`9.` → `10.`) a úkol po hotovém nebo zrušeném úkolu začne otevřený. Enter uprostřed textu přenese zbytek řádku do nové položky. Enter ve značce položky (kurzor před textem) ani s výběrem se nemění. Prázdná položka v citaci nechá `> `.
- **Tab / ⇧Tab** odsadí o 4 mezery (jedna úroveň), předsadí o až 4 mezery nebo jeden tabulátor; platí pro všechny vybrané řádky seznamu. Mimo seznam a tabulku se nic nemění (výchozí chování). V tabulce vybere obsah další (předchozí) buňky, přeskočí oddělovací řádek, mezi řádky přechází; v první a poslední buňce tabulky klávesu jen spotřebuje.
- **⌥↑ / ⌥↓** přesune řádek, vybrané řádky, nebo položku seznamu i s podpoložkami. Položka zůstane pod svým rodičem (z posledního sourozence se nepřesune ven). Funguje i na poslední řádek bez konce řádku a zachová `\r\n`.
- **⌘Enter** přepne úkol otevřený/rozpracovaný → hotový (před blokové ID se doplní `done:YYYY-MM-DD`, gregoriánské datum v časovém pásmu uživatele bez ohledu na zobrazený kalendář) a hotový/zrušený → otevřený (`done:` se odstraní; platí první `done:` mimo kód, odkaz a komentář, jako v [07](07-ukoly.md)); z obyčejné odrážky udělá otevřený úkol. V editoru se na značku neklikne, stav se mění jen zkratkami; klik na kroužek v náhledu dělá totéž. Opakovaný úkol (`every …`) dostane i nový výskyt: `EditorCommands` zavolá `TaskItem.completeRecurring` z `TasksKit` a výsledek převede na jednu úpravu (`TextEdit.replacing`, mění se jen to, co se liší), takže jde vrátit jedním ⌘Z; `EditorConfiguration.taskToggle` zůstává pro aplikace, které chtějí přepnutí převzít. Změnu textu spočítanou jinde (úkol změněný v pohledu) vloží do otevřené poznámky `EditorSession.applyTextChange(to:)` také jako jednu úpravu uživatele.
- **Párování**: bez výběru se doplní `)`, `]` a `` ` ``, ne před slovem (`(slovo`) a ne jako třetí `` ` `` ohrady; napsání zavíracího znaku přeskočí doplněný (zavírací `)` a `]` jen když je v řádku otevřená závorka). Backspace v prázdném páru smaže oba znaky. S výběrem `(`, `[`, `` ` ``, `"`, `*`, `_`, `=` výběr obalí.
- **⌘B, ⌘I, ⌘⇧X, ⌘⇧H** obalení také odebere (znaky kolem výběru nebo uvnitř něj); bez výběru vloží dvojici se kurzorem uprostřed. **⌘/** přepíná `%% %%` nad výběrem, jinak nad celým řádkem.

## Lišta nad klávesnicí (iOS)

Tlačítka lišty (viz [09](09-gui.md#iphone)) nemají vlastní úpravy textu: volají příkazy editoru (`EditorCommand`), stejné jako zkratky na Macu, takže chování je na obou platformách jedno a jde ho testovat bez UI (`AccessoryAction.command`, `EditorCommands`). Zpět, znovu a skrytí klávesnice dělá textové zobrazení samo.

| Tlačítko | Příkaz | Bez výběru | S výběrem |
| --- | --- | --- | --- |
| `#` | `insertTag` | vloží `#`; mezera se předřadí všude, kde parser tag nepřečte, tedy kromě začátku řádku a místa za mezerou nebo tabulátorem (i za `(`, uvozovkou a značkou `*`, `_`, `~`, `=`; pravidlo je jedno sdílené, `TriggerBoundary` v `MarkdownKit`, používá ho `InlineScanner`, vkládání i okno data); na začátku řádku a za `#` nadpisu vznikne nadpis (další `#` dává další úroveň, nadpis je až s mezerou za `#`) | výběr se zruší, `#` se vloží před něj a kurzor je za ním; text zůstane |
| `@` | `insertDate` | totéž pro `@` (datum) | totéž |
| `[[` | `insertWikiLink` | vloží `[[]]`, kurzor uvnitř | obalí výběr na jednom řádku, kurzor za `]]`; výběr s koncem řádku (i s ukončovacím, i CRLF) neobalí (odkaz nesmí přes řádek), vloží se jen `[[` |
| `- [ ]` (ikona seznamu úkolů) | `insertTask` | řádek se stane úkolem: odrážka dostane `[ ] `, jiný řádek `- [ ] ` za značkami citace; odsazení za citací se normalizuje (nejvýš tři sloupce, čtyři a víc by z řádku udělaly kód; v pokračování položky seznamu zůstane, vznikne vnořený úkol); úkol zůstane; na prázdném řádku vznikne prázdný úkol | totéž pro všechny řádky výběru, prázdné řádky (i jen s `>`) zůstanou prázdné |
| ` ``` ` (ikona kódu) | `insertCodeBlock` | vloží ohradu na vlastní řádky, kurzor na prázdném řádku uvnitř; prefix řádků ohrady viz níže | ohradí celé řádky výběru; ohrada je o backtick delší než nejdelší ohrada uvnitř (nejméně tři) |
| odsadit, zrušit odsazení | `indent`, `outdent` | jako Tab a ⇧Tab | totéž |
| tučně, kurzíva | `wrap(.bold)`, `wrap(.italic)` | jako ⌘B a ⌘I | totéž |
| odkaz | `link` | jako ⇧⌘K | totéž |
| obrázek | `insertEmbed` | vloží `![[]]`, kurzor uvnitř | obalí výběr na jednom řádku, jinak vloží `![[` |

**Značka úkolu a ohrada nesmí změnit čtení ostatních řádků.** Obě tlačítka (úkol, blok kódu) se ověřují tokenizérem na celé poznámce: úkol musí mít na každém změněném řádku zaškrtávátko a všechny ostatní řádky musí pokrývat stejné blokové konstrukce jako dřív; ohrada u kurzoru porovnává i řádky před sebou. Kurzor na podtržení nadpisu (`===`, `---` pod `Title`) tak neudělá ze `Title` obyčejný řádek: příkaz nic nevloží. Zašednutí úkolu zná jen to, jestli je co měnit; zbytek se ověří při klepnutí. Zašednutí tlačítek se zjišťuje při každé změně textu a výběru, proto čte jen vybrané řádky (nikdy práci úměrnou délce poznámky: žádné počítání řádků, kopie modelu ani čekající tokenizace) a na prázdném posledním řádku poznámky jsou tlačítka dostupná bez dotazu. Tlačítka `#`, `@`, `[[` a `![[` se chovají jako psaní těch znaků (nehlídají čtení okolních řádků, `#` před `===` je totéž, co by napsal uživatel).

**Prefix ohrady (blok kódu).** Ohrada je ohrada jen se správným odsazením uvnitř správných kontejnerů (citace, položka seznamu), jinak se z ní stane text nebo odsazený kód a může pohltit zbytek poznámky. Prefix proto není opsaný z úvodních mezer: kandidáti se skládají z citací (`> `) a odsazení řádků (u položky seznamu je to šířka odsazení a značky, takže blok patří do položky; odsazení uvnitř kontejneru je nejvýš tři sloupce, tabulátor se počítá jako čtyři), pak s méně citacemi a jinými odsazeními. Použije se první kandidát, u kterého tokenizér `MarkdownKit` přečte výsledek jako jeden uzavřený blok kódu od otevírací do zavírací ohrady, který drží všechny řádky mezi nimi, přičemž ostatní řádky poznámky zůstanou přečtené jako dřív: porovnává se, které blokové konstrukce (kód, komentář `%%`, matematika `$$`, frontmatter, citace a callout, tabulka, nadpis, oddělovač, `${toc}`) každý řádek mimo blok pokrývají, ne jen příslušnost ke kódu. Prázdný řádek s čtyřmi a více mezerami tak dá ohradu odsazenou o nejvýš tři mezery, výběr přes hranu citace nebo položky ohradu mimo kontejner. Když žádný kandidát nevyhoví, příkaz je nedostupný (`nil`): výběr, který rozděluje blokovou konstrukci (otevírací ohrada kódu, komentáře `%%`, matematiky `$$`, frontmatteru, citace nebo tabulky bez zavírací části by po obalení změnila čtení textu za výběrem), a výběr v kódu, frontmatteru a tabulce. Zašednutí tlačítka zná jen druh řádku (kód, frontmatter, tabulka), ne celé ověření tokenizérem: to běží při klepnutí na celé poznámce, aby se nečetla při každém pohybu kurzoru.

Když příkaz na místě kurzoru nic nezmění (`#`, `@`, `[[`, `![[` v kódu nebo frontmatteru, odsadit mimo seznam, vícerádkový výběr u `[[`), lišta vloží doslovný text tlačítka (`#`, `@`, `[[`, `![[`, u odsazení tabulátor) a nehlídá přitom párování. Tlačítka, která by neudělala nic a nemají doslovný text (úkol v kódu nebo v tabulce, blok kódu v kódu, zrušit odsazení mimo seznam), jsou podle kontextu zašedlá. Kontext (kód, frontmatter, tabulka) i stav se určují z řádku, kde začíná výběr, jako u Tab a ⌘Enter. Zašednutí se zjišťuje bez čtení schránky (odkaz je vždy dostupný, schránka se čte až při klepnutí) a bez vynucení čekající tokenizace dlouhé poznámky: dokud tokenizér pracuje, jsou tlačítka dostupná a stav se obnoví, až je poznámka obarvená (`HighlightController.settledLineKind`, `EditorCore.isAvailable`).

Tlačítko je široké nejméně 44 pt: stránka drží tolik tlačítek, kolik se vejde, a delší skupina pokračuje na další stránce (na běžném iPhonu na výšku první skupina dvě stránky, druhá jednu; na iPadu dvě). Tečky stránek ukazují, že lze přejet. Při největších velikostech písma ukáže název tlačítka náhled velkého obsahu. Lišta se nezobrazí, když je připojená hardwarová klávesnice.

Vim režim není v plánu pro první verzi (otevřená otázka).

## Lomítkové menu

`/` na začátku řádku nebo po mezeře otevře u kurzoru seznam příkazů ve stylu našeptávání (plné pozadí, bez Liquid Glass). Psaním za `/` se seznam filtruje podle názvu a klíčových slov česky i anglicky, bez ohledu na velikost písmen a diakritiku (`/stit`, `/štítek` i `/badge` najdou Štítek), ↑ ↓ vybírají, Return nebo Tab vloží, Esc zavře a `/` zůstane v textu. Seznam se neotevře uprostřed slova ani v cestě a adrese (`a/b`, `https://…`), v kódu, v komentáři ani ve frontmatteru; slovo za `/` má nejvýše 24 znaků a po mezeře se menu zavře.

Příkazy jsou ve skupinách, mezi kterými seznam kreslí tenkou čáru (bez nadpisů skupin, aby řádky zůstaly stejně vysoké jako u ostatních našeptávačů):

1. **Nadpisy** (jen když před `/` na řádku nic není): Nadpis 1 až 3.
2. **Seznamy:** Úkol, Seznam, Číslovaný seznam.
3. **Bloky:** Citace, Callout (poznámka, tip, varování, nebezpečí), Tabulka (2 sloupce, kurzor v hlavičce), Kódový blok, Diagram Mermaid, Diagram PlantUML (vloží blok ` ```plantuml ` s `@startuml` / `@enduml` a kurzorem mezi nimi; klíčová slova `uml`, `diagram`, `graf`), Matematika, Oddělovač, `${toc}`.
4. **Vkládání** (i za textem): Dnešní datum (vloží `@` a otevře se výběr data), Štítek (vloží `[]{.badge .gray}` s kurzorem v závorkách a nabídne barvu), Odkaz na poznámku (vloží `[[]]` a otevře se našeptávání odkazů).
5. **Šablony:** Šablona: název (jeden příkaz na každou šablonu ze složky šablon vaultu, bez frontmatteru, s doplněnými proměnnými).

Skupiny 1 až 3 a 5 se nabízejí jen na začátku řádku; uprostřed řádku zbývá jediná skupina Vkládání, bez čáry. Čára není řádek: šipky, myš ani Return ji nevidí, výběr ji přeskakuje a výška seznamu i posun k vybranému příkazu s ní počítají. Prázdná skupina se nekreslí. Při psaní dotazu se pořadí řídí shodou (začátek názvu před klíčovým slovem); čáry zůstanou jen mezi sousedními příkazy různých skupin, a pokud shoda pořadí podle skupin rozbila, nekreslí se žádné (`SlashMenu.separators`).
- Logika (kdy se menu otevře, filtr, vložený text a poloha kurzoru) jsou čisté funkce `SlashMenu` v EditorKit s testy. Seznam kreslí stejné okno jako našeptávání odkazů (`CompletionPopup`), takže je zatím jen na Macu; iOS našeptávání vůbec nemá.

## Štítek (badge)

Příkaz **Vložit štítek** (lomítkové menu a paleta příkazů) vloží `[text]{.badge .barva}`; vybraný text na jednom řádku obalí, jinak vloží prázdný štítek s kurzorem v závorkách. Hned se otevře nabídka sedmi barev (šedá, modrá, zelená, žlutá, oranžová, červená, fialová) s náhledem chipu. Klik na hotový štítek (kurzor skončí v něm) otevře stejnou nabídku s aktuální barvou vybranou a s volbou **Odstranit štítek** (zůstane text). Změna barvy zachová další třídy v `{…}`, je jeden krok zpět. Čisté funkce jsou `BadgeCommands` (`span`, `insert`, `recolor`, `remove`).

## Našeptávání

Jedno společné rozhraní (popover u kurzoru na Macu, lišta nad klávesnicí na iOS):

| Spouštěč | Nabídka |
| --- | --- |
| `[[` | poznámky podle fuzzy shody názvu a aliasů, za `#` nadpisy cílové poznámky, za `^` bloky; položka „Vytvořit poznámku …“ |
| `![[` | totéž plus přílohy (obrázky s náhledem) |
| `#` | existující tagy podle četnosti |
| `@` | výběr data a času (viz [07](07-ukoly.md)) |
| `every ` | `day`, `week`, `month`, `year`, `2 weeks` … |
| `/` na začátku řádku nebo po mezeře | lomítkové menu příkazů (viz „Lomítkové menu“ níže) |

Fuzzy hledání pracuje bez diakritiky a podle začátků slov (`appn` najde „app Note62“).

**Implementace (EditorKit):** kontext `[[` (`LinkCompletion.context`: fáze poznámka / nadpis `#` / blok `#^`, rozsah, který návrh nahradí, a zda už následuje `]]` nebo `|`) a přijetí návrhu (`LinkCompletion.edit`, doplní `]]` a kurzor dá za odkaz) jsou čisté funkce. Obsah návrhů, stav odkazů a otevření odkazu dodává aplikace přes `EditorSession` (`suggestionProvider`, `suggestionAccepted`, `linkStateProvider`, `linkOpener`); Mac nad tím kreslí seznam pod kurzorem (podview textového pohledu, ↑ ↓ Enter Tab Esc) a podtržení nevyřešených odkazů. Seznam se nabídne jen v běžném textu (ne v kódu a frontmatteru) a až po úpravě, ne při pouhém pohybu kurzoru přes odkaz. Hák je i pro iOS, seznam nad klávesnicí na něm zatím chybí.

**`every …` a `#tag`** používají stejný seznam a stejné klávesy. Kontext (`TokenCompletion.context`) a návrhy jsou čisté funkce v EditorKit; `every ` se nabízí jen na řádku úkolu, `#` jen u slova, které je tag (začíná písmenem; prázdné `#` na začátku řádku je nadpis, `#1` číslo, `[[Poznámka#nadpis` a URL s `#` tag nejsou). Návrh, který je přesně to, co už je napsané, se vynechá, takže Return za dopsaným tagem nebo `every week` zalomí řádek. Platné opakování, které je napsané celé (`every mon`, `every 2 weeks`), nedostane žádné návrhy, takže ho Return nepřepíše delším návrhem (`month`); delší návrh se objeví, až se napíše další znak. Tagy dodává aplikace přes `EditorSession.tagProvider` (z indexu, s počtem poznámek); vnořený tag `a/b/c` nabídne i rodiče `a` a `a/b` (počet je součet toho, co je pod nimi), tagy se liší velikostí písmen i diakritikou (`Kolo` ≠ `kolo`), jen hledání napsaného slova je ignoruje; slovo se hledá na začátku tagu nebo některé jeho úrovně, s napsaným `/` jen od začátku cesty. Řazení podle počtu; index tagů (`TagIndex`) se skládá jednou a znovu jen při změně tagů, takže klávesa nic neřadí. V inline kódu, odkazu, wikilinku a URL se `@`, `#` ani `every` nenabízí. Přijetí nahradí celé slovo (i část za kurzorem), nic nepřidává a je jeden krok ⌘Z.

**Datum po `@`** (viz [07](07-ukoly.md)): `DatePicking` (čistě, bez UI) najde kontext (`@` na začátku slova s napsaným začátkem data, nebo existující `@datum` pod kurzorem po kliknutí na čip), rozumí slovům (`zítra`, `po`, `pátek`, `tomorrow`, `fri`, ISO datum) a z hodnoty (datum, čas, opakování) složí jednu úpravu textu. Mac ukáže popover (podview pod kurzorem se SwiftUI panelem `DatePickerPanel` s vlastní mřížkou měsíce `MonthGrid`, rychlými volbami, polem času a nabídkou opakování); klávesy: ← → den, ↑ ↓ týden, PgUp PgDn měsíc, Tab pole času, Return vloží, Esc zavře.

## Vkládání a přetahování

- Vložení obrázku ze schránky nebo přetažení souboru uloží přílohu podle pravidel v [05](05-prilohy.md) a vloží `![[název.png]]`. Zatím jen na macOS; na iOS se obrázek ani soubor takto nevloží.
- Vložení samotné URL nechá URL. Vložení URL nad výběrem jako odkaz zatím není; odkaz z výběru a adresy ve schránce vytvoří příkaz Odkaz (⇧⌘K). Načtení titulku stránky zatím není.
- Vložení HTML (z prohlížeče) jako Markdown a ⌘⇧V jako prostý text zatím nejsou: vkládá se běžným způsobem systému.

## Ukládání a změny na disku

`EditorSession` (v `EditorKit`) je model jedné otevřené poznámky. **Nezapisuje soubory**, zápis dělá aplikace přes `VaultKit`; session jen říká kdy a co, událostmi (`EditorEvent`).

- **Automatické ukládání** s debounce: po poslední úpravě uplyne 1 s (nastavitelné) a session vyšle `saveRequested(SaveRequest)` s textem a číslem revize. Při souvislém psaní bez pauzy se uloží nejpozději po 10 s. `flush()` uloží ihned (ztráta fokusu, zavření okna, ⌘S). Aplikace po zápisu zavolá `didSave(_:)` (nebo `saveFailed(_:)`, uložení se pak zkusí znovu). Úprava během zápisu nechá poznámku neuloženou a uloží se znovu (čekání se počítá od začátku); dva zápisy se nepřekrývají. Každý `SaveRequest` nese `token`; `didSave` a `saveFailed` přijmou jen výsledek aktuálního zápisu. Zápis, který předběhl konflikt nebo změna z disku (`externalChange`, `resolveConflict`), se po dokončení nebere jako stav souboru; co zůstalo neuložené, se zapíše znovu (ne během konfliktu). Výsledek zápisu poznámky, která se mezitím zavřela (`open(text:)`), se ignoruje. Když se text view vytvoří znovu pro stejnou relaci, dostane aktuální text, ne ten z otevření.
- **Změna souboru mimo editor** (`externalChange(_:)`, aplikace ji zjistí z `VaultKit` a předá nový text):
  - text je stejný jako poslední uložený, nebo jako v editoru (ozvěna vlastního zápisu) → nic se neděje;
  - editor nemá neuložené změny → nový text se sloučí do bufferu **nejmenší náhradou** (společný začátek a konec zůstanou), takže kurzor a posun zůstanou, a vyšle se `externalChangeMerged`; změna se nepočítá za úpravu uživatele, nespustí ukládání a nejde vrátit zpět (historie zpět se vymaže);
  - disk se vrátí na text, se kterým se editor otevřel, nebo se shoduje s textem v editoru → případný konflikt zaniká a ukládání pokračuje;
  - editor má neuložené změny a disk je jiný → **konflikt**: v bufferu se nic nemění, automatické ukládání se pozastaví a vyšle se `conflictDetected(ExternalConflict)` s verzemi base / lokální / disk. UI rozhodne (zatím žádné dialogy): `resolveConflict(.keepLocal)` (příští uložení přepíše disk) nebo `.useDisk`. Třícestné sloučení po řádcích podle [06](06-sync.md) pro editor zatím není.
- **Uložení je podmíněné** (`Vault.writeNote(_:to:ifUnchangedFrom:)`, 01). Očekávaný obsah souboru je to, co editor naposledy načetl nebo zapsal (`EditorSession.baseline`); zápis, který následuje za jiným, který ještě neskončil, očekává text toho předchozího. Kontrola je v okamžiku nahrazení souboru, na frontě zápisu (ne na hlavním vlákně) a porovnává bajty po `NoteText.normalized` (BOM a CRLF tedy změna nejsou, a uložený soubor si je ponechá, 01), ne čas změny (ten má hrubé rozlišení a `git checkout` ho může zachovat). Rychlá cesta: soubor, který už je v normalizované podobě (většina poznámek), se porovná po bajtech bez dekódování; poznámka s CRLF nebo BOM se porovná po dekódování, tedy pomaleji (a protože si uložený soubor CRLF a BOM ponechá, platí to po každém uložení; editor sám pracuje jen s `\n`, 01). Když soubor očekávaný není (cizí změna, kterou sledování ještě nehlásilo), nic se nezapíše, soubor se přečte a zachází se s ním jako s hlášením sledování (`EditorSession.externalChange`): bez neuložených změn se načte, jinak je to konflikt „ponechat moje / načíst jejich / obě verze“. Výjimka: zápis jiné části aplikace (pohled, přepis odkazů, akce z notifikace) se do editoru sloučí, jako když ho nahlásí sledování. Filtr ozvěn vlastních zápisů editoru se při tom nepoužije (zápis byl odmítnut, takže na disku není zápis tohoto editoru), takže vrácená stará verze, kterou editor sám dřív uložil, je cizí změna. Sloučení „zápis jiné části aplikace“ vychází z `Vault.ownWrites`, kde je 30 s všechno, co aplikace zapsala, včetně uložení editoru; `OpenNote` proto vede vlastní záznam svých uložení (`editorSaves`, stejná životnost) a ta ze sloučení vylučuje: starší uložení editoru, které někdo obnovil, se vždy nabídne uživateli, i když se jeho změny s napsaným textem nepřekrývají. Záznam se nemaže ani sloučením, ani přijetím novějšího stavu (vyprší s `Vault.ownWrites`). Soubor, který mezitím zmizel, se uložením vytvoří znovu pod původním názvem (beze změny oproti dřívějšku, text se neztratí); složka nebo odkaz místo poznámky je chyba zápisu a text zůstane v editoru. Zavření poznámky a ukončení aplikace (`flushNow`) při neshodě nezapíšou nic, vytvoří konflikt a `close()` uloží rozepsaný text do `… (local copy).md` vedle souboru (u zamčené poznámky do zašifrované `… (local copy).md.n62lock`, nikdy do čitelné kopie). Zamykání a trvalé odemykání poznámky s takovou neshodou se odmítne (`NoteLockFailure.conflict`) a nic se nezapíše ani nezkopíruje. Když soubor, který nahradil poznámku, nejde přečíst, nebo je to tatáž verze, která už byla nabídnuta, uložení se pozastaví (`OpenNote.writeBlocked`) místo aby se opakovalo, a `close()` uloží text do kopie jako při konfliktu. Sloučení při zavření: když `flushNow()` najde změnu jiné části aplikace a sloučí ji do textu, zápis se zopakuje (nejvýš třikrát), takže po úspěšném `flushNow()` nezůstane nic neuloženo; `close()` nikdy nevrátí `true`, dokud je text neuložený a není v kopii (zápis, který nešel, nechá poznámku otevřenou a ukončení relace, `close(finally: true)`, ji uloží do kopie). Čtení souboru po odmítnutém uložení nese „generaci stavu souboru“ (zvýší ji zápis, který text uložil, převzetí verze souboru i rozhodnutí o konfliktu): výsledek čtení, který tím byl předběhnut, se zahodí a nepřepíše text ani baseline starší verzí. Úspěšné dokončení staršího zápisu, které předběhla novější změna stavu souboru (konflikt otevřený po `flushNow()`), generaci nezvyšuje a nemaže verzi souboru, kterou konflikt nabízí k převzetí, takže `keepLocal` posune zapisovač a konflikt se neopakuje. Opožděný výsledek staršího zápisu po `flushNow()` baseline nevrací (`didWriteDirectly` zápis, který je ještě venku, přebije), takže další uložení nehlásí konflikt s vlastním zápisem. Zbytkové riziko je popsané v 01 (souborové systémy bez výměny, zápis do starého otevřeného souboru).
- **Vlastní zápisy aplikace nejsou „změna na disku“** (`OpenNote.diskDidChange`): watcher hlásí jeden zápis i vícekrát a čtení souboru může dorazit pozdě. `Vault` proto eviduje otisky (SHA-256 normalizovaného textu, po bytech) všeho, co aplikace zapsala (`Vault.ownWrites`, 30 s, lookup záznam nespotřebuje), a `OpenNote` si totéž vede o vlastním ukládání (10 s). Ozvěna posledního zápisu editoru, pozdě přečtená starší verze vlastního zápisu (čtení začalo před koncem zápisu) a opakované hlášení se ignorují. Zápis jiné části aplikace do otevřené poznámky s neuloženými změnami (pohled, přepis odkazů, akce z oznámení) se do editoru sloučí třícestně (`Diff3`, `EditorSession.absorbOwnChange`), dotaz se položí jen při překryvu změn. Dvě evidence se chovají různě: filtr ozvěn (`saves`) se maže při přijetí novějšího stavu souboru i při sloučení, takže text dokončeného zápisu obnovený později je změna, ne ozvěna (zápisy, které ještě běží, si předpověď ponechají); záznam uložení editoru (`editorSaves`) se nemaže ani sloučením, ani přijetím novějšího stavu, a při obou se do něj zapíše převzatý stav: opožděné čtení dřívějšího uložení (začalo před koncem novějšího zápisu) se tak odmítne a opakované hlášení nebo pozdější obnovení někým jiným se nesloučí zpět bez dotazu, ale čerstvé čtení starší verze zůstává změnou zvenčí. Čtení šifrované poznámky po odemknutí předává čas svého začátku stejně jako čtení běžné poznámky. Cizí změna (jiná aplikace, jiná verze textu) se dál nabídne uživateli. `EditorSession.externalChange` porovnává texty po skalárech, ne kanonicky (NFC a NFD jsou různé texty).
- **Výkon:** zvýraznění po úpravě přepočítá jen dotčené řádky (`MarkdownTokenizer.replace` s rozpočtem 300 řádků, zbytek po změně kontextu po časových řezech do 6 ms); otevření vykreslí prvních 20 000 znaků hned, zbytek také po řezech. Měření a limity testů jsou v `Tests/EditorKitTests/PerformanceTests.swift`.

## Hledání v poznámce

- **macOS:** ⌘F otevře lištu hledání nad textem poznámky (`FindBar`), ⌘G / ⇧⌘G další a předchozí výskyt (Enter a ⇧Enter v poli totéž), ⌥⌘F přidá řádek s nahrazením, Esc lištu zavře a vrátí fokus do editoru. Volby: rozlišovat velikost písmen, celá slova, regulární výraz. Lišta ukazuje pořadí a počet výsledků; neplatný výraz ohlásí a nic nenajde ani nenahradí. Položky jsou v menu Úpravy › Najít.
- **Vlastní lišta místo systémové:** `NSTextFinder` (find bar `NSTextView`) neumí regulární výrazy (jeho režimy jsou jen obsahuje / začíná / celé slovo / končí) a nehlásí neplatný výraz, takže issue nesplní. Hledání proto počítá `TextSearch` (čistá logika v `EditorKit/Logic`) a `EditorFind` (model jedné poznámky, `EditorSession.find`); textové view výskyty jen vybarví (rendering atributy layoutu, takže se nedotknou textu ani zásobníku Zpět) a aplikuje úpravy.
- **Pravidla hledání:** prostý dotaz je doslovný, regulární výraz je ICU (`NSRegularExpression`), `^` a `$` platí na každém řádku. Celá slova znamená, že výskyt nesousedí s písmenem, číslicí ani `_` (platí i pro dotaz začínající `#`). Prázdné shody (`^`, `a*`) se vynechávají. V režimu regulárního výrazu je náhrada šablona (`$1` skupina, `\$` dolar), jinak doslovný text.
- **Nahrazení:** Nahradit vymění vybraný výskyt a přejde na další, Nahradit vše je jedna úprava od prvního výskytu po poslední, takže ⌘Z ji vrátí celou naráz. Editor jen pro čtení hledá, ale nenahrazuje (řádek nahrazení se nenabídne a ⌥⌘F je vypnuté).
- **Náhled:** když je na obrazovce jen náhled, lišta hledá v něm přes `WKWebView.find` (jen velikost písmen, bez počtu, bez regulárních výrazů a bez nahrazení); v režimu vedle sebe hledá v editoru. Zvýraznění je nejvýš u 2000 výskytů, počet je vždy úplný.
- **iOS:** `UIFindInteraction` zatím není (fáze 5).
- Osnova (outline) nadpisů v pravém panelu nebo v popoveru, klik skočí na nadpis.
- Sbalování sekcí podle nadpisů a kódových bloků zatím není (návrh: sbalení by bylo jen zobrazení, soubor by se nezměnil).

## Více kurzorů a výkon

- Více kurzorů ne v první verzi.
- Cíl: plynulé psaní v poznámce o 1 MB (cca 20 000 řádků), otevření do 200 ms. Ověří se benchmarkem v prototypu.

## Denní poznámky a šablony

- ⌘D otevře dnešní denní poznámku. Když neexistuje, vytvoří ji ze šablony (bez šablony s nadpisem `# <datum>`). Existující poznámku nikdy nepřepíše. ⌥⌘← a ⌥⌘→ otevřou (a případně vytvoří) denní poznámku předchozího a dalšího dne; vychází z dne právě otevřené denní poznámky, jinak z dneška.
- Nastavení v `.note62/settings.json` ([01](01-architektura.md)): `dailyFolder` (výchozí `Journal`), `dailyFormat` (výchozí `YYYY-MM-DD`, smí obsahovat `/`, třeba `YYYY/YYYY-MM-DD`), `dailyTemplate` (cesta nebo název šablony, volitelné), `templatesFolder` (výchozí `Templates`). Nepoužitelná hodnota (cesta mimo vault, skrytá složka, prázdný formát) se nahradí výchozí. Okno nastavení zatím soubor nezapisuje, upravuje se ručně.
- Formát data: `YYYY` `YY` `MM` `M` `DD` `D` `HH` `H` `mm` `ss`, text v hranatých závorkách (`[týden] YYYY`) zůstane beze změny.
- V levém panelu malý kalendář: dny s denní poznámkou mají tečku, klik otevře nebo vytvoří poznámku daného dne.
- Šablony jsou obyčejné poznámky ve složce `Templates/` (nastavitelné). Proměnné:

| Proměnná | Hodnota |
| --- | --- |
| `{{title}}` | název nové poznámky; při vložení do existující poznámky její název bez přípony (`Sync`, ne `Sync.md`) |
| `{{date}}`, `{{date:YYYY-MM-DD}}` | dnešní datum, volitelně formát |
| `{{time}}`, `{{time:HH:mm}}` | aktuální čas |
| `{{yesterday}}`, `{{tomorrow}}` | sousední dny (pro odkazy v denních poznámkách) |
| `{{cursor}}` | kam se po vložení postaví kurzor |

- Nová poznámka ze šablony: Soubor → Nová poznámka ze šablony. Šablony jsou poznámky ve složce šablon včetně podsložek. Proměnná, kterou Note62 nezná, zůstane v textu. To, za co se proměnná dosadí (třeba název s `{{`), se znovu nevyhodnocuje. `{{date}}` a `{{yesterday}}`/`{{tomorrow}}` se u denní poznámky řídí dnem poznámky, `{{time}}` aktuálním časem; `{{yesterday}}`/`{{tomorrow}}` se píšou ve formátu denních poznámek (`[[{{yesterday}}]]` je odkaz na včerejší poznámku), jiný formát jde za dvojtečkou. Kurzor: řádek s `{{cursor}}` se po otevření označí jako výsledek hledání.
- Šablona se dá vložit do existující poznámky lomítkovým menu („Šablona: název“, jen na začátku řádku). Vloží se text šablony bez frontmatteru (uzavřeného `---` i `...`, s řádky LF i CRLF); proměnné se dosadí, `{{cursor}}` se vynechá a kurzor skončí za vloženým textem. Příkaz „Vložit šablonu“ z nabídky, který by frontmatter sloučil s existujícím, zatím není.
- Šablona může mít ve frontmatteru `folder:`, kam se nová poznámka uloží. Šablona pro projekt pak sama skončí v `Projects/`. Klíč `folder:` je pokyn pro Note62, v nové poznámce už není (frontmatter, který by tím zůstal prázdný, zmizí). Cesta vedoucí mimo vault se ignoruje. Při shodě názvu se přidá číslo (`Název 2.md`).
- Kalendář denních poznámek v levém panelu zatím není.
