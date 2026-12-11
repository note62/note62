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
- Horní lišta sjednocená s titulkem okna: skrytí levého panelu, zpět / vpřed (⌘[ / ⌘]), cesta k poznámce (klik na část cesty otevře složku), hledání (⌘K), přepínač Editor / Náhled / Vedle sebe, stav synchronizace, tlačítko Agent.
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

- **⌘O Rychlé otevření:** fuzzy hledání názvů a aliasů, nedávné nahoře. Enter otevře, ⌘Enter otevře v nové kartě, když nic neodpovídá, Enter vytvoří novou poznámku.
- **⌘K / ⌘⇧F Hledání ve vaultu:** fulltext přes FTS5 s operátory `tag:`, `path:`, `task:`, uvozovky pro frázi. Výsledky s úryvky, živý náhled.
- **⌘⇧P Paleta příkazů:** všechny příkazy aplikace s jejich zkratkami.

### Klávesové zkratky (výběr)

| Zkratka | Akce |
| --- | --- |
| ⌘N / ⌘⇧N | nová poznámka / nové okno |
| ⌘O | rychlé otevření |
| ⌘K, ⌘⇧F | hledání ve vaultu |
| ⇧⌘K | v editoru vložení odkazu (viz [03](03-editor.md)) |
| ⌘⇧P | paleta příkazů |
| ⌘D | dnešní denní poznámka |
| ⌘E / ⌘⇧E | editor ↔ náhled / vedle sebe |
| ⌘⇧A | panel agenta |
| ⌘T / ⌘W | nová karta / zavřít kartu |
| ⌃Tab | další karta |
| ⌘[ / ⌘] | zpět / vpřed |
| ⌘1–⌘6 | úroveň nadpisu (v editoru) |
| ⌘P | tisk |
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

## Přístupnost

- VoiceOver popisky u chipů a kroužků úkolů („Úkol otevřený, termín zítra 9:30, priorita vysoká“).
- Dynamic Type na iOS, zvětšení písma editoru na Macu ⌘+ / ⌘−.
- Ovládání bez myši: všechny akce v menu a paletě příkazů.
- Kontrast barev chipů ověřit podle WCAG AA ve světlém i tmavém režimu.

## Lokalizace

- Čeština a angličtina od první verze (String Catalogs). Formát data v UI podle systému, v souboru vždy ISO `YYYY-MM-DD`.

## Ladicí argumenty (jen Debug build)

Pro automatizaci a snímky obrazovky: `-N62OpenVault <složka>` otevře vault bez bookmarku a bez zapamatování, `-N62OpenNote <cesta ve vaultu>` rozbalí strom a otevře poznámku, `-N62Agent YES` zobrazí pravý panel, `-N62Screenshot <prefix>` po 4 a 9 s uloží okno do `<prefix>-1.png` a `-2.png` a aplikaci ukončí (kreslí okno sám, takže funguje i při zamčené obrazovce). Aplikace je sandboxovaná, proto musí vault ležet v jejím kontejneru (`~/Library/Containers/com.note62.app/Data/Documents/`).
