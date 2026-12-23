import Foundation

/// The hosts' questions for an event and a participant's answers (the server's
/// docs/event-applications.md §11; the web's src/core/forms.ts, vectors/forms.json): a kind 30168
/// per event (d = the event's id, the newest by a current host) and kind 1069 answers, which only
/// travel inside the participant's encrypted thread. Reading only: iPhone does not write either yet.
///
/// Never log an answer's text.
public enum Forms {
    public static let form = 30168, answers = 1069
    /// The ticket's own question, answered under this field id.
    public static let prompt = "prompt"
    static let fieldId = Rx("^[a-z0-9]{4,8}$")
    static let maxFields = 50, maxLabel = 500, maxOptions = 50

    public enum Render: String, Sendable { case shortText, paragraph, radioButton, checkboxes }
    public struct Option: Equatable, Sendable { public let id: String, label: String }
    public struct Field: Equatable, Sendable, Identifiable {
        public let id: String
        public let render: Render
        public let label: String
        public let options: [Option]
        public let required: Bool
        /// The tickets this question is for; nil = everyone. Read, not applied yet (EV-91).
        public let tickets: [String]?
    }
    public struct Form: Equatable, Sendable {
        public let id: String, author: String, d: String, coord: String
        public let at: Int
        public let fields: [Field]
    }
    public struct Answers: Equatable, Sendable {
        public let id: String
        public let at: Int
        public let formVersion: String?
        public let ticket: String?
        public let values: [String: String]
    }

    private static func json(_ s: String) -> Any? {
        guard let d = s.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
    }
    private static func isTrue(_ v: Any?) -> Bool {
        guard let n = v as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID() && n.boolValue
    }
    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// One ["field", id, type, label, options, settings] tag, or nil when it breaks a rule.
    public static func parseField(_ t: Tag) -> Field? {
        guard t.count >= 6, t[0] == "field" else { return nil }
        let id = t[1], type = t[2], label = t[3]
        let renders: [Render]
        switch type {
        case "text": renders = [.shortText, .paragraph]
        case "option": renders = [.radioButton, .checkboxes]
        default: return nil
        }
        guard fieldId.test(id) || id == prompt, !trimmed(label).isEmpty, label.utf16.count <= maxLabel else { return nil }
        guard let st = json(t[5]) as? [String: Any] else { return nil }
        let render: Render
        if let r = st["renderElement"], !(r is NSNull) {
            guard let s = r as? String, let x = Render(rawValue: s) else { return nil }
            render = x
        } else { render = renders[0] }
        guard renders.contains(render) else { return nil }
        var options = [Option]()
        if type == "option" {
            guard let o = json(t[4]) as? [Any], !o.isEmpty, o.count <= maxOptions else { return nil }
            for x in o {
                guard let a = x as? [Any], a.count >= 2, let oid = a[0] as? String, let ol = a[1] as? String,
                      !oid.isEmpty, !oid.contains(";"), !trimmed(ol).isEmpty else { return nil }
                options.append(Option(id: oid, label: ol))
            }
            guard Set(options.map(\.id)).count == options.count else { return nil }
        }
        var tickets: [String]?
        if let raw = st["tickets"] as? [Any] {
            var seen = Set<String>(), out = [String]()
            for x in raw { if let s = x as? String, !s.isEmpty, seen.insert(s).inserted { out.append(s) } }
            if !out.isEmpty { tickets = out }
        }
        return Field(id: id, render: render, label: trimmed(label), options: options, required: isTrue(st["required"]), tickets: tickets)
    }

    /// Newest first; the same second: the lowest id.
    private static func newer(_ a: NostrEvent, _ b: NostrEvent) -> Bool {
        a.createdAt != b.createdAt ? a.createdAt > b.createdAt : a.id < b.id
    }

    /// The event's form: the newest 30168 with d = the event's id by one of its current hosts.
    /// Fields that break a rule are left out; a repeated field id keeps its first.
    public static func currentForm(_ events: [NostrEvent], eventId: String, hosts: Set<String>) -> Form? {
        let cands = events.filter { $0.kind == form && hosts.contains($0.pubkey) && $0.tags.first(where: { $0.first == "d" }).flatMap({ $0.count > 1 ? $0[1] : nil }) == eventId }
        guard let e = cands.sorted(by: newer).first else { return nil }
        var seen = Set<String>(), fields = [Field]()
        for t in e.tags {
            if fields.count >= maxFields { break }
            if let f = parseField(t), seen.insert(f.id).inserted { fields.append(f) }
        }
        return Form(id: e.id, author: e.pubkey, d: eventId, coord: "\(form):\(e.pubkey):\(eventId)", at: e.createdAt, fields: fields)
    }

    /// Does a tag's value name the event's form: 30168:<any author>:<the event's id> (a host who
    /// republishes the form changes its author, not what earlier answers answer).
    static func namesForm(_ v: String, _ eventId: String) -> Bool {
        v.hasPrefix("\(form):") && v.hasSuffix(":" + eventId) && v.utf16.count == String(form).utf16.count + 66 + eventId.utf16.count
    }

    /// AUTHOR's answers to the event's form: their newest 1069 naming it; it replaces every earlier
    /// one whole (no merging per field).
    public static func currentAnswers(_ rumors: [NostrEvent], author: String, eventId: String) -> Answers? {
        let mine = rumors.filter { r in
            r.kind == answers && r.pubkey == author && r.tags.contains { $0.count > 1 && $0[0] == "a" && namesForm($0[1], eventId) }
        }
        guard let r = mine.sorted(by: newer).first else { return nil }
        var values = [String: String]()
        for t in r.tags where t.count > 2 && t[0] == "response" && values[t[1]] == nil { values[t[1]] = t[2] }
        func first(_ k: String) -> String? { r.tags.first { $0.first == k }.flatMap { $0.count > 1 ? $0[1] : nil } }
        return Answers(id: r.id, at: r.createdAt, formVersion: first("e"), ticket: first("ticket"), values: values)
    }

    /// A stored answer as it counts for a field: nil when it is no answer (blank, an option the
    /// form doesn't have, no box ticked). Option fields give their ids (boxes joined by ";").
    static func valueOf(_ f: Field, _ v: String?) -> String? {
        guard let v else { return nil }
        switch f.render {
        case .checkboxes:
            let picked = Set(v.components(separatedBy: ";"))
            let ids = f.options.map(\.id).filter { picked.contains($0) }
            return ids.isEmpty ? nil : ids.joined(separator: ";")
        case .radioButton:
            return f.options.contains { $0.id == v } ? v : nil
        case .shortText, .paragraph:
            let t = trimmed(v)
            return t.isEmpty ? nil : t
        }
    }

    /// "Hasn't answered N questions": the required fields of the current form with no valid answer
    /// in the newest answers. The ticket scope is not applied yet.
    public static func unanswered(_ form: Form, _ a: Answers?) -> [String] { unanswered(fields: form.fields, a) }
    public static func unanswered(fields: [Field], _ a: Answers?) -> [String] {
        fields.filter { $0.required && valueOf($0, a?.values[$0.id]) == nil }.map(\.id)
    }

    /// What a host reads for one question: the text, or the chosen options' labels; nil = no answer.
    public static func shown(_ f: Field, _ a: Answers?) -> String? {
        guard let v = valueOf(f, a?.values[f.id]) else { return nil }
        switch f.render {
        case .shortText, .paragraph: return v
        case .radioButton, .checkboxes:
            let ids = v.components(separatedBy: ";")
            return f.options.filter { ids.contains($0.id) }.map(\.label).joined(separator: ", ")
        }
    }
}

/// Applying to an event from the phone (Xavier, 23 Dec, through the lead: "No, the web is enough").
/// On a belfry that keeps applications as threads an answer never leaves the old way: a member's
/// 9021 would put it in the event's own group, where every attendee reads it (EV-78 / EV-82), and
/// a guest's is refused (422 private_answers). So a ticket that asks anything opens the event's
/// web page; so does one the app cannot tell about yet.
public enum EventApply {
    public enum Way: Equatable, Sendable {
        /// Today's sheet with its question (a belfry without threads).
        case old
        /// The event's page on the web.
        case web
        /// Nothing is asked: the request goes with no words at all.
        case plain
    }

    /// PROMPT: the ticket's own question. FORM: does the event's form (30168) ask this ticket
    /// anything; nil = not known yet.
    public static func way(threads: Bool, prompt: String, form: Bool?) -> Way {
        guard threads else { return .old }
        if !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .web }
        return form == false ? .plain : .web
    }

    /// Does the form ask this ticket anything (a field for everyone, or for this ticket).
    public static func asks(_ form: Forms.Form?, ticket: String) -> Bool {
        (form?.fields ?? []).contains { $0.tickets == nil || $0.tickets?.contains(ticket) == true }
    }

    /// What may leave as a 9021's words: nothing on a belfry with threads.
    public static func words(_ answer: String, threads: Bool) -> String { threads ? "" : answer }

    /// https://chat.<domain>/events/<link>
    public static func page(chat: String, link: String) -> URL? {
        let base = chat.hasSuffix("/") ? String(chat.dropLast()) : chat
        guard let l = link.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), !l.isEmpty, base.hasPrefix("https://") else { return nil }
        return URL(string: base + "/events/" + l)
    }
}
