# Provoz note62d

`note62d` je server Note62 bez grafického rozhraní. Běží nad složkou vaultu na vlastním serveru a nabízí:

- **WebDAV pro synchronizaci aplikace** – s rozšířením, které aplikaci hned oznámí změnu z jiného zařízení,
- **MCP** pro agenty AI (čtení a podle tokenu i zápis, s auditním logem a historií verzí),
- **kanály iCal** s úkoly pro kalendář,
- **šifrovaný přenos** pro synchronizaci přes nedůvěryhodnou cestu.

Tento průvodce shrnuje nasazení a běžný provoz. Úplný popis všech voleb je v [`docs/13-headless.md`](../13-headless.md), konfigurace pole po poli v [příručce](../prirucka/03-data.md#konfigurace-note62d), HTTP rozhraní v [příručce](../prirucka/05-komunikace.md#http-rozhraní-note62d).

## Co potřebujete

- Linux na `amd64` nebo `arm64` (64bitový systém) s Dockerem nebo Podmanem. Výchozí a doporučená cesta je **kontejner**; alternativou je služba systemd (níže).
- Vault: složka s poznámkami, kterou Note62 už jednou otevřel (má `.note62/vault.json`), nebo prázdná složka a volba `allow_init`.
- **Reverzní proxy s TLS** před serverem, pokud k němu chcete přistupovat odjinud než z téhož stroje. `note62d` sám mluví jen HTTP.
- Rychlý disk pro index a stav (indexace i zápisy agentů zapisují často).

## Nasazení v kontejneru

### Image

Image `ghcr.io/note62/note62d:<verze>` (`linux/amd64` i `linux/arm64`) staví a publikuje workflow `.github/workflows/note62d-image.yml`; běží jako neprivilegovaný uživatel `ubuntu` (uid 1000), obsahuje jednu binárku s vlastní SQLite a žádná tajemství. Používejte pevnou verzi, ne `latest`. Zda je verze v registru dostupná a veřejná, ověřte (`docker pull`); jinak image sestavíte z klonu repa:

```sh
docker build -f Tools/note62d/Dockerfile -t note62d .
```

(Podman: `podman build --format docker …`, aby fungoval `HEALTHCHECK`.)

### Složky

| Cesta v kontejneru | Obsah | Zálohovat |
| --- | --- | --- |
| `/data/vault` | vault (vaše data) | ano |
| `/data/index` | index `index.sqlite` – mezipaměť, přestaví se sám | ne |
| `/data/state` | historie verzí zápisů agentů, `audit.log`, případně soubor tokenů a klíč šifrovaného přenosu (`encryption/vault.key`) | ano |
| `/etc/note62d/note62d.toml` | konfigurace s tokeny (připojit jen ke čtení) | ano, odděleně a chráněně |

Kontejner běží jako uid 1000 (`USER ubuntu` v `Tools/note62d/Dockerfile`) a všechno, co čte nebo zapisuje, musí patřit jemu:

```sh
mkdir -p vault index state
cp Tools/note62d/note62d.example.toml note62d.toml   # pak upravte, viz Konfigurace
chmod 600 note62d.toml
sudo chown -R 1000:1000 vault index state
sudo chown 1000:1000 note62d.toml
```

- **Konfigurace** má práva `600`, takže ji kontejner přečte jen tehdy, když jí vlastní uid 1000. Jinak server hned skončí chybou `Cannot read the configuration file /etc/note62d/note62d.toml` (`Tools/note62d/Sources/note62d/main.swift`). Připojení `:ro` vlastníka nemění.
- **Rootless Podman** mapuje uid kontejneru jinam, `chown` z hostitele tu nepomůže. Místo něj přidejte k svazkům příponu `U`, která vlastníka nastaví na uživatele kontejneru: `./vault:/data/vault:U`, `./index:/data/index:U`, `./state:/data/state:U` a u konfigurace `./note62d.toml:/etc/note62d/note62d.toml:ro,U`.
- Soubory, které server zakládá sám (soubor tokenů, `first-token.txt`, `audit.log`, klíč šifrovaného přenosu), mají práva `0600` a patří uživateli kontejneru (`Note62dKit/SecretFile.swift`, `TokenStore.swift`, `AuditLog.swift`). Při obnově ze zálohy nebo přesunu na jiný stroj zachovejte vlastníka (`cp -a`, `rsync -a`, případně znovu `chown -R 1000:1000 state`).

### compose.yaml

Stejný soubor funguje s `docker compose` i `podman compose`:

```yaml
services:
  note62d:
    image: ghcr.io/note62/note62d:0.1.0   # pevná verze
    restart: unless-stopped
    init: true                            # sklízí procesy po vzdálených agentech (viz níže)
    stop_grace_period: 3m                 # čas na dokončení zápisu zpět relací agentů
    ports:
      - "127.0.0.1:8062:8062"             # jen lokálně; ven jde reverzní proxy s TLS
    environment:
      NOTE62D_CONFIG: /etc/note62d/note62d.toml
      NOTE62D_TIMEZONE: Europe/Prague     # časové pásmo pro „dnes“ a kalendáře (výchozí UTC)
    volumes:
      - ./vault:/data/vault
      - ./index:/data/index
      - ./state:/data/state
      - ./note62d.toml:/etc/note62d/note62d.toml:ro   # rootless Podman: :ro,U
```

(V rootless Podmanu doplňte `:U` i k ostatním svazkům, viz výše.)

Image už nastavuje `NOTE62D_VAULT=/data/vault`, `NOTE62D_INDEX_DIR=/data/index`, `NOTE62D_STATE_DIR=/data/state`, `NOTE62D_HOST=0.0.0.0` a `NOTE62D_PORT=8062`; proměnné prostředí mají přednost před souborem.

Spuštění a kontrola:

```sh
docker compose up -d
docker compose logs note62d                       # verze SQLite, chyby konfigurace
docker inspect --format '{{.State.Health.Status}}' <kontejner>
curl -s http://127.0.0.1:8062/healthz             # {"status":"ok",…} až po zaindexování
```

`HEALTHCHECK` volá `/healthz`; prvních 5 minut se selhání nepočítá (indexace velkého vaultu). Dokud se vault indexuje, `/healthz` i MCP odpovídají `503`.

## Konfigurace

Začněte kopií `Tools/note62d/note62d.example.toml` jako `note62d.toml` (práva `600` a vlastník uid 1000, viz [Složky](#složky)). Úpravy po `chown` dělejte přes `sudo`, nebo soubor upravte před ním. Neznámý klíč nebo zástupná hodnota `change-me…` zastaví start s chybou.

### Tokeny

Každý klient má vlastní token. Tajemství má aspoň 20 znaků a vytvoříte ho třeba `openssl rand -hex 24`. Místo tajemství můžete do konfigurace napsat jeho otisk `sha256:<hex>` (`printf %s "$TAJEMSTVI" | sha256sum`).

| Pole | Hodnoty |
| --- | --- |
| `permission` | `read` (čtení), `write` (čtení i zápis), `propose` (zápisové nástroje MCP jen vytvoří návrh s rozdílem ve složce `Inbox/`) |
| `scopes` | `mcp` (výchozí), `dav` (WebDAV pro aplikaci), `acp` (vzdálený agent, viz níže) – `propose` s `dav` ani s `acp` nejde |
| `vaults` | u víc vaultů v jedné instanci, které vaulty token otevírá |

Pohodlnější je **soubor tokenů**: v `[server]` nastavte `token_store = "/data/state/tokens.json"` (musí ležet mimo vault) a tokeny spravujte příkazem. `docker compose exec` spouští příkazy pod uživatelem kontejneru (uid 1000); nespouštějte je jako root, soubory by pak server nepřečetl.

```sh
docker compose exec note62d note62d tokens add sync --permission write --scope dav
docker compose exec note62d note62d tokens add agent --permission propose
docker compose exec note62d note62d tokens list
docker compose exec note62d note62d tokens revoke agent     # platí do sekundy, bez restartu
```

`add` vypíše tajemství jen jednou; v souboru jsou jen otisky. Když při prvním startu nejsou žádné tokeny ani kanály, server vytvoří token `first` (čtení, MCP) a jeho tajemství uloží do `first-token.txt` vedle souboru tokenů. Přečtěte ho (`docker compose exec note62d cat /data/state/first-token.txt`), uložte a soubor smažte (`docker compose exec note62d rm /data/state/first-token.txt`).

### Připojení aplikace

1. V `note62d.toml` zapněte WebDAV:

   ```toml
   [dav]
   enabled = true
   ```

2. Vytvořte token pro synchronizaci s `permission = "write"` a `scopes = ["dav"]` (viz výše). Tento token čte a zapisuje celý vault, nepoužívejte ho pro agenty.
3. V aplikaci: Nastavení › Synchronizace › „Typ serveru“ „WebDAV“, „Adresa“ `https://<váš server>/dav/` (u víc vaultů `https://<server>/v/<název>/dav/`), „Uživatel“ libovolný, „Heslo“ = token. „Otestovat spojení“ by mělo hlásit plnou ochranu proti souběžným zápisům.

Aplikace pozná `note62d` sama a používá jeho oznámení změn, takže se změny z jiných zařízení projeví hned.

### Agenti přes MCP

Adresa `https://<server>/mcp` (u víc vaultů `/v/<název>/mcp`), hlavička `Authorization: Bearer <token>` s rozsahem `mcp`. Token `read` dostane jen nástroje pro čtení; zápisové nástroje (`create_note`, `append_to_note`, `edit_note`, `add_task`, `update_task`, `move_note`, `archive_note`, `delete_note`, `delete_file`, `list_trash`, `restore_from_trash`, `empty_trash`, `write_note`, `insert_into_note`, `set_properties`) potřebují `write` nebo `propose`. Každý zápis se zapíše do `audit.log` (bez textu poznámek) a předchozí verze do historie. Vrácení zápisu agenta:

```sh
docker compose exec note62d note62d history <cesta>
docker compose exec note62d note62d restore <cesta> [--version <id>]
```

Smazání (`delete_note`, `delete_file`) nemaže natrvalo: položka jde do `.trash/` vaultu na serveru (text poznámky je navíc v historii) a zpět ji vrátíš přesunem souboru z `.trash/` na původní místo. `note62d` koš na serveru sám nevysypává, vysypat ho může jen agent nástrojem `empty_trash` (nevratně, s `confirm: true`); agentovi se doporučuje archivace (`archive_note`) před mazáním. Ve vaultu se zamčenými poznámkami agent nesmaže přílohu, protože neví, jestli ji zamčená poznámka nepoužívá.

Složky v `[vault] exclude` agenti, kalendáře ani WebDAV nevidí.

### Kanály iCal

```toml
[[ical.feeds]]
name = "Prace"
token = "<openssl rand -hex 24>"
folder = "Work"          # volitelně jen složka
event_minutes = 30
```

Kalendář odebírá `https://<server>/ical/<token>/tasks.ics` (události) nebo `tasks-vtodo.ics` (úkoly). Tajemství je v adrese a proxy ho může zapsat do logu; s `basic_auth = true` se čte z `https://<server>/ical/<název>/tasks.ics` s přihlášením Basic a v adrese není.

### Víc vaultů

Nejjednodušší je víc kontejnerů (každý vlastní vault, port, index a tokeny). V jedné instanci: `NOTE62D_VAULT: ""` v prostředí, sekce `[[vaults]]` s `name`, `path`, `index_dir`, `state_dir` a tokeny s `vaults = [...]`; adresy jsou pak `/v/<název>/dav`, `/v/<název>/mcp`, `/v/<název>/ical/…`.

## Šifrovaný přenos

Použijte, když cesta mezi aplikací a serverem není důvěryhodná (TLS inspekce v síti, cizí reverzní proxy). Aplikace pak po síti posílá jen šifrovaná data ve formátu šifrování vaultu; server drží klíč a vault na disku zůstává čitelný, takže MCP, index a iCal fungují dál. Podrobnosti: [ADR 0008](../adr/0008-sifrovany-prenos-note62d.md) a [příručka](../prirucka/04-sifrovani.md#šifrovaný-přenos-note62d-adr-0008).

```sh
docker compose exec note62d note62d encryption init      # heslo dvakrát na terminálu (aspoň 12 znaků)
docker compose restart note62d
docker compose exec note62d note62d encryption status
```

Heslo jde zadat i ze souboru (`--password-file`), který připojíte jen ke čtení a po `init` smažete; soubor musí přečíst uživatel kontejneru (vlastník uid 1000, v rootless Podmanu `:ro,U`). Celý postup je v [`docs/13-headless.md`](../13-headless.md) („Zapnutí na existujícím serveru v kontejneru“).

- `init` vypíše **klíč pro obnovení (24 slov) jen jednou** – uložte ho. Klíč vaultu leží ve stavové složce v `encryption/vault.key` (v kontejneru `/data/state/encryption/vault.key`, práva `0600`, vlastník uživatel serveru). Číst ho musí jen proces serveru; chraňte ho jako vault a zálohujte se stavovou složkou. Jiné umístění nastaví `[encryption] key_file` (absolutní cesta mimo vault, čitelná pro uživatele serveru).
- `init` zapíše do vaultu značku `.note62/encryption-required`: server pak bez klíče nebo hlavičky naběhne **zamčený** (`503`), nikdy tiše nešifrovaný. Totéž vynutí `[encryption] required = true`.
- Heslo změníte `note62d encryption password`; vypnutí `note62d encryption disable`. Příkazy spouštějte pod uživatelem serveru: příkaz spuštěný jiným uživatelem (typicky root) odmítne pracovat, protože by server soubory nepřečetl (`Note62dKit/TransportGuards.swift`).
- V aplikaci se server nastaví jako běžný WebDAV a aplikace si řekne o heslo. **Nové zařízení musí o heslo požádat** – pokud nepožádá, server šifrování nemá.
- Zařízení, která se se serverem už synchronizovala bez šifrování, po restartu serveru hlásí „Server teď vyžaduje šifrování“; po zadání hesla pokračují se stejným účtem a přenesou jen změny. Podrobný postup zapnutí na běžícím kontejneru (heslo ze souboru tajemství) je v [`docs/13-headless.md`](../13-headless.md) („Šifrovaný přenos“).
- Chrání jen synchronizaci. MCP, iCal a vzdálení agenti jdou dál jen přes TLS – z nedůvěryhodné sítě je nepoužívejte.

## Vzdálení agenti

`note62d` umí spustit agenta ACP (program, který mluví protokolem ACP přes standardní vstup a výstup) a předávat mu zprávy přes WebSocket na `<adresa vaultu>/.note62d/acp` (`Note62dKit/NoteServer+ACP.swift`, `ACPConfiguration.swift`). Vzdáleného agenta nabízí panel agenta v aplikaci na Macu i na iPhonu a iPadu. Ve výchozím stavu je funkce vypnutá.

- **Zapnutí:** sekce `[[acp.agents]]` v `note62d.toml` (`name`, `command`, `args`, `env`, `pass_env`, `vaults`, `default`; starý klíč `isolated` se přijme, ale nic nedělá) a token s rozsahem `acp`. Rozsah `acp` je samostatný: neotevře MCP ani WebDAV a tokeny `mcp` a `dav` neotevřou agenta. `propose` s `acp` je chyba konfigurace.
- **Bezpečnost (upozornění pro správce):** vzdálený agent běží **s plnými právy a nic ho neomezuje**, jako proces serveru **pod uživatelem, pod kterým běží `note62d`**. Přečte a změní všechno, co smí ten uživatel: vault na disku, konfiguraci s tokeny, stavovou složku i prostředí serveru. Server ani aplikace nevynucují úroveň oprávnění ani vyloučené složky (vyloučené složky aplikace jen neposílá agentovi jako kontext). Spouštějte proto `note62d` pod vyhrazeným uživatelem bez dalších práv a token s rozsahem `acp` dávejte jen tomu, komu takový přístup svěřujete. Oddělení agenta (obal, kontejner) je na vás, server ho nevyžaduje. Image `note62d` žádného agenta neobsahuje.
- **Co agent vidí:** kopii vaultu v pracovní složce (`[acp] work_dir`, mimo vault, na rychlém disku) bez vyloučených složek, `.note62`, koše a zamčených poznámek. Změny poznámek se do vaultu promítají přes zápisovou cestu serveru s historií verzí a záznamem v `audit.log`, s limity počtu změn a smazání.
- **Kontejner:** spouštějte ho s `init: true` (compose) nebo `--init` (`docker run`, `podman run`), jinak se hromadí zombie procesy po agentech. Dejte mu delší `stop_grace_period` (server při zastavení čeká až asi 125 s na dokončení zápisu zpět) a omezte procesor, paměť a počet procesů (`cpus`, `mem_limit`, `pids_limit`).
- **Údaje k modelu** (klíč API) předejte proměnnou prostředí v `pass_env`, ne v konfiguraci ani v argumentech. Proměnné `NOTE62D_*` server agentovi nepředá.

Podrobně v [`docs/13-headless.md`](../13-headless.md) („Vzdálení ACP agenti“).

## Reverzní proxy

- Proxy drží certifikát a posílá provoz na `127.0.0.1:8062`. Port serveru nikdy nevystavujte do internetu přímo.
- Musí propustit metody WebDAV (`PROPFIND`, `MKCOL`, `MOVE`, `DELETE`), upgrade na WebSocket (`/dav/.note62d/notify`) a beze změny hlavičky `If-Match`, `If-None-Match`, `Depth`, `Destination`, `Overwrite`, `Authorization`.
- Limit těla požadavku nastavte aspoň na `[dav] max_request_bytes` (výchozí 100 MiB).
- Pod cestou (`https://example.org/notes/`): `public_path = "/notes"`, nebo `trust_forwarded_headers = true` s hlavičkou `X-Forwarded-Prefix`.
- `[rate_limit] trusted_proxies` nastavte na adresu proxy, jinak všichni klienti sdílejí jedno počítadlo chybných přihlášení.
- Volitelná hlavička, kterou proxy vyžaduje, se v aplikaci zadá v „Vlastní hlavičky“.

## Monitoring

- `GET /healthz` – veřejné ve výchozím stavu (`healthz_public`), stav a verze.
- `GET /metrics` – formát Prometheus, vypnuté; zapnete `[monitoring] metrics = true` s vlastním `token` (otevírá jen metriky). Užitečná upozornění: `note62d_vault_ready == 0`, růst `note62d_index_errors_total`, `note62d_auth_failures_total` a `note62d_lockouts_total`, odpovědi `5xx`.
- Logy na standardní chybový výstup (`docker compose logs`); tokeny, tajemství kanálů ani adresy klientů se nelogují.
- Velký vault: zkontrolujte `fs.inotify.max_user_watches` (jedno sledování na složku); při nedostatku server přejde na pravidelné procházení.

## Zálohy

- **Vault** – jediný zdroj dat; zálohujte ho jako jakoukoli složku (snímek souborového systému, `rsync`, `restic`).
- **Stavová složka** (`/data/state`) – historie verzí zápisů agentů, `audit.log`, soubor tokenů, klíč šifrovaného přenosu. Zálohujte ji při zastaveném serveru (`docker compose stop`, kopie, `start`) nebo ze snímku.
- **Konfigurace** (`note62d.toml`) – odděleně a chráněně jako hesla.
- **Index** se nezálohuje, přestaví se.
- Obnova: vrátit vault a stav, zbytek se založí sám.

Automatickou noční zálohu `note62d` nedělá (návrh v `docs/13` není implementovaný).

## Aktualizace

Změňte verzi v `compose.yaml` a `docker compose pull && docker compose up -d`. Před větší změnou zálohujte stav. Při nové verzi schématu indexu se index přestaví sám (první start trvá déle). Návrat na starší verzi je stejný postup s původní značkou.

**Deníky:** aktualizujte server dřív, než v aplikaci začnete používat [deníky](mac.md#deníky-a-synchronizace). Starší server odmítne jejich nastavení (`.note62/journals/`, HTTP 403) a jeho MCP a vzdálení agenti čtou nechráněný deník bez ohledu na přepínač „Agenti smějí tento deník číst“. Totéž platí po návratu na starší verzi. Nová verze zavře chráněné deníky a ty, které přepínač nepovoluje, v nástrojích MCP a v pracovní kopii vzdáleného agenta (jeho proces ale smí číst disk serveru, viz [Vzdálení agenti](#vzdálení-agenti), takže nechráněný deník si může přečíst přímo); když nastavení některého deníku nejde přečíst, agenti nemají přístup k celému vaultu a nástroje řeknou proč. Tokeny pro synchronizaci (WebDAV) přenášejí deník vždy celý, chráněný jen zašifrovaný.

## Bez kontejneru (systemd)

Šablona jednotky `Tools/note62d/note62d@.service`: binárka v `/usr/local/bin/note62d`, uživatel `note62d`, konfigurace `/etc/note62d/<instance>.toml`, stavová složka `/var/lib/note62d/<instance>` (`StateDirectory`), zpevnění (`ProtectSystem=strict`, `ProtectHome`, `NoNewPrivileges` …).

- Uživatel: `useradd --system --home-dir /var/lib/note62d --shell /usr/sbin/nologin note62d`.
- Konfigurace `/etc/note62d/main.toml` s právy `600` a vlastníkem `note62d` (`chown note62d:note62d`, `chmod 600`).
- Zapisovat smí jednotka jen do `/var/lib/note62d/<instance>`. Proto v konfiguraci nastavte `index_dir` a `state_dir` pod tuto složku (třeba `/var/lib/note62d/main/index` a `/var/lib/note62d/main/state`). Výchozí složky indexu a stavu by ležely jinde a jednotka by do nich nezapsala.
- Vault mimo stavovou složku přidejte do `ReadWritePaths=` v doplňku jednotky (`systemctl edit note62d@main`) a dejte ho uživateli `note62d`. Vault pod `/home` jednotka nevidí (`ProtectHome=true`).
- Příkazy `tokens` a `encryption` spouštějte pod uživatelem `note62d` se stejnou konfigurací: `sudo -u note62d note62d encryption init --config /etc/note62d/main.toml`.
- Spuštění `systemctl enable --now note62d@main`. Binárku lze vyjmout z image (`docker create` + `docker cp`); potřebuje glibc 2.39 a balíčky `libcurl4` a `libxml2`. Podrobný postup v [`docs/13-headless.md`](../13-headless.md) („Spuštění jako služba“).

## Zásady zabezpečení

- Vždy TLS na proxy; port serveru publikovat jen na `127.0.0.1` nebo do vnitřní sítě.
- Každý klient vlastní token s nejmenším potřebným oprávněním (`read` pro agenty, `propose` pro zápis ke schválení, `write` + `dav` jen pro synchronizaci aplikace).
- Tokeny raději v souboru tokenů (otisky) nebo v `note62d.toml` jen ke čtení než v proměnné `NOTE62D_TOKENS` (proměnné kontejneru jsou vidět v `docker inspect`).
- WebDAV je ve výchozím stavu vypnutý – zapínejte ho jen pro aplikaci.
- Kanály iCal mají vlastní tajemství odlišné od tokenů MCP, nebo používají `basic_auth`.
- Volitelně v compose `cap_drop: [ALL]` a `security_opt: ["no-new-privileges:true"]`.
