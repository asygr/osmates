# SwiftLog

The logging interface Hummingbird takes in, which OSMates gives a logger that drops everything, linked only into
`osmates-remoted` ([ADR-0263](../../docs/adr/0263-the-remote-apis-server.md)). The build reads its version from the
project's `Package.resolved`.

- License: Apache-2.0, in `LICENSE.txt`, with the project's `NOTICE.txt`.

When the package's version changes in the project, compare both files and replace them and their digests if they
changed.
