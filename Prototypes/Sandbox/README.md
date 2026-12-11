# Prototyp P4 – sandbox a spuštění CLI agenta

Issue #12, výsledek v [`docs/adr/0004-sandbox-agent.md`](../../docs/adr/0004-sandbox-agent.md). Samostatný prototyp bez vazby na hlavní `project.yml`. Podepisuje se ad hoc (`codesign --sign -`), Apple Developer Team ID nemáme.

## Co to je

Malá macOS aplikace `SandboxProbe` (`App/main.swift`), která přes `Process` a `NSUserUnixTask` spouští různé „agenty“ a zjišťuje, co smějí. Komunikace s agentem je řádkový JSON-RPC přes stdio (`initialize`, `echo`, `probe`, `shutdown`), stejně jako u ACP.

| Cesta | Obsah |
| --- | --- |
| `App/main.swift` | aplikace: režimy `--probe`, otevření složky (vytvoří bookmark), `--install-script`, `--grant-panel` |
| `Agent/main.swift` | falešný agent ve Swiftu (JSON-RPC, kontroly souborů a sítě) |
| `Agent/agent.js` | totéž v Node (vzor agenta z npm, shebang `#!/usr/bin/env node`) |
| `Shared/Checks.swift` | kontroly přes POSIX (přesné `errno`), sdílené aplikací a agentem |
| `Localization/` | texty UI (`cs`, `en`), kopírují se do `Contents/Resources` bundlů |
| `Entitlements/` | `sandbox` (App Sandbox + user-selected rw + app-scope bookmarks + network client), `sandbox-temp-exceptions`, `helper-inherit`, `helper-sandbox-only` |
| `build.sh` | postaví tři bundly a falešné agenty podepsané třemi způsoby |
| `run-tests.sh` | spustí všechny scénáře, uloží zprávy do `results/` |
| `results/` | zprávy z běhu (bez uživatelského jména a plného `PATH`) |

Varianty aplikace:

- `SandboxProbe-sandbox.app` – App Sandbox, entitlements jako Mac App Store verze.
- `SandboxProbe-sandbox-tempexc.app` – totéž plus `temporary-exception.files.*.read-only` pro `/opt/homebrew/` a `~/.local/` (jen zjištění, co by to změnilo).
- `SandboxProbe-nosandbox.app` – bez sandboxu, jako přímá verze.

V každém bundlu jsou v `Contents/Helpers/` tři kopie falešného agenta: `n62-agent-inherit` (`app-sandbox` + `inherit`), `n62-agent-plain` (bez entitlements) a `n62-agent-sandbox-only` (`app-sandbox` bez `inherit`).

## Jak reprodukovat

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
cd Prototypes/Sandbox
./build.sh                                   # build/ je v .gitignore
VAULT=/tmp/n62-sandbox-vault ./run-tests.sh  # výsledky do results/
```

`run-tests.sh` pro každou variantu:

1. vytvoří `~/Library/Application Scripts/<bundle id>/` a aplikací (`--install-script`) do něj zapíše obalový skript `n62-run` (`#!/bin/zsh -l`, `exec "$@"`),
2. otevře složku vaultu přes LaunchServices (`open -a SandboxProbe-….app <složka>`); aplikace si z ní udělá security-scoped bookmark a uloží ho,
3. spustí `--probe`: aplikace načte bookmark, zahájí přístup a projde všechny scénáře (potomci přes `Process`, `posix_spawn`, `NSUserUnixTask`),
4. přes `log show` uloží zamítnutí od sandboxu (`sender == "Sandbox"`) a ponechá jen řádky procesů prototypu.

Skript dočasně kopíruje dva falešné agenty do `~/.local/bin/` a při skončení je odstraní (a odstraní i `~/Library/Application Scripts/com.note62.proto.sandbox.*`). Nic se neinstaluje globálně. Pokud je v `~/.local/bin/claude` skutečný Claude Code, `build.sh` z něj udělá kopii v `build/ext/claude-inherit` přepodepsanou ad hoc s `inherit`; původní binárka se nemění.

Ruční krok: skutečný `NSOpenPanel` jde vyvolat `open -a build/SandboxProbe-sandbox.app --args --grant-panel`. Automatizovaně se místo panelu používá otevření složky přes LaunchServices (viz ADR, co z toho je neověřené).

Prohlížení zamítnutí sandboxu při ručním běhu:

```sh
/usr/bin/log show --last 2m --style compact --predicate 'sender == "Sandbox"' | grep -E 'SandboxProbe|n62-agent'
```

(V zsh je `log` vestavěný příkaz, proto plná cesta.)
