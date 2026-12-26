import BelfryCore
import SwiftUI

// Personal to-dos (CH-102, encrypted.md §30; boards todos/my-todos-justme, branding/wide-notes-justme):
// in Notes to myself a personal to-do is a card at its time, never a bubble: the ring (done /
// undone, as anywhere), the title, "Just me · To-do", its comments under it.

struct PersonalTodoCard: View {
    @EnvironmentObject var model: AppModel
    let t: TodoTask

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 4) {
                TodoTick(t: t, group: PersonalTodos.place, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(MarkdownText.plainLinks(t.title, model)).font(.body).strikethrough(t.done)
                        .foregroundStyle(t.done ? .secondary : .primary)
                    HStack(spacing: 4) {
                        Text(PersonalTodos.label + " · To-do")
                        if t.pending { SendMarkGlyph(mark: .clock) }
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            ForEach(Array(t.comments.enumerated()), id: \.offset) { _, c in
                Text(model.derive.shownWords(c.text)).font(.subheadline).foregroundStyle(.secondary)
                    .padding(.leading, 44)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 6).padding(.trailing, 12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("personal-todo-card")
    }
}
