# 04 – Náhled a export

## Technika

- `WKWebView` s přibaleným JS bundlem (sestavený esbuildem při buildu aplikace, žádné CDN, funguje offline).
- Obsah se servíruje přes vlastní schéma `note62://` (`WKURLSchemeHandler`):
  - `note62://app/…` – HTML šablona, JS, CSS, písma z balíčku aplikace,
  - `note62://vault/<cesta>` – přílohy z vaultu (obrázky, PDF), handler kontroluje, že cesta nevede mimo vault.
- Z `file://` by prohlížeč blokoval ES moduly kvůli CORS, proto vlastní schéma.
- Content Security Policy: jen `note62:` a `data:`, žádné vzdálené zdroje. Obrázky z internetu (`![](https://…)`) se načtou jen po zapnutí v nastavení (návrh: výchozí zapnuto, otevřená otázka).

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
| Wikilinky, embed, callouty, úkoly, `%% %%`, blok `tasks` | vlastní pluginy |
| Sanitizace HTML | DOMPurify na výsledném HTML, povolené schéma `note62:`; zdroj diagramu se nese jako text zástupného prvku |

- Wikilinky a embedy rozlišuje Swift strana. JS dostane spolu s textem mapu `cíl → cesta` z indexu, takže JS nic nehledá.
- Úkoly se vykreslí jako klikací kroužky. Klik pošle zprávu do Swiftu (`WKScriptMessageHandler`), Swift upraví řádek v souboru a náhled se překreslí.
- Blok ` ```tasks ` vykreslí Swift: pošle do JS hotový seznam úkolů z indexu.

## Diagramy

- **Mermaid:** mermaid.js přibalený v bundlu, vykreslení na straně klienta. Téma světlé/tmavé podle systému.
- **PlantUML:** @plantuml/core (TeaVM build PlantUML do JS) běží ve `WKWebView` na macOS i iOS bez `unsafe-eval` (ověřeno prototypem, [ADR 0002](adr/0002-nahled.md)); první diagram ~200 ms včetně načtení enginu. Mermaid (~5 MB) i PlantUML (~4 MB) se načítají líně. Server PlantUML zůstává jen jako volitelná záloha (vypnuto ve výchozím stavu, kvůli soukromí); neověřeno `!include`, `!theme` a fyzický iPhone.
- Výsledek diagramu (SVG) se cachuje podle hashe zdroje, takže při psaní jinde v poznámce se diagram nevykresluje znovu.
- Chyba v diagramu se zobrazí místo diagramu jako červený blok s hláškou, zbytek náhledu funguje.

## Aktualizace při psaní

- Swift pošle text do JS s prodlevou 150 ms po poslední úpravě.
- JS vykreslí HTML a aktualizuje DOM přes morphdom (jen změněné uzly). Posun stránky se nezmění a diagramy, které se nezměnily, zůstanou.
- Každý blokový element dostane `data-line` z `token.map`. Podle toho funguje synchronizace posunu.
- **Výkon (prototyp, [ADR 0002](adr/0002-nahled.md)):** běžná poznámka do 100 ms (psaní ~5 ms), ale 1 MB prózy ~280 ms a 1 MB hustých úkolů ~1,8 s na Macu, protože se vždy vykreslí a sanitizuje celý dokument. PreviewKit proto vykresluje **inkrementálně po blocích** (změněné bloky podle `data-line`).
- **Bezpečnost mostu:** zprávy z JS se přijímají jen z hlavního rámu a nesou revizi dokumentu a cestu poznámky; zpráva ze zastaralého náhledu se zahodí. Všechny hodnoty (řádky, cesty, URL) se validují ve Swiftu. HTML soubory z vaultu se neservírují jako dokument (jen `text/plain`) a odpovědi schématu `note62://` mají CSP se `sandbox`.
- **iOS 18 a Xcode 27 SDK:** `callAsyncJavaScript` přilinkuje `libswiftWebKit`, který na iOS 18 chybí; PreviewKit používá `evaluateJavaScript` a zprávy.

## Synchronizace posunu (režim Vedle sebe)

- Editor → náhled: první viditelný řádek editoru se najde v `data-line` a náhled se posune na odpovídající element (s interpolací uvnitř bloku).
- Náhled → editor: obráceně.
- Dvojklik v náhledu přepne do editoru na odpovídající řádek.

## Režimy zobrazení

- **Editor**, **Náhled**, **Vedle sebe** (⌘E přepíná editor ↔ náhled, ⌘⇧E vedle sebe).
- Na iPhonu jen Editor / Náhled, na iPadu i Vedle sebe.
- Režim se pamatuje pro každou kartu.

## Export a tisk

| Formát | Jak |
| --- | --- |
| PDF | `WKWebView.createPDF` s tiskovým CSS (okraje, zalomení stránek před H1/H2 volitelně, záhlaví s názvem) |
| Tisk | ⌘P, systémový dialog tisku z náhledu |
| HTML | jeden soubor: HTML + inline CSS + obrázky jako `data:` URI + diagramy jako inline SVG |
| Markdown pro sdílení | volitelně převede `[[wikilinky]]` na běžné odkazy a `![[obrázek]]` na `![](...)` a zkopíruje přílohy vedle |

- Export celé složky do HTML (jednoduchý statický web) – ne v první verzi, otevřená otázka.
- Transkluze `![[Poznámka]]` se při exportu vloží celé.
