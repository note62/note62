# 16 – Zamčené poznámky

Jednotlivá poznámka nebo celá složka může být zamčená: obsah je na disku, na serveru i v historii verzí zašifrovaný a odemyká se Face ID / Touch ID nebo heslem. Funguje i ve vaultu bez šifrování na straně klienta (06). Priorita: vysoká, šifrovací jádro ve fázi 1, UI v Mac MVP.

## Chování pro uživatele

**Dva pojmy (rozhodnuto po proklikání demo verze, #184):** *ochrana heslem* je šifrování souboru (poznámka nebo složka; `.md.n62lock`, trvalé, dokud ji uživatel nezruší) a *zamknutí* je stav relace (klíč pryč z paměti, obsah chráněných poznámek skrytý). V rozhraní se jim říká „Chránit heslem…“ / „Zrušit ochranu heslem…“ (jedna poznámka nebo složka) a „Zamknout vše“ / „Odemknout vše“ (celá relace). V dokumentu zůstává kvůli kontinuitě „zamčená poznámka“ pro poznámku chráněnou heslem.

- **Chránit poznámku heslem:** kontextové menu → Chránit heslem…, nabídka Soubor, nebo ikona zámku v liště poznámky. Poprvé se nastaví heslo pro zamčené poznámky ve vaultu (a volitelně klíč pro obnovení).
- **Zamknout složku:** všechny poznámky ve složce se zašifrují, nové poznámky ve složce jsou zamčené automaticky.
- **Značka zamčené složky:** složka se zapíše jako zamčená do vlastního souboru `.note62/locked-folders/<id>.json` (`id` = prvních 16 B SHA-256 cesty v hex; obsah `{"version":1,"path":"…"}`). Jedna složka = jeden soubor, takže dvě zařízení offline nikdy nepíšou do téhož souboru a synchronizace je prostě sjednotí. Značka platí i pro podsložky. Nová poznámka (i z šablony a denní poznámka) v takové složce se uloží rovnou jako `Název.md.n62lock` zašifrovaná veřejným klíčem, bez odemknutí, a nikdy ne jako prostý text; když klíče nejdou přečíst, poznámka se nevytvoří. Poznámka přesunutá do zamčené složky se zamkne po přesunu; přejmenování nebo přesun složky značku přenese. Odemknutí složky natrvalo značku (i značky podsložek) zruší. Značka chrání jen poznámky vytvořené Note62 (a `n62`); jiný editor nebo synchronizace mimo aplikaci prostý soubor do složky položit může.
- **Otevření:** místo obsahu se zobrazí zámek a tlačítko Odemknout (Face ID / Touch ID, Apple Watch na Macu, záložně heslo).
- **Po zamknutí poznámky nebo složky se zamkne celá relace** (rozhodnutí F2-10b, bezpečnější varianta): po prvním nastavení hesla je relace odemčená jen kvůli zobrazení klíče pro obnovení a poznámka, kterou uživatel právě zamkl, by zůstala čitelná. Zamknutí proto zahodí klíč z paměti, zavře otevřenou poznámku a ukáže obrazovku zámku; další zamčené poznámky se odemknou Touch ID nebo heslem (zámek v ribbonu). Poznámky zamčené automaticky (nová v zamčené složce, přesun do ní) relaci nezamykají.
- **Zamknutí znovu:** automaticky po nastavitelné době nečinnosti (výchozí 5 min), při přechodu aplikace na pozadí (iOS), při uzamčení obrazovky nebo uspání (Mac), ručně ⌘L. Zamknutím se obsah smaže z paměti (editor, náhled, cache).
- **Odemknutí platí pro všechny zamčené poznámky ve vaultu** po dobu relace (návrh; volba „každou poznámku zvlášť“).
- **Odemknout trvale:** poznámku jde vrátit do běžného stavu (dešifrovat).
- V seznamech a stromu je u zamčené poznámky ikona zámku. Název souboru zůstává viditelný (návrh), obsah ne.

## Formát souboru

- Zamčená poznámka má příponu `.md.n62lock` (např. `Hesla k Wi-Fi.md.n62lock`), aby ji jiný editor neotevřel jako text a nepoškodil.
- Obsah souboru:

```
N62LOCK 1
{"alg":"AES-256-GCM","kid":"<ID páru klíčů vaultu>","wrap":"HPKE-X25519","encKey":"<base64>","nonce":"<base64>"}
<base64 šifrovaného obsahu>
```

- Šifruje se celý Markdown včetně frontmatteru.
- **Upřesnění formátu (F1-8):** `encKey` je `enc (32 B) || HPKE seal datového klíče (48 B)` v Base64, HPKE podle RFC 9180 (base, DHKEM X25519 / HKDF-SHA256 / AES-256-GCM). AAD obsahu je `"N62LOCK 1\nAES-256-GCM\n<nonce>"`, `info` HPKE je `"N62LOCK 1\nHPKE-X25519\n<kid>"` a `aad` HPKE je AAD obsahu: každé metadatové pole je autentizované, a přitom přebalení datového klíče na jiný pár nemění šifrový text. Metadata musí být kanonický JSON (pevné pořadí klíčů, bez mezer, bez neznámých polí), Base64 kanonické, soubor má přesně tři řádky. Kompletní popis a testovací vektory: `Packages/LockKit/README.md`.
- Každý soubor má vlastní náhodný datový klíč (256 bit). Ten je zašifrovaný **veřejným** klíčem pro zamčené poznámky (HPKE s X25519, CryptoKit). Zašifrovat tedy jde i bez odemknutí (nová poznámka v zamčené složce, Share extension, historie verzí na jiném zařízení), dešifrovat jen se soukromým klíčem. Změna hesla přebalí jen soukromý klíč, obsah se nemusí šifrovat znovu.
- Přílohy vložené do zamčené poznámky se ukládají zašifrované stejným způsobem (`fotka.jpg.n62lock`) a v náhledu se dešifrují jen v paměti.
- **Sdílené přílohy při zamykání:** příloha, na kterou odkazuje jen zamykaná poznámka, se zašifruje na místě. Příloha, na kterou odkazují i jiné (nezamčené) poznámky, se **nezašifruje na místě**: dialog zamknutí nabídne (a) vytvořit zašifrovanou kopii pro zamčenou poznámku a přesměrovat na ni její odkaz (výchozí; původní příloha zůstane ostatním poznámkám nešifrovaná a dialog na to upozorní), nebo (b) ponechat odkaz na nešifrovanou přílohu. Zamknutí nikdy nezmění přístup jiných poznámek k jejich přílohám.

## Klíče

| Klíč | Kde je | Chráněný |
| --- | --- | --- |
| Veřejný klíč pro zamčené poznámky (X25519) | `.note62/lock-keys/<kid>.json` (synchronizuje se) | nechráněný – slouží jen k šifrování |
| Soukromý klíč pro zamčené poznámky | zabalený v `.note62/lock-keys/<kid>.json` (synchronizuje se) | heslem: KDF PBKDF2-HMAC-SHA256 (parametry v souboru, později lze přidat Argon2id) |
| Odemčená kopie soukromého klíče na zařízení | Keychain, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` + `SecAccessControl` s `.biometryCurrentSet` (Face ID / Touch ID) | biometrií; při změně biometrie (nový otisk) se klíč zneplatní a je potřeba heslo |
| Klíč pro obnovení (volitelný) | vytiskne / uloží si uživatel (24 slov BIP-39 nebo QR); v souboru páru je jen soukromý klíč jím zabalený (`recoveryWrap`) | – |

- Heslo se na zařízení nikdy neukládá. Bez hesla a bez klíče pro obnovení jsou zamčené poznámky nenávratně ztracené – aplikace to při nastavení jasně řekne.
- **KDF (rozhodnuto ve fázi 1, F1-8):** PBKDF2-HMAC-SHA256, výchozí 600 000 iterací, sůl 16 B, z `_CryptoExtras` ve swift-crypto (CommonCrypto na Apple, BoringSSL na Linuxu), bez nové závislosti. Argon2id by vyžadoval nativní knihovnu (libsodium), kterou nelze bez dalšího úsilí ověřit na macOS, iOS i Linuxu. Algoritmus a parametry jsou v souboru páru klíčů (`kdf.alg`), takže Argon2id jde přidat později bez změny formátu. Při otevření se odmítnou parametry pod 210 000 a nad 10 000 000 iterací.
- Stejný formát a stejné klíče později použije šifrování celého vaultu (06), aby existoval jen jeden šifrovací mechanismus.
- HPKE je v CryptoKit od macOS 14 / iOS 17, minimum aplikace (15/18) to pokrývá.

## Co zamčená poznámka nedělá

| Oblast | Chování |
| --- | --- |
| Index a hledání | indexuje se jen název. Fulltext a sémantické hledání jen v odemčené relaci přes dočasný index v paměti |
| Úkoly | úkoly ze zamčených poznámek se ve výchozím stavu neobjevují v pohledech, notifikacích, widgetech ani exportech (volba: zobrazit jen text bez detailů) |
| Spotlight, widgety, Handoff, náhled v přepínači aplikací | nic z obsahu; v přepínači aplikací se odemčená poznámka rozostří |
| Agent, MCP, headless | obsah se agentovi nikdy nepošle, MCP vrací jen „zamčeno“; `note62d` zamčené soubory jen synchronizuje |
| Odkazy | `[[Zamčená poznámka]]` funguje (název je znám); vložení `![[…]]` ukáže „Zamčeno“ |
| Přejmenování a přesun jiných poznámek | index nezná odkazy uvnitř zamčených poznámek. Přejmenování nebo přesun poznámky či přílohy proto zapíše **odložený přepis** jako záznam do žurnálu `.note62/lock-journal/` (stará cesta → nová cesta, čas; viz Synchronizace níže). Při příštím odemknutí aplikace odložené přepisy aplikuje na zamčené poznámky (odkazy podle 02, včetně odchozích relativních odkazů přesunuté zamčené poznámky) a znovu je zašifruje. Dialog přejmenování upozorní, že zamčené poznámky se upraví až po odemknutí; když je vault odemčený, přepíšou se hned. Odkaz, který se po odemknutí nepodaří jednoznačně přepsat, se zobrazí v seznamu k ruční opravě. **Stav (F2-5):** žurnál ještě není; dialog přejmenování na Macu na zamčené poznámky upozorní a odkazy v nich se nepřepisují, text zamčené poznámky se kvůli tomu nikdy nedešifruje ([09](09-gui.md)) |
| Přílohy a „Nepoužité přílohy“ | přílohy zamčené poznámky jsou zašifrované (`.n62lock`) a příkaz „Nepoužité přílohy“ (05) je **nikdy nenabízí** ke smazání. Nezašifrované přílohy nabídne jen tehdy, když nejsou ve vaultu žádné zamčené poznámky, nebo po odemknutí, kdy se odkazy ze zamčených poznámek projdou v paměti; jinak je výsledek označený „neúplný – zamčené poznámky nebyly prohledány“ a nabídne odemknout |
| Export, tisk, sdílení | jen v odemčeném stavu a po potvrzení |
| Schránka | kopírování z odemčené poznámky jde do schránky s expirací (`UIPasteboard` `expirationDate`, na Macu vymazání po 2 min – návrh) |

## Synchronizace a historie

- Na server jde jen šifrovaný soubor. Server ani headless obsah nevidí.
- **Zamknutí a odemknutí jako přechod:** změna `Poznámka.md` → `Poznámka.md.n62lock` (a obráceně) se zaznamená jako přechod v žurnálu `.note62/lock-journal/` (cesta, ID poznámky, směr, čas, zařízení) a synchronizace ho zpracuje **před** běžným porovnáním po cestách. Neplatí pro ni pravidlo „změna vyhrává nad smazáním“ (06).
- **Žurnál bez konfliktů:** každý záznam (přechod zamknutí/odemknutí, odložený přepis odkazů) je **samostatný soubor, který se už nikdy nemění**: `.note62/lock-journal/<čas>-<ID zařízení>-<UUID>.json`. Dvě zařízení offline tak vytvoří různé soubory a synchronizace je prostě sjednotí – nevzniká konflikt jednoho sdíleného souboru. Záznamy starší než 90 dní, které už zpracovala všechna známá zařízení, se mažou.
- **Pořadí kroků synchronizace:** (1) synchronizovat `.note62/locked.json` a `.note62/lock-keys/` (klíče), (2) stáhnout a nahrát nové záznamy žurnálu, (3) zpracovat všechny přechody, (4) teprve potom porovnávat ostatní cesty. Pokud se krok 1 nebo 2 nepovede celý (výpadek sítě), nebo přechod vyžaduje klíč, který zařízení nemá, synchronizace poznámek se v tomto běhu neprovede a stav synchronizace to ukáže.
- **Páry klíčů jako samostatné soubory:** každý pár klíčů má vlastní soubor `.note62/lock-keys/<kid>.json` (veřejný klíč, zabalený soukromý klíč, parametry KDF); `.note62/locked.json` jen určuje, který `kid` je hlavní. Každý zamčený soubor nese `kid`, kterým je zašifrovaný, takže se dá dešifrovat i starším nebo souběžně vzniklým párem.
- **Souběžné první nastavení:** když dvě zařízení offline nastaví zámek poprvé, vzniknou dva páry klíčů ve dvou různých souborech a oba se zachovají (nepřepisují se). Při příštím odemknutí aplikace zjistí, že existuje víc párů, požádá o heslo k druhému páru (pokud se liší), **přebalí** datové klíče jeho souborů na hlavní pár (obsah se znovu nešifruje) a starý pár označí jako **vyřazený**. Vyřazený pár se **nikdy nemaže**: jiná zařízení mohou mít v lokální historii verzí a v base verzích synchronizace data zašifrovaná jeho `kid`. Jeho soukromý klíč se po migraci přebalí veřejným klíčem hlavního páru, takže k odemknutí všech starších verzí stačí jedno heslo. Nové šifrování vyřazený pár nikdy nepoužije.
- **Změna hesla** přepíše jen zabalený soukromý klíč v souboru páru, podmíněným zápisem (`If-Match`). Souběžná změna na dvou zařízeních: druhý zápis selže, zařízení stáhne nový soubor a požádá o nové heslo.
- **Přechod zahrnuje i přílohy:** záznam přechodu obsahuje kromě poznámky i přílohy, kterých se zamknutí týkalo, s druhem změny: **na místě** (výhradní příloha zašifrovaná na místě: původní cesta → zašifrovaná cesta) nebo **kopie** (sdílená příloha: vznikla zašifrovaná kopie, originál zůstává). Pro přílohy „na místě“ platí stejná pravidla jako pro poznámku, včetně souběžné úpravy níže (kresba upravená offline na jiném zařízení se zašifruje jako zamčená kopie konfliktu a nezašifrovaná se znovu nenahraje). U „kopií“ se originál dál synchronizuje normálně (ostatní poznámky dostanou úpravu); zamčená poznámka má svou zašifrovanou kopii ze stavu v okamžiku zamknutí.
- **Souběžná úprava nezašifrované kopie:** pokud jiné zařízení mezitím offline upravilo `Poznámka.md`, po synchronizaci zjistí přechod, svou upravenou verzi **zašifruje veřejným klíčem** a uloží jako zamčenou kopii konfliktu `Poznámka (konflikt …).md.n62lock`. Nezašifrovaná verze se na server znovu nenahraje a lokálně se bezpečně smaže. Po odemknutí jde kopii sloučit (třícestně, viz níže).
- Konflikt: obě verze se uloží jako zašifrované kopie. Třícestné sloučení proběhne po odemknutí na zařízení (base verze je v historii také zašifrovaná).
- Historie verzí ukládá zamčené poznámky zašifrované, náhled verze jen po odemknutí.
- **Starší nešifrované verze při zamknutí:**
  - Na zařízení, kde se poznámka zamyká, se všechny její dosavadní snímky v historii hned zašifrují (veřejným klíčem) a nešifrované originály se bezpečně smažou. Totéž platí pro base verzi v databázi stavu synchronizace.
  - Ostatní zařízení po synchronizaci poznají, že se z `Poznámka.md` stal `Poznámka.md.n62lock` (přesun + změna obsahu v jednom běhu), a svoje lokální snímky té poznámky zašifrují stejně – bez odemknutí, protože stačí veřejný klíč. Zařízení, které se dlouho nesynchronizovalo, to udělá při příští synchronizaci.
  - Historie, kterou si vede server `note62d` pro zápisy agentů (docs/13), je takovou kopií mimo aplikaci: jakmile server uvidí `Poznámka.md.n62lock` (za provozu, nebo při startu), smaže z ní verze cesty `Poznámka.md` i všech cest v chráněných složkách. Zamčená poznámka ani chráněná složka se agentům nečte, nepřepisuje ani nepřesouvá a `note62d restore` do nich nezapisuje.
  - Kopie mimo Note62 aplikace neovlivní: verze souborů na WebDAV serveru (např. historie souborů v Nextcloudu), zálohy disku, exporty. Dialog zamknutí to řekne a doporučí je promazat, pokud obsahovaly citlivá data.

## Konverzace agenta a zamčené poznámky (#189)

Agent nikdy nedostane text zamčené poznámky (kontext, výběr, nástroje ani návrhy; testy `aProtectedNoteNeverEntersTheConversation`, `aProtectedNoteOrFolderCannotBeReadThroughTheAgent`; navržené dotazy v prázdném panelu jsou pevné texty bez obsahu poznámek). Poznámka ale mohla být přečtena dřív, než ji někdo zamkl, a uložená konverzace by její text držela v čitelné podobě. Proto:

1. **Evidence.** Každá uložená konverzace si pamatuje poznámky, jejichž text do ní vstoupil. Zapisuje se strukturálně při přidání položky do přepisu: zpráva uživatele s poznámkou nebo výběrem, každý návrh úpravy (i z rychlé akce; nová poznámka až po použití návrhu), a dál výsledky nástrojů (`read_note`, `search_notes`, `list_tasks`) a u ACP agenta cesty z `fs/read_text_file` a z karet nástrojů. Volání, u kterého nejde říct, co přečetlo (hledání, příkaz shellu, čtení bez cesty, cesta, která je složka), označí evidenci jako **otevřenou**.
2. **Kdy je konverzace dotčená** (`ConversationEvidence.isAffected`): poznámka z evidence je chráněná teď (sama nebo složkou). Text do konverzace vstoupil, dokud poznámka chráněná nebyla (agent chráněnou nedostane), takže chráněná teď znamená zamčená později, i kdyby byla chráněná při vzniku konverzace a mezitím odemčená. Zbytek se podle jména říct nedá: otevřená evidence a poznámka z evidence, která už na své cestě není (přesun nebo smazání mimo aplikaci), znamenají dotčenou konverzaci při jakékoli **nově** chráněné poznámce. „Nově“ se měří proti otiskům chráněných cest při vzniku konverzace (`ProtectionDigest`: osm bajtů SHA-256 z cesty bez rozlišení velikosti písmen a bez přípony; velikost nezávisí na počtu poznámek a v souborech nejsou jména chráněných poznámek). Otisky se při každé kontrole zmenšují na to, co je chráněné pořád, takže poznámka odemčená a zamčená znovu mimo aplikaci je zase nová.
3. **Zamčení poznámky.** Před zašifrováním prvního souboru (`VaultSession.lockNotes(at:)`) projde aplikace uložené konverzace. Dotčená konverzace se zašifruje veřejným klíčem zámku (`LockedFile.encrypt`, odemknutí není potřeba), zapíše se jako `<id>.json.n62lock`, ověří se čtením, hlavička se přepíše na samotné datum, a nešifrované soubory se přepíšou nulami a smažou. Stejnou kontrolu dělá panel při změně chráněných cest z jiného zdroje (synchronizace, CLI), před každým uložením a před otevřením konverzace. Zápis běží přes frontu a před zápisem se ověří, že konverzace na disku není zapečetěná jiným oknem; pak se píše jen šifrovaně nebo vůbec.
4. **Co když nejde zašifrovat.** Chybí-li veřejný klíč nebo selže šifrování, konverzace se **smaže**, a seznam historie to řekne (poznámka „N konverzací bylo odstraněno…“, dokud ji člověk nepotvrdí). Soubor, který tato verze nepozná (novější verze formátu, poškozený), se nikdy nemaže: zapečetí se, jak je, a když to nejde, zůstane a zaloguje se.
5. **V seznamu** je zašifrovaná konverzace jen „Zamčená konverzace“ (bez názvu, s datem poslední změny; zamčení datum neposune). Otevřít ji a psát v ní jde jen při odemčených poznámkách; po „Zamknout vše“ se otevřená i zobrazená zamčená konverzace zavře a zmizí z paměti panelu. Dál se ukládá jen šifrovaně. **Agent z ní nic nedostane:** začíná s novým kontextem, bez `session/load` a bez předání dřívějšího obsahu (ani při pozdějším přepnutí agenta), protože dřívější odpovědi mohou citovat poznámku, kterou agent už smět nemá. Panel to řekne poznámkou v přepisu. Každé okno má vlastní zámek (vlastní `VaultLockModel`), takže „Zamknout vše“ zavře konverzaci v okně, ve kterém se zamklo; druhé okno ji zavře při svém zamčení a do té doby ji drží jen v paměti odemčené relace.
6. **Zobrazená jen ke čtení** (jiné vyloučené složky) se hlídá jako otevřená konverzace: když se zamkne poznámka, kterou drží, odejde z obrazovky.
7. **Odstranění ochrany** konverzaci nedešifruje: zůstane zamčená a jde ji smazat.
8. **Přesun a přejmenování.** Přesuny v aplikaci (`remapPaths`) evidenci následují. Přesun nebo smazání mimo aplikaci (Finder, synchronizace) cestu z evidence rozbije; taková konverzace se pak považuje za dotčenou při každé nově chráněné poznámce (fail closed). Nevýhoda: občas se zašifruje konverzace, která dotčená nebyla; nikdy naopak.
9. **Co tohle neslibuje.** Čitelné soubory se po zašifrování smažou a přepíšou nulami, ale to je poctivě jen snaha: průběžné ukládání uvolňuje bloky starých verzí bez přepisu, na APFS a SSD přepis nulami nezaručí, že původní bloky zmizí, a lokální snímky svazku (Time Machine, APFS) mohou starší čitelnou verzi zachytit. Složka je ze záloh vyloučená, snímky tím ale nemizí. Skutečnou ochranu proti čtení smazaných bloků dává šifrování disku (FileVault), ne Note62.
10. **Co Note62 ovlivnit nemůže:** záznamy relací, které si vede ACP agent sám mimo Note62, a data, která už dostal poskytovatel přímého API. Dialog „Chránit heslem“ i Nastavení › Agent › Soukromí to říkají.

## Bezpečnostní poznámky

- Odemčený obsah je jen v paměti procesu. Žádné dočasné soubory na disku (náhled dostane obsah přímo, ne přes soubor; cache náhledu pro zamčené poznámky vypnutá).
- Zámek chrání data na disku, na serveru a před náhodným pohledem. Nechrání před útočníkem, který ovládá odemčené zařízení během odemčené relace.
- Kryptografický návrh projde před vydáním nezávislou kontrolou (otevřená otázka, kdo).

## Stav v Mac aplikaci (F2-10)

- **Ochrana a zamykání:** kontextové menu poznámky a složky (Chránit heslem…, Zrušit ochranu heslem…), nabídka Soubor (stejné položky pro vybranou složku nebo otevřenou poznámku, Zamknout vše ⌘L, Odemknout vše…), ikona zámku v liště poznámky vedle přepínače Editor / Vedle sebe / Náhled (nechráněná poznámka: Chránit heslem…; chráněná: stav a Zrušit ochranu heslem…) a ikona Zamknout vše / Odemknout vše v ribbonu. Samostatná nabídka „Zamčené poznámky“ už není. Zamknutí po nečinnosti a klíč pro obnovení (vytvořit, obnovit heslo) jsou v Nastavení › Zabezpečení. Zamknutí poznámky nepotřebuje heslo, jen veřejný klíč; poprvé dialog nastaví heslo a nabídne klíč pro obnovení (24 slov, zobrazí se jednou, schránka se po 2 minutách vyprázdní).
- **Soubor při zamknutí:** `Poznámka.md.n62lock` se zapíše exkluzivně (nikdy přes existující soubor), ověří se, zkontroluje se, že zdroj se mezitím nezměnil, a teprve pak se nešifrovaný soubor smaže (ne do Koše). Při změně zdroje zůstanou oba soubory a aplikace to ohlásí. První vytvoření klíčů používá stejný zámek `.note62/locked.json.lock` jako `n62 lock`, takže vznikne jediný pár.
- **Odemčená poznámka:** text je jen v paměti. Ukládání šifruje a soubor `.n62lock` atomicky nahradí; žádný dočasný soubor s prostým textem, náhled dostane text přímo, poloha kurzoru zamčené poznámky se nezapisuje do stavu oken. Přílohy se do zamčené poznámky zatím nevkládají (viz Mimo rozsah v PR), export a tisk jsou u zamčené poznámky vypnuté, dokud se neodemkne natrvalo.
- **Klíč na zařízení:** po odemknutí heslem se soukromý klíč uloží do Keychainu (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, `SecAccessControl` `.biometryCurrentSet`). Když to nejde (nepodepsaný build, chybějící entitlement `keychain-access-groups`, chyba `-34018`), zůstává jen heslo a aplikace to řekne (`VaultLockModel.deviceKeyStoreFailed`: poznámka v dialogu po nastavení a na obrazovce odemknutí: Touch ID není dostupné, odemyká se heslem). Hláška „Touch ID ještě není pro vault dostupné“ před prvním odemknutím heslem je neutrální informace, ne chyba.
- **Ribbon:** ikona zámku dole u Nastavení, jen ve vaultu s nastavenými klíči. Odemčeno = otevřený zámek (klik zamkne vše, ⌘L), zamčeno = zavřený zámek (klik otevře dialog Touch ID / heslo / klíč pro obnovení).
- **Automatické zamknutí:** nečinnost (výchozí 5 min, volba v nabídce, `lockIdleMinutes` v `UserDefaults`), uspání, zamčená obrazovka, zavření okna. Zamknutí uloží otevřenou poznámku (zašifrovaně) a zahodí její text z editoru i náhledu; když se uložit nepodaří, poznámka zůstane otevřená a aplikace to ohlásí.
- **Index:** zamčený soubor se indexuje jen jako název (příloha). Index maže řádky nulami (`secure_delete`) a po odstranění poznámky z indexu sloučí segmenty fulltextu (`optimize`) a vyprázdní žurnál (`VaultIndex.scrub()`). Paměť identit úkolů (`orphan_tasks` a spol.) drží jen otisk textu úkolu, ne text. Text zamknuté poznámky tak nezůstane čitelný ani v souborech databáze.
