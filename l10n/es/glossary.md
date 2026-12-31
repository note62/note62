# Spanish glossary

Rules and terms for the Spanish (`es`) translation of the Note62 apps. The English text is the source; where the English is short or ambiguous, the place in the code and the Czech text decide the meaning.

## Tone and form

- **Address: informal `tú`** (the same as the Spanish pages of the website): *Elige una carpeta*, *tus notas*. Never `usted`, `vosotros` or `vos`.
- **Neutral international Spanish**, clear in Spain and in Latin America. Prefer the word both sides understand; avoid *ordenador* and *computadora* (say *Mac*, *dispositivo* or *equipo*), *móvil* and *celular* (say *iPhone*), *fichero*, *pinchar*, *vale*. Never use *coger*.
- **Commands** (buttons, menu items) are infinitives: *Guardar*, *Abrir nota*. **Instructions** to the person are the `tú` imperative: *Escribe un nombre.* Shortcuts phrases said to Siri are imperatives too: *Añade una tarea en Note62*.
- **Sentence case** everywhere, also where English uses title case: *New Journal Entry* -> *Nueva entrada del diario*.
- Do not guess the gender of the person: *Te damos la bienvenida*, not *Bienvenido*; *¿Seguro que quieres...?*, not *¿Estás seguro...?*. Statuses agree with the thing they describe: *tarea* and *nota* are feminine, *hábito* and *diario* masculine.
- What the app does is told plainly: *No se puede abrir el archivo*, not *Lo sentimos* or *¡Ups!*. Never add a promise or a warning that the English does not have.
- What the agent does: past *Ha leído %@*, in progress *Leyendo %@*.

## Typography

- Opening marks `¿` and `¡` are required. Quotation marks are “ ”, as in the English text, with the full stop after the closing mark.
- The ellipsis is one character, `…`, wherever the English has it.
- A space stands before `%`: `50 %` (a no-break space).
- Dashes inside a sentence: prefer a comma, a colon or parentheses.
- Plural forms: `one`, `other` and `many`. `many` is used for round millions and is normally the same text as `other`.
- Placeholders are the same as in the English text; when their order has to change, they are numbered (`%1$@`, `%2$lld`).

## Not translated

Note62, note62d, Markdown, Mermaid, PlantUML, Graphviz, LaTeX, Raycast, Git, commit, HEAD, `.gitignore`, `AGENTS.md`, frontmatter, WebDAV, S3, bucket, endpoint, MCP, ACP, API, token, PARA, kanban, WebClips (a folder name), Claude, Codex, Ollama, Finder, Spotlight, Siri, Face ID, Touch ID, Optic ID, Quick Look, widget, Dock. Names of keys and values written into notes (`due`, `view`, `status`) stay as they are, in backticks.

## Features and things

| English | Spanish | Do not use |
| --- | --- | --- |
| vault | bóveda | almacén, cofre, vault |
| vault root | raíz de la bóveda | |
| note | nota | |
| folder / subfolder | carpeta / subcarpeta | directorio |
| file | archivo | fichero |
| tag | etiqueta | tag |
| badge (coloured label in a text) | insignia | etiqueta |
| badge (number on the app icon) | globo | insignia |
| property | propiedad | atributo |
| template | plantilla | |
| daily note | nota diaria | nota del día |
| today's note | nota de hoy | |
| quick note | nota rápida | |
| scratchpad | bloc de notas rápidas | |
| Inbox | Bandeja de entrada | Inbox (except as a literal folder name) |
| project / area / resource | proyecto / área / recurso | |
| archive (verb) | archivar | |
| archive (noun) | notas archivadas; the folder: carpeta de archivadas | archivo (it means *file*) |
| favorite | favorito | |
| home page | página de inicio | |
| link | enlace | vínculo, liga |
| backlinks | enlaces entrantes | retroenlaces |
| outline | esquema | |
| heading | título | encabezado |
| title (of a note) | título | |
| attachment | adjunto | anexo |
| preview | vista previa | previsualización |
| side by side | en paralelo | lado a lado |
| scan (noun / verb) | escaneo / escanear | |
| drawing | dibujo | |
| voice note | nota de voz | |
| task | tarea | |
| subtask | subtarea | |
| due date | vencimiento; in a sentence: fecha de vencimiento | plazo, fecha límite |
| overdue | vencida | atrasada |
| priority: high / medium / low | prioridad alta / media / baja | |
| open (task) | pendiente | abierta |
| in progress | en curso | |
| done (task) | completada | hecha |
| cancelled (task) | cancelada | |
| postponed (task) | aplazada | |
| snooze (a reminder) | posponer | |
| reminder | recordatorio | |
| repeat | repetir, repetición | |
| view | vista | |
| board / lane / card | tablero / columna / tarjeta | |
| grouping / sorting / filter | agrupación / orden / filtro | |
| callout | recuadro | llamada (only a search word of the slash menu) |
| formula, math | fórmula | |
| table of contents | índice | |
| index (of the search) | índice | |
| role of a folder | función | rol |
| ribbon (the icons in the sidebar) | barra de iconos | cinta |
| habit | hábito | rutina |
| check / uncheck (a habit, a task) | marcar / desmarcar | tachar |
| goal; met / missed | objetivo; cumplido / no cumplido | meta |
| in a row (days of a habit) | de racha | |
| journal | diario | bitácora |
| entry (of a journal) | entrada | |
| widget | widget | |
| shortcut (keys) | función rápida de teclado; short: atajo | |
| Shortcuts (the app) | Atajos | |
| agent | agente | asistente (only for *assistant*) |
| conversation | conversación | chat |
| effort (of a model) | esfuerzo | |
| wizard (of the agent instructions) | asistente de configuración | |
| theme | tema | |
| CSS snippet | fragmento de CSS | |

## Synchronization, encryption and safety

These words decide whether people keep their data. Use exactly one Spanish term for each.

| English | Spanish | Do not use |
| --- | --- | --- |
| sync, synchronization / synchronize | sincronización / sincronizar | sinc. (only the short label of the ribbon: *Sinc.*) |
| upload / download | subir / descargar | cargar, bajar |
| server | servidor | |
| conflict / resolve | conflicto / resolver | |
| merge (versions) | combinar | fusionar |
| my version / remote version | mi versión / versión remota | |
| keep mine / keep both | conservar la mía / conservar ambas | mantener |
| version history | historial de versiones | |
| restore | restaurar | recuperar (only for a forgotten password and lost data) |
| trash | papelera | basura |
| move to trash | mover a la papelera | eliminar |
| delete | eliminar | borrar, suprimir |
| delete permanently | eliminar definitivamente | |
| remove (from a list, a tag, a key) | quitar | eliminar, when the thing itself stays |
| discard | descartar | |
| empty trash | vaciar la papelera | |
| encrypt / encryption / encrypted | cifrar / cifrado / cifrado | encriptar, codificar |
| end-to-end encryption | cifrado de extremo a extremo | |
| readable (not encrypted) | legible | en claro |
| lock / unlock / locked | bloquear / desbloquear / bloqueado | cerrar |
| protect / protection | proteger / protección | |
| password | contraseña | clave |
| passphrase | frase de contraseña | |
| key | clave | llave |
| recovery key | clave de recuperación | código de recuperación |
| recovery words | palabras de recuperación | |
| API key | clave de API | |
| credentials | credenciales | |
| Keychain | Llavero | |
| backup | copia de seguridad | respaldo |
| device | dispositivo | |
| header (of a file, a request) | cabecera | |
| conversion (of a vault) | conversión | |
| new place / old place | nueva ubicación / ubicación anterior | |

## Standard actions (as in Apple's systems)

| English | Spanish |
| --- | --- |
| Settings / System Settings | Ajustes / Ajustes del Sistema |
| File, Edit, View, Window, Help (menus) | Archivo, Edición, Visualización, Ventana, Ayuda |
| Open / Open… / Open in New Window | Abrir / Abrir… / Abrir en una ventana nueva |
| Save / Save As… | Guardar / Guardar como… |
| Cancel / Done / OK / Close | Cancelar / Listo / OK / Cerrar |
| Undo / Redo | Deshacer / Rehacer |
| Cut / Copy / Paste / Select All | Cortar / Copiar / Pegar / Seleccionar todo |
| Find / Search | Buscar |
| Replace | Reemplazar |
| Add / Edit / Rename / Move | Añadir / Editar / Cambiar nombre / Mover |
| Share / Print / Export | Compartir / Imprimir / Exportar |
| Show / Hide | Mostrar / Ocultar |
| Turn On / Turn Off | Activar / Desactivar |
| Not Now / Later / Skip | Ahora no / Más tarde / Omitir |
| Try Again | Reintentar |
| Quit Note62 | Salir de Note62 |
| tab / window / sidebar / toolbar | pestaña / ventana / barra lateral / barra de herramientas |
| menu bar / status bar | barra de menús / barra de estado |
| Show in Finder | Mostrar en el Finder |
| light / dark appearance | aspecto claro / oscuro |
| notification | notificación |

## Names the app writes into a vault

They are in the code and stay English in a Spanish app, so the texts that mention them say the English name: the folders Inbox, Projects, Areas, Resources, Archive and Daily Notes and the note Scratchpad. The text of the block in `AGENTS.md` is Spanish; its heading is “Estructura de la bóveda”. The roles of folders are texts of the app and are translated: Bandeja de entrada, Proyectos, Áreas, Recursos, Archivadas, Notas diarias.

English *lock* means two things. Hiding protected notes until the password is entered is *bloquear*. Encrypting a note for good (an interrupted lock, waiting for the lock) is *proteger, protección*.
