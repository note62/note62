---
tags: [format, odkazy]
---

# Odkazy všech typů

## Wiki odkazy (vyřešené)

- Podle názvu: [[Servis kola]]
- S vlastním textem: [[Servis kola|oprava kola]]
- Na nadpis: [[Servis kola#Výměna řetězu]]
- Na blok: [[Servis kola#^zaruka]]
- Cesta (jednoznačný odkaz): [[Projects/Kolo/Plan]] a [[Projects/Zahrada/Plan]]
- Cesta s textem: [[Projects/Kolo/Plan|plán kola]]
- Přes alias z frontmatteru: [[Údržba kola]]
- Název souboru má přednost před aliasem (alias `Servis kola` má i `Sport`): [[Servis kola]]
- Diakritika a mezery v názvu: [[Český název s diakritikou]]
- Tečka v názvu: [[Verze 1.2 návrhu]]
- Na přílohu podle názvu: [[Kolo schema-2026-12-10-1530.png]]
- Mezery kolem názvu se ignorují: [[ Servis kola ]] a [[ Servis kola | text ]]
- Přípona `.md` se ignoruje: [[Servis kola.md]]
- Velikost písmen se nerozlišuje: [[servis kola]]
- Na vlastní nadpis: [[#Wiki odkazy (vyřešené)]]
- Na vlastní blok: [[#^odstavec]]

Odstavec s blokovým ID, na který míří odkaz výše. ^odstavec

## Nejednoznačné

- [[Plan]] – dvě poznámky `Plan` ve stejné vzdálenosti (Projects/Kolo, Projects/Zahrada), editor nabídne doplnit cestu.
- Z podsložky projektu míří `[[Plan]]` na nejbližší (viz [[Schuzka 2026-11-20]] a [[Servis kola]]).

## Nevyřešené

- Neexistující poznámka: [[Neexistuje]]
- Neexistující nadpis: [[Servis kola#Neexistující nadpis]]
- Neexistující blok: [[Servis kola#^neexistuje]]
- Neexistující cesta: [[Projects/Kolo/Neexistuje]]
- Neexistující příloha: ![[chybi-2026-01-01-0000.png]]
- Prázdný odkaz: [[]]
- Jen alias bez cíle: [[|jen text]]

## Markdown odkazy

- Relativní cesta: [plán kola](../Projects/Kolo/Plan.md)
- Mezera v cestě kódovaná: [servis](../Projects/Kolo/Servis%20kola.md)
- S kotvou: [řetěz](../Projects/Kolo/Servis%20kola.md#Výměna-řetězu)
- Diakritika v cestě: [název](../Resources/%C4%8Cesk%C3%BD%20n%C3%A1zev%20s%20diakritikou.md)
- Nevyřešený: [nikam](../Projects/Kolo/Neexistuje.md)
- Externí: [Příklad](https://example.com/) a `mailto`: [napsat](mailto:jan@example.com)
- Odkaz na přílohu: [schéma](../attachments/Kolo%20schema-2026-12-10-1530.png)

## Nejsou odkazy

- V inline kódu: `[[Servis kola]]`
- Escapované: \[[Servis kola]]
- V bloku kódu:

```markdown
[[Servis kola]] a [text](Plan.md)
```

## Zpětné odkazy

Na tuto poznámku míří odkazy z [[Uvod]] a z [[Transkluze A]].
