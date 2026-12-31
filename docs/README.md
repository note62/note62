# Note62 – návrh aplikace

Note62 je nativní aplikace na poznámky pro macOS a iOS nad složkou Markdown souborů (vault). Má editor se zvýrazněním syntaxe a vykreslený náhled, vlastní synchronizaci, úkoly a integraci AI agentů.

Tento adresář je podrobný návrh aplikace. Číslované dokumenty níže jsou **návrh**; skutečný stav kódu popisuje technická příručka a pro uživatele je průvodce:

| Dokumentace podle kódu | Obsah |
| --- | --- |
| [Technická příručka](prirucka/README.md) | Architektura, komponenty, data a formáty, šifrování, komunikace, přehled ADR, stav projektu, rozpory návrhu a kódu |
| [Průvodce](pruvodce/README.md) | Note62 na Macu, klávesové zkratky, provoz `note62d` |

## Obsah

| Dokument | Obsah |
| --- | --- |
| [01 – Architektura](01-architektura.md) | Moduly, vault, index, sledování souborů, cílové systémy |
| [02 – Formát poznámek](02-format.md) | Přesná syntaxe včetně rozšíření, frontmatter, rozlišování odkazů |
| [03 – Editor](03-editor.md) | Zvýraznění, našeptávání, chování kláves, vkládání příloh |
| [04 – Náhled a export](04-nahled.md) | WKWebView, markdown-it, diagramy, KaTeX, synchronizace posunu, PDF/HTML |
| [05 – Přílohy](05-prilohy.md) | Umístění, pojmenování, přesuny, PDF |
| [06 – Synchronizace](06-sync.md) | Engine, WebDAV (primární) / S3 / CloudKit, konflikty, šifrování, historie verzí |
| [07 – Úkoly](07-ukoly.md) | Gramatika, opakování, notifikace, pohledy, Připomínky/Kalendář |
| [08 – Agent](08-agent.md) | ACP klient, přímá API, soukromí a vyloučené složky, nástroje |
| [09 – GUI](09-gui.md) | macOS, iPad, iPhone, zkratky, nastavení; logo a ikona ([`Brand/`](../Brand/)), reference vzhledu ([`design/hlavni-okno.html`](design/hlavni-okno.html)) |
| [10 – Systémové integrace](10-integrace.md) | Sdílení a web clipper, widgety, Zkratky, Spotlight |
| [11 – Distribuce a vývoj](11-distribuce.md) | iOS přes App Store, Mac jen přímá verze, CI, testování, struktura repa |
| [12 – Otevřené otázky](12-otevrene-otazky.md) | Co je potřeba rozhodnout nebo ověřit |
| [13 – Headless verze](13-headless.md) | Server bez GUI (Linux, kontejner): MCP server, iCal export úkolů, sync |
| [14 – Témata](14-temata.md) | Témata vzhledu: tokeny, volby, vestavěná témata, vlastní CSS pro náhled |
| [15 – Plán prací](15-plan-praci.md) | Pořadí fází, prototypy, čím se začne |
| [16 – Zamčené poznámky](16-zamcene-poznamky.md) | Šifrované poznámky a složky, Face ID / Touch ID, klíče |
| [17 – Hledání a AI v zařízení](17-hledani-a-ai.md) | rychlé akce AI přes poskytovatele z nastavení, sémantické hledání, OCR, hlasové poznámky |
| [18 – Pohledy](18-pohledy.md) | Tabulka podle frontmatteru, kanban, kalendář úkolů |
| [19 – Nápady do budoucna](19-napady.md) | Mimo realizaci: sdílený vault, import, zálohy, publikace |
| [20 – Plán vývoje](20-plan-vyvoje.md) | Role, průběh úkolu, paralelizace, review a merge, backlog |
| [21 – Ověření před zkušebním provozem](21-overeni-pred-zkusebnim-provozem.md) | Scénáře bezpečnosti dat, zamčené poznámky, měření výkonu na vaultu 5 000 a 20 000 poznámek, jak měření opakovat |
| [22 – Tabulky](22-tabulky.md) | Skryté pokyny tabulek v HTML komentáři (typy, formáty, řazení, souhrny), tabulky ze souborů CSV, rozdělení na issues |
| [23 – Dobrovolná podpora](23-podpora.md) | Výzva v aplikaci, preference a synchronizace, web jako místo plateb, akceptační testy, otevřené otázky, rozdělení na issues |
| [24 – Translations](24-preklady.md) | Files of a language in `l10n/`, `scripts/l10n.py`, adding a language, new and changed texts |

## Rozhodnuto

- Jen Markdown (GFM + rozšíření), editor se zvýrazněním syntaxe, žádný WYSIWYG.
- Vault je vždy lokální složka, synchronizace je volitelná vrstva nad ní.
- Synchronizace primárně přes **WebDAV** (libovolný server nebo headless `note62d`). S3 a CloudKit jsou další adaptéry, CloudKit až později.
- Vlastní formát úkolů s `@datum`, viz [07](07-ukoly.md).
- Mac jen jako přímá notarizovaná verze (Developer ID, Sparkle); Mac App Store se ruší. App Store je jen pro iOS, zdarma.
- Dobrovolná podpora vývoje bez placených výhod, viz [23](23-podpora.md).
- V plánu jsou denní poznámky a šablony, KaTeX, export PDF/HTML a zpětné odkazy. Dál sdílení a web clipper, widgety a Zkratky, historie verzí a export úkolů do Připomínek a Kalendáře.
- Graf odkazů zatím není v plánu, jen panel zpětných odkazů.
- Témata vzhledu (nejen světlý / tmavý režim).
- Zamčené poznámky s Face ID / Touch ID – vysoká priorita.
- AI v zařízení, sémantické hledání, OCR, hlasové poznámky, kresby Apple Pencil, tabulkový pohled, kanban a kalendář úkolů.
- Headless verze `note62d` pro Linux (kontejner) s MCP serverem a iCal exportem úkolů.

## Značení

- **Neověřeno** = předpoklad, který je potřeba ověřit prototypem nebo v dokumentaci.
- **Návrh** = doporučené řešení, dokud ho nikdo nezmění.
