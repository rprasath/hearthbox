import OrganizerCore
import SwiftUI

/// Family members, used to sort documents by person and to name people in photos.
struct FamilyView: View {
    @EnvironmentObject var model: AppModel
    @State private var selectedID: Int64?
    @State private var draft: FamilyProfile?

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $selectedID) {
                Section("Family") {
                    ForEach(model.profiles) { p in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).font(.headline)
                            if !p.relationship.isEmpty { Text(p.relationship).font(.caption).foregroundStyle(.secondary) }
                        }
                        .tag(p.id)
                    }
                }
            }
            .frame(width: 230)
            Divider()
            Group {
                if let draft = Binding($draft) {
                    HStack(spacing: 0) {
                        ProfileEditor(profile: draft,
                                      onSave: { model.saveProfile($0); self.draft = nil; selectedID = nil },
                                      onDelete: draft.wrappedValue.id == 0 ? nil : { model.deleteProfile($0); self.draft = nil; selectedID = nil },
                                      onCancel: { self.draft = nil; selectedID = nil })
                            .frame(minWidth: 380)
                        if let saved = model.profiles.first(where: { $0.id == draft.wrappedValue.id }) {
                            Divider()
                            PersonDocumentsList(person: saved).frame(width: 340)
                        }
                    }
                } else {
                    ContentUnavailableView {
                        Label("Your family", systemImage: "person.2")
                    } description: {
                        Text("Add the people in your family. Hearthbox uses names, nicknames, dates of birth and the last 4 characters of ID numbers to tell whose document is whose, and lets you name people found in photos. Everything stays on this Mac.")
                    } actions: {
                        Button("Add person") { draft = FamilyProfile(name: "") }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("By Person")
        .navigationSubtitle("\(model.profiles.count) people")
        .toolbar {
            Button { draft = FamilyProfile(name: ""); selectedID = nil } label: { Label("Add person", systemImage: "person.badge.plus") }
        }
        .onChange(of: selectedID) { _, id in
            if let id, let p = model.profiles.first(where: { $0.id == id }) { draft = p }
        }
    }
}

struct ProfileEditor: View {
    @Binding var profile: FamilyProfile
    let onSave: (FamilyProfile) -> Void
    let onDelete: ((FamilyProfile) -> Void)?
    let onCancel: () -> Void
    @State private var hasBirthday = false
    /// Rows not saved yet: a label and the number being typed (only its last 4 are kept on Save).
    @State private var drafts: [Draft] = []

    struct Draft: Identifiable {
        let id = UUID()
        var label: String
        var number = ""
    }

    private var region: String? { Locale.current.region?.identifier }

    var body: some View {
        Form {
            Section("Person") {
                TextField("Full name", text: $profile.name, prompt: Text("e.g. Emily Johnson"))
                TextField("Nicknames", text: list($profile.aliases), prompt: Text("e.g. Mom, Em"))
                TextField("Relationship", text: $profile.relationship, prompt: Text("e.g. Mother"))
                Toggle("Date of birth known", isOn: $hasBirthday)
                if hasBirthday {
                    DatePicker("Date of birth", selection: Binding(get: { profile.dateOfBirth ?? Date(timeIntervalSince1970: 0) },
                                                                   set: { profile.dateOfBirth = $0 }), displayedComponents: .date)
                }
                TextField("Employer or school", text: $profile.employerOrSchool, prompt: Text("e.g. Lincoln Elementary School"))
            }
            Section {
                ForEach($profile.ids) { $pid in
                    HStack {
                        TextField("Label", text: $pid.label).frame(maxWidth: 220)
                        Spacer()
                        Text("•••• \(pid.last4)").monospaced().foregroundStyle(.secondary)
                        Button { profile.ids.removeAll { $0.id == pid.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("Remove")
                    }
                }
                ForEach($drafts) { $d in
                    HStack {
                        TextField("Label", text: $d.label, prompt: Text("e.g. Library card")).frame(maxWidth: 220)
                        TextField("", text: $d.number, prompt: Text("Type the number; only the last 4 are kept"))
                        Button { drafts.removeAll { $0.id == d.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("Remove")
                    }
                }
                Menu("+ Add ID") {
                    ForEach(IDLabels.all(region: region), id: \.self) { label in
                        Button(label) { drafts.append(Draft(label: label)) }
                    }
                    Divider()
                    Button("Custom…") { drafts.append(Draft(label: "")) }
                }
                .fixedSize()
            } header: {
                Text("ID and account numbers")
            } footer: {
                Text("Only the last 4 characters are saved, which is enough to recognize them in documents. They are never sent anywhere, and the AI is never shown them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Contact") {
                TextField("Emails", text: list($profile.emails), prompt: Text("comma separated"))
                TextField("Phone numbers", text: list($profile.phones), prompt: Text("comma separated"))
            }
            HStack {
                if let onDelete { Button("Delete", role: .destructive) { onDelete(profile) } }
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save") {
                    var p = profile
                    if !hasBirthday { p.dateOfBirth = nil }
                    // Empty rows (an untouched default) are not saved.
                    p.ids += drafts.filter { !FamilyProfile.lastFour($0.number).isEmpty }
                        .map { PersonID(label: $0.label.isEmpty ? "ID" : $0.label, number: $0.number) }
                    drafts = []
                    onSave(p)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(profile.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .formStyle(.grouped)
        .onAppear { hasBirthday = profile.dateOfBirth != nil; startDrafts() }
        .onChange(of: profile.id) { _, _ in hasBirthday = profile.dateOfBirth != nil; startDrafts() }
    }

    /// A new person starts with the ID rows common where this Mac is set up; all editable.
    private func startDrafts() {
        drafts = profile.id == 0 && profile.ids.isEmpty ? IDLabels.defaults(region: region).map { Draft(label: $0) } : []
    }

    /// Edits a list as comma-separated text.
    private func list(_ b: Binding<[String]>) -> Binding<String> {
        Binding(get: { b.wrappedValue.joined(separator: ", ") },
                set: { b.wrappedValue = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } })
    }
}
