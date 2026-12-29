import Foundation

extension PreviewExporter {
    /// The widest a picture of the vault goes into the document, in pixels; `nil` leaves the files as they are. A photo
    /// is several times wider than a page can show, and a document of many photos would be hundreds of megabytes.
    public var maxPictureWidth: Int? {
        get { controller.schemeHandler.maxPictureWidth }
        set { controller.schemeHandler.maxPictureWidth = newValue }
    }

    /// Prepares the page, before it shows the note, so that no photo is missing on the paper.
    ///
    /// WebKit decodes a large picture beside the drawing and prints one that is not decoded yet as an empty place, so
    /// every picture is told to decode while it is drawn. A picture that was already drawn on the screen would go into
    /// a PDF as pixels, several times larger than its JPEG: the web view does not draw them, only the paper has them.
    func preparePicturesForPaper() async throws {
        await controller.waitUntilReady()
        _ = try await controller.callJS(
            """
            if (window.note62Paper) return true;
            window.note62Paper = true;
            const style = document.createElement('style');
            style.textContent = '@media screen { #content img { visibility: hidden !important; } }';
            document.head.append(style);
            const prepare = (node) => {
              const pictures = node.matches?.('img') ? [node] : node.querySelectorAll?.('img') ?? [];
              for (const picture of pictures) {
                picture.decoding = 'sync';
                picture.loading = 'eager';
              }
            };
            new MutationObserver((changes) => {
              for (const change of changes) change.addedNodes.forEach(prepare);
            }).observe(document.getElementById('content'), { childList: true, subtree: true });
            return true;
            """)
    }

    /// Waits until every picture of the page has arrived or failed. One that gives no answer in time stops the export:
    /// the document would silently lack it.
    func settlePictures(timeout: TimeInterval = 45) async throws {
        let settled =
            try await controller.callJS(
                """
                const pictures = [...document.querySelectorAll('#content img')];
                const all = Promise.all(pictures.map((picture) => picture.complete || new Promise((done) => {
                  picture.addEventListener('load', done, { once: true });
                  picture.addEventListener('error', done, { once: true });
                })));
                const late = new Promise((done) => setTimeout(() => done(false), limit));
                return await Promise.race([all.then(() => true), late]);
                """, arguments: ["limit": timeout * 1000]) as? Bool
        guard settled == true else { throw PreviewExportError.noContent }
    }
}
