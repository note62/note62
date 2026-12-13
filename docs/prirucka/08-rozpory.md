# 08 – Rozpory návrhu a kódu

Místa, kde číslovaný dokument v `docs/` (návrh) říká něco jiného než kód na `main`. Seznam vznikl při psaní této příručky (#318). Dokumenty, které upravují otevřené PR (`01`, `03`, `06`, `08`, `09`, `16`, `18`, ADR 0007), se tu jen vypisují, aby se PR nesrazily; opravit je má navazující práce. Opraveno přímo v #318: výběr data v `03-editor.md`, řádek PDF v tabulce `04-nahled.md`, stav testů CI v ADR 0003.

Značení: **Z** = zastaralý text (kód je dál), **N** = popsané, ale neimplementované (návrh, často bez označení), **V** = vnitřní rozpor dokumentu nebo kódu.

## 01 – Architektura (upravuje #235; jen výpis)

1. **Z** Tabulka `.note62/` uvádí `workspace-<zařízení>.json`, `snippets/` a `templates/`; kód je nevytváří (stav oken je v UserDefaults `workspace.<vaultUUID>`, šablony ve složce `Templates` vaultu). Chybí naopak `lock-keys/`, `locked.json`, `locked-folders/`, `views/`, `encryption-required` a zámkové soubory `*.lock` ([03](03-data.md#složka-note62)).
2. **Z** `settings.json` má podle dokumentu obsahovat „výchozí čas notifikací“; kód čte `dailyFolder`, `dailyFormat`, `dailyTemplate`, `templatesFolder` a `ignore` (`VaultSettings.swift`). Čas notifikací je nastavení aplikace (`TaskNotificationPreferences.swift`), jak říká i `07-ukoly.md`.
3. **Z** Atomický zápis „dočasný soubor + `replaceItemAt`“: kód používá vlastní `.n62tmp-<UUID>`, `fsync` a `renameat` relativně k deskriptorům složek (`Vault+Files.swift`).
4. **N** Zápisy přes `NSFileCoordinator`: nepoužívá se nikde v `Packages/*/Sources` ani `Apps/`.
5. **Z** iOS sleduje vault přes `NSFilePresenter`: kód na iOS dotazuje každé 2 s (`Watching/VaultWatcher.swift`).
6. **Z** Seznam tabulek identity úkolů nezná `pending_hints`.
7. **N** Koš `.trash/` a jeho rejstřík dokument nepopisuje (jen `06-sync.md`).

## 02 – Formát poznámek

8. **V** Mezi poli frontmatteru, kterým aplikace rozumí, je `task_area`; `MarkdownKit.Frontmatter` zná jen `title`, `tags`, `aliases`, `cssclasses`, `task_area` čte TasksKit (`TaskAreas.swift`). Pro uživatele bez rozdílu, pro vývojáře matoucí.
9. **N** Ignorované cesty (`.git`, `.DS_Store`, `.trash`, `.n62tmp-*`, `.note62/`, vzory z `settings.json` › `ignore`) nejsou popsané; ostatní skryté soubory se neignorují.

## 03 – Editor (upravuje #326)

10. **N** Barvení kódových bloků podle jazyka (tree-sitter nebo regulární výrazy) není; `11-distribuce.md` už říká, že se tree-sitter nepoužívá.
11. **N** Vložení URL nad výběrem jako odkaz a vložení HTML jako Markdown (⌘⇧V) nejsou implementované; vložení obrázku nebo souboru jako přílohy funguje jen na macOS.
12. **N** Hledání v poznámce s regulárními výrazy a nahrazením (⌘F, systémový find bar, `UIFindInteraction`): kód find bar nezapíná (`usesFindBar`, `isFindInteractionEnabled` se nikde nenastavují). Neověřeno spuštěním.
13. **V** Sbalování sekcí je v seznamu funkcí, ale úvod dokumentu říká, že zatím není (kód ho nemá).
14. **V** (kód) Výchozí velikost písma: aplikace používá 13 pt (`ThemeKit/ContentMetrics.swift`), ale záložní hodnota v `EditorKit/Platform/EditorStyle.swift` je na Macu 14 pt a odkazuje přitom na `docs/03`.
15. ~~Výběr data přes `NSDatePicker`~~ – opraveno v #318 (SwiftUI `DatePickerPanel`).

## 04 – Náhled a export

16. **Z** Vzdálené obrázky: dokument uvádí návrh „výchozí zapnuto“; kód má výchozí vypnuto (`PreviewSchemeHandler.allowsRemoteImages = false`) a v UI volba není.
17. **N** Export „Markdown pro sdílení“: `NoteExport.Format` má jen HTML a PDF.
18. **N** Záložní PlantUML server: `Web/src/diagrams.js` vykresluje jen v prohlížeči.
19. **N** Export na iOS: PDF a tisk jsou `#if os(macOS)`, iOS export nevolá.
20. ~~Řádek PDF v tabulce (`WKWebView.createPDF`)~~ – opraveno v #318.

## 06 – Synchronizace (upravuje #315, #320, #235; jen výpis)

21. **V** „Principy“: synchronizuje se vše kromě `.note62/workspace-*.json` aj.; kód vynechává celou `.note62/` (`Vault.isExcluded`) a dokument to na jiném místě sám říká.
22. **Z** Tabulka stavu nezná `remoteRacy`, `remoteTokenScope`, `conflicts` a význam `modified = -1`.
23. **Z** WebDAV: dotazování „každou minutu v popředí (nastavitelné)“ levným `PROPFIND Depth: 0` na kořen; kód má pevných 300 s bez nastavení a optimalizaci přeskakováním nezměněných podsložek (ETag složky do hloubky, každý 10. výpis úplný). Rozpor i s jiným místem dokumentu (5 min).
24. **N** Omezený režim (server bez podmíněných zápisů) má zálohovat předchozí vzdálenou verzi do historie; engine jen zjistí stav (`stat`) před zápisem, do historie jde jen místní obsah.
25. ~~**Z** Dvě jména, která se po normalizaci NFC srazí, se mají hlásit jako konflikt; kód nechá první, druhé přeskočí a zapíše do `listingIssues()`, které aplikace nečte.~~ – opraveno v #304 (jen zobrazení; konflikt jako takový se nehlásí, název se přeskočí a uživatel to vidí v popoveru)
26. **Z** „Přihlášení Basic nebo Bearer“: adaptér umí obojí, aplikace posílá jen Basic (token `note62d` je heslo).
27. **Z** „Testy kompatibility proti Nextcloudu, Apache, nginx a rclone v CI“: CI testuje Apache a rclone.
28. **N** Nastavitelný limit velikosti souboru, průběh, pozastavení a pokračování velkého prvního nahrávání: limit je pevných 100 MiB, API průběhu engine nemá.
29. **N** iOS a `BGAppRefreshTask`: iOS synchronizaci zatím nemá (#315).
30. **V** iCloud Keychain: jedno místo říká „rozhodne aplikace“, jiné a ADR 0007 „jen zařízení“; kód je jen zařízení (#306).

## 07 – Úkoly

31. **Z** Gramatika `bullet` zná jen `číslo "."`; kód přijímá i `1)` a číslo nejvýš 9 číslic (`TaskItem.swift`).
32. **Z** Gramatika vyžaduje mezeru a text za `]`; kód přijme i `- [ ]` na konci řádku.
33. **N** `den_v_týdnu` není definovaný; kód přijímá anglické zkratky `mon`…`sun` a celá anglická jména, česká ne.
34. **N** Počet v opakování je omezený na 1–4 číslice a ≥ 1 (`every 99999 days` neplatí); dokument to neříká.
35. **Z** Párování identity úkolů má v dokumentu 3 kroky, v kódu 8 (`TaskIdentity.swift`).
36. **V** „Opakování“ říká „první budoucí výskyt“, „Upřesnění (TasksKit)“ i kód „ne dřív než dnes“ (dnešek se počítá).
37. **N** Priorita musí být následovaná mezerou nebo koncem řádku (`!!,` není priorita); dokument uvádí jen obecné hranice tokenu.

## 08 – Agent (upravuje #281; jen výpis)

38. **Z** `session/load` je uvedený jako nepodporovaný; `ACPClient.loadSession` existuje a panel ho používá (dokument to jinde sám říká). `session/resume` opravdu chybí.
39. **Z** `mcpServers` z „prázdného háčku, dokud nebude `McpServerModel.acpServers`“: už je zapojené (`MainWindowView.swift`).
40. **Z** „Aplikace má jen sandboxovaný cíl“: `Note62-macOS-Direct` existuje.
41. **Z** Klíče API „synchronizované přes iCloud Keychain, volitelně jen místní“: aplikace vytváří `KeychainSecretStore()` se `synchronizable = false`, volba v UI není.
42. **N** Libovolný OpenAI-kompatibilní endpoint (LM Studio): jsou jen `openai` a `ollama` (jen adresa na smyčce).
43. **N** Ruční úprava návrhu před schválením: API ano (`ProposalStore.approve(id:editedText:)`), UI jen Schválit / Zamítnout.
44. **N** Úroveň Koncepty „jen zápis do konceptů“: lokálně se `drafts` a `write` chovají stejně (`AgentPermissionLevel.allowsProposals`); rozlišení je #281.
45. **V** Tabulka nástrojů MCP míchá čtení a zápis pod nadpisem o MCP serveru předaném agentovi; server aplikace nabízí jen nástroje pro čtení, zápisové má jen `note62d`.
46. **Z/N** Vzdálená strana jako samostatný most `note62-bridge`: server vzdálených agentů je ve skutečnosti součást `note62d` (#303, `NoteServer+ACP.swift`), samostatný most neexistuje. Výběr vzdáleného agenta v panelu chybí (#302).
47. **V** (kód) Komentář v `Packages/MCPKit/Sources/MCPKit/WriteProposals.swift` tvrdí, že AgentKit se na Linuxu nesestaví; CI ho na Linuxu sestavuje a testuje (`scripts/packages.py list --platform linux`).

## 13 – Headless

48. **Z** „HTTP server: Hummingbird nebo Vapor (návrh)“: je Hummingbird 2 a hummingbird-websocket.
49. **N** CloudKit adaptér „funguje jen na macOS“: CloudKit adaptér neexistuje.
50. **N** Varianta „Sync klient“ (`note62d` synchronizuje vault s jiným serverem): `Tools/note62d` `SyncEngine` nepoužívá.
51. **N** MCP zdroje `note62://note/<cesta>`: `MCPServer` neobsluhuje `resources/*`.
52. **N** Noční snímek zálohy do S3: kód není.
53. **Z** Tokeny „generované při prvním spuštění“: jen když je nastavený `token_store`.
54. **V** Server má podle `06-sync.md` splňovat body 5–7 ADR 0003 včetně ETagů složek; ETag složky `note62d` je mělký, sonda proto nahlásí `folderETagsDeep = false` (vyvažuje to log změn).
55. **V** (konfigurace) Komentář `exclude` v `Tools/note62d/note62d.example.toml` říká „skryté pro agenty a kalendáře“, ale skryté jsou i pro WebDAV; nápověda `NOTE62D_TOKENS` v `main.swift` a ve vzoru neuvádí podporovanou syntaxi `@vault+vault#scope+scope`.

## 14 – Témata

56. **N** Vlastní `preview.css` tématu se načte (`LoadedTheme.previewCSS`), ale náhled ani export ho nepoužívají.
57. **N** `.note62/snippets/*.css` a `cssclasses` na kořenovém prvku náhledu.
58. **N** Instalace `.note62theme` otevřením souboru: `ThemePackage` existuje, aplikace ho nevolá a typ dokumentu v `project.yml` není.
59. **N** Editor témat („Duplikovat a upravit“), téma pro vault, stejné téma na všech zařízeních, alternativní ikona.
60. **V** (kód) Hlavička `ThemeLoader.swift` tvrdí, že import a export tu nejsou kvůli chybějícímu zipu; `ThemePackage.swift` se ZIPFoundation je ve stejném balíčku.

## 16 – Zamčené poznámky (upravuje #235; jen výpis)

61. **Z/N** `.note62/lock-keys/`, `locked.json` a `locked-folders/` se mají synchronizovat; `.note62/` se nesynchronizuje, druhé zařízení klíč nedostane (#230).
62. **N** Žurnál zámků `.note62/lock-journal/` (dokument sám uvádí „žurnál ještě není“).
63. **N** Šifrované přílohy (`fotka.jpg.n62lock`) a kopie sdílených příloh (#235).
64. **N** Zašifrování nebo smazání existujících verzí v historii při zamčení.
65. **N** Změna hesla k zamčeným poznámkám s `If-Match`: aplikace má jen obnovu klíčem pro obnovení.
66. **N** Migrace a vyřazení druhého páru klíčů při souběžném prvním nastavení (`retiring`, `migrate`, `adding` v LockKit nikdo nevolá).
67. **N** Ověření otisku veřejného klíče doporučené v `Packages/LockKit/README.md`.
68. **N** Vypršení schránky u zkopírovaného textu zamčené poznámky (jen u klíče pro obnovení).
69. **N** Hledání v odemčených poznámkách přes dočasný index v paměti (kód nenalezen; neověřeno spuštěním).
70. **V** „Face ID / Touch ID / Apple Watch“: položka Keychainu má `.biometryCurrentSet`; odemknutí hodinkami je tím nejspíš vyloučené (neověřeno).

## 17 – Hledání a AI

71. **N** „Opravit pravopis a styl, přeformulovat“: je jen `fixSpelling`, přeformulování ne.
72. **V** Převod na úkoly „seznam na 50 úkolů“: validátor připustí 50, schéma řízeného generování v zařízení jen 30 (`SystemTaskGeneration.swift`).

## 18 – Pohledy (upravuje #332)

73. **Z** Pravidla názvu uloženého pohledu: kód navíc odmítá příliš dlouhý název, řídicí znaky a kolizi lišící se jen velikostí písmen (`SavedViews.swift`). Drobnost.

## ADR

74. **Z** ADR 0002: posun náhled → editor „ve Swiftu nezapojený“ a export „není součástí P2“ – obojí už existuje (`PreviewHost.swift`, `PreviewExport.swift`).
75. **Z** ADR 0003: doporučení 10 (nahrávání ze souboru přes `URLSession.upload(fromFile:)`) se neuplatnilo, tělo je v paměti; stav „návrh“, přestože adaptér je hotový. (Poznámku o CI opravuje #318.)
76. **Z** ADR 0004: předvolba agenta `claude-code-acp`; předvolba v kódu spouští `claude-agent-acp` (`ACPAgentProcess.swift`; nápověda v nastavení zmiňuje obě jména). Doporučená cesta přes `NSUserUnixTask` neimplementovaná.
77. **Z** ADR 0006: stav „návrh“, přestože adaptér je hotový.

## Kód a konvence (mimo dokumenty)

78. Složka v `Application Support/Note62/` je pro index a historii agenta pojmenovaná `UUID.uuidString` (velká písmena), pro synchronizaci a historii verzí `uuidString.lowercased()`. Na macOS (APFS bez rozlišení velikosti písmen) totéž; na Linuxu dvě složky.
79. `Tools/gen-vault/Sources/gen-vault/main.swift` má hlášky pro uživatele česky v kódu, `AGENTS.md` chce kód anglicky a texty přes lokalizaci.
80. Lokalizace okna konfliktů používá jednou slovo „trezor“ („Otevřete trezor se zapnutou synchronizací…“, `Apps/Note62-macOS/Localizable.xcstrings`), jinde aplikace všude říká „vault“.
