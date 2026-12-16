import Foundation
import Testing

@testable import MarkdownKit

// The written form `[!name]{.red.home}+ Title` (docs/02). The preview has the same rules (Web/test/plugins.test.js).

private func callout(_ marker: String, title: String = "") -> Callout? {
    MarkdownDocument("> \(marker)\(title.isEmpty ? "" : " " + title)\n> body").callouts.first
}

@Test func calloutWithoutAttributesHasTheDefaultColorAndIcon() throws {
    let tip = try #require(callout("[!tip]"))
    #expect(tip.color == "green" && tip.icon == "lightbulb" && !tip.hasAttributes)
    for (type, color, icon) in [
        ("note", "blue", "pencil"), ("info", "blue", "info"), ("success", "green", "circle-check"),
        ("question", "yellow", "circle-help"), ("warning", "orange", "triangle-alert"), ("danger", "red", "zap"),
        ("bug", "red", "bug"), ("example", "purple", "list"), ("quote", "gray", "quote"), ("you", "blue", "user"),
        ("agent", "purple", "bot"),
    ] {
        let found = try #require(callout("[!\(type)]"))
        #expect(found.color == color && found.icon == icon, "\(type)")
    }
    // An alias has the color and the icon of its type.
    let hint = try #require(callout("[!hint]"))
    #expect(hint.canonicalType == "tip" && hint.color == "green" && hint.icon == "lightbulb")
}

@Test func attributesLeaveOnlyTheIconTheyName() throws {
    let empty = try #require(callout("[!tip]{}"))
    #expect(empty.color == "green" && empty.icon == nil && empty.hasAttributes)
    let colorOnly = try #require(callout("[!tip]{.blue}"))
    #expect(colorOnly.color == "blue" && colorOnly.icon == nil)
    let iconOnly = try #require(callout("[!tip]{.home}"))
    #expect(iconOnly.color == "green" && iconOnly.icon == "home")
    let both = try #require(callout("[!tip]{.blue.home}"))
    #expect(both.color == "blue" && both.icon == "home")
}

@Test func orderSpacesAndUnknownClassesDoNotMatter() throws {
    for attributes in ["{.blue.home}", "{.home.blue}", "{.blue .home}", "{ .home  .blue }", "{.blue.home.red.star}"] {
        let found = try #require(callout("[!tip]\(attributes)"))
        #expect(found.color == "blue" && found.icon == "home", "\(attributes)")
    }
    let unknown = try #require(callout("[!note]{.nonsense.red.unknown}"))
    #expect(unknown.color == "red" && unknown.icon == nil)
    // A word without the leading dot is no class.
    let noDot = try #require(callout("[!tip]{red home}"))
    #expect(noDot.color == "green" && noDot.icon == nil)
}

@Test func ownNameIsACalloutWithNoteColorAndNoIcon() throws {
    let own = try #require(callout("[!Trhni si]"))
    #expect(own.type == "Trhni si" && own.canonicalType == "note" && !own.isKnownType)
    #expect(own.color == "blue" && own.icon == nil)
    let diacritics = try #require(callout("[!Něco]{.red.home}"))
    #expect(diacritics.type == "Něco" && diacritics.color == "red" && diacritics.icon == "home")
    // Built-in names do not depend on the case; the name of a custom one is kept as written.
    #expect(callout("[!TIP]")?.canonicalType == "tip" && callout("[!TIP]")?.isKnownType == true)
    #expect(callout("[!MůjTyp]")?.type == "MůjTyp")
}

@Test func partsComeInTheOrderNameAttributesFoldTitle() throws {
    let note = MarkdownDocument("> [!Něco]{.red.home}- Nadpis\n> tělo\n\n> [!tip]{.blue}+\n> tělo")
    try #require(note.callouts.count == 2)
    let first = note.callouts[0]
    #expect(first.fold == .collapsed && first.title == "Nadpis" && first.color == "red" && first.icon == "home")
    let second = note.callouts[1]
    #expect(second.fold == .expanded && second.title.isEmpty && second.color == "blue" && second.icon == nil)
    // Braces behind the fold sign belong to the title.
    let braces = try #require(callout("[!tip]-", title: "{.red}"))
    #expect(braces.color == "green" && braces.title == "{.red}")
}

@Test func markerCoversNameAttributesAndFoldSign() {
    #expect(texts("> [!Něco]{.red.home}- Nadpis\n> tělo", .calloutMarker) == ["[!Něco]{.red.home}-"])
    #expect(texts("> [!tip]{} T\n> tělo", .calloutMarker) == ["[!tip]{}"])
}

@Test func notACalloutWhenTheMarkerIsBroken() {
    for text in [
        "> [!tip]x", "> [!]", "> [! ]", "> [!\u{00A0}]", "> [!\t]", "> [!\u{FEFF}]", "> [!\u{2028}]", "> [!tip]{.red}x",
        "> [!tip]{.red",
        "> [!tip]{.a{b}", "> [!tip",
    ] {
        #expect(MarkdownDocument(text + "\n> body").callouts.isEmpty, "\(text)")
    }
    // `]` ends the name: the rest is not a part of it.
    #expect(MarkdownDocument("> [!a]b] x").callouts.isEmpty)
}

@Test func vocabularyIsConsistent() {
    #expect(Set(CalloutVocabulary.icons).count == CalloutVocabulary.icons.count)
    for (type, style) in CalloutVocabulary.defaults {
        #expect(CalloutVocabulary.colors.contains(style.color), "\(type)")
        #expect(CalloutVocabulary.icons.contains(style.icon), "\(type)")
        #expect(Callout.canonicalTypes.contains(type))
    }
    #expect(Set(CalloutVocabulary.defaults.keys) == Callout.canonicalTypes)
    #expect(Set(CalloutVocabulary.colors).isDisjoint(with: CalloutVocabulary.icons))
}

@Test func trimmingIsTheOneOfTheEcmaScriptString() throws {
    #expect(CalloutVocabulary.trimmed("\u{FEFF} a b\u{00A0}\t") == "a b")
    // U+0085 is no white space for `String.prototype.trim`: the name stays
    #expect(CalloutVocabulary.trimmed("\u{85}") == "\u{85}")
    let own = try #require(callout("[!\u{85}]"))
    #expect(own.type == "\u{85}" && !own.isKnownType)
}

@Test func theBracesOfTheMarkerAreNoInlineTextAndNoComment() {
    // a link and a tag in the braces are nothing (the preview drops the braces)
    let link = MarkdownDocument("> [!tip]{.red [[Secret]]}\n> body")
    #expect(link.links.isEmpty && link.callouts.count == 1)
    let tag = MarkdownDocument("> [!tip]{.red #secret}\n> body")
    #expect(tag.tags.isEmpty && tag.callouts.count == 1)
    // `%%` in the braces opens no comment: the body stays visible text
    let comment = MarkdownDocument("> [!tip]{.red %%}\n> #visible and [[Note]]\n")
    #expect(comment.comments.isEmpty)
    #expect(comment.tags.map(\.name) == ["visible"])
    #expect(comment.links.count == 1)
    #expect(texts("> [!tip]{.red %%}\n> body\n", .comment).isEmpty)
    // the title and the body are scanned as before
    let title = MarkdownDocument("> [!tip]{.red}- See [[Title]] #t\n> body [[Body]]")
    #expect(title.links.count == 2 && title.tags.count == 1)
    // a backtick in the braces pairs with none in the title: the `%%` behind the marker is a comment
    #expect(!texts("> [!tip]{`} %% hidden`\n> - [ ] a\n> %%\n", .comment).isEmpty)
    #expect(texts("> [!tip]{`} %% hidden`\n> - [ ] a\n> %%\n", .taskCheckbox(.open)).isEmpty)
    // a `%%` in the braces of a line that only continues a quote is text, as before
    #expect(!texts("> text\n> [!tip]{.red %%}\n> - [ ] a\n> %%\n", .comment).isEmpty)
    // a comment in the title still works, after the marker
    #expect(texts("> [!tip]{.red} T %%c%% d\n", .comment) == ["%%c%%"])
}
