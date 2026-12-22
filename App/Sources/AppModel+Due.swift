import BelfryCore
import Foundation

// A to-do's edits (one shape, docs/one-shape.md §3; CH-106, Xavier 2026-12-17: "everyone should be
// able to edit a todo since there is an activity log of all changes anyway"): a kind 1010 by anyone
// who may do the to-do, which carries the text and every tag as they stand and the new title,
// ["due", unix seconds] (none clears it) or description. Each one is a line in the to-do's feed.

extension AppModel {
    /// Who may do a to-do may edit it: anyone who writes in its place.
    func mayEditTodo(in group: String) -> Bool { !locked(group) && !guestReading }

    func setTodoDue(_ t: TodoTask, in group: String, due: Int?) {
        guard mayEditTodo(in: group), let e = derive.todoEvent(t.id), let text = derive.todoCurrentContent(t.id) else { return }
        engine?.enqueue(Actions.setTaskDue(e, title: text, due: due, current: derive.todoCurrentTags(t.id)))
    }

    /// The title (≤ 300, never empty) and the description (Markdown, ≤ 2000; empty removes it) in
    /// one new version. The due date and the files stay. Nothing is sent when nothing changed.
    func editTodo(_ t: TodoTask, in group: String, title: String, description: String) {
        guard mayEditTodo(in: group), let e = derive.todoEvent(t.id), let text = derive.todoCurrentContent(t.id) else { return }
        let name = title.jsTrim().sliceUnits(300)
        let about = description.jsTrim().sliceUnits(TodoDue.descriptionLimit)
        guard !name.isEmpty, name != t.title || about != (t.about ?? "") else { return }
        let content = name == t.title ? text : Actions.todoContent(title: name, media: t.media)
        engine?.enqueue(Actions.editTask(e, current: derive.todoCurrentTags(t.id), title: content, due: t.due, description: about))
    }
}
