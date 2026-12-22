# Swift OpenAPI Generator Runtime

The runtime of what swift-openapi-generator makes: the remote API's code, linked into `osmates-remoted`
([ADR-0263](../../docs/adr/0263-the-remote-apis-server.md)), and in the official app the account client, which
`osmatesd` links through the private package `Packages/OSMatesEdition/Pro`
([ADR-0212](../../docs/adr/0212-account-sign-in-and-entitlements.md)). The generator itself is a development tool that
no program links, so it is no component. The build reads the runtime's version from the project's `Package.resolved`.

The iPhone and iPad app links it in every build, for the remote API
([ADR-0262](../../docs/adr/0262-one-remote-api-from-an-openapi-document.md)).

- License: Apache-2.0, in `LICENSE.txt`, with the project's `NOTICE.txt`.

When the package's version changes in the project, compare both files and replace them and their digests if they
changed.
