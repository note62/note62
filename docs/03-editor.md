# 03 – Editor

Editor zobrazuje čistý Markdown se zvýrazněnou syntaxí. Nic neskrývá a nepřepisuje, jediná výjimka jsou „chipy“ (datum, badge), které se vykreslí jako chip, dokud v nich není kurzor. Soubor obsahuje vždy přesně to, co je vidět.

## Základ

- macOS `NSTextView`, iOS `UITextView`, obojí s TextKit 2 (`NSTextLayoutManager`). Společná logika (zvýraznění, příkazy, našeptávání) je v `EditorKit` nad protokolem, platformní je jen tenký obal.
- Písmo JetBrains Mono (přibalené), velikost nastavitelná, výchozí 14 pt na Macu a 16 pt na iOS. Volitelně proporcionální písmo (Inter) pro text a monospace jen pro kód – rozhodne prototyp.
- Šířka řádku omezená na čitelnou míru (výchozí 72 znaků, nastavitelné, nebo přes celou šířku).
- Měkké zalamování, odsazené pokračování odrážek (pokračující řádek odrážky začíná pod textem, ne pod `-`).

## Zvýraznění syntaxe

- Vlastní inkrementální tokenizér v `MarkdownKit`. Nejdřív se klasifikují řádky (blokový kontext: frontmatter, kódový blok, tabulka, citace, seznam), potom inline prvky v řádku.
- Po úpravě se přepočítá jen dotčený blok. Pokud se změní blokový kontext (napíšu ` ``` `), přepočítá se zbytek dokumentu na pozadí po viditelných částech.
- **API (`MarkdownTokenizer`):** `replace(range, with:)` bere UTF-16 offsety (jako `NSTextStorage`) a vrátí přepočítaný rozsah a nové tokeny (typ + rozsah v UTF-16). Přepočítá řádky kolem úpravy a pak další řádky, dokud blokový kontext za řádkem není stejný jako předtím; výsledek je vždy stejný jako plný průchod. `Update.contextChanged` říká, že se kontext změnil a přepočítal se i zbytek. S parametrem `budget` se přepočítá jen daný počet řádků navíc a zbytek (`needsRecompute`) dokončí `continueRecompute` na pozadí.
- **Rozsah rozpoznávání:** bloky jsou stejná podmnožina CommonMark jako v `TasksKit` (zásobník citací a položek seznamu, fence i za značkou seznamu a v citaci, odsazený kód, tabulky); nepodporuje se líné pokračování citace, setext nadpisy, HTML bloky a víceřádkové `$$` a `<!-- -->`. Inline prvky (zvýraznění, kód, odkazy) se hledají jen v rámci řádku. Řádky delší než 10 000 znaků dostanou jen blokové tokeny.
- **Neuzavřené `%%` a frontmatter** jsou podle [02](02-format.md) obyčejný text. To závisí na konci dokumentu, takže dokument, který takový prvek obsahuje, se po každé úpravě tokenizuje celý (rozsah je pak celý dokument).
- **Priorita `!`** se zvýrazní jen v úkolu (v běžném textu by zvýraznila každý samostatný vykřičník); datum `@…` a tag jen na začátku textu nebo za mezerou, nikdy v kódu, odkazu, URL ani komentáři.
- Kód v kódových blocích se obarví podle jazyka. Návrh: tree-sitter jen pro pár jazyků (Swift, JS/TS, Python, YAML, JSON, Bash), ostatní bez barev. Alternativa je lehká knihovna na regexech – rozhodne prototyp podle velikosti a rychlosti.
- Barevné téma odvozené z loga: světlé a tmavé, akcent `#1F6FEB`.

| Prvek | Vzhled |
| --- | --- |
| Nadpisy | tučně, velikost podle úrovně (H1 1,4×, H2 1,25×, H3 1,1×), značky `#` šedé |
| `**tučně**`, `*kurzíva*`, `~~přeškrtnutí~~`, `==zvýraznění==` | styl aplikovaný na text, značky šedé |
| `[[odkaz]]` | akcentová barva, nevyřešený odkaz čárkovaně podtržený, nejednoznačný oranžově |
| `#tag` | barevný chip s jemným pozadím |
| `@2026-12-11 09:30` | chip s ikonou kalendáře, po termínu červený, dnes oranžový |
| `!`, `!!`, `!!!` | oranžová až červená |
| `- [ ]`, `- [@]`, `- [x]`, `- [-]` | klikací kroužek; hotový a zrušený úkol šedý, zrušený přeškrtnutý |
| callout `> [!warning]` | barevný levý pruh podle typu |
| kód | monospace s jemným pozadím |
| frontmatter | šedé pozadí, klíče a hodnoty YAML |
| `%% komentář %%` | šedě kurzívou |

## Chování kláves

| Akce | Chování |
| --- | --- |
| Enter v seznamu | pokračuje stejným typem odrážky (`-`, `1.`, `- [ ]`); Enter na prázdné odrážce ji ukončí |
| Tab / ⇧Tab v seznamu | odsadí / předsadí položku; v tabulce přeskakuje buňky |
| ⌥↑ / ⌥↓ | přesune řádek nebo blok (položku seznamu i s podpoložkami) |
| ⌘Enter | přepne úkol otevřený ↔ hotový (doplní `done:`) |
| ⌘⇧. / ⌘⇧- | úkol rozpracovaný / zrušený (návrh) |
| ⌘B, ⌘I, ⌘⇧X, ⌘⇧H | tučně, kurzíva, přeškrtnutí, zvýraznění – obalí výběr |
| ⌘K | vloží odkaz; nad výběrem s URL ze schránky rovnou `[výběr](url)` |
| ⌘1–⌘6 | nastaví úroveň nadpisu |
| ⌘/ | přepne komentář `%% %%` |
| Párování | `(`, `[`, `` ` ``, `"`, `*`, `_`, `=` obalí výběr; bez výběru doplní párový znak jen u závorek a `` ` `` |
| ⌘-klik / klik s ⌘ na iOS klávesnici | otevře odkaz, ⌘⌥-klik do nové karty |

Vim režim není v plánu pro první verzi (otevřená otázka).

## Našeptávání

Jedno společné rozhraní (popover u kurzoru na Macu, lišta nad klávesnicí na iOS):

| Spouštěč | Nabídka |
| --- | --- |
| `[[` | poznámky podle fuzzy shody názvu a aliasů, za `#` nadpisy cílové poznámky, za `^` bloky; položka „Vytvořit poznámku …“ |
| `![[` | totéž plus přílohy (obrázky s náhledem) |
| `#` | existující tagy podle četnosti |
| `@` | výběr data a času (viz [07](07-ukoly.md)) |
| `every ` | `day`, `week`, `month`, `year`, `2 weeks` … |
| `/` na začátku prázdného řádku | příkazy: tabulka, callout, kódový blok, mermaid, úkol, `${toc}`, dnešní datum, šablona (návrh, otevřená otázka zda `/` nepřekáží) |

Fuzzy hledání pracuje bez diakritiky a podle začátků slov (`appn` najde „app Note62“).

## Vkládání a přetahování

- Vložení obrázku ze schránky nebo přetažení souboru uloží přílohu podle pravidel v [05](05-prilohy.md) a vloží `![[název.png]]`.
- Vložení URL nad výběrem textu vytvoří odkaz. Vložení samotné URL nechá URL (volitelně načte titulek stránky – vypnuto ve výchozím stavu, protože jde o síťový požadavek).
- Vložení HTML (z prohlížeče) se převede na Markdown (⌘⇧V vloží jako prostý text).

## Hledání v poznámce

- ⌘F s regulárními výrazy a nahrazováním (macOS find bar, iOS `UIFindInteraction`).
- Osnova (outline) nadpisů v pravém panelu nebo v popoveru, klik skočí na nadpis.
- Sbalování sekcí podle nadpisů a kódových bloků – sbalení je jen zobrazení, soubor se nemění.

## Více kurzorů a výkon

- Více kurzorů ne v první verzi.
- Cíl: plynulé psaní v poznámce o 1 MB (cca 20 000 řádků), otevření do 200 ms. Ověří se benchmarkem v prototypu.

## Denní poznámky a šablony

- ⌘D otevře dnešní denní poznámku. Když neexistuje, vytvoří ji ze šablony. Složka a formát názvu v nastavení vaultu (výchozí `Journal/YYYY-MM-DD.md`).
- V levém panelu malý kalendář: dny s denní poznámkou mají tečku, klik otevře nebo vytvoří poznámku daného dne.
- Šablony jsou obyčejné poznámky ve složce `Templates/` (nastavitelné). Proměnné:

| Proměnná | Hodnota |
| --- | --- |
| `{{title}}` | název nové poznámky |
| `{{date}}`, `{{date:YYYY-MM-DD}}` | dnešní datum, volitelně formát |
| `{{time}}`, `{{time:HH:mm}}` | aktuální čas |
| `{{yesterday}}`, `{{tomorrow}}` | sousední dny (pro odkazy v denních poznámkách) |
| `{{cursor}}` | kam se po vložení postaví kurzor |

- Šablona se dá vložit do existující poznámky (příkaz „Vložit šablonu“). Frontmatter šablony se sloučí s existujícím.
- Šablona může mít ve frontmatteru `folder:`, kam se nová poznámka uloží. Šablona pro projekt pak sama skončí v `Projects/`.
