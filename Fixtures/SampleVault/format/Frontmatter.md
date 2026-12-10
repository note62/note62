---
type: project
status: active
title: Plný frontmatter (přepsaný název)
tags: [kolo, servis, oblast/dilna]
aliases: [Note 62 ukázka, "Alias: s dvojtečkou"]
cssclasses: [siroka, ukazka]
created: 2026-11-02
priority: 2
vlastni:
  vnorene: hodnota
  seznam:
    - jedna
    - dva
---

# Frontmatter se všemi známými poli

Název v seznamu je z pole `title` (přepisuje název souboru `Frontmatter`). Neznámá pole (`type`, `status`, `created`, `priority`, `vlastni`) se zachovají beze změny.

Alias `Note 62 ukázka` slouží jako cíl odkazu: [[Note 62 ukázka]].

Tagy z frontmatteru: `kolo`, `servis`, `oblast/dilna`. Tag v textu #kolo se s nimi sloučí, ale `#jenvtextu` je jen v těle.
