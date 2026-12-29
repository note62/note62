# 20 – Plán vývoje

Jak vývoj Note62 probíhá v praxi: kdo co dělá, jak vypadá úkol, jak se z úkolu stane sloučený kód a co dělat při limitech. Co se vyvíjí a v jakém pořadí, je v [15 – Plán prací](15-plan-praci.md).

## Role

| Role | Kdo | Co dělá |
| --- | --- | --- |
| **Orchestrátor** | hlavní session v Orce (Claude, Opus), skill `agentic-dev:coordinator` | rozpadá fáze na issues, přiděluje je vývojářům, hlídá PR, CI a merge, aktualizuje plán |
| **Vývojáři** | Orca workery na modelu Sonnet, skill `agentic-dev:feature-worker`, **nejvýš 4 najednou** | dotáhnou jedno issue: kód, testy, dokumentace, PR schválený Codexem |
| **Pomocníci** | agenti `agentic-dev` na modelu Haiku | jednoduchý kód, testy podle zadání, hledání, build a testy, hlídání Codexu a CI |
| **První review** | agent `agentic-dev:reviewer` (Sonnet) | review diffu proti zadání před Codexem |
| **Review** | Codex (`chatgpt-codex-connector[bot]`) | review PR po schválení prvním review |
| **Vlastník produktu** | uživatel | rozhoduje otevřené otázky ([12](12-otevrene-otazky.md)), věci kolem Apple Developer účtu, placené služby, mění pravidla |

## Úkol (GitHub issue)

Každý kus práce je issue v milníku své fáze. Issue obsahuje:

- **Cíl** jednou větou.
- **Rozsah:** co se dělá a výslovně co ne.
- **Moduly a soubory**, kterých se smí dotknout (aby dva agenti nezasahovali do stejných míst).
- **Odkazy** do `docs/` (příslušné části návrhu).
- **Hotovo, když:** ověřitelná kritéria (testy, build, výstup příkazu).
- **Závislosti:** issues, které musí být sloučené dřív.
- Štítky: `phase-N`, oblast (`core`, `editor`, `preview`, `sync`, `tasks`, `lock`, `ios`, `infra`, `prototype`), velikost (`S` ≤ 1 den agenta, `M` 1–3 dny; větší se rozdělí).

## Průběh jednoho úkolu

```mermaid
flowchart LR
  I[Issue připravené] --> A[Vývojář v izolovaném worktree]
  A --> T[Build a testy lokálně]
  T --> R{První review}
  R -- vráceno --> A
  R -- schváleno --> P[PR: Closes #N]
  P --> C{Codex review}
  C -- připomínky, nejvýš 3 kola --> F[Oprava stejným vývojářem] --> C
  C -- 👍 nebo nic nenalezeno --> CI{CI}
  CI -- zelená --> M[Squash-merge, smazat větev]
  M --> N[Další issue]
```

1. Orchestrátor vybere issue, jehož závislosti jsou sloučené a které se nepřekrývá s rozpracovaným issue druhého vývojáře.
2. Vývojář pracuje v **izolovaném git worktree** na větvi `feat/<číslo>-<krátký-popis>` (prototypy `proto/…`, infrastruktura `infra/…`) z aktuálního `main`.
3. Před PR musí projít lokálně: build dotčených targetů, `swift test` dotčených balíčků, lint. Výstup přiloží do popisu PR.
4. První review (`agentic-dev:reviewer`): kontrola diffu proti zadání. Bez kritických a středních nálezů → PR. Jinak oprava a kontrola jen oprav, nejvýš 2 kola, pak vývojář eskaluje orchestrátorovi.
5. PR: název podle issue, popis (co a proč, jak ověřeno, co zůstává), `Closes #N`. Strop ~800 přidaných řádků; větší issue orchestrátor předem rozdělí.
6. Codex review vyžádá vývojář komentářem `@codex review` a hlídá ho `agentic-dev:codex-watcher` podle stavu k aktuálnímu commitu (👍, zpráva „nic nenašel“, nebo skrytý stav v souhrnném komentáři Codexu):
   - **Schváleno** → vývojář ohlásí hotovo, orchestrátor spustí CI.
   - **Připomínky** → opraví je stejný vývojář (má kontext), první review zkontroluje opravy, push, nové `@codex review`. Drobnosti uzavře první review, znovu na Codex se jde kvůli středním a kritickým. **Nejvýš 3 kola** s připomínkami, pak vývojář eskaluje (nové problémy, nebo regrese z oprav?) a rozhodne orchestrátor nebo uživatel.
   - Připomínka, se kterou nesouhlasíme → odpověď s odůvodněním u komentáře; když jde o rozhodnutí produktu, rozhodne uživatel.
7. Zelená CI je podmínkou sloučení. Na běh čeká `agentic-dev:ci-watcher` s limity (fronta 15 min, běh 75 min). Souběžně nejvýš 2 ruční CI běhy s macOS (jeden běh má jeden macOS job, GitHub Free pouští 5, jeden zůstává pro `main` a dva pro rychlou kompilaci PR; při více GitHub čekající macOS joby po 15 minutách ruší). Ruční běh (`workflow_dispatch`) na větvi PR testuje jen dotčené balíčky a ty, které na nich závisejí; plnou sadu vynutí vstup `full`.
   - **Quick macOS compile of a pull request** (jobs `Compile packages (macOS)` and `Compile apps (macOS)`): the compiler of the runner is older than the local one and refuses some code that builds locally, so every push to a pull request that changes Swift code of the apps or `Packages/`, `project.yml` or `ci.yml` is compiled there, without tests. They are not required checks. **Red:** the developer fixes it before the merge, the train would fail on the same error. **Cancelled** (no free Mac within 15 minutes, or a newer pull request took the place in the queue): do nothing, the full run of the train decides. Scripts that wait for a pull request watch `Linux (core)`, not the result of the whole run. The collecting pull requests of a train (`infra/merge-train-*`) skip them. Details are in [11](11-distribuce.md), "CI/CD".
8. Aktuální `main` se do větve domerguje (`git merge origin/main`, ne rebase) před prvním review a před každým kolem Codexu, pak znovu lokální build a testy. Po schválení Codexem už ne – každý push ruší schválení. Výjimka je konflikt s `main`: vývojář ho vyřeší; když řešení mění jen soubory, které PR jinak neměnil, stačí první review, když mění kód PR, jde znovu na Codex.

## Pravidla pro vývojáře

- Dělá jen to, co je v issue. Nápady navíc zapíše do popisu PR (sekce „Out of scope“), orchestrátor z nich případně udělá issue.
- Issue, popisy PR, commit zprávy a nová nebo podstatně přepsaná dokumentace jsou anglicky (viz [`AGENTS.md`](../AGENTS.md), sekce „Language“); stávající česká dokumentace se nepřekládá.
- Testy jsou součástí každé změny jádra. Žádné `TODO` bez odkazu na issue.
- Když změna mění chování popsané v `docs/`, upraví dokument ve stejném PR.
- Nemerguje, nemění pravidla repa, nepřidává závislosti mimo ty v návrhu ([11](11-distribuce.md)) bez zmínky v PR.
- Nezná-li odpověď (nejasné zadání, rozpor s návrhem), skončí a popíše otázku místo hádání.
- Xcode: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` (není potřeba `xcode-select`). Kontejnery přes Podman (kompatibilní s Docker příkazy).

## Paralelizace

- Nejvýš 4 vývojáři najednou (dokud uživatel neřekne jinak), každý ve vlastním worktree.
- Dvojice se volí tak, aby se nepřekrývaly v souborech: různé balíčky, nebo kód vs. infrastruktura/prototyp.
- Xcode projekt se generuje z `project.yml` (XcodeGen), `.xcodeproj` není v repu – odpadají konflikty v `project.pbxproj`.

## Limity

| Situace | Postup |
| --- | --- |
| Orchestrátor nebo vývojáři narazí na limit kreditů | počkat na obnovu a pokračovat tam, kde se skončilo (stav je v issues a PR) |
| Codex má vyčerpaný limit nebo hlásí chybu | hned říct uživateli; nečekat: pokračovat na dalších issues a PR nechat ve frontě; po obnově Codexu zkontrolovat všechny čekající PR |
| Codex nepotvrdí `@codex review` (👀) do 5 min | vyžádat znovu jednou; když ani pak nereaguje, říct uživateli |
| Codex potvrdí, ale výsledek nepřijde do 20 min | říct uživateli, PR nechat ve frontě |
| CI job čeká na runner déle než 15 min a žádný jiný náš běh nedrží runner | zrušit a spustit znovu jednou; podruhé říct uživateli |
| CI job běží déle než 75 min | zrušit a spustit znovu jednou; podruhé říct uživateli |
| Vývojář uvízne (stejná chyba 2×, 2 kola prvního review, 3 kola Codexu) | orchestrátor issue zmenší nebo rozdělí, případně se zeptá uživatele |

## Kdy se ptát uživatele

- Otevřené otázky z [12](12-otevrene-otazky.md), které blokují issue.
- Apple Developer účet: Team ID, podpisy, App Store Connect (jen iOS), App Group, kontejnery, TestFlight.
- Cokoli, co stojí peníze nebo je veřejné (placené služby, publikace, web).
- Změna návrhu, která jde proti tomu, co je v `docs/`.

## Backlog fáze 0

Pořadí je dané závislostmi, dvojice v jednom řádku mohou běžet souběžně.

| Krok | Vývojář 1 | Vývojář 2 |
| --- | --- | --- |
| 1 | **F0-1** Struktura repa: `project.yml` (XcodeGen) s targety Note62-macOS a Note62-iOS, prázdné balíčky v `Packages/`, build obou aplikací | **F0-2** Nástroje a pravidla: SwiftLint + swift-format, `.editorconfig`, `AGENTS.md` / `CLAUDE.md` pro vývojáře, šablona PR a issue |
| 2 | **F0-3** CI: GitHub Actions (macOS build + `swift test`, lint, Linux build balíčků jádra) | **F0-4** `Fixtures/SampleVault` (všechny prvky formátu 02, úkoly 07, přílohy) a `Tools/gen-vault` |
| 3 | **P1** Prototyp editoru (TextKit 2, zvýraznění, chipy, popover u `@`, Mac i iOS) | **P2** Prototyp náhledu (`Web/` bundle, WKWebView, `note62://`, markdown-it, mermaid, KaTeX, @plantuml/core) |
| 4 | **P3** Prototyp WebDAV (chování Nextcloud, Apache, nginx, `rclone` v kontejnerech) | **P5** Swift na Linuxu (GRDB + Hummingbird v kontejneru arm64, paměť a rychlost) |
| 5 | **P4** Sandbox a spuštění CLI agenta (Mac App Store se ruší, [11](11-distribuce.md)) | – |

Každý prototyp končí záznamem rozhodnutí v `docs/adr/`. Issues pro fázi 1 vzniknou, až budou rozhodnutí z P1 a P2.

## Stav a přehled

- Stav práce je v GitHubu: milníky fází, issues, PR. Orchestrátor po každém sloučení aktualizuje issue a vybírá další.
- Na konci fáze krátké shrnutí do popisu milníku: co je hotové, co se změnilo proti návrhu, co dál.
