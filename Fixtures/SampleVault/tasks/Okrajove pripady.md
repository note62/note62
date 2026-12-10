# Okrajové případy úkolů

## Tokeny v libovolném pořadí

- [ ] Všechno dohromady @2026-12-11 09:30 !!! every week #kolo
- [ ] Obráceně #kolo every week !!! @2026-12-11 09:30
- [ ] Zamíchané !! #kolo @2026-12-11 every week
- [x] Hotový se vším @2026-12-10 !! #kolo done:2026-12-10
- [x] done:2026-12-10 na začátku a text za ním

## Úkol je kdekoli ve vaultu, ne všude je úkol

Úkol v blokové citaci (je úkol):

> - [ ] Úkol v citaci @2026-12-16

Úkol v bloku kódu (není úkol):

```markdown
- [ ] Příklad v kódu @2026-12-16
```

Úkol v komentáři (není úkol):

%% - [ ] Skrytý úkol @2026-12-16 %%

Úkol v tabulce (není úkol): | - [ ] x |

Úkol ve frontmatteru nelze (viz Frontmatter).

## Text úkolu s formátováním

- [ ] **Tučný** úkol s `kódem` a [odkazem](https://example.com/?a=1&b=2) @2026-12-16
- [ ] Úkol s [[Servis kola|wiki odkazem]] a #tagem v textu
- [ ] Úkol s emoji 🚲 a diakritikou: žluťoučký kůň úpěl ďábelské ódy
- [ ] Úkol s velmi dlouhým textem, který se zalamuje na více řádků v editoru i v seznamech, protože obsahuje spoustu slov bez jakéhokoli smyslu, jen aby délka přesáhla šířku okna a ověřila se výpočet výšky řádku v seznamu úkolů @2026-12-17
- [ ] Úkol s dvojtečkou: a středníkem; a uvozovkami „české“ a "anglické"
- [ ] Úkol končící pomlčkou -
- [ ] Úkol s hvězdičkami * a podtržítky _ v textu

## Slova podobná tokenům

- [ ] Zavolat každý týden (česky, bez tokenu)
- [ ] Napsat done: bez data
- [ ] Napsat done:2026-99-99 s neplatným datem
- [ ] Přečíst every-day-guide
- [ ] Oprava e-mailu jan@example.com @2026-12-18
- [ ] Domluvit se s @petr a @marie do pátku
- [ ] Cena 100 Kč #1 (číslice za křížkem není tag)

## Blokové ID

- [ ] Úkol s blokovým ID @2026-12-19 ^kolo-servis
- [ ] Jiný úkol s ID ^kolo-brzdy
- [ ] ID uprostřed ^neni-id a pokračování textu

## Mezery a konce řádků

- [ ]   Úkol s více mezerami za závorkou   @2026-12-19   
- [ ] Úkol s koncovou mezerou 
- [ ] Úkol s tabulátorem	uprostřed
