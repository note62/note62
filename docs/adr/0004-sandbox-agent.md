# ADR 0004 – Sandbox Mac App Store a spuštění CLI agenta (výsledek prototypu P4)

Stav: návrh k potvrzení. Issue #12, kód a zprávy z běhu v `Prototypes/Sandbox/`.

**Poznámka o změně (18. 12. 2026, #739):** Mac App Store se ruší. Mac se distribuuje jen přímo (Developer ID, Sparkle), App Store zůstává jen pro iOS, zdarma. Části tohoto ADR o Mac App Store verzi (`NSUserUnixTask`, review, dva podpisy pomocníků) tím odpadají a zůstávají zde jen jako historie zkoušek. Přímá verze (první část „Co se zkoušelo“) platí beze změny.

Poznámka o aktuálním stavu (#335): předvolba agenta Claude Code v kódu spouští `claude-agent-acp` (`ACPAgentProcess.swift`), ne `claude-code-acp`; nastavení zmiňuje obě jména. Doporučená cesta přes `NSUserUnixTask` (varianta Mac App Store) není implementovaná: sandboxovaný build lokální agenty nespustí, ACP funguje v přímé verzi `Note62-macOS-Direct` ([08](../08-agent.md)).

## Kontext

`docs/08-agent.md` počítá s tím, že Mac přímá verze spouští CLI agenty (Claude Code, Codex, Gemini CLI, Copilot CLI) přes `Process` a mluví s nimi ACP přes stdio. U Mac App Store verze je to otevřená otázka (`docs/08`, `docs/11`): App Sandbox je povinný, takže bylo třeba zjistit, zda sandboxovaná aplikace smí spustit CLI agenta z `PATH` uživatele, jestli má agent přístup do vaultu, do domova a na síť a co se stane s binárkou uvnitř bundlu.

## Co se zkoušelo

Samostatná aplikace `SandboxProbe` ve třech variantách (viz `Prototypes/Sandbox/README.md`):

- **sandbox** – entitlements `app-sandbox`, `files.user-selected.read-write`, `files.bookmarks.app-scope`, `network.client`,
- **sandbox-tempexc** – totéž plus `temporary-exception.files.absolute-path.read-only` (`/opt/homebrew/`) a `home-relative-path.read-only` (`/.local/`),
- **nosandbox** – bez entitlements (jako přímá verze).

Jako „agent“ slouží vlastní falešný agent (Swift binárka a Node skript, řádkový JSON-RPC přes stdio, na požadavek `probe` zkusí číst/zapisovat do vaultu a domova a připojit se na síť). Skutečné binárky z PATH se spouštěly jen s `--version` (`~/.local/bin/claude`, `/opt/homebrew/bin/node`, `/opt/homebrew/bin/gh`); žádný skutečný agent se přes ACP neprovozoval.

Prostředí: macOS 27.2 (arm64), Xcode 27.2, vše podepsáno ad hoc (`codesign --sign -`). **Chybí Apple Developer Team ID**, takže nic z toho neprošlo skutečným podpisem, notarizací ani kontrolou App Store review (viz „Co zůstává neověřené“). Zamítnutí sandboxu jsou z `log show --predicate 'sender == "Sandbox"'`.

## Zjištění

Všechny řádky tabulky jsou naměřené, pokud není uvedeno jinak. „Dítě“ je proces spuštěný aplikací.

### Spuštění binárky

| Scénář (varianta sandbox) | Výsledek | Chyba |
| --- | --- | --- |
| `Process` → `/opt/homebrew/bin/node`, `~/.local/bin/claude`, `/opt/homebrew/bin/gh` | **nejde** | Foundation: `NSCocoaErrorDomain 4`, „The file “node” doesn’t exist.“ (zavádějící). `posix_spawn`: `errno=1 (Operation not permitted)`; `access(X_OK)` selže s EPERM, `stat` projde. Log: `Sandbox: SandboxProbe(pid) deny(1) process-exec* /opt/homebrew/Cellar/node/…/bin/node` a `…/.local/share/claude/versions/2.1.339` |
| Skript s `#!/usr/bin/env node` (i s PATH rozšířeným o Homebrew a `~/.local/bin`) | **nejde** | `env: node: Operation not permitted`, exit 126; log: `env(pid) deny(1) process-exec* …/node` |
| Vlastní binárka mimo bundle, bez entitlements | **nejde** | `posix_spawn` EPERM, `deny(1) process-exec*` |
| Vlastní binárka mimo bundle podepsaná `app-sandbox`+`inherit` | **nejde** | totéž – `inherit` vnější binárku neodblokuje |
| Skutečný `claude` zkopírovaný mimo bundle a přepodepsaný ad hoc s `inherit` | **nejde** | totéž |
| Binárka zkopírovaná do kontejneru (`Application Support`) | **nejde** | totéž (`deny(1) process-exec*` na cestu v kontejneru) |
| Systémové nástroje (`/usr/bin/env`, `/bin/ls`, `/bin/zsh`, `/usr/bin/curl`, `/usr/bin/true`) | jde | – |
| Pomocník v `Contents/Helpers/` podepsaný `app-sandbox`+`inherit` | **jde**, stdio JSON-RPC obousměrně, exit 0 | – |
| Pomocník v `Contents/Helpers/` bez entitlements | **jde**, běží ve sandboxu aplikace (`APP_SANDBOX_CONTAINER_ID` nastaveno) | – |
| Pomocník v `Contents/Helpers/` s `app-sandbox` **bez** `inherit` | spadne hned po startu, signál 5 (SIGTRAP), na stderr nic | pád v `_libsecinit_appsandbox` (z `.ips` reportu) – dítě sandboxované aplikace si nemůže založit vlastní kontejner |

### Dítě, které sandbox zdědilo (pomocník v bundlu)

| Přístup | Rodič | Dítě |
| --- | --- | --- |
| Vault přes security-scoped bookmark: výpis, čtení, zápis | ano | **ano** (zdědí rozšíření, které rodič drží v době spuštění) |
| Vault, když rodič před spuštěním dítěte zavolal `stopAccessingSecurityScopedResource` | – | **ne**: `opendir`/`open` EPERM, log `deny(1) file-read-data <vault>`, `deny(1) file-write-create <vault>/…` |
| Domovská složka (výpis, čtení `~/.gitconfig`, zápis) | ne | **ne**: EPERM, log `deny(1) file-read-data /Users/…`, `deny(1) file-write-create /Users/…/n62-…tmp` |
| `$HOME` | kontejner | kontejner (`~/Library/Containers/<bundle id>/Data`) |
| DNS (`getaddrinfo`) a TCP connect na IP (s `network.client`) | ano | ano; `/usr/bin/curl https://example.com` → HTTP 200 |
| Bookmark vytvořený v jednom spuštění aplikace a použitý v dalším | ano | – |

Zamítnutí `system-info net.link.addr` v logu je šum, síť funguje.

### PATH a login shell

- Aplikace spuštěná přes `open` z terminálu dostane `PATH` terminálu, takže test „PATH jako po spuštění z Finderu/Docku“ se musel nastavit ručně (`/usr/bin:/bin:/usr/sbin:/sbin`). Po něm: `env node` → `env: node: No such file or directory`.
- `zsh -l -c` ve sandboxu **PATH nerozšíří**: `HOME` je kontejner a log ukazuje `deny(1) file-read-data /private/etc/zprofile`, `/private/etc/zshrc`, `~/.zprofile`. Návrh z `docs/08` („PATH se načte z login shellu“) ve sandboxu nefunguje.
- Ani s kompletním PATH to nepomáhá: přístup je zakázán `process-exec*` (viz výše), ne chybějící PATH.

### Cesty, které fungují

| Cesta | Výsledek |
| --- | --- |
| **`NSUserUnixTask`** + obalový skript v `~/Library/Application Scripts/<bundle id>/` (varianta sandbox) | **Jde.** Aplikace skript sama zapsala (`chmod 755`) do složky, ke které dostala přístup od uživatele (v testu otevření složky přes LaunchServices, viz neověřené). Skript (`#!/bin/zsh -l` + `exec "$@"`) spustil falešného agenta mimo bundle i Node agenta přes `env node`; JSON-RPC přes stdio obousměrně (stdin/stdout/stderr jako `Pipe`). Spuštěný proces **není sandboxovaný** (`sandboxed: no`, skutečný `$HOME`): čte domov, zapisuje do vaultu i bez bookmarku, má síť. Login shell najde `node`, `claude`, `gh`, `claude --version` → `2.1.339 (Claude Code)`. |
| `temporary-exception.files.*.read-only` (varianta sandbox-tempexc) | `Process` spustí `/opt/homebrew/bin/node`, `claude`, `gh` (vše exit 0), `env claude` a Node agent přes `env node` také. Dítě je ale sandboxované: vault přes bookmark ano, síť ano, domov (`EPERM … scandir '/Users/…'`) ne, takže skutečný agent nepřečte svou konfiguraci (`~/.claude` apod.; **nezkoušeno na skutečném agentu, odvozeno**). Vlastní binárka mimo pokryté cesty dál EPERM. |

### Varianta bez sandboxu (přímá verze)

Vše funguje: `Process` spustí binárky z `/opt/homebrew/bin`, `~/.local/bin`, `env node`, login shell dá PATH uživatele, agent čte domov i vault a má síť. Pozor na jednu věc: pomocník podepsaný s `com.apple.security.inherit` **spadne** (signál 5), když ho spustí nesandboxovaný rodič (naměřeno u pomocníků v bundlu i mimo něj). Pomocníky pro přímou verzi proto nesmí mít `inherit`; podepisují se jinak než pro App Store.

## Rozhodnutí / doporučení

**Přímá verze (Developer ID, bez sandboxu).** Zůstává návrh z `docs/08`: `Process` s cestou k agentovi z nastavení, PATH z login shellu uživatele. Pomocné binárky v bundlu podepisovat bez `app-sandbox`/`inherit`.

**Mac App Store verze.**

1. **Základ:** přímá API modelů a vzdálený ACP agent (`note62-bridge`), tedy jako iOS. To je jediná cesta, která nevyžaduje nic mimo sandbox.
2. **Lokální CLI agent jako volitelná funkce přes `NSUserUnixTask`.** Uživatel v nastavení klikne „Povolit lokální agenty“, aplikace ho přes `NSOpenPanel` nasměruje na `~/Library/Application Scripts/<bundle id>/`, zapíše tam obalový skript a přes `NSUserUnixTask` ho spouští s cestou k agentovi jako argumentem. Technicky ověřeno (stdio, domov, síť, PATH z login shellu). Cena: agent běží **mimo sandbox** s plnými právy uživatele (u přímé verze je to stejné a `docs/08` to už uvádí), aplikace sama neuhlídá, co agent dělá. Zda tuto funkci App Store review přijme, je neověřené, proto ji nebrat jako jistou. Pokud ji Apple zamítne, zůstává bod 1.
3. **Nedoporučuji** přibalovat skutečné agenty do bundlu (`claude` má ~300 MB, Homebrew `node` je jen 33KB spouštěč nad knihovnami v Cellaru, každý agent by se přepodepisoval naším podpisem a aktualizoval s aplikací). A i pak by dítě ve sandboxu nemělo přístup k domovu, tedy k přihlášení a konfiguraci agenta.
4. **Nedoporučuji** `temporary-exception` entitlements: technicky pomáhají (viz tabulka), ale agent zůstává ve sandboxu bez přístupu k domovu a recenze takové výjimky bez zdůvodnění zpravidla neschvaluje (**neověřeno, bez Team ID jsem nic nepodával**).

**Přístup k vaultu.** Vault a příznak „agent smí číst vault“ řešit přes security-scoped bookmark s `files.bookmarks.app-scope`. Dítě spuštěné v bundlu zdědí přístup jen k tomu, co rodič drží v době spuštění: aplikace musí mít `startAccessingSecurityScopedResource` zahájeno před spuštěním agenta a nesmí ho ukončit, dokud agent běží (druhé neověřeno). Agent spuštěný přes `NSUserUnixTask` bookmark nepotřebuje, ale ani se jím nedá omezit.

**MCP server Note62 pro agenta.** Kdyby pomocný binár pro MCP (`docs/08`) byl v bundlu s `inherit`, nesandboxovaný agent z `NSUserUnixTask` by ho nemohl spustit (viz pád `inherit` pod nesandboxovaným rodičem). V App Store verzi je proto nutné MCP podat jinak, např. lokálním HTTP nebo unix socketem v aplikaci (**neověřeno**).

## Rizika

1. **App Store review.** Funkce „lokální agent“ přes `NSUserUnixTask` není schválena ničím, co bychom mohli doložit. Ve fázi 1 počítat s tím, že ji Apple může odmítnout; produkt bez ní má být použitelný.
2. **Instalace obalového skriptu** je pro uživatele krok navíc (panel pro složku v `~/Library`, která je skrytá).
3. **Agent mimo sandbox** má plný přístup k disku uživatele; sandbox Mac App Store verze to u této funkce neomezuje. Aplikace to musí říct v nastavení.
4. **Životní cyklus úlohy** (ukončení agenta při zavření panelu, zabití zaseknutého agenta, předání proměnných prostředí a pracovního adresáře přes `NSUserUnixTask`) jsem neověřoval. Podle dokumentace `NSUserUnixTask` nemá metodu pro zabití procesu (**neověřeno**); počítat s ukončením přes uzavření stdin.
5. **Verze macOS.** Zkoušeno jen na macOS 27.2; chování pro macOS 15 (minimální cíl) neověřeno.
6. **Dva podpisy pomocníků** (App Store s `inherit`, přímá verze bez) komplikují build; v `project.yml` to znamená oddělené targety s oddělenými entitlements, jak už `docs/11` předpokládá.

## Co zůstává neověřené

- Skutečný Apple Developer podpis, Hardened Runtime a notarizace přímé verze (Library Validation u pomocníků a přibalených binárek). Vše bylo ad hoc.
- App Store review a TestFlight: přijetí `NSUserUnixTask`, `temporary-exception`, pomocníků s `inherit`.
- Skutečný `NSOpenPanel`. Grant složky se v testu dělal otevřením složky přes LaunchServices (`open -a … <složka>`), které také dává aplikaci sandboxové rozšíření a z něhož šlo vytvořit `withSecurityScope` bookmark. Že je to ekvivalentní panelu (včetně složky `~/Library/Application Scripts/…` ve skrytém `~/Library`), jsem neověřoval. `--grant-panel` v aplikaci existuje jako ruční test.
- Skutečné agenty přes ACP (`claude-code-acp`, `codex`, `gemini --experimental-acp`, `copilot --acp`): spouštělo se jen `--version`. Odvozeno, ne zkoušeno: sandboxovaný agent nepřečte `~/.claude` a podobné konfigurace.
- Chování, když rodič ukončí přístup k vaultu za běhu dítěte; dlouhodobé spojení.
- Chování bez `network.client` a bez `files.bookmarks.app-scope` (zkoušelo se jen s nimi).
- Čas a paměť spuštění agenta, zatížení při mnoha agentech (neměřeno).

## Navazující změny dokumentace

- `docs/08-agent.md`: otevřená otázka o Mac App Store je odpovězena odkazem na tento ADR.
- `docs/11-distribuce.md` (řádek „Mac App Store“ v tabulce) má po potvrzení tohoto ADR říkat „lokální CLI jen přes `NSUserUnixTask` mimo sandbox“; v tomto PR se nemění.
