# Note62 na Macu

Note62 je aplikace na poznámky v Markdownu. Poznámky jsou obyčejné soubory `.md` ve složce, kterou si vyberete (**vault**). Aplikace nad nimi přidává editor, náhled, hledání, úkoly, pohledy, zamykání, synchronizaci a agenty AI. Soubory můžete kdykoli otevřít i jiným programem.

Návod odpovídá stavu na větvi `main`. Požadavky: macOS 26 nebo novější; rychlé akce AI potřebují nastaveného poskytovatele (klíč API nebo Ollamu).

**Jedna verze pro Mac.** Mac App Store se ruší, Note62 pro Mac je jen přímá verze (stažená jako DMG). Nemá sandbox, lokální agenty (Claude Code, Codex a další programy v terminálu) spouští a aktualizuje se sama (Note62 › „Zkontrolovat aktualizace…“).

## Obsah

1. [První spuštění](#první-spuštění)
2. [Okno aplikace](#okno-aplikace)
3. [Poznámky, složky a přílohy](#poznámky-složky-a-přílohy)
4. [Editor](#editor)
5. [Náhled a export](#náhled-a-export)
6. [Hledání](#hledání)
7. [Úkoly](#úkoly)
8. [Pohledy](#pohledy)
9. [Denní poznámky, šablony a role složek](#denní-poznámky-šablony-a-role-složek)
10. [Zamčené poznámky](#zamčené-poznámky)
11. [Deníky](#deníky)
12. [Synchronizace a šifrování](#synchronizace-a-šifrování)
13. [Agenti a AI](#agenti-a-ai)
14. [Server MCP](#server-mcp)
15. [Koš](#koš)
16. [Vzhled a nastavení](#vzhled-a-nastavení)

## První spuštění

Při prvním spuštění se ukáže obrazovka **„Vítejte v Note62“** s textem „Poznámky jsou obyčejné soubory Markdown ve složce, kterou si vyberete.“:

- **„Otevřít existující složku…“** – vyberete složku, kde už poznámky máte (dialog „Vyberte složku s poznámkami“). Note62 v ní založí skrytou složku `.note62` se souborem `vault.json` (identita vaultu) a nic dalšího nemění.
- **„Vytvořit nový vault…“** – otevře dialog „Nový vault“: zadáte název, umístění (tlačítko „Vybrat…“) a případně zaškrtnete **„Vytvořit strukturu PARA“** (složky Inbox, Projekty, Oblasti, Zdroje, Archiv a Denní poznámky s přiřazenými rolemi). Tlačítko „Vytvořit“ je vypnuté, dokud je název neplatný (prázdný, s „/“ nebo „:“, začíná tečkou, je příliš dlouhý); dialog napíše proč. Do nového vaultu se přidá uvítací poznámka. Když složka s tímto názvem v umístění už je, Note62 nabídne „Otevřít jako vault“ (složka se otevře beze změny, bez struktury PARA) nebo „Zvolit jiný název“; nic se nepřepisuje ani nemaže.
- **„Poslední vaulty“** – seznam naposledy otevřených; položku odeberete z kontextové nabídky „Odebrat ze seznamu“.

Note62 si složku pamatuje (záložka s oprávněním) a při dalším spuštění otevře poslední vault. Když k ní přístup ztratí (složka se přesunula), ohlásí to a nechá vás ji vybrat znovu.

**Víc vaultů.** Jedno okno = jeden vault. Další vault otevřete v novém okně (Soubor › „Nové okno“, ⇧⌘N). Mezi vaulty přepnete v nabídce „Vaulty“ ve stavovém pruhu vlevo dole („Otevřít vault…“, „Nový vault…“, „Zavřít vault“).

Index pro hledání se vytvoří na pozadí; u velkého vaultu chvíli trvá („Indexuji…“ ve stavovém pruhu).

## Okno aplikace

Zleva doprava:

1. **Lišta ikon** (ribbon): „Soubory“, „Hledání“, „Úkoly“, „Pohledy“, „Denní poznámka“, „Deníky“ (kniha se srdcem), „Tagy“; dole zámek („Zamknout vše“ / „Odemknout vše…“, jen když vault má zamčené poznámky) a „Nastavení“.
2. **Postranní panel** – obsah podle ikony: strom složek, seznam pohledů úkolů, uložené pohledy, [deníky](#deníky) nebo tagy (všechny tagy vaultu s počtem poznámek; číslo s ikonou úkolu u tagu s otevřenými úkoly otevře jejich výpis). Skryjete ho ⌃⌘S.
3. **Poznámka** – nahoře karty (nová karta vznikne otevřením poznámky, třeba ⌘klikem), pod nimi lišta poznámky s cestou, zámkem a přepínačem zobrazení Editor / Vedle sebe / Náhled.
4. **Pravý panel** (⇧⌘A) se záložkami „Agent“, „Zpětné odkazy“, „Osnova“, „Vlastnosti“ a „Informace“.
5. **Stavový pruh** dole má tři části. Pod levým panelem je vault: stav synchronizace, indexace a Git. Uprostřed je to, co je otevřené: počet slov, zpětné odkazy a pozice kurzoru, nebo počty úkolů; kliknutí na počet slov ukáže řádky, znaky a jestli je poznámka uložená. Pod pravým panelem je stav agenta a jeho limity. Část schovaného panelu se přesune doprostřed a v úzkém okně se méně důležité údaje vynechají. „Ukládání…“ se objeví, jen když zápis trvá déle, „Neuloženo“ a jiné problémy mají výrazný štítek.

**Paleta příkazů** (⇧⌘P, „Zadejte příkaz…“) nabízí všechny příkazy z nabídek a další (přepnutí zobrazení, vzhled, téma, čísla řádků, rychlé akce AI). **Rychlé otevření** (⌘O, „Otevřít poznámku podle názvu…“) hledá poznámky podle názvu a aliasu; ⌘↩ otevře v nové kartě. Když nic nevyhovuje, Enter poznámku s tím názvem vytvoří.

## Poznámky, složky a přílohy

- **Nová poznámka:** ⌘N nebo tlačítko „Nová poznámka (⌘N)“ v postranním panelu; dostane název „Bez názvu“. Ze šablony: Soubor › „Nová poznámka ze šablony“. **Nová složka:** tlačítko „Nová složka“.
- **Kontextová nabídka poznámky:** „Otevřít“, „Otevřít v nové kartě“, „Přejmenovat…“, „Přesunout…“, „Chránit heslem…“. U přílohy navíc „Otevřít v systémové aplikaci“ a „Zobrazit ve Finderu“.
- **Přejmenování a přesun** (i přetažením ve stromu) přepíše odkazy v ostatních poznámkách. Dialog ukáže, kolik odkazů a poznámek se změní („Hledám odkazy…“, „Upravuji odkazy…“). Po dokončení se objeví lišta s tlačítkem „Zpět“, které vrátí vše do původního stavu; v postranním panelu funguje i ⌘Z. Odkazy uvnitř zamčených poznámek se nepřepíšou (dialog na to upozorní) a zamčené poznámky samy přejmenovat ani přesunout nejdou.
- **Archivovat:** v nabídce „…“ v liště poznámky, v kontextové nabídce stromu a karty, v nabídce Soubor, v paletě příkazů nebo ⌃⌘A (vybraná položka ve stromu, jinak otevřená poznámka). Poznámka nebo složka se přesune do kořene složky s rolí Archiv (původní struktura složek se nezachová) stejným dialogem jako přesun („Archivovat „…““), včetně přepisu odkazů a vrácení tlačítkem „Zpět“. Když roli Archiv nemá žádná složka, aplikace nabídne „Otevřít nastavení“ (Nastavení › Složky a role). Nejde archivovat zamčenou poznámku ani složku, která má roli nebo obsahuje složku s rolí. Co už v archivu je, akci nenabízí (`SharedUI/VaultSession+Archive.swift`, `Apps/Note62-macOS/NoteActions.swift`).
- **Přesunout do koše:** v nabídce „…“ v liště poznámky, v kontextové nabídce stromu a karty, v nabídce Soubor nebo ⌘⌫ ve stromu souborů. Poznámka se přesune hned, u složky se aplikace nejdřív zeptá („Přesunout „…“ do koše?“). Neuložený text se před přesunem uloží. Dole se na chvíli ukáže „„…“ je v koši“ s tlačítkem „Zpět“; vrátit jde i ⌘Z ve stromu. Zamčené poznámky (a složky, které je obsahují) se do koše přesunout nedají. Natrvalo se maže jen v [koši](#koš).
- **Přílohy:** obrázek nebo soubor vložte (⌘V) nebo přetáhněte do editoru. Uloží se do složky `attachments/` vedle poznámky jako `název-YYYY-MM-DD-HHMM.přípona` (nejvýš 256 MiB) a do textu se vloží `![[název]]`. Soubor přetažený na složku ve stromu se do ní zkopíruje. Obrázky a PDF se otevřou v prohlížeči přílohy („Zpět k poznámce“). Složky příloh jsou ve stromu skryté, dokud nezapnete „Zobrazit složky příloh ve stromu“ v Nastavení → Složky a role.
- **Soubory diagramů:** soubor `.mermaid`, `.mmd`, `.puml` nebo `.plantuml` ve vaultu se otevře v záložce jako prostý text (bez Markdownu, našeptávání a lomítkového menu) a v náhledu se vykreslí jako jeden diagram. Přepínač nahoře funguje jako u poznámky. Pravý panel u něj píše „Platí jen pro poznámky“. V zamčené složce zůstane v prostém textu (šifrují se jen poznámky). V diagramu PlantUML (blok v poznámce i soubor `.puml`) funguje `!include soubor.puml` z vaultu a přibalená knihovna C4 (`!include <C4/C4_Container>`), vše offline. Do poznámky ho vložíte přes `![[tok.puml]]` (v náhledu se vykreslí na místě vložení, i do exportu), `[[tok.puml]]` je odkaz, který soubor otevře. Nový soubor založí Soubor › „Nový diagram“ (Mermaid, PlantUML), nabídka složky ve stromu nebo paleta příkazů.
- **Zpětné odkazy** (pravý panel, ⌥⌘B): „Odkazují sem“ ukazuje poznámky, které sem odkazují. Poznámky, kde se název objevuje jen jako text, panel neukazuje; ty najdeš vyhledáváním.
- **Vlastnosti** (pravý panel): úprava frontmatteru YAML s typy „Text“, „Číslo“, „Datum“, „Zaškrtávátko“, „Seznam“, „Tagy“ („Přidat vlastnost“). **Informace:** cesta, vytvořeno, změněno, velikost, počty a stav šifrování.

## Editor

Editor ukazuje Markdown tak, jak je v souboru, se zvýrazněním syntaxe. Tagy (`#tag`), data (`@2026-12-24`) a štítky se kreslí jako barevné štítky (čipy), dokud do nich nevstoupíte kurzorem. Ukládá se samo (po sekundě nečinnosti); ⌘S uloží hned.

**Našeptávání:**

| Napíšete | Co se nabídne |
| --- | --- |
| `[[` | poznámky (a nadpisy po `#`, bloky po `^`); `![[` i soubory |
| `#` | existující tagy |
| `@` | výběr data: „Dnes“, „Zítra“, „Za týden“, „Příští pondělí“, čas a opakování; rozumí i slovům jako `zítra` nebo `pá` |
| `every ` (v úkolu) | opakování |
| `/` na začátku řádku nebo po mezeře | menu bloků: „Nadpis 1“ až „Nadpis 3“, „Úkol“, „Seznam“, „Číslovaný seznam“, „Citace“, callouty (včetně „Ty“, „Agent“ a vlastního názvu), „Tabulka“, „Kódový blok“, „Diagram Mermaid“, „Matematika“, „Oddělovač“, „Obsah“, „Dnešní datum“, „Štítek“, „Odkaz na poznámku“ a šablony |

**Odkazy:** ⌘-klik odkaz otevře. Odkaz, který nikam nevede, má přerušované podtržení, nejednoznačný je oranžový.

**Štítky:** `[text]{.badge .green}` – barvy šedá, modrá, zelená, žlutá, oranžová, červená, fialová.

Klávesové zkratky editoru jsou v [přehledu zkratek](zkratky.md#editor). Čísla řádků vypnete v Nastavení › Editor. Kódové bloky se podle jazyka nebarví a sbalování sekcí zatím není.

## Náhled a export

Přepínač nahoře u poznámky nebo zkratky: ⌘E přepíná Editor / Náhled, ⇧⌘E Editor / Vedle sebe. Při zobrazení vedle sebe se náhled posouvá s editorem.

Náhled vykreslí callouty (`> [!tip]`), zaškrtávací úkoly (kliknutím se přepnou i v souboru), tabulky, poznámky pod čarou, matematiku (KaTeX), diagramy Mermaid, PlantUML, Graphviz (blok `dot`) a myšlenkové mapy (blok `markmap`), vložené poznámky (`![[poznámka]]`), obsah (`${toc}`), bloky `tasks` a `view` („Otevřít jako pohled“) a vlastnosti z frontmatteru. Obrázky z internetu se samy nenačítají: pruh nad poznámkou je nabídne zobrazit nebo stáhnout do vaultu.

**Export:** Soubor › „Exportovat do HTML…“, „Exportovat do PDF…“, „Tisk…“ (⌘P).

## Hledání

**Hledat ve vaultu** (⌘K, „Hledat ve vaultu…“): pište a hledá se v textu všech poznámek. Velikost písmen a diakritika se ignorují (`ukol` najde „úkol“).

| Zápis | Význam |
| --- | --- |
| `slovo slovo` | obě slova (poslední i jako začátek slova) |
| `"přesná fráze"` | fráze |
| `tag:název` | jen poznámky s tagem (víc `tag:` = všechny musí být) |
| `path:složka`, `path:"Moje složka"` | jen ve složce |

Je-li zapnuté hledání podle významu (Nastavení › Hledání › „Hledat podle významu a v obrázcích a PDF“, výchozí zapnuto), objeví se přepínač „Kombinovaně“ / „Přesně“ / „Podle významu“ a hledá se i v textu obrázků (OCR) a PDF. Vše se počítá v tomto Macu. Enter otevře poznámku na místě výskytu.

Kliknutí na tag v seznamu Tagy (ikona „Tagy“ v liště) hledá `tag:název`; číslo s ikonou úkolu vedle něj ukáže otevřené úkoly s tagem. Tagy otevřené poznámky jsou v záložce „Vlastnosti“.

## Úkoly

Úkol je řádek seznamu se zaškrtávátkem:

```markdown
- [ ] Zavolat instalatérovi @2026-12-24 09:30 !! #doma
- [@] Rozpracovaný úkol
- [x] Hotový úkol @2026-12-10 done:2026-12-10
- [-] Zrušený úkol
- [ ] Promazat řetěz @2026-12-13 every week
```

| Část | Význam |
| --- | --- |
| `[ ]`, `[@]`, `[~]`, `[x]`, `[-]` | otevřený, rozpracovaný, odložený, hotový, zrušený |
| `@YYYY-MM-DD` a volitelně ` HH:MM` | termín |
| `!`, `!!`, `!!!` | priorita nízká, střední, vysoká |
| `every day`, `every 2 weeks`, `every mon,thu` | opakování (anglicky); po dokončení se nad úkol vloží nový s dalším termínem |
| `#tag` | tag |

V editoru: ⌘↩ přepne hotovo, ⇧⌘. rozpracováno, ⇧⌘, odloženo, ⇧⌘- zrušeno.

**Pohledy úkolů** (ikona „Úkoly“): „Dnes“, „Po termínu“, „Rozpracované“, „Nadcházející“, „Bez termínu“, „Hotovo“, „Podle oblastí“, k tomu „Kanban“ a „Kalendář“. Filtry „Složka“, „Tag“, „Priorita“; „Seskupit podle“ „Nic“ / „Oblast“ / „Projekt“ (oblasti a projekty podle [rolí složek](#denní-poznámky-šablony-a-role-složek)). U řádku: „Upravit text“, „Změnit termín…“, změna stavu a priority, „Otevřít poznámku“.

**Úkoly v poznámce:** blok

````markdown
```tasks
view: overdue
folder: Projekty
tag: práce
```
````

vykreslí v náhledu seznam úkolů. Klíče: `view` (`today`, `overdue`, `upcoming`, `in-progress`, `no-date`, `tag`, `done`), `folder`, `tag`, `priority`, `include` (`done`, `cancelled`), `limit`.

**Notifikace** (Nastavení › Úkoly a notifikace): „Upozorňovat na úkoly s termínem“, „Upozorňovat na úkoly bez času“ a „Čas upozornění u úkolů bez času“ (výchozí 8:00), „Odložit o“. Notifikace má tlačítka „Hotovo“, „Odložit o …“ a „Zítra“, která změní úkol přímo v poznámce. Úkoly ze zamčených poznámek nikdy nevyvolají notifikaci.

## Pohledy

Pohled ukazuje poznámky nebo úkoly jako tabulku, nástěnku (kanban) nebo kalendář. Ikona „Pohledy“ › „+“: „Nová tabulka“, „Nový kanban poznámek“, „Nový kanban úkolů“, „Nový kalendář“.

- **Úprava** („Upravit pohled“): „Složka“, „Podsložky“, „Tagy“, „Filtry“ („Přidat filtr“ – „je“, „není“, „je menší než“, „je větší než“, „obsahuje“, „je prázdné“, „za posledních (dní)“ …), „Řadit“, „Limit“, „Sloupce“, „Seskupit podle“, u kanbanu „Karty“ a „Sloupce podle“ (vlastnost, stav, tag), „Limit karet ve sloupci“, u kalendáře „Denní poznámky“.
- Vedle vizuálního editoru je i textová definice („Text pohledu“), stejná jako v kódovém bloku `view` v poznámce.
- **Uložení:** „Uložit pohled…“; pohled se uloží do `.note62/views/` ve vaultu. Přejmenování a smazání v kontextové nabídce v seznamu pohledů.
- Úprava v pohledu (buňka tabulky, přetažení karty nebo úkolu v kalendáři) změní frontmatter nebo řádek úkolu v poznámce.

## Denní poznámky, šablony a role složek

- **Denní poznámka:** ⌘D (nebo ikona „Denní poznámka“) otevře dnešní poznámku ve složce `Journal` (nebo ve složce s rolí Denní poznámky) s názvem `YYYY-MM-DD`; ⌥⌘← a ⌥⌘→ přejdou na předchozí a další den.
- **Šablony** jsou poznámky ve složce `Templates`. Proměnné: `{{title}}`, `{{date}}`, `{{date:FORMÁT}}`, `{{time}}`, `{{yesterday}}`, `{{tomorrow}}`, `{{cursor}}` (sem se postaví kurzor).
- Složky a formáty se dají změnit v souboru `.note62/settings.json` (klíče `dailyFolder`, `dailyFormat`, `dailyTemplate`, `templatesFolder`; viz [technická příručka](../prirucka/03-data.md#settingsjson)); aplikace pro ně nastavení nemá.
- **Role složek** (Nastavení › Složky a role): Inbox, Projekty, Oblasti, Zdroje, Archiv, Denní poznámky. Každou roli přiřadíte složce, nebo necháte „Nepřiřazeno“; Denní poznámky jdou vypnout volbou „Nepoužívat“ (zmizí denní poznámky). „Vytvořit strukturu PARA“ založí chybějící složky. Poznámku do archivu přesune „Archivovat“ v kontextovém menu.

## Zamčené poznámky

Zamčená poznámka je na disku zašifrovaná (soubor `Název.md.n62lock`). Otevřete ji heslem nebo Touch ID.

**První zamčení** – u poznámky „Chránit heslem…“ (kontextová nabídka, lišta poznámky nebo nabídka Soubor), u složky „Chránit složku heslem…“:

1. Dialog „Chránit „…“ heslem?“ vysvětlí, že se text zašifruje a nešifrovaný soubor z vaultu odstraní (kopie mimo Note62 zůstanou).
2. Při prvním použití ve vaultu zvolíte heslo („Heslo“, „Heslo znovu“). Heslo se nikam neukládá.
3. Nechte zaškrtnuté **„Vytvořit klíč pro obnovení (24 slov)“**. Na obrazovce „Váš klíč pro obnovení“ si slova opište („Opište si těchto 24 slov v tomto pořadí a uschovejte je. Znovu se nezobrazí.“) a potvrďte „Uložil(a) jsem ho“. Zkopírovaný klíč se ze schránky po dvou minutách smaže.

**Odemknutí:** otevřená zamčená poznámka ukáže „Tato poznámka je zamčená.“ a tlačítko „Odemknout přes Touch ID“. Pole pro heslo se ukáže po kliknutí na odkaz „Odemknout heslem“ pod ním. Když Touch ID použít nejde, je tam pole pro heslo rovnou. „Odemknout vše…“ (nabídka Soubor nebo lišta ikon) odemkne všechny chráněné poznámky vaultu, dokud se znovu nezamknou. Touch ID je k dispozici po prvním odemknutí heslem.

**Zamčení:** ⌘L („Zamknout vše“). Poznámky se zamknou samy po nečinnosti (Nastavení › Zabezpečení › „Zamknout po nečinnosti“: 1, 5, 15, 30 minut nebo „Nikdy“; výchozí 5 minut), při uspání Macu nebo displeje, zamčení obrazovky a zavření okna.

**Změna hesla:** Nastavení › Zabezpečení › „Změnit heslo…“ – zadáte současné heslo a dvakrát nové. Platí pro všechny chráněné poznámky a deníky vaultu, klíč pro obnovení i Touch ID fungují dál. Kopie vaultu z doby před změnou (záloha, historie na serveru) se dál otevře starým heslem.

**Zapomenuté heslo:** „Zapomněli jste heslo?“ u odemknutí nebo Nastavení › Zabezpečení › „Obnovit heslo klíčem pro obnovení…“ – zadáte 24 slov a nové heslo. Klíč pro obnovení vytvoříte i dodatečně („Vytvořit klíč pro obnovení…“). Bez hesla i klíče pro obnovení se zamčené poznámky otevřít nedají.

**Ochrana klíčů:** Nastavení › Zabezpečení › „Ochrana klíčů“ ukazuje, jak je chráněný klíč, kterým se zamykají nové poznámky. Když zamykáte poprvé, vznikne pár klíčů s postkvantovou ochranou („Ochrana klíčů tohoto vaultu je postkvantová (X-Wing).“). Vault založený starší verzí může mít klasickou ochranu X25519; nastavení pak upozorní, že ji může prolomit budoucí kvantový počítač. Převod vaultu s klasickou ochranou na postkvantovou v aplikaci zatím není („Přechod na postkvantovou ochranu zatím není k dispozici.“). Vault s postkvantovou ochranou neotevřou starší verze Note62.

**Zrušení ochrany:** „Zrušit ochranu heslem…“ – poznámky se dešifrují a znovu uloží jako běžné soubory Markdown.

**Co vědět:**

- Zamčené poznámky se nehledají, agenti a server MCP vidí jen jejich název, úkoly z nich nevyvolají notifikaci.
- Název souboru, velikost a datum zůstávají čitelné. Přílohy zamčené poznámky a soubory v chráněné složce se šifrují také. Čitelné zůstanou soubory nad 50 MB a ty, které používají i nechráněné poznámky; dialog je vyjmenuje.
- Klíče zamčených poznámek leží ve složce `.note62` vaultu, zabalené heslem, a synchronizují se s vaultem. Na jiném zařízení zamčené poznámky otevřete stejným heslem.
- Technické podrobnosti a omezení: [šifrování v příručce](../prirucka/04-sifrovani.md).

## Deníky

Deník je složka vaultu, do které píšete zápisy podle dnů: deník z cesty, pracovní deník, osobní deník. Deníků může být ve vaultu víc a každý má vlastní nastavení. Zápis je obyčejná poznámka, jejíž název začíná datem (`2026-12-29.md`, další zápis téhož dne `2026-12-29 2.md`). Soubory zůstávají v Markdownu a přečte je i jiný editor, pokud deník nechráníte heslem.

Deník není totéž co [denní poznámka](#denní-poznámky-šablony-a-role-složek): ta je ve vaultu na každý den jedna a patří do složky s rolí Denní poznámky.

Úkoly v zápisech zůstávají jen v zápisu. V Úkolech, v počtech, v notifikacích ani ve widgetech se neukazují.

### Nový deník

1. V liště ikon klikněte na „Deníky“ a v postranním panelu na „Nový deník“.
2. Zadejte název a případně změňte [nastavení](#nastavení-deníku). Potvrďte „Vytvořit“.
3. Když jste zapnuli „Chránit heslem“, otevře se dialog ochrany složky. Pokud ho zrušíte, deník vznikne, ale **bez ochrany**.

Deník vznikne jako nová složka v kořeni vaultu. Z existující složky deník udělat nejde a z deníku nejde udělat obyčejná složka. Deník nemůže být uvnitř jiného deníku ani být složkou archivu, šablon nebo denních poznámek.

Seznam ukazuje u deníku počet zápisů, u chráněného „zamčený“ nebo „odemčený“. Kliknutím otevřete stránku deníku.

### Stránka deníku

Zápisy jsou pod sebou podle dnů, nejnovější nahoře. U každého vidíte místo, začátek textu a až 4 fotky; když jich je víc, je pod nimi jejich počet. Kliknutím zápis otevřete ke čtení: den, místo, text a fotky, bez vlastností. Z kontextové nabídky ho otevřete i v nové kartě. Psát do něj začnete po přepnutí na editor stejným přepínačem jako u ostatních poznámek; jejich režim se tím nezmění.

Když máte zápis ze stejného dne v některém dřívějším roce, je nahoře pod nadpisem „Před rokem“ (nebo „Před 3 lety“). Je tam jen ten nejnovější.

### Nový zápis

1. Na stránce deníku klikněte na „Nový zápis“.
2. Pište. Den je dnešní, jiný vyberete přes „Změnit den…“. Když deník zapisuje místo, doplňte ho do pole „Místo“; na Macu ho vždy píšete sami.
3. Uložte zápis tlačítkem „Hotovo“ (⌘↩).

- **„Přidat fotky…“** přidá fotky pod text jako malé náhledy. Křížkem fotku zase odeberete. Do vaultu se uloží až se zápisem.
- **Odchod bez „Hotovo“:** když přejdete jinam nebo se deník zamkne, rozepsaný text i fotky se uloží jako zápis. Když se uložit nedají, zůstanou ve formuláři i s důvodem. „Zrušit“ se před zahozením textu nebo fotek zeptá.
- **Prázdný zápis:** když z uloženého zápisu smažete všechen text a odejdete z něj, aplikace ho odstraní.

### Export deníku do PDF

„Exportovat do PDF…“ v kontextové nabídce deníku v seznamu uloží všechny zápisy do jednoho PDF, podle dnů a i s fotkami. Když máte otevřenou stránku deníku, je stejná volba v nabídce Soubor a v paletě příkazů.

Chráněný deník jde exportovat, jen když je otevřený, a aplikace se předem zeptá: **PDF není šifrované** a přečte ho každý, kdo soubor dostane. Když se deník během exportu zamkne, export se zastaví a žádný soubor nevznikne.

### Smazání a obnovení deníku

Smazaný deník je v [koši](#koš) i se svým nastavením. Obnovením se vrátí jako deník, chráněný zůstane chráněný. Stačí obnovit jediný zápis: vznikne s ním znovu i deník a další zápisy se vracejí do něj. Když je na jeho místě mezitím obyčejná složka stejného názvu, vrátí se deník vedle ní jako „název (obnoveno)“.

### Nastavení deníku

Otevřete ho tlačítkem „Nastavení“ na stránce deníku, nebo v seznamu z kontextové nabídky („Nastavení deníku…“).

| Nastavení | Co dělá |
| --- | --- |
| Název | Stejně se jmenuje i složka. Přejmenování deníku přejmenuje složku a opraví odkazy v ostatních poznámkách. |
| „Chránit heslem“ | Zašifruje celou složku, viz [Ochrana deníku](#ochrana-deníku). Výchozí je vypnuto. |
| „Zamknout“ | Jen u chráněného deníku: „Hned po odchodu“, „Po 1 minutě“ (výchozí) nebo „Po 5 minutách“. |
| „Nabídnout fotky a místa z toho dne“ | Návrhy pro nový zápis. Nabízí je iPhone a iPad, pokud je k tomu aplikace podepsaná ([docs/11](../11-distribuce.md#journaling-suggestions-owner-once)); Mac ne. |
| „Zapisovat místo“ | Uloží k zápisu místo, kde vznikl. Výchozí je vypnuto. |
| „Agenti smějí tento deník číst“ | Jen u nechráněného deníku, viz [Deníky a agenti](#deníky-a-agenti). Výchozí je vypnuto. |

Nastavení je uložené ve vaultu a synchronizuje se. Když ho změníte na dvou zařízeních najednou, platí opatrnější volba: agenti a místo jen tehdy, když je povolují obě zařízení, a kratší doba zamknutí.

**Přejmenování mimo Note62:** přejmenujte a přesouvejte deník v aplikaci. Když jeho složku přejmenujete nebo přesunete ve Finderu, přijde o nastavení a stane se obyčejnou složkou. Agenti ji pak smějí číst, pokud není chráněná.

### Ochrana deníku

Ochrana deníku je [ochrana složky heslem](#zamčené-poznámky). Zašifrují se všechny zápisy i ostatní soubory ve složce, nové zápisy se šifrují hned.

- **Přílohy se přestěhují do deníku.** Obrázky a soubory, které leží jinde ve vaultu a používají je jen zápisy deníku, se při zapnutí ochrany přesunou do jeho složky `attachments` a zavírají se s ním. Odkazy v zápisech Note62 upraví a dialog ochrany soubory vyjmenuje. Přílohu, kterou používá i poznámka mimo deník, nechá na místě a deník dostane její zašifrovanou kopii. Když nejde zjistit, kdo přílohu používá, například protože jsou jiné zamčené poznámky zrovna zamčené, jen se zašifruje tam, kde je. Zrušení ochrany nic zpátky nepřesouvá.
- **Jedno heslo pro celý vault.** Deník nemá vlastní heslo ani vlastní klíč pro obnovení. Platí pro něj stejné jako pro ostatní zamčené poznámky.
- **Deník se zeptá pokaždé, když je zavřený**, i když už máte zamčené poznámky odemčené. Místo zápisů ukáže jen, že je zamčený, a tlačítko „Odemknout přes Touch ID“; heslo zadáte po kliknutí na „Odemknout heslem“. Odemknou se tím i ostatní zamčené poznámky, jiné chráněné deníky zůstanou zavřené.
- **Zavře se sám** po době z nastavení „Zamknout“. Počítá se od chvíle, kdy deník ani žádný jeho zápis neukazuje žádné okno. Dokud ho máte otevřený, platí obecné zamykání: nečinnost, ⌘L, uspání nebo zamčení obrazovky. Hned ho zavřete tlačítkem „Zamknout“ na jeho stránce.
- **Rozepsaný text se před zavřením uloží.** Když se uložení nepovede, deník zůstane otevřený a okno to řekne.
- **Zrušit ochranu** jde, jen když jsou poznámky odemčené.

**Co zůstane čitelné:** název deníku, názvy souborů (nový zápis v něm má jen datum), jejich počet a velikost a nastavení deníku. Dále soubory větší než 50 MB a soubory, které používají i poznámky mimo deník (dialog ochrany je vyjmenuje). Ochrana také nezmění kopie, které vznikly před ní: soubory v koši, zálohy a starší verze na serveru.

**Před čím ochrana nechrání:** zavřený deník chrání před tím, kdo se dostane k odemčené aplikaci. Není to druhá vrstva šifrování, všechny zamčené poznámky vaultu mají jeden klíč.

#### Když ztratíte heslo

- **Máte klíč pro obnovení (24 slov):** u odemknutí klikněte na „Odemknout heslem“ a pak na „Zapomněli jste heslo?“, nebo Nastavení › Zabezpečení › „Obnovit heslo klíčem pro obnovení…“, a nastavte nové heslo. O nic nepřijdete.
- **Nemáte heslo ani klíč pro obnovení:** text a obrázky deníku jsou **nenávratně ztracené**, stejně jako ostatní zamčené poznámky vaultu. Nikdo je neotevře, ani autoři Note62. Zůstane jen to, co ochrana nechává čitelné (výše).

Touch ID heslo nenahrazuje: po změně otisků si aplikace heslo znovu vyžádá. Než do chráněného deníku začnete psát, zkontrolujte v Nastavení › Zabezpečení, že vault klíč pro obnovení má, a uložte ho mimo počítač.

### Deníky a agenti

Pro nástroje, které agentům dává Note62, server MCP a server `note62d`, a pro pracovní kopii vzdáleného agenta platí:

- **chráněný deník** agent nikdy nečte ani nemění,
- **nechráněný deník** čte a mění, jen když zapnete „Agenti smějí tento deník číst“.

Deník, který agentům zavřete, v nich vypadá jako vyloučená složka včetně příloh: agent ho nenajde, nevypíše a nic do něj nezapíše. Změna platí hned, i pro agenta, který právě běží. Co už si přečetl, tím ale nezapomene.

**Co přepínač nedokáže:** nezabrání programu, který na Macu běží s vašimi právy, aby soubory nechráněného deníku četl přímo. Týká se to lokálních agentů (Claude Code, Codex a dalších), nástroje `n62` i každého editoru.

Stejné je to se [vzdálenými agenty](note62d.md#vzdálení-agenti): v pracovní kopii vaultu zavřený deník nemají, ale běží na serveru s právy uživatele, pod kterým běží `note62d`, a soubory nechráněného deníku si mohou přečíst přímo z vaultu na serveru.

Pokud deník nesmí číst nikdo jiný, ochraňte ho heslem.

**„Nastavení některého deníku nejde přečíst“:** aplikace neví, který deník má agentům zavřít, a proto agenti nemají přístup k celému vaultu, dokud se soubor s nastavením nepodaří přečíst. Některý deník může zatím v seznamu chybět a všechny chráněné složky se ptají na odemknutí jako chráněný deník.

### Deníky a synchronizace

Zápisy se synchronizují jako ostatní poznámky, chráněné jen zašifrované.

**Server `note62d` aktualizujte dřív, než deníky začnete používat** ([postup](note62d.md#aktualizace)). Starší server o denících neví:

- Odmítne jejich nastavení. Zápisy se synchronizují dál, ale synchronizace ohlásí „Nastavení deníků se nesynchronizovalo“ a „Server nepřijímá nastavení deníků. Aktualizujte Note62 na serveru.“ Na dalším zařízení je deník do té doby obyčejná složka.
- Jeho agenti a server MCP čtou nechráněný deník, i když je přepínač vypnutý. Chráněný deník zůstane zašifrovaný.

Aktualizujte i aplikaci na všech zařízeních. Ve starší verzi je deník obyčejná složka: ochrana platí, ale chybí vlastní doba zamknutí, úkoly z nechráněného deníku se ukazují v Úkolech a agenti ho smějí číst.

## Synchronizace a šifrování

Vault je vždy místní složka; synchronizace ji zrcadlí na váš server. Podporované servery: **WebDAV** (např. Nextcloud, Apache, rclone, vlastní server `note62d`) a **S3** (služby kompatibilní s Amazon S3). Nastavení platí pro vault v aktivním okně.

### Nastavení

Nastavení › Synchronizace:

1. **„Server“** – „Typ serveru“ „WebDAV“ nebo „S3“.
   - WebDAV: „Adresa“ (adresa složky na serveru), „Uživatel“, „Heslo“. U serveru `note62d` je heslem token (viz [průvodce `note62d`](note62d.md#připojení-aplikace)).
   - S3: „Endpoint“, „Region“, „Bucket“, „Složka v bucketu“, „Adresování path-style“, „Access Key ID“, „Secret Access Key“.
   - Jméno a heslo jsou v Klíčence tohoto Macu, nikdy v souboru ani v logu.
2. **„Vlastní hlavičky“** (jen WebDAV) – když server stojí za reverzní proxy, která vyžaduje vlastní hlavičku („Přidat hlavičku“).
3. **„Otestovat spojení“** – ověří přihlášení a změří, jak server zvládá souběžné zápisy: „Ochrana proti souběžným zápisům: ano“, „…jen částečná“ nebo „…žádná“. Při částečné nebo žádné ochraně se změny před každým přepsáním ověřují, jen se zbývá krátké okno souběhu.
4. **„Šifrování“** – volitelně, viz níže. Zapíná se před první synchronizací.
5. **„Synchronizovat tento vault“** – zapnutí nejdřív otestuje spojení; první běh nahraje vault a stáhne, co je na serveru. Změny nastavení za běhu potvrdíte „Použít změny“. „Odstranit přihlašovací údaje…“ údaje z Klíčenky smaže.

### Kdy a jak se synchronizuje

Několik sekund po každé změně, při přepnutí do aplikace, každých 5 minut a ručně („Synchronizovat teď“). Se serverem `note62d` přijde změna z jiného zařízení hned (server ji oznámí). Soubory větší než 100 MiB se přeskočí. Nesynchronizuje se koš (`.trash`) a složka `.note62`, kromě klíčů a stavu zamčených poznámek a nastavení deníků.

Stav ukazuje stavový pruh pod levým panelem (problém jako výrazný štítek): „Synchronizace vypnuta“, „Synchronizováno“, „Synchronizuje se…“, „Chyba synchronizace“, „Konflikty synchronizace“, „Není zcela synchronizováno“. Kliknutím otevřete podrobnosti (poslední synchronizace, kolik se nahrálo, stáhlo, smazalo, sloučilo).

**Pojistka proti hromadnému mazání:** když na jedné straně najednou chybí mnoho souborů, synchronizace nic nesmaže a ohlásí to („Na jedné straně chybí mnoho souborů…“). Pokud jste je smazali úmyslně, zvolte „Přesto synchronizovat“.

### Konflikty

Když se poznámka změní na dvou zařízeních zároveň, Note62 se nejdřív pokusí změny sloučit po řádcích. Nejde-li to, vedle poznámky vznikne kopie `Název (konflikt Zařízení 2026-12-13 1530).md` (v aplikaci v jiném jazyce než v češtině je v názvu „conflict“) a ve stavovém pruhu se objeví „Konflikty synchronizace“. „Vyřešit konflikty…“ (nebo Soubor › „Konflikty synchronizace…“) otevře okno se srovnáním „Moje verze“ a „Vzdálená verze“:

- **„Ponechat obě“** – oba soubory zůstanou jako poznámky, kopie má v názvu „konflikt“ (nebo „conflict“).
- **„Ponechat vzdálené“** – vzdálená verze nahradí vaši, vaše zůstane v historii.
- **„Ponechat moje“** – vaše verze zůstane, vzdálená půjde do koše a zůstane v historii.

Vyřešení jde 30 dní vrátit („Vrátit vyřešení“ v části „Nedávno vyřešené“). Obsah zamčené poznámky se ve srovnání neukazuje, konflikt jde ale vyřešit i tak. Kopie zamčené poznámky je také zamčená poznámka: otevřete ji jako každou jinou a kopie záznamu deníku je vidět v deníku.

### Šifrování dat na serveru

Volba **„Šifrovat data na serveru“** zašifruje názvy i obsah všech souborů na Macu ještě před odesláním; server vidí jen šifrovaná data.

- Jde zapnout jen na **prázdném** serveru a při vypnuté synchronizaci („Pro šifrování nejdřív vypněte synchronizaci a použijte prázdný server.“). Vypnout ho později nejde.
- Zadáte „Heslo k šifrování“ (aspoň 12 znaků, ne jen několik různých), potvrdíte „Rozumím, že ztracené heslo nejde obnovit“ a „Založit šifrovaný vault“. Pak si uložíte klíč pro obnovení (24 slov) a potvrdíte „Klíč pro obnovení jsem uložil(a) na bezpečné místo“; teprve potom se začne synchronizovat.
- Na dalším Macu stačí nastavit stejný server a zadat heslo („Odemknout“). Klíč se ukládá jen do Klíčenky daného Macu, nesdílí se přes iCloud.
- Později: „Změnit heslo…“, „Nový klíč pro obnovení…“, „Odebrat klíč pro obnovení…“ (bez náhrady; vault pak otevře jen heslo), „Zapomněli jste heslo?“. Změna hesla neodvolá staré heslo – kdo ho zná, data dál otevře; při úniku hesla založte nový šifrovaný vault.
- Bez hesla i klíče pro obnovení jsou šifrovaná data na serveru ztracená (poznámky na vašich Macích zůstanou).

Se serverem `note62d` v režimu šifrovaného přenosu se aplikace připojí stejně (zadá heslo, které nastavil správce serveru). Když správce zapne šifrovaný přenos na serveru, se kterým se už synchronizujete, aplikace přestane synchronizovat a v nastavení ukáže „Server teď vyžaduje šifrování“; po zadání hesla pokračuje se stejným účtem a přenese jen změny. Pokud server šifrování později vypne, aplikace nic nenahraje; zpět na nešifrovaný přenos přejdete odebráním přihlašovacích údajů a novým nastavením.

## Agenti a AI

### Panel agenta

Pravý panel › „Agent“. Nahoře vyberete agenta („Vybrat agenta“: lokální agenti, „Přímé API“, model v zařízení) a model a úsilí. „Nová konverzace“ začne znovu; „Historie konverzací“ ukáže starší konverzace (uchovávají se podle nastavení, výchozí 90 dní).

Do pole „Zeptejte se agenta…“ napište otázku; agent vidí otevřenou poznámku a vybraný text („Odpojit poznámku“, „Odpojit výběr“ je odeberou z kontextu). Agent poznámky čte a prohledává. **Agent přímého API poznámky mění rovnou, bez schvalování** (karta ukáže provedený rozdíl a „Otevřít poznámku“; změnu, kterou jste mezitím sami uložili jinak, nepřepíše). **Lokální agent (Claude Code a další) pracuje s plnými právy:** nic se ho neptá, jeho zápisy jdou rovnou do vaultu a smí číst i psát mimo vault. Zamčené poznámky a složky vyloučené pro agenty se mu nedají ani přes aplikaci; do `AGENTS.md` v kořeni vaultu aplikace vloží blok se seznamem vyloučených složek, aby je agent, který čte soubory sám, nechal být. Návrhy ke schválení zůstávají u rychlých akcí AI.

### Nastavení › Agent

- **Vault:** nastavení agenta platí pro vault okna, ve kterém jsi byl naposledy (říká to pruh nad obsahem sekce), a zůstává jen na tomto Macu.
- **„Agent v panelu“:** lokální agenti přes protokol ACP – Claude (Claude Code), ChatGPT (Codex), Gemini (Antigravity), Copilot (GitHub Copilot CLI) nebo vlastní příkaz („Přidat příkaz“). Program musí být nainstalovaný („Nalezeno“ / „Nenalezeno“). Ve verzi z App Store: „V této verzi není k dispozici“. Pozor: ChatGPT (Codex) může spouštět příkazy bez ptaní.
- **„Přímé API“:** Anthropic (Claude), OpenAI, Google Gemini, Ollama (jen na tomto počítači). Klíč API se ukládá do Klíčenky.
- **„Vzdálení agenti“:** adresa `wss://…`, agent na serveru, token, „Otestovat spojení“. Server pro ně umí `note62d` (viz [provoz note62d](note62d.md#vzdálení-agenti)). Zapnutého agenta pak vyberete v panelu.
- **„Pravidla vaultu“:** tlačítko „Upravit pokyny pro agenty“ otevře `AGENTS.md` v kořeni vaultu (když ho nemáš, vytvoří ho a otevře). Platí pro všechny agenty a synchronizuje se jako každá poznámka.
- **„Soukromí“:** složky vyloučené pro agenty – agent je nevidí ani přes server MCP. Deníky mají [vlastní přepínač](#deníky-a-agenti). Seznam se zapisuje i do bloku v `AGENTS.md` v kořeni vaultu (zbytek souboru se nemění).

### Rychlé akce AI

V kontextové nabídce editoru „Akce AI“ (a v paletě příkazů): shrnout, přeložit, opravit pravopis, převést na úkoly, vysvětlit, navrhnout tagy, navrhnout název. Dělá je poskytovatel z Nastavení › Agent. Výsledek je vždy návrh ke schválení.

## Server MCP

Nastavení › Agent › „Server MCP“: **„Zapnout server MCP“** zpřístupní vault z předního okna programům, které umí protokol MCP (např. agent v terminálu), na adrese `127.0.0.1:47262` (port lze změnit). Agent přes něj hledá a čte poznámky, zpětné odkazy, úkoly a tagy a (přepínač **„Agent smí zapisovat přes MCP“**, výchozí zapnuto) poznámky i vytváří, upravuje, přesouvá a maže; smazané věci jdou do koše, každá změna zachová dřívější text v historii verzí. Po vypnutí přepínače server jen čte. Zamčené poznámky a vyloučené složky nevidí ani nemění. Leží-li v kořeni vaultu `AGENTS.md`, agent ho dostane jako pravidla vaultu.

Když server běží, ukáže sekce „Konfigurace pro klienta“ hotovou konfiguraci. V přepínači „Klient“ vyberte program, „Kopírovat konfiguraci“ ji zkopíruje i s tokenem (v náhledu je token skrytý, „Zobrazit token“ ho ukáže). Postup se podle klienta liší (`Apps/Note62-macOS/McpSettingsView.swift`, `MCPServerDescription.clientConfiguration(for:)` v `Packages/MCPKit/Sources/MCPKit/LocalMCPServer.swift`):

- **„Claude Code“:** konfigurace připojí server přímo přes HTTP (`"type": "http"`, adresa a hlavička `Authorization`). Vložte ji do souboru `.mcp.json` v projektu nebo do `~/.claude.json`.
- **„Claude Desktop“:** Claude Desktop spouští servery MCP jen jako příkazy, proto konfigurace spouští most `mcp-remote` přes `npx` (`npx -y mcp-remote <adresa> --allow-http --header …`; token je v proměnné `N62_AUTH` v části `env`). Na Macu musí být nainstalovaný **Node.js** (`npx`); první spuštění stáhne balíček `mcp-remote` z registru npm. Vložte konfiguraci do `claude_desktop_config.json`, který otevřete v Claude Desktop přes Nastavení › Vývojář › Upravit konfiguraci, a Claude Desktop restartujte. Má-li soubor už sekci `mcpServers`, přidejte do ní jen položku `note62`.

Jiné klienty aplikace nenabízí; program, který umí MCP přes HTTP s vlastní hlavičkou, lze nastavit podle konfigurace pro Claude Code. Konfigurace obsahuje token; „Nový token…“ › „Vytvořit“ vytvoří nový a klienti se starým tokenem přestanou fungovat, dokud jejich konfiguraci neupravíte. Je-li server zapnutý, dostanou k němu přístup i lokální agenti v panelu, pokud MCP přes HTTP podporují.

## Koš

Koš je složka `.trash` ve vaultu, jen na tomto Macu (nesynchronizuje se). Přicházejí do něj poznámky a složky, které přesunete do koše (viz [Poznámky, složky a přílohy](#poznámky-složky-a-přílohy)), soubory smazané synchronizací (smazané na jiném zařízení) a kopie konfliktů po „Ponechat moje“ / „Ponechat vzdálené“.

Soubor › **„Koš…“** otevře seznam položek; každá zůstane v koši 30 dní a pak se smaže natrvalo. U položky „Obnovit“ (vrátí soubor na původní místo; je-li tam jiný, obnoví ho jako `název (obnoveno).md`) a „Smazat natrvalo“, dole „Vysypat koš“. Mazání natrvalo nejde vrátit. Položky starší 30 dní se smažou samy při otevření vaultu (nejvýš jednou denně).

## Vzhled a nastavení

Nastavení (⌘,) má karty „Obecné“, „Vzhled“, „Editor“, „Lišta menu“, „Vault“, „Zabezpečení“, „Synchronizace“, „Úkoly“, „Agent“. Karty Vault, Zabezpečení, Synchronizace a Agent platí pro vault aktivního okna („Tato nastavení platí pro vault „…“.“).

- **Obecné:** „Jazyk“ (podle systému, angličtina, čeština, němčina, španělština, francouzština; změna po restartu), „Otevírat poznámky v režimu“, „Při spuštění Note62“ a „Spouštět po přihlášení“ (Note62 se po přihlášení k Macu spustí na pozadí, bez okna; když to macOS nedovolí, tlačítko „Otevřít Nastavení systému“ ukáže, kde to povolit).
- **Vzhled:** „Vzhled“ (systém, světlý, tmavý), „Téma ve světlém režimu“ a „Téma v tmavém režimu“ (Výchozí, Vysoký kontrast, Berlin, Boston, Copenhagen, Kyoto, Lisbon, Marrakesh, Prague, Reykjavik, Rio), „Použít Vysoký kontrast, když to systém požaduje (Zvýšit kontrast)“, „Akcentní barva“, volby tématu, „Vlastní témata“ („Načíst téma…“, „Odebrat…“ u každého tématu, „Načíst témata znovu“), „Obnovit výchozí vzhled“. Vlastní téma je soubor `.note62theme`: vyberete ho v „Načíst téma…“ nebo na něj dvakrát kliknete ve Finderu; před instalací se ukáže název, autor, verze a kontrast, po ní nabídka „Použít hned“.
- **Editor:** „Velikost textu“ (11–20 pt, výchozí 13; také ⌘+, ⌘− a ⌘0), „Čísla řádků“.
- **Lišta menu:** ikona v liště menu a její značka, odznak s počtem úkolů, kam píše okno ikony, poznámka rychlé poznámky (nastavení vaultu) a globální zkratky: rychlá poznámka (⌥⌘N), nový úkol (⌥⌘T), nová poznámka a dnešní poznámka (bez zkratky, dokud ji nenastavíte). Zkratky platí z kterékoli aplikace, dokud je ikona zobrazená; menu ikony je ukazuje.
- **Vault:** „Role složek“, „Vytvořit strukturu PARA“, „Hledat podle významu a v obrázcích a PDF“.
- **Zabezpečení:** „Zamknout po nečinnosti“, „Změnit heslo…“, „Klíč pro obnovení“, „Ochrana klíčů“.
- **Synchronizace:** viz [výše](#synchronizace-a-šifrování).
- **Úkoly:** notifikace.
- **Agent:** viz [výše](#nastavení--agent).
