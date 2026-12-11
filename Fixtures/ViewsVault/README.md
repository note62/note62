# ViewsVault

Malý vault pro testy pohledů (`Packages/ViewsKit`, `docs/18-pohledy.md`). Obsah je vymyšlený. **Referenční datum** je čtvrtek **2026-12-10**, testy mají „dnes“ nastavit na tento den.

| Cesta | Co testuje |
| --- | --- |
| `Projects/*.md` | tabulka a kanban poznámek: `status`, `area`, `price`, `due`, `priority`, `tags`; chybějící a prázdné hodnoty; diakritika v názvu a hodnotě; komentář v YAML; seznam jako blok; text v uvozovkách |
| `Projects/Archiv/` | podsložka (zdroj s podsložkami i bez nich) |
| `Notes/Bez frontmatteru.md` | poznámka bez frontmatteru (úprava ho vytvoří) |
| `Notes/Pohledy.md` | bloky ` ```view ` včetně chybných a ukázky v delším plotu |
| `Tasks/Plan.md` | kanban úkolů podle stavu a tagů (`#k-udělání`, `#čeká`, `#hotovo`), kalendář: úkoly s časem a bez, opakovaný, bez termínu, blokové ID |
| `Daily/` | denní poznámky (tečka v kalendáři) |
