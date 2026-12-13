# 08 – Rozpory návrhu a kódu

Místa, kde číslovaný dokument v `docs/` (návrh) říká něco jiného než kód na `main`. Seznam vznikl při psaní této příručky (#318). Zastaralá místa v číslovaných dokumentech a ADR byly srovnány s kódem v #335: u neimplementovaného je v dokumentu zřetelně napsáno „zatím není“. Vyřízené body jsou ze seznamu odstraněné. Zůstává to, co se opravuje v kódu nebo v konfiguraci (mimo `docs/`), a to, co se nepodařilo ověřit.

Značení: **V** = vnitřní rozpor kódu nebo konfigurace, **?** = neověřeno.

## Kód a konfigurace

1. ~~Výchozí velikost písma v `EditorStyle`~~ – opraveno v #334.
2. ~~Zastaralý komentář v `WriteProposals.swift`~~ – opraveno v #334.
3. ~~Komentář `exclude` a nápověda `NOTE62D_TOKENS` v `note62d`~~ – opraveno v #334.
4. ~~Zastaralá hlavička `ThemeLoader.swift`~~ – opraveno v #334.
5. **V** `LockKit/README.md` doporučuje ověřit otisk veřejného klíče; aplikace to nedělá (otisk je jen v testech).
6. ~~Název složky vaultu v `Application Support/Note62/`~~ – opraveno v #334.
7. ~~Hlášky `Tools/gen-vault` česky~~ – opraveno v #334.
8. ~~Slovo „trezor“ v lokalizaci~~ – opraveno v #334.
9. ~~Limit úkolů při převodu na úkoly~~ – opraveno v #334.
10. ~~**V** Dvě jména na WebDAV, která se po normalizaci NFC srazí, se zapíšou do `listingIssues()`, které aplikace nečte; uživatel se o kolizi nedozví.~~ – opraveno v #304 (popover synchronizace potíže výpisu ukazuje; kolize se dál nehlásí jako konflikt, jméno se přeskočí).
11. **V** Server `note62d` nahlásí `folderETagsDeep = false` (ETag složky je mělký); klient proto nepřeskakuje nezměněné podsložky. Popsáno v `13-headless.md`, případná změna je věc kódu.

## Neověřeno

12. **?** Hledání v poznámce (⌘F): kód systémový find bar nezapíná (`usesFindBar`, `isFindInteractionEnabled` se nikde nenastavují); spuštěním neověřeno. Dokument 03 to uvádí jako „zatím není“.
13. **?** „Hledání v odemčených poznámkách přes dočasný index v paměti“ (16): v kódu nenalezeno, spuštěním neověřeno.
14. **?** Odemknutí zamčených poznámek hodinkami Apple Watch: položka Keychainu má `.biometryCurrentSet`, což ho nejspíš vylučuje (neověřeno).
