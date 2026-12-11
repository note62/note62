# Pohledy

Tabulka projektů:

```view
type: table
source: folder:Projects
columns: [title, status, area, price:number, due]
filter: status != done
sort: due, title
group: area
totals: price sum, price avg
```

Kanban projektů:

```view
type: kanban
source: folder:Projects
by: status
lanes: [idea, active, done]
wip: 2
```

Kanban úkolů podle tagu:

```view
type: kanban
items: tasks
by: tag
lanes: [k-udělání, čeká, hotovo]
```

Kalendář:

```view
type: calendar
source: folder:Tasks
daily: Daily
```

Chyba, neznámý klíč:

```view
type: table
barva: modrá
```

Chyba, chybí typ:

```view
source: folder:Projects
```

Ukázka v delším plotu (není to pohled):

````markdown
```view
type: table
```
````
