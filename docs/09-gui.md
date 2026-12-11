# 09 – GUI

Návrh hlavního okna pro Mac: [Note62 – macOS GUI (canvas)](https://claude.ai/artifact/EtFGLtXawbSy1k9J2iAybB). Zatím jen ve světlé verzi.

## Vizuální styl

- Akcent `#1F6FEB` (tmavý režim `#3B82F6`). Modrý puntík se opakuje v logu, u výběru, aktivní karty, agenta a kontextu.
- Písma: Inter pro UI (návrh – alternativa je systémové SF Pro, které lépe sedí k nativním prvkům), JetBrains Mono pro editor, Barlow Condensed jen v logu.
- Světlý i tmavý režim podle systému, volitelně vynucený. Celý vzhled určuje téma, viz [14 – Témata](14-temata.md).
- Standardní systémové prvky (toolbar, sidebar, sheety), aby aplikace vypadala nativně v aktuálním systému. Vlastní vzhled jen pro editor, chipy a panel agenta.

## macOS

### Okno

- Tři sloupce: levý panel (240 pt), střed, panel agenta (340 pt, skrývatelný ⌘⇧A). Implementace: `NavigationSplitView` (levý panel + střed) s `.inspector` pro panel agenta. Pod nimi běží `NSSplitViewController`, takže okno má sjednocenou lištu, přepínač panelu, šířky sloupců i obnovu stavu jako nativní okno, a stejný kód jde použít na iPadu. Vlastní `NSSplitViewController` přijde, až bude potřeba něco, co SwiftUI nenabídne (například karty nad editorem).
- Horní lišta sjednocená s titulkem okna: skrytí levého panelu, zpět / vpřed (⌘[ / ⌘]), cesta k poznámce (klik na část cesty otevře složku), hledání (⇧⌘F), přepínač Editor / Náhled / Vedle sebe, stav synchronizace, tlačítko Agent.
- Vlastní karty nad editorem (ne systémové karty oken). Klik v levém panelu nahradí aktuální kartu, pokud není připnutá, ⌘-klik otevře novou kartu.
- Více oken (⌘⇧N nové okno) a poznámka v samostatném okně (dvojklik na kartu).
- Režim soustředění (⌃⌘F): skryje panely, celá obrazovka, jen editor.

### Levý panel

Stav okna a stromu drží view modely v `SharedUI` (`AppModel`: vault a seznam vaultů, `VaultSession`: strom, rozbalení, výběr, otevřená poznámka, reakce na `VaultWatcher`). Sken a čtení souborů běží mimo hlavní vlákno, strom se zobrazuje jako plochý seznam viditelných řádků (rozbalují se jen otevřené složky), takže vault s 10 000 poznámkami nezasekne okno. Strom ukazuje složky a poznámky `.md`; ostatní soubory a ignorované položky (`.trash`, `.note62`, `ignore` v `settings.json`) ne. Řazení: složky první, potom názvy podle přirozeného pořadí (`2` před `10`).

1. Výběr vaultu (menu s vaulty, „Otevřít složku…“, „Nový vault…“).
2. Pohledy na úkoly s počty: Dnes, Po termínu, Rozpracované, Nadcházející.
3. Kalendář denních poznámek (sbalitelný).
4. Oblíbené (připnuté poznámky a složky).
5. Strom složek. Přetažení = přesun s úpravou odkazů. Kontextové menu: nová poznámka, nová složka, přejmenovat, zobrazit ve Finderu, kopírovat odkaz, přesunout do koše.
6. Pohledy: uložené tabulky, kanbany a kalendář úkolů ([18](18-pohledy.md)).
7. Tagy (sbalitelné), klik otevře pohled podle tagu.
8. Dole: Nová poznámka (⌘N), Nastavení.

### Pravý panel

Přepínatelné záložky: **Agent**, **Zpětné odkazy**, **Osnova**, **Vlastnosti** (frontmatter jako formulář).

- **Zpětné odkazy:** poznámky, které na aktuální odkazují, s úryvkem kontextu. Druhá sekce „Nepropojené zmínky“: poznámky, které obsahují název poznámky jako text, s tlačítkem „Propojit“ (vytvoří `[[ ]]`).
- **Osnova:** nadpisy, klik skočí, aktuální sekce zvýrazněná.

### Rychlé otevření a hledání

- **⌘O Rychlé otevření:** fuzzy hledání názvů a aliasů, nedávné nahoře. Enter otevře v aktivní kartě, ⌘Enter otevře v nové kartě (poznámka, kterou už má otevřenou nějaká karta, se jen aktivuje), když nic neodpovídá, Enter vytvoří novou poznámku.
- **⇧⌘F Hledání ve vaultu:** fulltext přes FTS5 s operátory `tag:`, `path:`, `task:`, uvozovky pro frázi. Výsledky s úryvky. Enter otevře poznámku na řádku prvního výskytu.
- **⌘⇧P Paleta příkazů:** všechny příkazy aplikace s jejich zkratkami.

Implementace (Mac): panely (`QuickOpenView`, `VaultSearchView`, `CommandPaletteView`) jsou plovoucí okna přes hlavní okno, logika je ve view modelech v `SharedUI` (`QuickOpenModel`, `VaultSearchModel`, `CommandPaletteModel`).

- **Index:** `VaultSession` otevře `IndexKit` pro vault na pozadí hned po prvním skenu stromu (databáze v `Application Support/Note62/<vaultID>/index/`, ne ve vaultu) a pak ho udržuje z událostí watcheru. Rychlé otevření funguje hned ze stromu, názvy a aliasy z indexu se doplní, jakmile je index hotový. Hledání ve vaultu čeká na index (v levém panelu a v panelu hledání se ukáže „Indexuji…“).
- **Rychlé otevření:** každé slovo dotazu se musí shodovat (podřetězec nebo písmena za sebou) s názvem, aliasem nebo cestou, bez ohledu na velikost písmen a diakritiku. Pořadí: přesný název, začátek názvu, začátek slova, ostatní; nedávno otevřené poznámky (pamatují se pro každý vault) mají malý náskok a při prázdném dotazu jsou nahoře. Když nic nevyhovuje, Enter vytvoří poznámku s názvem podle dotazu ve složce vybrané položky.
- **Hledání:** operátory `tag:` a `path:` zužují výsledky (samotné operátory vypíšou odpovídající poznámky), `task:` zatím chybí. Řádek výskytu se určuje při otevření z textu poznámky (první řádek s nejvíce slovy dotazu), editor ho označí a odroluje na něj.
- **Paleta příkazů:** příkazy, které jdou v daném okamžiku spustit, s jejich zkratkami; naposledy použité nahoře. ⌘N (nová poznámka) vytvoří „Bez názvu“ ve složce vybrané položky.
- Zatím chybí: ⌘Enter v hledání ve vaultu (v rychlém otevření funguje), živý náhled výsledku hledání, zkratka ⌘K (kolize s vložením odkazu v editoru, viz [03](03-editor.md); do rozhodnutí se nepoužívá).

![Hledání ve vaultu](screenshots/f2-4-hledani-ve-vaultu.jpg)
![Rychlé otevření podle aliasu](screenshots/f2-4-rychle-otevreni.jpg)
![Paleta příkazů](screenshots/f2-4-paleta-prikazu.jpg)

### Klávesové zkratky (výběr)

| Zkratka | Akce |
| --- | --- |
| ⌘N / ⌘⇧N | nová poznámka / nové okno |
| ⌘⇧O | otevřít složku s vaultem |
| ⌘O | rychlé otevření |
| ⌘⇧F | hledání ve vaultu |
| ⌘⇧P | paleta příkazů |
| ⌘D | dnešní denní poznámka |
| ⌥⌘← / ⌥⌘→ | denní poznámka předchozího / dalšího dne |
| ⌘E / ⌘⇧E | editor ↔ náhled / vedle sebe |
| ⌘⇧A | panel agenta |
| ⌘T / ⌘W | nová karta / zavřít kartu |
| ⌃Tab | další karta |
| ⌘[ / ⌘] | zpět / vpřed |
| ⌥⌘O | osnova v pravém panelu |
| ⌘1–⌘6 | úroveň nadpisu (v editoru) |
| ⌘P | tisk (export do HTML a PDF je v menu Soubor) |
| ⌘L | zamknout zamčené poznámky ([16](16-zamcene-poznamky.md)) |
| ⌘⇧R | nahrát hlasovou poznámku |

Zkratky půjdou přemapovat v nastavení (pozdější verze).

### Nastavení (okno Settings)

| Panel | Obsah |
| --- | --- |
| Obecné | jazyk, výchozí režim zobrazení, spouštění |
| Vzhled | téma pro světlý a tmavý režim, akcent, volby tématu, editor témat, CSS úryvky pro náhled |
| Editor | písmo, velikost, šířka řádku, zalamování, párování znaků, pravopis |
| Vault | denní poznámky, šablony, přílohy (umístění, HEIC, EXIF), vyloučené složky |
| Zamčené poznámky | heslo, Face ID / Touch ID, automatické zamknutí, klíč pro obnovení |
| Hledání a AI | sémantické hledání, OCR, přepis hlasových poznámek, AI v zařízení |
| Úkoly | výchozí čas notifikací, notifikace bez času, Připomínky a Kalendář |
| Synchronizace | služba, účet, šifrování, vyloučené soubory, historie verzí |
| Agent | ACP agenti (cesty, vzdálené), API klíče, výchozí model, vyloučené složky |
| Diagnostika | logy, přestavění indexu, reset synchronizace |

## iPad

- `NavigationSplitView` se třemi sloupci (levý panel, seznam poznámek ve složce, editor), v landscape volitelně i panel agenta jako inspektor.
- Hardwarová klávesnice: stejné zkratky jako na Macu, nabídka ⌘ (podržení ⌘ ukáže zkratky).
- Stage Manager / více oken: každá scéna jedna poznámka.
- Vedle sebe editor a náhled jen v landscape nebo na velkém displeji.

## iPhone

- Zásobník: Vaulty → Složka → Poznámka. Dolní lišta (tab bar): **Poznámky**, **Úkoly**, **Hledat**, **Dnes** (denní poznámka).
- Poznámka se otevře v náhledu nebo v editoru podle nastavení (návrh: v náhledu, klepnutí do textu přepne do editoru na daný řádek).
- Lišta nad klávesnicí: `#`, `[[`, `@`, `- [ ]`, ` ``` `, tabulátor/odsazení, zpět, skrytí klávesnice. Přejetím se zobrazí další (tučně, kurzíva, odkaz, obrázek, fotoaparát).
- Agent jako sheet zespodu.
- Swipe akce v seznamech: připnout, přesunout, smazat. U úkolů: hotovo, zítra.
- Rychlé zachycení: tlačítko „+“ v Poznámkách nabídne Nová poznámka / Do Inboxu / Úkol / Foto / Sken.

## Prázdné stavy a onboarding

- První spuštění: „Otevřít existující složku“ / „Vytvořit nový vault“.
- Nový vault dostane ukázkovou poznámku „Vítej v Note62“ s ukázkou formátu (smazatelná).
- Prázdný pohled úkolů: „Dnes nic nehoří“ + nápověda k `- [ ] … @datum`.

## Střední část: editor a náhled (Mac)

- Otevřená poznámka je `OpenNote` v `SharedUI`: drží `EditorSession`, ukládá přes `Vault.writeNote` (atomicky, mimo hlavní vlákno; 1 s po poslední úpravě, nejdéle po 10 s psaní) a při přepnutí poznámky, zavření okna, ukončení aplikace a při přechodu aplikace do pozadí zapisuje neuložené změny hned. ⌘S uloží ihned. V liště se ukáže „Ukládání…“ nebo „Neuloženo“ (po chybě zápisu se zápis opakuje).
- Změna souboru na disku (watcher) se načte a sloučí do editoru, když nejsou neuložené změny; jinak se zobrazí dialog „Poznámka se změnila na disku“: *Ponechat moji verzi* (další uložení přepíše disk) nebo *Načíst z disku*. Ozvěna vlastního zápisu (soubor se při zápisu normalizuje) se za změnu nebere.
- Přepínač Editor / Náhled / Vedle sebe je v liště, ⌘E přepíná editor ↔ náhled, ⌘⇧E vedle sebe. Editor zůstává v okně i v režimu Náhled (jen skrytý), aby se nezahodila historie zpět a neuložený text. Režim se pamatuje pro okno, ne pro kartu.
- Náhled dostává text z editoru po každé úpravě (PreviewKit ho zpožďuje a posílá jen změny). Klik na kroužek úkolu přepne úkol v editoru jako uživatelskou úpravu (jde vrátit zpět), klik na odkaz otevře poznámku ve vaultu (cíl se hledá podle docs/02: přesná cesta, název souboru, nejbližší ve stromu; aliasy čekají na index), dvojklik přepne do editoru, externí odkazy jdou do prohlížeče.
- Barvy obou částí jsou z vestavěného tématu Note62 ve světlém a tmavém režimu (ThemeKit); výběr tématu přijde s nastavením.
- Zatím chybí synchronizace posunu v režimu Vedle sebe (EditorKit nevystavuje pozici posunu) a umístění kurzoru na řádek po dvojkliku v náhledu.

### Karty, historie a osnova (Mac)

- **Karty:** lišta karet nad editorem (vlastní, ne systémové karty oken), aktivní karta má modrý puntík. Klik na kartu ji aktivuje, × ji zavře, + (⌘T) otevře prázdnou kartu, kontextové menu má „Zavřít ostatní karty“. Klik v levém panelu, odkaz a rychlé otevření nahradí poznámku v aktivní kartě, ⌘-klik v levém panelu, „Otevřít v nové kartě“ v kontextovém menu a ⌘Enter v rychlém otevření otevřou novou kartu. ⌘W zavře kartu (bez karet okno), ⌃Tab a ⌃⇧Tab přepínají.
- **Jeden editor:** editor (`OpenNote`) má jen poznámka aktivní karty. Při přepnutí karty, zpět / vpřed a zavření karty se neuložené změny zapíšou hned, stejně jako při přepnutí poznámky; historie zpět editoru se tím pro opuštěnou poznámku zahodí. Připnuté karty zatím nejsou.
- **Historie:** každá karta má vlastní historii (`NavigationHistory`, nejvýš 100 položek). Položka drží cestu a řádek kurzoru v okamžiku odchodu; zpět (⌘[) a vpřed (⌘]) přeskočí poznámky, které už neexistují, a vrátí kurzor na uložený řádek. Nové otevření po kroku zpět zahodí položky „vpřed“.
- **Osnova:** pravý panel má záložky Agent a Osnova (⌥⌘O). Osnova jsou nadpisy z `MarkdownKit` (bez kódu, komentářů a frontmatteru, markup v textu nadpisu se zjednoduší), nejvyšší úroveň není odsazená. Klik odroluje editor (`EditorSession.reveal(line:)`) a podle režimu i náhled (`PreviewController.scroll(toLine:)`). Aktuální sekce (puntík a tučně) se řídí řádkem kurzoru, v režimu Náhled posunem náhledu. Kurzor se čte z editoru čtyřikrát za sekundu, dokud je osnova vidět (EditorKit zatím nehlásí změnu výběru).
- **Obnovení po spuštění:** pro každý vault se v `UserDefaults` pamatují karty (s historií a pozicemi), aktivní karta a rozbalené složky (`WorkspaceStore`). Po prvním skenu se obnoví a cesty, které už neexistují, se zahodí. Dokud se stav neobnoví, nic se neukládá.
- Zatím chybí: připnuté karty, přesouvání karet, poznámka v samostatném okně (dvojklik na kartu), ⌘-klik na odkaz v náhledu, Zpětné odkazy a Vlastnosti v pravém panelu.

![Karty a osnova](screenshots/f2-7-karty-osnova.jpg)

### Přílohy (Mac)

- **Vložení do editoru:** ⌘V s obrázkem (snímek obrazovky) nebo se soubory zkopírovanými ve Finderu a přetažení souborů z Finderu do editoru uloží přílohy do `attachments/` vedle poznámky (název `<základ>-YYYY-MM-DD-HHMM.<přípona>`, unikátní v celém vaultu, při kolizi `-2`, `-3`; pravidla v [05](05-prilohy.md)) a na místo kurzoru (nebo místo přetažení) vloží odkaz, u více souborů jeden na řádek. Schránka, která má i text (kopie z webu nebo z tabulky), se vkládá jako text. Zápis jde atomicky přes `Vault.createFile` (dočasný soubor, `fsync`, publikace jen když cíl neexistuje). Tvar odkazu určuje `VaultSession.attachmentLinkStyle`: `![[název]]` (výchozí) nebo Markdown s cestou relativní k poznámce (`![](attachments/…)`, pro jiné než obrázky `[název](…)`). Nastavení vaultu zatím chybí, hodnota se v okně nemění.
- **Strom:** ukazuje i přílohy (ikona podle druhu), skryté soubory (`.DS_Store`) ne. Složky `attachments/` jsou ve výchozím stavu skryté, menu vaultu je zobrazí („Zobrazit složky příloh“). Soubory přetažené z Finderu na složku (nebo na prázdné místo = kořen vaultu) se do ní zkopírují pod svým názvem, při kolizi se přidá `-2`, `-3`; originál zůstane.
- **Klik na přílohu:** obrázek a PDF se ukážou ve střední části v Quick Look (`QLPreviewView`) s tlačítky „Zpět k poznámce“, „Otevřít v systémové aplikaci“ a „Zobrazit ve Finderu“; ostatní soubory otevře systém. Totéž dělá klik na odkaz na přílohu v náhledu. V náhledu poznámky se `![[příloha]]` rozlišuje podle názvu stejně jako odkaz na poznámku (nejbližší složka vyhrává).
- Zatím chybí: přesun příloh s poznámkou (čeká na refaktor odkazů), převod HEIC a odstranění polohy z EXIF (čekají na nastavení vaultu), upozornění nad 50 MB, kopírování velkých souborů mimo hlavní vlákno, „Nepoužité přílohy“.

![Obrázek přílohy v náhledu poznámky](screenshots/f2-6-prilohy-nahled.jpg)

## Přístupnost

- VoiceOver popisky u chipů a kroužků úkolů („Úkol otevřený, termín zítra 9:30, priorita vysoká“).
- Dynamic Type na iOS, zvětšení písma editoru na Macu ⌘+ / ⌘−.
- Ovládání bez myši: všechny akce v menu a paletě příkazů.
- Kontrast barev chipů ověřit podle WCAG AA ve světlém i tmavém režimu.

## Lokalizace

- Čeština a angličtina od první verze (String Catalogs). Formát data v UI podle systému, v souboru vždy ISO `YYYY-MM-DD`.

## Ladicí argumenty (jen Debug build)

Pro automatizaci a snímky obrazovky: `-N62ViewMode editor|preview|split` nastaví režim střední části, `-N62DebugType <text>` po 2,5 s „napíše“ text na konec poznámky v editoru (přes textové zobrazení, jako by to byla klávesnice), `-N62DebugClick <CSS selektor>` po 3 s klikne na prvek náhledu (například `li.task button.task-circle` nebo `a.wikilink`), snímek okna pak ukazuje i obsah náhledu (web view se kreslí zvlášť). `-N62OpenVault <složka>` otevře vault bez bookmarku a bez zapamatování (karty a rozbalené složky se při tom neukládají ani neobnovují, kopie vaultu má totiž stejné ID jako originál), `-N62OpenNote <cesta ve vaultu>` rozbalí strom a otevře poznámku (u obrázku nebo PDF přílohu), `-N62Agent YES` zobrazí pravý panel, `-N62Panel agent|outline` zobrazí pravý panel na dané záložce, `-N62OpenTabs <cesta>,<cesta>` otevře poznámky každou do nové karty (poslední je aktivní), `-N62OpenLine <n>` k `-N62OpenNote` označí řádek `n` (od 0) jako výsledek hledání, `-N62Overlay quickOpen|search|commands` otevře panel (po dokončení indexu) a `-N62Query <text>` do něj napíše dotaz, `-N62OpenDaily YES` otevře (a případně vytvoří) dnešní denní poznámku, `-N62NewFromTemplate <cesta šablony>` vytvoří z šablony poznámku „Untitled“, `-N62Export <soubor.pdf|soubor.html>` po otevření poznámky ji exportuje do souboru (chyba jde do `<soubor>.error`) a aplikaci ukončí, `-N62LockNote <cesta>` s `-N62LockPassword <testovací heslo>` (jen Debug) po otevření vaultu nastaví klíče (když chybí) a poznámku zamkne a otevře, `-N62UnlockPassword <testovací heslo>` pak odemkne, `-N62NoKeychain YES` vypne Keychain (zbývá heslo; nikdy nepoužívej skutečné heslo, vidět je v seznamu procesů), `-N62Screenshot <prefix>` po 4 a 9 s uloží okno do `<prefix>-1.png` a `-2.png` a aplikaci ukončí (kreslí okno sám, takže funguje i při zamčené obrazovce). Aplikace je sandboxovaná, proto musí vault ležet v jejím kontejneru (`~/Library/Containers/com.note62.app/Data/Documents/`).
