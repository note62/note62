---
tags: [format]
---

# Další prvky

${toc}

## Obsah (`${toc}`)

Obsah je výše na samostatném řádku. Níže `${toc}` uprostřed věty ${toc} nebo v kódu `${toc}` se neexpanduje.

## Mermaid

```mermaid
flowchart LR
  A[Poznámka] --> B{Index}
  B -->|ano| C[Náhled]
  B -->|ne| D[Chyba]
```

```mermaid
sequenceDiagram
  Mac->>WebDAV: PUT poznámka.md
  WebDAV-->>Mac: 201
```

Neplatný diagram (chyba se zobrazí v náhledu, ne pád):

```mermaid
flowchart LR
  A --> 
```

## PlantUML

```plantuml
@startuml
actor Uživatel
Uživatel -> Note62 : otevře poznámku
Note62 --> Uživatel : náhled
@enduml
```

## KaTeX

Inline: $x^2 + y^2 = z^2$ a $\frac{a}{b}$. Cena je 5 $ a 7 $ (dolary s mezerami nejsou matematika).

Blok:

$$
\int_0^1 x^2\,dx = \frac{1}{3}
$$

$$ E = mc^2 $$

Neplatný výraz: $\frac{1}{$

## Poznámky pod čarou

Text s odkazem na poznámku[^a] a další[^druha]. Odkaz bez definice[^chybi].

[^a]: První poznámka.
[^druha]: Druhá poznámka s [[Odkazy|odkazem]].

## Zvýraznění

Běžné ==zvýrazněné slovo== a ==více slov ve zvýraznění==. Nezakončené ==zvýraznění zůstane textem. Také a == b se nezvýrazňuje.

## Komentáře

Viditelný text %% skrytý text %% pokračuje.

%%
Víceřádkový skrytý komentář
s [[Odkazy]] a #skrytytag a - [ ] skrytým úkolem.
%%

Nezakončený %% komentář zůstane viditelný (neuzavřený komentář je obyčejný text).

## Blok s ID

Odstavec s ID, které se opakuje i v jiné poznámce. ^shrnuti

Další odstavec se stejným ID v [[Identita]].

## Kód

```swift
let text = "#neniTag a [[neniOdkaz]]"
// - [ ] není úkol
```

```
Blok bez jazyka
```

~~~markdown
Tildy místo zpětných apostrofů
~~~

## HTML

<kbd>⌘</kbd>+<kbd>T</kbd>, H<sub>2</sub>O, x<sup>2</sup>, řádek<br>zalomený.

<details><summary>Rozbalit</summary>

Skrytý text.

</details>

<script>alert("tohle se musí odstranit")</script>

<iframe src="https://example.com"></iframe>
