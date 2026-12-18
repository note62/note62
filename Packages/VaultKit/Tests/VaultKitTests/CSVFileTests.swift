import Testing

@testable import VaultKit

/// The CSV file of the vault (docs/22): RFC 4180, the delimiter from the first record, the table of the preview.
@Suite struct CSVFileTests {
    @Test func theExtensionDecidesInAnyCase() {
        #expect(CSVFile.isCSV("data/prodeje.csv"))
        #expect(CSVFile.isCSV("PRODEJE.CSV"))
        #expect(!CSVFile.isCSV(".csv"))
        #expect(!CSVFile.isCSV("a.csv.n62lock"))
        #expect(!CSVFile.isCSV("a.tsv"))
        #expect(!CSVFile.isCSV("csv"))
    }

    @Test func parsesPlainRecordsWithAndWithoutTheFinalLineBreak() {
        let expected = [["a", "b"], ["1", "2"]]
        #expect(CSVFile.parse("a,b\n1,2") == expected)
        #expect(CSVFile.parse("a,b\n1,2\n") == expected)
        #expect(CSVFile.parse("a,b\r\n1,2\r\n") == expected)
        #expect(CSVFile.parse("a,b\r1,2\r") == expected)
        #expect(CSVFile.parse("").isEmpty)
        #expect(CSVFile.parse("\n\n").isEmpty)
    }

    @Test func quotesHoldDelimitersQuotesAndLineBreaks() {
        let records = CSVFile.parse("a,b\n\"x, y\",\"he said \"\"hi\"\"\"\n\"two\nlines\",z\n")
        #expect(records == [["a", "b"], ["x, y", "he said \"hi\""], ["two\nlines", "z"]])
        #expect(CSVFile.parse("a,b\n\"\",x") == [["a", "b"], ["", "x"]])
        // a quote inside an unquoted value is just a character
        #expect(CSVFile.parse("a\n5\" pipe") == [["a"], ["5\" pipe"]])
    }

    @Test func skipsTheByteOrderMarkAndEmptyLines() {
        #expect(CSVFile.parse("\u{FEFF}a,b\n\n1,2\n") == [["a", "b"], ["1", "2"]])
    }

    @Test func recognizesTheDelimiterFromTheFirstRecordOutsideQuotes() {
        #expect(CSVFile.delimiter(of: "a;b;c\n1,2,3") == ";")
        #expect(CSVFile.delimiter(of: "a\tb\n1,2") == "\t")
        #expect(CSVFile.delimiter(of: "\"a,b,c\";d\n") == ";")
        #expect(CSVFile.delimiter(of: "single\n1;2") == ",")
        #expect(CSVFile.parse("Název;Cena\nŠroub;1,5") == [["Název", "Cena"], ["Šroub", "1,5"]])
    }

    @Test func emptyLinesBeforeTheHeaderDoNotHideTheDelimiter() {
        #expect(CSVFile.delimiter(of: "\n\nName;Price\nScrew;1,5\n") == ";")
        #expect(CSVFile.parse("\nName;Price\nScrew;1,5\n") == [["Name", "Price"], ["Screw", "1,5"]])
    }

    @Test func aTableLineMapsBackToTheLineOfItsRecord() {
        // lines: 0 empty, 1 header, 2 row, 3-4 row with a line break in quotes, 5 empty, 6 row
        let text = "\nName,Note\na,b\n\"c\",\"x\ny\"\n\nd,e\n"
        #expect(CSVFile.recordLines(of: text) == [1, 2, 3, 6])
        #expect(CSVFile.recordLines(of: text.replacingOccurrences(of: "\n", with: "\r\n")) == [1, 2, 3, 6])
        let mapped = (0...5).map { CSVFile.sourceLine(ofPreviewLine: $0, in: text) }
        #expect(mapped == [1, 1, 2, 3, 6, 6])
        #expect(CSVFile.sourceLine(ofPreviewLine: 3, in: "") == 3)
    }

    @Test func shortRecordsArePaddedAndLongOnesTrimmed() {
        #expect(CSVFile.parse("a,b,c\n1\n1,2,3,4") == [["a", "b", "c"], ["1", "", ""], ["1", "2", "3"]])
    }

    @Test func aTrailingDelimiterMakesAnEmptyValue() {
        #expect(CSVFile.parse("a,b\n1,") == [["a", "b"], ["1", ""]])
    }

    @Test func theTableHasTheHeaderAndTextCells() {
        let markdown = CSVFile.previewMarkdown(for: "Name,Note\nA|B,*bold* [x](y)\nline,\"1\n2\"\n")
        #expect(
            markdown
                == "| Name | Note |\n| --- | --- |\n| A\\|B | \\*bold\\* \\[x\\]\\(y\\) |\n| line | 1<br>2 |\n")
        #expect(CSVFile.previewMarkdown(for: "").isEmpty)
        #expect(CSVFile.previewMarkdown(for: "only,header\n") == "| only | header |\n| --- | --- |\n")
    }
}
