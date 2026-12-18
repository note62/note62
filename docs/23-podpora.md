# 23 – Dobrovolná podpora vývoje

Návrh dobrovolného příspěvku na vývoj Note62: kdo je přispěvatel, co za příspěvek dostane, kde se výzva ukazuje, kdy se skrývá, jak aplikace pozná přispěvatele bez registrace a jak vypadá server podpory. Na konci jsou otevřené otázky a rozdělení na dílčí issues.

**Stav: návrh, vývoj zatím neběží. Zdroj: issue #739.**

## Cíl a hlavní pravidlo

Note62 zůstává zdarma. Dobrovolný příspěvek je poděkování, ne podmínka používání. Všechny funkce poznámek (editor, náhled, synchronizace, úkoly, agent) jsou dostupné zdarma a offline.

**Hlavní pravidlo:** výzvu k příspěvku smí Mac zobrazit jen při **ověřeném** stavu „bez podpory“. Při jakékoli nejistotě zůstane skrytá. Výzva nikdy nepřeruší psaní a neotevírá vyskakovací okna.

Repo je veřejné a aplikaci si může sestavit kdokoli, takže odměny jsou spíš poděkování než ochrana. Složitost řešení tomu odpovídá: žádné licenční klíče ani obfuskace.

## Pojmy

- **Přispěvatel:** uživatel, který na vývoj přispěl a jehož podpora je podle serveru platná (stav `active`, `grace` nebo `lifetime`). Používá se tento pojem; ne „předplatitel“ ani „podporovatel“.
- **Příspěvek:** jednorázová nebo opakovaná platba přes platební bránu, viz [Ceník](#ceník-pracovní).
- **Server podpory:** služba, která přijímá oznámení platební brány a eviduje, kdo je přispěvatel. Je v soukromém repu `note62/backend`; ve veřejném repu je jen klient v aplikaci a popis rozhraní v tomto dokumentu.
- **Výzva:** červený odznak „Přispět na vývoj“, položka v menu a tlačítko v okně O aplikaci.

## Rozsah

- **Mac (přímá distribuce):** jediná platforma s výzvou a odměnami. Mac se distribuuje jen z webu (Developer ID, Sparkle); Mac App Store se ruší ([11](11-distribuce.md)). Platba se otevře v systémovém prohlížeči.
- **iOS / iPadOS:** žádné výzvy, platební odkazy ani nákupy v aplikaci, v žádném stavu. Aplikace v App Store je zdarma. Případná synchronizace stavu přispěvatele na iPhone není podmínkou prvního vydání.
- Nákupy v aplikaci (StoreKit) ani Ko-fi se v první verzi nepoužijí.

## Odměny pro přispěvatele

Ostatní funkce zůstávají zdarma. Přispěvatel dostane:

- **Ikona v menubaru s rychlou plochou** ([#718](https://github.com/note62/note62/issues/718)) je dostupná jen přispěvatelům.
- **Výběr ikony** pro menubar a pro Dock (varianty ikon, např. srdíčko místo puntíku).
- Další drobnosti se teprve vymyslí; každá musí být kosmetika nebo pohodlí, ne základní funkce poznámek.

Po vypršení podpory odměny přestanou platit (ikona v menubaru se vypne, vybraná ikona se vrátí na výchozí). Poznámky a nastavení se nijak neomezí.

## Kde se výzva ukazuje

- **Odznak** s textem „Přispět na vývoj“, červený, na konci lišty záložek. Klik vede na web s vysvětlením (ne rovnou na platbu).
- **Položka v menu** Note62 (nebo Nápověda).
- **Tlačítko v okně O aplikaci**; případně i jinde v Nastavení › Podpora.
- Žádná vyskakovací okna, žádné bannery přes obsah, žádné omezení funkcí.

**Po příspěvku:**

- odznak v liště záložek zmizí,
- položka v menu zmizí,
- v okně O aplikaci přibude poděkování a tlačítko zůstane (vede ke správě podpory),
- Nastavení › Podpora ukáže stav, poděkování a správu plateb.

Položka Nastavení › Podpora je dostupná vždy, z vlastní iniciativy uživatele, i když je výzva skrytá.

## Ceník (pracovní)

Pracovní hodnoty pro testovací prostředí, **ke schválení vlastníkem před vydáním**. Jediná měna je EUR.

| Varianta | Částka | Kdy nejdříve lze výzvu obnovit |
| --- | --- | --- |
| Měsíční | 1,99 € | 30 dní po konci zaplaceného období |
| Roční | 19,99 € | stejná pravidla jako měsíční platba |
| Jednorázová | 4,99 € | po 3 kalendářních měsících |
| Vlastní částka | od 2 € | po 1 měsíci za každé celé 2 €, nejméně 1 měsíc; pro 4,99 € vždy 3 měsíce |
| Lifetime | 49,99 € | nikdy, pokud platba zůstane platná |

**Lifetime:** součet všech úspěšně zaplacených částek včetně obnovení předplatného, před poplatky a po odečtení vratek. Po dosažení hranice (v testech 4 999 eurocentů) aplikace jednou poděkuje a nabídne správu pokračujícího předplatného; další inkaso se samo nezastaví. Opakované jednorázové příspěvky prodlužují lhůtu od pozdějšího z data platby a konce dosavadní jednorázové lhůty. Peníze se ukládají jako celá čísla v centech.

## Pravidla skrytí výzvy

Výzva zahrnuje odznak, položku v menu i dialog. Pravidla se vyhodnocují **v tomto pořadí**, první platné rozhoduje:

1. **Vždy skrýt:** na iOS, po ručním vypnutí uživatelem, nebo při posledním známém stavu `lifetime`, dokud server nepotvrdí změnu.
2. **Skrýt při nejistotě:** chybí identita, probíhá obnova, čeká se na platbu (`pending`), server neodpovídá (`unknown`) nebo se řeší sporná platba. Aplikace při spuštění začíná se skrytou výzvou.
3. **Skrýt po dobu podpory:** platí nejdelší z aktivních lhůt. Zrušení obnovy nezkracuje už zaplacené období. Po uplynutí lhůty se vyžádá čerstvé potvrzení serveru.
4. **Jinak** po 30 dnech používání smí aplikace ukázat nenápadnou výzvu nejvýše jednou za 90 dní. Před zobrazením vždy načte aktuální stav. Nikdy nepřerušuje psaní.

Čas určuje server (UTC), klient hodinám Macu nevěří.

## Identita bez registrace

Přispěvatel se nikde neregistruje.

- Mac vytvoří náhodný soukromý token (32 bajtů) a uloží ho do synchronizovatelné Klíčenky. Server uloží **jen jeho hash** a přidělí veřejné UUID profilu.
- Token se posílá jen přes HTTPS v hlavičce `Authorization: Bearer …`. Nikdy v URL, v logu, v poznámkách ani v metadatech platební brány.
- Při nové instalaci aplikace nejprve hledá existující identitu v Klíčence. Synchronizaci Klíčenky mezi dvěma Macy s podepsanou sestavou Developer ID je třeba ověřit na reálných zařízeních.
- Bez synchronizace Klíčenky nabídne aplikace „Obnovit podporu“ jednorázovým odkazem na e-mail použitý při platbě (viz [Obnova](#obnova-podpory-e-mailem)).
- Při kolizi dvou platících profilů se výzva skryje a nabídne se ruční sloučení.
- Žádný sběr osobních údajů, žádná analytika. Obsah vaultu a čísla karet se k serveru ani k bráně nikdy nedostanou.

### Obnova podpory e-mailem

Jednorázový odkaz platí 15 minut, jde spotřebovat jednou a počet pokusů je omezený. Žádost s e-mailem vrací vždy stejnou odpověď (nesmí prozradit, zda e-mail existuje). Po potvrzení se nové zařízení připojí k původnímu profilu. Konkrétní podoba e-mailu je otevřená ([Otevřené otázky](#otevřené-otázky)).

## Tok platby

1. Mac požádá server o platbu. Server založí platební relaci u platební brány a vrátí její URL.
2. Mac URL otevře v systémovém prohlížeči. Před otevřením prohlížeče se výzva skryje.
3. Platební brána pošle serveru oznámení (webhook). Server ověří podpis, uloží platbu a při dalším dotazu vrátí stav.
4. Návrat z prohlížeče jen urychlí kontrolu stavu; uživatel může prohlížeč zavřít.

## Rozhraní serveru a stavy

Server podpory běží v soukromém repu `note62/backend`. Veřejně je zde jen kontrakt, aby šlo psát klienta a testy.

| Metoda a cesta | Smlouva |
| --- | --- |
| `POST /v1/profile` | idempotentní založení profilu podle tokenu, vrací UUID |
| `POST /v1/checkout` | vstup `plan`, případně `amountCents`; server validuje částku, ID pokusu předá bráně jako referenci a vrátí URL; opakování se stejným klíčem vrací stejnou relaci |
| `GET /v1/status` | stav přihlášeného profilu; při neuzavřeném pokusu ověří relaci u brány; při chybě vrací `unknown` |
| `POST /v1/portal` | krátkodobá URL pro správu vlastního předplatného u brány |
| `POST /v1/restore`, `POST /v1/confirm` | žádost s e-mailem vždy vrací 202; potvrzení s jednorázovým kódem připojí nový token |
| `POST /v1/webhook` | oznámení brány; ověřit podpis z původních bajtů těla, vrátit 2xx až po trvalém uložení události |

Příklad odpovědi stavu:

```json
{"state": "active", "currency": "EUR", "totalCents": 199,
 "paidThrough": "2027-01-18T10:00:00Z",
 "hideUntil": "2027-02-17T10:00:00Z", "pending": false}
```

Stavy: `unknown | pending | active | grace | lifetime | inactive`. Další kontrolu podmínek pro zobrazení výzvy dovoluje jen `inactive` bez čekající platby.

Server minimálně eviduje: profily a hashe tokenů, pokusy o platbu, vazby na zákazníka a předplatné u brány, účetní záznamy plateb a vratek, přijaté události a jednorázové kódy obnovy.

## Odolnost vůči chybám

- **Jedna platba, jeden záznam:** unikátní ID události i unikátní klíč platby. U předplatného se počítá jen zaplacená faktura podle jejího ID, u jednorázové platby podle ID platby. Dokončená relace sama nemusí znamenat zaplacení; ověřuje se stav „zaplaceno“, včetně opožděného potvrzení.
- Selhání platby, změny a ukončení předplatného se zpracují; při změně se načte aktuální stav od brány. Při vratce se přepočítá součet i lhůty z historie. Nepřiřazené události se uloží k opakování. Denně se porovnají neuzavřené pokusy a obnovy s bránou.
- **Obnova stavu v aplikaci:** výzva se skryje před otevřením prohlížeče; stav se zkontroluje při návratu, po 5, 15 a 60 sekundách a při dalším spuštění. Zrušený nebo opuštěný pokus se uzavře po ověření expirace u brány.
- Web bez vazby na profil nabídne obnovení e-mailem. Dokud uživatel platbu nepropojí, nelze ji na jiném zařízení automaticky rozpoznat.
- **Vzdálené vypnutí výzev** při incidentu musí být připraveno před spuštěním.
- Testovací a produkční klíče brány jsou oddělené.

### Akceptační scénáře (testovací režim brány)

| Situace | Očekávaný výsledek |
| --- | --- |
| Platba, zavření prohlížeče, restart aplikace | žádné probliknutí výzvy, po ověření stav `active` |
| Faktura dorazí před dokončením relace, webhook se opakuje | po spárování součet přesně 199 centů; neplatný podpis nic nezmění |
| Zrušení po první platbě 1,99 € | bez výzev do konce období + 30 dní; Lifetime nevznikne |
| Součet 4 998 → 4 999 centů | na hranici vznikne Lifetime; po částečné vratce pod hranici se přepočítá zbývající krytí |
| Nový Mac, vypnutá synchronizace Klíčenky | obnova e-mailem vrátí původní součet; druhé použití kódu selže |
| Offline, výpadek serveru, stav `pending` | žádná výzva; psaní a čtení fungují bez omezení |
| iPhone nebo iPad | žádná výzva ani platební odkaz v žádném stavu |

Testy klienta (výběr stavu, pořadí pravidel skrytí) běží proti zástupnému serveru bez sítě; scénáře s bránou se ověřují ručně v testovacím režimu.

## Otevřené otázky

1. **Platební brána:** Stripe (Checkout, Customer Portal, předávání identifikátoru platby), nebo služba typu merchant of record, která řeší DPH za prodejce. Rozhodne vlastník po konzultaci daní. **Rozhodnutí má vliv na rozsah odměn** a na část rozhraní (správa předplatného, vratky, obnova e-mailem).
2. **E-mail pro obnovu:** jaký e-mail se použije (ten z platby u brány, nebo vlastní zadaný), jak se zachází s údaji a jak vypadá text zprávy. Doladí se.
3. **Ceník a hranice Lifetime:** částky v tabulce výše a hranice 49,99 € jsou pracovní a vyžadují schválení; stejně tak sčítání plateb a ochranné lhůty.
4. **Další odměny** pro přispěvatele nad rámec ikon a ikony v menubaru.
5. **Synchronizace stavu na iPhone:** zda vůbec a jak; není podmínkou prvního vydání.

## Rozdělení na dílčí issues

Návrh; závislosti vedou shora dolů.

1. **Server podpory** (soukromé repo `note62/backend`): profil, platba, stav, webhook, evidence plateb, obnova, vzdálené vypnutí výzev. Ve veřejném repu jen odkaz na kontrakt z tohoto dokumentu.
2. **Identita a stav na Macu** (logika s testy): token v Klíčence, klient serveru, stavy, pravidla skrytí výzvy v pořadí vyhodnocení, obnova stavu po platbě. Bez UI.
3. **UI:** odznak „Přispět na vývoj“ v liště záložek, položka v menu, tlačítko a poděkování v okně O aplikaci, Nastavení › Podpora, web s vysvětlením. Lokalizace.
4. **Obnova přes e-mail:** žádost, jednorázový kód, připojení nového zařízení, řešení kolize profilů. Čeká na rozhodnutí o e-mailu.
5. **Odměny:** ikona v menubaru s rychlou plochou jen pro přispěvatele (závisí na [#718](https://github.com/note62/note62/issues/718)), výběr ikony menubaru a Docku.

Issues 1 a 2 lze vést souběžně po dohodě na kontraktu; 3 a 5 potřebují 2; 4 potřebuje 1 a 2 a rozhodnutí o e-mailu.
