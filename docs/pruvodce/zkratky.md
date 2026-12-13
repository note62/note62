# Klávesové zkratky (Mac)

Zdroj: nabídky `Apps/Note62-macOS/VaultActions.swift` (`Note62Commands`) a klávesy editoru `Packages/EditorKit/Sources/EditorKit/Logic/EditorKeyMap.swift`. Zkratky pro velikost textu se rozpoznávají podle kódu klávesy, takže fungují i na české klávesnici (`Packages/SharedUI/Sources/SharedUI/TextSizeShortcut.swift`).

## Nabídky

| Nabídka | Položka | Zkratka |
| --- | --- | --- |
| Note62 | „Nastavení…“ | ⌘, |
| Soubor | „Nová poznámka“ | ⌘N |
| Soubor | „Nové okno“ | ⇧⌘N |
| Soubor | „Nová karta“ | ⌘T |
| Soubor | „Otevřít vault…“ | ⇧⌘O |
| Soubor | „Rychlé otevření…“ | ⌘O |
| Soubor | „Hledat ve vaultu…“ | ⌘K |
| Soubor | „Paleta příkazů…“ | ⇧⌘P |
| Soubor | „Zavřít kartu“ (bez karet zavře okno) | ⌘W |
| Soubor | „Uložit“ | ⌘S |
| Soubor | „Archivovat“ (vybraná položka ve stromu, jinak otevřená poznámka) | ⌃⌘A |
| Soubor | „Přesunout do koše“ (vybraná položka ve stromu; v editoru bez zkratky) | ⌘⌫ ve stromu souborů |
| Soubor | „Zamknout vše“ | ⌘L |
| Soubor | „Tisk…“ | ⌘P |
| Zobrazení | „Editor / Náhled“ | ⌘E |
| Zobrazení | „Editor / Vedle sebe“ | ⇧⌘E |
| Zobrazení | „Zvětšit text“ / „Zmenšit text“ / „Výchozí velikost textu“ | ⌘+ / ⌘− / ⌘0 |
| Zobrazení | „Zobrazit postranní panel“ / „Skrýt postranní panel“ | ⌃⌘S |
| Zobrazení | „Zobrazit panel agenta“ / „Skrýt panel agenta“ (pravý panel) | ⇧⌘A |
| Zobrazení | „Zobrazit zpětné odkazy“ / „Skrýt zpětné odkazy“ | ⌥⌘B |
| Zobrazení | „Zobrazit osnovu“ / „Skrýt osnovu“ | ⌥⌘O |
| Přejít | „Dnes“ (denní poznámka) | ⌘D |
| Přejít | „Předchozí den“ / „Další den“ | ⌥⌘← / ⌥⌘→ |
| Přejít | „Zpět“ / „Vpřed“ | ⌘[ / ⌘] |
| Přejít | „Další karta“ / „Předchozí karta“ | ⌃Tab / ⌃⇧Tab |

Bez zkratky: „Nová poznámka ze šablony“, „Nový vault…“, „Konflikty synchronizace…“, „Koš…“, „Exportovat do HTML…“, „Exportovat do PDF…“, „Chránit heslem…“, „Odemknout vše…“, „Zkontrolovat aktualizace…“ (jen přímá verze). Položky nabídky Přejít pro denní poznámky zmizí, když je role Deník vypnutá.

## Editor

| Klávesa | Akce |
| --- | --- |
| ↩ | nový řádek, pokračuje seznam a úkol |
| Tab / ⇧Tab | odsadit / zrušit odsazení (v tabulce přechod mezi buňkami) |
| ⌥↑ / ⌥↓ | posunout řádek nahoru / dolů |
| ⌘↩ | přepnout úkol hotovo / otevřený |
| ⇧⌘. | úkol rozpracovaný |
| ⇧⌘- | úkol zrušený |
| ⌘B / ⌘I | tučně / kurzíva |
| ⇧⌘X | přeškrtnutí |
| ⇧⌘H | zvýraznění |
| ⇧⌘K | odkaz |
| ⌘/ | komentář `%% %%` |
| ⌘1 … ⌘6 | nadpis úrovně 1–6 |
| ⌘-klik na odkaz | otevřít odkaz |

Psaní `[[`, `#`, `@`, `/` a `every ` otevře našeptávání (viz [průvodce](mac.md#editor)). Ve výběru data: šipky den a týden, PgUp/PgDn měsíc, Tab čas, Enter vloží, Esc zavře.

## Postranní panel a seznamy

| Klávesa | Akce |
| --- | --- |
| ↑ / ↓ | výběr ve stromu |
| → / ← | rozbalit / sbalit složku |
| ⌘⌫ | přesunout vybranou poznámku nebo složku do koše |
| ⌃⌘A | archivovat vybranou poznámku nebo složku |
| ⌘Z | vrátit poslední přesun do koše, přejmenování nebo přesun |
| ⌘-klik | otevřít v nové kartě |
| ↩ v rychlém otevření a hledání | otevřít (⌘↩ v nové kartě) |
| Esc | zavřít paletu, hledání nebo dialog |
