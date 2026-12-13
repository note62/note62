# ADR 0003: WebDAV – chování serverů a minimální požadavky

- Stav: realizováno, adaptér je hotový (`WebDAVAdapter` v `SyncKit`, F4-2, issue #40); prototyp P3, issue #11

Poznámka o aktuálním stavu (#335): doporučení 10 (nahrávání ze souboru přes `URLSession.upload(fromFile:)`) se neuplatnilo, tělo `PUT` se drží v paměti. Soubor nad limit se nesynchronizuje (100 MiB, pevný). Stav testů v CI viz [06](../06-sync.md).
- Datum: 2026-12-10

## Kontext

WebDAV je primární synchronizační transport Note62 (viz [06-sync.md](../06-sync.md)). Algoritmus synchronizace stojí na těchto vlastnostech serveru: ETag souboru jako `remoteVersion`, podmíněný zápis (`If-Match`, `If-None-Match: *`), `MOVE` s `Overwrite: F`, výpis přes `PROPFIND` a volitelně ETag složek jako optimalizace. Prototyp zjišťuje, na co se adaptér může spolehnout u běžných serverů a co musí ošetřit.

## Metodika

- Nástroj: Swift balíček [`Prototypes/WebDAV`](../../Prototypes/WebDAV) (Swift 6, jen Foundation/URLSession, bez následování přesměrování). Spuštění: `swift build -c release && .build/release/webdav-probe [nextcloud apache nginx rclone]` (v kořeni balíčku, kde je `compose.yml`). Každý test běží v nové složce `note62-probe-<náhoda>/`, která se na konci smaže. Hesla se čtou z `compose.yml` (testovací hodnoty), v kódu nejsou.
- Servery (kontejnery v Podmanu 4.6.2, `Prototypes/WebDAV/compose.yml`, konfigurace v `conf/`), vše přes HTTP bez TLS na `localhost`:
  - Nextcloud 35.0.3 (oficiální image `nextcloud:apache`, SQLite, URL `/remote.php/dav/files/admin/`),
  - Apache httpd 2.4.72 s `mod_dav` + `mod_dav_fs` (image `httpd:2.4`, minimální `httpd.conf`, bez autentizace),
  - nginx 1.30.8 s `nginx-dav-ext-module` 3.0.0 (Alpine balíčky `nginx` + `nginx-mod-http-dav-ext`; oficiální image nginx modul nemá; bez autentizace),
  - `rclone serve webdav` 1.76.1 (lokální backend, výchozí volby).
- Servery běžely na Linuxu (souborový systém kontejneru), klient na macOS. Testy proběhly zhruba dvakrát až třikrát (po úpravách nástroje); u ETagu při rychlých zápisech se měří více zápisů a chování u Nextcloudu bylo potvrzeno i ručním `curl`.
- Podman VM (stará, QEMU) šla spustit až na druhý pokus bez přeinstalace. Po měření byly kontejnery, svazky i obrazy smazány a VM zastavena. Ověření v GitHub Actions nebylo třeba, všechny čtyři servery byly změřeny lokálně.

## Výsledky

| Ověření | nextcloud | apache | nginx | rclone |
| --- | --- | --- | --- | --- |
| OPTIONS: hlavička DAV | 1, 3, extended-mkcol, access-control, ca… | 1,2, <http://apache.org/dav/propset/fs/1… | 1 | 1, 2 |
| OPTIONS: chybí v Allow | MKCOL | MKCOL PUT | nic | MKCOL PUT |
| MKCOL bez koncového „/“ | 201 | 201 | 409 | 201 |
| MKCOL s koncovým „/“ | 201 | 201 | 201 | 201 |
| MKCOL existující složky (očekáváno 405) | 405 | 405 | 405 | 201 |
| MKCOL bez existujícího rodiče (očekáváno 409) | 409 | 409 | 409 | 409 |
| PUT vrací kód | 201 | 201 | 201 | 201 |
| ETag souboru (PROPFIND) | v uvozovkách | v uvozovkách | ne | v uvozovkách |
| ETag čerstvě zapsaného souboru (< 1 s) | v uvozovkách | slabý v uvozovkách | ne | v uvozovkách |
| ETag v odpovědi PUT | ano, shodný s PROPFIND | ne | ne | ano, shodný s PROPFIND |
| ETag v GET = PROPFIND | ano | ano | ne | ano |
| změna ETagu při 12 rychlých přepsáních (ze 12) | 7 | 12 | bez ETagu | 12 |
| ETag stejný po zápisu v téže sekundě jako předchozí zápis | 5 z 6 dvojic | 0 z 12 dvojic | bez ETagu | 0 z 12 dvojic |
| změna ETagu při 3 přepsáních po 1,2 s (ze 3) | 3 | 3 | bez ETagu | 3 |
| ETag složky (PROPFIND) | v uvozovkách | ne (NEOVĚŘENO) | ne | bez uvozovek (NEOVĚŘENO) |
| změna souboru → ETag přímé složky | ano | bez ETagu (NEOVĚŘENO) | bez ETagu | ne (NEOVĚŘENO) |
| změna souboru → ETag nadřazené složky | ano | bez ETagu (NEOVĚŘENO) | bez ETagu | ne (NEOVĚŘENO) |
| změna souboru → ETag kořene vaultu (2 úrovně výš) | ano | bez ETagu (NEOVĚŘENO) | bez ETagu | ne (NEOVĚŘENO) |
| nový soubor → ETag složky | ano | bez ETagu (NEOVĚŘENO) | bez ETagu | ne (NEOVĚŘENO) |
| smazání souboru → ETag složky | ano | bez ETagu (NEOVĚŘENO) | bez ETagu | ne (NEOVĚŘENO) |
| PUT If-Match (aktuální ETag) – očekáváno 2xx | 204, zapsáno | 204, zapsáno | server ETag nevrací | 201, zapsáno |
| PUT If-Match (starý ETag) – očekáváno 412 | 412, obsah zachován | 412, obsah zachován | — | 201, obsah PŘEPSÁN |
| PUT If-Match (smyšlený ETag) – očekáváno 412 | 412, obsah zachován | 412, obsah zachován | 204, obsah PŘEPSÁN | 201, obsah PŘEPSÁN |
| PUT If-Match na neexistující soubor – očekáváno 412 | 412 | 412 | 201, soubor VZNIKL | 201, soubor VZNIKL |
| PUT If-Match s čerstvým ETagem (< 1 s po zápisu) | 204 (ETag v uvozovkách) | 412 (ETag slabý v uvozovkách) | — | 201 (ETag v uvozovkách) |
| PUT If-None-Match: * (nový soubor) – očekáváno 2xx | 201 | 201 | 201 | 201 |
| PUT If-None-Match: * (existující) – očekáváno 412 | 412, obsah zachován | 412, obsah zachován | 204, obsah PŘEPSÁN | 201, obsah PŘEPSÁN |
| MOVE na existující cíl s Overwrite: F – očekáváno 412 | 412, cíl zachován, zdroj zůstal | 412, cíl zachován, zdroj zůstal | 412, cíl zachován, zdroj zůstal | 412, cíl zachován, zdroj zůstal |
| MOVE na volný cíl s Overwrite: F | 201, zdroj zmizel | 201, zdroj zmizel | 204, zdroj zmizel | 201, zdroj zmizel |
| ETag souboru se po MOVE nezmění | ano | ano | bez ETagu | ano |
| MOVE složky (s koncovými „/“) | 201, obsah přesunut | 201, obsah přesunut | 201, obsah přesunut | 201, obsah přesunut |
| MOVE složky (bez koncových „/“) | 201, obsah přesunut | 301, obsah NEpřesunut | 400, obsah NEpřesunut | 201, obsah přesunut |
| PROPFIND Depth: 0 (očekáváno 1 položka) | 207, 1 položek | 207, 1 položek | 207, 1 položek | 207, 1 položek |
| PROPFIND Depth: 1 (očekáváno 3 položky) | 207, 3 položek | 207, 3 položek | 207, 3 položek | 207, 3 položek |
| PROPFIND Depth: infinity (očekáváno 6 položek) | 207, 6 položek | 403 | 403 | 207, 6 položek |
| PROPFIND bez hlavičky Depth (RFC: infinity) | 207, 3 položek | 403 | 207, 1 položek | 207, 6 položek |
| PROPFIND složky bez koncového „/“ | 207, 3 položek | 301 (přesměrování) | 207, 3 položek | 207, 3 položek |
| PROPFIND Depth: 1 vrací getcontentlength u souborů | ano | ano | ano | ano |
| getlastmodified (RFC 1123, sekundy) | ano, Thu, 10 Dec 2026 15:23:15 GMT | ano, Thu, 10 Dec 2026 15:23:39 GMT | ano, Thu, 10 Dec 2026 15:23:55 GMT | ano, Thu, 10 Dec 2026 15:24:14 GMT |
| getlastmodified − čas klienta při PUT | -0.6 s | -0.9 s | -0.6 s | -0.2 s |
| getlastmodified roste mezi zápisy po 1,5 s | ano, +3 s | ano, +2 s | ano, +2 s | ano, +1 s |
| MKCOL složky s mezerou a diakritikou | 201 | 201 | 201 | 201 |
| PUT + GET (NFC cesta) | 201 / 200 | 201 / 200 | 201 / 200 | 201 / 200 |
| GET stejného souboru pod NFD jménem | 200 (server ztotožňuje NFC=NFD) | 404 (NFC a NFD jsou různé soubory) | 404 (NFC a NFD jsou různé soubory) | 200 (server ztotožňuje NFC=NFD) |
| GET přes NFD jméno složky | 200 (ztotožňuje) | 404 | 404 | 200 (ztotožňuje) |
| PROPFIND vrací jméno v tvaru | NFC (beze změny) | NFC (beze změny) | NFC (beze změny) | NFC (beze změny) |
| PUT pod NFD jménem: počet souborů ve složce | 204, souborů: 1, NFC obsah přepsán | 201, souborů: 2 | 201, souborů: 2 | 201, souborů: 1, NFC obsah přepsán |
| PUT/GET jména s „+ # % & ?“ a mezerami | 201 / 200, jméno shodné | 201 / 200, jméno shodné | 201 / 200, jméno shodné | 201 / 200, jméno shodné |
| PUT 50 MB | 201, 2.2 s | 201, 1.8 s | 201, 1.9 s | 201, 1.9 s |
| GET 50 MB: shodný obsah | ano, 2.4 s | ano, 2.1 s | ano, 2.2 s | ano, 2.0 s |
| PROPFIND getcontentlength = 50 MB | ano | ano | ano | ano |

Poznámky k tabulce:

- **Řádky o ETagu složek u Apache a rclone jsou NEOVĚŘENÉ.** Sonda složek posílala `PROPFIND` na cesty bez koncového `/`. Apache na ně odpovídá přesměrováním 301, klient ho záměrně nenásleduje, takže se nic nezměřilo a „ne“ / „bez ETagu“ u Apache neznamená, že server ETag složek nevrací. U rclone se k tomu přidává chyba parseru (viz níže). Sonda je opravena (všechny cesty složek mají `/`, neúspěšný PROPFIND se hlásí jako „chyba N“ a liší se od odpovědi bez ETagu), ale proti serverům se nepřeměřila. U nginx a Nextcloudu `PROPFIND` bez `/` vrátil 207, jejich hodnoty jsou proto použitelné (ve stejné míře jako zbytek měření). Dotčené jsou i závěry níže: „jen Nextcloud vrací ETag složek“ platí jen **zatím** (pro čtyři servery nejméně ověřené u Apache a rclone).

- **Oprava nástroje po prvním měření (kontejnery už nebyly k dispozici, čísla se neopakovala):** (a) Parser `PROPFIND` dřív nerozlišoval stav `propstat`; prázdný `<getetag/>` z bloku 404 mohl přepsat hodnotu jako prázdný řetězec. Dotčený je především řádek **„ETag složky“ u rclone** (hodnota „bez uvozovek“ a „ETag se nemění“ je velmi pravděpodobně právě takový prázdný ETag, tedy rclone složkový ETag nejspíš nevrací) – **neověřeno, nutné přeměřit**. U ostatních řádků nic nenasvědčuje chybě (nginx a Apache ETag složky „ne“, ETagy souborů mají správný tvar). (b) První dvojice zápisů v měření „ETag stejný v téže sekundě“ používala čas dřívějšího PUT, takže počty dvojic (např. 5 z 6 u Nextcloudu) mohou být o jednu dvojici zkreslené; závěr (Nextcloud často nemění ETag při zápisech v téže sekundě) potvrdil nezávisle ruční `curl` a Apache/rclone měly 0 z 12. (c) Kontrola `getlastmodified` roste neověřovala kladný rozdíl; naměřené rozdíly byly +1 až +3 s, takže výsledek platí. Opravená verze nástroje je v repozitáři, ale proti serverům běžet nemohla.
- Řádky „OPTIONS: chybí v Allow“ nejsou spolehlivé (hlavička `Allow` u kolekce neuvádí všechny metody, i když fungují), nepoužívat jako detekci schopností.
- „ETag stejný po zápisu v téže sekundě“: u Nextcloudu se ETag souboru změní jen tehdy, když se změní čas zápisu v celých sekundách. Dva zápisy v téže sekundě (třeba z různých zařízení) mohou mít stejný ETag, takže `If-Match` takovou kolizi nezachytí.
- Apache vrací ETag souboru změněného před méně než ~1 s jako slabý (`W/"…"`). `If-Match` se slabým ETagem server odmítne (412, přísné porovnání podle RFC 9110). Po uplynutí sekundy je tentýž ETag silný a `If-Match` projde. (Chování ověřeno; vysvětlení přes `ap_make_etag` je domněnka, **neověřeno**.)
- ETag složky u rclone: naměřeno „přítomen, ale nemění se“; kvůli chybě parseru (viz výše) je to pravděpodobně prázdný ETag, tedy rclone ho nejspíš nevrací. **Neověřeno.**
- Nextcloud a rclone ztotožňují jména lišící se jen normalizací Unicode (NFC = NFD), Apache a nginx je drží jako dva různé soubory. PROPFIND vrací jména v tvaru NFC (tak, jak byla zapsána).
- `MKCOL` na existující složku vrací u rclone 201 (idempotentní), jinde 405.
- Řádek `PUT If-Match (starý ETag)` u nginx je „—“, protože nginx ETag nevrací a test se nedal provést; smyšlený ETag je ověřen místo něj.

## Rozhodnutí: minimální požadavky na server

Server je pro Note62 použitelný, pokud (**M** = nutné, **D** = doporučené):

1. **M** `GET`, `PUT`, `DELETE`, `MKCOL`, `MOVE` (soubor i složka) s `Overwrite: F` (412 při existujícím cíli). Splňují všechny čtyři servery.
2. **M** `PROPFIND` `Depth: 0` a `Depth: 1` s `getlastmodified` (přesnost sekundy) a `getcontentlength`. Splňují všechny čtyři. `Depth: infinity` se nevyžaduje (Apache i nginx ho odmítají 403).
3. **M** Správné zacházení s mezerami a znaky `+ # % & ?` v cestách (percent-encoding) a s diakritikou. Splňují všechny.
4. **M** Soubory do 50 MB jedním `PUT` bez omezení (otestováno, kolem 2 s v lokální síti). Při překročení limitu serveru nebo proxy (např. `client_max_body_size`) adaptér ukáže srozumitelnou chybu.
5. **D** `getetag` u souborů, měnící se při změně obsahu. Splňují Nextcloud, Apache, rclone; nginx ne.
6. **D** Podmíněný `PUT` (`If-Match`, `If-None-Match: *`) vracející 412. Splňují Nextcloud a Apache; rclone a nginx podmínky **tiše ignorují** (zápis proběhne).
7. **D** ETag složek měnící se při změně uvnitř. Splňuje Nextcloud; nginx ne; u Apache a rclone **neověřeno** (chybná sonda).

Bez bodů 5 a 6 server funguje, ale adaptér nemůže zaručit ochranu proti přepsání cizí změny (viz doporučení).

## Doporučení pro adaptér

(Návrhy vycházejí z naměřeného chování, v kódu zatím neověřené.)

1. **Capability probe při nastavení:** ve vaultu se vytvoří dočasný soubor a ověří se: vrací `PUT` ETag; mění se ETag; `If-Match` se smyšleným/starým ETagem dá 412; `If-None-Match: *` na existující soubor dá 412; mění se ETag složky a kořene po změně uvnitř; funguje `Depth: infinity`. Výsledek se uloží u účtu a zobrazí v nastavení („ochrana proti souběžným zápisům: ano/ne“). Podle hlaviček `Server`/`DAV` se nerozhoduje.
2. **Server nepodporuje `If-Match`** (rclone, nginx, jiné): před každým `PUT`, který přepisuje existující soubor, udělat `PROPFIND Depth: 0` a porovnat ETag (nebo `getlastmodified` + velikost, když ETag chybí) se stavem; při rozdílu jít bodem 3 algoritmu (konflikt/stažení). Zbývá okno mezi kontrolou a zápisem, proto před přepsáním uložit předchozí vzdálenou verzi do historie a uživateli ukázat v nastavení, že ochrana je jen „best effort“. U nového souboru předem ověřit neexistenci.
3. **Server bez ETagu** (nginx): `remoteVersion` = `getlastmodified` + `getcontentlength`; změna obsahu se stejnou velikostí v téže sekundě zůstane nezjištěna (možná nezjištěná ztráta dat; zmírnění jako v bodě 5). Podmíněné zápisy nejsou, platí bod 2.
4. **Slabé ETagy (Apache):** při porovnání ETagů ignorovat předponu `W/`. Při 412 u `PUT If-Match`, kdy po odstranění `W/` hodnota odpovídá, počkat ~1,5 s a zkusit znovu s čerstvým PROPFIND, než se vyhlásí konflikt. Jinak 412 = vzdálená změna.
5. **Nextcloud, ETag ve stejné sekundě:** `If-Match` nechrání před dvěma zápisy v téže sekundě. Pozdější kontrola hashe to **neodhalí**: při nezměněném ETagu se soubor nestáhne, takže jde o možnou **nezjištěnou ztrátu dat** (druhý zápis tiše přepíše první). Zmírnění (návrhy, neověřené): u zápisů do existujícího souboru na takovém serveru po `PUT` stáhnout obsah zpětným `GET` a porovnat hash s odeslaným; periodická plná kontrola hashů vzdálených souborů (nezávislá na ETagu, např. při startu a jednou denně); případně server s nespolehlivým ETagem/`If-Match` označit jako nepodporovaný pro souběžné zápisy z více zařízení. Prodleva 3 s po lokální změně riziko snižuje, ale nevylučuje.
6. **ETag složek jako optimalizace** zapínat jen podle capability probe (zatím ověřeno jen u Nextcloudu; Apache a rclone neověřeno). Jinak `PROPFIND Depth: 1` rekurzivně po složkách, vždy s **explicitní** hlavičkou `Depth` (bez ní se servery chovají různě: Nextcloud jako 1, nginx jako 0, rclone jako infinity, Apache 403).
7. **Cesty:** v adaptéru držet a odesílat jména v **NFC** (macOS/iOS často vrací NFD); jinak na Apache/nginx vzniknou dvojice souborů NFC a NFD a na Nextcloudu/rclone se NFD zápis slije s NFC souborem. Jména z PROPFIND normalizovat na NFC a kolizi dvou jmen shodných po normalizaci hlásit jako konflikt.
8. **Složky:** `MKCOL` a `MOVE` složek vždy s koncovým `/` ve zdroji i v `Destination` (bez něj nginx vrací 409 resp. 400, Apache 301). `MKCOL` 405 brát jako „už existuje“, 409 jako chybějící rodiče.
9. **Přesouvání:** `MOVE` zachovává ETag (Nextcloud, Apache, rclone), po přesunu se nic nestahuje. `Overwrite: F` funguje u všech čtyř, spoléhat se na něj lze i bez `If-Match`.
10. **Velké soubory:** jednoduchý `PUT` stačí do 50 MB (limit aplikace je 100 MB); zápis streamovat ze souboru (`URLSession.upload(fromFile:)`).

## Důsledky

- Doporučené servery: Nextcloud (nejlepší podpora a jediný, u kterého je ETag složek ověřen, s výhradou sekundové granularity ETagu) a Apache `mod_dav` (podmíněné zápisy, ETag složek neověřen, slabé ETagy do 1 s). rclone a nginx fungují v degradovaném režimu bez ochrany proti souběhu. `note62d` (viz [13](../13-headless.md)) jako referenční server má splnit body 5 až 7, včetně silných ETagů, které se změní při každém zápisu (i v téže sekundě).
- Dokumentace pro uživatele má obsahovat seznam serverů s úrovní podpory.

## Otevřené otázky a neověřené

- **Neověřeno:** ownCloud, Synology, QNAP, hostingy (Hetzner Storage Box a další); závěry platí jen pro čtyři změřené servery a jejich verze.
- **Neověřeno:** HTTPS/HTTP2, autentizace u Apache a nginx (testovány bez), reverzní proxy před serverem (komprese mění ETag, přepis cest ovlivňuje `Destination`), `LOCK`, přerušené nahrávání, velké počty souborů ve složce, soubory nad 50 MB.
- **Neověřeno:** servery běžely na Linuxu; Unicode (NFC/NFD) u serveru na macOS/Windows se může chovat jinak.
- **Neověřeno:** zda rclone vůbec vrací ETag složky (viz oprava nástroje) a zda to jde zapnout volbami (`--etag-hash`, `--dir-cache-time`, `--vfs-cache-mode`); testován byl jen výchozí stav.
- **Neověřeno:** zda jiná databáze/cache u Nextcloudu nebo jiná verze mění ETag i při zápisech v téže sekundě (testováno SQLite, jedna verze).
- Netestovány souběžní klienti ve stejné milisekundě (jen sekvenční zápisy).
- K rozhodnutí: zobrazovat servery bez `If-Match` jako „podporováno s omezením“ (návrh), nebo je blokovat?
- K rozhodnutí: přidat do CI opakovatelný test kompatibility (service kontejnery v GitHub Actions) pro „Testy kompatibility“ z [06-sync.md](../06-sync.md). Doplněno: job „WebDAV (integration)“ v `.github/workflows/ci.yml` testuje proti Apache `mod_dav` a rclone; Nextcloud a nginx v CI nejsou.

## Doplnění z implementace adaptéru (F4-2, issue #40)

Zjištěno při testech adaptéru proti Apache `mod_dav` (bez změny závěrů výše):

- **MOVE do neexistující složky:** Apache 2.4.67 odpovídá `500` („Could not rename resource“), ne `409`. Adaptér při neúspěšném `MOVE` (mimo 412 a 401) vytvoří cílovou složku a zkusí to jednou znovu.
- **`DELETE` s `If-Match` na čerstvý soubor:** stejně jako u `PUT` Apache odmítne (412) slabý ETag v silné podobě, dokud soubor není starší než sekunda. Adaptér i u `DELETE` počká 1,5 s, znovu zjistí verzi a zopakuje.
- **ETag z velikosti a času po sekundách:** Apache na macOS (systémový `httpd`) vrátil stejný ETag pro dva různé soubory stejné velikosti vytvořené po sobě v téže sekundě (smazání a nové vytvoření). Je to stejná třída rizika jako bod 5 (Nextcloud): `If-Match` ani porovnání verzí takovou změnu nepozná. Na Linuxu v kontejneru ADR naměřil jiné chování (0 z 12 shodných dvojic), proto se to nesmí řešit ani předpokladem, ani úpravou testů, ale v adaptéru a enginu (rozhodnutí níže).

### Rozhodnutí: „racy“ vzdálená verze (zmírnění bodu 5)

- **Probe:** šest zápisů stejné velikosti hned za sebou; shodný ETag dvou po sobě jdoucích zápisů = `unreliableETags` (ETag z velikosti a času v sekundách). Server se pozná měřením, ne podle hlaviček.
- **Příznak u souboru:** `RemoteFileInfo.isRacy` je pravda, když je ETag slabý (`W/`), nebo když je na serveru s `unreliableETags` soubor změněn méně než 2 s před odpovědí (hlavička `Last-Modified` proti `Date` serveru, tedy hodinami serveru, ne klienta), a vždy hned po našem vlastním zápisu. Jakmile uplyne sekunda, žádný další zápis už stejný ETag nedostane.
- **Engine:** záznam stavu si pamatuje `remoteRacy`. Když je pravda a vzdálená verze se shoduje se záznamem, engine před rozhodnutím stáhne obsah a porovná hash s posledním známým (pravidlo „racy“ jako u lokálního času). Jiný hash = vzdálená změna (stažení nebo konflikt), shoda a dost starý soubor = příznak se smaže. Dokud je soubor ještě v té sekundě, engine na něj nezapisuje ani ho nemaže: cesta se odloží (`deferred`) na další běh, takže `If-Match` s nespolehlivou verzí nikdy nepřepíše cizí zápis. Přesun podle hashe se u racy záznamu provede až po ověření obsahu.
- **Vlastní zápis:** pokud server vrátí po zápisu jiného obsahu stejnou verzi jako předtím, cesta se označí jako racy i na serveru, který probe považoval za spolehlivý.
- **Cena:** jeden `GET` na soubor během dvou sekund po zápisu (a na soubory, které engine v tu chvíli zpracovává). Soubory starší než dvě sekundy se chovají jako dřív.
