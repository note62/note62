# 08 – Rozpory návrhu a kódu

Místa, kde číslovaný dokument v `docs/` (návrh) říká něco jiného než kód na `main`. Seznam vznikl při psaní této příručky (#318). Zastaralá místa v číslovaných dokumentech a ADR byly srovnány s kódem v #335: u neimplementovaného je v dokumentu zřetelně napsáno „zatím není“. Vyřízené body jsou ze seznamu odstraněné. Zůstává to, co se opravuje v kódu nebo v konfiguraci (mimo `docs/`), a to, co se nepodařilo ověřit.

Značení: **V** = vnitřní rozpor kódu nebo konfigurace, **?** = neověřeno.

## Kód a konfigurace

1. **V** Výchozí velikost písma: aplikace používá 13 pt (`ThemeKit/ContentMetrics.swift`), ale záložní hodnota v `EditorKit/Platform/EditorStyle.swift` je na Macu 14 pt a odkazuje přitom na `docs/03`.
2. **V** Komentář v `Packages/MCPKit/Sources/MCPKit/WriteProposals.swift` tvrdí, že AgentKit se na Linuxu nesestaví; CI ho na Linuxu sestavuje a testuje (`scripts/packages.py list --platform linux`).
3. **V** Komentář `exclude` v `Tools/note62d/note62d.example.toml` říká „skryté pro agenty a kalendáře“, ale skryté jsou i pro WebDAV; nápověda `NOTE62D_TOKENS` v `main.swift` a ve vzoru neuvádí podporovanou syntaxi `@vault+vault#scope+scope`.
4. **V** Hlavička `ThemeLoader.swift` tvrdí, že import a export tu nejsou kvůli chybějícímu zipu; `ThemePackage.swift` se ZIPFoundation je ve stejném balíčku.
5. **V** `LockKit/README.md` doporučuje ověřit otisk veřejného klíče; aplikace to nedělá (otisk je jen v testech).
6. Složka v `Application Support/Note62/` je pro index a historii agenta pojmenovaná `UUID.uuidString` (velká písmena), pro synchronizaci a historii verzí `uuidString.lowercased()`. Na macOS (APFS bez rozlišení velikosti písmen) totéž; na Linuxu dvě složky.
7. `Tools/gen-vault/Sources/gen-vault/main.swift` má hlášky pro uživatele česky v kódu, `AGENTS.md` chce kód anglicky a texty přes lokalizaci.
8. Lokalizace okna konfliktů používá jednou slovo „trezor“ („Otevřete trezor se zapnutou synchronizací…“, `Apps/Note62-macOS/Localizable.xcstrings`), jinde aplikace všude říká „vault“.
9. **V** Převod na úkoly: validátor připustí 50 úkolů, schéma řízeného generování v zařízení jen 30 (`SystemTaskGeneration.swift`). Dokument (17) to popisuje; sjednotit limit je věc kódu.
10. ~~**V** Dvě jména na WebDAV, která se po normalizaci NFC srazí, se zapíšou do `listingIssues()`, které aplikace nečte; uživatel se o kolizi nedozví.~~ – opraveno v #304 (popover synchronizace potíže výpisu ukazuje; kolize se dál nehlásí jako konflikt, jméno se přeskočí).
11. **V** Server `note62d` nahlásí `folderETagsDeep = false` (ETag složky je mělký); klient proto nepřeskakuje nezměněné podsložky. Popsáno v `13-headless.md`, případná změna je věc kódu.

## Neověřeno

12. **?** Hledání v poznámce (⌘F): kód systémový find bar nezapíná (`usesFindBar`, `isFindInteractionEnabled` se nikde nenastavují); spuštěním neověřeno. Dokument 03 to uvádí jako „zatím není“.
13. **?** „Hledání v odemčených poznámkách přes dočasný index v paměti“ (16): v kódu nenalezeno, spuštěním neověřeno.
14. **?** Odemknutí zamčených poznámek hodinkami Apple Watch: položka Keychainu má `.biometryCurrentSet`, což ho nejspíš vylučuje (neověřeno).
