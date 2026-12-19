/// The embedding model and the text reader of the system, where there are any. Hosts that cannot have them (the
/// Linux `note62d`) get nil, and the search stays full text.
public enum SystemServices {
    /// ``SystemTextEmbedder``, or nil when the platform has no such model or its assets are not on the device.
    public static func makeEmbedder() -> (any TextEmbedder)? {
        #if canImport(NaturalLanguage)
        return SystemTextEmbedder()
        #else
        return nil
        #endif
    }

    /// ``SystemAttachmentTextExtractor``, or nil without Vision and PDFKit.
    public static func makeAttachmentExtractor() -> (any AttachmentTextExtractor)? {
        #if canImport(Vision) && canImport(PDFKit) && canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreText)
        return SystemAttachmentTextExtractor()
        #else
        return nil
        #endif
    }
}
