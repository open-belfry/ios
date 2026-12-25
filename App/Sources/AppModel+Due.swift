import BelfryCore
import Foundation

// A to-do's edits (one shape, docs/one-shape.md §3; CH-106, Xavier 2026-12-17: "everyone should be
// able to edit a todo since there is an activity log of all changes anyway"): a kind 1010 by anyone
// who may do the to-do, which carries the text and every tag as they stand and the new title,
// ["due", unix seconds] (none clears it) or description. Each one is a line in the to-do's feed.

extension AppModel {
    /// Who may do a to-do may edit it: anyone who writes in its place.
    func mayEditTodo(in group: String) -> Bool { !locked(group) && !guestReading && !readsOnly(group) }

    /// CH-107: its author deletes a to-do with their own step (2101 `delete`); a steward of the
    /// place through the belfry (POST /message-delete, docs/moderation.md: the 2100 and its steps
    /// go, the 9005 follows), shown gone at once.
    func deleteTodo(_ t: TodoTask, in group: String) {
        if t.author == me || PersonalTodos.isPlace(group) || AppModel.convOf(place: group) != nil { todo(t, in: group, "delete"); return }
        guard derive.mayDeleteTodo(t, in: group), let engine else { return }
        let display = Draft(kind: 9005, tags: [["h", group], ["e", t.id]])
        if engine.localOnly { engine.enqueue(display); return }
        _ = engine.enqueueCall(HttpCall(url: config.apiBase + "/message-delete", json: ["channel": group, "id": t.id]), display: display)
    }

    /// "Add a picture or a file" on a to-do (boards todo-column/todo-no-files, todo-add-file): a new
    /// version (1010) of the to-do as it stands; the files go on it as `imeta` when it is sent,
    /// encrypted in a private group, exactly as on a new to-do (the web's wire, chat 6bb87df).
    func addTodoFiles(_ t: TodoTask, in group: String, files: [Attachment]) {
        guard !files.isEmpty, mayEditTodo(in: group), let e = derive.todoEvent(t.id), let text = derive.todoCurrentContent(t.id) else { return }
        engine?.enqueue(Actions.editTask(e, current: derive.todoCurrentTags(t.id), title: text, due: t.due, description: t.about), attachments: files)
    }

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
