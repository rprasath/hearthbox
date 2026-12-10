import AppKit
import OrganizerCore
import SwiftUI

/// Free up space (mockup 10): photos without family, screenshots and utility photos, large videos.
/// Untick to keep; the rest move to Review after the preview, and can be undone.
struct FreeUpSpaceView: View {
    @EnvironmentObject var model: AppModel
    @State private var kind: FreeUpKind = .withoutFamily
    @State private var groups: [FreeUpGroup] = []
    @State private var unticked: Set<String> = []
    @State private var showPeople = false

    private var current: FreeUpGroup? { groups.first { $0.kind == kind } }
    private var total: Int64 { groups.reduce(0) { $0 + $1.bytes } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)) could be freed. Everything goes to Review first, so you can undo.")
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).padding(.top, 14)
            HStack(spacing: 12) {
                ForEach(groups, id: \.kind) { g in
                    Button { kind = g.kind } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(ByteCountFormatter.string(fromByteCount: g.bytes, countStyle: .file)) · \(g.files.count.formatted())")
                                .font(.title3.bold())
                            Text(g.kind.title).font(.headline)
                            Text(g.kind.explanation).font(.callout).foregroundStyle(.secondary)
                                .lineLimit(3, reservesSpace: true)
                        }
                        .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 10).fill(kind == g.kind ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(kind == g.kind ? Color.accentColor : .clear, lineWidth: 2))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(kind == g.kind ? .isSelected : [])
                }
            }
            .padding(20)
            Divider()
            if let g = current {
                HStack {
                    VStack(alignment: .leading) {
                        Text(g.kind.title).font(.title3.bold())
                        Text(detailText(g.kind)).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if g.kind == .withoutFamily {
                        Button("Mark more people as family") { showPeople = true }
                    }
                    Button(allTicked(g) ? "Untick All" : "Tick All") {
                        if allTicked(g) { unticked.formUnion(g.files.map(\.path)) } else { unticked.subtract(g.files.map(\.path)) }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 10)
                if g.files.isEmpty {
                    ContentUnavailableView("Nothing to free here", systemImage: "checkmark.circle", description: Text(emptyText(g.kind)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                            ForEach(g.files, id: \.path) { f in tile(f, kind: g.kind) }
                        }
                        .padding(.horizontal, 20).padding(.bottom, 12)
                    }
                }
                Divider()
                footer(g)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Free up space")
        .onAppear(perform: reload)
        .onChange(of: model.familyMarks.people) { _, _ in reload() }
        .onChange(of: model.familyMarks.faces) { _, _ in reload() }
        .onChange(of: model.photos.count) { _, _ in reload() }
        .sheet(isPresented: $showPeople) { MarkFamilySheet(photos: current?.files ?? []).environmentObject(model) }
    }

    private func reload() { groups = model.freeUpGroups() }

    private func allTicked(_ g: FreeUpGroup) -> Bool { g.files.allSatisfy { !unticked.contains($0.path) } }

    private func detailText(_ k: FreeUpKind) -> String {
        switch k {
        case .withoutFamily: return "Based on the people you named and marked as family. Untick anything you want to keep."
        case .utility: return "Found by the photo-quality check. Untick anything you want to keep."
        case .largeVideos: return "Biggest first. Untick anything you want to keep."
        }
    }

    private func emptyText(_ k: FreeUpKind) -> String {
        switch k {
        case .withoutFamily:
            return model.faceEngine == nil ? "Finding people needs macOS 15 or later."
                : "Name your family on the People screen. Photos where every face is someone else appear here."
        case .utility: return model.queue.pendingScores > 0 ? "The photo-quality check is still running." : "No screenshots or utility photos found."
        case .largeVideos: return "No videos over 500 MB."
        }
    }

    @ViewBuilder
    private func tile(_ f: IndexedFile, kind: FreeUpKind) -> some View {
        let on = !unticked.contains(f.path)
        VStack(alignment: .leading, spacing: 4) {
            Thumbnail(file: f)
                .frame(height: 120)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topLeading) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(on ? Color.accentColor : .white, .black.opacity(0.4)).padding(6)
                }
                .opacity(on ? 1 : 0.55)
            Text(caption(f, kind: kind)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture { if on { unticked.insert(f.path) } else { unticked.remove(f.path) } }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(f.url) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(f.name), \(on ? "will move to Review" : "kept")")
        .accessibilityAddTraits(.isButton)
        .help(f.path)
    }

    private func caption(_ f: IndexedFile, kind: FreeUpKind) -> String {
        if kind == .withoutFamily {
            let names = model.peopleByPhoto[f.path] ?? []
            return names.isEmpty ? "Unknown people" : names.joined(separator: ", ")
        }
        if kind == .largeVideos { return "\(ByteCountFormatter.string(fromByteCount: f.size, countStyle: .file)) · \(f.name)" }
        return f.name
    }

    private func footer(_ g: FreeUpGroup) -> some View {
        let chosen = g.files.filter { !unticked.contains($0.path) }
        let bytes = chosen.reduce(Int64(0)) { $0 + $1.size }
        return HStack {
            Text("\(chosen.count.formatted()) of \(g.files.count.formatted()) selected · frees \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)). They move to Review and you can undo.")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Move \(chosen.count.formatted()) to Review") {
                model.moveToReview(chosen, folder: g.kind.title, title: "Free up space") { reload() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(chosen.isEmpty)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }
}

/// Unknown people in these photos; marking one as family takes their photos out of the list.
private struct MarkFamilySheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let photos: [IndexedFile]

    var body: some View {
        let people = FreeUpSpace.unknownPeople(in: photos, groups: model.faceGroups, marks: model.familyMarks)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Mark more people as family").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("Photos with someone marked as family are never offered for clean-up.").foregroundStyle(.secondary)
            if people.isEmpty {
                Text("Everyone in these photos is already family.").foregroundStyle(.secondary).padding(.vertical, 30)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 14)], spacing: 14) {
                        ForEach(people, id: \.group.id) { p in
                            VStack(spacing: 6) {
                                FaceThumb(face: p.group.faces.first).frame(width: 84, height: 84).clipShape(Circle())
                                Text(p.group.personID.flatMap { model.personNames[$0] } ?? "Unknown person").font(.callout).lineLimit(1)
                                Text("\(p.photos) photos").font(.caption).foregroundStyle(.secondary)
                                Button("Family") { model.setFamily(true, group: p.group) }
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 420)
    }
}
