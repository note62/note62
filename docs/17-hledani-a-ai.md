# 17 – Hledání a AI v zařízení

Všechno v této části běží **přímo v zařízení**, zdarma a bez odesílání dat. Doplňuje agenta (08), který pro náročnější úlohy používá API nebo CLI agenty.

## AI v zařízení (Apple Foundation Models)

- Framework Foundation Models dává aplikacím přístup k jazykovému modelu Apple Intelligence přímo v zařízení (iOS/iPadOS/macOS 26 a novější, jen zařízení s Apple Intelligence). Bez API klíče, offline, zdarma.
- Note62 má minimum macOS 15 / iOS 18, funkce se tedy zobrazí jen tam, kde je model dostupný (`SystemLanguageModel.default.availability`). Jinde se nabídne API (08).
- **Použití:**

| Akce | Kde |
| --- | --- |
| Shrnout poznámku nebo výběr | panel agenta, kontextové menu |
| Převést text na úkoly | výběr → seznam úkolů v našem formátu (strukturovaný výstup – guided generation – rovnou do `Task` typů `TasksKit`) |
| Navrhnout tagy a název | nová poznámka, Share extension (clip) |
| Opravit pravopis a styl, přeformulovat | výběr v editoru |
| Vyčistit přepis hlasové poznámky | po přepisu (viz níže) |
| Zeptat se na aktuální poznámku | panel agenta, poskytovatel „Apple (v zařízení)“ |

- Model je malý a má omezený kontext (neověřeno, kolik přesně; řádově tisíce tokenů). Na práci s celým vaultem nestačí – na to je sémantické hledání + výběr relevantních úryvků, případně API.
- **Neověřeno:** kvalita a podpora češtiny v modelu Apple Intelligence. Ověřit prototypem; pokud čeština nebude podporovaná, funkce se pro český text nenabídne.
- **Stav (Mac, macOS 27.2, Xcode SDK 27.2):** `SystemLanguageModel.default.supportsLocale(cs)` vrací `false`, `en` `true`; na testovacím Macu byl model „ještě se stahuje“ (`modelNotReady`), takže skutečná odpověď ověřená nebyla. Čeští uživatelé tedy dostanou záložního poskytovatele, dokud systém češtinu nepřidá (kontrola je za běhu, nic se nevypíná natvrdo).
- **Implementace (Mac):** rychlé akce shrnout, přeložit, opravit pravopis, převést na úkoly a vysvětlit nad výběrem a nad poznámkou, viz [08](08-agent.md#ai-v-zařízení). Převod na úkoly zatím nepoužívá guided generation do typů `TasksKit`: odpověď je text a řádky se upraví do tvaru `- [ ] …` (guided generation je na později). Návrh tagů a názvu, čištění přepisu a iOS zatím nejsou.

## Sémantické hledání

Hledání podle významu: „co jsem psal o opravě kola“ najde poznámku „Servis – výměna řetězu“, i když slova nesedí.

- **Embeddingy v zařízení:** poznámky se rozdělí na úseky podle nadpisů (max. cca 500 tokenů), každý úsek dostane vektor. Varianty (rozhodne prototyp podle kvality pro češtinu a velikosti):
  - `NLContextualEmbedding` z frameworku NaturalLanguage (je v systému, nic se nestahuje; podpora češtiny neověřena),
  - malý vícejazyčný model převedený do Core ML (např. rodina multilingual-e5-small, desítky MB; stáhne se při zapnutí funkce).
- **Úložiště:** vektory v SQLite vedle indexu (tabulka `chunks`). Pro desítky tisíc úseků stačí prohledání hrubou silou s SIMD (Accelerate), jinak rozšíření pro vektorové hledání.
- **Hybridní řazení:** výsledky fulltextu (FTS5) a sémantického hledání se spojí (Reciprocal Rank Fusion). Uživatel vidí jeden seznam, přepínač „Přesně / Podle významu“ pro ladění.
- Embeddingy se počítají na pozadí, inkrementálně po změně poznámky, na iOS přednostně při nabíjení.
- **Pro agenta:** MCP nástroj `search_notes` má režim `semantic` – agent najde relevantní úseky bez procházení vaultu.
- **Headless:** na Linuxu bez Core ML; použije stejný model přes ONNX Runtime. Vektory se mezi zařízeními nesynchronizují, každé si je spočítá samo (model musí být všude stejný, jinak se vektory nedají porovnat – v indexu se ukládá ID modelu).
- Zamčené poznámky (16) se do sémantického indexu nedostanou.

## OCR obrázků a PDF

- Text z obrázků (screenshoty, fotky tabulí a dokumentů) a ze skenovaných PDF se rozpozná frameworkem Vision a uloží do indexu (tabulka `attachment_text` + FTS5).
- PDF: nejdřív textová vrstva přes PDFKit, OCR jen pro stránky bez textu.
- Výsledek hledání ukáže přílohu se zvýrazněným nalezeným místem a poznámku, která ji vkládá.
- Běží na pozadí, na iOS přednostně při nabíjení. Volitelně vypnout pro velké vaulty.
- **Neověřeno:** podpora češtiny v rozpoznávání textu Vision (seznam jazyků se mezi verzemi systému mění). Ověřit na aktuálním systému.
- Rozpoznaný text se nepíše do souborů (vault zůstává čistý), jen do indexu.

## Hlasové poznámky

- **Nahrání:** tlačítko v liště nad klávesnicí (iOS), v menu (Mac), widget a ovládací prvek v Control Center, Akční tlačítko na iPhonu → nahrávání do Inboxu.
- Zvuk se uloží jako příloha `Hlasová poznámka-YYYY-MM-DD-HHMM.m4a` (AAC) a do poznámky se vloží `![[…m4a]]`. V náhledu je přehrávač s posuvníkem a rychlostí přehrávání.
- **Přepis v zařízení:** SpeechAnalyzer (iOS/macOS 26), na starších systémech `SFSpeechRecognizer` s `requiresOnDeviceRecognition`. Přepis se vloží pod přehrávač jako citace; volitelně ho AI v zařízení vyčistí (interpunkce, odstavce) a navrhne úkoly.
- Klik na větu v přepisu přeskočí na místo v nahrávce. Časové značky jsou v **synchronizovaném vedlejším souboru** `Hlasová poznámka-….m4a.transcript.json` vedle nahrávky v `attachments/` (původní přepis po segmentech s časy a jazykem). Index z něj jen čte (cache), takže značky přežijí přestavění indexu i synchronizaci na jiné zařízení.
- Text v poznámce se může lišit od původního přepisu (úprava rukou, vyčištění AI). Věty z poznámky se k segmentům přiřazují přibližnou shodou textu při indexaci; věta bez shody přeskočí na nejbližší předchozí přiřazený segment.
- Vedlejší soubor se přesouvá, přejmenovává a maže spolu s nahrávkou (05) a v zamčené poznámce se šifruje (16).
- **Neověřeno:** podpora češtiny pro přepis v zařízení. Pokud nebude, přepis bude jen pro podporované jazyky (případně volitelně přes API).
- Nahrávání pokračuje na pozadí (iOS background audio), při přerušení (hovor) se uloží, co se nahrálo.
