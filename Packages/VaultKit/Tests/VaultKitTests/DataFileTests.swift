import Testing

@testable import VaultKit

/// JSON and YAML files (#832): recognized by the extension, and shown as a block of code.
@Suite struct DataFileTests {
    @Test func theLanguageComesFromTheExtension() {
        #expect(DataFile(fileName: "config.json") == .json)
        #expect(DataFile(fileName: "Docs/CI.YAML") == .yaml)
        #expect(DataFile(fileName: "a/b/c.yml") == .yaml)
        #expect(DataFile(fileName: "notes.md") == nil)
        #expect(DataFile(fileName: "data.csv") == nil)
        #expect(DataFile(fileName: "flow.puml") == nil)
    }

    @Test func aFileWithoutANameOrWithADotAtTheEndIsNotADataFile() {
        #expect(DataFile(fileName: ".json") == nil)
        #expect(DataFile(fileName: "a/.yml") == nil)
        #expect(DataFile(fileName: "config.") == nil)
        #expect(!DataFile.isDataFile("json"))
        #expect(DataFile.isDataFile("x.json"))
    }

    @Test func allExtensionsAreListed() {
        #expect(DataFile.allExtensions == ["json", "yaml", "yml", "xml"])
    }

    @Test func anXMLFileIsRecognizedAndShownAsABlockOfXML() {
        #expect(DataFile(fileName: "feed/Atom.XML") == .xml)
        #expect(DataFile.xml.formatName == "XML")
        #expect(DataFile.xml.previewMarkdown(for: "<a/>") == "```xml\n<a/>\n```\n")
        #expect(DataFile(fileName: "page.html") == nil)
    }

    @Test func thePreviewIsABlockOfCodeOfTheLanguage() {
        #expect(DataFile.json.previewMarkdown(for: "{\"a\": 1}") == "```json\n{\"a\": 1}\n```\n")
        #expect(DataFile.yaml.previewMarkdown(for: "a: 1\n") == "```yaml\na: 1\n```\n")
    }

    @Test func theFenceIsLongerThanTheBackticksInTheSource() {
        let preview = DataFile.yaml.previewMarkdown(for: "text: |\n  ```\n  code\n  ```\n")
        #expect(preview.hasPrefix("````yaml\n"))
        #expect(preview.hasSuffix("````\n"))
    }
}
