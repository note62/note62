# Tabulky

## Obyčejná GFM tabulka se zarovnáním

| Vlevo | Na střed | Vpravo |
| :---- | :------: | -----: |
| a     |    b     |      c |
| delší text | 2 | 1 234,50 |

## Colspan (příklad z návrhu)

| Fáze | Obsah        ||
| ---- | ---- | ----- |
| 1    | MVP  | Mac   |
| ^^   | Sync | CloudKit |

## Colspan v těle i záhlaví

| Oblast | Q1 | Q2 ||
| ------ | -- | -- | -- |
| Výdaje | 120 | 340 ||
| Příjmy | 100 | 200 | 50 |

## Rowspan přes více řádků

| Skupina | Položka | Cena |
| ------- | ------- | ---- |
| Kolo    | Řetěz   | 350  |
| ^^      | Pláště  | 1200 |
| ^^      | Duše    | 180  |
| Zahrada | Hrábě   | 250  |

## Rowspan a colspan dohromady

| A | B | C |
| - | - | - |
| 1 | 2 ||
| ^^ | 3 | 4 |

## Obsah buněk

| Typ | Příklad |
| --- | --- |
| Odkaz | [[Servis kola]] |
| Odkaz s textem a svislítkem | [[Servis kola\|oprava]] |
| Svislítko v kódu | `a \| b` |
| Formátování | **tučně**, *kurzíva*, ~~škrt~~ |
| Badge | [hotovo]{.badge .green} |
| Prázdná buňka | |
| Tag | #kolo |

## Nepravidelné případy

| Jen hlavička |
| --- |

| Málo buněk | Druhý | Třetí |
| --- | --- | --- |
| jen jedna |
| a | b | c | navíc |

Text hned za tabulkou bez prázdného řádku:
| X | Y |
| - | - |
| 1 | 2 |
Tohle už patří pod tabulku nebo je to odstavec (GFM: pokračuje jako řádek tabulky).
