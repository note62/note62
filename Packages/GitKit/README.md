# GitKit

Čtení stavu Git repozitáře vaultu, jen macOS a jen čtení (#592, část 2a). Bez UI. Na iOS se nestaví a nelinkuje.

- `GitStateReading`: větev nebo odpojený HEAD, stav souborů vaultu (změněný, nový, smazaný, konflikt) relativně k vaultu, historie souboru, obsah souboru ve verzi (HEAD nebo hash). Všechna volání jsou `async` a běží mimo volající vlákno.
- `GitRepositoryLocating`: najde repozitář vaultu, i nadřazený (vault jako podsložka repozitáře).
- Implementace `LibGit2Locator` / `LibGit2Repository` nad libgit2; typy knihovny z balíčku nevyvstávají, takže jde vyměnit.

libgit2 se nestahuje s balíčkem: `make libgit2` (`scripts/build-libgit2.sh`) ji přeloží do `Vendor/Clibgit2.xcframework` z pevné verze s ověřeným SHA-256, bez sítě (bez OpenSSL a SSH). Podrobnosti, licence a aktualizace: `docs/11-distribuce.md`.

```sh
make libgit2
swift test --package-path Packages/GitKit
```

Testy vytvářejí dočasné repozitáře přes libgit2 (`TestRepository`), systémový `git` nepoužívají.
