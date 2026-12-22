# Swift HTTP Structured Headers

Reads and writes the RFC 9651 header fields of the remote API: its module RawStructuredFieldValues, linked into
`osmates-remoted` ([ADR-0263](../../docs/adr/0263-the-remote-apis-server.md)) and the iPhone and iPad app
([ADR-0262](../../docs/adr/0262-one-remote-api-from-an-openapi-document.md)). The build reads its version from the
project's `Package.resolved`.

- License: Apache-2.0, in `LICENSE.txt`, the package's own, unchanged. The project ships no notice file.

When the package's version changes in the project, compare its `LICENSE.txt` and replace it and its digest if it
changed.
