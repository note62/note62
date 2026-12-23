import IndexKit

extension VaultSession {
    /// Indexes what changed on the disk and returns when the index has it, without waiting for the watcher. The views
    /// are told as after a run of the watcher, which then finds nothing left to report.
    func bringIndexUpToDate() async {
        await waitForIndex()
        guard let indexer, let index else { return }
        do {
            indexRunDone(.success(try await indexer.sync()), index: index)
        } catch is CancellationError {
        } catch {
            indexRunDone(.failure(error), index: index)
        }
    }
}
