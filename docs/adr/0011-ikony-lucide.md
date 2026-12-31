# ADR 0011: Ikony jen z Lucide

- Stav: přijato (rozhodnutí vlastníka, issue #504)
- Datum: 2026-12-14

## Kontext

Aplikace dnes kreslí ikony SF Symbols (`Image(systemName:)`, `Label(…, systemImage:)`), rozeseté po pohledech na Macu i na iOS. Vlastník chce jednotný vzhled ikon v celé aplikaci a nezávislost na sadě, kterou určuje systém. Aplikace se bude prodávat, takže licence ikon musí dovolit komerční použití.

## Rozhodnutí

1. **Všechny ikony v aplikaci jsou z [Lucide](https://lucide.dev).** Jiné sady ikon (SF Symbols, Material, Font Awesome, ručně kreslené ikony…) se v aplikaci nepoužívají, ani pro jedno místo. Kde Lucide přesnou ikonu nemá, vybere se nejbližší ikona z Lucide; vlastní ikona se nekreslí. Jediná povolená úprava je vyplněná varianta ikony Lucide (stejné tvary s výplní), protože Lucide výplně nemá.
2. **Výjimky** jsou jen věci, které kreslí systém a aplikace je neovlivní (systémové menu a dialogy, ikony souborů z Finderu), a značka Note62 (logo a ikona aplikace v [`Brand/`](../../Brand/)). K značce patří i **ikona v horní liště macOS** (menubar, #718): zaoblený čtverec s kulatou dírou, tvar ikony aplikace. Je to znak aplikace, ne ikona rozhraní, a musí být šablonový obrázek (`isTemplate`), aby ho systém obarvil podle lišty; Lucide takový znak nemá. Kreslí se vektorově v kódu (`MenuBarIcon`). Uživatel může místo kruhu zvolit srdce nebo číslice 62 (křivky ze slovní značky loga) a místo čtverce samotný motiv (#927); i to jsou varianty značky, ne ikony rozhraní. Všechny ostatní ikony kolem ní (okno plochy, menu, Nastavení) jsou dál jen přes `AppIcon`.
3. **Jedno místo:** ikony se berou jen přes výčet `AppIcon` v balíčku `IconKit` (re-exportuje ho `SharedUI`). Pohled nikdy nepíše název souboru ikony ani název SF Symbolu. Test hlídá, že v `Apps/` a `Packages/` žádné `systemName:` ani `systemImage:` mimo výčet není.
4. **Přibalení:** použité SVG z jedné pevné verze Lucide jsou vektorové assety v repu. Verze a zdroj jsou zapsané u nich. Za běhu ani při buildu se nic nestahuje.
5. **Licence:** Lucide je pod ISC, část ikon pochází z Feather (MIT). Obě dovolují komerční použití a vyžadují přibalit copyright a text licence. Texty jsou v souboru licencí třetích stran v repu a aplikace je zobrazuje (Mac v okně O aplikaci, iOS v Nastavení).
6. **Konkrétní volby vlastníka:** úkoly `list-todo`, agent `bot`, přidání `square-plus` (místo `plus`, bez dalšího rámečku).

7. **Thickness of the lines** (2026-12-31, #1656): a theme may choose between thin, standard and bold lines of all icons at once. The shapes stay those of Lucide and `AppIcon` stays the only way to an icon. The other thicknesses are drawn from the bundled SVG files; further sets of images were refused, because the compiled catalog would grow from 0.45 MB to 1.35 MB in the iOS app and in each of its extensions.

## Důsledky

- Nová ikona znamená nový případ výčtu a nové SVG z Lucide ve stejné verzi. Přechod na novější verzi Lucide převezme všechny ikony najednou.
- Převod stávajících ikon je issue #504. Do jeho sloučení v kódu SF Symbols zůstávají, nové ikony už ale vznikají jen podle tohoto ADR.
