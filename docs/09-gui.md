# 09 – GUI

Návrh hlavního okna pro Mac: [Note62 – macOS GUI (canvas)](https://claude.ai/artifact/EtFGLtXawbSy1k9J2iAybB). Zatím jen ve světlé verzi, tmavá je odvozená z tokenů (akcent `#3B82F6`).

**Reference v repu:** [`design/hlavni-okno.html`](design/hlavni-okno.html) je samostatná HTML maketa světlého okna 1440×900 s ukázkovými daty (otevři v prohlížeči). Hodnoty níže jsou z ní. Výsledek v aplikaci: ![Hlavní okno, světlé](screenshots/mac-hlavni-okno.png) ![Hlavní okno, tmavé](screenshots/mac-hlavni-okno-tmave.png)

### Logo a ikona

Oficiální vektorové logo a ikona jsou v [`Brand/`](../Brand/): `note62-logo.svg` (světlé), `note62-logo-dark.svg` (tmavé), `note62-logo-mono.svg` (jednobarevné) a `note62-icon.svg` (ikona aplikace: bílý zaoblený čtverec s modrým kruhem). Překrývání písmen a puntíku je záměr a přesná podoba je dána křivkami, takže se logo nikdy nesází písmem. V aplikaci pro Mac je logo vektorový asset `Logo` (Preserve Vector Data, varianta pro tmavý režim) v `Apps/Note62-macOS/Assets.xcassets`, ikony `AppIcon` jsou vyrenderované z `note62-icon.svg` (Mac v mřížce 824 pt, iOS plný opaque čtverec 1024) pomocí `rsvg-convert`.

### Přesné hodnoty návrhu (světlá verze)

| Část | Hodnoty |
| --- | --- |
| Akcent | `#1F6FEB` (tmavý `#3B82F6`) |
| Písma | UI 12–13 px, editor 13 pt / řádek 23 pt (velikost je nastavení, viz [03](03-editor.md); náhled 15 px) (maketa kreslí Inter a JetBrains Mono; aplikace žádné písmo nepřibaluje: UI je systémové, editor výchozí monospace, viz [14](14-temata.md)), logo je vektor z `Brand/` (písmena vysoká 24 px) |
| Lišta okna | výška 52, pozadí `#F6F7F9`, dole linka `#E4E7EC`; vlevo semafor, logo, přepínač panelu, zpět / vpřed (30×30, poloměr 7), drobečková navigace 13 px (`#5B6270`, poslední část `#111` tučně 600) |
| Hledání | 240×32, poloměr 9, ohraničení `#DDE1E7`, odznak `⌘K` 11,5 px |
| Přepínač režimu | pozadí `#E9ECF1`, vnitřní okraj 3, poloměr 9; vybraný segment bílý se stínem, výška 26, 12,5 px |
| Synchronizace | pilulka výška 30, zelená `#EAF7EE` / text `#1E6B3A` / puntík `#22A355` |
| Tlačítko Agent | výška 32, poloměr 9, pozadí akcent, bílý text 13 px / 600 |
| Levý panel | šířka 248 až 280 v maketě (v aplikaci výchozí 240 a tažením 200 až 420), pozadí `#F6F7F9`, vnitřní okraj 14/10, mezery mezi sekcemi 18, vpravo linka `#E4E7EC` |
| Přepínač vaultu | výška 38, poloměr 9, bílý, čtvereček 22 (`#111`, bílé písmeno 11 px) + název 13 px / 600 |
| Nadpis sekce | 11 px / 600, `letter-spacing: 0,06 em`, velká písmena, `#5B6270` |
| Řádek panelu | výška 28, poloměr 7, 13 px; aktivní `#E8F0FE`, text `#0F3F8C` tučně, modrý puntík 7 px; počty 12 px `#5B6270`, po termínu `#B2382A` 600 |
| Značky pohledů | Dnes modrý puntík `#1F6FEB`, Po termínu `#D94A38`, Rozpracované půl kroužku (akcent), Nadcházející kroužek `#9AA1AD` |
| Karty | pruh výška 38, pozadí `#FBFBFC`, dole linka; aktivní karta výška 31, bílá, okraj `#E4E7EC`, poloměr 8 8 0 0, 12,5 px / 600, puntík 6 px; ostatní `#5B6270` |
| Editor | okraje 28 (nahoře) a 48 (po stranách), text `#1F2329`, značky Markdownu `#9AA1AD`, frontmatter `#6B7280` s klíči `#7A4FC9`, nadpis 15 px tučně, hotový úkol `#8A919C` přeškrtnutě, datum `#1A5BC4` na `#E8F0FE` (poloměr 5), priorita `#C2410C`, tag `#7A4FC9`, wikilink `#1A5BC4` |
| Stavový pruh | výška 26 přes celou šířku okna, nahoře linka, 11,5 px `#5B6270`: vlevo vault, synchronizace, Uloženo, probíhající indexace; vpravo Markdown, zpětné odkazy, počet slov a znaků, řádek a sloupec, stav agenta, přepínač světlého a tmavého vzhledu |
| Panel agenta | šířka 320 až 380 v maketě (v aplikaci výchozí 340 a tažením 240 až 480), pozadí `#FBFBFC`, vlevo linka, hlavička výška 52 |

Tyto hodnoty jsou ve výchozím tématu Note62 ([14](14-temata.md)); okno kolem editoru (`ChromePalette` v aplikaci) je bere z jeho tokenů, takže ho mění i jiná témata a akcent.

## Vizuální styl

- Akcent `#1F6FEB` (tmavý režim `#3B82F6`). Modrý puntík se opakuje v logu, u výběru, aktivní karty, agenta a kontextu.
- Písma: aplikace nepřibaluje žádné. UI je systémové písmo (SF Pro), editor výchozí neproporcionální písmo (SF Mono na Macu, systémový monospace na iOS). Rodinu pro UI, editor a náhled nastavuje téma (`fonts.ui`, `fonts.editor`, `fonts.preview`; písmo, které v systému není, se nahradí výchozím), velikost a výška řádku jsou nastavení aplikace. Logo se nesází písmem, je to oficiální vektor (`Brand/`, viz níže).
- Světlý i tmavý režim podle systému, volitelně vynucený. Celý vzhled určuje téma, viz [14 – Témata](14-temata.md).
- Standardní systémové prvky (toolbar, sidebar, sheety), aby aplikace vypadala nativně v aktuálním systému. Vlastní vzhled jen pro editor, chipy a panel agenta.

## macOS

### Okno

- Čtyři části zleva: **ribbon** (úzký pruh ikon, 40 pt, na celou výšku okna), levý panel (výchozí 240 pt, skrývatelný ⌃⌘S), střed, panel agenta (výchozí 340 pt, skrývatelný ⌘⇧A). Implementace: `HStack` s ribbonem, levým panelem, středem a pravým panelem. Okno nemá systémový titulek ani toolbar (`WindowChrome`: průhledný titulek, obsah pod něj, semafor v první liště), protože návrh má vlastní lišty a panely, které systémový toolbar a sidebar nenabídnou. Šířku obou panelů mění tažení dělítka (`PanelDivider`: kurzor pro změnu šířky, levý panel 200 až 420 pt, pravý 240 až 480 pt); dvojklik na dělítko vrátí výchozí šířku, VoiceOver ji upravuje po 16 pt. Šířky se pamatují pro celou aplikaci (`UserDefaults`), skrytí panelu je nemění. iPad si vezme `NavigationSplitView`.
- Ribbon (`RibbonView`): ikony SF Symbols jedné tloušťky s tooltipy. Shora Soubory, Hledání (⌘K), Úkoly, Denní poznámka (⌘D, ikona knihy – slunce/měsíc má přepínač vzhledu), Tagy; dole zámek zamčených poznámek (jen ve vaultu, který má klíče nastavené; otevřený zámek = odemčeno, klik zamkne vše jako ⌘L; zavřený zámek = zamčeno, klik otevře dialog odemknutí s Touch ID / heslem, stejný jako na obrazovce zamčené poznámky) a Nastavení (⌘,). Soubory, Úkoly a Tagy přepínají obsah levého panelu (volba se pamatuje, `sidebarSection`), Hledání a Denní poznámka jen provedou akci. Sekce Úkoly má seznamy s ikonami (Dnes hvězda, Po termínu vykřičník, Rozpracované půlkruh, Nadcházející kalendář s hodinami, Bez data přihrádka, Hotové fajfka; stejné ikony mají karty) a pod oddělovačem Kanban a Kalendář úkolů (otevřou pohled v kartě, druhé kliknutí ukáže už otevřený: `VaultSession.openFixedView`). Nahoře je ribbon prázdný, v úrovni semaforu.
- **Žádná společná horní lišta.** Každý sloupec má vlastní horní lištu výšky 40 pt (`WindowChrome.barHeight`), oddělenou tenkou linkou; prázdné místo lišty táhne oknem a dvojklik okno zvětší (`WindowDragArea`). Ribbon nahoře zůstává prázdný (semafor).
  - **Levý panel:** semafor a ikonové akce (viz níže).
  - **Střed, záložky** (`TabBarView`, úplně nahoře): vlevo tlačítko skrytí levého panelu (⌃⌘S), pak záložky ve stylu Obsidianu: lišta je v barvě chrome, záložky mají pevnou šířku (148 pt) s ořezem názvu na konci, aktivní záložka je plocha poznámky (stejná barva, zaoblené horní rohy, překrývá linku pod lištou, takže splývá s lištou poznámky), neaktivní oddělují tenké svislé čáry (žádná se nedotýká aktivní), × je jen na aktivní záložce a při najetí. Vpravo „+“ (nová záložka, ⌘T), rozbalovací seznam všech záložek a tlačítko pravého panelu (⇧⌘A, skryté při otevřeném panelu). Když se záložky nevejdou, posouvají se a aktivní se přesune do výřezu. Zavřený levý panel nechá semafor nad touto lištou.
  - **Střed, lišta poznámky** (`NoteBarView`, 34 pt): vlevo drobečková navigace bez šipek (jen u poznámky; v pohledech úkolů se nezobrazuje název vaultu), vpravo ikona zámku s menu ochrany poznámky heslem (nechráněná: Chránit heslem…; chráněná: stav a Zrušit ochranu heslem…) a ikonový přepínač Editor / Vedle sebe / Náhled (jen u poznámky: v pohledech úkolů, u příloh a v prázdné záložce není) (zaoblený podklad, vybraný segment zvednutý, tooltip se zkratkou). Zpět / vpřed (⌘[ / ⌘]), Zpětné odkazy, Osnova, export a tisk jsou v menu aplikace.
  - **Pravý panel:** vlastní lišta se záložkami panelu (Agent, Zpětné odkazy, Osnova, Tagy, Vlastnosti, Informace).
- Hledání je v ribbonu nebo na ⌘K, Agent je záložka pravého panelu.
- **Stavový pruh** (`WindowStatusBar`, 26 pt) je přes celou šířku okna pod ribbonem, levým panelem, středem i pravým panelem. Vlevo přepínač vaultu (`VaultPicker`: menu s vaulty, „Otevřít vault…“, „Nový vault…“, příloh, „Zavřít vault“), stav synchronizace (`SyncPill`, ikona s popoverem), stav ukládání a, jen dokud probíhá, stav indexace („Indexuji…“, případně „Připravuji hledání…“, když se obohacuje index o přílohy a významové hledání; stejný zdroj jako v levém panelu, `VaultSession.indexState` a `isEnriching`); vpravo pro otevřenou poznámku Markdown, počet zpětných odkazů (`VaultSession.backlinkCount(for:)`, dva dotazy do indexu bez čtení poznámek; skrytý u zamčené poznámky a než je index hotový; klik zobrazí pravý panel na kartě Zpětné odkazy), počet slov a znaků, řádek a sloupec; dále stav agenta (jen ikona s tooltipem: nečinný, pracuje, čeká na schválení podle `AgentPanelModel.activity`; klik zobrazí kartu Agent) a přepínač světlého a tmavého vzhledu (mění režim vzhledu, viz Nastavení). Položky jsou jen tlumený text nebo ikona stylu pruhu, klikací mají podklad při najetí, žádné barevné štítky. Slova a znaky se počítají mimo hlavní vlákno po 150 ms od poslední úpravy, takže psaní ve velké poznámce nezdržují; při pohledu úkolů, příloze nebo pohledu poznámkové položky zmizí.
- Kontrola kliků v lištách: `scripts/check-window-bars.sh` posílá do spuštěné aplikace syntetické kliky do horní, střední a dolní části ovládacích prvků, tažení a dvojklik.
- Vlastní karty nad editorem (ne systémové karty oken). Klik v levém panelu nahradí aktuální kartu, pokud není připnutá, ⌘-klik otevře novou kartu.
- Více oken (⌘⇧N nové okno) a poznámka v samostatném okně (dvojklik na kartu).
- Režim soustředění (⌃⌘F): skryje panely, celá obrazovka, jen editor.

### Levý panel

Stav okna a stromu drží view modely v `SharedUI` (`AppModel`: vault a seznam vaultů, `VaultSession`: strom, rozbalení, výběr, otevřená poznámka, reakce na `VaultWatcher`). Sken a čtení souborů běží mimo hlavní vlákno, strom se zobrazuje jako plochý seznam viditelných řádků (rozbalují se jen otevřené složky), takže vault s 10 000 poznámkami nezasekne okno. Strom ukazuje složky a poznámky `.md`; ostatní soubory a ignorované položky (`.trash`, `.note62`, `ignore` v `settings.json`) ne. Řazení: složky první, potom názvy podle přirozeného pořadí (`2` před `10`).

Hlavička (40 pt, pod semaforem a s tažením okna): u Souborů vpravo malé ikony Nová poznámka (⌘N), Nová složka, Řazení (název A–Z / Z–A, složky vždy první; `VaultSession.sortOrder`) a Sbalit vše; u ostatních sekcí název sekce. Patička levého panelu není, přepínač vaultu je ve stavovém pruhu.

1. **Soubory:** kompaktní strom (řádek 24 pt, písmo 12,5) s ikonami podle druhu (složka, poznámka, zamčená poznámka, obrázek, PDF, ostatní; zamčená složka má za názvem malý zámek), šipkou rozbalení u složek a podbarvenou aktivní položkou. Přetažení = přesun s úpravou odkazů (soubory z Finderu se kopírují), kontextové menu (otevřít, nová karta, přejmenovat, přesunout, chránit heslem / zrušit ochranu heslem), šipky na klávesnici a ⌘Z zůstávají.
2. **Úkoly:** Dnes, Po termínu, Rozpracované, Nadcházející (s počty), Bez termínu a Hotové. Počty jsou z indexu úkolů (`VaultSession.taskCounts`, dotazy `today` / `overdue` / `in-progress` / `upcoming` z [07](07-ukoly.md); „Dnes“ počítá jen úkoly s dnešním termínem, pohled Dnes ale ukazuje i ty po termínu). Klik na řádek otevře pohled v kartě vlastní (`VaultSession.taskView`, `TaskViewModel`; karta má název pohledu a malou ikonu, prázdná aktivní karta se použije); pohled, který už je v některé kartě, se jen aktivuje. Číslo v hlavičce pohledu Dnes je stejné jako odznak (jen úkoly s dnešním termínem, úkoly po termínu mají vlastní sekci a odznak). Otevření poznámky v kartě pohledu pohled nahradí (⌘[ se k němu vrátí). Pohled drží filtry složka, tag a priorita (u pohledu Hotové i 7 / 30 dní), vyhodnocuje se znovu při změně indexu a dne. Úkol se upravuje přímo v řádku: kroužek přepíná stav (kontextové menu nabídne všechny), dvojklik na text ho upraví, chip termínu otevře popover (Dnes, Zítra, Příští týden, Bez času, kalendář a čas), priorita je menu, název poznámky otevře poznámku na řádku úkolu. Zamčené poznámky se v pohledech nezobrazují.
3. **Tagy:** tagy otevřených úkolů s počty (`VaultSession.taskTags`), klik ukáže úkoly s tagem. Tagy poznámek jsou dál ve vyhledávání (`tag:`).
4. **Denní poznámka:** akce v ribbonu otevře dnešní poznámku (kalendář denních poznámek zatím není).
5. Oblíbené (připnuté poznámky a složky) zatím nejsou.

### Editor a náhled vedle sebe

- **Nastavení:** ovládací prvky karet Obecné a Vzhled jsou v stylu aplikace, ne systémové: segmentový přepínač (`AppSegmentedControl`, jako přepínač režimu), nabídky jako tlačítko s menu (`AppPopup`, styl `AppButtonStyle`) a tlačítka `AppButtonStyle`. Volby motivu mají popisek pod ovládacím prvkem. Velikost textu je v kartě Editor (posuvník 11 až 20 pt, výchozí 13) a v menu Zobrazení (⌘+, ⌘−, ⌘0); platí pro editor i náhled. Zkratky fungují na každé klávesnici: menu ukazuje ⌘+ / ⌘− / ⌘0, ale stisk rozpozná lokální monitor událostí (`TextSizeShortcutMonitor`) podle toho, co klávesa píše bez modifikátorů v aktuálním rozložení („+“ nebo „=“ zvětší, „-“ zmenší, „0“ výchozí). Na české klávesnici tak ⌘+ je klávesa, která je na americké klávesnici „1“ (key code 18) a ⌘− klávesa „-“ (key code 44). Aplikace nemá zkratky ⌘1 až ⌘9, nic se nepřebíjí.
- **Horní odsazení:** všechen obsah středního sloupce (editor, náhled, pohledy úkolů, Kanban, Kalendář, tabulka) začíná 28 pt pod horním okrajem oblasti obsahu, jedna hodnota `ContentMetrics.topInset` (ThemeKit). Editor ji bere jako `verticalMargin`, stránka náhledu jako CSS proměnnou `--n62-content-top` (první blok nemá vlastní horní margin), záhlaví pohledů a úkolů jako horní odsazení. Pohledy úkolů a pohledy nemají lištu poznámky, takže nad nimi není prázdná lišta.
- **Vedle sebe bez poskočení:** náhled se nastaví na pozici editoru společně s prvním vykreslením (`PreviewController.scrollWithNextRender(toLine:)` posílá řádek s textem, stránka se posune před zobrazením a webview je do prvního vykreslení průhledné). Frontmatter se v náhledu nevykresluje: jeho řádky se mapují na začátek náhledu (scrollTop 0) a první řádek obsahu za ním na první blok; při scrollTop 0 náhled hlásí řádek 0, takže přechod přes frontmatter neskáče.
- **Synchronní posouvání:** ve Vedle sebe se editor a náhled posouvají společně, kterýkoli uživatel posune, podle zdrojových řádků (zlomkových: horní řádek editoru a horní zdrojový řádek náhledu). `EditorSession.onScroll` hlásí uživatelské posunutí editoru (`EditorController` sleduje `NSClipView`), `PreviewController.scroll(toLine:)` posune náhled; opačně `PreviewHost.onScrollLine` posune editor přes `EditorSession.scroll(toTopLine:)` (bez pohybu kurzoru). Posun vyvolaný druhou stranou se nehlásí zpět (krátké okno 0,4 s), takže se strany nehoní. Zapojuje to `NoteWorkspace`.
- **Náhled nezobrazuje vlastnosti** (frontmatter): jsou jen v kartě Vlastnosti pravého panelu. Řádky frontmatteru se z náhledu stále přeskakují, takže čísla zdrojových řádků zůstávají pravdivá.

### Pravý panel

Vlastní lišta (40 pt) s řadou ikon jako v Obsidianu: **Agent**, **Zpětné odkazy**, **Osnova**, **Tagy**, **Vlastnosti**, **Informace** (SF Symbols, tooltipy, vybraná ikona je podbarvená). Každá ikona přepíná jedním klikem (`InspectorTab`; dřívější segmentový přepínač `Picker` jde prokliknout až po přepnutí na Agenta, proto jsou ikony vlastní tlačítka). Vpravo je tlačítko skrytí panelu (⇧⌘A). Každá karta kromě Agenta má malou hlavičku s názvem a akcemi.

- **Zpětné odkazy:** kompaktní seznam názvů poznámek, které na aktuální odkazují (bez řádku s Markdownem odkazu); klik otevře poznámku na řádku prvního odkazu. Druhá skupina „Nepropojené zmínky“: názvy poznámek, které obsahují název poznámky jako text, s tlačítkem „Propojit“ (vytvoří `[[ ]]`).
- **Osnova:** kompaktní strom nadpisů odsazený podle úrovně, klik posune editor i náhled k nadpisu, aktuální sekce je zvýrazněná.
- **Karty poznámky bez poznámky:** Zpětné odkazy, Osnova, Vlastnosti a Informace na záložce, která není poznámka (pohled úkolů, Kanban, Kalendář, tabulka, příloha), píšou „Platí jen pro poznámky“ s krátkým vysvětlením (`PanelNoNote`); když není otevřeno nic, zůstává „Žádná vybraná poznámka“.
- **Tagy:** tagy aktuální poznámky (z frontmatteru i z textu) a tagy vaultu s počty poznámek (`VaultSession.vaultTags`). Klik na tag otevře hledání `tag:<název>`, kontextové menu ukáže i úkoly s tagem.
- **Vlastnosti:** frontmatter aktuální poznámky jako pole se zadanými typy (`FrontmatterEditing`, čte `MarkdownKit`): text, číslo, datum (výběr data), zaškrtávátko, seznam, tagy a odkaz (šipka otevře poznámku nebo adresu); vnořené hodnoty se jen zobrazí. Hodnotu lze upravit přímo v poli (Return nebo opuštění pole), „+“ v hlavičce přidá vlastnost zadaného typu, „−“ u řádku ji odebere (poslední odebraná vlastnost odstraní celý frontmatter). Změna je úprava textu otevřeného editoru (`OpenNote.editProperties`, `EditorSession.applyTextChange`), takže se ukládá jako psaní, jde vrátit ⌘Z a nikdy se nezapisuje na disk mimo editor. Přepisují se jen řádky měněné vlastnosti, ostatní řádky, pořadí a komentáře zůstanou; seznam se zapíše jako `[a, b]`. Neplatné YAML se neupravuje, panel ukáže chybu s řádkem.
- **Informace:** cesta, vytvořeno a změněno, velikost souboru, počet slov, znaků a řádků, stav šifrování (nešifrováno / zamčená poznámka).

### Rychlé otevření a hledání

- **⌘O Rychlé otevření:** fuzzy hledání názvů a aliasů, nedávné nahoře. Enter otevře v aktivní kartě, ⌘Enter otevře v nové kartě (poznámka, kterou už má otevřenou nějaká karta, se jen aktivuje), když nic neodpovídá, Enter vytvoří novou poznámku.
- **⌘K Hledání ve vaultu:** fulltext přes FTS5 s operátory `tag:`, `path:`, `task:`, uvozovky pro frázi. Výsledky s úryvky. Enter otevře poznámku na řádku prvního výskytu.
- **⌘⇧P Paleta příkazů:** všechny příkazy aplikace s jejich zkratkami.

Implementace (Mac): panely (`QuickOpenView`, `VaultSearchView`, `CommandPaletteView`) jsou plovoucí okna přes hlavní okno, logika je ve view modelech v `SharedUI` (`QuickOpenModel`, `VaultSearchModel`, `CommandPaletteModel`).

- **Index:** `VaultSession` otevře `IndexKit` pro vault na pozadí hned po prvním skenu stromu (databáze v `Application Support/Note62/<vaultID>/index/`, ne ve vaultu) a pak ho udržuje z událostí watcheru. Rychlé otevření funguje hned ze stromu, názvy a aliasy z indexu se doplní, jakmile je index hotový. Hledání ve vaultu čeká na index (v levém panelu a v panelu hledání se ukáže „Indexuji…“).
- **Rychlé otevření:** každé slovo dotazu se musí shodovat (podřetězec nebo písmena za sebou) s názvem, aliasem nebo cestou, bez ohledu na velikost písmen a diakritiku. Pořadí: přesný název, začátek názvu, začátek slova, ostatní; nedávno otevřené poznámky (pamatují se pro každý vault) mají malý náskok a při prázdném dotazu jsou nahoře. Když nic nevyhovuje, Enter vytvoří poznámku s názvem podle dotazu ve složce vybrané položky.
- **Hledání:** operátory `tag:` a `path:` zužují výsledky (samotné operátory vypíšou odpovídající poznámky), `task:` zatím chybí. Řádek výskytu se určuje při otevření z textu poznámky (první řádek s nejvíce slovy dotazu), editor ho označí a odroluje na něj.
- **Paleta příkazů:** příkazy, které jdou v daném okamžiku spustit, s jejich zkratkami; naposledy použité nahoře. ⌘N (nová poznámka) vytvoří „Bez názvu“ ve složce vybrané položky.
- Zatím chybí: ⌘Enter v hledání ve vaultu (v rychlém otevření funguje), živý náhled výsledku hledání.

![Hledání ve vaultu](screenshots/f2-4-hledani-ve-vaultu.jpg)
![Rychlé otevření podle aliasu](screenshots/f2-4-rychle-otevreni.jpg)
![Paleta příkazů](screenshots/f2-4-paleta-prikazu.jpg)

### Klávesové zkratky (výběr)

| Zkratka | Akce |
| --- | --- |
| ⌘N / ⌘⇧N | nová poznámka / nové okno |
| ⌘⇧O | otevřít složku s vaultem |
| ⌘O | rychlé otevření |
| ⌘K, ⌘⇧F | hledání ve vaultu |
| ⇧⌘K | v editoru vložení odkazu (viz [03](03-editor.md)) |
| ⌘⇧P | paleta příkazů |
| ⌘D | dnešní denní poznámka |
| ⌥⌘← / ⌥⌘→ | denní poznámka předchozího / dalšího dne |
| ⌘E / ⌘⇧E | editor ↔ náhled / vedle sebe |
| ⌘⇧A | panel agenta |
| ⌘T / ⌘W | nová karta / zavřít kartu |
| ⌃Tab | další karta |
| ⌘[ / ⌘] | zpět / vpřed |
| ⌥⌘O | osnova v pravém panelu |
| ⌥⌘B | zpětné odkazy v pravém panelu |
| ⌘-klik / ⌘⌥-klik na odkaz v editoru | otevře cíl / otevře cíl v nové kartě |
| ⌘Z v levém panelu | vrátí poslední přejmenování nebo přesun s úpravou odkazů |
| ⌘1–⌘6 | úroveň nadpisu (v editoru) |
| ⌘P | tisk (export do HTML a PDF je v menu Soubor) |
| ⌘L | Zamknout vše: klíč pryč z paměti, chráněné poznámky se skryjí ([16](16-zamcene-poznamky.md)); položka menu Soubor, vedle ní Chránit heslem… / Zrušit ochranu heslem… a Odemknout vše… |
| ⌘⇧R | nahrát hlasovou poznámku |

Zkratky půjdou přemapovat v nastavení (pozdější verze).

### Nastavení (okno Settings)

**Jazyk aplikace (Mac, Nastavení › Obecné):** výchozí je „Podle systému“: aplikace běží v jazyce systému, pokud ho má (čeština, angličtina), jinak anglicky (development region `en`, `CFBundleDevelopmentRegion`). Nabídka English / Čeština / Podle systému (`AppLanguage`, volba v `appLanguage`). English a Čeština nastaví `AppleLanguages` v doméně aplikace, „Podle systému“ ho smaže. macOS čte jazyky aplikace při jejím spuštění, proto se změna projeví po novém spuštění; Nastavení to řekne a nabídne „Restartovat“. Aplikace se sama nerestartuje a jazyk nevynucuje. Všechny řetězce jdou přes katalogy (`Localizable.xcstrings` aplikací, `Localizable.strings` balíčků), anglicky a česky; kontrola, že žádný řetězec nechybí v češtině, je součástí PR (chyběly jen „Personal“ a „No free name was found.“).

| Panel | Obsah |
| --- | --- |
| Obecné | jazyk aplikace (viz níže), výchozí režim zobrazení, spouštění |
| Vzhled | téma pro světlý a tmavý režim, akcent, volby tématu, editor témat, CSS úryvky pro náhled |
| Editor | písmo, velikost, šířka řádku, čísla řádků (Mac: přepínač v Nastavení › Editor, ve výchozím stavu zapnuto, uložené v `editorLineNumbers`), zalamování, párování znaků, pravopis |
| Vault | denní poznámky, šablony, přílohy (umístění, HEIC, EXIF), vyloučené složky |
| Vault (Mac) | role složek: výběr složky nejvyšší úrovně pro Inbox, Projekty, Oblasti, Zdroje, Archiv a Deník, ve stejném tlačítkovém stylu jako ostatní výběry (`AppButtonStyle`). Nahoře jsou kurzívou volby, které nejsou složky („Nepřiřazeno“, u Deníku i „Nepoužívat“), čarou oddělené od složek s ikonou složky; složka příloh (`attachments`), skryté, systémové a ignorované složky (pravidla `ignore` vaultu) se nenabízejí. „Nepoužívat“ u Deníku vypne denní poznámky (ikona v ribbonu, příkazy a zkratky) a tlačítko „Vytvořit strukturu PARA“ s názvy podle jazyka aplikace; role se týká vaultu otevřeného v okně, které bylo aktivní naposled. Dialog „New Vault…“ má zaškrtávátko „Vytvořit strukturu PARA“ (výchozí vypnuto) |
| Zabezpečení (Mac) | zamknutí po nečinnosti, klíč pro obnovení (vytvořit, obnovit heslo); u poznámek chráněných heslem také Face ID / Touch ID |
| Hledání a AI | sémantické hledání, OCR, přepis hlasových poznámek, AI v zařízení |
| Úkoly | přepínač notifikací, výchozí čas notifikací, notifikace bez času, délka odložení, Připomínky a Kalendář (Mac: pane Úkoly, zatím bez Připomínek a Kalendáře) |
| Synchronizace | služba, účet, šifrování, vyloučené soubory, historie verzí (hotová část: server, přihlášení, test, zapnutí, viz níže) |
| Agent | ACP agenti (cesty, vzdálené), API klíče, výchozí model, vyloučené složky |
| Diagnostika | logy, přestavění indexu, reset synchronizace |

### Synchronizace (Mac, F4-5)

Logika je ve `SharedUI` (`SyncService`, `SyncSettingsModel`, `SyncServices`), v aplikaci je jen UI (`SyncViews.swift`). Podrobnosti chování služby jsou v [06](06-sync.md#napojení-v-aplikaci).

- **Pilulka v liště** má pět stavů: vypnuto (šedá „Synchronizace vypnuta“), synchronizováno (zelená z návrhu), probíhá (akcentová, s indikátorem), chyba (červená) a konflikty (oranžová). Klik otevře popover: nadpis stavu, čas posledního běhu, co poslední běh změnil (nahráno, staženo, smazáno, sloučeno, přeskočeno, nepovedlo se), chyba slovy s technickým detailem, čas dalšího pokusu po chybě, počet konfliktů a server. Tlačítka: Nastavení… (otevře Nastavení na záložce Synchronizace), Synchronizovat teď a u podezřelého hromadného smazání Přesto synchronizovat. Vypnutá synchronizace nabídne jen Nastavení.
- **Nastavení › Synchronizace** (pro vault otevřený naposledy): typ serveru (WebDAV, S3), adresa nebo endpoint, region, bucket a složka v bucketu, adresování path-style, jméno a heslo (nebo access key a secret). Přihlašovací údaje jdou jen do Keychainu (heslo se po uložení z pole zmizí, pole ukáže „Uloženo v Klíčence“), účet bez tajemství leží v `Application Support/Note62/<vaultID>/sync/account.json`. „Otestovat spojení“ spustí capability probe a ukáže ochranu proti souběžným zápisům (ano / jen částečná / žádná). Přepínač „Synchronizovat tento vault“ nejdřív spojení otestuje; změna adresy ho vypne, dokud se spojení znovu neotestuje; „Použít změny“ uloží upravený formulář při zapnuté synchronizaci. „Odstranit přihlašovací údaje…“ vymaže Keychain a synchronizaci vypne.
- **Okno Konflikty synchronizace** (F4-6, `ConflictsWindow.swift`, scéna `Window`) otevře tlačítko Vyřešit konflikty… v popoveru stavu a položka Soubor › Konflikty synchronizace…. Vlevo kompaktní seznam otevřených konfliktů (název, složka, kdy byl nalezen) a pod ním nedávno vyřešené, vpravo vybraný konflikt: dva sloupce Moje verze a Vzdálená verze po řádcích (rozdílné řádky podbarvené, oranžově moje, akcentově vzdálená), pod nimi sbalená Naposledy synchronizovaná verze a dole tlačítka Ponechat obě, Ponechat vzdálené, Ponechat moje (`AppButtonStyle`, bez Liquid Glass). U vyřešeného konfliktu je tlačítko Vrátit vyřešení. U zamčené poznámky se bez odemčení obsah neukazuje, jen že je poznámka zamčená, a volba verze; u souboru, který není text (příloha, obrázek), se verze neporovnávají, okno ukáže velikost a čas každé a volbu. Okno drží vault, ze kterého bylo otevřeno (název je nad seznamem), a když se session toho vaultu zastaví (zavření okna nebo vaultu), okno se zavře a session pustí; nepřepíná se na naposledy otevřený. V prázdném stavu ukáže načítání, nebo důvod, proč se konflikty nepodařilo načíst, s tlačítkem Zkusit znovu; seznam se po skončení běhu synchronizace načte znovu. Barvy z motivu okna (`ChromePalette`). Logika je v `ConflictsModel` (`SharedUI`), chování viz [06](06-sync.md#napojení-v-aplikaci).
- Snímky: [nastavení](screenshots/f4-5-nastaveni-synchronizace.png), [popover](screenshots/f4-5-stav-synchronizace.png). Ladicí argument `-N62DebugSync settings|popover|conflicts` (jen Debug; `conflicts` navíc vytvoří dva konflikty a otevře okno konfliktů) spustí synchronizaci proti serveru v paměti s vymyšleným účtem (bez sítě a Keychainu), `-N62DebugSyncOff YES` ji nechá vypnutou.

**Karta Nastavení › Agent (#169):** sekce shora: (0) „Nastavení pro tento vault“ Výchozí / Vlastní (vault otevřený naposledy), (1) **Agent v panelu**: karty programů s ACP (Claude Code, Codex, Gemini CLI, Copilot CLI, vlastní příkaz „program a argumenty“ spouštěný bez shellu) se štítkem **Nalezeno** (s cestou) / **Nenalezeno** podle PATH z login shellu, u sandboxového buildu „V této verzi není k dispozici“; přepínač (radio) vybere agenta nové konverzace, přepínač zapne či vypne agenta v panelu, u Codexu je upozornění, že spouští příkazy bez ptaní; níže přímé API poskytovatelů (klíč jen v Klíčence, model) a model zařízení; (2) **Základní pokyny** (text, počet znaků a limit, Uložit, Obnovit výchozí znění); (3) **Úroveň oprávnění** Čtení / Koncepty / Zápis s popisem; (4) **MCP server** pro externí agenty (zapnutí, port, konfigurace klienta); (5) **Soukromí** (co agent vidí a kam data jdou, vyloučené složky). Ovládací prvky jsou ve stylu aplikace (`AppButtonStyle`, `AppSegmentedControl`) na plném pozadí. Při volbě „Vlastní“ se seznam ACP agentů, modely poskytovatelů, adresa Ollamy (jen loopback) i výchozí agent čtou a ukládají v nastavení vaultu; rozepsaný text pokynů se přepíše jen tehdy, když ho člověk ještě neměnil.

**Kde jsou nastavení agentů (#169, jádro):** lokálně na zařízení, ne ve vaultu, takže se nesynchronizují (na pracovním počítači může být jiný agent než doma). Jsou v `UserDefaults` jako JSON: **globální** nastavení (klíč `agentSettings`, stejný jako dřív, starší hodnoty se načtou a nová pole dostanou výchozí hodnoty) a volitelné **přepsání pro vault** (`agentSettings.vault.<vaultID>`, `AgentSettingsStore.loadOverride`). Vault bez přepsání dědí globální (`AgentSettingsModel.settings(for:)`), „Pro tento vault: Vlastní“ začne kopií globálních (`setUsesOwnSettings`) a „Výchozí“ přepsání zahodí. Nová pole: základní pokyny agenta (`instructions`, `AgentInstructions` s výchozím zněním a limitem 4 000 znaků), úroveň oprávnění (`AgentPermissionLevel`: čtení / koncepty / zápis) a vypnutí agenta v panelu (`disabledAgents`, klíče `AgentChoiceKey`). Klíče API a tajné proměnné zůstávají jen v Keychainu. UI karty a zapojení do panelu jsou další kroky téhož issue.

**Panel Agent a nastavení (#169, část 3):** panel čte nastavení vaultu (`AgentPanelModel.effective`: přepsání vaultu, jinak globální): vyloučené složky, výchozí agent a poskytovatel, vypnutí agenti, základní pokyny a oprávnění. Hlavička panelu nabízí jen agenty, které jsou v nastavení zapnuté; sandboxový build nenabízí žádné lokální agenty. Základní pokyny platí pro přímé API od nové konverzace (vlastní text + technická pravidla, `AgentSession.systemPrompt`). Úroveň **Čtení** nedá agentovi nástroje `propose_edit` a `create_note` a ACP klient odmítne `fs/write_text_file` (`ACPClientConfiguration.allowsWrites`); **Koncepty** a **Zápis** zatím dělají totéž (agent navrhuje, změnu potvrdí člověk). Agent spuštěný přes ACP může měnit soubory i vlastními nástroji (např. shellem); panel to ukáže jako „Changed without your approval“. Ladicí přepínače (Debug): `-N62AgentACP <id předvolby>` spustí panel se skutečným agentem (např. `claude-code`), `-N62AgentAsk <text>` pošle dotaz, `-N62ScreenshotDelay <s>` počká na odpověď.

Sekce Agent (hotová část, F7-3): klíč Anthropic API (jen v Keychainu, nikdy v souboru ani v logu; stav „uložen“, uložit, odebrat), model (výchozí nejnovější Sonnet, jde zadat i vlastní ID, platí od další zprávy) a vyloučené složky (cesty ve vaultu, platí pro všechny vaulty; změna seznamu začne novou konverzaci, aby v ní nezůstal text z nově vyloučených složek). ACP agenti (F7-6): výchozí agent, seznam agentů s názvem, příkazem nebo cestou, argumenty a proměnnými prostředí, předvolby Claude Code, Codex, Gemini CLI a Copilot CLI (příkaz se hledá v PATH z login shellu, žádné cesty natvrdo); hodnoty tajných proměnných jdou jen do Keychainu. V sandboxovaném sestavení Nastavení upozorní, že lokální agenti nepojedou. Vzdálení agenti zatím chybí. Aplikace potřebuje entitlement `com.apple.security.network.client`.

Panel agenta (záložka Agent): hlavička s výběrem agenta, tlačítkem modelu a úsilí (popover se seznamem modelů a posuvníkem úsilí s pevnými kroky, bez vyhledávání) a tlačítkem nové konverzace, konverzace se streamovanými odpověďmi, kroky agenta jako kompaktní řádky s lidským popisem a stavem (po sobě jdoucí kroky stejného druhu sloučené, příkaz a výstup až po rozkliknutí; viz [08](08-agent.md)), karta „Návrh úpravy“ s diffem (změněné řádky s kontextem, ostatní sbaleno) a tlačítky Zamítnout / Schválit zápis, stavy zapsáno, zamítnuto a konflikt (poznámka se od návrhu změnila, nic se nezapsalo), pole zprávy s chipy kontextu (aktuální poznámka a výběr v editoru, jdou odpojit; zamčená a vyloučená poznámka chip nemá) a tlačítkem Odeslat / Zastavit. Bez klíče panel nabídne otevření Nastavení. Logika je ve view modelu `AgentPanelModel` v `SharedUI` nad `AgentSession` a `ProposalStore` z `AgentKit`. Výběr agenta v hlavičce (API nebo ACP agent), u ACP agenta plán, karta s volbami pro žádost o povolení, návrh zápisu s diffem a seznam souborů změněných agentem mimo ACP; podrobnosti v [08](08-agent.md). Rozšířené příznaky pro snímky: `-N62AgentDemo YES` (skriptovaný poskytovatel místo API, klíč jen v paměti) a `-N62AgentAsk <text>`.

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

### Stav první verze (F5-1)

- Jeden `NavigationSplitView` se třemi sloupci (složky, poznámky složky, poznámka): na iPadu tři sloupce, na iPhonu se sám složí do zásobníku Složky → Poznámky → Poznámka.
- Vault se vybírá systémovým výběrem složky (security-scoped bookmark, `AppModel` ze `SharedUI`), menu vaultů je v nabídce u názvu v prvním sloupci.
- Poznámka: přepínač Editor / Náhled (na iPadu i Vedle sebe), ukládání přes `OpenNote`, hledání přes index v prvním sloupci.
- Zatím chybí tab bar, lišta nad klávesnicí, rychlé zachycení, swipe akce, přílohy, zamčené poznámky a motivy z vaultu (viz issue F5).

## Prázdné stavy a onboarding

- První spuštění: „Otevřít existující složku“ / „Vytvořit nový vault“.
- Nový vault dostane ukázkovou poznámku „Vítej v Note62“ s ukázkou formátu (smazatelná).
- Prázdný pohled úkolů: „Dnes nic nehoří“ + nápověda k `- [ ] … @datum`.

## Střední část: editor a náhled (Mac)

- Otevřená poznámka je `OpenNote` v `SharedUI`: drží `EditorSession`, ukládá přes `Vault.writeNote` (atomicky, mimo hlavní vlákno; 1 s po poslední úpravě, nejdéle po 10 s psaní) a při přepnutí poznámky, zavření okna, ukončení aplikace a při přechodu aplikace do pozadí zapisuje neuložené změny hned. ⌘S uloží ihned. V liště se ukáže „Ukládání…“ nebo „Neuloženo“ (po chybě zápisu se zápis opakuje).
- Změna souboru na disku (watcher) se načte a sloučí do editoru, když nejsou neuložené změny; jinak se zobrazí dialog „Poznámka se změnila na disku“: *Ponechat moji verzi* (další uložení přepíše disk) nebo *Načíst z disku*. Ozvěna vlastního zápisu (soubor se při zápisu normalizuje) se za změnu nebere.
- Přepínač Editor / Náhled / Vedle sebe je v liště, ⌘E přepíná editor ↔ náhled, ⌘⇧E vedle sebe. Editor zůstává v okně i v režimu Náhled (jen skrytý), aby se nezahodila historie zpět a neuložený text. Režim se pamatuje pro okno, ne pro kartu.
- Editor i náhled jsou zarovnané vlevo: text začíná u levého okraje sloupce s běžným vnitřním odsazením (editor 48 pt, náhled 22 px), náhled si ponechává nejvýš 52 em široký sloupec (`#content` v `preview.css`), ale nevystřeďuje ho. Ve Vedle sebe začíná každý sloupec u svého levého okraje. V editoru jsou čísla řádků ([03](03-editor.md)); příkaz „Zobrazit / Skrýt čísla řádků“ je v paletě.
- Náhled dostává text z editoru po každé úpravě (PreviewKit ho zpožďuje a posílá jen změny). Klik na kroužek úkolu v náhledu přepne úkol v editoru jako uživatelskou úpravu (jde vrátit zpět), klik na odkaz otevře poznámku ve vaultu (cíl se hledá podle docs/02: přesná cesta, název souboru, nejbližší ve stromu; aliasy čekají na index), dvojklik přepne do editoru, externí odkazy jdou do prohlížeče.
- Barvy obou částí, export a akcent aplikace určuje téma z ThemeKitu, viz „Témata (Mac)“ níže.
- Zatím chybí synchronizace posunu v režimu Vedle sebe (EditorKit nevystavuje pozici posunu) a umístění kurzoru na řádek po dvojkliku v náhledu.

### Témata (Mac)

- `AppearanceModel` (`SharedUI`) drží volbu uživatele a z ní vyrobí `ActiveTheme` (téma, vzhled, akcent, hodnoty voleb, CSS). Volba je **na zařízení** (`UserDefaults`, jeden JSON), zvlášť od témat, takže aktualizace tématu ji nepřepíše. Téma pro konkrétní vault zatím není.
- Okno Nastavení (⌘,, scéna `Settings`) má panel Vzhled: režim (podle systému / světlý / tmavý), téma pro světlý a pro tmavý režim (nabízí jen témata, která daný vzhled mají), akcent (výběr barvy, „Použít akcent tématu“), volby aktivního tématu (přepínač, posuvník, barva, výběr, složky jako seznam oddělený čárkami), seznam vlastních témat a u nenačtených témat srozumitelný výpis chyb validace (cesta a důvod). „Zobrazit složku s tématy“ otevře `Application Support/Note62/Themes`.
- Režim se uplatní přes `preferredColorScheme`, akcent přes `tint`. Téma se projeví okamžitě: editor dostane nový `EditorConfiguration` (téma a akcent), náhled nové CSS proměnné `--n62-*` (včetně `--n62-opt-*`), boční panel čte volby `boldFolders` a `dimFolders`. Při zapnutém „Zvýšit kontrast“ v systému se použije téma Vysoký kontrast (jde vypnout v Nastavení).
- Export do HTML a PDF používá téma okna. **Tisk je vždy světlý**: světlý vzhled vybraného světlého tématu, ať okno ukazuje cokoli.
- Uživatelská témata se berou z `Application Support/Note62/Themes/<id>/` a z `.note62/themes/<id>/` otevřeného vaultu (při více oknech vyhrává vault okna otevřeného naposled). Téma se stejným `id` jako vestavěné nebo dřívější se nenačte jako druhé. „Načíst témata znovu“ složky přečte znovu.
- Paleta příkazů: „Vzhled: podle systému / světlý / tmavý“ a „Téma: <název>“ pro každé téma aktuálního vzhledu; režim je i v nabídce Zobrazení.
- Zatím chybí: `preview.css` uživatelského tématu (PreviewKit zatím bere jen proměnné), editor témat a import `.note62theme`.

### Karty, historie a osnova (Mac)

- **Karty:** lišta karet nad editorem (vlastní, ne systémové karty oken), aktivní karta má modrý puntík. Klik na kartu ji aktivuje, × ji zavře, + (⌘T) otevře prázdnou kartu, kontextové menu má „Zavřít ostatní karty“. Poznámka je nejvýš v jedné kartě: otevření poznámky, kterou už některá karta ukazuje (klik v levém panelu, odkaz, hledání, denní poznámka, otevření z pohledu nebo úkolu, ⌘-klik), přepne na tu kartu a případně odroluje na cílový řádek; po obnově karet a po přejmenování nebo přesunu se duplicitní karty sloučí (zůstane aktivní, jinak první). Klik v levém panelu, odkaz a rychlé otevření nahradí poznámku v aktivní kartě, ⌘-klik v levém panelu, „Otevřít v nové kartě“ v kontextovém menu a ⌘Enter v rychlém otevření otevřou novou kartu. ⌘W zavře kartu (bez karet okno), ⌃Tab a ⌃⇧Tab přepínají.
- **Jeden editor:** editor (`OpenNote`) má jen poznámka aktivní karty. Při přepnutí karty, zpět / vpřed a zavření karty se neuložené změny zapíšou hned, stejně jako při přepnutí poznámky; historie zpět editoru se tím pro opuštěnou poznámku zahodí. Připnuté karty zatím nejsou.
- **Historie:** každá karta má vlastní historii (`NavigationHistory`, nejvýš 100 položek). Položka drží cestu a řádek kurzoru v okamžiku odchodu; zpět (⌘[) a vpřed (⌘]) přeskočí poznámky, které už neexistují, a vrátí kurzor na uložený řádek. Nové otevření po kroku zpět zahodí položky „vpřed“.
- **Osnova:** pravý panel má záložky Agent, Zpětné odkazy, Osnova (⌥⌘O), Tagy, Vlastnosti a Informace. Osnova jsou nadpisy z `MarkdownKit` (bez kódu, komentářů a frontmatteru, markup v textu nadpisu se zjednoduší), nejvyšší úroveň není odsazená. Klik odroluje editor (`EditorSession.reveal(line:)`) a podle režimu i náhled (`PreviewController.scroll(toLine:)`). Aktuální sekce (zvýrazněná a tučně) se řídí tím, co se pohnulo naposled: po pohybu kurzoru řádkem kurzoru, po posunu editoru kolečkem (v režimech Editor i Vedle sebe) prvním viditelným řádkem editoru, v režimu Náhled posunem náhledu (`OutlineModel.follow(caretLine:)`, `follow(topLine:)`, `follow(previewLine:)`). Posun editoru hlásí `EditorSession.onScroll`, který `NoteWorkspace` předává osnově přes `PreviewHost.onEditorScroll` a ve Vedle sebe i náhledu (synchronní posouvání zůstává). Kurzor se čte z editoru čtyřikrát za sekundu, dokud je osnova vidět (EditorKit zatím nehlásí změnu výběru), a sekce se změní jen když se kurzor pohnul, takže čtení nepřebije posun kolečkem. Klik na nadpis (`OutlineModel.jump(to:)`) na 0,4 s potlačí hlášení posunu, kterým editor nadpis ukáže, a posun, který přišel dřív, než se přečetl pohyb kurzoru (psaní u dolního okraje), se bere jako dílo kurzoru. Editor posun hlásí jen ve Vedle sebe nebo když osnova poslouchá (`PreviewHost.onEditorScroll`); ve Vedle sebe osnova sleduje i posun náhledu. Zvýrazněná sekce se zapisuje jen při změně sekce.
- **Obnovení po spuštění:** pro každý vault se v `UserDefaults` pamatují karty (s historií a pozicemi), aktivní karta a rozbalené složky (`WorkspaceStore`). Po prvním skenu se obnoví a cesty, které už neexistují, se zahodí. Dokud se stav neobnoví, nic se neukládá.
- Zatím chybí: připnuté karty, přesouvání karet, poznámka v samostatném okně (dvojklik na kartu) a ⌘-klik na odkaz v náhledu.

![Karty a osnova](screenshots/f2-7-karty-osnova.jpg)

### Přílohy (Mac)

- **Vložení do editoru:** ⌘V s obrázkem (snímek obrazovky) nebo se soubory zkopírovanými ve Finderu a přetažení souborů z Finderu do editoru uloží přílohy do `attachments/` vedle poznámky (název `<základ>-YYYY-MM-DD-HHMM.<přípona>`, unikátní v celém vaultu, při kolizi `-2`, `-3`; pravidla v [05](05-prilohy.md)) a na místo kurzoru (nebo místo přetažení) vloží odkaz, u více souborů jeden na řádek. Schránka, která má i text (kopie z webu nebo z tabulky), se vkládá jako text. Zápis jde atomicky přes `Vault.createFile` (dočasný soubor, `fsync`, publikace jen když cíl neexistuje). Tvar odkazu určuje `VaultSession.attachmentLinkStyle`: `![[název]]` (výchozí) nebo Markdown s cestou relativní k poznámce (`![](attachments/…)`, pro jiné než obrázky `[název](…)`). Nastavení vaultu zatím chybí, hodnota se v okně nemění.
- **Strom:** ukazuje i přílohy (ikona podle druhu), skryté soubory (`.DS_Store`) ne. Složky `attachments/` jsou ve výchozím stavu skryté, menu vaultu je zobrazí („Zobrazit složky příloh“). Soubory přetažené z Finderu na složku (nebo na prázdné místo = kořen vaultu) se do ní zkopírují pod svým názvem, při kolizi se přidá `-2`, `-3`; originál zůstane.
- **Klik na přílohu:** obrázek a PDF se ukážou ve střední části v Quick Look (`QLPreviewView`) s tlačítky „Zpět k poznámce“, „Otevřít v systémové aplikaci“ a „Zobrazit ve Finderu“; ostatní soubory otevře systém. Totéž dělá klik na odkaz na přílohu v náhledu. V náhledu poznámky se `![[příloha]]` rozlišuje podle názvu stejně jako odkaz na poznámku (nejbližší složka vyhrává).
- Zatím chybí: přesun příloh s poznámkou (čeká na refaktor odkazů), převod HEIC a odstranění polohy z EXIF (čekají na nastavení vaultu), upozornění nad 50 MB, kopírování velkých souborů mimo hlavní vlákno, „Nepoužité přílohy“.

![Obrázek přílohy v náhledu poznámky](screenshots/f2-6-prilohy-nahled.jpg)

### Odkazy, přejmenování a zpětné odkazy (Mac)

Logika je v `SharedUI` (`VaultSession+Links`, `VaultSession+Refactor`, `RefactorModel`, `VaultSession+Backlinks`), okna a panely v aplikaci (`RefactorViews`, `BacklinksPanel`). Editor dostává vše přes háky `EditorSession` (`suggestionProvider`, `linkOpener`, `linkStateProvider`), viz [03](03-editor.md).

- **Našeptávání:** po `[[` se pod kurzorem ukáže seznam poznámek podle fuzzy shody názvu a aliasů (stejné řazení jako rychlé otevření, jméno, které mají dvě poznámky, se vloží i se složkou), za `#` nadpisy cílové poznámky (i přes alias), za `#^` bloky s ID. `![[` přidá přílohy. Když poznámka s napsaným názvem neexistuje, poslední položka ji vytvoří (prázdnou, vedle aktuální poznámky). ↑ ↓ vybírají, Enter nebo Tab vloží i `]]`, Esc zavře seznam, klik myší vloží položku. Texty zamčených poznámek se nečtou: nabídne se jen jejich název (docs/16), nadpisy a bloky nikdy.
- **⌘-klik** na odkaz otevře cíl (u odkazu s `#Nadpis` nebo `#^id` na jeho řádku), **⌘⌥-klik** v nové kartě (poznámka, kterou už má karta, se jen aktivuje), příloha se otevře jako z levého panelu. Odkaz, který nikam nemíří, se neotevře.
- **Podtržení:** nevyřešený `[[odkaz]]` je v editoru červeně čárkovaně podtržený, nejednoznačný oranžový. Stav se bere ze stromu a aliasů z indexu, přepočítá se 0,2 s po úpravě a po každé změně stromu nebo indexu (přejmenování, nová poznámka).
- **Přejmenování a přesun:** „Přejmenovat…“ a „Přesunout…“ v kontextovém menu levého panelu (poznámka, příloha, složka) a přetažení položky na složku (nebo na prázdné místo = kořen vaultu). Okno přes `LinkRefactor` (`planRename` / `planMove`) ukáže, kolik odkazů v kolika poznámkách se přepíše (se seznamem poznámek, příkladem změny a varováními z plánu) a po potvrzení udělá `apply`. Změna, která nesahá do žádné jiné poznámky, se provede hned bez potvrzení. Před plánem se uloží neuložený text otevřené poznámky (a index se dosynchronizuje), po `apply` aplikace zavolá `recordRewrites(receipt)`, `recordMove` pro každý přesun a indexaci přepsaných poznámek, přeskenuje strom a přesune cesty karet, historií, výběru, rozbalených složek a nedávných poznámek; otevřená poznámka se načte z nového místa.
- **Vrácení:** po změně se dole ukáže lišta „Přejmenováno… Opraveno odkazů: N, v poznámkách: M“ s tlačítkem Zpět; ⌘Z v levém panelu a příkaz „Vrátit přejmenování nebo přesun“ v paletě dělají totéž (`LinkRefactor.undo`). Odmítne se, když se od změny upravila některá z dotčených poznámek (neuložený text otevřené poznámky vrácení zakáže). Id úkolů v přepsaných poznámkách se po vrácení nepřenášejí, jen po samotné změně.
- **Zamčené poznámky:** index jejich text nezná a refaktor ho nikdy nedešifruje, odkazy uvnitř zamčených poznámek se proto **nepřepíšou**. Když vault zamčené poznámky má, náhled na to upozorní. Odložený přepis do žurnálu `.note62/lock-journal/` (docs/16) zatím není, takže odkaz v zamčené poznámce na přejmenovanou poznámku po odemknutí přestane fungovat a opraví se ručně. Zamčenou poznámku samu přejmenovat ani přesunout nejde (v menu chybí), její složku ano.
- **Zpětné odkazy** (⌥⌘B): pravý panel ukáže poznámky, které odkazují na otevřenou poznámku (také embedem), jen názvy poznámek (klik otevře poznámku na řádku prvního odkazu), a „Nepropojené zmínky“: poznámky, které mají název nebo alias jako samostatné slovo mimo odkazy, kód, komentáře a frontmatter (hledá se fulltextem v indexu, takže zamčené poznámky v nich nejsou). „Propojit“ přepíše první zmínku v té poznámce na `[[Název]]` (nebo `[[Název|text]]`, když se text liší) a zapíše soubor jen s touto změnou.
- Zatím chybí: seznam návrhů na iOS (EditorKit nabízí jen hák, seznam kreslí jen Mac), „Propojit vše“, podtržení odkazů v náhledu, kontrola nadpisu a bloku za `#` při podtržení.

![Našeptávání odkazů a podtržení nevyřešeného odkazu](screenshots/f2-5-nasepavani-odkazu.jpg)
![Náhled přejmenování s úpravou odkazů](screenshots/f2-5-prejmenovani-nahled.jpg)

## Přístupnost

- VoiceOver popisky u chipů a čtverečků úkolů (v náhledu) („Úkol otevřený, termín zítra 9:30, priorita vysoká“).
- Dynamic Type na iOS, zvětšení písma editoru na Macu ⌘+ / ⌘−.
- Ovládání bez myši: všechny akce v menu a paletě příkazů.
- Kontrast barev chipů ověřit podle WCAG AA ve světlém i tmavém režimu.

## Pohledy v okně (Mac)

**Tlačítka a pozadí:** všechna tlačítka aplikace mají jeden styl, `AppButtonStyle` (`ThemeKit`): zaoblený obdélník s malým poloměrem (6 pt), výška 24 pt; filtry pohledů úkolů (Složka, Tag, Priorita) a tlačítka výběru data ho používají (zapnutý filtr je podbarvený akcentem). Okno Nastavení má vlastní lištu karet (ikona nad názvem, vybraná karta podbarvená jako vybrané tlačítko) na plném pozadí místo systémového toolbaru `TabView`, který je průsvitný. Plochy aplikace (popovery, paleta příkazů, lišta vrácení přejmenování) mají plné pozadí v barvě chrome (`solidPopover()`), bez `.glassEffect` a průsvitných materiálů.

Pohled ([18](18-pohledy.md)) se otevře ve vlastní kartě (název, ikona; stejný pohled se neotevře dvakrát, zavření karty ho zavře, ⌘[ ⌘] a obnova karet po spuštění fungují i pro pohledy) ze sekce Úkoly levého panelu (Kanban, Kalendář) nebo z palety příkazů („Kanban úkolů“, „Kalendář úkolů“). **Uložené pohledy v okně nejsou**: pohledy se neukládají (blok ` ```view ` v poznámce a jeho pojmenované pohledy z `.note62/views` se dál vykreslují v náhledu). Definici otevřeného pohledu jde upravit v editoru (níže). Logika je ve `SharedUI` (`ViewPanelModel`, `ViewQueryEditorModel`).

- **Záhlaví:** typ a název, tlačítko „Upravit pohled“ a zavření. Pohled se po změně indexu vyhodnotí znovu.
- **Editor pohledu (Mac, #249):** tlačítko „Upravit pohled“ v záhlaví otevře nad pohledem panel se dvěma částmi, které upravují tentýž text definice (blok ` ```view `, [18](18-pohledy.md)): nahoře ovládací prvky, dole textové pole (`NSTextView` bez chytrých uvozovek, pomlček a oprav, které by text poškodily). Zdrojem pravdy je text, drží ho `ViewPanelModel.sourceText`, takže přežije zavření panelu (i s komentáři a rozepsaným neplatným textem). Změna ovládacího prvku se hned zapíše do pole a pohled se vyhodnotí znovu; text psaný do pole se hned projeví v ovládacích prvcích a pohled se podle něj vyhodnotí po 300 ms bez psaní (platný text, neplatný ukáže chybu s řádkem a sloupcem a pohled si ponechá poslední platnou definici). Malá pole ovládacích prvků se použijí po Return nebo odchodu z pole; odmítnutá změna vrátí pole na hodnotu pohledu. Ovládací prvky umí zdroj (složka, podsložky, tagy), filtry (vlastnost, operátor, hodnota), řazení a limit (tabulka, Kanban), u tabulky sloupce a seskupení, u Kanbanu druh karet, podle čeho se dělí sloupce, jejich pořadí a limit karet (`wip`), u kalendáře složku denních poznámek. Změna, ze které by vznikla neplatná definice (Kanban úkolů podle tagu bez sloupců), se odmítne a editor řekne proč; název sloupce s dvojtečkou se odmítne, četl by se jako typ. Ovládací prvky jsou vždy vidět (panel při psaní neskáče), ale **zapnuté jen tehdy, když je text zapsaný přesně tak, jak ho zapisuje editor** (`ViewDefinition.blockText`, konec souboru se nepočítá): jakýkoli jiný zápis (pořadí klíčů, prázdné řádky, `Table`, `[folder:P]`, `asc`, dva řádky `filter:`, CRLF, jiná normalizace Unicode, `limit: 007`) editor nepřepíše sám, řádek pod ovládacími prvky to řekne a nabídne tlačítko „Převést na tvar editoru“ (význam zůstane, ovládací prvky se pak zapnou). **Co editor neumí vyjádřit**, zůstane jen text a řádek pod ovládacími prvky napíše proč: řádky s komentářem `#` (editor by je smazal), sloupce s typem (`price:number`), `totals`, název sloupce Kanbanu prázdný, s čárkou nebo mezerou na kraji, a definice, která by se po zápisu četla jinak (`ViewQueryForm`). Takový text se editorem nikdy nepřepíše. Textové pole je nad ovládacími prvky (řádky filtrů a řazení panel nepřesouvají), pod ním řádek s důvodem, chybou nebo oznámením. Přepnutí Kanbanu úkolů na dělení podle tagu vytvoří sloupce z nejčastějších tagů karet (nejvýš šest) v téže změně, protože Kanban podle tagu bez sloupců není platný; bez tagů se změna odmítne a editor to řekne. Texty se porovnávají po bajtech, takže změna normalizace Unicode se neztratí. Pole „Přidat sloupec/tag“ si při odmítnutí nechá rozepsaný text. Karta uloženého pohledu drží svůj model (`VaultSession.savedViewsWatch.models`), takže úpravy (definice i text) přežijí přepnutí karty; pohled bez úprav se při změně souboru načte znovu, zavřením karty se model zahodí. Blok `view` otevřený z poznámky si ponechá text včetně komentářů. Pod polem je řádek „Změny platí jen pro tuto kartu a neukládají se“: ukládání pohledů v okně zatím chybí. Logika převodu je v `ViewQueryForm` (`ViewsKit`), stav v `ViewQueryEditorModel` a `CommittedFieldModel` (`SharedUI`), vzhled v `ViewQueryEditor` (tlačítka v `AppButtonStyle`, plné pozadí bez Liquid Glass).
- **Tabulka:** buňka vlastnosti se upravuje na místě (Return nebo ztráta fokusu zapíše hodnotu do frontmatteru, hodnota jiného typu než sloupec se nepřijme); vestavěné sloupce kromě `created` jsou jen ke čtení, název otevře poznámku.
- **Kanban:** karty se přetahují mezi sloupci, přetažení změní stav, tag nebo hodnotu vlastnosti v souboru. Sloupec nad limitem (`wip`) je červený.
- **Kalendář:** měsíc v celých týdnech (pondělí první), úkoly „Bez termínu“ vpravo. Přetažení úkolu na den přepíše `@datum`, tečka u dne otevře denní poznámku. Budoucí výskyty opakovaného úkolu se přesunout nedají.
- **Úkoly podle oblastí (Mac, #148):** záhlaví pohledu úkolů má volbu „Seskupit podle“ (Nic / Složka / Oblast / Projekt), pamatuje se pro každý druh pohledu (`taskGrouping.<pohled>` v `UserDefaults`); skupiny jsou sekce jako „Po termínu“, skupina „Bez oblasti“ (u složky „Mimo složky“) je poslední. Levý panel Úkoly má řádek „Podle oblastí“ (všechny otevřené a rozpracované úkoly, výchozí seskupení podle oblastí, projekty jako odsazené podsekce). `task_area` se čte z frontmatteru v indexu (`VaultSession.taskAreaProperties`). Oblast z `task_area`, které neodpovídá žádná složka, má v nadpisu „(bez složky)". Při seskupení se pohled Dnes nedělí na Po termínu a Dnes, počty v záhlaví zůstávají.
- Chyba zápisu (změněná poznámka, neplatný YAML) se ukáže v pruhu pod záhlavím a nic se nezapíše.
- Zatím chybí: blok ` ```view ` v náhledu (issue #64), pohled jako karta (přepínání karet je zatím jen poznámek), hromadná úprava výběru řádků, nová poznámka z tabulky, EventKit.

## Lokalizace

- Čeština a angličtina od první verze (String Catalogs). Formát data v UI podle systému, v souboru vždy ISO `YYYY-MM-DD`.

## Ladicí argumenty (jen Debug build)

Pro automatizaci a snímky obrazovky: `-N62ViewMode editor|preview|split` nastaví režim střední části, `-N62DebugType <text>` po 2,5 s „napíše“ text na konec poznámky v editoru (přes textové zobrazení, jako by to byla klávesnice), `-N62DebugClick <CSS selektor>` po 3 s klikne na prvek náhledu (například `li.task button.task-circle` nebo `a.wikilink`), snímek okna pak ukazuje i obsah náhledu (web view se kreslí zvlášť). `-N62OpenVault <složka>` otevře vault bez bookmarku a bez zapamatování (karty a rozbalené složky se při tom neukládají ani neobnovují, kopie vaultu má totiž stejné ID jako originál), `-N62OpenNote <cesta ve vaultu>` rozbalí strom a otevře poznámku (u obrázku nebo PDF přílohu), `-N62Agent YES` zobrazí pravý panel, `-N62Panel agent|backlinks|outline|tags|properties|info` zobrazí pravý panel na dané záložce, `-N62OpenTabs <cesta>,<cesta>` otevře poznámky každou do nové karty (poslední je aktivní), `-N62OpenLine <n>` k `-N62OpenNote` označí řádek `n` (od 0) jako výsledek hledání, `-N62Overlay quickOpen|search|commands` otevře panel (po dokončení indexu) a `-N62Query <text>` do něj napíše dotaz, `-N62OpenDaily YES` otevře (a případně vytvoří) dnešní denní poznámku, `-N62NewFromTemplate <cesta šablony>` vytvoří z šablony poznámku „Untitled“, `-N62OpenView table|noteBoard|taskBoard|calendar` otevře nový pohled a `-N62ViewDefinition "<definice>"` (řádky oddělené `\n`) pohled z definice, `-N62Mode system|light|dark`, `-N62Theme <id>` (pro oba vzhledy) a `-N62Accent <#RRGGBB>` nastaví vzhled (při `-N62OpenVault` jen v paměti, nastavení uživatele se nemění), `-N62Export <soubor.pdf|soubor.html>` po otevření poznámky ji exportuje do souboru (chyba jde do `<soubor>.error`) a aplikaci ukončí, `-N62LockNote <cesta>` s `-N62LockPassword <testovací heslo>` (jen Debug) po otevření vaultu nastaví klíče (když chybí) a poznámku zamkne a otevře, `-N62UnlockPassword <testovací heslo>` pak odemkne, `-N62NoKeychain YES` vypne Keychain (zbývá heslo; nikdy nepoužívej skutečné heslo, vidět je v seznamu procesů), `-N62Rename "<cesta>|<nový název>"` a `-N62MoveTo "<cesta>|<složka>"` otevřou okno přejmenování (přesunu) a ukážou náhled, s `-N62RenameApply YES` se po 3 s potvrdí, `-N62TaskView today|overdue|upcoming|in-progress|no-date|done|tag:<název>` otevře pohled úkolů, `-N62DebugScrollEditor <body>` a `-N62DebugScrollPreview <body>` posunou editor nebo náhled, `-N62OpenSettings YES` s `-N62SettingsTab <karta>` otevře Nastavení, `-N62Option klíč=hodnota,…` nastaví volby motivu, `-N62Screenshot <prefix>` po 4 a 9 s uloží okno do `<prefix>-1.png` a `-2.png` a aplikaci ukončí (kreslí okno sám, takže funguje i při zamčené obrazovce). Aplikace je sandboxovaná, proto musí vault ležet v jejím kontejneru (`~/Library/Containers/com.note62.app/Data/Documents/`).
