# SampleVault

Malý ukázkový vault pro testy jádra Note62 (parsování, index, odkazy, úkoly, náhled). Obsah je vymyšlený, nejsou v něm skutečné osoby, firmy ani služby. Kde to jde, jsou poznámky psané tak, aby vysvětlily, co se v nich testuje.

- **Referenční datum** je čtvrtek **2026-12-10**. Testy mají "dnes" nastavit na tento den, ne číst hodiny.
- Přílohy jsou malé (stovky bajtů). Binární přílohy (PNG, PDF, ZIP) se dají znovu vytvořit příkazem `python3 Fixtures/make-sample-attachments.py`, SVG je psané ručně.
- `.gitattributes` vypíná normalizaci konců řádků, jinak by git zničil soubory `CRLF.md`, `BOM.md` a `Bez koncoveho radku.md`.
- Velký vault pro výkon vytváří `Tools/gen-vault` (`swift run --package-path Tools/gen-vault gen-vault --count 10000 --seed 1 <cíl>`).

Zdroj pravdy je formát v [`docs/02-format.md`](../../docs/02-format.md), úkoly v [`docs/07-ukoly.md`](../../docs/07-ukoly.md), přílohy v [`docs/05-prilohy.md`](../../docs/05-prilohy.md). Sloupec "Očekávání" v tabulkách níže je to, co z návrhu plyne. Dříve neurčené okrajové případy jsou na konci v části "Okrajové případy a jejich očekávání".

## Struktura

| Cesta | Účel |
| --- | --- |
| `Uvod.md` | rozcestník, nadpisy všech úrovní, duplicitní nadpisy, `${toc}`, poznámky pod čarou, alias a `title` z frontmatteru |
| `format/` | jedna poznámka na prvek formátu 02 |
| `tasks/` | jedna poznámka na oblast úkolů 07 |
| `Projects/`, `Areas/`, `Resources/`, `Daily/` | realistická struktura: duplicitní názvy, podsložky, aliasy, denní poznámky |
| `attachments/`, `Projects/Kolo/attachments/`, `format/attachments/` | přílohy podle `05-prilohy.md` (složka `attachments/` vedle poznámek, unikátní názvy `<základ>-YYYY-MM-DD-HHMM.<přípona>`) |

## Formát (02)

| Soubor | Co testuje | Očekávání |
| --- | --- | --- |
| `Uvod.md` | frontmatter s `title`, `aliases`, `tags`, `cssclasses`; `${toc}`; nadpisy 1 až 6; dva stejné nadpisy; GFM (seznamy, citace, přeškrtnutí, autolinky, poznámky pod čarou) | název v seznamu "Úvod do ukázkového vaultu"; aliasy `Start`, `Domů` vedou na poznámku |
| `format/Frontmatter.md` | všechna známá pole + neznámá (zanořený YAML, čísla, datum), alias s dvojtečkou v uvozovkách, tag v těle i ve frontmatteru | `title` přepíše název; neznámá pole se zachovají; tagy `kolo`, `servis`, `oblast/dilna`, `jenvtextu` |
| `format/Frontmatter minimalni.md` | poznámka jen s frontmatterem, `tags` jako skalár, žádné tělo | tag `kolo`; prázdné tělo |
| `format/Frontmatter neplatny.md` | nevalidní YAML | žádný pád; prázdná metadata; tělo se zpracuje |
| `format/Bez frontmatteru.md` | poznámka bez frontmatteru a nadpisu, `---` v těle není frontmatter | název = název souboru |
| `format/Prazdna.md` | prázdný soubor (0 bajtů) | žádný pád, prázdná poznámka |
| `format/CRLF.md` | konce řádků CRLF, frontmatter a úkoly s `\r` | stejné výsledky jako s LF; při úpravě se konce řádků zachovají |
| `format/BOM.md` | UTF-8 BOM před frontmatterem | frontmatter se rozpozná |
| `format/Bez koncoveho radku.md` | poslední řádek (úkol) bez `\n` | úkol se najde, úprava nepřidá nic navíc |
| `format/Odkazy.md` | všechny řádky tabulky Odkazy: `[[Poznámka]]`, s textem, `#Nadpis`, `#^id`, `složka/Poznámka`, `[text](cesta.md)`; alias; přednost názvu souboru před aliasem; nejednoznačné a nevyřešené odkazy (poznámka, nadpis, blok, cesta, příloha, prázdný); odkazy na sebe; odkazy v kódu a escapované | vyřešené, nevyřešené a nejednoznačné se liší; v kódu a escapované nejsou odkazy |
| `format/Embedy.md` | `![[obrázek]]`, `\|300`, `![[x.pdf]]`, `#page=N` (včetně stránky mimo rozsah), `![[Poznámka]]`, `![[Poznámka#Nadpis]]`, `![alt](cesta)`, SVG, ZIP jako karta, příloha uložená vedle poznámky, nevyřešené embedy | šířka z `\|300`; ZIP je karta s ikonou |
| `format/Transkluze A.md`, `Transkluze B.md` | cyklus A → B → A | vykreslení se zastaví |
| `format/Transkluze hloubka 1.md` až `hloubka 4.md` | řetěz hloubky 4 | vloží se max. 3 úrovně |
| `format/Callouty.md` | všech 10 typů, aliasy, `-` a `+`, bez názvu, velká písmena, neznámý typ, vnořený callout, úkol a odkaz uvnitř, prázdný callout, obyčejná citace | neznámý typ se chová jako `note` |
| `format/Badge.md` | všech 7 barev, bez barvy, neznámá barva, pořadí tříd, dvě barvy, span bez `.badge`, escapovaný a kódový zápis | bez barvy šedá |
| `format/Tabulky.md` | GFM zarovnání, colspan (příklad z návrhu i v těle), rowspan `^^` (i přes více řádků), colspan + rowspan, `\|` v buňce, odkazy a badge v buňkách, nepravidelné počty buněk | viz 02 |
| `format/Graphviz a Markmap.md` | bloky `dot`, `graphviz` (včetně neplatného zdroje) a `markmap` |
| `format/Dalsi prvky.md` | `${toc}` (i v textu a kódu), mermaid (včetně neplatného), plantuml, KaTeX inline a blok (včetně neplatného a dolarů s mezerami), poznámky pod čarou (i bez definice), `==zvýraznění==`, `%%` komentáře (i víceřádkový s odkazem, tagem a úkolem uvnitř), blokové ID, bloky kódu (` ``` `, `~~~`), povolené a zakázané HTML (`<kbd>`, `<details>` vs. `<script>`, `<iframe>`) | skrytý komentář nic neindexuje |
| `format/Tagy.md` | platné tagy (pomlčka, podtržítko, číslice, hierarchie, diakritika), neplatné (číslice na začátku, samotné `#`, URL, uvnitř slova, kód, komentář) | musí začínat písmenem, nesmí být v URL ani v nadpisu |

### Přílohy (05)

| Soubor | Co testuje |
| --- | --- |
| `attachments/Kolo schema-2026-12-10-1530.png`, `...-2.png` | PNG, dvě přílohy ve stejné minutě (přípona `-2`), mezera v názvu |
| `attachments/Logo-2026-12-01-0900.svg` | SVG se skriptem uvnitř (musí se zobrazit přes `<img>` bez spuštění skriptu) |
| `attachments/Faktura-2026-11-30-1200.pdf` | jednostránkové PDF (`#page=1` platí, `#page=3` je mimo rozsah) |
| `attachments/Pohled zepředu-2026-12-02-0815.png` | diakritika a mezera v názvu přílohy |
| `attachments/Archiv-2026-09-01-1200.zip` | ostatní soubor jako karta |
| `attachments/Nepouzita-2026-10-01-0800.png` | příloha, na kterou nic neodkazuje (příkaz "Nepoužité přílohy") |
| `Projects/Kolo/attachments/Retez-2026-11-15-1700.png` | příloha vedle poznámky, kterou používá jen `Servis kola` (při přesunu poznámky se přesune s ní) |
| `format/attachments/Rám-2026-11-02-1000.png` | příloha vedle poznámky, odkaz bez cesty |

`Faktura-...pdf` a `Kolo schema-...png` používá víc poznámek, proto zůstanou při přesunu na místě.

## Struktura vaultu a odkazy

| Soubor | Co testuje |
| --- | --- |
| `Projects/Kolo/Plan.md`, `Projects/Zahrada/Plan.md` | dva soubory `Plan` (duplicitní název), tabulka s rowspan |
| `Projects/Kolo/Servis kola.md` | alias `Údržba kola`, nadpis s diakritikou `Výměna řetězu`, blok `^zaruka`, příloha vedle poznámky, `[[Plan]]` → nejbližší `Plan` ve stejné složce, úkoly z návrhu |
| `Projects/Kolo/Schuzky/Schuzka 2026-11-20.md` | `[[Plan]]` z podsložky → `Plan` v nadřazené složce; relativní odkaz `../Servis%20kola.md` |
| `Projects/Prehled projektu.md` | `[[Plan]]` se dvěma stejně vzdálenými shodami = nejednoznačný odkaz |
| `Areas/Sport.md` | alias `Servis kola` shodný s názvem jiné poznámky; opakování `every mon,thu` |
| `Resources/Český název s diakritikou.md` | diakritika a mezery v názvu souboru (NFC vs. NFD) |
| `Resources/Verze 1.2 návrhu.md` | tečka v názvu souboru |
| `Daily/2026/2026-12-09.md`, `2026-12-10.md` | denní poznámky, odkazy mezi nimi, úkoly s `done:` |

## Úkoly (07)

| Soubor | Co testuje |
| --- | --- |
| `tasks/Stavy.md` | tabulka Stavy (`[ ]`, `[@]`, `[x]`, `[X]`, `[-]`), odrážky `-`, `*`, `+`, `1.`, příklady z návrhu, hotový bez `done:`, otevřený s `done:`, řádky, které úkol nejsou (`[]`, `-[ ]`, `[ ]x`, `[y]`), prázdný text |
| `tasks/Terminy.md` | gramatika `termín`: s časem i bez, půlnoc, `23:59`, přestupný rok, termín na začátku, uprostřed, po termínu, dnes, hranice 14 dní; `@petr`, `@petrovi`, e-mail, `@` samotné, neplatné datum a čas, více termínů, termín v kódu |
| `tasks/Priority.md` | `!`, `!!`, `!!!` samostatně i uprostřed textu; "Hurá!", "Pozor!!", `!!!!`, `!` v URL a v kódu |
| `tasks/Opakovani.md` | všechny jednotky a množná čísla, `every 2 weeks`, `every mon,thu`, měsíc z 31., 29. 2., termín hluboko v minulosti, bez termínu, kombinace s časem, prioritou a tagem, dvojice "otevřený + hotový výskyt" (vzor pro synchronizaci), neplatná opakování |
| `tasks/Podukoly.md` | podúkoly (počet hotových 2/5), rodič hotový s nehotovým podúkolem, vnoření 4 úrovní, tabulátory, text pod úkolem, odstavec pod úkolem, podúkol bez rodiče, smíšené odrážky |
| `tasks/Okrajove pripady.md` | tokeny v libovolném pořadí, `done:` na začátku, úkol v citaci, v kódu, v komentáři, formátovaný text, emoji, dlouhý text, slova podobná tokenům (`done:` bez data, `every-day-guide`), `#1` (není tag), blokové ID, nadbytečné mezery a tabulátor |
| `tasks/Identita.md`, `tasks/Identita druha.md` | dva úkoly se stejným textem, stejný text s jiným termínem, bloková ID (stejné `^shrnuti` ve třech poznámkách), přesun úkolu mezi poznámkami, změna textu na stejné pozici |
| `tasks/Pohledy.md` | bloky `tasks` pro všechny pohledy (`today`, `overdue`, `upcoming`, `in-progress`, `no-date`, `tag`, `done`), klíče `folder`, `tag`, `priority`, `include`, `limit`, chyby (neznámý klíč, neznámý pohled, chybějící `view`, prázdný blok) a sada úkolů vůči 2026-12-10 pro ověření pohledů |
| `Projects/Kolo/Servis kola.md`, `Daily/...`, `format/Callouty.md` | úkoly v běžných poznámkách (`@2026-12-11 09:30 !!`, `every week #kolo`, `done:`), úkol v calloutu |

## Okrajové případy a jejich očekávání

Tyto případy původně návrh neřešil. Rozhodnutí je v PR [#26](https://github.com/note62/note62/pull/26) (úpravy `docs/02-format.md` a `docs/07-ukoly.md`, sekce "Upřesnění okrajových případů" a body v gramatice úkolů). Očekávání níže vychází z něj; do jeho sloučení jde o návrh.

| Případ | Očekávání (podle #26) | Kde |
| --- | --- | --- |
| Úkol v citaci nebo calloutu (`> - [ ] ...`) | je úkol | `tasks/Okrajove pripady.md`, `format/Callouty.md` |
| Úkol v bloku kódu nebo v komentáři `%% %%` | není úkol | `tasks/Okrajove pripady.md`, `format/Dalsi prvky.md` |
| Více termínů v jednom úkolu | platí první, další je text (editor varuje) | `tasks/Terminy.md` |
| Čas `9:30`, dvě mezery před časem | `9:30` je platný čas (zapisuje se `09:30`); dvě a více mezer = čas k termínu nepatří | `tasks/Terminy.md` |
| Termín slepený s textem (`@2026-12-11x`) | není termín (token končí mezerou, koncem řádku nebo `,;.)`) | `tasks/Terminy.md` |
| `!!!!`, `!` uvnitř slova nebo URL | není priorita | `tasks/Priority.md` |
| `Every Week`, `every 2` | velikost písmen nehraje roli; číslo bez jednotky není opakování | `tasks/Opakovani.md` |
| `#Zahrada` vs. `#zahrada` | stejný tag | `format/Tagy.md` |
| `#ff0000` | není tag (hex barva s aspoň jednou číslicí); `#face` je tag | `format/Tagy.md` |
| Neuzavřené `==`, `%%`, `$`, `$$` | obyčejný text | `format/Dalsi prvky.md` |
| `${toc}` mimo samostatný řádek | obyčejný text | `format/Dalsi prvky.md` |
| Callout neznámého typu a aliasy (`todo`, `check`, `faq`) | neznámý typ = `note` (typ se zobrazí v nadpisu); `todo` → `info`, `check` → `success`, `faq` → `question` | `format/Callouty.md` |
| `[[ Název ]]`, `[[Poznámka.md]]` | mezery kolem názvu a přípona `.md` se ignorují | `format/Odkazy.md` |
| Velikost písmen v odkazu (`[[servis kola]]`) | nerozlišuje se, přesná shoda má přednost | `format/Odkazy.md` |
| Dva stejně vzdálení kandidáti | vzdálenost = délka společného prefixu cesty; stejná délka = nejednoznačný odkaz | `Projects/Prehled projektu.md`, `format/Odkazy.md` |
