import OSMatesMobileDomain
import OSMatesMobilePresentation
import PhotosUI
import SwiftUI

// A folder of a machine, and the files on their way to and from it.
struct FilesView: View {
    private let library: LibraryModel
    @State private var model: FilesModel
    @State private var isPicking = false
    @State private var isPickingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    // The file whose share sheet opens once it is here.
    @State private var wanted: MachineFile?
    @State private var sharing: SharedFile?
    @State private var isReadingFailed = false
    @Environment(Navigation.self) private var navigation

    init(_ reference: MachineReference, in place: MachinePlace, library: LibraryModel) {
        self.library = library
        _model = State(initialValue: FilesModel(reference, in: place, library: library))
    }

    private var reference: MachineReference { model.reference }
    private var machine: MachineSummary? { library.machine(reference) }
    private var mac: PairedMac? { library.mac(reference.macID)?.mac }
    private var isCurrent: Bool { library.isCurrent(reference.macID) }
    private var transfers: [FileTransfers.Transfer] { library.transfers.transfers(of: reference) }

    var body: some View {
        List {
            if !transfers.isEmpty {
                Section("Transfers") {
                    ForEach(transfers) { transfer in
                        TransferRow(
                            transfer: transfer, transfers: library.transfers, machine: machine?.name ?? "", mac: mac)
                    }
                }
            }
            if let files = model.files {
                Section {
                    ForEach(files) { file in row(file) }
                    if model.hasMore {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .task { await model.readMore() }
                            .id(files.count)
                    }
                } header: {
                    // Only to tell them from the transfers over them.
                    if !transfers.isEmpty, !files.isEmpty { Text("Files") }
                }
            }
        }
        .overlay { cover }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .saysWhenRead(from: reference.macID)
        .toolbar { toolbar }
        .refreshable { await model.read() }
        .task(id: library.mark(of: reference)) { await model.read() }
        .onChange(of: library.transfers.sentCount) { Task { await model.read() } }
        .onChange(of: wantedState) { shareWanted() }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            guard case .success(let files) = result else { return }
            for file in files { library.transfers.send(file, to: model.place, of: reference) }
        }
        .photosPicker(isPresented: $isPickingPhotos, selection: $photos, preferredItemEncoding: .current)
        .onChange(of: photos) { sendPhotos() }
        .dropDestination(for: ReceivedFile.self) { files, _ in send(files) }
        .sheet(item: $sharing) { file in
            ShareSheet(file: file.url) { didShare in
                sharing = nil
                if didShare { library.transfers.remove(file.id) }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("The File Can’t Be Read", isPresented: $isReadingFailed) {
        } message: {
            Text("OSMates couldn’t get it from the app it’s in.")
        }
        .focusedSceneValue(\.machine, reference)
    }

    private var title: Text {
        model.place.names.last.map { Text(verbatim: $0) } ?? Text(model.place.folder.title)
    }

    @ViewBuilder private var cover: some View {
        switch model.page {
        case .loading where transfers.isEmpty: ProgressView()
        case .shown(let files) where files.isEmpty && transfers.isEmpty:
            ContentUnavailableView("Empty Folder", systemImage: "folder")
        case .failed(let failure) where transfers.isEmpty:
            ProblemView(words: ProblemWords(failure, machine: machine?.name ?? "", mac: mac)) {
                if model.place.names.isEmpty, model.place.folder != .home, failure.isRefusal(MacProblem.noSuchFile) {
                    Button("Go to Home") { go(to: .home) }
                } else {
                    Button("Try Again") { Task { await tryAgain() } }
                }
            }
        default: EmptyView()
        }
    }

    private func tryAgain() async {
        if !isCurrent { await library.retry(reference.macID) }
        await model.read()
    }

    // MARK: - Rows

    @ViewBuilder private func row(_ file: MachineFile) -> some View {
        switch file.kind {
        case .folder:
            NavigationLink(value: Route.files(reference, model.place.appending(file.name))) { FileLabel(file: file) }
        case .file:
            Button {
                wanted = file
                library.transfers.get(file, from: model.place, of: reference)
            } label: {
                HStack {
                    FileLabel(file: file)
                    Spacer()
                    Image(systemName: "square.and.arrow.up").foregroundStyle(.tint).accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!isCurrent)
            .accessibilityHint("Downloads it to share or save")
        case .link, .other: FileLabel(file: file).foregroundStyle(.secondary)
        }
    }

    private var wantedState: FileTransfers.Transfer.State? {
        wanted.flatMap { library.transfers.transfer(of: $0, in: model.place, of: reference)?.state }
    }

    private func shareWanted() {
        guard let wanted, let transfer = library.transfers.transfer(of: wanted, in: model.place, of: reference) else {
            return
        }
        switch transfer.state {
        case .waiting, .running: return
        case .arrived(let url):
            // Another one can be open. This one waits in the list then.
            if sharing == nil { sharing = SharedFile(id: transfer.id, url: url) }
        case .failed: break
        }
        self.wanted = nil
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if model.place.names.isEmpty {
            ToolbarItem {
                Menu("Go To", systemImage: "folder") {
                    Picker("Go To", selection: folder) {
                        ForEach([HomeFolder.home, .downloads, .documents, .desktop], id: \.self) { folder in
                            Label {
                                Text(folder.title)
                            } icon: {
                                Image(systemName: folder.symbol)
                            }
                        }
                    }
                }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu("Send Files", systemImage: "plus") {
                Button("Choose Files…", systemImage: "folder") { isPicking = true }
                Button("Photo Library…", systemImage: "photo.on.rectangle") { isPickingPhotos = true }
            }
            .disabled(!isCurrent || model.files == nil)
        }
    }

    private var folder: Binding<HomeFolder> {
        Binding {
            model.place.folder
        } set: {
            go(to: $0)
        }
    }

    private func go(to folder: HomeFolder) {
        guard folder != model.place.folder, !navigation[pagesOf: .machines].isEmpty else { return }
        navigation[pagesOf: .machines][navigation[pagesOf: .machines].count - 1] =
            .files(reference, MachinePlace(folder))
    }

    // MARK: - Sending

    private func send(_ files: [ReceivedFile]) {
        for file in files { library.transfers.send(own: file.url, to: model.place, of: reference) }
    }

    private func sendPhotos() {
        guard !photos.isEmpty else { return }
        let picked = photos
        photos = []
        Task {
            for photo in picked {
                guard let file = try? await photo.loadTransferable(type: ReceivedFile.self) else {
                    isReadingFailed = true
                    continue
                }
                send([file])
            }
        }
    }
}

private struct SharedFile: Identifiable {
    var id: UUID
    var url: URL
}

private struct FileLabel: View {
    let file: MachineFile

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text(verbatim: file.name).lineLimit(2).truncationMode(.middle)
                if !file.facts.isEmpty {
                    Text(verbatim: file.facts).font(.footnote).foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: file.symbol)
        }
        .accessibilityElement(children: .combine)
    }
}
