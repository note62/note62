#if canImport(AppKit)
import IconKit
import IconKitUI
import SwiftUI
import TasksKit
import ThemeKit

/// The bar of the search in a note (⌘F), above the text: the query with its options and the count, the arrows,
/// and a second row with the replacement. All the logic is in `EditorFind`; the buttons are `AppButtonStyle`.
public struct FindBar: View {
    @Bindable private var find: EditorFind
    private let palette: DatePanelPalette
    @FocusState private var focus: Field?

    private enum Field { case query, replacement }

    public init(find: EditorFind, palette: DatePanelPalette) {
        self.find = find
        self.palette = palette
    }

    public var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                if find.canReplace { replaceToggle }
                input("find.placeholder", $find.query, .query, bad: find.isInvalid)
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.shift) else { return .ignored }
                        find.previous()
                        return .handled
                    }
                    .onSubmit { find.next() }
                Text(status)
                    .font(.system(size: 11.5))
                    .foregroundStyle(find.isInvalid ? palette.danger : palette.muted)
                    .lineLimit(1)
                options
                icon("find.previous", .chevronUp) { find.previous() }
                icon("find.next", .chevronDown) { find.next() }
                icon("find.close", .close) { find.close() }
            }
            if find.showsReplace && find.canReplace {
                HStack(spacing: 6) {
                    input("find.replacePlaceholder", $find.replacement, .replacement, bad: false)
                        .onSubmit { find.replaceCurrent() }
                    Button {
                        find.replaceCurrent()
                    } label: {
                        Text("find.replace", bundle: .module)
                    }
                    .buttonStyle(style(.secondary))
                    .disabled(find.current == nil)
                    Button {
                        find.replaceAll()
                    } label: {
                        Text("find.replaceAll", bundle: .module)
                    }
                    .buttonStyle(style(.secondary))
                    .disabled(find.matches.isEmpty)
                }
                .padding(.leading, 30)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.background)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.border).frame(height: 1) }
        .onExitCommand { find.close() }
        .onAppear { focus = .query }
        .onChange(of: find.focusRequest) { focus = .query }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("find.label", bundle: .module))
    }

    // MARK: Parts

    private var options: some View {
        HStack(spacing: 4) {
            toggle("Aa", "find.caseSensitive", isOn: $find.options.caseSensitive)
            // The web view of the preview searches by case only.
            if find.target == .editor {
                toggle("ab", "find.wholeWord", isOn: $find.options.wholeWord)
                toggle(".*", "find.regex", isOn: $find.options.regex)
            }
        }
    }

    private var replaceToggle: some View {
        Button {
            find.showsReplace.toggle()
        } label: {
            AppIconView(find.showsReplace ? .chevronDown : .chevronRight)
                .frame(width: 10)
        }
        .buttonStyle(style(.text))
        .help(Text("find.toggleReplace", bundle: .module))
        .accessibilityLabel(Text("find.toggleReplace", bundle: .module))
    }

    private func input(_ prompt: LocalizedStringKey, _ text: Binding<String>, _ id: Field, bad: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppButtonStyle.radius, style: .continuous)
        return TextField(text: text, prompt: Text(prompt, bundle: .module)) { EmptyView() }
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(palette.text)
            .focused($focus, equals: id)
            .padding(.horizontal, 8)
            .frame(height: AppButtonStyle.height)
            .background(shape.fill(palette.field))
            .overlay(shape.strokeBorder(bad ? palette.danger : palette.border))
    }

    private func toggle(_ title: String, _ help: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title).font(.system(size: 12, design: .monospaced))
        }
        .buttonStyle(style(isOn.wrappedValue ? .selected : .secondary))
        .help(Text(help, bundle: .module))
        .accessibilityLabel(Text(help, bundle: .module))
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }

    private func icon(_ title: LocalizedStringKey, _ symbol: AppIcon, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { AppIconView(symbol) }
            .buttonStyle(style(.secondary))
            .help(Text(title, bundle: .module))
            .accessibilityLabel(Text(title, bundle: .module))
    }

    private func style(_ kind: AppButtonStyle.Kind) -> AppButtonStyle {
        AppButtonStyle(kind, colors: palette.buttons)
    }

    /// The count, or why there is none.
    private var status: String {
        if find.target == .preview {
            return find.previewFound == false ? String(localized: "find.none", bundle: .module) : ""
        }
        if find.isInvalid { return String(localized: "find.invalid", bundle: .module) }
        if find.query.isEmpty { return "" }
        if find.matches.isEmpty { return String(localized: "find.none", bundle: .module) }
        if let current = find.current {
            return String(
                format: String(localized: "find.position", bundle: .module),
                CountText.number(current + 1), CountText.number(find.matches.count))
        }
        return String(
            format: String(localized: "find.total", bundle: .module), CountText.number(find.matches.count))
    }
}
#endif
