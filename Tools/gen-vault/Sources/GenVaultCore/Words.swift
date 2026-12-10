/// Slovníky pro generování. Vše vymyšlené, bez skutečných osob a firem.
enum Words {
    static let titleHeads = [
        "Servis", "Plán", "Nákup", "Přehled", "Rozpočet", "Zápis", "Seznam", "Nápady", "Postup", "Kontrola",
        "Souhrn", "Podklady", "Rozvrh", "Poznámky", "Návrh", "Srovnání", "Příprava", "Vyúčtování", "Recept",
        "Checklist",
    ]

    static let titleTails = [
        "kola", "zahrady", "dílny", "bytu", "chaty", "auta", "kuchyně", "půdy", "sklepa", "balkonu",
        "rodinné cesty", "domácí sítě", "zálohování", "kurzu němčiny", "běžeckého tréninku", "hudebního kroužku",
        "školní akademie", "sousedské schůzky", "výročí", "stěhování", "pracovní porady", "nového notebooku",
        "pěstování rajčat", "pečení chleba", "fotoalba", "knižního klubu", "ročního rozpisu", "týdenního menu",
        "vánočního jarmarku", "horské túry", "rekonstrukce koupelny", "dětského pokoje", "kanceláře", "dílčího úkolu",
        "jarního úklidu", "podzimní sklizně", "víkendového výletu", "kurzu kreslení", "domácí lékárny",
        "kolektivní objednávky",
    ]

    static let titleAdjectives = [
        "zimní", "letní", "rychlý", "podrobný", "předběžný", "konečný", "měsíční", "týdenní", "ranní", "večerní",
        "rodinný", "společný", "osobní", "pracovní", "domácí", "nouzový", "jarní", "podzimní", "stručný", "rozšířený",
    ]

    static let projectNames = [
        "Rekonstrukce koupelny", "Zahradní domek", "Cyklovýlet na Moravu", "Kurz němčiny", "Domácí síť",
        "Fotoalbum 2025",
        "Svatba sestřenice", "Půdní vestavba", "Komunitní zahrada", "Školní akademie", "Nový notebook",
        "Pěstování bylinek",
        "Maraton na jaře", "Dětský pokoj", "Roční závěrka", "Chata u lesa", "Víkendový workshop", "Hudební kroužek",
        "Přestěhování dílny", "Knižní klub", "Sousedský jarmark", "Horská túra", "Zahradní elektrika",
        "Oslava narozenin",
    ]

    static let areas = [
        "Zdraví", "Finance", "Domácnost", "Rodina", "Kariéra", "Učení", "Koníčky", "Cestování", "Auto", "Zahrada",
        "Přátelé", "Administrativa",
    ]

    static let resources = [
        "Recepty", "Programování", "Cvičení", "Knihy", "Hudba", "Fotografie", "Návody", "Kolo", "Vaření", "Jazyky",
        "Výlety", "Nářadí",
    ]

    static let subfolders = ["Schůzky", "Podklady", "Nápady", "Koncepty"]

    static let tags = [
        "kolo", "servis", "zahrada", "rodina", "finance", "cestovani", "recept", "nakup", "zdravi", "uceni",
        "projekt", "napad", "schuzka", "domacnost", "auto", "knihy", "hudba", "foto", "navod", "pracovni",
    ]

    static let tagAreas = ["oblast", "projekt", "stav", "kontext"]
    static let tagSubs = ["domov", "prace", "venku", "online", "rano", "vecer", "dulezite", "cekam"]

    static let statuses = ["active", "planned", "paused", "done", "archived"]
    static let types = ["project", "area", "resource", "meeting", "idea", "log"]

    static let openers = [
        "Příště je potřeba", "Nezapomenout", "Domluveno:", "Vyřešit do konce týdne:", "Na zvážení:", "Dobrý nápad:",
        "Podle poslední kontroly se doporučuje", "Zbývá",
    ]

    static let actions = [
        "objednat náhradní díly", "porovnat tři nabídky", "zavolat do servisu", "zkontrolovat rozpočet",
        "napsat shrnutí",
        "přeměřit prostor", "vytisknout podklady", "zálohovat fotografie", "domluvit termín", "prověřit záruku",
        "vyzvednout balík", "projít poznámky ze schůzky", "uklidit přílohy", "sepsat seznam materiálu",
        "vyměnit baterie",
        "upéct zkušební dávku", "naplánovat trasu", "zaplatit zálohu", "přečíst návod", "otestovat nový postup",
    ]

    static let nouns = [
        "řetěz", "brzdy", "rozpočet", "harmonogram", "dodavatel", "materiál", "pozemek", "záloha", "faktura", "recept",
        "trasa", "ubytování", "nářadí", "baterie", "software", "kontrakt", "fotografie", "učebnice", "rozvrh",
        "kalendář",
    ]

    static let headings = [
        "Souhrn", "Poznámky", "Další kroky", "Odkazy", "Otevřené otázky", "Rozhodnutí", "Materiál", "Historie",
    ]

    static let calloutTypes = ["note", "tip", "warning", "info", "question", "example"]

    static let aliasWords = ["Zkratka", "Jinak", "Též", "Krátce"]

    static let missingPrefixes = ["Plánovaný", "Budoucí", "Zatím nenapsaný", "Odložený"]
}
