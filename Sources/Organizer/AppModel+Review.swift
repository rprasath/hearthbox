import Foundation
import OrganizerCore

/// Safety & Setup > Review: files Hearthbox parked instead of deleting them.
extension AppModel {
    /// Lists what is parked in every Review folder (off the main thread).
    func loadReview() {
        let roots = config.reviewRoots, index = self.index
        Task.detached(priority: .userInitiated) {
            let items = ReviewShelf.items(roots: roots, index: index)
            await MainActor.run { self.reviewItems = items; self.reviewLoaded = true }
        }
    }

    /// Puts items back where they were, after the plan preview. It is one batch: Undo parks them again.
    func restoreFromReview(_ items: [ReviewItem]) {
        let moves = ReviewShelf.restoreMoves(items)
        let unknown = items.count - moves.count
        guard !moves.isEmpty else {
            lastMessage = "Hearthbox doesn't know where \(unknown == 1 ? "this file was" : "these files were"): use Show in Finder to move them yourself."
            return
        }
        applyMoves(moves, title: "Restore from Review",
                   label: "Restored \(moves.count) \(moves.count == 1 ? "file" : "files") from Review") { [weak self] in
            self?.loadReview()
            self?.scanAll()  // so they are back in the library straight away
        }
    }

    /// Moves items to the Trash. The view asks first; Finder's Put Back brings them back.
    func trashFromReview(_ items: [ReviewItem]) {
        let failed = ReviewShelf.trash(items, index: index)
        let n = items.count - failed.count
        lastMessage = "Moved \(n) \(n == 1 ? "file" : "files") to the Trash. Use Put Back in the Trash to bring one back."
            + (failed.isEmpty ? "" : " \(failed.count) could not be moved.")
        loadReview()
        reloadFromIndex()
    }

    /// At launch, when the user turned it on: items parked over 30 days go to the Trash.
    func autoTrashOldReviewItems() {
        guard config.autoTrashReview else { return }
        let roots = config.reviewRoots, index = self.index
        Task.detached(priority: .utility) {
            let old = ReviewShelf.expired(ReviewShelf.items(roots: roots, index: index))
            guard !old.isEmpty else { return }
            let failed = ReviewShelf.trash(old, index: index)
            await MainActor.run {
                let n = old.count - failed.count
                if n > 0 { self.lastMessage = "Moved \(n) files parked in Review for over 30 days to the Trash." }
            }
        }
    }
}
