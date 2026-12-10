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

## Další drobnosti

Nápady z dřívějších částí, které zatím nemají fázi: Apple Watch (úkoly na dnes, diktování), vim režim, více kurzorů, přemapování zkratek, galerie komunitních témat, webové rozhraní headless.
