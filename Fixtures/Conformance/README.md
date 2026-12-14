# Fixtures pro testy shody MarkdownKitu (issue #172)

Soubory, ze kterých testy `SpecConformanceTests` a `MarkdownItDifferentialTests` (Packages/MarkdownKit) a `Web/test/conformance.test.js` čtou. Popis testů a výsledky jsou v `docs/02-format.md`, část „Shoda se specifikacemi“.

| Soubor | Co to je | Původ |
| --- | --- | --- |
| `commonmark-0.31.2-spec.json` | 652 příkladů CommonMark 0.31.2 (`markdown`, `html`, `example`, `section`) beze změny | https://spec.commonmark.org/0.31.2/spec.json |
| `gfm-0.29-extensions.json` | 28 příkladů rozšíření GFM 0.29-gfm (tabulky, úkoly, přeškrtnutí, rozšířené autolinky, zakázané HTML) ve stejném tvaru | oficiální stránka https://github.github.com/gfm/, příklady vyčte `scripts/gfm-spec-examples.py` |
| `note62-extras.json` | vlastní příklady Note62 (alerty, poznámky pod čarou, matematika, Obsidian syntax, úkoly) s očekávaným počtem prvků | psáno ručně |
| `markdown-it-signatures.json` | počty prvků, které náhled (markdown-it s konfigurací náhledu) najde v příkladech a v `Fixtures/SampleVault` | generuje `Web/scripts/conformance-signatures.mjs`, `npm test` v `Web/` hlídá, že je aktuální |
| `plantuml-blocks.json` | bloky `plantuml` v poznámce (nezavřený fence v citaci či seznamu, vnořené citace, delší fence, `~~~`, odsazený kód, HTML blok, atributy v info řetězci); `Web/test/plantuml-blocks.test.js` je ověřuje proti markdown-it, `PlantUMLBlocksTests` v MarkdownKitu proti parseru, z něhož `!include` bere bloky | psáno ručně |
| `plantuml-includes.json` | zdroj diagramu PlantUML a řádky `!include`, které přibalený engine skutečně vyžádá (komentáře, řetězce, `!include_once` a spol., síť, `<…>`, podmínky, pokračování řádku); `Web/test/plantuml-includes.test.js` spouští engine, `PlantUMLScannerConformanceTests` kontroluje skener | vzniká během běhu enginu, přegenerovat při změně verze `@plantuml/core` |
| `known-differences.json` | známé rozdíly MarkdownKitu proti referenci, s kategorií | psáno testy (`CONFORMANCE_WRITE=1`) a ručně |
| `link-destinations.json` | cíle Markdown odkazů (znakové reference, zpětná lomítka, procentové kódování, `<…>`, titulek, definice) a cesta, kterou je náhled opravdu zobrazí (`path`) | vzniklo z výstupu náhledu; `Web/test/link-destinations.test.js` hlídá shodu s rendererem, MarkdownKit (`LinkDestinationTests`) a ochrana příloh (`AttachmentLinkDestinationTests`) čtou stejnou tabulku |
| `LICENSE-CC-BY-SA-4.0.txt` | text licence Creative Commons Attribution-ShareAlike 4.0 International | https://creativecommons.org/licenses/by-sa/4.0/legalcode.txt |

## Licence a autorství

Specifikace CommonMark (John MacFarlane a spoluautoři) a specifikace GitHub Flavored Markdown (GitHub, vychází ze specifikace CommonMark) jsou šířeny pod licencí **Creative Commons Attribution-ShareAlike 4.0 International (CC BY-SA 4.0)**, https://creativecommons.org/licenses/by-sa/4.0/. Soubory `commonmark-0.31.2-spec.json` a `gfm-0.29-extensions.json` obsahují příklady z těchto specifikací (GFM je převedeno z HTML stránky do JSON, text příkladů je ponechán, jen tabulátor a mezera na konci řádku, které stránka kreslí jako `→` a zvýrazněný znak, jsou zpět obyčejnými znaky). Podle licence se uvádí původ (výše), odkaz na licenci a že soubory jsou upravené (převod do JSON). Na tyto soubory se vztahuje CC BY-SA 4.0, ne licence zbytku repozitáře; zbytek repozitáře příklady nepřebírá, jen je čte testy.

Ostatní soubory složky napsalo Note62.

## Obnovení

```sh
python3 scripts/gfm-spec-examples.py > Fixtures/Conformance/gfm-0.29-extensions.json   # jen při změně verze specifikace
cd Web && node scripts/conformance-signatures.mjs                                       # po změně náhledu nebo markdown-it
CONFORMANCE_WRITE=1 swift test --package-path Packages/MarkdownKit --filter "SpecConformanceTests|MarkdownItDifferentialTests"   # přepíše known-differences.json
```

Po `CONFORMANCE_WRITE=1` přečtěte nové záznamy v `known-differences.json` a opravte jejich kategorii.
