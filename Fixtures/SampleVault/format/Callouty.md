# Callouty

## Všechny typy

> [!note] Poznámka
> Text calloutu typu `note`.

> [!info] Informace
> Typ `info`.

> [!tip] Tip
> Typ `tip`.

> [!success] Hotovo
> Typ `success`.

> [!question] Otázka
> Typ `question`.

> [!warning] Pozor
> Typ `warning`.

> [!danger] Nebezpečí
> Typ `danger`.

> [!bug] Chyba
> Typ `bug`.

> [!example] Příklad
> Typ `example`.

> [!quote] Citát
> Typ `quote`.

## Aliasy

> [!hint] Nápověda
> Alias pro `tip`.

> [!error] Chyba
> Alias pro `danger`.

> [!check] Splněno
> Alias pro `success`.

> [!faq] Časté dotazy
> Alias pro `question`.

> [!todo] K udělání
> Alias, který některé implementace mapují na `note`.

## Sbalování

> [!tip]- Sbalený callout
> Obsah se rozbalí kliknutím.

> [!warning]+ Rozbalený callout
> Výchozí stav je rozbalený.

> [!note]-
> Sbalený callout bez vlastního názvu (název se odvodí od typu).

## Agent a ty

> [!you] Ty
> Co jsem napsal já.

> [!agent] Agent
> Co odpověděl agent.

## Ikony, barva a vlastní název

> [!tip]
> Zelený, výchozí ikona tipu.

> [!tip]{}
> Zelený, bez ikony.

> [!tip]{.blue}
> Modrý, bez ikony.

> [!tip]{.home}
> Zelený, ikona home.

> [!tip]{.blue.home}
> Modrý, ikona home.

> [!tip]{.blue .home}
> Totéž se mezerou.

> [!Něco]{.red.home}
> Vlastní název, červený, ikona home.

> [!Trhni si]
> Vlastní název s mezerou, výchozí barva `note`, bez ikony.

> [!Něco]{.red.home}- Sbalený s vlastním nadpisem
> Pořadí: název, atributy, `-`, nadpis.

> [!note]{.nesmysl.red.neznama}
> Neznámá třída se ignoruje a `{…}` se nezobrazí.

## Okrajové případy

> [!note]
> Bez názvu.

> [!neznamy] Neznámý typ
> Neznámý typ se má vykreslit jako `note`.

> [!WARNING] Velkými písmeny
> Typ se porovnává bez ohledu na velikost písmen.

> [!note] Callout s **formátováním**, [[Odkazy|odkazem]] a úkolem
> Text s `kódem`.
>
> - [ ] Úkol uvnitř calloutu @2026-12-14
> - [x] Hotový úkol v calloutu done:2026-12-09
>
> Druhý odstavec calloutu.

> [!tip] Vnější
> Vnější text.
>
> > [!warning] Vnořený
> > Vnořený callout.

> Obyčejná citace, ne callout. [!note] uprostřed řádku nic neznamená.

> [!note] Callout bez obsahu
