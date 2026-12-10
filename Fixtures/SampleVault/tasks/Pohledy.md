# Pohledy na úkoly (blok `tasks`)

## Všechny pohledy

```tasks
view: today
```

```tasks
view: overdue
```

```tasks
view: upcoming
```

```tasks
view: in-progress
```

```tasks
view: no-date
```

```tasks
view: done
```

## S volitelnými klíči

```tasks
view: tag
tag: kolo
folder: Projects
include: done
```

```tasks
view: upcoming
priority: 3
limit: 5
```

```tasks
view: today
include: cancelled
folder: tasks
```

## Chyby

Neznámý klíč (chyba v náhledu):

```tasks
view: today
barva: modrá
```

Neznámý pohled:

```tasks
view: nesmysl
```

Chybí `view`:

```tasks
tag: kolo
```

Prázdný blok:

```tasks
```

## Úkoly pro pohledy (vůči 2026-12-10)

- [ ] Po termínu o týden @2026-12-03 !!
- [ ] Po termínu o den @2026-12-09
- [@] Rozpracovaný dnes @2026-12-10 08:00
- [ ] Dnes @2026-12-10
- [ ] Zítra @2026-12-11 !!!
- [ ] Za týden @2026-12-17
- [ ] Za 14 dní (hranice nadcházejících) @2026-12-24
- [ ] Za 30 dní @2027-01-09
- [ ] Bez termínu v pohledu Bez termínu
- [x] Hotový dnes @2026-12-10 done:2026-12-10
- [x] Hotový před 6 dny done:2026-12-04
- [x] Hotový před 20 dny done:2026-11-20
- [x] Hotový před 60 dny done:2026-10-11
- [-] Zrušený @2026-12-05
