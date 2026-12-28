import SwiftUI

struct MainView: View {
    @Environment(Store.self) private var store
    @State private var speech = Recorder()
    @State private var search = ""
    @State private var editing: Note?
    @State private var selected = Set<UUID>()
    @State private var newBook: String?
    @State private var shared: URL?
    @State private var editMode = EditMode.inactive

    var visible: [Note] {
        store.notes.filter { n in
            search.isEmpty ? n.book == store.book
            : [n.text, n.book, n.chapter, n.page, n.topic, n.category.rawValue].joined(separator: " ").localizedStandardContains(search)
        }
    }

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List(selection: $selected) {
                Section {
                    Picker("دفتر", selection: $store.book) { ForEach(store.books, id: \.self) { Text($0) } }
                    HStack {
                        TextField("فصل", text: $store.chapter)
                        TextField("صفحه", text: $store.page)
                        TextField("موضوع", text: $store.topic)
                    }
                }
                Section("یادداشت‌ها") {
                    ForEach(visible) { note in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(note.category.rawValue).font(.caption.bold()).foregroundStyle(.tint)
                            Text(note.text).lineSpacing(5)
                            Text("فصل \(note.chapter)، ص \(note.page)، \(note.date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .onTapGesture { if editMode == .inactive { editing = note } }
                        .swipeActions { Button("حذف", role: .destructive) { store.notes.removeAll { $0.id == note.id } } }
                    }
                    .onMove(perform: search.isEmpty ? move : nil)
                }
            }
            .environment(\.editMode, $editMode)
            .searchable(text: $search, prompt: "جستجو در همه‌ی دفترها")
            .navigationTitle(store.book)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(editMode == .active ? "پایان" : "انتخاب") {
                        editMode = editMode == .active ? .inactive : .active
                        selected = []
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if selected.count > 1 { Button("ادغام", action: merge) }
                    Button("دفتر تازه", systemImage: "plus") { newBook = "" }
                    Menu("خروجی", systemImage: "square.and.arrow.up") {
                        ForEach(["txt", "md", "pdf"], id: \.self) { ext in
                            Button(ext.uppercased()) {
                                do { shared = try store.export(ext) } catch { store.error = error.localizedDescription }
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { controls }
            .sheet(item: $editing) { EditView(note: $0) }
            .sheet(isPresented: Binding(get: { shared != nil }, set: { if !$0 { shared = nil } })) {
                ShareLink("ذخیره یا ارسال فایل", item: shared!).font(.title3).presentationDetents([.height(160)])
            }
            .alert("دفتر تازه", isPresented: Binding(get: { newBook != nil }, set: { if !$0 { newBook = nil } })) {
                TextField("نام کتاب", text: Binding(get: { newBook ?? "" }, set: { newBook = $0 }))
                Button("ساختن") { if let b = newBook, !b.isEmpty { store.book = b; store.chapter = ""; store.page = "" } }
                Button("لغو", role: .cancel) {}
            }
            .alert(store.error ?? "", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {}
            .task { await speech.load(into: store) }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(NoteKind.allCases) { c in
                        Button(c.rawValue) { store.category = c }
                            .buttonStyle(.bordered).tint(store.category == c ? .teal : .gray)
                    }
                }.padding(.horizontal)
            }
            HStack(spacing: 40) {
                Button("مکث", systemImage: "pause.fill") { speech.pause() }.disabled(speech.state != .recording)
                Button {
                    Task { if speech.state == .recording { speech.stop() } else { await speech.start() } }
                } label: {
                    Image(systemName: speech.state == .recording ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.system(size: 76)).foregroundStyle(speech.state == .recording ? .red : .teal)
                }
                .accessibilityLabel(speech.state == .recording ? "توقف" : "ضبط")
                .disabled(!speech.ready)
                Button("توقف", systemImage: "stop.fill") { speech.stop() }.disabled(speech.state == .idle)
            }.labelStyle(.iconOnly).font(.title)
            if !speech.partial.isEmpty { Text(speech.partial).lineLimit(3).truncationMode(.head).padding(.horizontal) }
            Text(speech.status).font(.footnote)
            if !speech.ready { Button("تلاش دوباره") { Task { await speech.load(into: store) } } }
        }
        .padding(.vertical, 10).frame(maxWidth: .infinity).background(.bar)
    }

    private func move(from: IndexSet, to: Int) {
        var list = visible
        list.move(fromOffsets: from, toOffset: to)
        var next = list.makeIterator()
        store.notes = store.notes.map { $0.book == store.book ? next.next()! : $0 }
    }
    private func merge() {
        let picked = store.notes.filter { selected.contains($0.id) }
        guard var first = picked.first else { return }
        first.text = picked.map(\.text).joined(separator: "\n\n")
        store.notes = store.notes.compactMap { $0.id == first.id ? first : selected.contains($0.id) ? nil : $0 }
        selected = []
    }
}

struct EditView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var note: Note
    var body: some View {
        NavigationStack {
            Form {
                Picker("دسته", selection: $note.category) { ForEach(NoteKind.allCases) { Text($0.rawValue).tag($0) } }
                TextField("فصل", text: $note.chapter)
                TextField("صفحه", text: $note.page)
                TextField("موضوع", text: $note.topic)
                TextEditor(text: $note.text).frame(minHeight: 240)
            }
            .toolbar {
                Button("ذخیره") {
                    if let i = store.notes.firstIndex(where: { $0.id == note.id }) { store.notes[i] = note }
                    dismiss()
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}
