# 23 – Dobrovolná podpora vývoje

Dobrovolná podpora Note62 bez placených výhod: jak vypadá výzva v aplikaci, co se stane po kliknutí, jak se ukládají a synchronizují preference, co aplikace záměrně neumí a jak vypadá platba na webu. Na konci jsou akceptační testy, otevřené otázky a rozdělení na issues.

**Stav: aplikace pro Mac je hotová podle tohoto návrhu (#1051), jen synchronizace volby mezi Macy čeká na oprávnění iCloud. Zdroj: issue #739 (zadání v0.4).**

## Cíl a hlavní pravidlo

Note62 je zdarma. Přispěvatel má stejné funkce jako kdokoli jiný. Částka, úspěch platby, vratka ani ukončení pravidelného příspěvku nemění chování aplikace. Vypnutí výzev je bezplatná volba dostupná každému.

Z toho plyne podoba řešení:

- **Žádné placené výhody.** Ikona v menubaru s rychlou plochou ([#718](https://github.com/note62/note62/issues/718)) i výběr ikon pro menubar a Dock zůstávají zdarma pro všechny.
- **Aplikace přispěvatele nerozpoznává.** Nezná jeho identitu, nezjišťuje stav podpory a nevolá žádné platební API.
- **Platby řeší jen web.** Zpracování plateb, evidence pro účetnictví, vratky a správa opakovaných plateb jsou na webu. Platební údaje se do aplikace nevracejí.
- Výzva nikdy nepřeruší psaní a neotevírá vyskakovací okna.

## Rozsah

- **Mac (přímá distribuce):** jediná platforma s výzvou. Mac se distribuuje jen z webu (Developer ID, Sparkle); Mac App Store se ruší ([11](11-distribuce.md)). Web podpory se otevře v systémovém prohlížeči.
- **iOS / iPadOS:** žádné výzvy ani platební odkazy, v žádném stavu. Aplikace v App Store je zdarma.
- Nákupy v aplikaci (StoreKit) ani Ko-fi se v první verzi nepoužijí.

## Výzva v aplikaci (Mac)

- **Odznak** s textem „Přispět na vývoj“ a ikonou srdce (Lucide `heart`), červený, na konci lišty záložek před tlačítky. Klik otevře malé okénko se třemi volbami (viz níže).
- **Položka „Podpořit vývoj“ v menu** Note62 a **tlačítko v okně O aplikaci** zůstávají vždy dostupné, i když jsou výzvy vypnuté.
- **Nastavení › Podpora** (skupina Aplikace): otevřít web podpory a spravovat připomínky. Opětovné zapnutí vypnutých výzev je jen výslovná volba tady.
- Žádné bannery přes obsah, žádné omezení funkcí.
- Stránka podpory je `https://note62.com/support/` (`SupportModel.pageURL`, jediné místo s adresou); jazyk si vybere web sám.

### Okénko po kliknutí na odznak

| Volba | Co se stane |
| --- | --- |
| **Podpořit vývoj** | Nejdřív trvale vypne výzvy a uloží nastavení, až pak otevře stránku podpory v prohlížeči. Odkaz neobsahuje identifikátor uživatele. Když se prohlížeč neotevře, aplikace nabídne zkopírování odkazu. Výzvy zůstanou vypnuté i při zrušené platbě. |
| **Už nezobrazovat** | Stejná trvalá změna bez otevření webu. |
| **Později** | Odloží výzvu o 90 dní. Stejně se chová zavření křížkem, klávesou Esc i klikem mimo okénko. |

„Podpořit vývoj“ znamená totéž všude, i v menu, v okně O aplikaci a v Nastavení: nejdřív vypne výzvy, potom otevře stránku. V okně O aplikaci se pak do ukončení aplikace ukazuje poděkování (neukládá se); tlačítko podpory tam zůstává.

### Frekvence

První výzva se smí ukázat nejdříve 30 dní od prvního spuštění, každá další nejdříve 90 dní od předchozího zobrazení. Nikdy nepřeruší psaní: odznak se objeví jen při otevření okna nebo při přepnutí do aplikace a nebere fokus. Odznak, na který nikdo neklikl, zůstane do ukončení aplikace. U instalací starších než tato funkce se 30 dní počítá od prvního spuštění verze, která ji má.

## Preference a synchronizace

Mac ukládá nastavení lokálně (`UserDefaults`). Synchronizace přes `NSUbiquitousKeyValueStore` je připravená (`SupportModel` umí druhé úložiště za protokolem `SupportPreferenceStore`), ale nezapojená, protože aplikace nemá oprávnění iCloud; volba proto zatím platí jen na daném Macu. Identifikátor kontejneru musí být stabilní mezi vydáními. Do preferencí nepatří e-mail, historie příspěvků ani identifikátor platební brány.

| Klíč | Význam |
| --- | --- |
| `firstLaunchAt` | lokální datum první instalace, nikdy se nesynchronizuje |
| `remindersDisabled` | trvalé vypnutí výzev |
| `nextReminderDate` | nejbližší povolené datum další výzvy |

Pravidla:

- Výchozí hodnotu `false` se nezapisuje přes existující nastavení.
- Při souběhu má přednost vypnutí a pozdější datum.
- Opětovné zapnutí vyžaduje výslovnou volbu v nastavení. Mac, na kterém byly výzvy vypnuté, zůstane vypnutý, i když je někdo zapne na jiném.
- Při startu jsou výzvy skryté do načtení preferencí; při chybě čtení zůstanou skryté, dokud je uživatel v nastavení znovu nezapne.
- Vypnutí se uloží lokálně i offline a po návratu sítě se synchronizuje.

**Oprávnění iCloud u Developer ID** (klíč-hodnota úložiště) je třeba zapnout u App ID a v provisioning profilu, přidat do entitlements (`com.apple.developer.ubiquity-kvstore-identifier`) a ověřit v podepsaném notarizovaném buildu mimo Store; rozhodne a ověří vlastník. Bez synchronizace platí volba jen na daném Macu a na jiném zařízení nelze úplné potlačení výzev zaručit.

**Omezení bez identity:** platbu zahájenou mimo aplikaci (např. přímo z webu) aplikace nepozná. Stránka poděkování proto uvede cestu k vypnutí výzev a nabídne otevření stejného nastavení v Note62. Návrat z prohlížeče se nikdy nepovažuje za potvrzení platby.

## Co se z dřívějších návrhů ruší

Neimplementuje se: identita a profily přispěvatelů, token v Klíčence, obnova e-mailem v aplikaci, kontrola stavu podpory, úrovně a stav „Lifetime“, bodové součty, odznaky ani lhůty závislé na platbě, ceník v aplikaci, odměny pro přispěvatele a server podpory pro aplikaci. Aplikace nevolá platební API. Pokud nějaká testovací verze evidovala podporu, převede se známé vypnutí nebo placený stav na trvalé vypnutí připomínek.

## Web jako jediné místo plateb

Web nabídne všem stejnou cestu na stránku podpory. Webhooky platební brány slouží jen webu a účetnictví.

- **Texty:** příspěvek je dobrovolný, nepřidává funkce, kredit pro vlastního AI asistenta uživatele ani záruku budoucích aktualizací; připomínky lze zdarma vypnout. Neslibovat konkrétní množství čehokoli za příspěvek. Slovo je „příspěvek“ nebo „poděkování“, nikdy „dar“ ani „charita“.
- **Ukrajina:** desetina každého příspěvku jde na podporu Ukrajiny; web to uvádí.
- **Navržené částky** (bez úrovní členství, výchozí je jednorázová volba):

  | Frekvence | Rychlá volba |
  | --- | --- |
  | Jednorázově | 5, 10, 25, 50, 100 nebo vlastní částka |
  | Měsíčně | 3, 5, 10, 20 nebo vlastní částka |

  Měny jsou jen EUR (výchozí) a USD. Dřívější ceník se nepřebírá. Vlastní měsíční částka se ověří v testovací integraci.
- **Opakovaná platba:** web výslovně uvede pravidelnost a nabídne správu i zrušení bez účtu Note62.
- **Volitelně** měsíční souhrn skutečných nákladů na AI a provoz, přijatých příspěvků a procenta pokrytí, s popisem, co výpočet zahrnuje. Bez slibů funkcí za dosažení cíle a bez zveřejňování údajů přispěvatelů.

## Akceptační testy

| Scénář | Očekávaný výsledek |
| --- | --- |
| Kliknutí na podporu a zavření webu bez platby | Po restartu žádná výzva; stejné nastavení jako po úspěšné platbě. |
| Bezplatné vypnutí, druhý Mac | Po synchronizaci výzva zmizí i na druhém Macu. Ověřit také opožděné doručení preference. |
| Odklad a opakovaný start | Do 90 dnů se výzva nevrátí. Trvalé vypnutí má přednost. |
| Zrušení, vratka, neúspěšná obnova | Žádná změna v aplikaci. Všechny funkce zůstávají dostupné. |
| Čistá instalace a běžné používání | Žádný požadavek na platební backend. Přímý odkaz na web neobsahuje identitu. |

Dále: první výzva nejdříve po 30 dnech od `firstLaunchAt`; při chybě čtení preferencí a před jejich načtením je výzva skrytá; iOS nemá žádnou výzvu ani platební odkaz.

## Otevřené otázky

1. **DPH:** před zapnutím ostrých plateb posoudit daňové dopady dobrovolných plateb. Ověřit, zda existuje přímá vazba mezi platbou a protiplněním u jednorázové i opakované formy, jak evidovat příjmy a zda vzniká nárok na odpočet DPH z nákladů. Platby se automaticky neoznačují za osvobozené ani za daňově odečitatelné dary.
2. **Oprávnění iCloud u Developer ID:** viz [Preference a synchronizace](#preference-a-synchronizace).

## Rozdělení na issues

- **[#1051](https://github.com/note62/note62/issues/1051) – aplikace:** odznak, okénko se třemi volbami, frekvence 30/90 dní, položka v menu a O aplikaci, Nastavení › Podpora, preference a jejich synchronizace, lokalizace, testy podle akceptačních scénářů.
- Web podpory (platby, texty, správa opakovaných plateb) je mimo toto repo.
