import Foundation

// A child that doesn't find its exit test runs the whole suite, and that suite's exit tests start children again,
// without end. The first test process leaves its ID to its children, so a child that comes here ends itself.
public enum ExitTestParent {
    static let variable = "OSMATES_EXIT_TEST_PARENT"

    private static let parent: String = {
        setenv(variable, "\(getpid())", 0)
        // Xcode 27.1's Swift Testing takes a variable whose name starts SWT_EXIT_TEST_ID, such as S, for that one.
        for name in ["S", "SW", "SWT"] { unsetenv(name) }
        return getenv(variable).map { String(cString: $0) } ?? ""
    }()

    // Before each `processExitsWith`.
    public static func claim() {
        guard parent != "\(getpid())" else { return }
        FuzzRunner.say("exit tests: this child of \(parent) runs the suite instead of its exit test")
        exit(EX_SOFTWARE)
    }
}
