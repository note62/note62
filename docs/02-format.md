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
