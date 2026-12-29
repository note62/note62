# 03 – Data

Kde Note62 ukládá data, v jakém formátu a kdo je zapisuje. Popis pole po poli odpovídá kódu na `main`; u každé části je odkaz na zdroj.

## Přehled

```mermaid
flowchart LR
    subgraph vault["Vault (složka uživatele)"]
        notes["*.md, přílohy,<br/>*.md.n62lock"]
        meta[".note62/<br/>vault.json, settings.json,<br/>lock-keys/, locked.json,<br/>locked-folders/, journals/,<br/>views/, themes/"]
        trash[".trash/<br/>+ .trash-times.json/.log"]
    end
    subgraph support["Application Support/Note62/(vaultID)/ – jen toto zařízení"]
        index["index/index.sqlite"]
        sync["sync/account.json<br/>sync/state-…/"]
        history["history/"]
        agenth["agent-history.noindex/"]
    end
    defaults["UserDefaults<br/>(okna, karty, nastavení)"]
    keychain["Keychain<br/>(hesla, klíče, tokeny)"]
    server["Server (WebDAV / S3 / note62d)<br/>+ n62-vault.json u šifrování"]
    notes <--> server
    vault --> index
```

Pravidla, která z kódu plynou:

- **Vault je jediný zdroj obsahu poznámek.** Data mimo vault ale nejsou rovnocenná: bezpečně přestavitelný je jen index. **Stav synchronizace není mezipaměť**, jeho smazání může vrátit smazané soubory. Co smazání které části opravdu způsobí, shrnuje tabulka [Co jde smazat](#co-jde-smazat).
- **`.note62/` se nesynchronizuje, až na výjimky.** Strom a index celou složku vynechávají (`Vault.isExcluded`, `Packages/VaultKit/Sources/VaultKit/Vault.swift`). Synchronizují se jen klíče a stav zamčených poznámek se žurnálem, úryvky CSS, značky deníků a společné ID vaultu; úplný seznam je v `Packages/SyncKit/Sources/SyncKit/SyncedMetadata.swift`, viz [04](04-sifrovani.md#co-se-synchronizuje).
- **`.trash/` je místní** pro zařízení a nesynchronizuje se (`Packages/VaultKit/Sources/VaultKit/TrashLedger.swift`).

### Co jde smazat

Ověřeno čtením kódu, ne spuštěním.

| Data | Co smazání způsobí | Zdroj |
| --- | --- | --- |
| Index (`index/index.sqlite` a `-wal`, `-shm`) | Bezpečné. Aplikace ho při dalším otevření vaultu postaví znovu z vaultu, u velkého vaultu to chvíli trvá. Vektory sémantického hledání se počítají znovu na pozadí. Úkoly bez ID bloku dostanou nová UUID (párování starých a nových úkolů nemá s čím porovnat). Připomínky úkolů se plánují pod ID úkolu (`note62.task.<id>`), odložená připomínka takového úkolu se proto může ztratit (neověřeno spuštěním). | `IndexKit/VaultIndex.swift`, `IndexWriter.swift`, `SharedUI/UserNotificationsCenter.swift` |
| **Stav synchronizace** (`sync/state-…/`: `state.json`, `base/`) | **Není bezpečné.** `SyncEngine.loadState()` začne s prázdným základem a `decideSync` bez základu soubor, který je jen na jedné straně, vždy nahraje nebo stáhne. Smazání, které se ještě nepřeneslo na druhou stranu, se tak vrátí: smazaná poznámka se znovu objeví. Soubory s různým obsahem na obou stranách skončí jako konflikt s kopií, protože pro třícestné sloučení chybí základ v `base/`. Ztratí se i seznam konfliktů, takže vyřešený konflikt už nejde vrátit. | `SyncKit/SyncEngine.swift`, `DecisionTable.swift`, `SyncEngine+Conflicts.swift` |
| `sync/account.json` | Synchronizace se vypne a je potřeba ji nastavit znovu. Přihlašovací údaje v Keychainu zůstanou. | `SharedUI/Sync/SyncAccount.swift` |
| Historie verzí (`history/`) | Ztratí se uložené starší verze, zpět je obnovit nejde. Synchronizace ani vrácení konfliktu na ní nezávisí (vrácení bere obsah ze základu ve stavu synchronizace). | `SyncKit/History/`, `SyncEngine+Conflicts.swift` |
| Historie konverzací agenta (`agent-history.noindex/`) | Ztratí se uložené konverzace. | `SharedUI/AgentHistory/AgentHistoryStore.swift` |
| Koš (`.trash/`) | Natrvalo smaže to, co v koši je. | `VaultKit/TrashLedger.swift` |
| Rejstřík koše (`.trash/.trash-times.json`, `.trash-times.log`) | Bezpečné. Položka bez záznamu dostane „poprvé viděno teď“, takže se vysype nejdřív za 30 dní od teď, nikdy dřív. | `VaultKit/TrashLedger.swift` |
| Žurnál zámků (`.note62/lock-journal/`) | Zařízení, které přechod ještě nezpracovalo, uvidí zamčení jako smazání čitelného souboru (do koše) a nový zašifrovaný soubor. | `LockKit/LockJournal.swift`, `SyncKit/SyncEngine+LockJournal.swift` |
| **Klíče zamčených poznámek** (`.note62/lock-keys/`, `.note62/locked.json`) | **Ztráta dat.** Soubor páru klíčů nese soukromý klíč zabalený heslem i klíčem pro obnovení. Bez něj zamčené poznámky neotevře ani heslo, ani klíč pro obnovení. Při zapnuté synchronizaci je kopie i na serveru a na ostatních zařízeních a synchronizace soubor s klíči nikdy nesmaže; jinak je jen v záloze. | `LockKit/LockKeys.swift`, `LockStorage.swift` |
| Keychain `com.note62.lock-key` | Bezpečné. Je to jen mezipaměť odemčeného klíče pro Touch ID, příště se zadá heslo. | `SharedUI/VaultLockModel.swift`, `SharedUI/DeviceLockServices.swift` |
| Keychain `com.note62.sync.key` | Šifrovaná synchronizace se zastaví a nastavení si řekne o heslo vaultu (`needsPassword`). Hlavička na serveru klíč obnoví. | `SharedUI/Sync/SyncSettingsModel+Encryption.swift` |
| Keychain `com.note62.sync` | Je potřeba znovu zadat přihlašovací údaje k serveru a hodnoty vlastních hlaviček. | `SharedUI/Sync/KeychainSyncCredentialStore.swift` |
| Keychain `com.note62.mcp` | Při dalším zapnutí serveru MCP vznikne nový token. Klienti se starým tokenem přestanou fungovat. | `SharedUI/McpServerModel.swift` |

## Vault na disku

### Co je poznámka a co příloha

- **Poznámka** je běžný soubor s příponou `md` (bez ohledu na velikost písmen) – `VaultNode.isNote` (`Packages/VaultKit/Sources/VaultKit/Vault+Tree.swift`) a `Keys.isNote` (`Packages/IndexKit/Sources/IndexKit/NoteParsing.swift`). Přípona `.markdown` se jako poznámka nebere.
- **Příloha** je každý jiný běžný soubor. Index je třídí podle přípony (`Keys.attachmentKind`): `image` (png, jpg, jpeg, gif, webp, svg, heic, heif, avif, bmp, tiff, tif), `pdf`, `audio` (mp3, m4a, wav, flac, ogg, aac, aiff), `video` (mp4, mov, m4v, webm, mkv), jinak `other`.
- **Zamčená poznámka** je `Název.md.n62lock` (`Vault.lockedSuffix`). Pro index je to příloha, indexuje se jen název. `writeNote` odmítne znovu vytvořit `Název.md`, dokud `.n62lock` existuje.
- **Složka příloh.** VaultKit ani IndexKit žádnou konvenci nemají, odkazy se rozlišují podle názvu nebo cesty. Aplikace na Macu ukládá vložené a přetažené soubory do `attachments/` vedle poznámky jako `<název>-YYYY-MM-DD-HHMM.<přípona>` (do 256 MiB, `Packages/SharedUI/Sources/SharedUI/Attachments.swift`, `VaultSession+Attachments.swift`).

### Text

- Čte se striktní UTF-8, úvodní BOM se při čtení odebere (`NoteText`, `Vault+Files.swift`).
- Nová poznámka se zapíše jako UTF-8 bez BOM, s `\n` a právě jedním `\n` na konci.
- Existující poznámka si BOM a konce řádků ponechá (`NoteText.stored(_:like:)`); smíšené konce se zachovají po řádcích, nové řádky dostanou převažující konec.

### Co se ignoruje

`IgnoreRules.swift` a `Vault.isExcluded`:

- Vždy: `.note62/` v kořeni, `.git`, `.DS_Store`, `.trash`, `.n62tmp-*` (vestavěné vzory se porovnávají bez ohledu na velikost písmen).
- Symbolické odkazy se nikdy nesledují (hlásí se jako `VaultIssue.symbolicLink`); jiné než běžné soubory a složky se přeskakují.
- Ostatní skryté soubory se **neignorují**.
- Vzory uživatele z `.note62/settings.json`, klíč `ignore`: podmnožina gitignore bez negace – bez `/` platí jméno v libovolné hloubce, s `/` celá cesta, `/` na konci jen složky, `*` a `?` uvnitř jedné části cesty, `**` přes `/`, `#` komentář; porovnání po NFC s rozlišením velikosti písmen.

### Cesty

- Oddělovač `/`, relativně ke kořeni vaultu, porovnání po NFC (`VaultPath.normalized`).
- Pro hledání kolizí se jména „skládají“ (`VaultPath.folded`): NFC, malá písmena, Unicode case folding, vynechané znaky, které HFS+ ignoruje (U+200C–200F, U+202A–202E, U+206A–206F, U+FEFF).
- `Vault.url(for:)` odmítne prázdnou, absolutní cestu, `..` a cokoli pod `.note62` nebo `.trash`.

### Atomický zápis a zámky

`AtomicFile` (`Packages/VaultKit/Sources/VaultKit/Vault+Files.swift`), `AtomicMove.swift`, `AtomicFile+Conditional.swift`:

- Dočasný soubor `.n62tmp-<UUID>` ve stejné složce (`openat` s `O_EXCL|O_NOFOLLOW`), zápis, `fsync`, `renameat`, `fsync` složky. Náhrada převezme rozšířené atributy, ACL, vlastníka a práva.
- Vše se dělá relativně k deskriptorům složek otevřeným s `O_NOFOLLOW` od trvale otevřeného kořene; každá operace ověří, že kořen má stále stejné zařízení a inode (jinak `vaultRootChanged`).
- **Vytvoření a přesun bez přepsání:** `renameatx_np(RENAME_EXCL)` (Darwin) / `renameat2(RENAME_NOREPLACE)` (Linux), jinak `linkat` + `unlinkat`, jinak zámek `.note62/move.lock`.
- **Podmíněná náhrada** (`replaceNote(_:at:ifUnchangedFrom:)`): nový soubor se atomicky prohodí s poznámkou (`RENAME_SWAP` / `RENAME_EXCHANGE`), vyměněné bajty se znovu porovnají a při rozdílu se prohodí zpět s chybou `VaultError.conflict`.
- **Zámky mezi procesy:** `flock(LOCK_EX)` na zámkovém souboru, který se při uvolnění smaže; na svazcích bez `flock` výlučné vytvoření s převzetím po 10 s. Nejvýš 200 pokusů po 25 ms.

### Sledování změn

`Packages/VaultKit/Sources/VaultKit/Watching/`: macOS FSEvents (latence 0,1 s), Linux inotify, iOS a jiné platformy dotazování každé 2 s (porovnání velikosti a času změny). Události `changed(cesta)`, `subtreeChanged(cesta)`, `rescan`. Vlastní zápisy aplikace se rozpoznají podle SHA-256 textu (`OwnWrites`, 30 s).

## Formát poznámky

Podporovaná syntaxe podle `TokenKind` (`Packages/MarkdownKit/Sources/MarkdownKit/Token.swift`):

- **Frontmatter:** `---` na prvním řádku (po BOM), konec `---` nebo `...`; neuzavřený je obyčejný text. YAML přes Yams. Aplikace rozumí klíčům `title`, `tags` (seznam, nebo řetězec dělený čárkami či mezerami; úvodní `#` se odstraní), `aliases`, `cssclasses`; `task_area` čte TasksKit.
- **Bloky:** nadpisy ATX i setext, kódové bloky (tři zpětné apostrofy nebo `~~~`, odsazené), citace, callouty `> [!typ]` se `+`/`-` pro rozbalení, seznamy a úkoly, tabulky GFM, matematika `$$…$$`, oddělovač, `${toc}` na samostatném řádku, komentáře `%% … %%` (i přes řádky).
- **Inline:** zdůraznění (`*`, `_`), `~~přeškrtnutí~~`, `==zvýraznění==`, kód, wikiodkazy `[[cíl#nadpis|text]]` a `[[cíl#^blok]]`, vložení `![[…]]` (u obrázků a PDF velikost `|300` nebo `|300x200`, u PDF `#page=N`), odkazy a obrázky Markdownu, referenční odkazy (jen s definicí), poznámky pod čarou `[^x]`, holé URL a autolinky GFM, `$matematika$`, tagy, data `@YYYY-MM-DD[ H:MM]`, priority `!`/`!!`/`!!!` (jen v úkolech), štítky `[text]{.badge …}`, ID bloků `^id`.
- **Tagy:** `#`, písmeno, pak písmena, číslice, kombinující znaky, `-`, `_`, `/`. Ne uvnitř kódu, odkazů, URL a matematiky. `#` + 3, 4, 6 nebo 8 hexadecimálních znaků s aspoň jednou číslicí je barva, ne tag. Klíč tagu jsou malá písmena.
- **Callouty:** `> [!název]{.barva.ikona}` (volitelné `{…}` s barvou z palety štítků a ikonou Lucide, `CalloutVocabulary`); typy `note info tip success question warning danger bug example quote you agent` a aliasy (`abstract`/`summary`/`tldr`/`todo` → info, `hint` → tip, `check`/`done` → success, `help`/`faq` → question, `caution`/`attention` → warning, `error`/`fail`/`failure`/`missing` → danger, `cite` → quote); jiný název (libovolný text bez `]`) je callout s vlastním názvem, v modelu `note` (`DocumentModel.swift`).
- **Zvláštní kódové bloky:** `tasks`, `view`, `mermaid`, `plantuml`, `dot` / `graphviz`, `markmap`.
- **Nepodporováno:** bloky HTML a víceřádkové `<!-- -->` (`MarkdownTokenizer.swift`). Inline prvky nepřecházejí přes řádek; řádky delší než 10 000 znaků se na inline prvky neprohledávají.

### Rozlišení odkazů

`Packages/IndexKit/Sources/IndexKit/LinkResolver.swift` (stejná pravidla pro databázi i `LinkSnapshot` v paměti):

1. Poznámky se porovnávají „složené“ a bez `.md`, soubory složené s příponou.
2. Wikiodkaz bez `./` a `../` se hledá od kořene vaultu podle jména; odkazy Markdownu, obrázky a wikiodkazy s `./` nebo `../` relativně ke složce odkazující poznámky. Odkaz mimo vault nemá cíl.
3. Kandidáti podle jména; obsahuje-li odkaz cestu, přesná shoda cesty nebo (u wikiodkazu) shoda konce `/klíč`. Potom aliasy z frontmatteru.
4. Přednost má shoda včetně velikosti písmen, pak nejbližší podle vzdálenosti složek (kroky nahoru ke společnému předkovi a dolů). Remíza je `ambiguous`. `[[#Nadpis]]` míří do téže poznámky.

### Úkoly

Gramatika podle `Packages/TasksKit/Sources/TasksKit/TaskItem.swift` a `TaskScanner.swift`:

```
prefix  = { " " | "\t" | ">" [" "] }
bullet  = "-" | "*" | "+" | 1–9 číslic ("." | ")")
úkol    = prefix bullet mezera+ "[" stav "]" ( konec řádku | mezera text )
stav    = " " (otevřený) | "@" (rozpracovaný) | "~" (odložený) | "x" | "X" (hotový) | "-" (zrušený)
```

Tokeny v textu (jen na začátku nebo po mezeře, končí mezerou, koncem řádku nebo `,;.)`; ne uvnitř kódu, odkazů, URL, matematiky a komentářů). Platí první výskyt termínu, priority, opakování a `done:`:

| Token | Pravidlo |
| --- | --- |
| Termín `@YYYY-MM-DD[ H:MM]` | skutečné datum (roky 1–9999); čas po právě jedné mezeře, hodina 0–23, minuty dvě číslice |
| `done:YYYY-MM-DD` | datum dokončení |
| Priorita `!`, `!!`, `!!!` | samostatné slovo následované mezerou nebo koncem řádku (nízká, střední, vysoká) |
| Opakování `every …` | `every N unit[s]` (N 1–4 číslice, ≥ 1), `every unit`, nebo dny `every mon,thu`; jednotky `day`, `week`, `month`, `year`; dny anglicky zkratkou nebo celým jménem |
| Tag `#…` | jako v MarkdownKit |
| ID bloku ` ^id` na konci | dává úkolu stabilní identitu |

Příklady z testů (`Packages/TasksKit/Tests/TasksKitTests/TasksKitTests.swift`):

```markdown
- [ ] Zavolat do servisu @2026-12-11 09:30 !!
- [@] Rozpracovaný úkol @2026-12-12
- [ ] Promazat řetěz @2026-12-13 every week #kolo
- [x] Odeslat fakturu @2026-12-10 done:2026-12-10
- [-] Zrušený úkol
```

**Dokončení opakovaného úkolu** (`TaskCompletion.swift`): řádek dostane `[x]` a `done:<dnes>` a **nad něj** se vloží nová otevřená kopie s dalším termínem. Další termín se počítá od původního termínu (bez termínu od dneška) a nikdy není dřív než dnes; měsíce a roky se počítají od základního data a zkracují na poslední den kratšího měsíce. Čas zůstává, `done:` a ID bloku se v kopii vynechají.

**Blok `tasks`** (`TaskQueryParser.swift`): klíče `view` (povinný: `today`, `overdue`, `upcoming` – 14 dní, `in-progress`, `no-date`, `tag`, `done` – 7 dní), `folder`, `tag`, `priority`, `include` (`done`, `cancelled`), `limit`. Řazení: termín (bez termínu na konec, bez času před s časem), priorita sestupně, cesta poznámky, řádek.

## Složka `.note62`

Co v ní na `main` vytváří kód:

| Položka | Kdo | Formát |
| --- | --- | --- |
| `vault.json` | `Vault.open` (vytvoří, chybí-li), role složek (`FolderRoles.swift`) | JSON, viz níže |
| `settings.json` | jen čte VaultKit (`VaultSettings.swift`); aplikace ho nezapisuje, upravuje se ručně | JSON, viz níže |
| `lock-keys/<kid>.json` | LockKit při prvním zamčení | pár klíčů zamčených poznámek; verze 1 klasický (X25519), verze 2 hybridní (X-Wing, pole `suite`) ([04](04-sifrovani.md#soubory-klíčů)) |
| `locked.json` | LockKit | `{"version":1,"primaryKid":"<kid>"}` |
| `locked.json.lock` | aplikace a `n62` při prvním nastavení zámků, aplikace při změně hesla a synchronizace při zápisu souboru s klíči (`LockKeyStorage.withLock`, `Packages/LockKit/Sources/LockKit/LockStorage+Replace.swift`) | dočasný soubor `flock` |
| `locked-folders/<id>.json` | LockKit (`LockedFolders.swift`) | `{"version":1,"path":"<čitelná cesta>"}`, `id` = prvních 16 B SHA-256 normalizované cesty hexadecimálně |
| `journals/<id>.json` | VaultKit (`Journals/JournalStore.swift`) | nastavení deníku, viz [níže](#journalsidjson) |
| `views/<název>.json` | ViewsKit (`SavedViews.swift`) | `{"formatVersion":1,"name":…,"definition":"<text definice>"}`; zápis atomicky, bez symbolických odkazů |
| `lock-journal/*.json`, `lock-journal/acks/*.json` | aplikace a synchronizace (`LockJournal.swift`) | záznamy přechodů zámku a jejich potvrzení ([níže](#žurnál-zámků)) |
| `lock-pending/`, `lock-erased/`, `lock-transition.lock` | aplikace a synchronizace, jen na zařízení | rozepsané přechody zámku, zašifrované zálohy smazaných čitelných souborů (30 dní) a zámek `flock` ([16](../16-zamcene-poznamky.md#stav-žurnálu-a-příloh-f2-5)) |
| `snippets/*.css` | uživatel (aplikace na Macu je čte) | úryvky CSS pro náhled ([14](../14-temata.md)) |
| `favorites.json` | aplikace | oblíbené poznámky ([01](../01-architektura.md)) |
| `encryption-required` | `note62d encryption init` (`Tools/note62d/Sources/Note62dKit/TransportGuards.swift`) | obsahuje jen ID vaultu; značka povinného šifrovaného přenosu ([04](04-sifrovani.md#šifrovaný-přenos-note62d-adr-0008)) |
| `vault.json.lock`, `trash.lock`, `move.lock` | VaultKit | dočasné soubory `flock`, mažou se při uvolnění |

Vlastní témata jsou mimo vault, v `Application Support/Note62/Themes/` (`.note62/themes` se od #919 nečte). Soubory `workspace-<zařízení>.json` a `templates/` kód nevytváří: stav oken je v UserDefaults a šablony jsou ve složce `Templates` vaultu.

### `journals/<id>.json`

Značka, která dělá ze složky deník ([ADR 0015](../adr/0015-journals.md)). Jeden soubor na deník, `id` jako u `locked-folders/`.

```json
{ "version": 1, "path": "Cesta", "lockAfter": 60, "suggestions": true, "recordPlace": false, "agents": false }
```

| Pole | Typ | Význam |
| --- | --- | --- |
| `path` | String | složka deníku; její název je název deníku |
| `lockAfter` | Int | za kolik sekund po odchodu se chráněný deník zavře: `0`, `60`, `300` |
| `suggestions` | Bool | nabízet návrhy pro nový zápis (iPhone a iPad) |
| `recordPlace` | Bool | zapisovat místo |
| `agents` | Bool | agenti smějí číst nechráněný deník |

- Ochrana tu není: deník je chráněný, když je jeho složka v `locked-folders/`.
- Značka bez existující složky není deník. Aplikace ji přesouvá se složkou, při smazání jde se složkou do koše (`.trash/.trash-journals/`) a při obnovení se vrátí. Přejmenování mimo Note62 ji od složky odpojí.
- Neznámá `version` nebo soubor, který nejde přečíst, zavře agentům celý vault (`JournalAgentAccess`).
- Synchronizuje se. Dvě změny jedné značky se sloučí na opatrnější (`agents` a `recordPlace` jen když platí na obou stranách, kratší `lockAfter`), konfliktní kopie nevzniká.
- Zápis deníku je `.md` nebo `.md.n62lock` ve složce (kromě `attachments/`), jehož název začíná `YYYY-MM-DD` a pokračuje mezerou nebo ničím (`JournalEntryName.swift`).

### `vault.json`

`VaultManifest` (`Packages/VaultKit/Sources/VaultKit/Vault.swift`). Zapisuje se s odsazením, seřazenými klíči a `\n` na konci; neznámé klíče nejvyšší úrovně se při zápisu zachovají.

| Pole | Typ | Význam |
| --- | --- | --- |
| `vaultID` | UUID (řetězec) | identita vaultu; podle ní se hledá index, stav synchronizace a historie |
| `formatVersion` | Int | `1`; vyšší hodnotu aplikace odmítne (`unsupportedFormatVersion`) |
| `name` | String | název složky při založení |
| `folderRoles` | `{role: cesta}`, nepovinné | role `inbox`, `projects`, `areas`, `resources`, `archive`, `journal` → složka vaultu |
| `unusedRoles` | `[role]`, nepovinné | role, které uživatel vypnul („Nepoužívat“) |
| `localTaskFolders` | `[cesta]`, nepovinné | složky s rolí „Úkoly jen v poznámkách“ (libovolný počet; úkoly poznámek v nich a v podsložkách nejsou v přehledech) |
| `homePage` | `{kind, path}`, nepovinné | úvodní stránka vaultu: `kind` je `note` (s `path` poznámky) nebo `daily` (dnešní denní poznámka) |

Cesta role musí být relativní, ne kořen, bez `.`, `..` a skrytých částí. Pokud dvě role ukazují na stejnou složku, vyhraje první v pořadí `FolderRole.allCases`.

### `settings.json`

`VaultSettings` (`Packages/VaultKit/Sources/VaultKit/VaultSettings.swift`). Chybějící nebo poškozený soubor znamená výchozí hodnoty, nebezpečná hodnota (absolutní, skrytá, `..`) se nahradí výchozí po jednotlivých klíčích, soubor nad 1 MB se ignoruje.

| Klíč | Výchozí | Význam |
| --- | --- | --- |
| `dailyFolder` | `"Journal"` (`""` = kořen) | složka denních poznámek; má-li vault roli Denní poznámky, platí role |
| `dailyFormat` | `"YYYY-MM-DD"` | název denní poznámky; tokeny `YYYY YY MM M DD D HH H mm ss`, `[doslovně]`, `/` vytváří podsložky |
| `dailyTemplate` | – | šablona denní poznámky (cesta ve vaultu nebo název šablony) |
| `templatesFolder` | `"Templates"` | složka šablon |
| `ignore` | `[]` | vzory ignorovaných cest |

## Koš (`.trash`) a jeho rejstřík

**Umístění.** `<vault>/.trash/`, vedle `.note62/`, ne v ní (`Vault.trashFolderName`). Strom, sledování, index i synchronizace ji ignorují. Koš je místní pro zařízení.

**Co se do koše dostane:** poznámka nebo složka přesunutá do koše z aplikace (`VaultSession.moveToTrash`; Mac `Apps/Note62-macOS/ItemTrashing.swift`, `NoteActions.swift`, iOS `Apps/Note62-iOS/ItemActions.swift`), soubory, které smazala synchronizace (vzdálené smazání, `SyncEngine` → `local.trash`), a kopie konfliktů po vyřešení „Ponechat moje“ / „Ponechat vzdálené“ (`SyncEngine+Conflicts.swift`).

**Přesun do koše** (`Vault.moveToTrash(_:at:)`, `Vault+Move.swift`): relativní cesta se zachová (`Notes/a.md` → `.trash/Notes/a.md`); při kolizi se přidá číslo od 2 (`a 2.md`), nejvýš 10 000 pokusů. Role přesunuté složky se odeberou. Záznam do rejstříku se zapíše **před** přejmenováním.

**Rejstřík** (`TrashLedger`, `Packages/VaultKit/Sources/VaultKit/TrashLedger.swift`) – dva soubory v kořeni `.trash/` s vyhrazenými jmény:

- `.trash/.trash-times.json` – snímek, `formatVersion = 1`:

  ```json
  { "version": 1,
    "moved": { "<složená cesta>": { "time": 1765000000.0, "identity": { "device": 0, "inode": 0, "stamp": 0 } } },
    "seen":  { "<složená cesta>": { … } } }
  ```

  `time` je Unix čas v sekundách, `stamp` čas změny souboru v nanosekundách (u složky 0). Klíče jsou cesty pod kořenem vaultu včetně `.trash/` ve tvaru `VaultPath.folded`.
- `.trash/.trash-times.log` – připisovaný log (`O_APPEND`); každý řádek začíná `\n` a je kompaktní JSON s klíči `p` (cesta), `t` (čas), `i` (identita), `x` (zapomenout cestu a vše pod ní). Nečitelné řádky se přeskočí.

Pravidla: okamžik vyhození = max(`moved` nejbližšího předka nebo sebe, `seen` této cesty); neznámá položka dostane „poprvé viděno teď“; záznam s jinou identitou, než má soubor na cestě, se zahodí. Chyba může položku jen „omladit“, nikdy zestárnout. Snímek s jinou verzí se nepoužije a nepřepíše. Log nad 1 MiB se při další práci pod zámkem složí do snímku.

**Výpis, mazání, obnova:**

- `listTrash(now:)` vrací jen soubory (ne složky), nejnovější první: `path` (začíná `.trash/`), `kind`, `size`, `device`, `inode`, `trashedAt`.
- `deleteFromTrash` maže po 500 položkách pod `.note62/trash.lock`; před každým smazáním znovu ověří zařízení, inode, druh, velikost a okamžik z rejstříku.
- `restoreFromTrash` drží zámek rolí i koše, přejmenuje bez přepsání (cíl existuje → `alreadyExists`), vytvoří chybějící složky a vrátí roli, pokud je volná. Obnova z prohlížeče koše při kolizi obnoví jako `název (obnoveno).md`, případně `název (obnoveno 2).md` (`VaultTrash`, `Packages/SharedUI/Sources/SharedUI/TrashModel.swift`).
- **Vysypání po lhůtě:** `VaultTrash.retentionDays = 30` (`Packages/SyncKit/Sources/SyncKit/History/VaultTrash.swift`); aplikace ho spouští při otevření vaultu nejvýš jednou za 24 h (`trashSweepInterval = 86400`, `Packages/SharedUI/Sources/SharedUI/VaultSession+Trash.swift`).

## Žurnál zámků

`.note62/lock-journal/<čas>-<zařízení>-<UUID>.json` (`LockJournalRecord`, `Packages/LockKit/Sources/LockKit/LockJournal.swift`): záznam o zamčení nebo odemčení, podle kterého ostatní zařízení smažou čitelný soubor natrvalo místo do koše. Zařízení si zpracované záznamy potvrzuje v `acks/<zařízení>.json`. Žurnál zpracovává synchronizace (`Packages/SyncKit/Sources/SyncKit/SyncEngine+LockJournal.swift`) před ostatními soubory. Pravidla, obnova po pádu a omezení jsou v [16](../16-zamcene-poznamky.md#stav-žurnálu-a-příloh-f2-5).

## Index

**Umístění.** `Application Support/Note62/<vaultID>/index/index.sqlite` (+ `-wal`, `-shm`) – `VaultIndex.defaultDirectory(for:)` (`Packages/IndexKit/Sources/IndexKit/VaultIndex.swift`). Přestavění maže jen tyto tři soubory. `note62d` a `note62-mcp` mohou adresář změnit (`index_dir`, `--index-dir`).

**Otevření.** WAL přes `DatabasePool`, čekání na zámek 10 s, na zapisovacích spojeních `PRAGMA synchronous = NORMAL` a `PRAGMA secure_delete = ON`. Sonda ověří FTS5 s `unicode61 remove_diacritics 2` (jinak `missingCapability`). Kontrola: `PRAGMA quick_check(1)`, migrace, tabulka `meta` musí mít `format = "note62-index"`, `contentVersion = "14"` a `vaultID`. Jakákoli neshoda nebo poškození databázi smaže a vytvoří znovu; v režimu jen pro čtení se nepřestavuje (`unavailable`).

**Migrace** (`Packages/IndexKit/Sources/IndexKit/Schema.swift`): `v1` (základ) a `v2` (sémantické hledání a text příloh). `Schema.contentVersion = 10` se zvyšuje, když se mění, co se z poznámek vytahuje.

### Tabulky

```mermaid
erDiagram
    notes ||--o{ aliases : má
    notes ||--o{ headings : má
    notes ||--o{ links : "z poznámky"
    notes ||--o{ tags : má
    notes ||--o{ tasks : má
    notes ||--o{ chunks : "v2"
    chunks ||--|| chunk_vectors : "v2"
    links }o--o| notes : "cíl"
    notes ||--o{ pending_hints : má
```

| Tabulka | Sloupce | Indexy a poznámky |
| --- | --- | --- |
| `meta` | `key` PK, `value` (WITHOUT ROWID) | klíče `format`, `contentVersion`, `vaultID`, `chunksPending`, `embeddingModel` |
| `notes` | `id` PK, `uid` UNIQUE (UUID poznámky), `path`, `path_key` UNIQUE (NFC), `path_fold`, `name_key`, `title`, `mtime`, `size`, `hash` (SHA-256), `frontmatter` (JSON) | `notes_name(name_key)`, `notes_hash(hash)` |
| `aliases` | `note_id` FK, `alias`, `key` | `aliases_note`, `aliases_key` |
| `notes_fts` | FTS5 `(title, body)`, `tokenize = 'unicode61 remove_diacritics 2'`, `rowid` = `notes.id` | tělo je text v NFC |
| `headings` | `note_id`, `ordinal`, `level`, `text`, `line` | `headings_note` |
| `links` | `id` PK, `from_note` FK, `ordinal`, `kind` (`wikilink`/`embed`/`markdown`/`image`), `to_note`, `target_raw`, `target_key`, `name_key`, `heading`, `block_id`, `line`, `target_note` FK (SET NULL), `target_attachment`, `ambiguous` | `links_from`, `links_target`, `links_name`; `v2` přidává `links_attachment` |
| `tags` | `note_id`, `tag` (klíč malými), `name` (jak je napsaný), `line` | `tags_tag`, `tags_note` |
| `tasks` | `id` PK, `task_id` UNIQUE, `note_id` FK, `ordinal`, `line`, `status` (`" "`, `"@"`, `"~"`, `"x"`/`"X"`, `"-"`), `text`, `due`, `has_time`, `priority` (1–3), `recurrence`, `done_date`, `tags` (JSON), `block_id`, `source` (celý řádek), `parent_line`, `subtask_count`, `done_subtask_count`, `needs_context` | `tasks_note`, `tasks_status` |
| `orphan_tasks` | `seq`, `task_id` UNIQUE, `key` (SHA-256 klíče úkolu), `removed_at` | přenos identity při vyjmutí a vložení mezi poznámkami |
| `pending_tasks` | `seq`, `task_id` UNIQUE, `key` | – |
| `pending_hints` | `seq`, `note_id` FK, `line`, `key`, `task_id`, `created_at` | nápovědy identity od aplikace |
| `removed_notes` | `uid` PK, `hash`, `removed_at` | přesun poznámky = smazání + vytvoření se stejným obsahem zachová `uid` |
| `attachments` | `path`, `path_key` PK, `path_fold`, `name`, `name_key`, `size`, `mtime`, `hash` (zatím vždy NULL), `kind` | `attachments_name` |
| `issues` | `path_key`, `path`, `kind`, `message`, `mtime`, `size`; PK (`path_key`, `kind`) | problémy: `symbolicLink`, `unreadable`, `notUTF8`, `duplicateDirectory`, `invalidFrontmatter` |
| `chunks` (v2) | `id`, `note_id` FK, `ordinal`, `line`, `heading`, `text`, `text_hash` | úseky pro sémantické hledání (dělení u nadpisů, nejvýš 700 znaků) |
| `chunk_vectors` (v2) | `chunk_id` PK FK, `vector` BLOB | 4 B měřítko + jeden Int8 na složku |
| `attachment_text` (v2) | `id`, `path_key` UNIQUE, `mtime`, `size`, `source`, `text`, `words` (v4) | OCR obrázků a text PDF, počet slov |
| `attachment_fts` (v2) | FTS5 `(text)`, stejný tokenizér | – |
| `chunk_failures` (v3) | `chunk_id` PK FK | úseky, které model odmítl, aby se nezkoušely znovu |
| `badges` (v7) | `note_id` FK, `text`, `color` | štítky poznámek (`badges_note`) |

Klíče úkolů v `orphan_tasks`, `pending_tasks` a `pending_hints` jsou jen otisky SHA-256, aby se text úkolů ze zamčených poznámek do indexu nedostal (`TaskIdentity.swift`).

### Co se indexuje a jak

- **Název:** `title` z frontmatteru, jinak první H1, jinak jméno souboru bez `.md`. Dále frontmatter jako JSON, aliasy, tělo, nadpisy, odkazy (bez externích URL), tagy (i z frontmatteru), úkoly, úseky.
- Neplatný frontmatter je problém `invalidFrontmatter`, poznámka se indexuje; poznámka mimo UTF-8 je problém `notUTF8` a neindexuje se.
- **Inkrementálně** (`VaultIndexer.run`): disk se porovná se snímkem databáze; poznámka se znovu čte, když se liší `mtime` nebo `size` (nebo při hloubkové synchronizaci). Shodný SHA-256 obsahu znamená jen aktualizaci času a velikosti. Parsování běží paralelně, zápis po dávkách 200 v transakcích, pak sladění úkolů mezi poznámkami.
- **Identita úkolu:** s ID bloku `<uid poznámky>^<id>`, jinak UUID přidělené párováním starých a nových úkolů v pořadí: ID bloku, nápověda aplikace, nezměněné uzavřené úkoly, dokončená opakování, stejný celý klíč, stejný text, stejný řádek a podobný text, stejné pořadí a podobný text.
- **Hledání** (`FTSQuery`, `VaultIndex+Queries.swift`): slova oddělená mezerami (všechna povinná), `"fráze"`, poslední slovo jako předpona. Operátory FTS (`OR`, `NOT`, `NEAR`) nejsou dostupné, vše se uzavírá do uvozovek. Velikost písmen a diakritika se ignorují. Řazení `bm25(notes_fts, 5.0, 1.0)` (název má váhu 5). Hybridní hledání slučuje fulltext, sémantické hledání a přílohy podle pořadí (`1/(60+pozice)`).
- Při zamčení poznámky aplikace zavolá `scrub()` (FTS `optimize` a `wal_checkpoint(TRUNCATE)`), aby text nezůstal ve volných stránkách databáze (`VaultSession+Index.swift`).

## Stav synchronizace

**Umístění** (`Packages/SharedUI/Sources/SharedUI/Sync/SyncBackend.swift`, `SyncAccount.swift`):

- `Application Support/Note62/<vaultid>/sync/account.json` – nastavení účtu bez tajemství.
- `Application Support/Note62/<vaultid>/sync/state-<prvních 16 hex SHA-256("<druh>\n<uživatel nebo access key>")>/` – stav pro konkrétní server a účet: `state.json` a `base/<sha256>` (základní obsah `.md` souborů pro třícestné sloučení).

**`state.json`** (`SyncState`, `Packages/SyncKit/Sources/SyncKit/SyncState.swift`; zápis atomicky se seřazenými klíči, ukládá se každých 20 operací, při chybě a na konci běhu):

| Pole | Význam |
| --- | --- |
| `formatVersion` | `1`; vyšší verze = chyba `unsupportedStateVersion`, nečitelný soubor = začít znovu |
| `remoteIdentifier` | identifikátor úložiště (`WebDAV`: URL bez přihlašovacích údajů; S3: `s3:<host>/<bucket>/<prefix>`; šifrované: `<vnitřní>#n62enc:<vaultID>`); jiný = reset stavu, s výjimkou přechodu téhož úložiště na šifrovanou vrstvu (`SyncEngine.carriesOver`, `SyncEngine+CarriedState.swift`), kdy se stav převezme, pokud úplný výpis obsahuje všechny známé soubory |
| `remoteToken` | kurzor změn (jen `note62d`) |
| `remoteTokenScope` | `"2|<max. velikost>|<vzory>"`; při změně filtru se kurzor zahodí |
| `entries` | cesta → `SyncBaseEntry` |
| `conflicts` | seznam `SyncConflict` |

`SyncBaseEntry`: `hash` (SHA-256), `size`, `modified` (místní čas změny; `-1` = nedůvěryhodné, příště se přečte obsah), `remoteVersion` (ETag, nebo `lm:<Last-Modified>|<velikost>`), `recordedAt`, `remoteRacy`.

`SyncConflict`: `id`, `path`, `copyPath`, `baseHash`, `localHash`, `remoteHash`, `createdAt`, `device`, `resolution`, `resolvedAt`, `resultHash`. Vyřešený konflikt se drží 30 dní (lze ho vrátit).

Náhrobky smazaných souborů se nevedou: cesta, která chybí na obou stranách a nemá záznam, neznamená nic. Smazání pozná engine jen podle záznamu v `entries`. Proto stav synchronizace nemažte jako mezipaměť: bez něj se nepřenesená smazání vrátí (viz [Co jde smazat](#co-jde-smazat)).

**`account.json`** (`SyncAccount`): `kind` (`webDAV`/`s3`), `isEnabled`, `webDAVURL`, `s3Endpoint`, `s3Region`, `s3Bucket`, `s3Prefix`, `s3PathStyle`, `webDAVProfile`, `s3Profile` (naměřené vlastnosti serveru), `protection` (`full`/`partial`/`none`), `testedAt`, `customHeaderNames`, `isEncrypted`, `recoveryKeyPending`. URL s přihlašovacími údaji se odmítne.

### Historie verzí

`Application Support/Note62/<vaultid>/history/` (`FileVersionHistoryStorage`, `Packages/SyncKit/Sources/SyncKit/History/`): `index.json` (`{"formatVersion":1,"versions":[…]}`) a `blobs/<sha256>` (obsah jednou na hash, nekomprimovaný). Verze má `id`, `path`, `hash`, `size`, `date`, `reason` (`replacedByRemote`, `deletedByRemote`, `replacedByMerge`, `saved`, `beforeRestore`, `beforeConflictResolution`, `conflictLocal`, `conflictRemote`, …), `device` a u zápisu klienta s vlastním tokenem jeho jméno `client`. Ředění `HistoryRetention`: vše 7 dní, pak jedna denně do 30 dní, jedna týdně do 365 dní.

## Data mimo vault

### Application Support

`Application Support/Note62/<vaultID>/`:

| Podsložka | Obsah | Zdroj |
| --- | --- | --- |
| `index/` | index SQLite | `VaultIndex.defaultDirectory` |
| `sync/` | `account.json`, `state-…/` | `VaultSupportFolders.sync` |
| `history/` | historie verzí | `VaultSupportFolders.history` |
| `agent-history.noindex/` | konverzace agenta: `<id>.json`, `<id>.meta`, u konverzací se zamčenou poznámkou `<id>.json.n62lock`; vyloučené ze zálohy | `Packages/SharedUI/Sources/SharedUI/AgentHistory/AgentHistoryStore.swift` |
| `Note62/Themes/` (o úroveň výš) | vlastní témata pro celé zařízení | `Apps/Note62-macOS/AppearanceSupport.swift` |

Poznámka k názvu složky: `index/` a `agent-history.noindex/` používají `UUID.uuidString` (velká písmena), `sync/` a `history/` `uuidString.lowercased()`. Na výchozím APFS bez rozlišení velikosti písmen je to stejná složka; na souborovém systému s rozlišením (Linux) by to byly dvě.

### UserDefaults

| Klíč | Obsah | Zdroj |
| --- | --- | --- |
| `vaults.recent`, `vaults.last` | nedávné vaulty (záložky s bezpečnostním rozsahem) | `SharedUI/VaultLibrary.swift` |
| `workspace.<vaultUUID>` | karty, historie navigace, rozbalené složky (JSON) | `SharedUI/WorkspaceState.swift` |
| `notes.recent.<vaultUUID>` | nedávno otevřené poznámky | `SharedUI/VaultSession+Index.swift` |
| `trash.swept.<vaultUUID>` | poslední vysypání koše | `SharedUI/VaultSession+Trash.swift` |
| `taskGrouping.<druh>` | seskupení v pohledu úkolů | `SharedUI/TaskViewModel.swift` |
| `taskNotifications.enabled`, `.withoutTime`, `.defaultTime`, `.snoozeMinutes` | notifikace úkolů | `SharedUI/TaskNotificationPreferences.swift` |
| `appearanceSettings` | vzhled a témata | `SharedUI/AppearanceModel.swift` |
| `agentSettings`, `agentSettings.vault.<uuid>` | nastavení agenta (globální a pro vault) | `SharedUI/AgentSettingsModel.swift` |
| `mcpServerEnabled`, `mcpServerPort` | server MCP | `SharedUI/McpServerModel.swift` |
| `lockIdleMinutes` | zamknutí po nečinnosti (výchozí 5) | `SharedUI/DeviceLockServices.swift` |
| `editorFontSize` | velikost textu | `Packages/SharedUI/.../GeneralPreferences.swift` |
| `appLanguage` | jazyk aplikace | `Apps/Note62-macOS/AppLanguage.swift` |

### Keychain

Všechny položky jsou v Data Protection Keychainu a **nesynchronizují se** přes iCloud Keychain, s jedinou výjimkou: `com.note62.sync.key.shared`, když uživatel zapne sdílení klíče vaultu.

| Služba (`kSecAttrService`) | Účet | Obsah | Přístupnost | Zdroj |
| --- | --- | --- | --- | --- |
| `com.note62.lock-key` | `<kid>` | soukromý klíč zamčených poznámek (32 B) | `WhenUnlockedThisDeviceOnly` + `.biometryCurrentSet` | `SharedUI/DeviceLockServices.swift` |
| `com.note62.sync.key` | `<vaultid>` | klíč šifrování vaultu | `AfterFirstUnlockThisDeviceOnly` | `SharedUI/Sync/SyncEncryption.swift` |
| `com.note62.sync.key.shared` | ID z hlavičky šifrovaného vaultu | sdílená kopie klíče vaultu, jen po zapnutí v nastavení | `AfterFirstUnlock`, synchronizovaná | `SharedUI/Sync/VaultKeySharing.swift` |
| `com.note62.sync` | `<vaultid>`, `<vaultid>.headers` | přihlášení k serveru (JSON), hodnoty vlastních hlaviček | `AfterFirstUnlockThisDeviceOnly` | `SharedUI/Sync/KeychainSyncCredentialStore.swift` |
| `com.note62.mcp` | `server-token` | token serveru MCP v aplikaci | `AfterFirstUnlockThisDeviceOnly` | `Packages/MCPKit/Sources/MCPKit/MCPToken.swift` |
| `com.note62.agent` | např. `anthropic-api-key`, `acp.<agent>.<proměnná>`, `acp-remote.<rozsah>.<id>.token` | klíče API, proměnné ACP agentů, tokeny vzdálených agentů | `AfterFirstUnlockThisDeviceOnly` (aplikace vytváří `KeychainSecretStore()` s `synchronizable = false`) | `Packages/AgentKit/Sources/AgentKit/SecretStore.swift` |

## Formáty souborů

### `.n62lock`

Textový soubor o třech řádcích (`Packages/LockKit/Sources/LockKit/LockFormat.swift`):

```
N62LOCK 1
{"alg":"AES-256-GCM","kid":"<kid>","wrap":"HPKE-X25519|HPKE-XWING","encKey":"<base64>","nonce":"<base64>"}
<base64(šifrový text || tag 16 B)>
```

Pole a kryptografie jsou v [04 – Šifrování](04-sifrovani.md#formát-n62lock).

### `n62-vault.json`

Hlavička šifrovaného vaultu v kořeni vzdáleného úložiště (čitelný JSON, bez tajemství): `format`, `version`, `vaultID`, `cipher`, `keyCheck`, `kdf`, `passwordWrap`, `recoveryWrap`. Pole po poli v [04](04-sifrovani.md#hlavička-n62-vaultjson).

### Konfigurace `note62d`

TOML (`Tools/note62d/Sources/Note62dKit/ServerConfiguration*.swift`, vlastní parser `TOML.swift`), vzor `Tools/note62d/note62d.example.toml`. Neznámé klíče jsou chyba. Proměnné prostředí `NOTE62D_*` mají přednost před souborem; prázdná proměnná se bere jako nenastavená.

| Klíč | Proměnná | Výchozí | Význam |
| --- | --- | --- | --- |
| `[vault] path` | `NOTE62D_VAULT` | povinné (nebo `[[vaults]]`) | složka vaultu; musí mít `.note62/vault.json`, pokud není `allow_init` |
| `[vault] index_dir` | `NOTE62D_INDEX_DIR` | `Application Support/Note62/<vaultID>/index` | složka indexu |
| `[vault] state_dir` | `NOTE62D_STATE_DIR` | `note62d` vedle výchozího indexu, nebo `<index>-state` | `history/`, `audit.log`, `write.lock`, `history.lock`, `encryption/` |
| `[vault] exclude` | `NOTE62D_EXCLUDE` (čárky) | `[]` | složky skryté pro MCP, iCal i WebDAV |
| `[vault] allow_init` | `NOTE62D_ALLOW_INIT` | `false` | otevřít složku, která ještě není vault; platí pro všechny vaulty instance |
| `[[vaults]]` | – | – | víc vaultů: `name` (`[a-z0-9_-]`, 1–64 znaků; vyhrazené `v`, `healthz`, `mcp`, `ical`, `dav`), `path`, `index_dir`, `state_dir`, `exclude`, `encryption_key_file`, `encryption_required`, `encryption_header_writes`, `allow_init` (jen pro tento vault) |
| `[server] host` / `port` | `NOTE62D_HOST` / `NOTE62D_PORT` | `127.0.0.1` / `8062` | adresa a port |
| `[server] timezone` | `NOTE62D_TIMEZONE` | `UTC` | časové pásmo pro „dnes“ a kalendáře |
| `[server] allowed_origins` | `NOTE62D_ALLOWED_ORIGINS` | `[]` | povolené hlavičky `Origin` navíc |
| `[server] trust_forwarded_headers` | `NOTE62D_TRUST_FORWARDED` | `false` | věřit `X-Forwarded-Prefix` |
| `[server] public_path` | `NOTE62D_PUBLIC_PATH` | `""` | předpona cesty za proxy |
| `[server] token_store` | `NOTE62D_TOKEN_STORE` | – | soubor tokenů spravovaných příkazem `note62d tokens`; mimo vaulty |
| `[dav] enabled` | `NOTE62D_DAV` | `false` | WebDAV server |
| `[dav] max_request_bytes` | `NOTE62D_DAV_MAX_REQUEST_BYTES` | 104 857 600 | největší soubor v jednom `PUT` |
| `[audit] max_bytes`, `keep` | `NOTE62D_AUDIT_MAX_BYTES` | 5 MiB, 5 | rotace `audit.log` |
| `[limits] history_max_bytes` | `NOTE62D_HISTORY_MAX_BYTES` | 256 MiB | strop historie verzí zápisů agentů |
| `[limits] max_pending_proposals`, `max_pending_proposal_bytes` | – | 20, 4 MiB | návrhy v `Inbox/` na token |
| `[limits] writes_per_minute` | `NOTE62D_WRITES_PER_MINUTE` | 60 | zápisy na token (0 = bez limitu) |
| `[limits] notify_connections_per_token` | – | 8 | otevřené WebSockety oznámení |
| `[encryption] key_file` | `NOTE62D_ENCRYPTION_KEY_FILE` | `<state>/encryption/vault.key` | absolutní cesta mimo vaulty |
| `[encryption] required` | `NOTE62D_ENCRYPTION_REQUIRED` | `false` | povinný šifrovaný přenos |
| `[encryption] header_writes` | `NOTE62D_ENCRYPTION_HEADER_WRITES` | `true` | smí klient přepsat hlavičku (změna hesla) |
| `[monitoring] metrics`, `token`, `healthz_public` | `NOTE62D_METRICS`, `NOTE62D_METRICS_TOKEN`, `NOTE62D_HEALTHZ_PUBLIC` | `false`, –, `true` | `/metrics` a `/healthz` |
| `[rate_limit] requests_per_minute` | `NOTE62D_REQUESTS_PER_MINUTE` | 600 | MCP na token |
| `[rate_limit] dav_requests_per_minute` | `NOTE62D_DAV_REQUESTS_PER_MINUTE` | 6000 | WebDAV na token |
| `[rate_limit] feed_requests_per_minute` | – | 60 | na kanál iCal |
| `[rate_limit] failed_logins`, `failed_login_window_seconds`, `lockout_seconds` | `NOTE62D_FAILED_LOGINS` | 20, 600, 300 | zablokování klienta po chybných tajemstvích |
| `[rate_limit] trusted_proxies` | `NOTE62D_TRUSTED_PROXIES` | `[]` | proxy, jejichž `X-Forwarded-For` se bere |
| `[[tokens]]` | `NOTE62D_TOKENS` = `název[@v1+v2][#mcp+dav+acp]:oprávnění:tajemství,…` | – | `name`, `token`, `permission` (`read`/`write`/`propose`, výchozí `read`), `vaults`, `scopes` (`mcp`/`dav`/`acp`, výchozí `[mcp]`); `propose` s `dav` ani s `acp` nejde |
| `[acp] work_dir` | – | dočasná složka systému | kde vznikají pracovní kopie relací vzdálených agentů; nesmí ležet ve vaultu (`ACPHost.swift`) |
| `[acp] connections`, `connections_per_token` | – | 4, 2 | souběžné relace celkem a na token |
| `[acp] configure_timeout_seconds`, `terminate_grace_seconds` | – | 10, 5 | čekání na `configure`; doba mezi SIGTERM a SIGKILL skupiny procesů agenta |
| `[acp] max_snapshot_files`, `max_snapshot_bytes`, `max_file_bytes` | – | 50 000, 512 MiB, 8 MiB | limity pracovní kopie (větší vault relaci odmítne, větší soubor se přeskočí) |
| `[acp] max_changes_per_sync`, `max_changes_per_session`, `max_deletes_per_sync` | – | 500, 5000, 50 | limity zápisu zpět do vaultu |
| `[[acp.agents]]` | – | – | `name`, `command`, `args` (`{cwd}` = pracovní složka), `env`, `pass_env` (bez `NOTE62D_*`), `vaults`, `default`; `isolated` se ještě načte, ale nic nedělá (agent běží s právy uživatele serveru) – `ACPConfiguration.swift` |
| `[[ical.feeds]]` | `NOTE62D_ICAL_FEEDS` = `název:tajemství,…` | – | `name`, `token`, `vault`, `folder`, `tag`, `tags`, `exclude_tags`, `event_minutes` (15), `alarm_minutes`, `completed_days`, `basic_auth` |

Tajemství musí mít aspoň 20 znaků (nebo `sha256:<64 hex>`), nesmí začínat `change-me`, obsahovat `/` ani mezery a musí být unikátní napříč tokeny, kanály a tokenem monitoringu.

**Soubor tokenů** (`token_store`, `Tools/note62d/Sources/Note62dKit/TokenStore.swift`): JSON `{"version":1,"tokens":[{"name","digest","permission","vaults","scopes","created","revoked"?}]}`, práva `0600`, ukládají se jen otisky SHA-256. Server ho čte nejvýš jednou za sekundu, takže odvolání platí hned. Při prvním startu bez tokenů vytvoří token `first` a jeho tajemství zapíše do `first-token.txt` vedle souboru.

**Stavová složka `note62d`**: `history/` (verze přepsané agenty), `audit.log` (JSON řádky, bez textu poznámek, rotace), `write.lock` a `history.lock` (sdílené s `note62d restore`), u šifrovaného přenosu `encryption/` (`vault.key`, `n62-vault.json`, `n62-vault.json.original`, `headers/`, `headers.seen`, `header.lock`, `probe/`).
