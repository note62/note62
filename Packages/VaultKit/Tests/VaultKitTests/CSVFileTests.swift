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

    @Test func instructionsStartOnlyWhenTheFirstLineIsTable() {
        let text =
            "# table decimal: ,\n# -\n#date\n# money(CZK), sum, sort 1:desc\nName;Date;Price\nScrew;2026-12-01;1234,5\n"
        let found = CSVFile.instructions(of: text)
        #expect(found?.decimalComma == true)
        #expect(found?.lines == ["-", "date", "money(CZK), sum, sort 1:desc"])
        #expect(found?.lineCount == 4)
        #expect(found?.rest == "Name;Date;Price\nScrew;2026-12-01;1234,5\n")
        #expect(CSVFile.instructions(of: "# table\nA,B\n")?.decimalComma == false)
        #expect(CSVFile.instructions(of: "# Table\n# -\nA,B\n")?.lines == ["-"])
        #expect(CSVFile.instructions(of: "#,Name\n1,a\n") == nil)
        #expect(CSVFile.instructions(of: "# TABLE DECIMAL: ,\nA,B\n")?.decimalComma == true)
        #expect(CSVFile.instructions(of: "# table name,Price\nWidget,25\n") == nil)
        #expect(CSVFile.parse("# table name,Price\nWidget,25\n") == [["# table name", "Price"], ["Widget", "25"]])
        #expect(CSVFile.instructions(of: "# tables\nA,B\n") == nil)
        #expect(CSVFile.instructions(of: "A,B\n# table\n") == nil)
        #expect(CSVFile.instructions(of: "\u{FEFF}# table\n# -\nA,B\n")?.lineCount == 2)
    }

    @Test func instructionLinesAreNotRecordsAndKeepTheLineNumbers() {
        let text = "# table\n# date\nName;Date\n#x;2026-01-01\n"
        #expect(CSVFile.parse(text) == [["Name", "Date"], ["#x", "2026-01-01"]])
        #expect(CSVFile.recordLines(of: text) == [2, 3])
        // The delimiter comes from the header, not from an instruction line.
        #expect(CSVFile.parse("# table\n# money(CZK), sum\nA;B\n1;2\n") == [["A", "B"], ["1", "2"]])
        // A data row that starts with # is no instruction when the file does not start with `# table`.
        #expect(CSVFile.parse("#,Name\n#1,a\n") == [["#", "Name"], ["#1", "a"]])
    }

    @Test func thePreviewHasTheInstructionsAsTheCommentOfANote() {
        let markdown = CSVFile.previewMarkdown(for: "# table decimal: ,\n# -\n# money(CZK), sum\nName;Price\nA;1,5\n")
        #expect(
            markdown
                == "<!-- table decimal: ,\n-\nmoney(CZK), sum\n-->\n| Name | Price |\n| --- | --- |\n| A | 1\\,5 |\n")
        #expect(CSVFile.previewMarkdown(for: "# table\nA,B\n").hasPrefix("<!-- table\n\n-->\n| A | B |"))
        // A line cannot close the comment early.
        #expect(!CSVFile.previewMarkdown(for: "# table\n# a --> b\nA\n").contains("a -->"))
        #expect(CSVFile.previewMarkdown(for: "# table\n# date\n").isEmpty)
    }

    @Test func aPreviewLineMapsBackPastTheInstructions() {
        let text = "# table\n# date\nName,Note\na,b\nc,d\n"
        let prefix = 3  // comment: header, one line, `-->`
        let mapped = (0...3).map { CSVFile.sourceLine(ofPreviewLine: prefix + $0, in: text) }
        #expect(mapped == [2, 2, 3, 4])
    }
}
