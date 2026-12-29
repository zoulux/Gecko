import Foundation

/// Value-type snapshot Undo / Redo engine for all annotation mutations
/// (adding, moving, resizing, recoloring, editing text, deleting).
public final class AnnotationHistory {
    public private(set) var items: [AnnotationItem] = []
    private var undoStack: [[AnnotationItem]] = []
    private var redoStack: [[AnnotationItem]] = []

    public var onChanged: (() -> Void)?

    public init(initialItems: [AnnotationItem] = []) {
        self.items = initialItems
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public var nextCounterNumber: Int {
        let maxExisting = items
            .filter { $0.tool == .counter }
            .map(\.counterNumber)
            .max() ?? 0
        return maxExisting + 1
    }

    public func replaceAllWithoutUndo(_ newItems: [AnnotationItem]) {
        items = newItems
        undoStack.removeAll()
        redoStack.removeAll()
        onChanged?()
    }

    public func pushUndoSnapshot() {
        undoStack.append(items)
        if undoStack.count > 100 {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
    }

    public func append(_ item: AnnotationItem) {
        pushUndoSnapshot()
        items.append(item)
        onChanged?()
    }

    public func updateItem(id: UUID, transform: (inout AnnotationItem) -> Void, recordUndo: Bool = false) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        if recordUndo {
            pushUndoSnapshot()
        }
        transform(&items[idx])
        onChanged?()
    }

    public func removeItem(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        pushUndoSnapshot()
        items.remove(at: idx)
        onChanged?()
    }

    @discardableResult
    public func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(items)
        items = previous
        onChanged?()
        return true
    }

    @discardableResult
    public func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(items)
        items = next
        onChanged?()
        return true
    }
}
