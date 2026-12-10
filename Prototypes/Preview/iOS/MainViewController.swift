import UIKit
import WebKit

/// Plain text editor and WKWebView preview, side by side on wide screens (iPad) and stacked on iPhone.
@MainActor
final class MainViewController: UIViewController, UITextViewDelegate, PreviewControllerDelegate {
    let preview: PreviewController
    let textView = UITextView()
    let noteButton = UIButton(type: .system)
    private let stack = UIStackView()
    private var currentNote = "Uvod.md"
    private var lineStarts: [Int] = [0]
    private let args: [String]
    private var tests: PreviewTests?

    init(arguments: [String]) {
        args = arguments
        let res = Bundle.main.resourceURL!
        preview = PreviewController(appRoot: res.appendingPathComponent("dist"), vaultRoot: res.appendingPathComponent("SampleVault"))
        preview.schemeHandler.allowRemoteImages = arguments.contains("--remote-images")
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        preview.delegate = self

        textView.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.delegate = self
        textView.alwaysBounceVertical = true

        noteButton.setTitle(NSLocalizedString("toolbar.openNote", comment: "Note picker"), for: .normal)
        noteButton.showsMenuAsPrimaryAction = true
        noteButton.menu = UIMenu(children: preview.index.notes.map { n in
            UIAction(title: n) { [weak self] _ in self?.open(note: n) }
        })
        noteButton.contentHorizontalAlignment = .leading

        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.addArrangedSubview(textView)
        stack.addArrangedSubview(preview.webView)

        let column = UIStackView(arrangedSubviews: [noteButton, stack])
        column.axis = .vertical
        column.spacing = 4
        column.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            column.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            column.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
        ])

        if let i = args.firstIndex(of: "--note"), i + 1 < args.count { currentNote = args[i + 1] }
        setText(preview.index.text(of: currentNote) ?? "")
        preview.load()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if args.contains("--selftest") || args.contains("--bench") {
            let t = PreviewTests(preview: preview)
            tests = t
            Task { @MainActor in
                if args.contains("--selftest") { exit(Int32(await t.runSelfTest())) }
                await t.runBenchmark()
                exit(0)
            }
        } else if args.contains("--screenshot") {
            Task { @MainActor in
                await preview.waitUntilReady()
                _ = try? await preview.update(text: textView.text, notePath: currentNote)
                await preview.whenDiagramsIdle()
                try? await Task.sleep(nanoseconds: 800_000_000)
                if let i = args.firstIndex(of: "--scroll-line"), i + 1 < args.count, let n = Double(args[i + 1]) {
                    preview.scroll(toLine: n)
                }
                print("SCREENSHOT READY")
                fflush(stdout)
            }
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        stack.axis = size.width > 700 ? .horizontal : .vertical
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        stack.axis = view.bounds.width > 700 ? .horizontal : .vertical
    }

    // MARK: text <-> preview

    private func open(note: String) {
        currentNote = note
        setText(preview.index.text(of: note) ?? "")
        textView.setContentOffset(.zero, animated: false)
    }

    private func setText(_ s: String) {
        textView.text = s
        rebuildLineStarts()
        preview.scheduleUpdate(text: s, notePath: currentNote)
    }

    private func rebuildLineStarts() {
        let ns = (textView.text ?? "") as NSString
        var starts = [0]
        var i = 0
        while i < ns.length {
            let r = ns.lineRange(for: NSRange(location: i, length: 0))
            i = NSMaxRange(r)
            if i < ns.length || ns.character(at: ns.length - 1) == 10 { starts.append(i) }
        }
        lineStarts = starts
    }

    func textViewDidChange(_ textView: UITextView) {
        rebuildLineStarts()
        preview.scheduleUpdate(text: textView.text, notePath: currentNote)
    }

    // MARK: scroll sync (editor -> preview)

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === textView, preview.isReady else { return }
        let p = CGPoint(x: textView.textContainerInset.left + 4, y: textView.contentOffset.y + textView.textContainerInset.top + 2)
        guard let pos = textView.closestPosition(to: p) else { return }
        let idx = textView.offset(from: textView.beginningOfDocument, to: pos)
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= idx { lo = mid } else { hi = mid - 1 }
        }
        preview.scroll(toLine: Double(lo))
    }

    // MARK: PreviewControllerDelegate

    func preview(_ preview: PreviewController, toggleTaskAtLine line: Int) {
        guard let edit = TaskEditing.toggle(in: textView.text, line: line, today: TaskEditing.todayString()) else { return }
        let saved = textView.selectedRange
        (textView.textStorage).replaceCharacters(in: edit.range, with: edit.replacement)
        textView.selectedRange = saved
        textViewDidChange(textView)
    }

    func preview(_ preview: PreviewController, openNote path: String?, target: String, fragment: String) {
        guard let path, preview.index.notes.contains(path) else { return }
        open(note: path)
    }

    func preview(_ preview: PreviewController, openURL url: URL) { UIApplication.shared.open(url) }

    func preview(_ preview: PreviewController, editLine line: Int) {
        guard line >= 0, line < lineStarts.count else { return } // the number comes from the page
        let start = lineStarts[line]
        textView.selectedRange = NSRange(location: start, length: 0)
        textView.scrollRangeToVisible(NSRange(location: start, length: 0))
        textView.becomeFirstResponder()
    }
}
