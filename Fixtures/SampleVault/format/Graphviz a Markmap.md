# Graphviz a Markmap

## Graphviz (DOT)

```dot
digraph G {
  rankdir=LR;
  Vault -> Index [label="čte"];
  Index -> Náhled;
  Vault -> Náhled [style=dashed];
}
```

Totéž jde zapsat jako blok `graphviz`:

```graphviz
graph { a -- b -- c -- a }
```

Neplatný zdroj (chyba se zobrazí v náhledu, ne pád):

```dot
digraph { a -> }
```

## Markmap

```markmap
# Note62
## Mac
- editor
- náhled
  - **diagramy**
## iOS
- rychlé zachycení
```
