import Observation

// The extra's content, set only when it changes, since each update of the menu's view closes an open submenu.
@MainActor
@Observable
public final class MenuBarModel {
    public private(set) var content: MenuBarContent
    @ObservationIgnored private let read: @MainActor () -> MenuBarContent

    public init(
        library: LibraryModel, questions: AgentQuestions, update: UpdateModel, viewers: RemoteViewersModel
    ) {
        read = {
            var content = MenuBarContent(
                items: library.items, isLoaded: library.isLoaded, isUnreachable: library.connectionProblem != nil,
                isUpdating: library.otherBuild != nil, questions: questions.all, viewers: viewers.names)
            content.update = MenuBarContent.Update(update)
            return content
        }
        content = read()
    }

    public func follow() async {
        for await latest in Observations({ self.read() }) where latest != content {
            content = latest
        }
    }
}
