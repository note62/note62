/// The links of the quick actions (docs/10): they only open a screen, so a web page may hold one. The app reads them,
/// the widgets write them.
public enum QuickLink {
    public static let newTask = "\(NoteLink.scheme)://new-task"
    public static let scan = "\(NoteLink.scheme)://scan"
}
