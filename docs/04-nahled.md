# 04 – Náhled a export

## Technika

- `WKWebView` s přibaleným JS bundlem (žádné CDN, funguje offline). Zdroj je `Web/`, bundle sestavuje esbuild (`npm run bundle` ve `Web/`) do `Packages/PreviewKit/Sources/PreviewKit/Resources/web` a je součástí repa. `web/bundle-manifest.json` nese hash všech zdrojů a SHA-256 každého souboru: `npm run bundle:check` (běží v CI) selže, když se zdroje změnily a bundle ne, a test balíčku ověří soubory proti manifestu.
- Obsah se servíruje přes vlastní schéma `note62://` (`WKURLSchemeHandler`):
  - `note62://app/…` – HTML šablona, JS, CSS, písma z balíčku aplikace,
  - `note62://vault/<cesta>` – přílohy z vaultu (obrázky, PDF), handler kontroluje, že cesta nevede mimo vault (ani přes symbolický odkaz) a neservíruje skryté soubory a složky (`.note62`, `.git`).
- Z `file://` by prohlížeč blokoval ES moduly kvůli CORS, proto vlastní schéma.
- Content Security Policy: jen `note62:` a `data:`, žádné vzdálené zdroje. `script-src 'self' 'wasm-unsafe-eval'`: `'wasm-unsafe-eval'` dovolí jen kompilaci WebAssembly (engine Graphviz), `eval` a `new Function` zůstávají zakázané ([ADR 0010](adr/0010-graphviz-markmap.md)). Obrázky z internetu (`![](https://…)`) jsou ve výchozím stavu vypnuté (`PreviewSchemeHandler.allowsRemoteImages = false`). Volba v nastavení zatím není; jde jen o vlastnost `PreviewController.allowsRemoteImages`. Výchozí hodnota zůstává otevřená otázka.

## Vykreslování

markdown-it s pluginy (přesné balíčky a verze se zafixují v `package.json`, kompatibilita ověří prototyp):

| Funkce | Plugin |
| --- | --- |
| Footnotes | markdown-it-footnote |
| Nadpisy s kotvami, TOC `${toc}` | markdown-it-anchor + markdown-it-toc-done-right (vlastní pravidlo pro `${toc}`) |
| Tabulky s colspan / rowspan | markdown-it-multimd-table (`multibody: false`, záplata `md.utils.assign` pro markdown-it 13+) |
| Badge `[text]{.badge}` | markdown-it-bracketed-spans + vlastní pravidlo pro `{.třída}` (markdown-it-attrs rozbíjí colspan v tabulkách) |
| Zvýraznění `==` | markdown-it-mark |
| KaTeX | @vscode/markdown-it-katex (texmath vydává nestandardní prvky); `5 $ a 7 $` není matematika |
| Wikilinky, embed, callouty, úkoly, `%% %%`, bloky `tasks` a `view` | vlastní pluginy |
| Sanitizace HTML | DOMPurify na výsledném HTML, povolené schéma `note62:`; zdroj diagramu se nese jako text zástupného prvku |

- Wikilinky a embedy rozlišuje Swift strana. JS dostane spolu s textem mapu `cíl → cesta` z indexu, takže JS nic nehledá.
- Úkoly se vykreslí jako klikací čtverečky se zaoblenými rohy (prázdný, napůl vyplněný, s fajfkou, s mínusem), svisle vystředěné na první řádku textu (výška `1lh`, takže sedí při každé velikosti písma i u víceřádkového úkolu). Klik pošle zprávu do Swiftu (`WKScriptMessageHandler`), Swift upraví řádek v souboru a náhled se překreslí.
- Blok ` ```tasks ` vykreslí Swift: pošle do JS hotový seznam úkolů z indexu.
- Blok ` ```view ` (18) vyhodnotí Swift nad indexem a pošle do JS hotové texty tabulky, kanbanu nebo kalendáře (`PreviewEnvironment.viewBlocks`, klíč je text bloku jako u `tasks`); JS je jen vykreslí jako statické HTML. Poznámky v datech jsou indexy do seznamu cest od Swiftu, klik (otevření poznámky, tlačítko „Otevřít jako pohled“) se řeší podle těchto dat, ne podle DOM. Export blok kreslí staticky bez tlačítka, nevyhodnocený blok je zástupný text.

## Diagramy

- **Mermaid:** mermaid.js přibalený v bundlu, vykreslení na straně klienta. Téma světlé/tmavé podle systému.
- **PlantUML:** @plantuml/core (TeaVM build PlantUML do JS) běží ve `WKWebView` na macOS i iOS bez `unsafe-eval` (ověřeno prototypem, [ADR 0002](adr/0002-nahled.md)); první diagram ~200 ms včetně načtení enginu. Mermaid (~5 MB) i PlantUML (~4 MB) se načítají líně. Záložní server PlantUML zatím není (`Web/src/diagrams.js` vykresluje jen v prohlížeči; návrh: volitelná záloha, vypnutá ve výchozím stavu kvůli soukromí); neověřeno `!include`, `!theme` a fyzický iPhone.
- **Čitelnost textu v PlantUML:** engine barví veškerý text jednou barvou tématu (černá ve světlém, bílá v tmavém), i když autor dal prvku vlastní výplň (`participant "Web App" #navy`). Po vykreslení a sanitizaci (`Web/src/diagram-contrast.js`) se každý text s barvou tématu přiřadí k nejmenšímu vyplněnému tvaru, ve kterém leží; má-li proti jeho výplni kontrast pod 4,5 (WCAG AA), dostane černou nebo bílou podle vyššího kontrastu. Barva zadaná autorem (`<color:red>`) a text mimo tvary (popisky šipek, jména aktérů) se nemění. Mermaid a Graphviz tuto úpravu zatím nemají (Graphviz zapisuje barvy výplní jménem, např. `navy`, takže by úprava potřebovala tabulku jmen barev).
- **Graphviz (DOT):** bloky ` ```dot ` a ` ```graphviz `. `@viz-js/viz` (Graphviz přeložený do WebAssembly, ~1,5 MB, 0,5 MB gzip) se načte líně při prvním diagramu; vyžaduje `'wasm-unsafe-eval'` v CSP ([ADR 0010](adr/0010-graphviz-markmap.md)). Výchozí barvy čar, šipek a textu a průhledné pozadí se berou z tématu (světlé / tmavé); barvy zapsané ve zdroji platí dál. Chyba zdroje se zobrazí jako u ostatních diagramů, s hláškou Graphvizu. Výstup prochází DOMPurify (profil SVG).
- **Markmap:** blok ` ```markmap `, osnova z nadpisů a (vnořených) odrážek. Knihovna `markmap-view` (d3) kreslí do skrytého SVG, ponechá se jen výsledné statické SVG: všechny uzly rozbalené, bez přiblížení, posunu a panelu nástrojů. Osnovu převádí vlastní malý převod nad markdown-it (ne `markmap-lib`, který by přinesl druhý markdown-it, KaTeX, highlight.js a Prism); surové HTML ve zdroji zůstane textem. Text uzlů je v `<foreignObject>`, proto má DOMPurify pro tento druh diagramu povolený `foreignObject` s HTML uvnitř (bez skriptů, obrázků a formulářů). Barvy textu a kódu přebírá z CSS proměnných tématu.
- Výsledek diagramu (SVG) se cachuje podle hashe zdroje, takže při psaní jinde v poznámce se diagram nevykresluje znovu.
- **Zmenšený diagram v plné velikosti:** diagram (jakýkoli prvek `.diagram` s SVG, bez výčtu druhů; i vložený a v náhledu souboru diagramu), který je vykreslený užší než jeho přirozená šířka (z atributu `width`, `max-width` Mermaidu nebo `viewBox`), má kurzor lupy a po kliknutí, Enteru nebo mezerníku se otevře ve 100% velikosti v překryvu uvnitř stránky náhledu (`Web/src/diagram-zoom.js`). Překryv se posouvá, zavře ho Esc, klik mimo panel nebo tlačítko; barvy bere z proměnných `--n62-*`, takže sleduje světlý i tmavý vzhled. Zvolen překryv, ne nativní okno: nepotřebuje zprávu do aplikace, funguje stejně na macOS i iOS, SVG už je ve stránce a CSP se nemění. Rozhodnutí se přepočítá při změně šířky, po překreslení diagramu a po rozbalení sekce. Nezmenšený diagram, chybový blok i diagram s neznámou přirozenou velikostí se nemění; klik na odkaz v diagramu a klik při označeném textu okno neotevřou. Popisek pro VoiceOver jde přes lokalizaci (`diagram.zoom`, `diagram.zoom.close`). Neověřeno: gesto přiblížení na iOS (list s pinch) je případně navazující issue.
- Chyba v diagramu se zobrazí místo diagramu jako červený blok s hláškou, zbytek náhledu funguje.
- **Soubor diagramu** (`.mermaid`, `.mmd`, `.puml`, `.plantuml`, [05](05-prilohy.md)): náhled se vykreslí z celého souboru jako jeden diagram. Aplikace předá náhledu text souboru obalený do bloku ` ```mermaid ` nebo ` ```plantuml ` (`OpenNote.previewSource`; ohrada je delší než nejdelší řada zpětných apostrofů ve zdroji), takže diagram kreslí stejný vykreslovač včetně cache a chybové hlášky. Přepínač Editor / Vedle sebe / Náhled funguje jako u poznámky. Vložení do poznámky viz níže. Export do HTML a PDF a tisk jsou u souboru diagramu vypnuté (export diagramu do obrázku je samostatná práce).

- **Vložený soubor diagramu** (`![[tok.puml]]`, `![[tok.mermaid]]`, `[[…]]` na něj je odkaz, který soubor otevře): náhled ho vykreslí na místě vložení stejným vykreslovačem jako blok kódu (cache SVG i chybová hláška platí). Stránka vloženou poznámku vykreslí z textu, který jí dá aplikace (`PreviewEnvironment.embeddedNotes`); u souboru diagramu je to blok ` ```mermaid ` nebo ` ```plantuml ` se zdrojem souboru a cesta souboru má pro stránku příponu `.n62diagram.md` (`DiagramFile.embedPath`), takže web bundle zůstal beze změny. Aplikace cestu při kliknutí převede zpět. Soubor se čte při vykreslení a znovu po každé změně souborů vaultu (`VaultSession.diagramRevision`), takže úprava diagramu (i v jiném okně nebo aplikaci) se v otevřené poznámce projeví; neuložený text diagramu otevřeného v editoru se do vložení nepromítne, až po uložení. Chybějící soubor (nebo větší než 1 MB, nebo ne text UTF-8) je nenalezené vložení jako u chybějícího obrázku. Export HTML, PDF a tisk poznámky mají vložený diagram jako SVG jako blok kódu s diagramem. Velikost (`|300`) a `#fragment` se u diagramu nepoužívají.

## Aktualizace při psaní

- Swift pošle text do JS s prodlevou 150 ms po poslední úpravě. U delších poznámek (od 2 kB) posílá jen změnu proti textu, který stránka drží (rozsah, vložený text, délka a revize základu); nesouhlasí-li stránka, pošle se celý text.
- Poznámka se drží jako seznam bloků nejvyšší úrovně (řádky `data-line`, uzly DOM). Úprava se najde porovnáním starého a nového textu (společný začátek a konec), znovu se rozparsuje jen **okno**: od bloku před změnou po první blok, který se po úpravě rozparsuje stejně (stejný začátek a rozsah po posunu o přidané řádky). Blokový parser závisí jen na řádcích od začátku bloku, takže všechny další bloky zůstanou. Okno se vykreslí, sanitizuje a přes morphdom vloží do živého DOM, bloky pod ním jen dostanou posunuté `data-line`. Uzly mimo okno se nemění (zachová se jejich identita, otevřené `<details>`, hotové diagramy).
- Co není lokální, překreslí všechny bloky, ale jen bloky, jejichž výsledné HTML se liší, se sanitizují a morphují: nadpisy (unikátní `id`, obsah `${toc}`), poznámky pod čarou, definice odkazů `[x]: …`, změna počtu transkluzí (jejich `id` se číslují v dokumentu), změna prostředí (odkazy, vložené poznámky, popisky). Surové HTML, které není samostatné (nezavřený tag by v prohlížeči pohltil další bloky), vykreslí celou poznámku jako jeden kus (jako dřív).
- Každý blokový element dostane `data-line` z `token.map`. Podle toho funguje synchronizace posunu. Test (`Web/test/incremental.test.js`, náhodné úpravy souborů ze SampleVault a stovky tisíc kroků při delším běhu `PREVIEW_FUZZ_ROUNDS`) ověřuje, že DOM po inkrementálních aktualizacích je stejný jako po plném vykreslení; stejnou kontrolu (`window.note62.verify()`) běží selftest ve skutečném WKWebView.
- **Výkon (PreviewKit, [ADR 0002](adr/0002-nahled.md) měřil prototyp: 1 MB prózy ~280 ms, hustých úkolů ~1,8 s):** psaní do poznámky o 1 MB (macOS, Apple M1 Max, Release, od textu ve Swiftu po hotové DOM bez 150ms prodlevy): próza medián 4,4 ms (p95 12 ms), nový řádek 4,6 ms, úkoly ze SampleVault 8,6 ms (p95 33 ms), velmi husté úkoly (105 000 prvků) 10 ms (p95 26 ms). Úprava nadpisu (plné překreslení se znovupoužitím shodných bloků) 73 ms u prózy, 470 ms u hustých úkolů a ~1,1 s u spojených poznámek se stejnými nadpisy (číslování duplicitních `id`). První vykreslení 1 MB: 0,5 s próza, 1–2 s úkoly. Rozdíl proti prototypu je zejména v tom, že se neparsuje, nesanitizuje a nemorphuje celý dokument.
- **Bezpečnost mostu:** zprávy z JS se přijímají jen z hlavního rámu a nesou revizi dokumentu a cestu poznámky; zpráva ze zastaralého náhledu se zahodí. Všechny hodnoty se validují ve Swiftu (`BridgeMessage`): řádky jsou celá nezáporná čísla (ne logická hodnota), cesty relativní bez `..`, řídicích znaků a zpětných lomítek, `openURL` jen `http`, `https`, `mailto` s hostem, délky textů jsou omezené. HTML soubory z vaultu se neservírují jako dokument (jen `text/plain`) a odpovědi schématu `note62://` mají CSP se `sandbox`.
- **iOS 18 a Xcode 27 SDK:** `callAsyncJavaScript` přilinkuje `libswiftWebKit`, který na iOS 18 chybí; PreviewKit používá `evaluateJavaScript` a zprávy.

## Téma

`PreviewController.setTheme(_:colorScheme:)` přijímá CSS proměnné `--n62-*` jako řetězec: buď deklarace (`--n62-background: #fff; …`), nebo celý blok `:root { … }`, který píše ThemeKit (`ThemeCSS.render`; selektor se ignoruje, `color-scheme: dark;` určí světlý či tmavý režim). `PreviewTheme` je ověří (jméno `--n62-…`, hodnota jen barva, délka, seznam písem nebo `calc()`; žádné `url()`, `;`, `{}`, `!important`) a stránka je nastaví jednu po jedné jako vlastnosti kořenového elementu (`setProperty`), takže hodnota nemůže nést pravidlo. Stránka používá názvy tokenů z ThemeKit: `--n62-background`, `--n62-text`, `--n62-text-muted`, `--n62-border`, `--n62-chrome`, `--n62-accent`, `--n62-code-bg`, `--n62-highlight-bg`, `--n62-highlight-fg`, `--n62-heading`, `--n62-quote-bar`, `--n62-tag-fg`, `--n62-tag-bg`, `--n62-font-preview`; `--n62-danger` a `--n62-mono` nemají v tématu odpovídající token a mají jen výchozí hodnotu. Co hostitel nepošle, má výchozí hodnotu (světlou nebo tmavou podle systému či `colorScheme`).

## Synchronizace posunu (režim Vedle sebe)

- Editor → náhled: `PreviewController.scroll(toLine:)` (zlomkový řádek); náhled se posune na odpovídající element podle `data-line` (s interpolací uvnitř bloku).
- Náhled → editor: delegát dostane `preview(_:didScrollToLine:)`; ozvěna vlastního `scroll(toLine:)` (400 ms) se zahazuje, aby se editor a náhled nehonily. `firstVisibleLine()` vrátí řádek nahoře.
- Klik na úkol a otevření odkazu jsou události delegáta (`toggleTaskAtLine`, `setTask`, `openNote`, `openURL`, `editLine`); úpravu řádku dělá hostitel přes TasksKit a pošle nový text.
- Dvojklik v náhledu přepne do editoru na odpovídající řádek.

## Kontextové menu (Mac)

Pravé tlačítko v náhledu otevře vlastní menu aplikace (standardní `NSMenu`) místo systémového menu webového pohledu. Stránka jen popíše, co je pod kurzorem (zpráva `contextMenu`: úkol, odkaz, obrázek, výběr, řádek zdroje), menu staví hostitel. Co menu nabídne, určuje čistá funkce `PreviewMenu.items(for:)` (PreviewKit, s testy); popis ze stránky `BridgeMessage` ověřuje stejně přísně jako ostatní zprávy (cesty, adresy, čísla řádků, razítko dokumentu).

- **Nad úkolem** (i nad jeho textem): Otevřený, Rozpracovaný (`[@]`), Hotový (`[x]`), Zrušený (`[-]`); aktuální stav je zaškrtnutý. Zápis jde stejnou cestou jako klik na zaškrtávátko: úkol poznámky se změní v editoru jako úprava uživatele (jde vrátit zpět, `EditorSession.setTask`), úkol z bloku ```` ```tasks ```` přes `VaultSession.editTask` na řádku, jak ho pohled viděl. Otevřený nebo rozpracovaný úkol se označením Hotový dokončí jako při kliku (`done:`, opakovaný úkol dostane další výskyt); stav, který už úkol má, se nemění. Pod stavy jsou podnabídky **Priorita** (Žádná, Nízká `!`, Střední `!!`, Vysoká `!!!`), **Opakování** (Žádné, Každý den, Každý týden, Každý měsíc, Každý rok; ručně zapsané opakování je zatržená položka navíc bez akce) a **Termín** (Dnes, Zítra, Příští týden = za 7 dní, Bez termínu; čas termínu zůstane). Aktuální hodnota je zatržená. Co úkol má, nezná stránka: `PreviewMenu` dostane `PreviewTaskDetails` od hostitele (`PreviewControllerDelegate.preview(_:detailsOf:)`, SharedUI čte řádek úkolu), volba jde zpět přes `preview(_:change:of:)` a zapíše se jako změna stavu (`VaultSession.editTask`, jeden krok zpět, změna otevřené poznámky v editoru). Menu je nativní, webový balík se kvůli tomu nepřestavuje. Úkol v převzaté poznámce (`![[…]]`) se z náhledu nemění, menu mu stavy nenabídne.
- **Nad odkazem:** Otevřít odkaz, Kopírovat odkaz (u webového odkazu adresa, u odkazu na poznámku nebo přílohu `[[cíl#oddíl]]`).
- **Nad obrázkem:** Kopírovat obrázek (soubor z vaultu se čte stejnými pravidly jako požadavek stránky, vzdálený obrázek jen když jsou vzdálené obrázky povolené).
- **Nad výběrem textu:** Kopírovat.
- **Vždy:** Upravit poznámku. Přepne do editoru a vybere řádek bloku pod kurzorem (mimo blok řádek, kde je náhled posunutý); stejně se chová dvojklik.
- Položky systémového menu (Znovu načíst, Zpět, Vpřed, Prozkoumat prvek, otevření v novém okně, stažení) se nenabízejí. Rámec uvnitř stránky, který stránka nevidí, dostane systémové menu bez nich (`PreviewWebView`).
- Texty menu jsou v `Localizable.strings` PreviewKitu (cs, en). Na iOS zůstává systémové menu, stránka o vlastní menu nežádá (hostitel nastaví `window.note62NativeMenu` jen na Macu).

Kurzor nad zaškrtávátkem je stabilně ručička: v režimu Náhled leží skrytý editor pod náhledem na celou šířku a jeho textový kurzor (I) se přes průhlednost (`opacity`) nepřestal hlásit AppKitu, takže se mohl při novém vyhodnocení kurzorů okna (posun, překreslení po kliku) krátce prosadit nad ručičku webového pohledu. Editor je v tomto režimu skrytý i pro AppKit (`EditorView.isObscured`).

## Režimy zobrazení

- **Editor**, **Náhled**, **Vedle sebe** (⌘E přepíná editor ↔ náhled, ⌘⇧E vedle sebe).
- Na iPhonu jen Editor / Náhled, na iPadu i Vedle sebe.
- Režim se pamatuje pro každou kartu.

## Export a tisk

Export (HTML, PDF) a tisk jsou zatím zapojené jen v aplikaci pro macOS (`Apps/Note62-macOS/NoteExport.swift`); iOS je nevolá.

| Formát | Jak |
| --- | --- |
| PDF | tisková operace webového pohledu (`NSPrintOperation`) s tiskovým CSS, jen na macOS; podrobnosti níže |
| Tisk | ⌘P, systémový dialog tisku z náhledu |
| HTML | jeden soubor: HTML + inline CSS + obrázky jako `data:` URI + diagramy jako inline SVG |
| Markdown pro sdílení (zatím není: `NoteExport.Format` má jen HTML a PDF) | volitelně převede `[[wikilinky]]` na běžné odkazy a `![[obrázek]]` na `![](...)` a zkopíruje přílohy vedle |

- Export dělá `PreviewExporter` v PreviewKit: vlastní stránka s týmž kódem, tématem a vaultem jako náhled, takže nezávisí na tom, co okno zrovna ukazuje (náhled nemusel být vůbec otevřený). Text bere z editoru, včetně neuložených změn.
- PDF: tisková operace webového pohledu do souboru (`NSPrintOperation` s `jobDisposition = .save`), takže je stránkované a nese tiskové CSS; `WKWebView.createPDF` dává jen jednu dlouhou stránku. Okraje 54 pt, zalomení se vyhýbá kódu, tabulkám a obrázkům a nechává nadpis s textem. Záhlaví s názvem zatím není (WebKit nezná `@page` záhlaví).
- ⌘P tiskne tutéž stránku se světlým tématem (papír), systémový panel tisku.
- HTML: jeden soubor bez skriptu. Obrázky z vaultu jsou `data:` URI (nad 25 MB dohromady zůstanou odkazem), písma vzorců jen v poznámce se vzorci. Odkazy na poznámky a přílohy vaultu ztratí adresu (mimo aplikaci nic neotevřou), text zůstane.
- Export celé složky do HTML (jednoduchý statický web) – ne v první verzi, otevřená otázka.
- Transkluze `![[Poznámka]]` se při exportu vloží celé.
