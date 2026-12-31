# 14 – Témata vzhledu

Téma neurčuje jen světlý nebo tmavý režim, ale celý vzhled aplikace: barvy rozhraní, editoru a náhledu, rodiny písem a drobné úpravy, které jdou jednotlivě zapnout nebo vypnout.

## Co téma ovlivňuje

| Vrstva | Jak se aplikuje |
| --- | --- |
| **Rozhraní** (levý panel, lišta, karty, pravý panel) | nativní prvky: `tint` / `accentColor`, barva pozadí panelů (místo systémové průhlednosti volitelně plná tónovaná barva), styl výběru, tučné složky |
| **Editor** | barvy tokenů syntaxe, pozadí, kurzor, výběr, chipy (datum, tag, badge), rodina písma (velikost písma a výška řádku jsou nastavení aplikace, ne tématu) |
| **Náhled a export** | CSS proměnné vygenerované z tématu + volitelné vlastní CSS (jen pro náhled a export) |
| **Ikona aplikace** | volitelně alternativní ikona, vybírá se v nastavení nezávisle na tématu: iOS `setAlternateIconName` (`SharedUI/AppIconChoice.swift`), macOS ikona v Docku (`DockIconController`, po ukončení aplikace rozšíření `Note62-DockTile`), viz [09](09-gui.md) |

Nativní rozhraní nejde stylovat CSS, proto téma není CSS soubor, ale **sada tokenů** (barvy, písma, přepínače), ze které aplikace nastaví nativní prvky a zároveň vygeneruje CSS pro náhled.

## Formát tématu

Téma je složka se souborem `theme.json` (a volitelně `preview.css` a náhledovým obrázkem):

```json
{
  "id": "nordic-blue",
  "name": "Nordic Blue",
  "version": "1.0.0",
  "author": "…",
  "appearances": ["light", "dark"],
  "tokens": {
    "light": {
      "accent": "#1F6FEB",
      "background": "#FFFFFF",
      "chrome": { "mix": ["background", "#000000", 0.10] },
      "text": "#1F2328",
      "textMuted": "#656D76",
      "heading": "accent",
      "tag": { "fg": "accent", "bg": { "alpha": ["accent", 0.15] } },
      "highlight": { "bg": "#FFF3B0", "fg": "#5C4400", "bold": true },
      "syntax": { "marker": "textMuted", "link": "accent", "code": "#CF222E" }
    },
    "dark": { "…": "…" }
  },
  "fonts": { "ui": "system", "editor": "system-mono", "preview": "system" },
  "options": [
    { "id": "tintedChrome", "label": "Tónovaný rámec", "description": "Obarví postranní panel a lišty akcentovou barvou.", "type": "toggle", "default": false },
    { "id": "chromeAmount", "label": "Síla tónování", "type": "slider", "min": 0, "max": 0.3, "default": 0.1 }
  ]
}
```

- Tokeny mohou odkazovat na jiné tokeny (`"heading": "accent"`) a míchat barvy (`mix` v prostoru OKLCH, `alpha`). Odvozené barvy se tak samy přizpůsobí změně akcentu.
- Chybějící tokeny se doplní z výchozího tématu Note62, takže téma může měnit jen pár věcí. Výjimkou jsou tokeny částí okna (viz Upřesnění formátu), které se doplňují z obecných tokenů téhož tématu.
- `options` vytvoří v Nastavení → Vzhled ovládací prvky (přepínač, posuvník, výběr barvy, výběr ze seznamu, výběr složek). Hodnoty se ukládají zvlášť od tématu, takže aktualizace tématu je nepřepíše. Volby `boldFolders` a `dimFolders` jsou vyhrazené pro nastavení aplikace (viz níže).
- Volba má volitelný `description` (krátký popisek pod ovládacím prvkem, nejvýše 300 znaků). Sekce voleb se v Nastavení nezobrazí, když téma žádné nemá.
- **Vzhled calloutů** určuje téma volbou `--n62-opt-callout-stripe`: `0` je **rámeček** (tenký rámeček v barvě calloutu, lehké tónování), `1` **pruh** (tónované pozadí v barvě calloutu, vlevo silnější pruh stejné barvy, zaoblené rohy, nadpis tučně, ikona v barvě calloutu; v tmavém režimu tmavá varianta barvy). Barvu calloutu určuje zápis v poznámce (paleta štítků, [02](02-format.md)), téma jen styl. Uživatelské téma ho nastaví volbou `{"id": "calloutStripe", "type": "toggle", "default": true}`. Vestavěné téma **Studio** kreslí pruh, ostatní vestavěná témata rámeček.
- **Vestavěná témata nemají žádné volby.** Nastavení → Vzhled u nich ukazuje jen společná nastavení (níže), žádnou sekci voleb ani „Obnovit volby“. Tónování rámce určuje téma samo, pevně: rámec není tónovaný. Linku pod H1 a H2 nekreslí žádné téma a náhled ji nemá (ani pro uživatelská témata). Pevné hodnoty jsou v CSS proměnných `--n62-opt-*` vestavěného tématu (`Theme.fixedVariables`), v UI se nenabízejí. Mechanismus `options` zůstává pro uživatelská témata. Význam voleb pro uživatelská témata: `tintedChrome` a `chromeAmount` smíchají akcent do pozadí postranního panelu a lišt (síla 0 až 0,3).
- **Tučné a ztlumené složky nejsou volby tématu.** Jsou to nastavení aplikace v Nastavení → Vzhled (sekce „Složky v postranním panelu“), stejná pro všechna témata, vestavěná i uživatelská, i pro obě palety. `boldFolders` (výchozí zapnuto) zobrazí názvy složek v postranním panelu tučně; ztlumené složky zeslabí uvedené složky i vše v nich (cesty od kořene vaultu, oddělené čárkami). Seznam ztlumených složek jsou cesty ve vaultu, ne vzhled; přepnutí tématu obě nastavení nezmění. **Archive (#1536):** the folder with the role Archive is dimmed by itself, with everything in it. The switch “Dim the Archive” next to the list (`dimsArchive`, on by default) turns it off. The list does not name the archive and does not change; an archive that is in the list too stays dimmed with the switch off. „Obnovit vzhled“ je vrátí na výchozí (tučné zapnuto, seznam prázdný, archiv ztlumený), „Obnovit volby“ u tématu ne. Uživatelské téma, které v `options` deklaruje `boldFolders` nebo `dimFolders`, tyto dvě volby nedostane: parser je ignoruje (bez chyby). Starší uložené hodnoty (u každého tématu zvlášť) se při prvním načtení převezmou: seznam ztlumených složek se sjednotí (nejdřív ze zvolených témat, pak z ostatních podle id), tučné složky vezmou uloženou hodnotu prvního tématu, které ji mělo (nejdřív zvolená témata), jinak platí výchozí zapnuto.
- Schéma `theme.json` je verzované a validované. Neplatné téma se nenačte a aplikace řekne proč.

### Upřesnění formátu (ThemeKit)

- **Verze schématu:** volitelný klíč `"schemaVersion": 1` (bez něj platí 1; rozhodnuto). Novější verzi starší aplikace odmítne s vysvětlením. Verzi 2 (klíč `style`, viz [níže](#measures-and-shapes-style-schema-2), a [nové tokeny](#new-color-tokens-schema-2)) zatím čtou jen vestavěná témata. `version` je verze samotného tématu (`1`, `1.2` nebo `1.2.3`).
- **`id`:** malá písmena, číslice a jednotlivé pomlčky, nejvýše 64 znaků; shoduje se s názvem složky tématu. `appearances` je povinné (`light`, `dark` nebo obojí); `tokens` smí obsahovat jen deklarované vzhledy.
- **Tokeny:** pevná sada, neznámý klíč je chyba (s cestou, např. `tokens.dark.tag.bg`). Názvy `syntax.*` odpovídají druhům tokenů `MarkdownKit`: `marker` (`syntaxMarker`, `headingMarker`, `listMarker`, …), `emphasis`, `strong`, `strikethrough`, `code` (`inlineCode`, `codeBlock`), `codeLanguage`, `link` (odkazy, wikilinky, URL), `linkTarget`, `quote`, `callout`, `math`, `comment`, `frontmatter`, `frontmatterKey`, `priority`, `blockId` (`blockID`; token se jmenuje `syntax.blockId`, rozhodnuto). Zdroj diagramů (Mermaid, PlantUML, Graphviz; [03](03-editor.md)) barví `keyword` (druh diagramu, příkazy, direktivy), `operator` (šipky a hrany), `string` (texty a popisky) a `number`, komentáře mají `comment`; vestavěná témata mají hodnoty pro světlý i tmavý vzhled s kontrastem AA na pozadí, téma bez nich převezme hodnoty výchozího tématu. Čipy mají vlastní skupiny `tag`, `date`, `badge`, `highlight` (`fg`, `bg`, u `highlight` navíc `bold`), dále `code.bg` a `quote.bar`. Čísla řádků v editoru mají skupinu `gutter` (`fg`, `current`: číslo řádku s kurzorem); chybí-li v tématu, převezme se z výchozího. Přehled je v `ColorToken` (`Packages/ThemeKit`).
- **Hodnota barvy:** `#RGB`, `#RRGGBB`, `#RRGGBBAA`, název jiného tokenu stejného vzhledu, nebo `{ "mix": [a, b, množství] }` (`množství` 0 až 1: 0 dá `a`, 1 dá `b`) či `{ "alpha": [a, průhlednost] }` (nahradí průhlednost). Operandy mohou být zase výrazy (do hloubky 8). Cyklus v odkazech je chyba a hlásí celý řetězec (`accent → heading → accent`).
- **Míchání:** v prostoru OKLCH (Ottossonovy vzorce Oklab, přenosová funkce sRGB). Světlost a sytost se interpolují lineárně, odstín nejkratším obloukem; u bezbarvé barvy se použije odstín druhé. Výsledek mimo gamut sRGB se vrátí do gamutu snížením sytosti při zachování světlosti a odstínu (půlení intervalu). Průhlednost se interpoluje lineárně.
- **Výchozí téma Note62** odpovídá návrhu hlavního okna ([09](09-gui.md)): okno bere barvy z `chrome`, `border`, `text`, `textMuted`, `accent` a ze skupiny `date`. Nadpisy v editoru mají barvu textu (token `heading` platí jen pro náhled), `syntax.marker` a `syntax.strikethrough` jsou záměrně tlumené (kontrast jen 2,4 : 1 a 3 : 1, ostatní dvojice drží AA), `tag` je fialový bez pozadí a `date` modrý. Písmo editoru je výchozí monospace (`fonts.editor`: `system-mono`).
- **Tokeny částí okna:** volitelné barevné tokeny pro jednotlivé části okna (`ColorToken.isWindowPart`). Téma je nemusí uvádět: chybějící token se **nedoplňuje z výchozího tématu**, ale řetězem náhradních hodnot (`ColorToken.fallback(for:)`) z obecných tokenů *téhož* tématu, takže vlastní `chrome` uživatelského tématu prosákne i do `sidebar.bg` a téma bez nových tokenů vypadá přesně jako dřív (hlídá `WindowTokenTests` a `WindowPartPaletteTests`). Hodnoty se píšou jako ostatní barvy (barva, odkaz na token včetně nových, `mix`, `alpha`); klíče jsou vnořené (`tree.selection.bg`). Tokeny nejsou v CSS náhledu. Tónování rámce (volby `tintedChrome` a `chromeAmount`) projde jen do náhradních hodnot, token, který téma nastavuje samo, se netónuje. Barva se skládá takto: konkrétní token, jeho náhradní token (sloupec „Když chybí“), obecný token.

  | Skupina | Tokeny | Kde v okně | Když chybí |
  | --- | --- | --- | --- |
  | `toolbar` | `bg`, `fg` | horní pruh okna: jedna barva přes celou šířku nad lištou ikon a hlavičkou postranního panelu (semafor a ikonové akce); lišta ikon začíná pod ním | `sidebar.bg`, `sidebar.muted` (bez vlastní barvy je pruh v barvě postranního panelu, ne lišty ikon) |
  | `rail` | `bg`, `icon`, `iconActive`, `activeBg` | svislá lišta ikon vlevo | `chrome`, `textMuted`, `tree.selection.fg`, `tree.selection.bg` |
  | `sidebar` | `bg`, `bgEnd`, `fg`, `muted` | postranní panel s hlavičkou, patou a přepínačem vaultu | `chrome`, `text`, `textMuted` |
  | `tree` | `folder`, `file`, `dimFolder`, `icon` | řádky stromu: název složky, název souboru, ztlumená složka (i archiv), ikona | `sidebar.fg`, `sidebar.fg`, `tree.folder` na 55 % (bez vlastní hodnoty se řádek zeslabí), `sidebar.muted` |
  | `tree.selection` | `bg`, `fg` | vybraný řádek stromu, oblíbených, zobrazení a seznamu úkolů v postranním panelu | `date.bg`, `date.fg` |
  | `hover` | `bg` | najetí myší na řádek nebo ikonu | `text` na 6 % |
  | `tabBar` | `bg`, `fg` | lišta karet, neaktivní karta | `chrome`, `textMuted` |
  | `tab.active` | `bg`, `fg`, `indicator` | aktivní karta; `indicator` je čtyřbodová linka po horním okraji včetně zaoblených rohů, v rozích se plynule ztrácí do bočních okrajů (tvar je pevný pro všechna témata) | `background`, `text`, průhledná |
  | `noteBar` | `bg`, `fg`, `icon` | záhlaví poznámky: cesta (`fg`) a ikony (`icon`) | `background`, `textMuted`, `textMuted` |
  | `inspector` | `bg`, `fg`, `tabIcon`, `tabIconActive` | panel vpravo a jeho lišta; `tabIconActive` je ikona vybrané karty na `tree.selection.bg` | `chrome` na 50 % přes `background`, `text`, `textMuted`, `tree.selection.fg` |
  | `agent` | `userBg`, `userFg`, `composerBg`, `composerBorder` | zpráva uživatele v panelu agenta a pole pro zprávu | `text`, `background`, `background`, `border` |
  | `statusBar` | `bg`, `fg`, `icon` | stavový řádek, jeden pruh pod všemi částmi okna (čára nad ním je `divider`), not used with `statusBar: panels` of `style`; its three parts are the same in every theme ([09](09-gui.md#status-bar-mac-1645)) | `chrome`, `textMuted`, `statusBar.fg` |
  | `divider` | (barva) | dělicí čáry mezi oblastmi | `border` |
  | `diff` | `addedBg`, `addedFg`, `removedBg`, `removedFg` | návrh změn agenta | pevné barvy světlého a tmavého vzhledu, které okno mělo dřív |

  **Přechod v postranním panelu (`sidebar.bgEnd`, #1313).** Volitelná barva spodního konce. Bez ní se nic nemění (náhradní hodnota je `sidebar.bg`, přechod neexistuje). S ní kreslí lišta ikon, postranní panel s hlavičkou a patou a horní pruh nad nimi **jeden** svislý přechod od `sidebar.bg` po `sidebar.bgEnd` přes celou výšku, beze švu; vlastní `rail.bg` nebo `toolbar.bg` pro svou část vyhrává (nad obarvenou lištou ikon má pruh barvu horního konce). `ResolvedTokens.gradientAreas` říká, které části přechod sdílejí; kontrast lišty ikon a postranního panelu s přechodem se měří proti oběma koncům i středu (platí nejhorší) a paleta vybírá všechna popředí, i tagy a priority úkolů, proti všem třem; horní pruh ukazuje jen horní konec a měří se na něm. Kreslí se neprůhlednými barvami a nic se neanimuje, takže Omezit průhlednost ani Zvýšit kontrast na čitelnosti nic nemění. Na iPadu má přechod lišta i sloupec vedle ní, na iPhonu první obrazovka se složkami (kontrast drží na obou koncích, horní a spodní lišta systému zůstávají). Náhledy témat v Nastavení ho ukazují. **Barvy části patří jen liště ikon a panelu samotným:** všechno, co se z nich otevírá nebo zvedá (sheety, popovery, vlastní plovoucí potvrzení, tažený a dlouze stisknutý řádek), začíná z palety stránky (`onPagePalette()`, `LiftedItem`, na Macu `solidPopover`). Systémové nabídky, alerty a potvrzovací dialogy barvy tématu nepřebírají. **The menu bar window of the Mac (#1331)** takes the palette of the sidebar too, with its gradient over the whole window; its boxes have one color derived from the sidebar and the page (`MenuWindowPalettes`, [09](09-gui.md)).

  **Pravidlo pro části, které téma barví samo.** Nastaví-li téma pozadí nebo popředí oblasti (`toolbar.bg`/`toolbar.fg`, `rail.bg`/`rail.icon`, `sidebar.bg`/`sidebar.fg`, `tabBar`, `tab.active`, `noteBar`, `inspector`, `statusBar`), musí být čitelná každá barva popředí, kterou okno v oblasti kreslí: text (4,5 : 1, i pod ukazatelem myši), tlumený text, slabé značky (`faint`: šipky složek, zámky) a ikony (3 : 1), akcent, výplň primárního tlačítka s popředím (`accentFill` 3 : 1 na pozadí, `onAccentFill` 4,5 : 1 na výplni; mimo obarvené části akcent a bílá jako dřív), vybraný stav a červená chyb (3 : 1, text chyby 4,5 : 1; nečte-li se žádný odstín červené, použije se `fg`), okraje a dělicí čáry (1,5 : 1, jinak `fg` při 25 %). Dělicí čáry mezi částmi a řádky (`ThinDivider`, #944) se tímto pravidlem neupravují: mají v každé části stejnou barvu tokenu `divider`, i nad stavovým řádkem, aby všechny vypadaly stejně. Token `statusBar.border` byl odstraněn; téma, které ho ještě nastavuje, se načte a hodnota se ignoruje. Průhledná popředí se měří tak, jak se kreslí, nad podkladem. Test `WindowPartPaletteTests` porovnává členy `ThemePalette` s výčtem zkontrolovaných a vyňatých: přibude-li člen, který v pravidle není, test selže. Barva, kterou paleta už má, se ponechá, když kontrast drží; jinak se odvodí z popředí oblasti: text je `fg`, tlumený text `fg` při 70 % (případně 85 %, nakonec celé `fg`), podklad při najetí `fg` při 10 % (vlastní `hover.bg` tématu platí, jen stavový řádek má vždy vlastní), vybraný stav `fg` na `fg` při 12 %, červená chyb světlejší nebo tmavší odstín. Pravidlo platí i pro tokeny, které okno čte přímo (`tree.folder`, `tree.file`, `tree.icon`, `noteBar.fg`, `inspector.tabIcon`, `inspector.tabIconActive`, `statusBar.icon`): nenastavená hodnota se kontroluje také, výslovně nastavená čitelná se ponechá. Plochu, která kreslí neprůhledné pozadí stránky (karty a návrhy změn v panelu agenta, pole pro zprávu, chybová lišta, vyskakovací okna), kreslí pomocník `pageSurface` (pozadí stránky a obecná paleta `ThemePalette.Area.page` jedním krokem, jedno bez druhého nejde); vyskakovací okno dělá totéž přes `solidPopover`. Paleta stránky je vždy původní paleta tématu (ne složená z polí oblasti), takže uvnitř oblasti je stejná jako mimo ni. Plocha, která se plní vlastní barvou (`agent.composerBg`, `diff.removedBg`), dostane paletu spočtenou pro tuto barvu stejným pravidlem kontrastu (`ThemePalette.onSurface`); na pozadí stránky samotném se nic nemění. Plochu kreslí a barvu (složenou s pozadím stránky, jednou) nastavuje jen `pageSurface`, který zároveň dá obsahu barvu textu a akcent plochy, takže se podle ní zbarví i systémové prvky (pole, přepínače). Totéž (text a akcent pro systémové prvky) platí pro oblast, kterou téma obarvilo (`ThemePalette.isColored`), a pro vyskakovací okno; oblast bez vlastních barev nechává systémové prvky beze změny. Každá odvozená paleta, oblast i plocha, nese původní paletu stránky, `scoped(to: .page)` z libovolně vnořené palety je vždy ona. Průhlednost pozadí tématu se uplatní jen ve výpočtu (složení nad rodiče), ne při kreslení: každá oblast a tónovaná plocha kreslí vždy neprůhledně právě složenou barvu (`ThemePalette.areaBackground`, `base`), pro kterou se počítala popředí, jediným modifikátorem (`chromeArea`, `tintedSurface`). Proto je text čitelný, i když se view ocitne jinde (plovoucí postranní panel nad sloupcem poznámky, překryv, popover). Stav řádku (najetí, výběr) nic nepřebarvuje: popředí jsou ta samá a mění se jen podklad. Dlaždici najetí vybírá jedna funkce, `resolveState` (`ThemePalette.resolvingTiles`): použije se dlaždice tématu, jen když na ní drží beze změny všechna popředí, která část kreslí (text, tlumený text a značky, červená; na stránce i akcent, tag, priorita, odkazy a stavové barvy; ve stromu název a ikony, v liště poznámky cesta, atd.), jinak odvozená průhledná dlaždice (popředí při 10, 6 nebo 3 %), u které se to ověří stejně, a když neprojde ani ta, dlaždice se nekreslí. Dlaždice smí popředí vzít nejvýš 30 % jeho kontrastu na části; co nedrží ani na části, je špatný token tématu a nikdo ho po dlaždici nechce. Výběr: dvojice části (dlaždice a text vybraného řádku `accentText`, výslovně nastavené `tree.selection.fg` je ten text a přežije až do vykreslení) se použije, když na dlaždici drží i ostatní popředí řádku (tlumený text, značky, červená); jinak dlaždice z popředí při 12, 6 nebo 3 %. Pořadí je jedno: nejdřív se rozhodnou podklady (části, dlaždice najetí a výběru), teprve potom popředí proti finálním podkladům; popředí kreslené jen ve stavu (aktivní ikona záložky panelu) se rozhoduje až proti dlaždici výběru, která se opravdu kreslí. Každé okno, popover a sheet otevřené z aplikace má vlastní paletu (`solidPopover`), nezdědí barvy části, ze které se otevřelo (výjimkou jsou sheety nastavení); test to hlídá ve zdrojích. Popover i sheet se kreslí ve schématu své palety (`ThemePalette.colorScheme`, #1000): `solidPopover` dá obsahu i oknu popoveru vzhled palety, takže systémové prvky (seznam, zaškrtávací políčko, textový editor) jsou ve stejném vzhledu jako texty; popover z lišty poznámky ve smíšeném vzhledu (tmavé okno, světlá plocha poznámky a naopak) je celý ve vzhledu plochy poznámky. `themedSheet` schéma nastavuje sám podle režimu aplikace. Text data na čipu `accentSoft` je dvojice s čipem a ověřuje se proti němu. Primární tlačítko a kroužek hotového úkolu čtou `accentFill` a `onAccentFill`. Každá barva palety patří do jedné kategorie (popředí přímo na řádku; dvojice popředí na vlastním podkladu, např. text data na čipu; podklad nebo okraj; vyňato s důvodem) a test úplnosti shodí barvu bez kategorie. Hierarchie podkladů je deklarovaná jednou, v ThemeKitu (`WindowArea.parent`, `ResolvedTokens.composedBackground`); používá ji kontrola kontrastu (`ContrastPair.area`, `effectiveBackground`) i paleta aplikace, takže hlášení kontrastu měří dvojici nad tím, co se opravdu kreslí (aktivní karta nad lištou karet), ne nad stránkou. Každá oblast má deklarovaného rodiče, nad kterým se fyzicky kreslí (`ThemePalette.Area.parent`: okno, u aktivní karty lišta karet), a její pozadí se skládá rekurzivně přes celý řetězec, v paletě rámu (`scoped(to:over:)`), když má povrch poznámky jiný vzhled; nikdy rovnou nad stránku. Popředí se vybírá na jednom místě, `resolveForeground(on:candidates:)`: první z kandidátů, který drží kontrast tak, jak se kreslí (průhledný nad pozadím), pak černá nebo bílá; nic se nepřijme neověřené. Používají ho části, plochy i tóny, takže téma, které nastaví jen `bg` části nebo jen `fg`, dostane čitelné popředí. Paleta tónované plochy má vždy `background` rovné skutečně namalované složené barvě, i když se tón rovná podkladu. Každé popředí v paletě má jedno deklarované pozadí (`ThemePalette.foregroundGrounds`): stránka, část, plocha nebo tón, dlaždice akcentu, výplň tlačítka, nebo pozadí diffu. Barvy diffu (`addedText`, `removedText`) patří jen na pozadí diffu a smí je číst jen pohled s diffem; pro stav na ploše („zapsáno“, hotový krok, upozornění) má paleta `success` a `warning`, spočtené vůči skutečné ploše (4,5 : 1). Test hlídá, že každé popředí má deklarované pozadí, že stavové barvy čtou na stránce i v nepřátelském tématu a že se barvy diffu nepoužívají mimo diff. Tónovaná plocha (karta, štítek, lišta s průhlednou barvou: odebrané, přidané, chyba, akcent, varování, úspěch, okraj) jde přes jediný mechanismus, `tintedSurface` / `ThemePalette.onTint`: barva se složí s pozadím místa, kde plocha leží (stránka, oblast), jednou se nakreslí a popředí se spočte pro tuto složenou barvu (text i vedlejší text 4,5 : 1). Žádný view si takovou barvu nemíchá ručně. Test `everyTintedSurfaceHasReadableTextOnItsComposedColor` projde všechny druhy ve všech vestavěných tématech i v nepřátelském (šedý panel s bílým textem) na stránce i v každé obarvené oblasti. Řádky přepisu a průhledné nátěry kreslené přímo na oblast bez tónované plochy mají paletu oblasti. Paleta se nastavuje kolem celého view, které si barvy čte, ne jen na jeho výrazu. Oblast, kterou téma nenastaví, má obecnou paletu beze změny. Odznaky na barevném stavovém řádku (indexace, synchronizace) proto berou `fg` a jeho 12 %. Hlídá to `WindowPartPaletteTests` (černý řádek s bílým textem ve světlém tématu a naopak, pro všech osm oblastí). Horní pruh (`toolbar`) je obarvený i tehdy, když téma barví jen postranní panel (jeho tokeny jsou náhradní hodnotou pruhu), a jeho paleta se počítá z palety rámu okna, ne z palety lišty ikon nebo panelu, ve kterých leží. Svislá čára mezi lištou ikon a postranním panelem je dělicí čára okna (`divider` rámu, stejná jako čára pod horním pruhem a čára k poznámce), ne čára lišty ikon: ta se u obarvené lišty ztmavuje, aby byla vidět na vlastní barvě, a čára by pak byla tmavší než ostatní.

  Nezavedené (zatím): `tree.guide` (strom dnes nekreslí svislé vodicí linky), `input.*` (pole v okně nemají jednotný styl, dnešní podklad je 8 % textu) a `banner.*` (lišty Zpět a chyb nemají jednotné pozadí). Kontrola kontrastu (`ContrastPair.windowParts`, součást `standard`) hlídá dvojice `fg`/`bg` nových skupin: text 4,5 : 1, ikony (`toolbar.fg`, `rail.icon`, `rail.iconActive`, `noteBar.icon`, `inspector.tabIcon`, `inspector.tabIconActive` na výběru, `statusBar.icon`) 3 : 1 jako prvky rozhraní; ztlumené složky a ikony stromu mezi nimi nejsou (jsou tlumené záměrně). Příklad uživatelského tématu, které mění jen stavový řádek a výběr ve stromu (zbytek okna zůstane jako ve Výchozím):

  ```json
  {
    "id": "blue-status", "name": "Blue status", "version": "1.0.0", "appearances": ["light"],
    "tokens": {
      "light": {
        "statusBar": { "bg": "#D6E4F7", "fg": "#1F3A63" },
        "tree": { "selection": { "bg": "#D1D7E3", "fg": "#2452B8" } }
      }
    }
  }
  ```

- **Velikost písma a výška řádku** editoru **nejsou** součástí tématu, jsou to nastavení aplikace (velikost textu je v Nastavení → Vzhled › Poznámka, #928). Téma určuje jen rodinu písma.
- **Písma:** `fonts.ui` (okno), `fonts.editor` (editor) a `fonts.preview` (náhled); kromě názvu rodiny jsou povolená klíčová slova `system`, `system-mono` a `system-serif`. Aplikace žádné písmo nepřibaluje, výchozí téma používá `system`, `system-mono` a `system`. Rodina, která v systému není, se nahradí výchozím písmem (editor systémovým monospace, okno systémovým písmem, v náhledu to dělá zásobník písem v CSS). Test: `theDefaultThemeUsesOnlySystemFonts` (ThemeKit) a `EditorFontTests` (EditorKit).
- **Volby:** typy `toggle`, `slider` (`min`, `max`, volitelně `step`), `color`, `select` (`choices` s `id` a `label`), `folders`; `default` je povinný. Uložená hodnota jiného typu nebo mimo rozsah se ignoruje (slider se omezí na rozsah).
- **Texty:** `name` a `label` uživatelského tématu jsou doslovné. Vestavěná témata mají názvy a popisky jako lokalizační klíče (`ThemeText.localized`, `Theme.localizedName`; cs a en v `Localizable.strings` balíčku).
- **CSS náhledu:** proměnné `--n62-<token>` (např. `--n62-text-muted`, `--n62-syntax-link-target`) v pevném pořadí, dále `--n62-highlight-weight`, `--n62-font-ui|editor|preview` a `--n62-opt-<volba>` pro přepínač, posuvník, barvu a výběr.
- **Kontrast:** WCAG 2.x (poměr, AA 4,5 : 1). Vestavěná témata splňují AA pro text na pozadí okna, panelu, výběru, čipů a kódu.
- **Načítání:** složka `<id>/` s `theme.json` a volitelným `preview.css` (symbolické odkazy se nenásledují, velikost je omezená, `</style` v CSS je chyba). Import a export `.note62theme` viz níže.

### Measures and shapes (`style`, schema 2)

The whole design is in #1641. `style` is an optional object beside `tokens`. It is shared by the light and the dark appearance, so switching between them moves nothing (`ThemeStyle`, `Theme.style`). A key that is missing keeps the look the app has without it. A theme chooses only from this table; it cannot move, reorder or hide a control.

**State:** ThemeKit reads and checks `style`, for the themes of the app only. The apps draw it step by step (#1644 to #1652); `ribbon.*` on the Mac, `toolbar.from` and `statusBar` are drawn. Until all of it is drawn, an imported theme stays at schema 1 (`Theme.supportedSchemaVersion`); #1654 opens schema 2 to it.

| Key | Values | Without it | Where |
| --- | --- | --- | --- |
| `ribbon.width` | 64 to 120 pt | 64 | Mac, ribbon with labels; without labels it is 40 pt in every theme |
| `ribbon.labelSize` | 10 to 12 pt | 10 | Mac |
| `ribbon.iconSize` | 16.5 to 20 pt | 16.5 | Mac |
| `ribbon.item` | `tile`, `stripe`, `plain` | `tile` | the active item of the ribbon, of the rail of the iPad and of the bottom bar of the iPhone |
| `toolbar.from` | `rail`, `sidebar` | `rail` | Mac: the band at the top starts over the ribbon, or beside it |
| `statusBar` | `full`, `besideRibbon`, `panels` | `full` | Mac: one band under everything, one beside the ribbon, or a part under each panel ([09](09-gui.md#status-bar-mac-1645)) |
| `selection` | `tile`, `stripe`, `full` | `tile` | the selected row of a list |
| `tab` | `sheet`, `underline`, `pill` | `sheet` | Mac: the active tab |
| `corners` | `square`, `small`, `standard`, `round` | `standard` | the radii of the app and of the preview |
| `lines` | `none`, `hairline`, `strong` | `hairline` | the lines between the parts of the window |
| `button` | `outline`, `soft` | `outline` | buttons that are not prominent |
| `newButton` | `plain`, `filled` | `plain` | the button for a new note or a new task |
| `chips` | `rounded`, `capsule` | `rounded` | dates and tags; `rounded` is the shape each place has today |
| `callout` | `frame`, `stripe` | `frame` | callouts |
| `rowHeight` | 22 to 28 pt | 24 | Mac: rows of the left panel |

```json
"schemaVersion": 2,
"style": { "ribbon": { "width": 90 }, "statusBar": "panels", "selection": "stripe" }
```

- **A wrong value is an error**, with the path and what is allowed (`style.ribbon.width: expected 64 to 120, found 140`). It is not clamped: the author would not learn about it, and a range that changes later would change the theme silently.
- **The ribbon of the Mac** (`RibbonMetrics`, [09](09-gui.md#labels-of-the-ribbon-mac-1230)): `width`, `labelSize` and `iconSize` hold with labels. `toolbar.from: sidebar` needs a ribbon of 90 pt for the window buttons, otherwise the band stays over it (not in full screen, which has no buttons). `stripe` has the color of `rail.activeBg` where it stands out on the ribbon, else of `rail.iconActive`; `plain` without labels is drawn as `tile`.
- **`rail.activeBg` with `rail.iconActive`** is a pair: the text has to read on its tile, not on the ribbon, so dark text on a light tile works on a dark ribbon. What has no tile (Home and Today while their note is open, `plain`) takes `rail.iconActive` when it reads on the ribbon, else `rail.activeBg`, else the accent.
- **`style` needs `"schemaVersion": 2`.** Without it the theme would work here and fail in an older app for no visible reason.
- **A newer schema** is refused with one message (“this theme needs a newer Note62”), before any other key is checked.
- **The person wins over the theme:** larger text, Increase Contrast and a narrow window limit these values when the window is drawn. No value changes the size of a touch target on the iPhone and the iPad.
- **The status bar** (#1646): in `besideRibbon` and `panels` the ribbon reaches the bottom edge of the window. In `panels` the tokens `statusBar.*` are not used: the part under the left panel has the colors of `sidebar`, the middle of `noteBar` (with the note surface) and the part under the right panel of `inspector`. The texts have the muted color of the panel where it reads (4.5 : 1), else its text color. The gradient of the left panel ends at the bottom edge like the one of the ribbon, in `panels` the gradient of the right panel too; the parts of the bar show it.

### New color tokens (schema 2)

Optional like the tokens of the parts of the window, and not in the CSS of the preview either. A token that is missing is the color the app draws in that place today (`ColorToken.fallback(for:)`), so the five built-in themes, which set none of them, look the same (`SchemaTwoTokenTests`).

| Tokens | Without them | Where |
| --- | --- | --- |
| `prominent.bg` | `accent` | default button of a dialog, Send, and the button for a new note or task with `newButton: filled` |
| `prominent.fg` | white where it reads on `prominent.bg`, else black | its label |
| `overdue.bg`, `overdue.fg` | `#FFB4A8`, `#8A1F14` | the badge of an overdue date |
| `state.danger`, `state.dangerText` | `#D94A38`, `#B2382A` (dark `#F06A5C`, `#FF8A7A`) | marks and text of an error |
| `state.success`, `state.warning` | `diff.addedFg`, `#8A5200` (dark `#F6C57E`) | marks and text of a state |
| `rail.bgEnd`, `inspector.bgEnd` | `rail.bg`, `inspector.bg`: no gradient | the bottom of a gradient of their own; a rail in the gradient of the sidebar ends with `sidebar.bgEnd` |
| `tabletRail.activeBg` | transparent | iPad: the active item of the rail |
| `tree.selection.stripe` | `accent` | the stripe of `selection: stripe` |
| `section.fg` | `sidebar.muted` | small headings such as TASKS; outside the left panel, without the token, the muted color of the part |
| `inspector.tabActiveBg` | `tree.selection.bg` | the active tab of the right panel |
| `editor.heading` | `text` | headings in the editor (`heading` is the preview) |
| `table.headBg` | `chrome` | the head of a table |
| `checkbox.border`, `checkbox.done` | `syntax.marker`, `accent` | check boxes of tasks |
| `calendar.todayBg`, `calendar.todayFg`, `calendar.entryBg` | `accent`, white, `text` at 6 % | calendar |
| `kanban.laneBg` | `chrome` | a lane of the board |
| `card.bg`, `card.border` | `background`, `border` | a card of the board |
| `control.bg`, `control.selectedBg` | `text` at 8 %, `background` | segmented control |
| `field.bg`, `field.border` | `text` at 8 %, `border` | text fields |
| `dialog.bg` | `background` | own dialogs, popovers, quick open, settings |
| `menuWindow.bg`, `menuWindow.box` | `sidebar.bg` (with its gradient), and a color between the sidebar and the page | Mac: the menu bar window and its boxes |
| `bottomBar.bg`, `bottomBar.icon`, `bottomBar.iconActive`, `bottomBar.activeBg` | `chrome`, `textMuted`, `date.fg`, transparent | iPhone: the bottom bar |

- **State:** ThemeKit reads them, for the themes of the app only, like `style`. The apps draw them step by step (#1644 to #1652). The box of the menu bar window is already drawn from its token. In an imported theme they are unknown tokens until #1654; a theme of the app with schema 1 is told to name `"schemaVersion": 2`.
- **Contrast:** the pairs are in `ContrastPair.schema2`, apart from `standard`, because the import of a theme warns by `standard` and an imported theme cannot set them yet.
- **Known weak pair:** the number of today in the calendar is white on `accent`. On the pale accents of the dark appearance of Paper, High contrast, Modern and Ocean that is only about 2 : 1. The fallback keeps the look of today; a theme sets `calendar.todayFg`.

### Balíček `.note62theme`

`.note62theme` je zip složky tématu (`ThemePackage` v ThemeKitu, knihovna ZIPFoundation, [11](11-distribuce.md)):

- **Obsah:** `<id>/theme.json` a volitelně `<id>/preview.css`, plus položka složky `<id>/`. Při importu se přijme i archiv bez složky (soubory v kořeni). Cokoli jiného (písma, obrázky, další složky) odmítne celý archiv. Název složky musí být shodný s `id`.
- **Export:** `ThemePackage.export(themeFolder:)` (`Data`, nebo `export(themeFolder:to:)` do souboru). Téma se nejdřív ověří přes `ThemeLoader`, neplatné se neexportuje. Výstup je reprodukovatelný (pevné datum položek).
- **Import:** `ThemePackage.import(from:into:replacingExisting:)` (soubor, nebo `import(data:into:replacingExisting:)`) nainstaluje téma jako `<složka témat>/<id>/` a vrátí `LoadedTheme`. Soubory se rozbalí do paměti, připraví do skryté dočasné složky vedle cíle, ověří přes `ThemeLoader` a přesunou jedním krokem; při chybě se nic nezmění.
- **Kolize `id`:** už nainstalované téma se stejným `id` je chyba `idCollision`; přepsat ho jde jen výslovně (`replacingExisting: true`, výměna je atomická). `id` vestavěného tématu (`note62`, `paper`, `high-contrast`, `studio`, `ocean`) je vždy chyba `reservedID`.
- **Ochrana:** odmítnuté jsou absolutní cesty, `..`, zpětná lomítka, `:`, prázdné a `.` komponenty (zip slip), symbolické odkazy, duplicitní položky a neočekávané soubory.
- **Limity:** archiv nejvýše 1 MiB, nejvýše 8 položek, `theme.json` do 256 KiB, `preview.css` do 512 KiB. Skutečná velikost se počítá při rozbalování, ne podle hlavičky. Soubor nad 256 KiB s kompresním poměrem nad 200 : 1 je zip bomba; export výsledek ověří stejnými pravidly jako import, takže nevyrobí archiv, který import odmítne.
- **Chyby:** typované (`ThemePackageError`), s čitelným popisem v cs a en (`localizedDescription`); nevalidní téma nese seznam problémů z validace.

- **iPhone and iPad** (#1158): the same themes and checks. Settings › Appearance has the cards, “Import Theme…” (the system file picker), the list of installed themes with “Remove…”, the options of the theme and the accent ([09](09-gui.md)). Themes go to `Application Support/Note62/Themes` of the app; a `.note62theme` opened from the Files app is not handled, there is no export and no download. CSS snippets of a vault are not applied.

## Vestavěná témata

| Téma | Popis |
| --- | --- |
| **Výchozí** (`note62`) | výchozí téma, podle loga (akcent `#1F6FEB`, tmavý `#3B82F6`) |
| **Papír** | teplé krémové pozadí, patkové písmo v náhledu, pro dlouhé čtení |
| **Vysoký kontrast** | pro přístupnost, automaticky při zapnutém „Zvýšit kontrast“ v systému |
| **Moderní** (`studio`) | šedý rámec okna (lišta ikon, postranní panel, lišta karet, panel vpravo) a výrazná karta s poznámkou, neutrální šedé bez barevného nádechu, světle modré odkazy a výběr ve stromu, tagy bez podbarvení, stavový řádek v barvě akcentu s bílým textem (světlý vzhled `accent` `#2F5DA8`, tmavý vzhled akcent smíchaný ze 45 % s černou, takže stavový řádek sleduje akcent uživatele a v noci nesvítí; bílý text má na něm aspoň 6 : 1 i pro světlé akcenty) a čára aktivní karty v barvě akcentu (`tab.active.indicator` = `accent`, karta bez tónu pozadí; na rovné horní hraně 4 pt v plné barvě, v zaoblených rozích (poloměr 8) se plynule ztenčuje, 4 × sin(u × π/2), většinu oblouku drží plnou barvu a zesvětluje až u boku, krytí v²(3 − 2v), kde v = min(u / 0,45; 1), jinak by v rohu prosvítal světlý podklad karty (#1236), a zmizí tam, kde oblouk přechází v bok; `u` je poloha na oblouku od boku (0) k horní hraně (1); vnější okraj čáry je okraj karty, `TabTopLine` v `SharedUI`), ikony složek a souborů ve stromu v barvě akcentu (`tree.icon` = `accent`; ztlumené složky mají dál svou barvu, vybraný řádek barvu textu výběru; akcent, který na postranním panelu nebo pod ukazatelem nemá 3 : 1, se ve stejném odstínu ztmaví nebo zesvětlí); text „N po termínu“ je na stavovém řádku v každém tématu a vzhledu v zaobleném rámečku se světle červenou výplní (`#FFB4A8`) a tmavě červeným textem (`#8A1F14`, kontrast aspoň 4,5 : 1), bez obrysu (`OverdueBadge`, #1304). Barvy částí okna jsou v tokenech částí okna (viz Upřesnění formátu); doladění kontrastu AA: ikony mají minimum 3 : 1 (ostatní text 4,5 : 1), `border` je vlastní (`#D0D0D0` a `#505050`), vybraný řádek stromu má v tmavém vzhledu text `#A6C4F2` a ve světlém `#2A55A0`, `sidebar.muted` a `tabBar.fg` zůstávají na tlumeném textu (`#5E5E5E` místo `#828282` ze snímků, ten na šedém rámci kontrast nedrží), tlumený text je tmavší (světlý `#5E5E5E`, tmavý `#AAAAAA`) než na předloze a značky `##` a čísla řádků ve světlém vzhledu `#A5A5A5` (předloha `#B8B8B8` nedosahuje ani 2,4 : 1), odkaz a výběr ve stromu jsou ve světlém vzhledu tmavší modří |
| **Ocean** (`ocean`) | klidné neutrální okno, postranní panel s přechodem od tyrkysové nahoře po modrou dole (`sidebar.bg` → `sidebar.bgEnd`: světlý `#D8F1F4` → `#CBDDF7`, tmavý `#1B4550` → `#182A4A`), nenápadný stavový řádek, čára aktivní karty a odkazy v barvě akcentu (`#0A6C98` / `#62C0E2`), tagy a data v tyrkysovém čipu; barvy podle #1313 |
| Komunitní palety | např. Nord, Gruvbox, Solarized, Catppuccin – jen pokud to licence palet dovolí (ověřit; většinou MIT) |

## Výběr a světlý / tmavý režim

- **Jedno téma pro oba režimy (#928):** karta tématu v Nastavení › Vzhled nastaví stejné téma pro světlý i tmavý režim (`AppearanceModel.selectForBothModes`); režim (Systém, Světlý, Tmavý) se volí zvlášť. Téma, které má jen jeden vzhled (`"appearances": ["dark"]`), jde kartou vybrat taky: v chybějícím režimu se použije výchozí vzhled (Note62) a karta to ukazuje v příslušné půlce náhledu.
- **Pokročilá volba „Jiné téma pro světlý a tmavý režim“** dovolí zvolit téma zvlášť (např. světlé Výchozí a tmavý Papír); nabízí jen témata, která daný vzhled mají. Uložené nastavení s odlišnými tématy (`AppearanceModel.usesSeparateThemes`, chybějící téma se počítá jako výchozí) otevře stránku s rozbalenou pokročilou volbou. Její vypnutí nastaví pro oba režimy téma, které okno právě ukazuje (`useOneTheme(from:)`).
- Volba tématu je **na zařízení** (Mac může mít jiné než iPhone). „Použít stejné téma na všech zařízeních“ přes synchronizaci nastavení vaultu zatím není (návrh).
- Téma pro konkrétní vault (např. pracovní vault jiný akcent, aby se nepletly) zatím není (návrh).
- Akcent jde přepsat bez úpravy tématu (Nastavení → Vzhled › Poznámka › Barva akcentu): řada koleček, první je barva tématu (výchozí, uložený akcent `nil`), pak předvolby (`AccentPreset`: modrá, fialová, růžová, červená, oranžová, zelená, grafitová) a poslední otevře systémový panel barev pro libovolnou barvu. Které kolečko je vybrané, určuje `AccentChoice` (barva předvolby se pozná podle hex, jiná barva je vlastní). The accent is one for all themes and both appearances, so `Theme.readableAccent` (used by `ThemeCSS` for the preview and the HTML/PDF export, and by the editor) moves an accent below 3 : 1 on the page background toward black or white until it reaches 4.5 : 1 (headings and links of the built-in themes are the accent); a readable accent is kept as chosen.

## Vlastní témata a úpravy

- **Uživatelské téma je soubor `.note62theme`** (#919). Aplikace ho instaluje do `Application Support/Note62/Themes/<id>/` (jen zařízení) a jiné zdroje nečte: `.note62/themes` ve vaultu se od #919 nenačítá (preprodukce, bez migrace) a v Nastavení už není „Zobrazit složku s tématy“. Složka s tématy je jen místo, kam aplikace instaluje.
  - **Načíst téma…** (Nastavení › Vzhled, poslední karta v mřížce témat) otevře výběr souboru omezený na `.note62theme`. **Dvojklik ve Finderu** otevře Note62 (typ dokumentu a exportovaný UTI `com.note62.theme-package`, zip, v `Info.plist` vydání a přímé verze; ladicí build typy nehlásí, #827); soubory témat mají v Finderu ikonu modrého srdce (`ThemeDocument.icns` z ikony Docku „Srdce, světlá“, klíče `CFBundleTypeIconFile` a `UTTypeIconFile`, #951); `NoteLinkOpener.handle` soubor odbočí na instalaci, ne na otevření poznámky (`ExternalFileTypes.isTheme`).
  - **Potvrzení** „Nainstalovat téma <název>?“ ukáže autora, verzi, podporu světlého a tmavého vzhledu a počet dvojic barev pod kontrastem AA (`contrastReport()`) pro každý vzhled. Balíček se ověří bez instalace (`AppearanceModel.previewTheme`, rozbalení do dočasné složky, která se smaže); instaluje se přesně ten archiv, který se ukázal.
  - **Kolize `id`:** téma se stejným `id` je už nainstalované → dotaz „Nahradit téma…?“ (volba tématu a hodnoty voleb zůstanou). `id` vestavěného tématu je chyba s hláškou z `ThemePackageError`; neplatný balíček se odmítne srozumitelnou chybou a nic se nezmění.
  - **Po instalaci** nabídka „Použít hned“: téma se nastaví pro každý vzhled, který definuje (jen tmavé téma jen pro tmavý vzhled). „Teď ne“ nechá volbu beze změny.
  - **Odebrat…** v kontextové nabídce karty vlastního tématu (s potvrzením) smaže složku `<id>/`; používané téma nahradí výchozí a uložené hodnoty jeho voleb se zapomenou (`AppearanceModel.removeTheme`).
- **Editor tématu v Nastavení** (zatím není): „Duplikovat a upravit“ u kteréhokoli tématu, živý náhled na ukázkové poznámce (všechny prvky formátu), výběr barev s kontrolou kontrastu (WCAG AA, varování pod 4,5 : 1).
- **Vlastní CSS pro náhled** (`preview.css` v tématu; úryvky CSS vaultu v `.note62/snippets/*.css`, viz níže): jen pro náhled a export (HTML, PDF, tisk). **Editor je nativní a `preview.css` na něj nepůsobí**, stejně jako na ostatní nativní rozhraní.
  - **Pořadí:** vestavěné CSS náhledu, proměnné `--n62-*` tématu (vlastnosti kořenového elementu), pak `preview.css` jako poslední `<style id=n62-theme-css>` v `<head>`. Jeho pravidla tak přebijí vestavěná. Proměnné tématu jsou inline na kořeni, takže je `preview.css` přepíše jen s `!important` (`:root { --n62-accent: red !important; }`). V exportu do HTML je to samostatný `<style>` za stylesheetem a pravidly pro tisk, takže platí i v PDF a při tisku (`@media print`).
  - **Světlý a tmavý vzhled a plocha poznámky:** CSS se použije pro tmavý i světlý vzhled stejně, proměnné se berou z palety podle plochy poznámky (viz „Plocha poznámky“ v [09](09-gui.md)); vzhledově závislá pravidla patří do `:root[data-theme=dark]` / `:root[data-theme=light]`. Tisk je vždy světlý.
  - **Aktualizace:** přepnutí tématu a nový import téma-balíčku se projeví v otevřeném náhledu bez znovuotevření poznámky.
  - **Co to nesmí:** nic nenačte ze sítě. Content-Security-Policy náhledu se nemění (`style-src 'self' 'unsafe-inline'`, `img-src note62: data:`, `font-src 'self' data:`), proto je vzdálený `@import` i `url(https://…)` pro obrázky a písma zablokovaný; `note62:` a `data:` zdroje fungují. Exportovaný HTML soubor s vlastním CSS nese vlastní `<meta http-equiv=Content-Security-Policy>`, aby CSS nic nenačetlo ze sítě ani po otevření jinde (obrázky jen `data:` a přesné adresy vzdálených obrázků, které poznámka sama odkazuje). Limity zůstávají: `preview.css` do 512 KiB a `</style` je chyba (načtení tématu selže); CSS se do stránky vkládá jako text (`textContent`), takže z `<style>` nelze vystoupit. Nepřijatelné CSS (příliš velké, `</style`) náhled i export ignorují.
- **Úryvky CSS vaultu (#995):** malé změny náhledu bez celého tématu (např. „nadpisy H2 červeně“). Úryvek je soubor `.css` ve složce `.note62/snippets/` vaultu. Jde o vlastní vrstvu nad libovolným tématem, jen pro náhled a export (HTML, PDF, tisk); editor ani nativní rozhraní se nemění.
  - **Zapnutí:** Nastavení › Vzhled › „Úryvky CSS“ vypíše úryvky otevřeného vaultu (podle názvu souboru, bez ohledu na velikost písmen) a každý má přepínač (switch). **Nově nalezený úryvek je vypnutý**, dokud ho uživatel nezapne. Které úryvky jsou zapnuté, je nastavení vaultu na tomto Macu (`UserDefaults`, klíč `cssSnippets.enabled.<vaultID>`, jména souborů); do vaultu se nezapisuje a nesynchronizuje se. Tlačítko „Otevřít složku s úryvky“ složku vytvoří, když chybí, a ukáže ji ve Finderu; „Načíst znovu“ složku přečte znovu. Vault bez složky nemá žádné úryvky a nic se nevytvoří, dokud uživatel složku neotevře.
  - **Pořadí:** zapnuté úryvky se spojí v pořadí názvů souborů a jdou **za `preview.css` tématu** do téhož `<style id=n62-theme-css>` (jediné místo vložení, žádný druhý element; v exportu totéž za stylesheetem a pravidly pro tisk). Úryvek tak přebije téma i vestavěné CSS.
  - **Bezpečnost je stejná jako u CSS tématu:** Content-Security-Policy náhledu se nemění (nic se nenačte ze sítě ani se nespustí skript), export s úryvky nese vlastní `<meta http-equiv=Content-Security-Policy>` jako export s `preview.css`, CSS se vkládá jako text (`textContent`). Limity: soubor do 128 KiB, zapnuté úryvky dohromady do 256 KiB (úryvek, který se už nevejde, se nepoužije, ostatní platí dál), text s `</style` se odmítne, soubor, který není UTF-8, se odmítne. Symbolické odkazy (soubor i složka `snippets`), skryté soubory, složky a soubory jiné než `.css` se přeskočí (odkaz by mohl do exportu přenést soubor mimo vault). Odmítnutý zapnutý úryvek ukáže u přepínače krátký důvod a nepoužije se; vypnutý důvod neukazuje.
  - **Aktualizace:** přepnutí úryvku platí v otevřených náhledech hned. Změna souboru na disku se projeví do 2 s (složka se porovnává v intervalu, protože hlídač vaultu `.note62/` nehlásí), nebo hned po „Načíst znovu“; totéž platí pro přepínače změněné v jiném okně téhož vaultu.
  - **Synchronizace (#1009):** úryvky se synchronizují s vaultem na všech zázemích (WebDAV, S3, `note62d`, šifrovaný vault i šifrovaný přenos) jako druhá výjimka uvnitř `.note62/`. Přenáší se jen soubor `.css` přímo v `.note62/snippets/`; podsložky, soubory jiných přípon a zbytek `.note62/` zůstávají na zařízení. Které úryvky jsou zapnuté, se nesynchronizuje (nastavení zařízení). Soubor, který přesahuje limity výše (128 KiB, ne UTF-8) nebo je symbolický odkaz, se nenahrává a stažený se nepoužije (ohlásí se jako přeskočený). Konflikty, smazání a pojistky proti hromadnému mazání jsou jako u poznámek (úryvek se neslučuje, protože není Markdown: při změně na obou stranách zůstane místní verze a druhá se uloží jako kopie `… (konflikt …).css`), smazaný soubor jde z místního vaultu rovnou pryč (`.note62/` nemá koš), starší verze jsou v historii synchronizace. Změna úryvku sama synchronizaci nespustí, přenese se při dalším běhu.
- Třídy z frontmatteru `cssclasses` se v náhledu přidají na kořenový element (zatím není: náhled je nepřidává), takže úryvek může stylovat jen určité poznámky (např. finanční tabulky se zarovnanými čísly).
- Import `.note62theme` v aplikaci je hotový (#919, viz výše). Export tématu z aplikace zatím není (`ThemePackage.export` existuje v ThemeKitu, UI ho nevolá).

## Technika

- `ThemeKit` (nový balíček): načtení a validace `theme.json`, rozlišení odkazů a míchání barev, výstup pro AppKit/UIKit/SwiftUI (`Color`, `NSColor`, `UIColor`), pro editor (atributy textu) a pro náhled (CSS proměnné `--n62-*`).
- Změna tématu nebo volby se projeví okamžitě bez restartu: SwiftUI přes `@Environment`, editor přebarví viditelné atributy, náhled dostane nové CSS proměnné.
- Headless ([13](13-headless.md)) témata nepotřebuje. Pokud bude mít webové rozhraní pro čtení, použije CSS výstup tématu.
