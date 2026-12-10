# 20 – Plán vývoje

Jak vývoj Note62 probíhá v praxi: kdo co dělá, jak vypadá úkol, jak se z úkolu stane sloučený kód a co dělat při limitech. Co se vyvíjí a v jakém pořadí, je v [15 – Plán prací](15-plan-praci.md).

## Role

| Role | Kdo | Co dělá |
| --- | --- | --- |
| **Orchestrátor** | hlavní agent (Claude) | rozpadá fáze na issues, přiděluje je vývojářům, hlídá PR, opravy po review, merge, aktualizuje plán |
| **Vývojáři** | subagenti na modelu Sonnet, **nejvýš 2 najednou** | implementují jedno issue: kód, testy, dokumentace, PR |
| **Review** | Codex (`chatgpt-codex-connector[bot]`) | automatické review každého PR a každého pushe |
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
  T --> P[PR: Closes #N]
  P --> C{Codex review}
  C -- připomínky --> F[Oprava stejným vývojářem] --> C
  C -- 👍 nebo nic nenalezeno --> M[Squash-merge, smazat větev]
  M --> N[Další issue]
```

1. Orchestrátor vybere issue, jehož závislosti jsou sloučené a které se nepřekrývá s rozpracovaným issue druhého vývojáře.
2. Vývojář pracuje v **izolovaném git worktree** na větvi `feat/<číslo>-<krátký-popis>` (prototypy `proto/…`, infrastruktura `infra/…`) z aktuálního `main`.
3. Před PR musí projít lokálně: build dotčených targetů, `swift test` dotčených balíčků, lint. Výstup přiloží do popisu PR.
4. PR: název podle issue, popis (co a proč, jak ověřeno, co zůstává), `Closes #N`.
5. Codex review:
   - **👍 nebo zpráva, že nic nenašel** → orchestrátor PR squash-merguje a smaže větev.
   - **Připomínky** → opraví je stejný vývojář (má kontext), pushne do stejné větve, odpoví u komentáře, review běží znovu.
   - Připomínka, se kterou nesouhlasíme → odpověď s odůvodněním u komentáře; když jde o rozhodnutí produktu, rozhodne uživatel.
6. Po sloučení: případný rebase rozpracované větve druhého vývojáře na nový `main`.
7. Jakmile existuje CI, je zelená CI podmínkou sloučení.

## Pravidla pro vývojáře

- Dělá jen to, co je v issue. Nápady navíc zapíše do popisu PR („Mimo rozsah“), orchestrátor z nich případně udělá issue.
- Testy jsou součástí každé změny jádra. Žádné `TODO` bez odkazu na issue.
- Když změna mění chování popsané v `docs/`, upraví dokument ve stejném PR.
- Nemerguje, nemění pravidla repa, nepřidává závislosti mimo ty v návrhu ([11](11-distribuce.md)) bez zmínky v PR.
- Nezná-li odpověď (nejasné zadání, rozpor s návrhem), skončí a popíše otázku místo hádání.
- Xcode: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` (není potřeba `xcode-select`). Kontejnery přes Podman (kompatibilní s Docker příkazy).

## Paralelizace

- Nejvýš 2 vývojáři najednou (dokud uživatel neřekne jinak).
- Dvojice se volí tak, aby se nepřekrývaly v souborech: různé balíčky, nebo kód vs. infrastruktura/prototyp.
- Xcode projekt se generuje z `project.yml` (XcodeGen), `.xcodeproj` není v repu – odpadají konflikty v `project.pbxproj`.

## Limity

| Situace | Postup |
| --- | --- |
| Orchestrátor nebo vývojáři narazí na limit kreditů | počkat na obnovu a pokračovat tam, kde se skončilo (stav je v issues a PR) |
| Codex má vyčerpaný limit | nečekat: pokračovat na dalších issues a PR nechat ve frontě; po obnově Codexu zkontrolovat všechny čekající PR |
| Codex review nepřijde do 1 h po pushi (bez limitu) | vyžádat komentářem `@codex review` |
| Vývojář uvízne (opakovaně neprojde build/test) | orchestrátor issue zmenší nebo rozdělí, případně se zeptá uživatele |

## Kdy se ptát uživatele

- Otevřené otázky z [12](12-otevrene-otazky.md), které blokují issue.
- Apple Developer účet: Team ID, podpisy, App Store Connect, App Group, kontejnery, TestFlight.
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
| 5 | **P4** Sandbox Mac App Store a spuštění CLI agenta | – |

Každý prototyp končí záznamem rozhodnutí v `docs/adr/`. Issues pro fázi 1 vzniknou, až budou rozhodnutí z P1 a P2.

## Stav a přehled

- Stav práce je v GitHubu: milníky fází, issues, PR. Orchestrátor po každém sloučení aktualizuje issue a vybírá další.
- Na konci fáze krátké shrnutí do popisu milníku: co je hotové, co se změnilo proti návrhu, co dál.
