# Swift OpenAPI Hummingbird

Puts the remote API's generated handlers on Hummingbird's router
([ADR-0263](../../docs/adr/0263-the-remote-apis-server.md)), linked only into `osmates-remoted`. The build reads its
version from the project's `Package.resolved`.

- License: Apache-2.0, in `LICENSE.txt`, the package's own, unchanged.

When the package's version changes in the project, compare its `LICENSE.txt` and replace it and its digest if it
changed.
