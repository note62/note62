# n62

Příkazová řádka nad jádrem Note62 (`VaultKit`, `IndexKit`, `TasksKit`, `LockKit`): testovací nástroj fáze 1 a základ headless provozu (`docs/15-plan-praci.md`). Běží na macOS i Linuxu (jen Foundation a balíčky jádra).

```sh
swift build -c release --package-path Tools/n62
Tools/n62/.build/release/n62 --help
swift test --package-path Tools/n62
```

## Příkazy

| Příkaz | Co dělá |
| --- | --- |
| `n62 index <vault> [--deep] [--rebuild]` | postaví nebo aktualizuje index, vypíše statistiku a problémy (`--deep` čte a hashuje všechny poznámky, `--rebuild` začne od nuly) |
| `n62 index <vault> --check` | index nemění (musí existovat): porovná jeho poznámky s čerstvým průchodem vaultem a vypíše rozdíl jen s cestami a důvodem; nejde s `--deep` a `--rebuild` |
| `n62 search <vault> "dotaz" [--limit N] [--folder F] [--whole-words]` | fulltext v názvech a textech; na velikosti písmen a diakritice nezáleží, `"citát"` je fráze |
| `n62 tasks <vault> <pohled> [volby]` | pohledy na úkoly (docs/07) |
| `n62 links <vault> --broken` | nevyřešené a nejednoznačné odkazy |
| `n62 lock <soubor> [--vault V] [--keep]` | `Poznámka.md` → `Poznámka.md.n62lock` (docs/16) |
| `n62 unlock <soubor.n62lock> [--vault V] [--keep]` | `Poznámka.md.n62lock` → `Poznámka.md` |

Společné volby příkazů nad vaultem (`index`, `search`, `tasks`, `links`):

- `--json` – výstup jako jeden JSON dokument (schéma níže).
- `--index-dir <složka>` – kde leží databáze indexu. Výchozí je místo podle `docs/01`: `Application Support/Note62/<vaultID>/index/` (na Linuxu `~/.local/share/Note62/<vaultID>/index/`). Složka musí patřit jen indexu.
- `--no-sync` (kromě `index`) – nic neskenovat, číst index tak, jak je (musí existovat). Bez této volby se index před čtením doplní o změny na disku, takže výsledek vždy odpovídá souborům.

`n62` otevře složku jako vault, tedy jako aplikace vytvoří `.note62/vault.json`, pokud chybí.

### Pohledy na úkoly

`today`, `overdue`, `upcoming`, `in-progress`, `postponed`, `no-date`, `tag` (vyžaduje `--tag`), `done`.

| Volba | Význam |
| --- | --- |
| `--today YYYY-MM-DD` | pro který den se pohled počítá |
| `--time-zone Europe/Prague` | časové pásmo, které určuje, co je „dnes“ (výchozí: pásmo počítače). Termíny úkolů jsou časy na zdi bez pásma a nepřevádějí se. Nelze spolu s `--today` |
| `--folder F`, `--tag T`, `--priority low\|medium\|high` | filtry |
| `--include done`, `--include cancelled` | rozšíření o další stavy (opakovatelné) |
| `--limit N` | nejvýš N úkolů |
| `--upcoming-days N`, `--done-days N` | okno pohledů `upcoming` (14) a `done` (7) |

### Zamykání

- Klíče vaultu jsou v `.note62/locked.json` a `.note62/lock-keys/`. Vault se hledá od složky souboru nahoru (první složka s `.note62`), jinak ho určí `--vault`.
- `lock` nepotřebuje heslo, stačí veřejný klíč. **Poprvé** (vault bez klíčů) vytvoří pár klíčů a zeptá se na **nové heslo**. Bez hesla jsou zamčené poznámky nenávratně ztracené, klíč pro obnovení `n62` zatím nenastavuje.
- Výstup se zveřejní výlučně (dočasný soubor s právy 0600 a `link(2)`): existující cíl se nikdy nepřepíše, ani když vznikne po kontrole, např. při zadávání hesla. Před smazáním vstupu se zapsaný soubor přečte zpět a porovná a vstup se znovu přečte: pokud se mezitím změnil (např. synchronizací při zadávání hesla), nesmaže se, výstup zůstane a příkaz skončí chybou.
- Po zamknutí se poznámka odstraní z existujícího indexu (text, nadpisy, odkazy, úkoly), aby nešla najít bez hesla (`--index-dir` jako u `index`; index, který neexistuje, se nezakládá). Při `--keep` zůstává prostý text i v indexu. První vytvoření klíčů je serializované zámkem `flock` (`.note62/locked.json.lock`) a po jeho získání se klíče načtou znovu, takže souběžná první zamknutí skončí s jedním párem.
- Heslo je v paměti procesu jako `String`, kterou Swift nejde spolehlivě vynulovat; chybové hlášky neobsahují heslo ani text poznámky.
- Vstupní soubor se po zápisu výstupu smaže (`--keep` ho ponechá). Smazání nepřepisuje bloky na disku a nemaže kopie v historii, synchronizaci ani zálohách (docs/16).
- **Heslo se nikdy nepředává argumentem** (je vidět v seznamu procesů a v historii shellu). Zdroje: proměnná prostředí `N62_PASSWORD` (pro skripty a testy), jinak terminál bez ozvěny (nové heslo se ptá dvakrát) nebo jeden řádek ze standardního vstupu: `echo "$HESLO" | n62 unlock Poznámka.md.n62lock`.
- Poškozený nebo cizí zamčený soubor se odmítne dřív, než se zeptá na heslo; špatné heslo končí chybou a soubory zůstanou beze změny.

## Návratové kódy a chyby

| Kód | Význam |
| --- | --- |
| 0 | v pořádku (i prázdný výsledek hledání, bez nalezených odkazů apod.; „nic nenalezeno“ jde na standardní chybový výstup) |
| 1 | příkaz selhal: neexistující vault, špatné heslo, poškozený soubor, chybějící index při `--no-sync` |
| 2 | špatné použití: neznámý příkaz nebo volba, chybějící argument, neplatné datum nebo pásmo |

Chyby jdou vždy na standardní chybový výstup jako `n62: error: <zpráva>` (i s `--json`), na standardním výstupu je jen výsledek. Texty zpráv jsou anglicky. Texty z vaultu se v čitelném výstupu zbavují řídicích znaků (kvůli terminálu), v JSON zůstávají beze změny.

## Výstup `--json`

Jeden dokument (JSON objekt) na řádek, klíče seřazené abecedně. Každý má `schemaVersion` (teď `1`) a `command`. Nová pole se mohou přidat bez změny verze; nekompatibilní změna zvýší `schemaVersion`. Pole se `null` hodnotou se vynechávají. Řádky (`line`) jsou číslované od 1, jako v editoru.

`index`:

```json
{"schemaVersion":1,"command":"index","vault":{"id":"<UUID>","name":"vault","path":"~/vault"},
 "indexPath":"<soubor databáze>","rebuilt":false,"rebuildReason":"<jen když se index postavil znovu>",
 "report":{"added":42,"updated":0,"moved":0,"removed":0,"problems":1,"attachmentsChanged":10,"durationSeconds":0.06},
 "stats":{"notes":42,"attachments":10,"links":118,"unresolvedLinks":9,"tags":29,"tasks":207,"issues":1},
 "issues":[{"path":"format/Frontmatter neplatny.md","kind":"invalidFrontmatter","message":"…"}]}
```

`unresolvedLinks` počítá i nejednoznačné odkazy. `kind` problému: `symbolicLink`, `unreadable`, `notUTF8`, `duplicateDirectory`, `invalidFrontmatter`.

`index --check` (výstup bez obsahu poznámek):

```json
{"schemaVersion":1,"command":"index","check":true,"vault":{"id":"<UUID>","name":"vault","path":"~/vault"},
 "indexPath":"<soubor databáze>","indexNotes":42,"diskNotes":41,"indexNotesInHiddenFolders":3,"consistent":false,
 "differences":[{"path":"Stara.md","side":"indexOnly","reason":"missing"}]}
```

`side` je `indexOnly` (řádek v indexu, který čerstvý průchod nenašel) nebo `diskOnly` (poznámka na disku, kterou index nemá). `reason`: `missing` (na cestě nic není), `otherSpelling` (stejné jméno jinak psané, druhá cesta je v `otherPath`), `ignored`, `symbolicLink`, `notRegularFile`, `notReached` (soubor je, ale průchod ho nedosáhl), `notIndexed` (index je pozadu), `problem:<druh>` (index soubor přeskočil, viz problémy).

`search`:

```json
{"schemaVersion":1,"command":"search","query":"zahrada","hits":[
  {"id":"<UUID poznámky>","path":"Projects/Zahrada/Plan.md","title":"Plan (zahrada)",
   "snippet":"…text kolem nálezu…","highlights":[{"offset":3,"length":7}],"rank":-1.5}]}
```

`highlights` jsou nálezy ve `snippet`, `offset` a `length` v Unicode skalárech. Menší `rank` je lepší, pořadí výsledků je podle něj.

`tasks`:

```json
{"schemaVersion":1,"command":"tasks","view":"today","today":"2026-12-10","groups":[
  {"kind":"overdue","tasks":[
    {"id":"<identita úkolu>","path":"tasks/Terminy.md","line":7,"state":"open","text":"Po termínu",
     "due":{"date":"2026-12-01","time":"09:30"},"priority":2,"recurrence":"every 2 weeks",
     "tags":["zahrada"],"doneDate":"2026-12-02","blockID":"abc123","subtasks":{"total":2,"done":1}}]}]}
```

- `groups[].kind`: `overdue`, `today`, `day` (s `date`, pohled `upcoming`) nebo `all` (pohledy bez dělení). Prázdné skupiny se vynechávají.
- `state`: `open`, `in-progress`, `done`, `cancelled`, `postponed`. `priority`: 1 (`!`), 2 (`!!`), 3 (`!!!`). `recurrence`: `every day`, `every 2 weeks`, `every mon,thu`. `due`, `priority`, `recurrence`, `doneDate`, `blockID` se vynechají, když úkol nic takového nemá.

`links --broken`:

```json
{"schemaVersion":1,"command":"links","links":[
  {"path":"format/Odkazy.md","line":35,"kind":"wikilink","target":"Neexistuje","status":"unresolved"}]}
```

`kind`: `wikilink`, `embed`, `markdown`, `image`. `status`: `unresolved` (nic neodpovídá) nebo `ambiguous` (více stejně blízkých cílů). Volitelně `heading` a `blockID`.

`lock` a `unlock`:

```json
{"schemaVersion":1,"command":"lock","source":"Hesla.md","output":"Hesla.md.n62lock","kid":"<ID páru klíčů>",
 "fingerprint":"1131 adec f968 f049 5d01 5010 d2a9 0714","keysCreated":true,"keptSource":false}
```

U `unlock` chybí `fingerprint` a `keysCreated`. `source` a `output` jsou cesty tak, jak je zadal uživatel (s příponou `.n62lock` u `output` při `lock`).

## Mimo rozsah (zatím)

Klíč pro obnovení, změna hesla, zamykání složek, `links` bez `--broken` (všechny odkazy, zpětné odkazy), úpravy souborů.

## Závislosti

[swift-argument-parser](https://github.com/apple/swift-argument-parser) (Apache-2.0) pro příkazovou řádku; ostatní jsou balíčky z tohoto repa.
