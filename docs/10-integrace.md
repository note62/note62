# 10 – Systémové integrace

## Sdílení a web clipper (Share extension, iOS i macOS)

Z libovolné aplikace přes Sdílet → Note62.

| Vstup | Výsledek |
| --- | --- |
| URL ze Safari | nová poznámka s titulkem, URL, výběrem textu jako citací; volitelně celý článek převedený na Markdown |
| Text | nová poznámka nebo připojení na konec vybrané poznámky |
| Obrázek / PDF / soubor | příloha + poznámka s embedem |

- Okno rozšíření: cíl (**Inbox** výchozí, denní poznámka, vybraná poznámka – připojit na konec), název, tagy, volba „Celý článek“.
- **Celý článek:** extrakce hlavního obsahu stránky. Na iOS přes JavaScript preprocessing v Safari (`NSExtensionJavaScriptPreprocessingFile`) – dostaneme DOM stránky tak, jak ji uživatel vidí, včetně stránek za přihlášením. Extrakce Readability.js + převod Turndown na Markdown. Obrázky z článku volitelně stáhnout jako přílohy (výchozí: jen odkazy).
- Nová poznámka ze sdílení má frontmatter `source_url`, `captured`, `type: source` (návrh, nastavitelné šablonou „Clip“).
- Extension zapisuje rovnou do vaultu přes App Group kontejner nebo bookmark sdílený s aplikací a `NSFileCoordinator`. Synchronizace proběhne po otevření aplikace nebo na pozadí.
- Limit paměti rozšíření (~120 MB na iOS, neověřeno pro aktuální verzi) – žádný index ani náhled v rozšíření, jen zápis souboru.

## Widgety (WidgetKit)

| Widget | Velikosti | Obsah |
| --- | --- | --- |
| **Dnes** | S, M, L, zamykací obrazovka | úkoly na dnes a po termínu, odškrtnutí přímo ve widgetu (interaktivní widget přes App Intent) |
| **Rychlé zachycení** | S, zamykací obrazovka, Control Center | otevře aplikaci rovnou v nové poznámce v Inboxu / nový úkol |
| **Poznámka** | M, L | vybraná připnutá poznámka (prvních pár řádků) |

- Data pro widget: aplikace zapisuje malý JSON snapshot (úkoly na dnes) do App Group při každé změně indexu a volá `WidgetCenter.reloadTimelines`. Widget nečte vault ani index přímo.
- Odškrtnutí ve widgetu spustí App Intent, který upraví řádek v souboru (`TasksKit`) a aktualizuje snapshot.
- macOS: stejné widgety na ploše a v Centru oznámení.

## App Intents (Zkratky, Siri, Spotlight akce)

| Intent | Parametry |
| --- | --- |
| Vytvořit poznámku | název, text, složka, šablona |
| Přidat do Inboxu / připojit k poznámce | text, poznámka |
| Přidat úkol | text, termín, priorita, tag, poznámka (výchozí Inbox) |
| Otevřít poznámku | poznámka (entity s vyhledáváním) |
| Otevřít denní poznámku | datum |
| Najít poznámky | dotaz → seznam poznámek (pro další kroky ve Zkratkách) |
| Úkoly na dnes | → seznam úkolů jako text |

- `AppEntity` pro poznámky a úkoly, takže je Zkratky a Siri znají jménem.
- App Shortcuts s frázemi („Přidej úkol do Note62“) – Siri v češtině je omezená, fráze tedy anglicky i česky podle dostupnosti (neověřeno).
- Akční tlačítko na iPhonu a ovládací prvky v Control Center: Rychlé zachycení.

## Spotlight

- Poznámky se indexují do Core Spotlight (`CSSearchableIndex`): název, prvních 500 znaků, tagy. Klik ve Spotlightu otevře poznámku.
- Vyloučené složky (nastavení) se neindexují. Celé indexování jde vypnout.

## URL schéma a Handoff

- `note62://open?vault=<název>&path=<cesta>` – otevře poznámku (použité v Připomínkách, Kalendáři, z jiných aplikací).
- `note62://new?vault=…&folder=…&text=…`, `note62://daily`, `note62://search?q=…`.
- Handoff (`NSUserActivity`): poznámka rozepsaná na Macu se nabídne na iPhonu na stejném řádku a naopak.

## Ostatní (pozdější verze)

- Quick Note na Macu (rohová akce): otevře malé plovoucí okno se zápisem do Inboxu.
- Služba macOS „Nová poznámka z výběru“ v kontextovém menu jiných aplikací.
- Apple Watch: seznam úkolů na dnes a diktování do Inboxu – otevřená otázka.
