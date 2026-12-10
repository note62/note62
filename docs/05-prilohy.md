# 05 – Přílohy

## Umístění a název

- Každá složka s poznámkami má vlastní podsložku `attachments/`. Nová příloha jde do `attachments/` vedle poznámky, do které se vkládá.
- Název je v celém vaultu unikátní: `<základ>-YYYY-MM-DD-HHMM.<přípona>`, např. `Ararat-2026-12-10-1530.jpg`.
  - Základ je původní název souboru bez přípony. U obrázku ze schránky nebo z fotoaparátu je to název poznámky.
  - Z názvu se odstraní znaky, které vadí v odkazech nebo na jiných systémech (`[]#^|\/:*?"<>`).
  - Pokud by název kolidoval (dvě přílohy ve stejné minutě), přidá se `-2`, `-3`.
- Protože jsou názvy unikátní, odkaz `![[Ararat-2026-12-10-1530.jpg]]` funguje bez cesty. Rozlišení podle názvu přes index najde přílohu kdekoli ve vaultu, takže i ručně přesunutá příloha dál funguje.

## Přesun poznámky

- Přesune-li se poznámka do jiné složky, přílohy, na které odkazuje **jen ona**, se přesunou do `attachments/` cílové složky.
- Přílohy, na které odkazují i jiné poznámky, zůstanou na místě. Odkazy fungují dál, protože jsou podle názvu.
- Smazání poznámky nabídne smazat i přílohy, na které nikdo jiný neodkazuje (do koše systému / koše vaultu, viz [06](06-sync.md)).

## Vkládání

| Zdroj | Výsledek |
| --- | --- |
| Schránka (obrázek) | PNG, nebo HEIC → JPEG (nastavení: zachovat HEIC / převést) |
| Přetažení souboru | kopie souboru, originál zůstane |
| iOS fotoaparát / Fotky | `PHPickerViewController`, JPEG, volitelně zmenšení na max. 2560 px |
| Skenování dokumentu (iOS) | `VNDocumentCameraViewController` → PDF |
| Share extension | viz [10](10-integrace.md) |

- Volba „Odstranit EXIF polohu“ ve výchozím stavu zapnutá (fotky ve vaultu se synchronizují a sdílí).

## Zobrazení

- Obrázky včetně SVG v náhledu inline. SVG přes `<img>`, aby se nespouštěly skripty uvnitř SVG.
- Klik na obrázek v náhledu ho otevře přes celé okno (Quick Look na Macu, `QLPreviewController` na iOS).
- PDF: v náhledu první stránka nebo stránka z `#page=N` jako obrázek. Klik otevře plný prohlížeč `PDFView` (PDFKit) v kartě s hledáním a miniaturami.
- Ostatní soubory (zip, docx …) jako karta s ikonou, názvem a velikostí, klik otevře Quick Look.

## Správa příloh

- Příkaz „Nepoužité přílohy“: seznam příloh, na které neodkazuje žádná poznámka, s možností smazat.
- V levém panelu jsou složky `attachments/` ve výchozím stavu skryté (nastavení: zobrazit).
- Velké soubory: varování nad 50 MB (synchronizace na mobilních datech). Limity služeb viz [06](06-sync.md).
