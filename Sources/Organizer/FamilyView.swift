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
    @State private var newIDs: [IdentifierKind: String] = [:]

    var body: some View {
        Form {
            Section("Person") {
                TextField("Full name", text: $profile.name, prompt: Text("e.g. Lakshmi Raman"))
                TextField("Nicknames", text: list($profile.aliases), prompt: Text("e.g. Amma, Lakshmi"))
                TextField("Relationship", text: $profile.relationship, prompt: Text("e.g. Mother"))
                Toggle("Date of birth known", isOn: $hasBirthday)
                if hasBirthday {
                    DatePicker("Date of birth", selection: Binding(get: { profile.dateOfBirth ?? Date(timeIntervalSince1970: 0) },
                                                                   set: { profile.dateOfBirth = $0 }), displayedComponents: .date)
                }
                TextField("Employer or school", text: $profile.employerOrSchool)
            }
            Section {
                ForEach(IdentifierKind.allCases, id: \.self) { kind in
                    LabeledContent(kind.label) {
                        HStack {
                            if let last4 = profile.identifiers[kind] {
                                Text("•••• \(last4)").monospaced().foregroundStyle(.secondary)
                                Button("Remove") { profile.identifiers[kind] = nil }.buttonStyle(.link)
                            } else {
                                TextField("", text: Binding(get: { newIDs[kind] ?? "" }, set: { newIDs[kind] = $0 }),
                                          prompt: Text("Type the number; only the last 4 are kept"))
                            }
                        }
                    }
                }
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
                    for (k, v) in newIDs where !FamilyProfile.lastFour(v).isEmpty { p.identifiers[k] = FamilyProfile.lastFour(v) }
                    newIDs = [:]
                    onSave(p)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(profile.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .formStyle(.grouped)
        .onAppear { hasBirthday = profile.dateOfBirth != nil }
        .onChange(of: profile.id) { _, _ in hasBirthday = profile.dateOfBirth != nil; newIDs = [:] }
    }

    /// Edits a list as comma-separated text.
    private func list(_ b: Binding<[String]>) -> Binding<String> {
        Binding(get: { b.wrappedValue.joined(separator: ", ") },
                set: { b.wrappedValue = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } })
    }
}
