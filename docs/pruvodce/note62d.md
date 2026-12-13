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
| `/data/state` | historie verzí zápisů agentů, `audit.log`, případně soubor tokenů a klíč šifrovaného přenosu | ano |
| `/etc/note62d/note62d.toml` | konfigurace s tokeny (připojit jen ke čtení) | ano, odděleně a chráněně |

Složky na hostiteli musí být zapisovatelné pro uid 1000 (`chown -R 1000:1000 vault index state`; v rootless Podmanu přípona `:U` u svazku). Konfigurace s právy `600`.

### compose.yaml

Stejný soubor funguje s `docker compose` i `podman compose`:

```yaml
services:
  note62d:
    image: ghcr.io/note62/note62d:0.1.0   # pevná verze
    restart: unless-stopped
    ports:
      - "127.0.0.1:8062:8062"             # jen lokálně; ven jde reverzní proxy s TLS
    environment:
      NOTE62D_CONFIG: /etc/note62d/note62d.toml
      NOTE62D_TIMEZONE: Europe/Prague     # časové pásmo pro „dnes“ a kalendáře (výchozí UTC)
    volumes:
      - ./vault:/data/vault
      - ./index:/data/index
      - ./state:/data/state
      - ./note62d.toml:/etc/note62d/note62d.toml:ro
```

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

Začněte kopií `Tools/note62d/note62d.example.toml` jako `note62d.toml` (`chmod 600`). Neznámý klíč nebo zástupná hodnota `change-me…` zastaví start s chybou.

### Tokeny

Každý klient má vlastní token. Tajemství má aspoň 20 znaků a vytvoříte ho třeba `openssl rand -hex 24`. Místo tajemství můžete do konfigurace napsat jeho otisk `sha256:<hex>` (`printf %s "$TAJEMSTVI" | sha256sum`).

| Pole | Hodnoty |
| --- | --- |
| `permission` | `read` (čtení), `write` (čtení i zápis), `propose` (zápisové nástroje MCP jen vytvoří návrh s rozdílem ve složce `Inbox/`) |
| `scopes` | `mcp` (výchozí), `dav` (WebDAV pro aplikaci) – `propose` s `dav` nejde |
| `vaults` | u víc vaultů v jedné instanci, které vaulty token otevírá |

Pohodlnější je **soubor tokenů**: v `[server]` nastavte `token_store = "/data/state/tokens.json"` a tokeny spravujte příkazem (pod uživatelem kontejneru):

```sh
docker compose exec note62d note62d tokens add sync --permission write --scope dav
docker compose exec note62d note62d tokens add agent --permission propose
docker compose exec note62d note62d tokens list
docker compose exec note62d note62d tokens revoke agent     # platí do sekundy, bez restartu
```

`add` vypíše tajemství jen jednou; v souboru jsou jen otisky. Když při prvním startu nejsou žádné tokeny ani kanály, server vytvoří token `first` (čtení, MCP) a jeho tajemství uloží do `first-token.txt` vedle souboru tokenů – přečtěte ho, uložte a soubor smažte.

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

Adresa `https://<server>/mcp` (u víc vaultů `/v/<název>/mcp`), hlavička `Authorization: Bearer <token>` s rozsahem `mcp`. Token `read` dostane jen nástroje pro čtení; zápisové nástroje (`create_note`, `append_to_note`, `edit_note`, `add_task`, `update_task`, `move_note`) potřebují `write` nebo `propose`. Každý zápis se zapíše do `audit.log` (bez textu poznámek) a předchozí verze do historie. Vrácení zápisu agenta:

```sh
docker compose exec note62d note62d history <cesta>
docker compose exec note62d note62d restore <cesta> [--version <id>]
```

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
docker compose exec note62d note62d encryption init      # heslo dvakrát (aspoň 12 znaků)
docker compose restart note62d
docker compose exec note62d note62d encryption status
```

- `init` vypíše **klíč pro obnovení (24 slov) jen jednou** – uložte ho. Klíč vaultu leží ve stavové složce v `encryption/vault.key` (v kontejneru `/data/state/encryption/vault.key`); chraňte ho jako vault.
- `init` zapíše do vaultu značku `.note62/encryption-required`: server pak bez klíče nebo hlavičky naběhne **zamčený** (`503`), nikdy tiše nešifrovaný. Totéž vynutí `[encryption] required = true`.
- Heslo změníte `note62d encryption password`; vypnutí `note62d encryption disable`. Příkazy spouštějte pod uživatelem serveru.
- V aplikaci se server nastaví jako běžný WebDAV a aplikace si řekne o heslo. **Nové zařízení musí o heslo požádat** – pokud nepožádá, server šifrování nemá.
- Zařízení, která se se serverem už synchronizovala bez šifrování, po restartu serveru hlásí „Server teď vyžaduje šifrování“; po zadání hesla pokračují se stejným účtem a přenesou jen změny. Podrobný postup zapnutí na běžícím kontejneru (heslo ze souboru tajemství) je v [`docs/13-headless.md`](../13-headless.md) („Šifrovaný přenos“).
- Chrání jen synchronizaci. MCP, iCal a vzdálení agenti jdou dál jen přes TLS – z nedůvěryhodné sítě je nepoužívejte.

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

## Bez kontejneru (systemd)

Šablona jednotky `Tools/note62d/note62d@.service`: binárka v `/usr/local/bin/note62d`, uživatel `note62d`, konfigurace `/etc/note62d/<instance>.toml`, stavová složka `/var/lib/note62d/<instance>`, zpevnění (`ProtectSystem=strict`, `ProtectHome`, `NoNewPrivileges` …). Spuštění `systemctl enable --now note62d@main`. Vault mimo stavovou složku přidejte do `ReadWritePaths=` v doplňku jednotky. Binárku lze vyjmout z image (`docker create` + `docker cp`); potřebuje glibc 2.39 a balíčky `libcurl4` a `libxml2`. Podrobný postup v [`docs/13-headless.md`](../13-headless.md) („Spuštění jako služba“).

## Zásady zabezpečení

- Vždy TLS na proxy; port serveru publikovat jen na `127.0.0.1` nebo do vnitřní sítě.
- Každý klient vlastní token s nejmenším potřebným oprávněním (`read` pro agenty, `propose` pro zápis ke schválení, `write` + `dav` jen pro synchronizaci aplikace).
- Tokeny raději v souboru tokenů (otisky) nebo v `note62d.toml` jen ke čtení než v proměnné `NOTE62D_TOKENS` (proměnné kontejneru jsou vidět v `docker inspect`).
- WebDAV je ve výchozím stavu vypnutý – zapínejte ho jen pro aplikaci.
- Kanály iCal mají vlastní tajemství odlišné od tokenů MCP, nebo používají `basic_auth`.
- Volitelně v compose `cap_drop: [ALL]` a `security_opt: ["no-new-privileges:true"]`.
