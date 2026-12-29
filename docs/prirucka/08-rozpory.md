# 08 – Rozpory návrhu a kódu

Místa, kde číslovaný dokument v `docs/` (návrh) říká něco jiného než kód na `main`. Seznam vznikl při psaní této příručky (#318). Zastaralá místa v číslovaných dokumentech a ADR byly srovnány s kódem v #335: u neimplementovaného je v dokumentu zřetelně napsáno „zatím není“. Vyřízené body jsou ze seznamu odstraněné. Zůstává to, co se opravuje v kódu nebo v konfiguraci (mimo `docs/`), to, co je v návrhu a v kódu není, a to, co se nepodařilo ověřit. Co je jen v návrhu, shrnuje [07 – Stav](07-stav.md#jen-v-návrhu-v-kódu-nic). Naposledy srovnáno 29. 12. 2026 (commit `05cd56ab`).

Značení: **V** = vnitřní rozpor kódu nebo konfigurace, **?** = neověřeno.

## Kód a konfigurace

1. **V** `LockKit/README.md` doporučuje ověřit otisk veřejného klíče; aplikace to nedělá (`n62` otisk jen vypisuje).

## Návrh, který v kódu není

2. Hledání v odemčených poznámkách přes dočasný index v paměti ([16](../16-zamcene-poznamky.md)): v kódu není, obsah zamčených poznámek se nehledá.

## Neověřeno

3. **?** Odemknutí zamčených poznámek hodinkami Apple Watch: položka Keychainu má `.biometryCurrentSet`, což ho nejspíš vylučuje.
