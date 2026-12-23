# ADR 0002 – Náhled ve WKWebView (výsledek prototypu P2)

Stav: návrh k potvrzení. Issue #10, kód v `Web/` (JS bundle, základ pro PreviewKit) a `Prototypes/Preview/` (aplikace pro macOS a iOS).

Poznámka o aktuálním stavu (#335): text níže popisuje prototyp P2. Posun náhled → editor a export už existují: `PreviewHost.swift` (SharedUI) a `PreviewExport.swift` (PreviewKit; HTML a PDF zapojené jen na macOS, viz [04](../04-nahled.md)). Body „index není součástí P2“ a „export není součástí P2“ v části „Co nefunguje“ proto neplatí.

## Kontext

`docs/04-nahled.md` předpokládá `WKWebView` s přibaleným bundlem (markdown-it + pluginy, DOMPurify, morphdom, Mermaid, KaTeX, PlantUML přes `@plantuml/core`), vlastní schéma `note62://`, CSP bez vzdálených zdrojů, aktualizaci s prodlevou 150 ms a synchronizaci posunu podle `data-line`. Prototyp měl ověřit, že se to dá postavit, jak je to velké a rychlé a které balíčky z tabulky spolu nefungují.

## Co se postavilo

- `Web/` – npm projekt, esbuild (ESM, code splitting, `target: safari17`), verze zafixované v `package.json` i `package-lock.json`. `src/render.js` je čistá funkce `renderMarkdown(text, env) → HTML` bez DOMu (běží i v Node testech), `src/app.js` je vstup v prohlížeči (DOMPurify, morphdom, diagramy, klikání, posun). 44 testů (vitest, část v jsdom) nad soubory ze `Fixtures/SampleVault`: `npm test`. `npm run render-vault` vykreslí všech 42 poznámek v Node bez chyby.
- Vlastní pluginy: wikilinky a embedy (`wikilinks.js`, včetně transkluze s hloubkou 3 a ochranou proti cyklu), callouty, úkoly (čtverečky + čipy termínu, priority, opakování, `done:`), `%% %%`, tagy, blokové ID `^id`, přepis relativních odkazů a obrázků na `note62://vault/…`, `data-line`.
- `Prototypes/Preview/` – XcodeGen projekt (macOS 15 + iOS 17, bez podpisu, mimo `Packages/` a hlavní `project.yml`): textový editor vedle `WKWebView`, `NoteSchemeHandler` (`WKURLSchemeHandler`), `WKScriptMessageHandler`, aktualizace s prodlevou 150 ms, synchronizace posunu editor → náhled, klik na kroužek úkolu → zpráva do Swiftu → úprava řádku (`TaskEditing`) → překreslení. `--selftest` (28 kontrol) a `--bench` na obou platformách. Texty rozhraní a popisky pro JS (nadpisy calloutů, stavy úkolů, chyby) jdou přes `Localizable.strings` (cs, en).
- Jak spustit: `cd Web && npm ci && npm run build`, potom `cd Prototypes/Preview && xcodegen generate` a build schématu `PreviewProto-macOS` / `PreviewProto-iOS`. Příklady: `PreviewProto-macOS --selftest`, `--bench`, `--note "format/Callouty.md" --screenshot out.png [--scroll-line 40]`.

## Volby knihoven a proč

| Oblast | Volba | Proč / nálezy |
| --- | --- | --- |
| Základ | markdown-it 15.0.3 | tabulka z 04, bez problémů |
| Poznámky pod čarou, zvýraznění | markdown-it-footnote 4.0.0, markdown-it-mark 4.0.0 | fungují beze změn |
| Kotvy a obsah | markdown-it-anchor 10.1.0 + markdown-it-toc-done-right 4.2.0 | funguje, ale toc-done-right bere `${toc}` i s textem za ním (porovnává jen první slovo řádku), proto je pravidlo obalené kontrolou „celý řádek je `${toc}`“ (docs/02). Oba pluginy dostávají stejnou `slugify` (zachovává diakritiku, bez procentového kódování), jinak odkazy v obsahu nesedí s `id` nadpisů |
| Tabulky | markdown-it-multimd-table 4.2.3 | cílí na markdown-it 12 a volá `md.utils.assign`, které v 13+ chybí → v `render.js` je jednořádková záplata `md.utils.assign ||= Object.assign`. Colspan (`\|\|`) i rowspan (`^^`) pak fungují. Je nutné `multibody: false`, jinak se dvě tabulky oddělené prázdným řádkem slijí v jednu |
| Badge | markdown-it-bracketed-spans 1.0.3 + **vlastní pravidlo místo markdown-it-attrs** | **markdown-it-attrs 5.0.1 je nekompatibilní s multimd-table**: jeho vzory pro tabulky přepisují řádky s colspanem (řádek `\| Výdaje \| 120 \| 340 \|\|` skončí jako prázdné `<tr>`). Seznam `{.třída}` za spanem proto zpracovává 25řádkové vlastní pravidlo (jen třídy, platí první barva, bez barvy šedá, bez `.badge` obyčejný span). Pravidlo musí běžet před `markdown-it-anchor`, jinak je text `{.badge}` v `id` nadpisu |
| Matematika | **@vscode/markdown-it-katex 1.1.2** (KaTeX 0.19.1) | markdown-it-texmath 1.0.0 vydává nestandardní prvky (`<eq>`, `<section>`, přejmenované třídy `katex-base`…), které DOMPurify odstraní a které nesedí na CSS KaTeXu. @vscode plugin vydává standardní KaTeX HTML, chyby (`throwOnError: false`) vykreslí jako `katex-error` místo pádu. Doplnil jsem dvě pravidla: `$` následované mezerou není začátek vzorce (`5 $ a 7 $` je cena, docs/02) a literál `${toc}` uprostřed věty se nesmí stát vzorcem |
| Sanitizace | DOMPurify 3.5.1 | nutná konfigurace: `ALLOWED_URI_REGEXP` musí znát `note62:` (schéma obsahuje číslici, výchozí seznam ho zahodí), `ADD_TAGS: semantics, annotation` kvůli MathML z KaTeXu. **DOMPurify odstraní atributy, jejichž hodnota obsahuje `-->`**, takže zdroj diagramu nejde nést v `data-` atributu (Mermaid šipky); nese se jako text zástupného `<pre>` |
| DOM | morphdom 2.7.8 | uzly s `id` (nadpisy, bloková ID) zachovává podle klíče, ostatní páruje podle pozice. Odtud pravidlo pro posun, viz níže |
| Diagramy | mermaid 12.4.1, @plantuml/core 1.2026.10 | oba načítané líně (dynamický `import`, samostatné chunky) |

## Naměřená čísla

Apple M1 Max, macOS 27.2, Release build; iOS Simulator 18.5 (iPhone 16 Pro) na stejném stroji – **simulátor není reprezentativní pro zařízení**. Plné výstupy: `Prototypes/Preview/results/`.

### Velikost bundlu (minifikováno, raw / gzip; `npm run size`)

| Varianta | Načte se hned | Načte se na požádání | Celkem |
| --- | --- | --- | --- |
| vše (Mermaid + PlantUML + KaTeX) | 702 kB / 395 kB | 9 687 kB / 3 117 kB | 10 390 kB / 3 512 kB |
| bez PlantUML | 702 kB / 395 kB | 5 357 kB / 1 570 kB | 6 059 kB / 1 965 kB |
| bez Mermaid | 735 kB / 407 kB | 4 331 kB / 1 547 kB | 5 066 kB / 1 954 kB |
| bez Mermaid a PlantUML | 735 kB / 408 kB | 1 kB | 735 kB / 408 kB |
| bez Mermaid, PlantUML a KaTeX | 188 kB / 73 kB | 1 kB | 189 kB / 73 kB |

- Jádro (markdown-it a pluginy, DOMPurify, morphdom, náš kód) je ~190 kB (73 kB gzip). KaTeX přidává ~550 kB (JS 268 kB, CSS 30 kB, písma woff2 ~240 kB; formáty woff a ttf se zahazují).
- Mermaid je ~5,1 MB (112 souborů, každý typ diagramu zvlášť; ELK 1,5 MB se načte jen pro diagramy, které ho potřebují). PlantUML je jeden chunk 4,3 MB (1,5 MB gzip) včetně Viz.js (Graphviz).
- Aplikace je offline, takže gzip se v balíčku nepromítne (instalační balíček se komprimuje jako celek). Počítat je třeba s ~10 MB navíc.

### Rychlost

| Měření | macOS | iOS Simulator |
| --- | --- | --- |
| Start stránky (`load` → zpráva `ready`, ES moduly přes `note62://`) | 210–225 ms | 550 ms |
| První vykreslení malé poznámky (Uvod.md, 114 prvků), celkem ze Swiftu | 15 ms | 27 ms |
| První diagram Mermaid (včetně načtení enginu) | ~170 ms | ~215 ms |
| První diagram PlantUML (včetně načtení enginu) | ~200 ms | ~255 ms |
| Psaní do malé poznámky (1,4 kB), medián / p95 | 4,5 / 6,6 ms | 5,4 / 12 ms |
| Psaní do poznámky s diagramy (2 kB, 505 prvků), medián / p95 | 4,2 / 10 ms | 4,7 / 13 ms |
| Psaní do poznámky 1 MB „běžná próza“ (28 600 prvků), medián / p95 | **278 / 591 ms** | 560 / 723 ms |
| – z toho JS: render + sanitizace + morphdom | 58 + 103 + 63 ms | 201 + 230 + 77 ms |
| Psaní do poznámky 1 MB z úkolů (spojené poznámky vaultu, 368 000 prvků, 13 MB HTML) | 1 800 ms (JS: 506 + 1 068 + 160) | 4 030 ms |
| Všech 42 poznámek ze SampleVault: nejdelší jedna aktualizace | 304 ms (první s diagramy) | 365 ms |

Aktualizace při psaní do 100 ms je tedy splněná pro běžné poznámky (jednotky ms), **ne pro poznámku o 1 MB** (278 ms próza, 1,8 s extrémně hustá poznámka). Měřeno je od vložení znaku do dokončené aktualizace DOM, bez 150ms prodlevy. Cena roste lineárně s velikostí poznámky, protože se vždy znovu vykreslí a sanitizuje celý dokument; drahé je zejména DOMPurify (téměř polovina času).

Vykreslení všech poznámek ze SampleVault: 42 poznámek, žádná chyba v konzoli ani výjimka, jediná chyba diagramu je záměrně neplatný Mermaid ve `format/Dalsi prvky.md` (zobrazí se jako červený blok, zbytek poznámky funguje). V Node (`npm run render-vault`) všech 42 poznámek za 47 ms dohromady.

## Bezpečnost: co opravilo review (Codex)

- **Zfalšovaný zástupný prvek PDF**: `<div class="embed-pdf" data-src="note62://vault/evil.html">` v surovém HTML přežije DOMPurify. Iframe se proto vytvoří jen pro `.pdf` uvnitř `note62://vault/` (bez `..`, bez zakódovaných lomítek, `page` jen číslice; `safePdfURL`, testy), je `sandbox`ovaný a Swift servíruje soubory vaultu nikdy jako dokument: HTML/XML jde jako `text/plain` a každá odpověď vaultu nese CSP s `sandbox`.
- **Zprávy do Swiftu** se berou jen z hlavního rámu (`frameInfo.isMainFrame`), uživatelský skript se vkládá jen do hlavního rámu, `openURL` pouští jen `http`, `https`, `mailto` (zprávu může zfalšovat i surové HTML). Zbývající riziko: surové `<button class="task-circle">` může vyvolat přepnutí úkolu na zadaném řádku (jen vlastní poznámka uživatele).
- **Navigace**: hlavní rám smí jen načíst `note62://app/index.html` a skákat na jeho fragmenty; vše ostatní se ruší, podrámce (PDF) se neomezují. Odkazy `#…` (obsah, poznámky pod čarou, `[[#Nadpis]]`) obsluhuje JS (`scrollIntoView`) a `location.hash` zůstává prázdný, jinak WebKit po dalších aktualizacích DOM znovu posouvá na fragment.
- **CRLF**: `\r\n` je ve Swiftu jeden `Character`; konec řádku se ořezává přes `isNewline` (test s CRLF).
- **Odkazy ve vložených poznámkách** se řeší vůči poznámce, ve které jsou napsané (`env.noteLinks[cesta]`), ne vůči té, která vkládá.
- **Jedna definice gramatiky úkolů**: hranice tokenů (termín, priorita, opakování, `done:`, tag, blokové ID, checkbox) jsou v `Web/src/task-grammar.json`. Čte je renderer (JS) i `TaskEditing` (Swift, soubor je v balíčku aplikace) a stejných 38 případů z téhož souboru běží ve vitestu i v selftestu, takže se obě strany nemohou rozejít. Součástí je i platnost data (`2026-99-99` není termín ani `done:`) a času.
- **Sekce vložené poznámky** (`![[Poznámka#Nadpis]]`) se hledá na tokenech markdown-it stejným textem a `slugify`, ze kterých vzniká kotva (nadpis s badge, formátováním), nadpisy a ID v kódových blocích se nepárují.
- **Zpoždění** se posuzuje podle nejbližšího úkolu, ne podle rodiče (otevřený podúkol pod hotovým rodičem je zpožděný).
- **Téma diagramu** se zachytí při zařazení úlohy a použije se pro engine, cache i aplikaci výsledku; výsledek se nepoužije, pokud se téma mezitím změnilo.

## Co funguje

- Vlastní schéma `note62://`: ES moduly, chunky a písma z `note62://app/…`, přílohy z `note62://vault/…` (obrázky svg a png, PDF v `<iframe>` vytváří JS po sanitizaci). Ověřeno samotestem na macOS i iOS.
- Ochrana proti cestě mimo vault: odmítá `..`, `.`, zakódované `%2e%2e` a `%2f`, zpětné lomítko, NUL a **symbolické odkazy vedoucí ven** (rozhodnutí podle `resolvingSymlinksInPath`, 403). Pokryto testy `NoteSchemeHandler.resolve` a požadavky z JS.
- CSP (hlavička odpovědi pro `index.html`; od Graphvizu je `script-src 'self' 'wasm-unsafe-eval'`, viz [ADR 0010](0010-graphviz-markmap.md)): `default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src note62: data:; font-src 'self' data:; frame-src note62://vault; connect-src note62:; object-src 'none'; base-uri 'none'; form-action 'none'`. Samotest ověřuje, že se zablokuje `fetch` na https, `eval`, vložený inline skript i vzdálený obrázek. `'unsafe-inline'` ve stylech je nutné (KaTeX a Mermaid píšou atributy `style` a `<style>` v SVG). **`unsafe-eval` není potřeba ani pro PlantUML** (varianta TeaVM, ne wasm). Povolení `https:` pro obrázky je jen volba v `NoteSchemeHandler.allowRemoteImages` (`--remote-images`).
- `fetch()` z `note62://app` na `note62://vault` je cross-origin, odpovědi vaultu proto nesou `Access-Control-Allow-Origin: note62://app` (obrázky a iframe CORS nepotřebují).
- Callouty (10 typů, aliasy, sbalování `+`/`-` přes `<details>`, vnořené, neznámý typ jako `note`), wikilinky (alias, nadpis, blok, nevyřešené, nejednoznačné), embedy (obrázek se šířkou, PDF `#page=`, transkluze se zastavením cyklu a hloubky 3, sekce podle nadpisu i `^id`), úkoly včetně hran z docs/07, `%% %%`, badge, tagy včetně pravidla o hex barvách, tabulky s colspan a rowspan, KaTeX včetně chybného vzorce, footnotes, `${toc}`, frontmatter jako sbalená tabulka (text bez čtení YAML, jen řádky `klíč: hodnota`).
- Aktualizace s prodlevou 150 ms, morphdom zachová uzly s `id`; diagram se při psaní mimo něj **nerenderuje znovu a zůstane stejným uzlem DOM** (cache podle hashe zdroje a motivu, ověřeno samotestem); při úpravě diagramu zůstane staré SVG, dokud není nové hotové (bez blikání); chyba diagramu je červený blok na místě diagramu.
- Posun: obsah zůstane vizuálně na místě, i když se nad ním vloží odstavec (odchylka 0–0,8 px, samotest na obou platformách) a při psaní do poznámky 1 MB zůstane `scrollY` beze změny. Synchronizace editor → náhled podle `data-line` / `data-line-end` (binární hledání nejvnitřnějšího bloku, interpolace uvnitř bloku): zpětné čtení `firstVisibleLine` se od zadaného řádku liší nejvýše o 1 řádek. Opačný směr (náhled → editor) je v JS jako zpráva `scrolled`, ve Swiftu nezapojený. Dvojklik v náhledu pošle `editLine` a editor skočí na řádek.
- Klik na kroužek úkolu: zpráva `toggleTask` s číslem řádku → Swift (`TaskEditing`) změní `[ ]` ↔ `[x]` (a `[@]`, `[-]` → `[x]`), doplní nebo odstraní `done:RRRR-MM-DD` před koncovým `^id`, zachová předponu citace `> ` → překreslení. Úkoly uvnitř transkluzí nejsou klikací (nemají `data-line`).
- Klik na wikilink pošle do Swiftu vyřešenou cestu; externí odkazy zprávou `openURL`, stránka nikdy nenaviguje sama (navigační delegát ruší `linkActivated`).

## Co nefunguje / úskalí

1. **markdown-it-attrs vs. multimd-table** – viz tabulka výše; náhrada je vlastní pravidlo. 04 je třeba upravit (řádek „Badge“).
2. **multimd-table vyžaduje záplatu** pro markdown-it 13+ (`utils.assign`). Balíček je nepravidelně udržovaný (poslední vydání cílí na markdown-it 12); riziko do budoucna. Záložní cesta: vlastní plugin tabulek nebo fork.
3. **DOMPurify maže atributy s `-->`** a nezná schéma `note62:` – obojí obejito (viz výše), ale do PreviewKit patří test, který to hlídá (v `Web/test/sanitize.test.js` je).
4. **Velké poznámky**: celé překreslení + DOMPurify nestíhá 100 ms při 1 MB (viz čísla). Potřebné je inkrementální vykreslení po blocích (viz doporučení). Na iOS Simulátoru je to ~2× pomalejší (neověřeno na zařízení).
5. **Opakované úkoly a datum jsou jen zobrazeny** – posun termínu opakovaného úkolu po odškrtnutí (docs/07) prototyp nedělá, patří do `TasksKit`.
6. **Blok `tasks`**: vykreslí se zástupný prvek, nebo seznam, když Swift pošle `env.taskViews[pohled]`. Skutečné pohledy z indexu prototyp nemá (index není součástí P2).
7. **Odkaz na nadpis/blok v jiné poznámce** (`openNote` s `fragment`): zpráva fragment nese, prototyp po otevření na něj neskáče (stačí `scrollIntoView` na `id` nadpisu / `block-<id>`).
8. **Export (PDF, HTML, tisk) není součástí P2.**
9. **Xcode 27 SDK a iOS 17/18**: `import WebKit` s novým SDK přidá závislost na `libswiftWebKit.dylib`, který na iOS 18.5 chybí (aplikace spadne při startu v dyld). Důvodem je Swift overlay: **všechny** přetížení `callAsyncJavaScript` (async i s `Result`) jsou jeho součástí. Obejito: `PreviewController.callAsync` volá `evaluateJavaScript` (Objective-C) a výsledek vrací zprávou `result` přes `WKScriptMessageHandler`. Do PreviewKit se tedy `callAsyncJavaScript` nesměl vrátit, dokud byl cílem iOS < 26. **Od #1108 je minimum iOS 26 a obejití je odstraněné:** `PreviewController.callJS` volá `callAsyncJavaScript`, zpráva `result` z mostu zmizela. Argumenty se dál předávají jako JSON text a parsují se ve stránce (klíč `__proto__` musí zůstat vlastním klíčem).
10. **Skrytá okna zpomalují časovače (artefakt měření)**: když okno macOS nevidí uživatel (displej uspaný, běh z terminálu bez relace), WebKit hlásí `visibilityState = hidden` a škrtí časovače. Jednotlivé diagramy pak trvají 1–2 s místo desítek ms. Měření propustnosti 30 různých diagramů je proto v benchmarku **jen na požádání** (`PREVIEW_DIAGRAM_THROUGHPUT=1`) a v tomto ADR **nemá platné číslo**. Čísla výše pocházejí z kroků, které na časovačích nezávisí, a z prvních renderů diagramů hned po startu.
11. **Frontmatter**: zobrazuje se jako řádky `klíč: hodnota`, vnořené YAML (seznamy na více řádků) se zřetězí do jedné buňky. Skutečný parser patří Swiftu (`MarkdownKit`).

## PlantUML – závěr

`@plantuml/core` **existuje** (npm, verze 1.2026.10, licence MIT od 1.2026.6, dříve GPL-3.0), je to PlantUML přeložený TeaVM do JS (plus experimentální wasm GC varianta).

- **Běží ve WebKitu**: ověřeno ve `WKWebView` na macOS 27.2 a iOS 18.5 (Simulator), sekvenční diagram s češtinou (`Uživatel -> Note62 : otevře poznámku`) se vykreslí správně (screenshot `macos-plantuml-chyba-diagramu.png`). Celé API: `renderToString(lines, onSuccess, onError, {dark})`, volání se řadí do fronty.
- **Pod přísnou CSP**: bez `unsafe-eval`, jen `script-src 'self'` (README zmiňuje `unsafe-eval` a `wasm-unsafe-eval` pro wasm variantu, tu jsem netestoval).
- **Viz.js**: PlantUML potřebuje Graphviz (`viz-global.js`, UMD). V bundlu se UMD váže na `exports`, ne na `globalThis`, proto se předává ručně: `globalThis.PLANTUML_VIZ = Viz` (zdokumentováno v README balíčku; `src/plantuml-loader.js`).
- **Velikost**: chunk 4,3 MB raw / 1,5 MB gzip (včetně Viz.js 1,4 MB), načte se jen u první poznámky s diagramem.
- **Rychlost**: první diagram včetně načtení enginu ~200 ms (macOS), ~255 ms (iOS Simulator). Další diagramy ve skrytém okně nelze spolehlivě měřit (bod 10).
- **Neověřeno**: wasm varianta (rychlejší, ale vyžaduje `unsafe-eval`), standardní knihovna `!include <C4/…>`, motivy `!theme` (potřebují `themes.js` vedle stránky, do bundlu se nekopíruje), lokální `!include` (potřebuje `PLANTUML_FILE_LOADER`), diagramy typu ditaa/dot, velmi složité diagramy a chování na reálném iPhonu (paměť).
- **Záloha** (server PlantUML, výchozí vypnutý, nastavuje uživatel) tedy **není pro základní provoz potřeba**. Má smysl ji nechat jako volbu pro diagramy, které engine nezvládne, nebo pro zařízení, kde 4 MB navíc vadí. Server by vyžadoval `connect-src`/`img-src` pro adresu uživatele (výjimka v CSP) a posílání zdroje diagramu ven – musí být výslovně zapnutý.

## Doporučení pro PreviewKit

1. **Zachovat architekturu**: `Web/` jako zdroj bundlu (esbuild při buildu aplikace), `renderMarkdown` jako čistá funkce, `note62://` s handlerem a CSP z prototypu, zprávy `ready / rendered / toggleTask / openNote / openURL / editLine / scrolled`. `Prototypes/Preview/Shared/NoteSchemeHandler.swift` a `PreviewController.swift` jsou použitelný základ.
2. **Změnit tabulku v docs/04**: bez `markdown-it-attrs` (vlastní pravidlo pro `{.třída}` za spanem), `@vscode/markdown-it-katex` je rozhodnuto, upozornit na záplatu multimd-table a na `-->` v atributech.
3. **Inkrementální vykreslení pro velké poznámky** (hlavní zbývající riziko): z mapy tokenů nejvyšší úrovně (`token.map`) znovu vykreslit a sanitizovat jen bloky zasažené změnou (rozdíl starého a nového textu po řádcích, rozšířený na hranice bloků), ostatní DOM ponechat; na plný překlad se vrátit při změně, která ovlivňuje celý dokument (definice poznámek pod čarou a odkazů `[x]: …`, `${toc}`, nadpisy kvůli obsahu a unikátním `id`, začátek či konec bloku kódu / `%%` / `$$`). Dá se očekávat cena úměrná velikosti změněného bloku místo celé poznámky. Neověřeno, v prototypu není.
4. Další úspora bez zásahu do architektury: sanitizovat po blocích a výsledek cachovat podle hashe zdroje bloku (DOMPurify je dnes téměř polovina času), a předávat do JS jen změněný text (rozdíl), ne celou poznámku (u 1 MB je přenos ~15–40 ms navíc).
5. **Swift řeší mapu odkazů a transkluze** (`VaultIndex.environment` je jen náhrada z prototypu): `links` pro cíle použité v textu a `notes` pro transkluzi (hloubka 3 a cykly hlídá i JS). Pro velké poznámky poslat `links` jen pro změněné řádky.
6. **Sjednotit `callAsync`** (přes `callAsyncJavaScript`, viz bod 9) a držet `unsafe-eval` mimo CSP; wasm variantu PlantUML nepoužívat, dokud to nebude nutné.
7. Diagramy: ponechat líné načítání, cache podle hashe zdroje a motivu a „staré SVG, dokud není nové“. Doplnit omezení počtu současných renderů a časový limit (Mermaid na nekonečném diagramu).
8. Scroll: ponechat kotvu na nejbližším prvku s `id` nad horním okrajem (morphdom páruje prvky bez `id` jen podle pozice, takže kotva na obyčejném odstavci po vložení nad ním „ujede“; samotest to hlídá) a `overflow-anchor: none`.
9. Před rozhodnutím změřit na **reálném iPhonu** (simulátor běží na CPU Macu) a v **neskrytém** okně (bod 10) propustnost diagramů.

## Neověřeno (shrnutí)

- Chování na fyzickém iPhonu / iPadu; čísla z iOS Simulatoru jsou jen orientační.
- Propustnost mnoha diagramů a rychlost druhého a dalších diagramů PlantUML (viz bod 10).
- wasm varianta PlantUML, `!include`, `!theme`, standardní knihovna PlantUML.
- Export PDF/HTML/tisk, `createPDF`, tiskové CSS.
- Klávesnicový vstup do editoru na iOS (testy volají logiku přímo), skutečné ukládání do souboru (prototyp upravuje jen text v editoru).
- Chování WKWebView při velkém počtu PDF iframe (PDF se v samotestu nevykresluje, ověřen je jen přepis na `<iframe>`).
- Synchronizace posunu na iOS: `UITextView.closestPosition(to:)` je použito bez vlastního hit-testu (v P1 vracelo nesmysly); při psaní kódu nebylo ověřeno vizuálně.
- Povolení vzdálených obrázků (`--remote-images`) je jen přepínač CSP, bez nastavení v UI.
