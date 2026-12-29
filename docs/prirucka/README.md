# Technická příručka Note62 – jak to je

Číslované dokumenty v [`docs/`](../README.md) jsou původní návrh aplikace: co se má postavit a proč. Tahle příručka popisuje **skutečný stav kódu** na větvi `main` (stav po sloučení PR #322, commit `acfc09ef`). Každé podstatné tvrzení odkazuje na soubor v repu, kde se dá ověřit. Kde se návrh a kód rozcházejí, platí pro čtenáře příručky kód a rozpor je zapsaný v [08 – Rozpory návrhu a kódu](08-rozpory.md).

Uživatelský a provozní průvodce je zvlášť v [`docs/pruvodce/`](../pruvodce/README.md).

## Obsah

| Dokument | Obsah |
| --- | --- |
| [01 – Architektura](01-architektura.md) | Vrstvy, balíčky a směr závislostí, aplikace, nástroje, technologie a externí závislosti s verzemi, build a CI |
| [02 – Komponenty](02-komponenty.md) | Kapitola na každý balíček a nástroj: účel, hlavní typy, veřejné rozhraní, závislosti, testy |
| [03 – Data](03-data.md) | Vault na disku, `.note62`, `.trash` a jeho rejstřík, index (schéma), stav synchronizace, data mimo vault, formáty souborů |
| [04 – Šifrování](04-sifrovani.md) | Zamčené poznámky (postkvantové zabalení, ADR 0009), šifrování vaultu (ADR 0007), šifrovaný přenos `note62d` (ADR 0008), klíče, model hrozeb, omezení |
| [05 – Komunikace](05-komunikace.md) | Synchronizační algoritmus a konflikty, WebDAV a S3, HTTP rozhraní `note62d`, MCP, ACP agenti; sekvenční diagramy |
| [06 – ADR](06-adr.md) | Přehled rozhodnutí, jejich stav a body čekající na vlastníka |
| [07 – Stav](07-stav.md) | Co je hotové na Macu, na iPhonu a iPadu a na serveru, co není ověřené na zařízení a co je jen v návrhu |
| [08 – Rozpory návrhu a kódu](08-rozpory.md) | Seznam míst, kde se číslované dokumenty `docs/` liší od kódu |

## Značení

- **Hotovo** – je na `main` a má testy.
- **Rozpracováno** – je v otevřeném PR nebo issue (číslo je uvedené), na `main` není.
- **Jen návrh** – popsané v `docs/`, v kódu nic.
- **Neověřeno** – tvrzení, které se z kódu nepodařilo jednoznačně potvrdit (třeba proto, že by bylo potřeba aplikaci spustit).

Cesty k souborům jsou relativní ke kořeni repa. Příručka nepopisuje chování, které by šlo ověřit jen spuštěním aplikace; tam, kde se o něj opírá, je to označené.
