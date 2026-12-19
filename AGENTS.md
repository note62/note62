# Pokyny pro vývojáře (lidi i agenty)

Note62 je nativní Markdown aplikace na poznámky pro macOS a iOS. Návrh je v `docs/` (začni v `docs/README.md`), plán vývoje a role v `docs/20-plan-vyvoje.md`.

## Jazyk

- Kód, identifikátory, názvy souborů a komentáře v kódu: **anglicky**.
- Dokumentace v `docs/`, popisy issue a PR, commit zprávy: **česky**.
- Texty uživatelského rozhraní jdou přes lokalizaci, ne natvrdo do kódu.

## Struktura repa

Podrobně v `docs/01-architektura.md`.

- `Apps/` – aplikace `Note62-macOS`, `Note62-iOS` a rozšíření.
- `Packages/` – Swift balíčky (`VaultKit`, `MarkdownKit`, `IndexKit`, `EditorKit`, `PreviewKit`, `SyncKit`, `TasksKit`, `AgentKit`, `ThemeKit`, `SharedUI`). Závislosti vedou jen dolů.
- `project.yml` – definice Xcode projektu pro XcodeGen. `.xcodeproj` se necommituje.
- `docs/` – návrh a rozhodnutí (`docs/adr/`).

## Build a testy

Xcode se vybírá proměnnou prostředí (`xcode-select` ukazuje na Command Line Tools, nepřepínej ho):

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
```

Přes `Makefile`:

- `make generate` – vygeneruje Xcode projekt z `project.yml`.
- `make build-macos`, `make build-ios` – build aplikací.
- `make test` – testy balíčků.

Build je ve výchozím stavu nepodepsaný. Podepsaný build: zkopíruj `Config/Local.xcconfig.example` do `Config/Local.xcconfig` (necommituje se), doplň vlastní `DEVELOPMENT_TEAM` a spusť `make build-macos SIGNING=`. Team ID nikdy necommituj, repo je veřejné (viz `docs/11-distribuce.md`).

Dotčený balíček jde testovat i přímo: `swift test --package-path Packages/<Balíček>`.

Lint a formát (`brew install swiftlint swift-format`):

```sh
swiftlint lint
swift-format lint -r Apps Packages
```

Před PR musí projít build dotčených targetů, testy dotčených balíčků a lint. Výstup přilož do popisu PR.

## Pravidla pro vývojáře

- Dělej jen to, co je v issue. Nápady navíc zapiš do popisu PR (sekce „Mimo rozsah“).
- Dotýkej se jen souborů uvedených v issue.
- Testy jsou součástí každé změny jádra. Žádné `TODO` bez odkazu na issue.
- Testy si dočasné `UserDefaults` berou jen z `TestDefaults` (SharedUI testy); jsou v paměti, takže po nich není co uklízet (`cleanup()` hodnoty jen zapomene). Vlastní `UserDefaults(suiteName:)` v testech hlídá `scripts/check-test-defaults.sh`.
- Když změna mění chování popsané v `docs/`, uprav dokument ve stejném PR.
- Nepřidávej závislosti mimo ty v návrhu (`docs/11-distribuce.md`) bez zmínky v PR. Neměň pravidla repa.
- Nevíš-li (nejasné zadání, rozpor s návrhem), skonči a popiš otázku místo hádání.
- Kontejnery přes Podman (příkazy kompatibilní s Dockerem).
- Ovládací prvky (tlačítka, nabídky, přepínače, menu, odkazy) jen podle pravidel v `docs/09-gui.md`, sekce „Ovládací prvky“; žádné vlastní styly ani odkazy místo tlačítek.
- Ikony jen z Lucide přes výčet `AppIcon` (`IconKit`), žádné SF Symbols ani jiné sady (viz `docs/adr/0011-ikony-lucide.md`).

## Větve a PR

- Nikdy necommituj přímo do `main`. Pracuj v izolovaném git worktree na větvi z aktuálního `origin/main`.
- Před prvním review a před každým kolem Codexu domerguj `origin/main` (merge, ne rebase) a znovu ověř build a testy. Po schválení Codexem jen při konfliktu (viz `docs/20-plan-vyvoje.md`).
- Název větve: `feat/<číslo-issue>-<popis>`, `infra/<číslo-issue>-<popis>`, `proto/<číslo-issue>-<popis>`.
- Malé commity s českou zprávou v oznamovacím způsobu.
- PR: název podle issue, popis podle šablony (`.github/pull_request_template.md`): co a proč, jak ověřeno, mimo rozsah, `Closes #N`.

## Review a merge

- Před otevřením PR projde změna prvním review (agent `agentic-dev:reviewer`). Codex dostane PR až po jeho schválení.
- Codex review se vyžádá komentářem `@codex review` a hlídá ho agent `agentic-dev:codex-watcher` (limity níže). Připomínky oprav pushem do stejné větve a odpověz u komentáře. S připomínkou, se kterou nesouhlasíš, polemizuj odůvodněním u komentáře.
- **Vývojář nemerguje.** Squash-merge a smazání větve dělá orchestrátor po schválení Codexem a zelené CI.

## Agentic dev

Vývoj řídí plugin [`agentic-dev`](https://github.com/jvaclavovic/agentic-dev): orchestrátor postupuje podle skillu `agentic-dev:coordinator`, vývojáři podle `agentic-dev:feature-worker`. Postup a role jsou v `docs/20-plan-vyvoje.md`. Hodnoty pro tento projekt:

| Nastavení | Hodnota |
| --- | --- |
| Build | `make generate`, pak `make build-macos` / `make build-ios` (jen dotčené targety) |
| Testy | `swift test --package-path Packages/<Balíček>` pro dotčené balíčky; vše `make test` |
| Lint | `swiftlint lint` a `swift-format lint -r Apps Packages` |
| Časový limit lokálně | build 20 min, testy jednoho balíčku 15 min, lint 5 min |
| CI workflow | `CI` (`.github/workflows/ci.yml`) |
| Souběžní vývojáři | nejvýš 4 |
| Souběžné CI běhy s macOS | nejvýš 3 – jeden běh má jeden macOS job, GitHub Free pouští nejvýš 5 souběžných macOS jobů, jeden zůstává pro CI na `main` a při čtyřech souběžných bězích GitHub čekající macOS joby po 15 minutách ruší. PR CI se spouští samo při pushi, limit hlídá jen ruční běhy |
| Strop velikosti PR | ~800 přidaných řádků, větší issue se rozdělí |
| První review | nejvýš 2 kola oprav |
| Codex | potvrzení do 5 min, výsledek do 20 min, nejvýš 3 kola s nálezy |
| CI | fronta 15 min, běh 75 min (macOS job má `timeout-minutes: 60`) |
