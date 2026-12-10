---
tags: [format, tagy]
---

# Tagy

## Platné

Jednoduchý #kolo, s pomlčkou #servis-kola, s podtržítkem #servis_kola, s číslicí #q4, hierarchický #oblast/dilna a hlubší #oblast/dilna/naradi.

Diakritika: #údržba a #Zahrada (velikost písmen: `#zahrada` a `#Zahrada` je stejný tag).

Tag na začátku řádku:
#na-zacatku-radku

Tag v seznamu:

- položka #v-seznamu
- #prvni-na-radku-seznamu

Tag v citaci: > #v-citaci

## Neplatné (nejsou tagy)

- Začíná číslicí: #2026, #1abc
- Samotný křížek: # a #
- Nadpis `# Nadpis` (viz nadpisy výše)
- Součást URL: https://example.com/strana#sekce a [odkaz](https://example.com/#kotva)
- Uvnitř slova: C#, a#b
- V inline kódu: `#neni-tag`
- V bloku kódu:

```
#neni-tag
```

- V komentáři: %% #skryty %%
- Hex barva `#ff0000` v kódu a bez kódu #ff0000 nebo #1f6feb (podle upřesnění není tag), ale #face je tag
- Kotva v odkazu na nadpis: [[Tagy#Platné]]
- Tag s tečkou na konci: #konec-vety.
- Tag s dvojtečkou: #stitek: a čárkou #stitek, dál.

## Tagy v úkolech

- [ ] Úkol s tagem #kolo
- [ ] Úkol s hierarchickým tagem #oblast/dilna @2026-12-15
