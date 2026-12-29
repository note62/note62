# 19 – Nápady do budoucna

Nápady, které **nejsou součástí realizace** ani plánu prací. Slouží jako zásobník – až na ně dojde, rozpracují se do vlastní části návrhu.

## Sdílený vault

Více lidí nad jedním WebDAV vaultem (rodina, malý tým).

- Kdo co změnil: autor změny ve stavu synchronizace a v historii verzí.
- Přiřazení úkolu osobě: token `@@jméno` (otevřené – nesmí kolidovat s `@datum`).
- Upozornění na změny v poznámkách, které uživatel sleduje.
- Oprávnění po složkách řeší WebDAV server, Note62 jen zobrazí, co nejde zapsat.
- Otevřené: zamčené poznámky (16) ve sdíleném vaultu – sdílený klíč, nebo klíč na osobu.

## Import z jiných aplikací

- Apple Poznámky (export přes Zkratky nebo ze složky exportu), Evernote (ENEX), Bear, obecná složka Markdownu.
- Převod formátování, příloh a úkolů na formát Note62, zpráva o importu, práce vždy na kopii.

## Automatické zálohy

- Pravidelná záloha celého vaultu do zip na zvolené místo (složka na disku, jiný WebDAV, S3).
- Udržování: denní / týdenní / měsíční zálohy, obnova celého vaultu nebo jednotlivého souboru ze zálohy.
- Doplňuje historii verzí (06), která je jen lokální a po souborech.

## Publikace poznámky

- Sdílení poznámky jako webové stránky přes odkaz: statický export (HTML z náhledu) na vlastní WebDAV / S3 uživatele, bez služby Note62.
- Volitelně celá složka jako jednoduchý web (navazuje na otázku 10 v [12](12-otevrene-otazky.md)).
- Aktualizace stránky po změně poznámky, zrušení publikace.

## Šablony struktury vaultu

- Role složek ([07](07-ukoly.md)) jsou obecné a PARA je jen jedna předvolba. Tlačítko „Vytvořit strukturu PARA“ by se změnilo na výběr šablony struktury.
- Další šablony: ACCESS (Atlas, Calendar, Cards, Extras, Sources, Spaces; druhá nejrozšířenější metoda mezi uživateli Markdown poznámek) a minimální (Inbox, Deník, Poznámky, Archiv) pro ty, kdo žádnou metodu nechtějí.
- Šablona založí složky pojmenované podle jazyka aplikace a přiřadí jim role; existující složky nechá být. Vlastní šablony v `.note62/` jsou otevřené.
- Bez šablony: Johnny.Decimal je číslovací konvence (rolím se nemapuje, stačí jí nepřekážet), Zettelkasten a styl „jen deník a odkazy“ stojí na odkazech a zpětných odkazech, GTD pokrývají pohledy na úkoly.

## Odběr kalendáře úkolů z aplikace

Kalendáře úkolů (iCal) už `note62d` publikuje ([13](13-headless.md#ical-export-úkolů)), nastavují se ale jen v konfiguraci serveru a aplikace o nich neví.

- V Nastavení › Synchronizace u účtu `note62d` seznam kanálů iCal (název a filtr: složka, tag) s adresou k odběru. Tlačítka „Kopírovat adresu“ (`webcal://…`) a „Přidat do Kalendáře“ (otevře adresu `webcal://` v systému).
- Server by kanály nabídl přes vlastní rozhraní jen pro přihlášený token: názvy, filtry a adresy, tajemství jen s oprávněním. Adresa s tokenem se ukáže až na vyžádání (jako heslo) a nikdy se nezapíše do logu.
- Později: založení, změna a zrušení kanálu z aplikace, nový token kanálu (staré odběry přestanou fungovat).
- Otevřené: zda kanál zakládat z aplikace (server by musel konfiguraci zapisovat), nebo zůstat jen u zobrazení kanálů z konfigurace.

## Zachytávání z horní lišty (Mac)

Ikona Note62 v řádku nabídek (horní lišta macOS) pro rychlé zachycení bez přepínání do hlavního okna, obdoba rychlého zachycení na iOS ([09](09-gui.md)).

- Pracuje s **denní poznámkou**: klik na ikonu (nebo globální zkratka) otevře malé okno s polem pro text a Enter ho připíše na konec dnešní denní poznámky (když neexistuje, vytvoří se ze šablony jako ⌘D, viz [03](03-editor.md); existující obsah se nepřepisuje). Volba „Úkol“ připíše řádek `- [ ]` (s datem `@…` a tagy jako v editoru), takže úkol se hned objeví v přehledech úkolů.
- Okno ukazuje i náhled dnešní poznámky (poslední zápisy a nesplněné úkoly dne) s odkazem „Otevřít v Note62“.
- Volitelně se zápis dá poslat místo toho jako nová poznámka do Inboxu (stejné určení složky a stejná cesta zápisu jako zachycení na iOS, `VaultSession.captureFolder`); totéž platí, když má vault roli Denní poznámky „Nepoužívat“ (denní poznámky vypnuté, [01](01-architektura.md)).
- Další položky nabídky: vložit ze schránky do denní poznámky (text nebo odkaz), denní poznámka včera / zítra, poslední poznámky, otevřít hlavní okno.
- Otevřené: zda zápisy dostávají čas (`- 14:32 text`) a zda jdou pod pevný nadpis denní poznámky (např. `## Zápisky`) místo na konec.
- Funguje i se zavřeným hlavním oknem; volitelně se aplikace spouští při přihlášení jen jako ikona v liště.
- Otevřené: vault, do kterého se zachycuje, když je jich víc (poslední otevřený, nebo volba v Nastavení); zachycení do zamčeného Inboxu (zašifrovat, jako uložení konverzace agenta v [08](08-agent.md)).

## Rozšíření pro Raycast (Mac)

Rozhodnuto a přesunuto do [10](10-integrace.md#raycast-mac).

## Další drobnosti

Nápady z dřívějších částí, které zatím nemají fázi: Apple Watch (úkoly na dnes, diktování), vim režim, více kurzorů, přemapování zkratek, galerie komunitních témat, webové rozhraní headless.
