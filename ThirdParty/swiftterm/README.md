# SwiftTerm

The terminal emulator and its view in the iPhone and iPad app
([ADR-0276](../../docs/adr/0276-terminal-and-files-of-a-machine-on-the-phone.md)). The Mac app links nothing of it. The
Xcode project pins the version, because the view is the app's and not `Packages/OSMatesMobile`'s.

- License: MIT, in `LICENSE.txt`. Its Unicode tables are under Unicode License V3, in `LICENSE-Unicode.txt`.
- Its build runs the package's own plugin `SwiftTermBuildInfoPlugin`, which writes the version into a Swift file. Xcode
  asks once to trust it, and `xcodebuild` needs `-skipPackagePluginValidation`.
- It has a Metal shader, which needs Xcode's Metal Toolchain component. The app doesn't turn that renderer on.

When the version changes, read what its plugin does, then compare the license and replace it and its digest if it
changed.
