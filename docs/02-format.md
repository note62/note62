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

- Note62 frontmatter nevynucuje. Rozumí jen polím `tags`, `aliases`, `title` (přepíše název v seznamu), `cssclasses` (třída pro náhled; zatím není: kód ji čte, ale náhled ji na prvek nepřidává), `task_area` (oblast úkolů poznámky) a `task_scope` (`local` vyřadí úkoly poznámky z přehledů), obojí viz [07](07-ukoly.md). V kódu zná `MarkdownKit.Frontmatter` jen `title`, `tags`, `aliases` a `cssclasses`; `task_area` čte TasksKit z hodnot vlastností a `task_scope` čte IndexKit při indexaci poznámky.
- V editoru je frontmatter zvýrazněný jako YAML. V náhledu se zobrazí jako sbalitelná tabulka vlastností, výchozí stav je sbalený (návrh).
- `note62-id` is the stable ID of the note, see below. It is not a property: the editor shows its line, the Properties tab and the preview do not.

### Stable note ID (#1028)

```yaml
---
note62-id: 3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b
---
```

Every note can have a stable ID that is the same on every device and survives renames and moves. It lives in the file, so it travels with it (sync, backup, Finder, other editors). The key is namespaced, so a property `id` of the user is never touched. Links that use the ID (calendar, Copy Link, agents) come in later issues; they use the ID only and do not fall back to the path.

- **Valid:** exactly one top level key `note62-id` (plain or quoted) whose value is a UUID in its canonical form `8-4-4-4-12` written on the key line, as a plain or quoted string; the app writes it in lowercase, upper case is read as the same ID. `MarkdownKit` reads it as `Frontmatter.noteIDState` (`missing`, `valid`, `invalid`).
- **Missing:** no key, or no frontmatter. The note is fully usable.
- **Invalid:** the key is there but the value is not a UUID (a number, a list, a map, empty text, text with spaces around the UUID, a block scalar), the key is repeated (which also makes the YAML invalid), or the YAML around it cannot be read. Treated as missing. A key nested under another key is not the ID. A top level mapping indented as a whole and a flow mapping (`{note62-id: …, title: A}`) are read like any other.
- **Edited by hand:** a valid new value is simply the new ID; links to the old one no longer find the note. A deleted line, a value that is not valid and an ID pasted from another note are repaired when the note is saved (**Repair at save**).
- **Copies:** several notes can have the same ID (a file copied in Finder, restored from a backup). The index answers a lookup with the note whose path sorts first by its bytes (details in [01](01-architektura.md#index-indexkit)); every device that sees the same files picks the same note.
- **Visible in the editor, hidden elsewhere:** the editor shows the line like any other line of the frontmatter. `Frontmatter.hiddenNoteIDLines` gives the line of a valid ID and of a frontmatter that holds nothing else (blank lines aside); the other parts of the app leave these lines out. The Properties tab does not list it and does not accept it as the name of a new property; editing other properties keeps its line byte for byte, and removing the last visible property leaves the frontmatter with the ID. The preview and the exports (HTML, PDF, DOCX, clipboard) do not show the frontmatter at all. Word, character and line counts in the status bar, the full-text search and its snippets, and the stored properties in the index leave it out. An ID that is not valid is not left out: the user sees what is wrong. An ID in a flow mapping is not left out either (its line holds other properties), so the search finds it there. A full-text index made before the ID existed in the index drops these lines from its stored text when it is upgraded, without reading the files again.
- **Writing:** opening or reading a note never writes. A note gets an ID, and an invalid or duplicate one is repaired, only when the app saves the note after an edit or when an agent writes it through the app; never in the background, and there is no bulk migration.
- **New notes:** every way the app creates a Markdown note writes a new random ID (UUIDv4) with it: a new note (also from a link and from Shortcuts), a note from a template, the daily note (also with its template), a capture (Quick Capture, a voice note, a web clip, a task captured into a note that is not there yet), the empty note the quick note desk leaves when it opens in the window, a saved agent conversation, a Markdown file copied in from outside the vault (an external file, `.md` files dropped on a folder) and a note an agent creates. The new note never takes the ID of its template or of the file it copies: a copy that kept the ID would be a second note with the same ID. The caret line of a template moves past the lines the ID adds. The quick note desk neither shows nor assigns the ID: a note its first save creates gets a random one, a note that is already there keeps its ID (the desk shows its frontmatter as it is) and a note without one gets none. The desk does not show the line of the ID it gave; its saves keep it. A desk that hides the whole frontmatter is #1075. `AGENTS.md` and the files of the agent wizard get no ID.
- **Agent writes:** a rewrite through MCP (`write_note`, `edit_note`, `append_to_note` and the other write tools) and an applied edit proposal keep the valid ID of the note when the new text drops its line or holds no valid ID; a valid ID in the new text is the new ID (like an edit by hand). Only the MCP server inside the app (`NoteWriteConfiguration.assignsStableIDs`) also gives IDs: a random one to a note it creates and the one derived from the path to a note without one it rewrites. `note62d` and `note62-mcp` only keep an ID and never assign one, so a server cannot write an ID a device has not seen yet. An applied create proposal gives a random ID when its text has none.
- **Shown on open:** when the app opens a Markdown note in the editor (also a locked one, not a diagram source or a data file, and not in the quick note desk), the editor shows it with the ID it will get: its valid ID, else one derived from its path. This is not an edit: the note is not unsaved, nothing is saved by itself, and a change from disk or switching notes writes nothing. The first save after a real edit writes it. Once the index is ready (a note opened while it is still being built asks it when the build finishes) it is asked who else holds the ID; when a note whose path sorts first (the rule of **Copies**) holds it, this note takes the ID derived for a copy instead (shown at once while nothing is unsaved, otherwise written by the next save). A key that is not valid is replaced by one key line in place of the first; without a frontmatter one is added at the top; the rest of the frontmatter stays byte for byte. Line numbers of the file (search results, backlinks, tasks in views) are turned into lines of the editor across the added lines.
- **Repair at save:** a save after an edit writes a valid ID: it keeps a valid one, otherwise it takes the one derived from its path. After the save the index is asked about an ID it was not asked about (one pasted from another note); when a note whose path sorts first holds it, the editor takes the ID derived for a copy as an edit of the app (a separate step of undo; the undo history stays) while nothing is unsaved, and the autosave writes it; when something is unsaved, the next save writes it. The editor gets the same text as the disk, as a separate step of undo. A text that undo or redo made is saved as it is: otherwise ⌘Z of the repair would be undone by the save right after it (a ⌘Z that seems to do nothing, and redo lost). The next real edit repairs it again. A file left without a valid ID by such an undo for a moment is accepted; links do not fall back to the path for it.
- **Derived values:** a UUIDv5 (RFC 9562, SHA-1) in the namespace `5b0e6f1c-3d2a-4c8e-9f71-2a6d8b4e0c93` of `path:<path>` (the path in NFC) for a note without a valid ID, and of `copy:<old ID in lowercase>:<path>` for a copy. Two devices that save the same file give it the same bytes, so sync sees no conflict. The vault ID is not part of it: it may still differ between devices (#1026). A note moved after it was saved keeps its ID; a new note at its old path derives the same one and becomes a copy, which the rule of **Copies** resolves.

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

**Soubory z jiných editorů (BOM, CRLF):** poznámka, která má BOM nebo konce řádků CRLF, si je při ukládání ponechá; aplikace mění jen to, co uživatel upravil. Nové soubory vznikají v UTF-8 bez BOM s `\n`. Smíšené konce řádků v jednom souboru se zachovají po řádcích a nově vložené řádky mají konec, který převažuje (při shodě ten první v souboru). Konec souboru: neprázdná poznámka končí právě jedním koncem řádku, jen poznámka, která konec posledního řádku neměla, ho nedostane (dokud ho uživatel nepřidá). Podrobnosti a seznam zápisových cest jsou v [01](01-architektura.md#ukládání).

**Přejmenování a přesun:** aplikace upraví odkazy ve všech poznámkách, které na soubor odkazují (najde je přes index). Při přesunu do jiné složky přepočítá i **odchozí relativní odkazy přesouvané poznámky** (`[B](B.md)`, `![](attachments/x.png)`, `[[složka/Poznámka]]` s relativní cestou) vůči nové složce tak, aby mířily na stejné soubory jako před přesunem. Cíle se vezmou z indexu před přesunem, takže odkaz nikdy tiše nezačne mířit na jiný soubor se stejným názvem v cílové složce. Totéž platí pro přesun celé složky (odkazy uvnitř přesouvané složky mezi sebou se nemění). Před hromadnou změnou ukáže, kolik souborů se změní. Akci jde vrátit (⌘Z vrátí celé přejmenování).

**Jak se odkaz přepíše** (implementace `LinkRefactor`, IndexKit):

- Mění se jen cesta v odkazu. Alias (`|text`), kotva (`#Nadpis`, `#^id`), velikost vložení, titulek Markdown odkazu, `.md` na konci a styl (wiki / Markdown, relativní / od kořene) zůstanou. Odkazy v kódu (blok i inline), v komentářích `%% %%` a externí URL se nemění; neměnný soubor se nepřepisuje a zbytek textu (konce řádků, BOM) zůstane bajt po bajtu.
- Odkaz se přepíše, jen když by po změně už nemířil na stejný soubor jako před ní. Odkaz přes `aliases` a odkaz, který po změně pořád najde totéž, se nemění. Neplatné a nejednoznačné odkazy se nemění; nevyřešený Markdown odkaz přesouvané poznámky mířící na neexistující soubor dál míří na totéž (neexistující) místo.
- Jméno bez cesty zůstane jménem. Když by po změně našlo jiný soubor (nově vzniklá shoda názvů, změněná vzdálenost) nebo by bylo nejednoznačné, přidá se cesta po jedné složce zprava, nejmenší, která mířící soubor určí. Odkaz, který cestu měl, ji neztratí (nikdy není kratší než zapsaný) a přizpůsobí se novému jménu (`[[A/Todo]]` → `[[A/Hotovo]]`).
- Relativní odkazy (`[B](B.md)`, `![](attachments/x.png)`, `[[../B]]`) se přepočítají vůči nové složce poznámky; relativní wikilink vždy zůstane s `./` nebo `../`. Markdown odkaz se zakóduje jako původní (procenta u mezer a závorek; české znaky jen když byly zakódované i předtím; `<…>` zůstane).
- Název, který nejde zapsat do wikilinku (`|`, `#`, `[`, `]`), se ohlásí jako varování a odkaz se nezmění.
- Při změně jen velikosti písmen v názvu (`Notes` → `notes`, `note.md` → `Note.md`) se odkazy na přejmenovanou položku přepíšou na nové psaní, i když by se bez ohledu na velikost písmen našly pořád (jiné nástroje a souborové systémy ji rozlišují). Odkazy podle jména (`[[A]]`) se nemění, ty velikost cesty neobsahují.
- Název, který by v textu poznámky četl parser jinak (`%%` začíná komentář, zpětný apostrof může spárovat s jiným do kódu), se do wikilinku nezapíše a plán to ohlásí jako `cannotKeepLink`; v Markdown odkazu se zakóduje (`%25`, `%60`). V cíli Markdown odkazu se kódují i `|` (tabulky) a `&` (HTML entity). Kdyby se přepsaná poznámka přesto četla jinak, než má, plán ji nepřepíše a ohlásí varování, nespadne.
- Před zápisem plán ověří, že nově zapsaný odkaz po přečtení míří, kam má. Plán (`LinkChangePlan`) obsahuje přesuny, počet dotčených poznámek a odkazů a varování; zápis kontroluje, že se poznámky od plánu nezměnily.

## Vkládání (embed)

| Zápis | Výsledek v náhledu |
| --- | --- |
| `![[obrázek.png]]`, `![[obrázek.png\|300]]` | obrázek, volitelně šířka v px |
| `![[dokument.pdf]]`, `![[dokument.pdf#page=3]]` | PDF stránka / prohlížeč |
| `![[tok.puml]]`, `![[tok.mermaid]]` | diagram ze souboru (`.mermaid`, `.mmd`, `.puml`, `.plantuml`, [05](05-prilohy.md)); přípona se píše vždy, název bez přípony je poznámka |
| `![[Poznámka]]`, `![[Poznámka#Nadpis]]` | vložený obsah jiné poznámky (transkluze), max. hloubka 3, cykly se zastaví |
| `![alt](cesta.png)` | běžný Markdown obrázek |

## Callouty

```markdown
> [!warning] Pozor
> Text calloutu.

> [!tip]- Sbalený callout
> Obsah se rozbalí kliknutím.

> [!Něco]{.red.home}- Vlastní název, barva, ikona a nadpis
> Text.
```

Zápis je `[!název]{…}`, pak volitelné `+` / `-` a volitelný nadpis, v tomto pořadí. Za `]` (nebo za `}`) musí být mezera nebo konec řádku.

- **Název** je libovolný text bez `]` a bez odřádkování (mezery, diakritika). Vestavěné typy a aliasy se poznají bez ohledu na velikost písmen. Jiný název je callout **s vlastním názvem**: výchozí barva jako `note`, bez ikony, nadpis je název, jak je napsaný. Vlastní typy platné pro celý vault neexistují, vše se píše v textu poznámky.
- **`{…}` hned za `]`** nese třídy oddělené tečkou (`{.red.home}`), přijme se i zápis s mezerou (`{.red .home}`). Na pořadí nezáleží, platí nejvýš jedna barva a jedna ikona (první z každé). Neznámá třída se ignoruje a `{…}` se nikdy nezobrazí.
  - **Barva** je název z palety štítků: `gray`, `blue`, `green`, `yellow`, `orange`, `red`, `purple`. Bez barvy v `{…}` platí výchozí barva typu.
  - **Ikona** je název ikony Lucide z pevné sady (níže). Bez `{…}` má vestavěný typ svou výchozí ikonu; **s `{…}` je ikona jen ta, kterou závorka uvádí**: `{}` a `{.blue}` jsou bez ikony, `{.home}` má ikonu home.
- `-` = výchozí sbalený, `+` = výchozí rozbalený.

| Zápis | Výsledek |
| --- | --- |
| `[!tip]` | zelený, výchozí ikona tipu |
| `[!tip]{}` | zelený, bez ikony |
| `[!tip]{.blue}` | modrý, bez ikony |
| `[!tip]{.home}` | zelený, ikona home |
| `[!tip]{.blue.home}` | modrý, ikona home |
| `[!Něco]{.red.home}` | vlastní název „Něco“, červený, ikona home |
| `[!Něco]{.red.home}- Nadpis` | totéž, sbalený a s vlastním nadpisem |

### Vestavěné typy

| Typ | Barva | Ikona | Název bez nadpisu |
| --- | --- | --- | --- |
| `note` | `blue` | `pencil` | Poznámka |
| `info` | `blue` | `info` | Informace |
| `tip` | `green` | `lightbulb` | Tip |
| `success` | `green` | `circle-check` | Hotovo |
| `question` | `yellow` | `circle-help` | Otázka |
| `warning` | `orange` | `triangle-alert` | Pozor |
| `danger` | `red` | `zap` | Nebezpečí |
| `bug` | `red` | `bug` | Chyba |
| `example` | `purple` | `list` | Příklad |
| `quote` | `gray` | `quote` | Citát |
| `you` | `blue` | `user` | Ty |
| `agent` | `purple` | `bot` | Agent |

`you` a `agent` slouží k uložení konverzace s agentem do poznámky: střídající se callouty, co napsal uživatel a co odpověděl agent. Ukládání z panelu agenta (#590) je popsané v [08](08-agent.md), formát je níže. Aliasy (viz „Hraniční případy“) mají barvu a ikonu svého typu.

### Konverzace s agentem

Uložená konverzace je poznámka s frontmatterem, nadpisem a calloutem pro každou zprávu. Frontmatter (`type`, `agent`, `created` jako časové razítko ISO 8601 s posunem) umožní konverzace hledat a filtrovat v pohledech; hodnota `agent` je v uvozovkách, takže ji žádný název agenta nerozbije.

```markdown
---
type: agent-conversation
agent: "Claude Code"
created: 2026-12-13T22:45:00+01:00
---

# Konverzace s Claude Code

> [!you] Vy
> Shrň mi poznámku Projekt X.

> [!agent] Claude Code
> Poznámka popisuje…
>
> - Přečetl poznámku „Projekt X“
```

Obsah zprávy se do calloutu vkládá tak, aby z něj nic nevytvořilo další callout, neukončilo callout, nic neskrylo a nepřineslo HTML, a aby editor i náhled četly totéž. Pravidlo nemá výjimku, která by závisela na tom, jak text přečte jeden z parserů (MarkdownKit a markdown-it se na okrajích rozcházejí: `>` za čtyřmi mezerami, oplocení v odrážce a citaci, líné řádky):

- **Kód je jen to, co jako kód zapíše export.** Blok kódu v oplocení na řádku bez `>` (i za odrážkou a odsazený) se zapíše znovu v jediném tvaru, který každý parser čte stejně: oplocení z backticků na okraji calloutu, delší než každý běh backticků v kódu, vždy uzavřené a bez info řetězce. Info řetězec (jazyk) je řádek textu nad blokem, takže zpráva nevykreslí diagram, seznam úkolů ani pohled do vaultu a neschová v něm slovo. Řádky kódu zůstanou, jak jsou.
- **Každý jiný řádek je text a escapuje se**, ať ho parser vezme za odstavec, odsazený kód nebo oplocení v citaci: escapovaný text je bezpečný jako Markdown a jako kód jen ukáže zpětné lomítko navíc. Za značkami citace a odrážek a za mezerami na začátku řádku se escapuje `[!` (callout) a oplocení. V celém řádku se escapuje každé `$` (vzorec: KaTeX umí text skrýt a blok `$$` zahodí, co je za jeho koncem), každé `%` v běhu dvou a více (skrytý komentář), každé `<` před písmenem, `/`, `!` nebo `?` (surové HTML), `:` za `]` (definice odkazu nebo poznámky pod čarou, i s návěštím přes víc řádků), `{` za `]` (span s třídami), `^` před `[` (poznámka pod čarou v řádku, kterou náhled přesune pod callouty) a `!` před `[[` (vložená poznámka, která může mít callouty). Každá z těch konstrukcí potřebuje jeden znak nebo dva vedle sebe, takže escapování nezávisí na tom, kde parser něco začne nebo skončí.
- **Hloubka:** značka citace nebo odrážky od 40. sloupce řádku se escapuje. Každá úroveň vnoření zabere aspoň sloupec, takže se text zprávy nevnoří hlouběji než asi o 40 úrovní (markdown-it bloky od 100 úrovní nevykreslí).
- Každý řádek začíná `> ` (prázdný je `>`), všechny druhy odřádkování jsou `\n`, tabulátory jsou mezery a za řádkem s typem je vždy prázdné `>`.

Podrobnosti a testy viz [08](08-agent.md).

**Cena.** Je to vědomá cena za to, že se nic nerozhoduje podle názoru jednoho parseru: kód v řádku (`` `<b>` ``) a odsazený kód můžou ukázat zpětné lomítko navíc (`\<b>`); vzorce, diagramy a bloky úkolů a pohledů ze zprávy jsou text a kód; blok kódu v citaci zprávy je text; odrážka, která začíná oplocením, ztratí značku (kód je pod ní na okraji calloutu). Odkazy, wikilinky a úkoly `- [ ]` zůstávají, jak jsou, takže cíl odkazu a wikilinku s aliasem náhled ukáže jako v každé poznámce až u odkazu.

### Ikony calloutů

Pevná sada ikon [Lucide](https://lucide.dev) (verze v `Packages/IconKit/LUCIDE_VERSION`), názvy v zápisu jsou názvy Lucide: `home`, `user`, `users`, `bot`, `star`, `heart`, `flag`, `bookmark`, `calendar`, `clock`, `lightbulb`, `flame`, `zap`, `check`, `x`, `triangle-alert`, `circle-alert`, `info`, `circle-help`, `book`, `code`, `link`, `map-pin`, `mail`, `phone`, `camera`, `music`, `banknote`, `shopping-cart`, `gift`, `lock`, `key`, `bug`, `rocket`, `target`, `trophy`, `coffee`, `pencil`, `list`, `quote`, `circle-check`, `circle-x`, `octagon-x`, `shield`, `thumbs-up`, `thumbs-down`, `eye`, `search`, `settings`, `wrench`, `tag`, `pin`, `bell`, `globe`, `message-square`, `brain`, `sparkles`, `clipboard`, `file-text`, `folder`, `graduation-cap`, `hourglass`, `party-popper`, `flask-conical`, `scale`, `puzzle`, `compass`, `database`, `terminal`, `wallet`.

Seznam je jeden, v `CalloutVocabulary` (`MarkdownKit`); ikony pro náhled (`Web/src/plugins/callout-icons.js`) vznikají z téže verze Lucide skriptem `scripts/import-lucide.py`, který hlídá `--check` i testy (obě sady musí být shodné).

### Kompatibilita

Obsidian `{…}` nezná (v nadpisu ukáže text `{.red}`), název s mezerou nepozná jako callout a `[!you]` / `[!agent]` vykreslí jako neznámý typ. Stejně jako u štítků je to přijatelné.

## Badge

`[text]{.badge .green}` – Pandoc bracketed spans. Barvy: `gray`, `blue`, `green`, `yellow`, `orange`, `red`, `purple`. Bez barvy šedá. V editoru se zobrazí jako barevný chip, dokud v něm není kurzor. Vkládá se příkazem „Vložit štítek“ nebo `/` a „Štítek“ (nabídka barev), barvu změní klik na štítek, viz [03](03-editor.md). Třídy calloutů (`callout`, `callout-…`) span nedostane, takže se nevydává za callout ani jeho titulek.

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
- Šířka sloupců: náhled (i export do HTML, PDF a Wordu) bere doporučený podíl šířek jen z položky `width(n)` v pokynech `<!-- table` ([22](22-tabulky.md#šířka-sloupců)). `width(1)` a `width(2)` je 1 : 2; sloupce bez `width` dostanou podíl 1, má-li `width` aspoň jeden sloupec. Neplatná hodnota (`width(0)`, `width(x)`) se přeskočí. Náhled pak přidá `<colgroup>` s procenty a tabulka vyplní šířku textu. **Oddělovací řádek šířku neovlivňuje** (`|---|------|` ani `|---|---|` nic nemění), bez `width` je rozložení automatické podle obsahu. Šířka je jen doporučená: v úzkém okně se sloupce zmenší ve stejném poměru a obsah buněk se zalamuje. GitHub a VS Code pokyny (komentář) ani šířky nevidí.
- Typy sloupců: řádek pokynů `<!-- table` může sloupci dát typ (`number`, `money(KÓD)`, `percent`, `date`, `bool`); náhled pak píše hodnoty podle locale, nečitelnou hodnotu nechá, jak je napsaná, s tečkovaným podtržením, a nejvýš 1 000 řádků a 100 sloupců ([22](22-tabulky.md#typy-a-formáty)). Bez typu je sloupec text, z obsahu buněk se nic neodvozuje. GitHub a VS Code pokyny nevidí, tabulka je tam obyčejná.
- Editor: ⌥⌘T vloží tabulku, Tab / ⇧Tab přeskakuje buňky, příkaz „Zarovnat tabulku“ srovná sloupce mezerami.
- Řádky: ⌥⌘↩ / ⇧⌥⌘↩ vloží řádek pod / nad, ⌥⌘⌫ ho smaže, Enter na konci posledního řádku a Tab v poslední buňce přidají řádek ([03](03-editor.md), „Řádky tabulky“); tabulka se přitom nezarovnává.
- Příkaz „Zarovnat tabulku“ (paleta příkazů, `EditorSession.alignTable()`, čistá funkce `TableAlign` v EditorKit) srovná tabulku pod kurzorem jedním krokem zpět a kurzor nechá ve stejné buňce:
  - Doplňuje jen mezery. Pomlčky a dvojtečky v buňkách oddělovacího řádku zůstanou, jak jsou, takže příkaz mění co nejmíň (délka pomlček šířku v náhledu neovlivňuje, viz výše). Oddělovač se proto doplní mezerami za pomlčky (u `---:` před ně, u `:---:` na obě strany), ne dalšími pomlčkami.
  - Text buňky se zarovná podle dvojteček oddělovače (vlevo, vpravo, na střed; bez dvojteček vlevo), včetně záhlaví. Řádky bez okrajových `|` je dostanou.
  - Šířka znaků se počítá ve sloupcích neproporcionálního písma: běžné znaky i s diakritikou (i rozloženou na základní znak a kombinující) jedna, široké znaky (CJK, hangul) a emoji (včetně vlajek, rodin a emoji s `U+FE0F`) dvě, kombinující a neviditelné znaky nula. V proporcionálním písmu jde o přiblížení.
  - `\|` buňku nedělí a svislítko uvnitř kódu (`` `a|b` ``, úsek mezi stejně dlouhými řadami zpětných apostrofů) taky ne, jako v náhledu; kód uvnitř buňky se tedy nikdy nerozdělí ani nedoplní mezerami. Zpětný apostrof bez dvojice je obyčejný znak.
  - Zpětné lomítko (jedno či víc) před svislítkem ho escapuje (`\\|` taky), jako v náhledu. Svislítko v kódu záhlaví (`` `a|b` ``) tabulku nezruší.
  - Řádek začínající prázdnou buňkou (`|| x |`) zůstane beze změny a do šířek sloupců se nepočítá.
  - Colspan (`||`) zůstane bez mezer a buňka před ním se doplní na šířku všech sloupců, které spojuje; je-li text delší, poslední z nich se rozšíří.
  - Řádek s chybějícími buňkami je nedoplňuje (prázdná buňka na konci by se stala colspanem), řádek s přebývajícími buňkami je zachová všechny.
  - Tabulka v ohrazeném bloku kódu, ve frontmatteru, v citaci nebo odsazená o čtyři a víc mezer se nezarovnává; stejně tak už zarovnaná tabulka (příkaz nic nezmění). Tabulku ukončí nadpis nebo položka seznamu hned za posledním řádkem a zůstanou, jak jsou. Totéž platí pro titulek tabulky (`[Titulek]`, `[Titulek][id]`). Tabulka s víceřádkovým řádkem (řádek končící zpětným lomítkem) se nezarovnává vůbec. Řádky uvnitř uzavřeného bloku `$$` jsou matematika, ne tabulka, a v HTML bloku (`<pre>`, `<div>` a další blokové značky, `<!-- -->`) se tabulka nehledá. Co je tabulka, určuje tokenizér z MarkdownKit (stejně jako zvýrazňování v editoru), jen oddělovač začínající jednou pomlčkou a mezerou (`- | -`) se čte jako oddělovač tabulky, jak to dělá náhled.

## Další prvky

| Prvek | Zápis |
| --- | --- |
| Obsah | `${toc}` na samostatném řádku |
| Diagramy | bloky ` ```mermaid `, ` ```plantuml `, ` ```dot ` (nebo ` ```graphviz `, Graphviz) a ` ```markmap ` (osnova z nadpisů a odrážek se vykreslí jako myšlenková mapa); v PlantUML funguje `!include` souboru z vaultu a přibalené knihovny C4 (`!include <C4/C4_Container>`), viz [04](04-nahled.md) |
| Matematika | `$x^2$` inline, `$$ … $$` blok (KaTeX) |
| Poznámky pod čarou | `text[^1]` + `[^1]: poznámka` |
| Zvýraznění | `==text==` |
| Komentář | `%% skrytý text %%`, v náhledu se nezobrazí |
| Úkoly | viz [07 – Úkoly](07-ukoly.md) |
| Pohled na úkoly | blok ` ```tasks ` (viz 07) |
| Tagy | `#tag`, `#oblast/podtag`; musí začínat písmenem, nesmí být součástí URL ani nadpisu `#` |

## Konce řádků

CommonMark spojí řádky odstavce do jednoho (jednoduchý konec řádku je „měkké zalomení“, tedy mezera). Obsidian ve výchozím stavu naopak každý konec řádku zobrazí. Note62 se chová jako Obsidian: **náhled i export (HTML, PDF, Word, tisk) kreslí jednoduchý konec řádku jako `<br>`**, včetně vložených poznámek (`![[…]]`) a nadpisů setext. Odstavec se pořád ukončuje prázdným řádkem a tvrdé zalomení (dvě mezery nebo `\` na konci řádku) funguje stejně.

V Nastavení › Editor je přepínač **Striktní zalomení řádků** (výchozí vypnuto, uložené v `editorStrictLineBreaks`). Zapnutý vrací chování CommonMarku: jednoduchý konec řádku je mezera. Mění se jen vykreslení: soubor se nemění a tokeny `MarkdownKit` (konformní testy CommonMarku, sekce Soft line breaks) zůstávají stejné, protože zalomení řeší až vykreslovač náhledu (`strictLineBreaks` v prostředí stránky, [04](04-nahled.md)).

## Text direction

Paragraphs in right-to-left scripts (Arabic, Hebrew, Persian, …) are shown right to left (#806). The direction is decided **for every paragraph on its own, automatically**, from its text: nothing is written into the file, there is no setting and no switch for a note or a vault, so the note looks the same in other apps. Czech and English notes behave exactly as before.

- **The rule** (`MarkdownKit.TextDirection`, `Web/src/direction.js`, the same cases in `Web/test/fixtures/text-direction.json` for both): a word goes with the direction most of its letters have, and a paragraph with the direction most of its words have, so `iPhone 15 هو هاتف جديد` is right to left although it starts with a Latin letter. A tie goes to the direction of the first letter. Digits, punctuation and marks have no direction; a paragraph without a letter (empty, only numbers) follows the block around it.
- A block that holds others (a list, a list item, a quote, a callout, a table) goes with all the words inside it; a paragraph, a heading or a cell that differs from its block has its own direction. Code (blocks and inline), formulas and diagrams stay left to right.
- How the editor shows it (line by line): [03](03-editor.md#text-direction); how the preview and the export show it: [04](04-nahled.md#vykreslování).

## Co se nepodporuje

- HTML komentář `<!-- … -->` na začátku řádku je blok podle CommonMark (HTML blok typu 2): končí řádkem s `-->`, neuzavřený pokračuje do konce dokumentu (nebo kontejneru). Nadpisy, seznamy, podtržení nadpisu, tagy, odkazy a úkoly se v něm nečtou, editor ho obarví jako komentář a index ho ignoruje. Na tom stojí skryté pokyny tabulek ([22](22-tabulky.md)).
- HTML se v náhledu sanitizuje (DOMPurify). Povolené jsou bezpečné značky (`<kbd>`, `<sub>`, `<sup>`, `<details>`, `<br>`), skripty ani iframe ne.
- Dotazovací jazyk nad poznámkami a úkoly – místo něj jsou pevné pohledy na úkoly (07).

## Co se ignoruje

Strom vaultu, sledování, index i synchronizace vynechávají `.note62/` v kořeni, `.git`, `.DS_Store`, `.trash` a `.n62tmp-*` (dočasné soubory zápisu), bez ohledu na velikost písmen. K tomu přibývají vzory z klíče `ignore` v `.note62/settings.json` (podmnožina gitignore bez negace). Ostatní skryté soubory se neignorují. Symbolické odkazy se nesledují. Podrobně v [příručce](prirucka/03-data.md#co-se-ignoruje).

## Git ve vaultu

Vault může být repozitář Gitu nebo ležet v jeho podsložce. Note62 sám nic necommituje, nepushuje ani nepulluje ([issue 592](https://github.com/note62/note62/issues/592)). Aby Gitu nepřekážela, platí:

- **Stabilní zápisy.** Uložení nic nepřepíše, co se nezměnilo. Poznámka zůstane v kódování a s konci řádků, jaké měla (BOM, CRLF, smíšené konce, chybějící konec souboru). Když by nový obsah byl bajt po bajtu stejný jako ten na disku, soubor se nezapíše vůbec, takže zůstane jeho čas změny a Git ani sledování neuvidí změnu. Platí to pro poznámky (`writeNote`, `replaceNote`, podmíněné uložení editoru) i pro soubory v `.note62/` (`vault.json` se zapíše jen při změně rolí, `favorites.json` a `views/*.json` jen při jiném obsahu). JSON v `.note62/` se zapisuje s pevně seřazenými klíči, odsazením a koncem řádku na konci souboru, takže stejná data dají stejné bajty.
- **Dočasné soubory.** Atomický zápis vytvoří ve stejné složce `.n62tmp-<UUID>` a hned ho přejmenuje. Soubor, který by po pádu zůstal, strom, sledování, index ani synchronizace nevidí (`IgnoreRules`) a doporučený `.gitignore` ho vynechává.
- **Doporučený `.gitignore`.** Do repozitáře patří to, co si člověk ve vaultu zvolil: poznámky a přílohy, `.note62/vault.json` (role složek), `.note62/settings.json`, `.note62/favorites.json`, `.note62/views/` a `.note62/themes/`. Nepatří tam místní stav, dočasné soubory a klíče. Index a stav synchronizace leží mimo vault (Application Support), takže je řádek nepotřebuje.

  ```gitignore
  # Note62: local state, temporary files and keys (not versioned)
  .n62tmp-*
  .DS_Store
  .trash/
  .note62/*.lock
  .note62/*.tmp
  .note62/lock-keys/
  .note62/lock-pending/
  .note62/lock-journal/
  .note62/lock-erased/
  .note62/locked.json
  .note62/locked-folders/
  .note62/encryption-required
  ```

  Klíče a stav zámků zamčených poznámek se do Gitu nedávají: `lock-keys/` nese zabalený soukromý klíč a repozitář bývá sdílený. Stejně se vynechávají `locked.json`, `locked-folders/`, `lock-pending/`, `lock-erased/` (místní zálohy šifrovaných kopií po zámku ze synchronizace) a `lock-journal/`: patří ke klíčům (bez nich nemají smysl) a jsou stav zařízení; `lock-journal/` Note62 synchronizuje sám (06), v Gitu by dvě cesty sdílení kolidovaly. Zamčené poznámky (`*.md.n62lock`) se verzují jako každý jiný soubor. Soubor `.gitignore` leží v kořeni vaultu (u vaultu v podsložce repozitáře platí vzory od té složky).
- **Akce, nikdy automaticky.** Příkaz „Nastavit .gitignore pro Git“ v paletě příkazů (⌘⇧P) vysvětlí, co zapíše, a zeptá se. Chybí-li `.gitignore`, vytvoří ho (`Vault.applyRecommendedGitIgnore`, `createFile`, nikdy nepřepíše cizí soubor). Existující `.gitignore` nepřepíše: na konec doplní jen chybějící řádky (řádek se porovnává přesně, jen bez koncových mezer; vzory se neinterpretují, takže jiný zápis téhož pravidla, třeba `/.trash`, `.trash` nebo odsazený řádek, se bere jako jiný řádek a doporučený se doplní: nejhůř bude řádek navíc, nikdy nechybí pravidlo) a zachová jeho konce řádků. Soubor, který nejde přečíst jako UTF-8 text (odkaz, složka, přes 1 MB), se nemění a akce jen oznámí, že ho nechává být. Při souběžné změně souboru se doplnění zruší (`VaultError.conflict`).

Další části podpory Gitu (hromadné změny zvenku, konfliktní značky, upozornění při souběhu se synchronizací, čtení stavu) jsou v dalších PR issue 592.

## Upřesnění okrajových případů

| Případ | Pravidlo |
| --- | --- |
| Vzdálenost při rozlišení odkazu | kandidáti se řadí podle vzdálenosti složek od odkazující poznámky: počet kroků nahoru ke společnému předkovi plus počet kroků dolů ke kandidátovi – menší = bližší (z `A/Main` vyhraje `A/Local` nad `A/Deep/Local`). Dva kandidáti se stejnou vzdáleností = **nejednoznačný odkaz** |
| Velikost písmen v odkazech | rozlišení nerozlišuje velká a malá písmena; přesná shoda velikosti má přednost. Názvy se porovnávají po normalizaci Unicode NFC |
| `[[ Název ]]` | mezery kolem názvu (i kolem `\|` a `#`) se ignorují |
| `[[Poznámka.md]]` | přípona `.md` se ignoruje, odkaz vede na poznámku |
| Tagy a velikost písmen | `#Zahrada` a `#zahrada` jsou stejný tag; v seznamech se zobrazí v nejčastějším tvaru |
| Hex barva jako tag | `#` + 3, 4, 6 nebo 8 hexadecimálních znaků, mezi kterými je aspoň jedna číslice (`#ff0000`, `#1f6feb`), **není** tag. `#face` tag je |
| Neuzavřené `==`, `%%`, `$`, `$$` | obyčejný text, nic se nezvýrazní ani neskryje. Blok `$$` se otevírá řádkem, který (po odsazení) začíná právě `$$` (ne `$$$`) a po druhém `$$` nemá text; bez uzavíracího `$$` (do konce poznámky ani do konce citace či položky) to není blok a jeho řádky zůstávají obyčejné. Editor i seznam úkolů (`TasksKit`) to rozhodují stejně, hlídá to test v `IndexKit` |
| Definice odkazu `[štítek]: cíl` | štítky se porovnávají bez rozdílu velikosti písmen a s jednou mezerou místo bílých znaků, bez normalizace Unicode (jako v náhledu). Přednost má syntaxe Note62: `- [x]: hotovo` je řádek seznamu (ne definice štítku `x`), `[Zdroj]: [[Kniha]]` zůstává wikilinkem (zpětný odkaz se nesmí ztratit); `[x]: #projekt` je podle CommonMarku definice s cílem `#projekt`, ne tag. Poznámky pod čarou `[^název]` se berou doslova a s rozlišením velikosti písmen jako v náhledu |
| Holé adresy | odkaz je jen `http://`, `https://`, `ftp://` (v libovolné velikosti písmen), `www.`, `mailto:` a e-mail, jako v náhledu; jiná schémata (`file://`, `ws://`) jsou text |
| Setext nadpis | text nadpisu jsou všechny řádky odstavce nad podtržením spojené mezerou (`a⏎b⏎---` je nadpis „a b“); osnova i kotva v náhledu vychází ze stejného textu |
| `${toc}` mimo samostatný řádek | obyčejný text |
| Callout s vlastním názvem | libovolný text v `[!…]` bez `]` (i s mezerami a diakritikou), vykreslí se s barvou `note`, bez ikony a s názvem jako nadpisem (jak je napsaný). `[!]` a `[! ]` (název prázdný po ořezu bílých znaků jako `String.prototype.trim` v náhledu: i nezlomitelná mezera, `U+FEFF`; `U+0085` mezera není) a značka bez mezery za `]` či `}` (`[!tip]x`) callout nejsou |
| Aliasy calloutů | (bez ohledu na velikost písmen) `abstract`, `summary`, `tldr`, `todo` → `info`; `hint` → `tip`; `check`, `done` → `success`; `help`, `faq` → `question`; `caution`, `attention` → `warning`; `error`, `fail`, `failure`, `missing` → `danger`; `cite` → `quote` |
| Odkazy, tagy, úkoly v kódu a v komentáři `%% %%` | nejsou to odkazy, tagy ani úkoly (neindexují se) |
| Rozměr a stránka u embedu | `![[a.png\|300]]` je šířka v px, `![[a.png\|300x200]]` šířka a výška; rozměr je poslední část za `\|`, text před ním je alt (`![[a.png\|popis\|300]]`). Rozměr platí jen u obrázků a PDF (podle přípony cíle); u poznámky, zvuku, videa a u běžného odkazu (`[[A\|300]]`) je to text. `#page=N` (N ≥ 1, i `#page=2&zoom=50`) je stránka jen u cíle s příponou `.pdf` (i v `[text](a.pdf#page=2)`); u poznámky (`[[Poznámka#page=3]]`) je to název nadpisu |
| Neplatný frontmatter | frontmatter je jen na úplném začátku (za volitelným BOM), uzavřený `---` nebo `...` bez odsazení; neuzavřený je obyčejný text. Neplatný YAML (včetně opakovaného klíče, tabulátoru a jiného než slovníku) = chyba s řádkem a sloupcem, poznámka se zobrazí a indexuje s prázdnými vlastnostmi, tělo se zpracuje normálně. Hodnoty jsou typované (text, číslo, ano/ne, datum, seznam, slovník); klíč je text tak, jak je zapsaný |
| `tags` ve frontmatteru | seznam nebo řetězec oddělený čárkami či mezerami; `#` na začátku se ignoruje, zapisují se v NFC a musí začínat písmenem jako tagy v textu. `aliases` je seznam, nebo jeden alias |
| Blokové ID `^id` | jen na konci odstavce, položky seznamu nebo řádku citace; `id` tvoří písmena, číslice a `-`. Jinde (uprostřed věty, v kódu, v komentáři, v odkazu) to je obyčejný text |
| Vnořené callouty | callout začíná citací `> [!typ]`; vnořený callout (`> > [!tip]`) je samostatný a končí s řádky, které mají aspoň tolik `>` |

## Shoda se specifikacemi a s náhledem (testy)

Editor, index a hledání parsují vlastním **MarkdownKitem**, náhled **markdown-it**. Aby se nerozcházely, kontrolují to testy (issue #172). MarkdownKit nemá výstup do HTML, proto se z obou stran počítají **prvky, na kterých editoru a indexu záleží**: nadpisy podle úrovně, bloky kódu, kód v řádku, předěl, citace (ano/ne), callouty, položky seznamu, tabulky, úkoly (zaškrtávátka), zvýraznění, silné písmo, přeškrtnutí, odkazy (včetně autolinků a wikilinků), obrázky (včetně embedů obrázků), `==zvýraznění==`, vzorce a odkazy na poznámky pod čarou. Příklad „shoduje“, když jsou všechny počty stejné. Počet není úplná shoda stromu (třeba pořadí a vnoření prvků se neporovnává), ale chytí neshody, které uživatel uvidí.

- **Specifikace:** příklady CommonMark 0.31.2 (`spec.json`, 652) a rozšíření GFM 0.29-gfm (28, z oficiální stránky) jsou ve `Fixtures/Conformance` i s licencí (CC BY-SA 4.0, viz `Fixtures/Conformance/README.md`), takže testy nepotřebují síť. Reference je HTML každého příkladu, počítané stejnými pravidly jako tokeny MarkdownKitu. Vlastní příklady Note62 (alerty GitHubu, poznámky pod čarou, matematika, Obsidian syntaxe, úkoly) jsou v `note62-extras.json` s očekávanými počty.
- **Rozdílový test proti markdown-it:** stejné vstupy a poznámky z `Fixtures/SampleVault` projdou náhledem (`Web/scripts/conformance-signatures.mjs`, konfigurace náhledu) a výsledek (`markdown-it-signatures.json`) se porovná s MarkdownKitem. Obsah, který náhled vymýšlí a Markdown pro něj nemá prvek (obsah `${toc}`, seznam poznámek pod čarou, vložené poznámky, bloky `tasks` a `view`), se nepočítá. `npm test` ve `Web/` hlídá, že soubor odpovídá náhledu.
- **Známé rozdíly** jsou v `Fixtures/Conformance/known-differences.json` podle vstupu a kategorie. Test selže u rozdílu, který v seznamu není, u položky, která už neplatí, i u položky s jinou neshodou, takže seznam je vždy pravdivý. Dnes známé rozdíly jsou záměrné odchylky a jedno známé omezení (`referenceLinks`, níže); neshoda, která v seznamu není, je chyba MarkdownKitu k opravě (nebo nová záměrná odchylka s odůvodněním).
- Testy jedou i na Linuxu (jádro), bez sítě.

Úspěšnost (shodných příkladů) po opravách z #181, #263 a po opravě kontejnerů v #172 (při zavedení testů v #172 to bylo 490 / 652, 20 / 28, 13 / 16, 509 / 680 a 36 / 42, před opravou kontejnerů 574 / 652 a 607 / 680):

| Sada | Shodně |
| --- | --- |
| CommonMark 0.31.2 | 587 / 652 |
| GFM 0.29 (rozšíření) | 23 / 28 |
| Vlastní příklady Note62 | 25 / 25 |
| markdown-it: příklady specifikací | 620 / 680 |
| markdown-it: `Fixtures/SampleVault` | 39 / 42 |

CommonMark podle sekcí: ATX headings 18/18, Autolinks 15/19, Backslash escapes 12/13, Blank lines 1/1, Block quotes 25/25, Code spans 18/22, Emphasis and strong emphasis 125/132, Entity and numeric character references 16/17, Fenced code blocks 28/29, HTML blocks 18/44, Hard line breaks 9/15, Images 21/22, Indented code blocks 12/12, Inlines 1/1, Link reference definitions 26/27, Links 86/90, List items 48/48, Lists 26/26, Paragraphs 8/8, Precedence 1/1, Raw HTML 15/20, Setext headings 23/27, Soft line breaks 2/2, Tabs 11/11, Textual content 3/3, Thematic breaks 19/19. GFM: Autolinks 11/14, Disallowed Raw HTML 0/1, Strikethrough 2/3, Tables 8/8, Task list items 2/2. Vlastní: Alerts 5/5, Definitions 3/3, HTML comment blocks 11/11, Footnotes 3/3, Math 7/7, Obsidian syntax 3/3, Tasks 4/4.

Kategorie známých rozdílů (počet vstupů v CommonMark / GFM / vlastních / markdown-it; vstup se může objevit ve více sadách):

| Kategorie | Druh | Počet |
| --- | --- | --- |
| `autolinks` | záměrná odchylka | 0 / 0 / 0 / 4 |
| `bareURL` | záměrná odchylka | 4 / 0 / 0 / 0 |
| `embeds` | záměrná odchylka | 0 / 0 / 0 / 2 |
| `footnotesAndMath` | záměrná odchylka | 0 / 0 / 0 / 1 |
| `frontmatter` | záměrná odchylka | 2 / 0 / 0 / 0 |
| `multilineInline` | záměrná odchylka | 15 / 0 / 0 / 15 |
| `rawHTML` | záměrná odchylka | 39 / 1 / 0 / 40 |
| `strikethrough` | záměrná odchylka | 0 / 1 / 0 / 0 |
| `tildeRuns` | záměrná odchylka | 0 / 0 / 0 / 1 |
| `referenceLinks` | známé omezení | 2 / 0 / 0 / 2 |
| `tableCells` | záměrná odchylka | 0 / 0 / 0 / 1 |
| `wikilinks` | záměrná odchylka | 3 / 0 / 0 / 0 |

Popis každé kategorie je v `known-differences.json`. **Záměrné odchylky:** `rawHTML` (MarkdownKit netokenizuje HTML, jen Markdown, reference počítá i značky psané přímo), `multilineInline` (inline prvek přes konec řádku se nepozná, tokenizér jede po řádcích), `embeds` (náhled vykreslí embed podle obsahu vaultu, MarkdownKit podle přípony), `frontmatter`, `wikilinks`, `strikethrough` (jen `~~`), `tildeRuns` (`~~~x~~~` je podle specifikace text, markdown-it z něj dělá přeškrtnutí, editor drží specifikaci), `bareURL` (holá adresa je odkaz v editoru i v náhledu jako v GFM, čistý CommonMark ji odkazem nedělá), `autolinks` (`xmpp:` a e-maily za `:` nebo `/` či s `+`: linkify-it je bere jinak než specifikace GFM, editor se řídí náhledem, takže tyto příklady ze specifikace jsou na seznamu), `footnotesAndMath` (seznam poznámek pod čarou se v náhledu nepočítá a vzorec, který KaTeX odmítne, také ne) a `tableCells` (tabulka, jejíž oddělovací řádek má jiný počet buněk než záhlaví: podle specifikace GFM, tedy i na GitHubu, to tabulka není, MarkdownKit se drží specifikace, plugin náhledu `markdown-it-multimd-table` z toho tabulku udělá).

**Známé omezení (ne záměrná odchylka):** `referenceLinks`, definice odkazu, jejíž titulek nebo štítek jde přes několik řádků. Definice na jednom řádku (`[foo]: /url "titulek"`) i definice až na tři řádky fungují: cíl na řádku za `[foo]:` (příklady 193, 195, 198), titulek na vlastním řádku za cílem (193, 195) nebo za úplnou definicí (217). První řádek (`[foo]:` a nic dalšího) se uzná jen tehdy, když ho následující řádek doplní cílem: tokenizér se dívá jeden řádek dopředu (`nextLine`, stejně jako u tabulky). Řádek za definicí, která ještě nemá titulek, dostane z předchozího řádku stav (`BlockState.definition`); když titulek není, čte se jako vždy a začíná nový blok nebo odstavec (`[a]: /u` a `2. x` dá seznam, odsazený řádek kód). Takový řádek navíc musí pokračovat všechny otevřené kontejnery (líné pokračování se na rozdíl od CommonMarku jako cíl ani titulek nebere: `> [foo]:` a pod tím `/url` bez `>`, nebo titulek na neodsazeném řádku pod položkou, nejsou součástí definice), nesmí začínat vlastní blok (citaci, položku, nadpis, fence, `$$`, předěl ani podtržení setext nadpisu) ani obsahovat `%%`, jinak je definice jen odstavec. Cíl na druhém řádku dostane token `linkTarget`, `[label]:` token `linkDefinition`; titulek tokeny nemá, stejně jako na jednom řádku. V modelu je to jeden `Link` za definici: `location` jde od `[` po konec cíle či titulku (i přes řádky), `targetRange` je cíl na jeho řádku a `textRange` štítek. `TasksKit` čte definice stejně (úkol, jeho rodič a štítky se s editorem shodují, hlídá to `TaskParityTests`). Příklady 196 (titulek přes řádky) a 541 (štítek přes řádky) potřebují tolik řádků dopředu, kolik titulek či štítek zabere, a to řádkový tokenizér (docs/03) nedělá, proto zůstávají na seznamu. Verze obsahu indexu se kvůli změně čtení definic zvýšila (`Schema.contentVersion`).

Co #172 opravil v kontejnerech (`containers`, stejně v `MarkdownKit` i v `TasksKit`, aby index viděl úkoly jako editor): **líné pokračování** (řádek, který je text odstavce nad ním a nezačíná blok, kontejnery nezavírá, ani v těle tabulky a ani jako záhlaví či oddělovač tabulky: `> a` a pod tím `b` je jeden odstavec v citaci, `===` pod tím není podtržení nadpisu; řádek začínající značkou položky, `>`, fence, nadpisem, předělem, `$$` nebo poznámkou pod čarou líný není), **oddělovač `)`** (`1) a` je položka jako `1. a`), **začátek jinou číslicí než 1** (číslovaná položka, která nezačíná číslem 1, ani prázdná položka nepřeruší odstavec, který řádek pokračuje; po blokové hranici, kterou řádek nepokračuje, seznam začíná normálně) a **odsazení položek v citaci** (obsah položky se měří od obsahu kontejneru kolem ní, takže sedí i za citacemi různé šířky, `> > 1.  a` a pod tím `>>     b`). Test přestal slučovat odsazený kód z různých kontejnerů do jednoho bloku (`>     a` a pod tím `    b` jsou dva bloky, jako ve specifikaci).

Co #181 opravil: setext nadpisy (`===`, `---`) jsou nadpisy (v editoru `headingMarker` na podtržení), odkazy a obrázky přes referenci (`[a][b]`, `[b][]`, `[b]`) jsou odkazy, jen když je štítek někde v poznámce definovaný (`[b]: /url "titul"`, tokeny `linkReference`, `imageReference`, `linkDefinition`; po změně množiny štítků se přeskenují jen řádky, které štítek hledají), poznámky pod čarou (`[^1]`, `[^1]: text`) a blokový `$$ … $$` (`mathBlock`, i přes řádky; neuzavřený blok je obyčejný text) jsou tokeny, holé adresy (`https://…`, `www.…`, e-mail) jsou odkazy v editoru i v náhledu (linkify v náhledu), rozšířené autolinky GFM a hranaté a lomené závorky v odkazech, HTML značky a `<…>` autolinky se nečtou jako Markdown.

Referenční odkazy v modelu (`MarkdownDocument.links`, #222): odkaz `[text][štítek]` nemá vlastní cíl, cíl je v definici, a proto model nemá odkaz za každé použití štítku, ale jeden `Link` za definici (první definice štítku, další jsou podle CommonMarku bez účinku; poznámky pod čarou to nejsou). Je to `.markdown`, nebo `.image`, když štítek používají jen obrázky `![a][štítek]`. `location` je definice od `[` po konec cíle či titulku, `text` je štítek a `targetRange` cíl, takže to, co přepis odkazů při přesunu mění, leží uvnitř odkazu a zpětné odkazy cíl vidí. Definice, kterou nic nepoužívá, je odkaz také (cíl tam je a ostatní nástroje ho čtou stejně). Použití štítku v textu odkazem modelu není (kdo chce vědět, kde se štítek používá, čte tokeny `linkReference` a `imageReference`).

Cíl Markdown odkazu čte `MarkdownDocument` jako renderer náhledu: nejdřív zpětná lomítka a znakové reference (`&amp;`, `&#38;`, `&#x26;`, celá tabulka pojmenovaných referencí HTML5, neplatná reference zůstane tak, jak je napsaná), potom procentové dekódování. Tabulka případů `Fixtures/Conformance/link-destinations.json` se porovnává s rendererem (`Web/test/link-destinations.test.js`), s modelem (`LinkDestinationTests`) a s ochranou příloh (`AttachmentLinkDestinationTests`, docs/16), aby `![](attachments/a&amp;b.png)` chránilo `attachments/a&b.png`, který náhled zobrazí. Odkaz, který přesahuje řádky (popisek, mezera za `(`, titul, definice `[ref]:`), řádkový model nevrací; čte ho `MarkdownDocument.inlineDestinations` jako nadmnožinu toho, co vykreslí renderer, a tabulka obsahuje i případy, kdy prázdný řádek odkaz ukončí (`path: null`). Rozdíl, který zůstává: model odřízne `#fragment` i u obrázku, renderer ho u obrázku nechává v cestě. Model u cíle s úvodním `/` lomítko ponechává (index ho řeší), renderer ho bere jako kořen vaultu; testy tabulky to srovnávají.
