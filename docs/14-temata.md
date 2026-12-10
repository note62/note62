# 14 – Témata vzhledu

Téma neurčuje jen světlý nebo tmavý režim, ale celý vzhled aplikace: barvy rozhraní, editoru a náhledu, písma, velikosti a drobné úpravy, které jdou jednotlivě zapnout nebo vypnout.

## Co téma ovlivňuje

| Vrstva | Jak se aplikuje |
| --- | --- |
| **Rozhraní** (levý panel, lišta, karty, pravý panel) | nativní prvky: `tint` / `accentColor`, barva pozadí panelů (místo systémové průhlednosti volitelně plná tónovaná barva), styl výběru, tučné složky |
| **Editor** | barvy tokenů syntaxe, pozadí, kurzor, výběr, chipy (datum, tag, badge), písmo a velikost, výška řádku |
| **Náhled a export** | CSS proměnné vygenerované z tématu + volitelné vlastní CSS (jen pro náhled a export) |
| **Ikona aplikace** | volitelně alternativní ikona (iOS `setAlternateIconName`, macOS přes Dock tile – ověřit) |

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
  "fonts": { "ui": "system", "editor": "JetBrains Mono", "preview": "Inter" },
  "options": [
    { "id": "tintedChrome", "label": "Tónovaný rámec", "type": "toggle", "default": true },
    { "id": "chromeAmount", "label": "Síla tónování", "type": "slider", "min": 0, "max": 0.3, "default": 0.1 },
    { "id": "boldFolders", "label": "Tučné složky", "type": "toggle", "default": true },
    { "id": "dimFolders", "label": "Ztlumené složky", "type": "folders", "default": [] },
    { "id": "headingRule", "label": "Linka pod H1 a H2", "type": "toggle", "default": true }
  ]
}
```

- Tokeny mohou odkazovat na jiné tokeny (`"heading": "accent"`) a míchat barvy (`mix` v prostoru OKLCH, `alpha`). Odvozené barvy se tak samy přizpůsobí změně akcentu.
- Chybějící tokeny se doplní z výchozího tématu Note62, takže téma může měnit jen pár věcí.
- `options` vytvoří v Nastavení → Vzhled ovládací prvky (přepínač, posuvník, výběr barvy, výběr ze seznamu, výběr složek). Hodnoty se ukládají zvlášť od tématu, takže aktualizace tématu je nepřepíše.
- Schéma `theme.json` je verzované a validované. Neplatné téma se nenačte a aplikace řekne proč.

## Vestavěná témata (návrh)

| Téma | Popis |
| --- | --- |
| **Note62** | výchozí, podle loga (akcent `#1F6FEB`, tmavý `#3B82F6`) |
| **Papír** | teplé krémové pozadí, patkové písmo v náhledu, pro dlouhé čtení |
| **Vysoký kontrast** | pro přístupnost, automaticky při zapnutém „Zvýšit kontrast“ v systému |
| Komunitní palety | např. Nord, Gruvbox, Solarized, Catppuccin – jen pokud to licence palet dovolí (ověřit; většinou MIT) |

## Výběr a světlý / tmavý režim

- Téma se volí zvlášť pro světlý a tmavý režim (např. světlý Note62 a tmavý Papír), přepíná se podle systému. Nebo pevně jedno téma a jeden režim.
- Témata, která mají jen jeden vzhled (`"appearances": ["dark"]`), jdou vybrat jen pro daný režim.
- Volba tématu je **na zařízení** (Mac může mít jiné než iPhone). Návrh: volitelně „Použít stejné téma na všech zařízeních“ přes synchronizaci nastavení vaultu.
- Volitelně téma pro konkrétní vault (např. pracovní vault jiný akcent, aby se nepletly).
- Akcent jde přepsat bez úpravy tématu (výběr barvy v Nastavení → Vzhled).

## Vlastní témata a úpravy

- Uživatelská témata ve složce `.note62/themes/<id>/` ve vaultu (synchronizují se) nebo v `Application Support/Note62/Themes/` (jen zařízení).
- **Editor tématu v Nastavení:** „Duplikovat a upravit“ u kteréhokoli tématu, živý náhled na ukázkové poznámce (všechny prvky formátu), výběr barev s kontrolou kontrastu (WCAG AA, varování pod 4,5 : 1).
- **Vlastní CSS pro náhled** (`preview.css` v tématu nebo samostatné úryvky v `.note62/snippets/*.css`): jen pro náhled a export. Na nativní rozhraní nepůsobí.
- Třídy z frontmatteru `cssclasses` se v náhledu přidají na kořenový element, takže úryvek může stylovat jen určité poznámky (např. finanční tabulky se zarovnanými čísly).
- Export a import tématu jako `.note62theme` (zip složky), otevření souboru téma nainstaluje.

## Technika

- `ThemeKit` (nový balíček): načtení a validace `theme.json`, rozlišení odkazů a míchání barev, výstup pro AppKit/UIKit/SwiftUI (`Color`, `NSColor`, `UIColor`), pro editor (atributy textu) a pro náhled (CSS proměnné `--n62-*`).
- Změna tématu nebo volby se projeví okamžitě bez restartu: SwiftUI přes `@Environment`, editor přebarví viditelné atributy, náhled dostane nové CSS proměnné.
- Headless ([13](13-headless.md)) témata nepotřebuje. Pokud bude mít webové rozhraní pro čtení, použije CSS výstup tématu.
