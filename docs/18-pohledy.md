# 18 – Pohledy: tabulka, kanban, kalendář

Pohledy zobrazují poznámky a úkoly jinak než jako seznam. Zdrojem pravdy jsou vždy soubory: úprava v pohledu se zapíše do Markdownu (frontmatter nebo řádek úkolu). Pohledy nemají dotazovací jazyk, jen pevnou sadu nastavení.

## Kde pohledy žijí

- **V levém panelu** v sekci Pohledy (uložené pohledy).
- **V poznámce** jako blok, který se v náhledu vykreslí interaktivně (stejně jako ` ```tasks ` v 07):

````markdown
```view
type: table
source: folder:Projects
columns: [title, status, area, modified]
filter: status != done
sort: modified desc
```
````

- Uložené pohledy jsou soubory `.note62/views/<název>.json` (synchronizují se), takže je vidí všechna zařízení.

## Tabulkový pohled

Složka nebo tag jako tabulka podle vlastností z frontmatteru.

- **Zdroj:** `folder:<cesta>` (volitelně i podsložky), `tag:<tag>`, nebo kombinace.
- **Sloupce:** libovolné klíče z frontmatteru + vestavěné: `title`, `path`, `created`, `modified`, `size`, `tags`, `tasks` (otevřené / celkem), `links` (počet zpětných odkazů).
- **Typy hodnot:** text, číslo, datum, ano/ne, seznam, odkaz `[[…]]`. Typ se odvodí z hodnot, jde ho nastavit ve sloupci.
- **Filtry:** jednoduché podmínky spojené „a zároveň“: `=`, `!=`, `obsahuje`, `je prázdné`, `<`, `>`, pro data i relativně (`za posledních 7 dní`). Žádné výrazy ani funkce.
- **Řazení** podle sloupců, **seskupení** podle jednoho sloupce, **součty** pro čísla (součet, průměr, počet).
- **Úpravy přímo v tabulce:** změna hodnoty se zapíše do frontmatteru poznámky (zachová se pořadí klíčů a formátování YAML, mění se jen daná hodnota). Nový řádek = nová poznámka ve zdrojové složce (volitelně ze šablony).
- Hromadná úprava: výběr více řádků → nastavit hodnotu.
- Výkon: hodnoty se čtou z indexu (frontmatter je v tabulce `notes` jako JSON), ne ze souborů.

## Kanban

- **Úkoly:** sloupce podle stavu (Otevřené / Rozpracované / Hotové) nebo podle tagu (`#k-udělání`, `#čeká` …). Přetažení karty změní stav nebo tag v řádku úkolu.
- **Poznámky:** sloupce podle hodnoty vlastnosti z frontmatteru (např. `status: idea | active | done`). Přetažení změní hodnotu ve frontmatteru. Hodí se pro projekty, články, nápady.
- Karta ukazuje text / název, termín (chip), prioritu, tagy, odkaz na zdrojovou poznámku. Klik otevře poznámku na místě.
- Limit počtu karet ve sloupci (WIP) volitelně s upozorněním.
- Pořadí karet ve sloupci: podle termínu a priority (návrh). Ruční pořadí by vyžadovalo ukládat pořadí mimo Markdown – otevřená otázka.

## Kalendář úkolů

- **Týden a měsíc**, na iPhonu den a seznam. Úkoly podle `@datum`, úkoly s časem na časové ose, bez času nahoře v řádku dne.
- **Přetažení** úkolu na jiný den / čas přepíše `@datum` v řádku úkolu. Přetažení z pohledu „Bez termínu“ termín přidá.
- Opakované úkoly: zobrazí se nejbližší výskyt a další budoucí výskyty šedě (jen náhled, v souboru je jeden řádek).
- V kalendáři jsou vidět i dny s denní poznámkou (tečka), klik otevře denní poznámku.
- Volitelně překrytí událostmi ze systémového kalendáře (EventKit, jen čtení) – aby šlo plánovat úkoly kolem schůzek.

## Na iOS

- Tabulka: na iPhonu jako seznam karet s vybranými sloupci, plná tabulka na iPadu.
- Kanban: vodorovné posouvání sloupců, přetažení dlouhým stiskem.
- Kalendář: den / týden, přetažení dlouhým stiskem.
