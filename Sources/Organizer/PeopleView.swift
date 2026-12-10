import AppKit
import OrganizerCore
import SwiftUI

/// Faces found in photos, grouped by person (Apple's on-device face grouping, macOS 27+).
struct PeopleView: View {
    @EnvironmentObject var model: AppModel
    @State private var open: FaceGroup?

    private let columns = [GridItem(.adaptive(minimum: 140, maximum: 180), spacing: 16)]

    var body: some View {
        Group {
            if model.faceEngine == nil {
                ContentUnavailableView {
                    Label("People needs macOS 27", systemImage: "person.crop.square")
                } description: {
                    Text("Finding and grouping faces uses Apple's on-device Media Intelligence, which comes with macOS 27. Everything else in Hearthbox works on this Mac.")
                }
            } else if model.faceGroups.isEmpty {
                ContentUnavailableView {
                    Label("No people yet", systemImage: "person.crop.square")
                } description: {
                    Text(model.queue.pendingFaces > 0
                         ? "Hearthbox is looking for faces in the background (\(model.queue.pendingFaces.formatted()) photos to go). Groups appear here when it has seen enough photos."
                         : "Faces are found after photos are fingerprinted. Everything happens on this Mac.")
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(model.faceGroups) { g in
                            Button { open = g } label: { card(g) }.buttonStyle(.plain)
                        }
                    }
                    .padding(20)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("People")
        .navigationSubtitle(subtitle)
        .toolbar {
            Button("Tag Photos in Finder…") { model.tagPhotosWithPeople() }
                .help("Add each named person as a Finder tag on their photos. You see the plan first, and Undo removes the tags.")
                .disabled(model.peopleByPhoto.isEmpty)
        }
        .sheet(item: $open) { g in
            FaceGroupDetail(group: g).environmentObject(model).frame(minWidth: 640, minHeight: 520)
        }
    }

    private var subtitle: String {
        let named = model.faceGroups.filter { $0.personID != nil }.count
        return "\(model.faceGroups.count) groups · \(named) named"
    }

    private func card(_ g: FaceGroup) -> some View {
        VStack(spacing: 8) {
            FaceThumb(face: g.faces.first).frame(width: 120, height: 120).clipShape(Circle())
            Text(g.personID.flatMap { model.personNames[$0] } ?? "Unnamed").font(.headline)
                .foregroundStyle(g.personID == nil ? .secondary : .primary)
            Text("\(g.photoPaths.count) photos").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// Name a group, link it to a family member, merge it, or remove faces that are not this person.
struct FaceGroupDetail: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let group: FaceGroup
    @State private var name = ""

    private var current: FaceGroup { model.faceGroups.first { $0.id == group.id } ?? group }
    private var others: [FaceGroup] { model.faceGroups.filter { $0.id != group.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                FaceThumb(face: current.faces.first).frame(width: 64, height: 64).clipShape(Circle())
                VStack(alignment: .leading) {
                    Text(current.personID.flatMap { model.personNames[$0] } ?? "Who is this?").font(.title2.bold())
                    Text("\(current.photoPaths.count) photos · \(current.faces.count) faces").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            HStack {
                TextField("Name", text: $name, prompt: Text("Type a name"))
                    .onSubmit { model.name(current, as: name) }
                Button("Save name") { model.name(current, as: name) }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                Menu("Family member") {
                    ForEach(model.profiles) { p in Button(p.name) { model.name(current, as: p.name, existing: p) } }
                }
                .fixedSize()
                Menu("Merge with") {
                    ForEach(others) { o in
                        Button("\(o.personID.flatMap { model.personNames[$0] } ?? "Unnamed group") (\(o.photoPaths.count) photos)") {
                            model.merge(o, into: current)
                        }
                    }
                }
                .fixedSize()
                .disabled(others.isEmpty)
                if current.personID != nil { Button("Forget name") { model.forgetName(current) } }
                Toggle("Family", isOn: Binding(get: { model.familyMarks.isFamily(current) }, set: { model.setFamily($0, group: current) }))
                    .toggleStyle(.checkbox)
                    .help("Photos with family are never offered on Free up space. Named people count as family unless you untick this.")
            }
            Text("Click ✕ on a face that is not this person. Names and corrections are kept when faces are regrouped.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                    ForEach(current.faces, id: \.faceID) { f in
                        ZStack(alignment: .topTrailing) {
                            FaceThumb(face: f).frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 8))
                                .help((f.path as NSString).lastPathComponent)
                            Button { model.removeFace(f) } label: { Image(systemName: "xmark.circle.fill").font(.title3) }
                                .buttonStyle(.plain).foregroundStyle(.white, .black.opacity(0.6)).padding(4)
                                .accessibilityLabel("Not this person")
                        }
                    }
                }
            }
        }
        .padding(20)
        .onAppear { name = current.personID.flatMap { model.personNames[$0] } ?? "" }
    }
}

/// A cropped face, decoded off the main thread.
struct FaceThumb: View {
    let face: DetectedFace?
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color(nsColor: .quaternaryLabelColor))
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
            else { Image(systemName: "person.fill").font(.largeTitle).foregroundStyle(.secondary) }
        }
        .task(id: face?.faceID) {
            guard let face else { return }
            image = await Task.detached(priority: .userInitiated) {
                FaceEngines.faceThumbnail(face).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            }.value
        }
    }
}
