# 02 – Formát poznámek

Základ je GitHub Flavored Markdown (tabulky, přeškrtnutí, autolinky, footnotes navíc) s YAML frontmatterem. Rozšíření jsou zvolená tak, aby čistý text dával smysl i bez Note62 (GitHub, VS Code).

## Frontmatter

```yaml
---
type: project
status: active
tags: [kolo, servis]
aliases: [Note 62]
---
```

- Note62 frontmatter nevynucuje. Rozumí jen polím `tags`, `aliases`, `title` (přepíše název v seznamu) a `cssclasses` (třída pro náhled).
- V editoru je frontmatter zvýrazněný jako YAML. V náhledu se zobrazí jako sbalitelná tabulka vlastností, výchozí stav je sbalený (návrh).

## Odkazy

| Zápis | Význam |
| --- | --- |
| `[[Poznámka]]` | odkaz na poznámku podle názvu souboru (bez `.md`) |
| `[[Poznámka\|text]]` | odkaz s vlastním textem |
| `[[Poznámka#Nadpis]]` | odkaz na nadpis |
| `[[Poznámka#^id]]` | odkaz na blok označený `^id` na konci odstavce |
| `[[složka/Poznámka]]` | jednoznačný odkaz při duplicitním názvu |
| `[text](cesta/Poznámka.md)` | běžný Markdown odkaz, relativní cesta |

**Rozlišení cíle:** nejdřív přesná cesta, pak unikátní název souboru, pak `aliases` z frontmatteru. Při více shodách se vybere nejbližší poznámka ve stromu (stejná složka, potom nadřazené složky). Editor takový odkaz podtrhne jako nejednoznačný a nabídne doplnit cestu.

**Přejmenování a přesun:** aplikace upraví odkazy ve všech poznámkách, které na soubor odkazují (najde je přes index). Při přesunu do jiné složky přepočítá i **odchozí relativní odkazy přesouvané poznámky** (`[B](B.md)`, `![](attachments/x.png)`, `[[složka/Poznámka]]` s relativní cestou) vůči nové složce tak, aby mířily na stejné soubory jako před přesunem. Cíle se vezmou z indexu před přesunem, takže odkaz nikdy tiše nezačne mířit na jiný soubor se stejným názvem v cílové složce. Totéž platí pro přesun celé složky (odkazy uvnitř přesouvané složky mezi sebou se nemění). Před hromadnou změnou ukáže, kolik souborů se změní. Akci jde vrátit (⌘Z vrátí celé přejmenování).

## Vkládání (embed)

| Zápis | Výsledek v náhledu |
| --- | --- |
| `![[obrázek.png]]`, `![[obrázek.png\|300]]` | obrázek, volitelně šířka v px |
| `![[dokument.pdf]]`, `![[dokument.pdf#page=3]]` | PDF stránka / prohlížeč |
| `![[Poznámka]]`, `![[Poznámka#Nadpis]]` | vložený obsah jiné poznámky (transkluze), max. hloubka 3, cykly se zastaví |
| `![alt](cesta.png)` | běžný Markdown obrázek |

## Callouty

```markdown
> [!warning] Pozor
> Text calloutu.

> [!tip]- Sbalený callout
> Obsah se rozbalí kliknutím.
```

Typy: `note`, `info`, `tip`, `success`, `question`, `warning`, `danger`, `bug`, `example`, `quote`, plus aliasy (`hint` → `tip`, `error` → `danger` …). `-` = výchozí sbalený, `+` = výchozí rozbalený.

## Badge

`[text]{.badge .green}` – Pandoc bracketed spans. Barvy: `gray`, `blue`, `green`, `yellow`, `orange`, `red`, `purple`. Bez barvy šedá. V editoru se zobrazí jako barevný chip, dokud v něm není kurzor.

## Tabulky

MultiMarkdown rozšíření nad GFM tabulkou:

```markdown
| Fáze | Obsah        ||
| ---- | ---- | ----- |
| 1    | MVP  | Mac   |
| ^^   | Sync | CloudKit |
```

- Colspan: prázdná buňka za buňkou (`||`) ji spojí s předchozí.
- Rowspan: `^^` spojí buňku s buňkou nad ní.
- Editor: ⌥⌘T vloží tabulku, Tab / ⇧Tab přeskakuje buňky, příkaz „Zarovnat tabulku“ srovná sloupce mezerami.

## Další prvky

| Prvek | Zápis |
| --- | --- |
| Obsah | `${toc}` na samostatném řádku |
| Diagramy | bloky ` ```mermaid ` a ` ```plantuml ` |
| Matematika | `$x^2$` inline, `$$ … $$` blok (KaTeX) |
| Poznámky pod čarou | `text[^1]` + `[^1]: poznámka` |
| Zvýraznění | `==text==` |
| Komentář | `%% skrytý text %%`, v náhledu se nezobrazí |
| Úkoly | viz [07 – Úkoly](07-ukoly.md) |
| Pohled na úkoly | blok ` ```tasks ` (viz 07) |
| Tagy | `#tag`, `#oblast/podtag`; musí začínat písmenem, nesmí být součástí URL ani nadpisu `#` |

## Co se nepodporuje

- HTML se v náhledu sanitizuje (DOMPurify). Povolené jsou bezpečné značky (`<kbd>`, `<sub>`, `<sup>`, `<details>`, `<br>`), skripty ani iframe ne.
- Dotazovací jazyk nad poznámkami a úkoly – místo něj jsou pevné pohledy na úkoly (07).

## Upřesnění okrajových případů

| Případ | Pravidlo |
| --- | --- |
| Vzdálenost při rozlišení odkazu | kandidáti se řadí podle vzdálenosti složek od odkazující poznámky: počet kroků nahoru ke společnému předkovi plus počet kroků dolů ke kandidátovi – menší = bližší (z `A/Main` vyhraje `A/Local` nad `A/Deep/Local`). Dva kandidáti se stejnou vzdáleností = **nejednoznačný odkaz** |
| Velikost písmen v odkazech | rozlišení nerozlišuje velká a malá písmena; přesná shoda velikosti má přednost. Názvy se porovnávají po normalizaci Unicode NFC |
| `[[ Název ]]` | mezery kolem názvu (i kolem `\|` a `#`) se ignorují |
| `[[Poznámka.md]]` | přípona `.md` se ignoruje, odkaz vede na poznámku |
| Tagy a velikost písmen | `#Zahrada` a `#zahrada` jsou stejný tag; v seznamech se zobrazí v nejčastějším tvaru |
| Hex barva jako tag | `#` + 3, 4, 6 nebo 8 hexadecimálních znaků, mezi kterými je aspoň jedna číslice (`#ff0000`, `#1f6feb`), **není** tag. `#face` tag je |
| Neuzavřené `==`, `%%`, `$`, `$$` | obyčejný text, nic se nezvýrazní ani neskryje |
| `${toc}` mimo samostatný řádek | obyčejný text |
| Callout neznámého typu | vykreslí se jako `note`, typ se zobrazí v nadpisu |
| Aliasy calloutů | `abstract`, `summary`, `tldr`, `todo` → `info`; `hint` → `tip`; `check`, `done` → `success`; `help`, `faq` → `question`; `caution`, `attention` → `warning`; `error`, `fail`, `failure`, `missing` → `danger`; `cite` → `quote` |
| Odkazy, tagy, úkoly v kódu a v komentáři `%% %%` | nejsou to odkazy, tagy ani úkoly (neindexují se) |
| Rozměr a stránka u embedu | `![[a.png\|300]]` je šířka v px, `![[a.png\|300x200]]` šířka a výška; rozměr je poslední část za `\|`, text před ním je alt (`![[a.png\|popis\|300]]`). Rozměr platí jen u obrázků a PDF (podle přípony cíle); u poznámky, zvuku, videa a u běžného odkazu (`[[A\|300]]`) je to text. `#page=N` (N ≥ 1, i `#page=2&zoom=50`) je stránka jen u cíle s příponou `.pdf` (i v `[text](a.pdf#page=2)`); u poznámky (`[[Poznámka#page=3]]`) je to název nadpisu |
| Neplatný frontmatter | frontmatter je jen na úplném začátku (za volitelným BOM), uzavřený `---` nebo `...` bez odsazení; neuzavřený je obyčejný text. Neplatný YAML (včetně opakovaného klíče, tabulátoru a jiného než slovníku) = chyba s řádkem a sloupcem, poznámka se zobrazí a indexuje s prázdnými vlastnostmi, tělo se zpracuje normálně. Hodnoty jsou typované (text, číslo, ano/ne, datum, seznam, slovník); klíč je text tak, jak je zapsaný |
| `tags` ve frontmatteru | seznam nebo řetězec oddělený čárkami či mezerami; `#` na začátku se ignoruje, zapisují se v NFC a musí začínat písmenem jako tagy v textu. `aliases` je seznam, nebo jeden alias |
| Blokové ID `^id` | jen na konci odstavce, položky seznamu nebo řádku citace; `id` tvoří písmena, číslice a `-`. Jinde (uprostřed věty, v kódu, v komentáři, v odkazu) to je obyčejný text |
| Vnořené callouty | callout začíná citací `> [!typ]`; vnořený callout (`> > [!tip]`) je samostatný a končí s řádky, které mají aspoň tolik `>` |

