# 15 – Plán prací

Jak bude Note62 postupně vznikat. Pořadí se řídí třemi pravidly:

1. **Nejdřív největší rizika.** Co může shodit celý návrh (editor v TextKit 2, náhled ve WKWebView, chování WebDAV serverů, sandbox), se ověří prototypem dřív, než se na tom staví.
2. **Jádro bez UI.** Vault, parser, index a úkoly jsou čisté Swift balíčky s testy. Používá je aplikace pro Mac i iOS a headless na Linuxu, takže se píšou jednou a testují na skutečném vaultu přes CLI ještě před první obrazovkou.
3. **Co nejdřív používat naostro.** Každá fáze končí něčím, co jde reálně používat. Cílem je začít Note62 interně používat jako jedinou aplikaci na poznámky, jakmile pokryje denní práci na Macu i iPhonu.

Odhady jsou hrubé (vývoj po večerech s pomocí agentů) a po fázi 0 se zpřesní.

## Přehled

| Fáze | Název | Výsledek | Odhad |
| --- | --- | --- | --- |
| 0 | Základ a prototypy | repo, CI, 5 prototypů, rozhodnutí | 2–3 týdny |
| 1 | Jádro a CLI `n62` | balíčky VaultKit, MarkdownKit, IndexKit, TasksKit, LockKit; CLI nad skutečným vaultem | 3–4 týdny |
| 2 | Mac MVP | editor, náhled, strom, hledání, přílohy, témata, **zamčené poznámky** | 5–7 týdnů |
| 3 | Úkoly a pohledy | úkoly v aplikaci, notifikace, pohledy na úkoly, tabulka, kanban, kalendář | 3–4 týdny |
| 4 | Synchronizace | sync engine, WebDAV (primární), S3, historie verzí | 4–6 týdnů |
| 5 | iOS a iPadOS | aplikace pro iPhone a iPad, sdílení, widgety, Zkratky, hlasové poznámky, kresby Apple Pencil | 5–6 týdnů |
| — | **Interní používání** | Note62 jako jediná aplikace na poznámky během vývoje | – |
| 6 | Headless `note62d` | MCP server, iCal, sync server | 3–4 týdny |
| 7 | Agent a AI | panel agenta, ACP, přímá API, MCP v aplikaci, AI v zařízení, sémantické hledání, OCR, přímá verze pro Mac | 4–6 týdnů |
| 8 | Vydání | App Store (jen iOS), TestFlight, web note62.com, přímá verze Macu, dokumentace | 2–3 týdny |
| 9 | Další rozšíření | CloudKit, export do Připomínek/Kalendáře, editor témat, Handoff … | průběžně |

Oproti původnímu pořadí (0 prototypy → 1 Mac → 2 sync → 3 iOS → 4 přílohy → 5 úkoly → 6 agent):

- **Jádro a CLI jako samostatná fáze** – stejný kód potřebuje headless, a CLI umožní testovat parser a index na velkém vaultu bez UI.
- **Přílohy patří do Mac MVP** – bez obrázků a PDF nejde aplikace používat naostro.
- **Úkoly před synchronizací** – sync se pak testuje na vaultu s úkoly, opakováním a přílohami.
- **Headless před agentem** – je menší, staví jen na jádru a syncu a jeho MCP server agent v aplikaci znovu použije.
- **Zamčené poznámky brzy** – šifrovací jádro (LockKit) vzniká s jádrem ve fázi 1, UI v Mac MVP. Na formátu zamčeného souboru pak stojí synchronizace, historie verzí i index, takže ho není dobré přidávat dodatečně.

## Fáze 0 – Základ a prototypy

**Základ repa (první týden):**

- Xcode projekt s targety Note62-macOS a Note62-iOS, prázdné Swift balíčky podle [01](01-architektura.md).
- Swift 6, SwiftLint + swift-format, `.editorconfig`.
- GitHub Actions: build, `swift test`, lint. Na Linuxu (Docker, arm64 přes QEMU nebo arm runner) build balíčků jádra, aby se hned hlídala přenositelnost pro headless.
- Šablona PR, `CLAUDE.md`/`AGENTS.md` v repu s pravidly pro agenty (jazyk, struktura, testy).
- Testovací vault `Fixtures/SampleVault/`: ukázka všech prvků formátu (02), úkoly, přílohy, okrajové případy. Generátor velkého vaultu (`Tools/gen-vault`, např. 10 000 poznámek) pro testy výkonu.

**Prototypy** – každý v `Prototypes/<název>/` a končí krátkým záznamem rozhodnutí (`docs/adr/NNNN-<název>.md`: kontext, co se zkusilo, výsledek, rozhodnutí):

| # | Prototyp | Otázka | Kritérium úspěchu |
| --- | --- | --- | --- |
| P1 | Editor TextKit 2 | Zvládne zvýraznění a chipy plynule? Jde ukázat popover u kurzoru (Mac i iOS)? | psaní bez zasekávání v 1 MB poznámce, popover u `@` funguje |
| P2 | Náhled | markdown-it + pluginy + mermaid + KaTeX + @plantuml/core ve WKWebView přes `note62://` | všechny prvky z `Fixtures` se vykreslí, aktualizace do 100 ms, PlantUML funguje nebo je rozhodnutá záloha |
| P3 | WebDAV | Jak se chovají běžné servery (Nextcloud, Apache, nginx, `rclone`): ETag souborů i složek, `If-Match`, `Depth`, `MOVE` | tabulka chování serverů, rozhodnutí o minimálních požadavcích na server |
| P4 | Sandbox a CLI agent | spustí sandbox (původně Mac App Store) `claude-code-acp` přes `Process`? | ano / ne → rozhodnutí, co umí App Store verze (odpadlo, Mac App Store se ruší) |
| P5 | Swift na Linuxu | GRDB + Hummingbird na Linuxu (kontejner), paměť a rychlost indexace | build a běh v kontejneru, měření paměti a doby indexace 5 000 poznámek |

Pořadí: P1 a P2 první (jádro uživatelského zážitku), P3 a P5 paralelně, P4 kdykoli. Při neúspěchu P1 nebo P2 se návrh upraví, než začne fáze 2.

**Hotovo, když:** CI je zelená, všech pět záznamů rozhodnutí existuje, otevřené otázky 1–19 v [12](12-otevrene-otazky.md) mají odpověď nebo vlastníka.

## Fáze 1 – Jádro a CLI `n62`

| Balíček | Obsah |
| --- | --- |
| VaultKit | otevření složky, strom, čtení a atomický zápis, sledování změn (FSEvents / inotify), `.note62/` |
| MarkdownKit | tokenizér pro zvýraznění, parser rozšíření (wikilinky, embedy, callouty, tagy, badge, `%%`), rozlišení odkazů |
| IndexKit | SQLite + FTS5, inkrementální indexace, dotazy pro hledání, zpětné odkazy, tagy |
| TasksKit | gramatika úkolů (07), opakování, pohledy, úprava řádku úkolu v souboru |
| LockKit | formát `.n62lock`, šifrování a dešifrování, klíče a jejich přebalení, KDF, testovací vektory ([16](16-zamcene-poznamky.md)) |

CLI `n62` (Mac i Linux) jako testovací nástroj a základ headless:

```
n62 index <vault>            # postaví index, vypíše statistiku a chyby
n62 search <vault> "dotaz"   # fulltext
n62 tasks <vault> today      # pohledy na úkoly
n62 links <vault> --broken   # nevyřešené odkazy
n62 lock|unlock <soubor>     # zamčení a odemčení poznámky (test formátu)
```

- Testy: gramatika úkolů a opakování (konce měsíců, přestupné roky, časová pásma), rozlišení odkazů, přejmenování s úpravou odkazů, výkon indexace.

**Hotovo, když:** `n62` zaindexuje generovaný vault s 10 000 poznámkami v řádu sekund a všechny odkazy ve `Fixtures` rozliší podle pravidel v [02](02-format.md).

## Fáze 2 – Mac MVP

Pořadí uvnitř fáze:

1. Okno se třemi sloupci, výběr vaultu (bookmark), strom složek, otevření poznámky.
2. Editor z prototypu P1 → EditorKit: zvýraznění, chování kláves, ukládání, změny na disku.
3. Náhled z prototypu P2 → PreviewKit: režimy Editor / Náhled / Vedle sebe, synchronizace posunu.
4. Rychlé otevření ⌘O, hledání ⇧⌘F, paleta příkazů ⌘⇧P.
5. Odkazy: našeptávání `[[`, ⌘-klik, přejmenování a přesun s úpravou odkazů, zpětné odkazy.
6. Přílohy: vkládání, přetahování, náhled obrázků a PDF, přesun s poznámkou.
7. Karty, historie zpět/vpřed, osnova.
8. Denní poznámky, šablony, export PDF/HTML, tisk.
9. ThemeKit: vestavěná témata (Výchozí, Kyoto, Vysoký kontrast), světlý a tmavý režim.
10. Zamčené poznámky: zamknutí poznámky a složky, odemknutí Touch ID / heslem, automatické zamknutí, klíč pro obnovení, vyloučení z indexu, Spotlightu a agenta.

**Hotovo, když:** se na Macu dá celý den psát v reálném vaultu bez jiné aplikace (zatím bez úkolů a synchronizace) a interní build jde přes TestFlight pro macOS.

## Fáze 3 – Úkoly a pohledy

- Úkoly v editoru: stavy (značky jako text, čtverečky jen v náhledu), ⌘Enter, `done:`, opakování, popover s datem a časem, našeptávání `every` a `#`.
- Pohledy v levém panelu, blok ` ```tasks ` v náhledu, úpravy úkolu přímo v pohledu.
- Notifikace s akcemi (Hotovo, Odložit, Zítra).
- ViewsKit ([18](18-pohledy.md)): tabulkový pohled nad frontmatterem s úpravou hodnot, kanban úkolů a poznámek, kalendář úkolů s přetahováním termínů, blok ` ```view `.

**Hotovo, když:** pohledy odpovídají testovacím scénářům ve `Fixtures` a notifikace chodí ve správný čas, i u opakovaných úkolů a po změně časového pásma.

## Fáze 4 – Synchronizace

Pozn.: synchronizace patří do verze Pro, rozsah (iCloud/CloudKit vs. jen WebDAV / `note62d`) je otevřený, viz [11](11-distribuce.md#cenový-model-směr-podrobnosti-otevřené).

1. Sync engine nad abstraktním adaptérem, rozhodovací tabulka (06), diff3 pro konflikty – nejdřív s testovacím adaptérem v paměti a fuzz testy.
2. WebDAV adaptér – primární; testy proti Nextcloudu, Apache, nginx a `rclone` v Dockeru.
3. S3 adaptér (Garage v Dockeru, potom AWS S3).
4. Historie verzí, koš vaultu, okno konfliktů.
5. Šifrování na straně klienta (může se posunout až za vydání).

**Hotovo, když:** dva Macy synchronizují přes WebDAV vault týden bez ztráty dat a fuzz test běží v CI bez chyby.

## Fáze 5 – iOS a iPadOS

- Sdílené balíčky beze změny, nové jen UI: iPhone (zásobník, tab bar, lišta nad klávesnicí), iPad (tři sloupce, klávesnice).
- Editor a náhled z EditorKit / PreviewKit (iOS část prototypu P1).
- Synchronizace na pozadí, notifikace, fotoaparát a skenování dokumentů.
- Share extension a web clipper, widgety Dnes a Rychlé zachycení, App Intents, Spotlight.
- Zamčené poznámky s Face ID, rozostření v přepínači aplikací.
- Hlasové poznámky s přepisem v zařízení, kresby Apple Pencil ([05](05-prilohy.md), [17](17-hledani-a-ai.md)).

**Hotovo, když:** iPhone a iPad pokryjí denní práci (zápis, úkoly, rychlé zachycení, čtení) a jsou v TestFlightu.

## Interní používání

Po fázi 5 se Note62 stane jedinou aplikací na poznámky během vývoje (na Macu i iPhonu). Měsíc používání a seznam chyb a chybějících věcí určí priority pro fáze 6–9.

## Fáze 6 – Headless `note62d`

1. Linuxová varianta VaultKit (inotify) a konfigurace, Docker image.
2. iCal export úkolů (nejjednodušší, hned užitečné).
3. MCP server: nástroje pro čtení, potom pro zápis s auditním logem.
4. WebDAV sync server s rozšířeními Note62 (změny od tokenu, WebSocket s oznámením), viz [13](13-headless.md). Do té doby aplikace používají libovolný WebDAV server.
5. Návod na nasazení (kontejner, systemd, reverse proxy s TLS), monitoring.

Výjimka z pořadí: **iCal a MCP jen pro čtení jdou udělat hned po fázi 3** nad vaultem ve složce (varianta C), pokud budou chybět dřív.

## Fáze 7 – Agent a AI

Pozn.: agentní okno patří do verze Pro, viz [11](11-distribuce.md#cenový-model-směr-podrobnosti-otevřené).

1. Panel agenta s přímým API (Claude) a návrhy úprav s diffem a schválením.
2. ACP klient: lokálně přes stdio (přímá verze), vzdáleně přes `note62-bridge` / headless.
3. MCP server Note62 v aplikaci (sdílí nástroje s headless).
4. Další poskytovatelé (OpenAI, Gemini, Ollama; GitHub Models byl zrušen).
5. Rychlé akce AI nad poznámkou a výběrem (původně přes Apple Foundation Models, model v zařízení odstraněn v #823; akce dělá poskytovatel z nastavení).
6. Sémantické hledání (embeddingy v zařízení, hybridní řazení, režim `semantic` v MCP) a OCR obrázků a PDF ([17](17-hledani-a-ai.md)).
7. Přímá verze pro Mac: Sparkle, notarizace, DMG.

## Fáze 8 – Vydání

- App Store (jen iOS, zdarma): metadata, snímky obrazovky, zásady ochrany soukromí, privacy manifest, recenze.
- Web note62.com, dokumentace formátu, stažení přímé verze.
- Veřejný TestFlight, potom vydání.
- Cenový model: směr je v [11](11-distribuce.md#cenový-model-směr-podrobnosti-otevřené), podrobnosti podle rozhodnutí (otázka 1 v [12](12-otevrene-otazky.md)).

## Fáze 9 – Další rozšíření

Bez pevného pořadí, podle zkušenosti z používání (nápady mimo realizaci jsou zvlášť v [19](19-napady.md)): adaptér CloudKit (`CKSyncEngine`), export do Připomínek a Kalendáře, editor témat a sdílení témat, Handoff, Quick Note na Macu, notifikace z headless, webové rozhraní headless.

## Jak se pracuje

Podrobně v [20 – Plán vývoje](20-plan-vyvoje.md) (role, průběh úkolu, paralelizace, limity, backlog fáze 0).

- Každá fáze = milník v GitHubu, každá položka = issue. Práce po malých PR (větev → PR → review Codexu → squash-merge).
- Agenti (Claude Code, Codex) dělají většinu implementace po issue. Každé issue má jasné zadání, kritérium hotovo a odkaz na příslušný dokument v `docs/`.
- Dokumenty v `docs/` se aktualizují ve stejném PR jako kód, když se návrh změní. Rozhodnutí z prototypů jdou do `docs/adr/`.

## Čím se začne

1. Sloučit tento návrh.
2. Založit milníky fází 0–8 a issues pro fázi 0 v GitHubu.
3. Základ repa: Xcode projekt, balíčky, CI, `Fixtures/SampleVault`.
4. Prototyp P1 (editor) a P2 (náhled).
