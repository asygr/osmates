# Swift HTTP Types

The HTTP request, response and field types of the remote API and its server, linked into `osmates-remoted`
([ADR-0263](../../docs/adr/0263-the-remote-apis-server.md)). In the official app `osmatesd` links it too, through the
private package `Packages/OSMatesEdition/Pro`, for the account client
([ADR-0212](../../docs/adr/0212-account-sign-in-and-entitlements.md)). The build reads its version from the project's
`Package.resolved`.

The iPhone and iPad app links it in every build, for the remote API
([ADR-0262](../../docs/adr/0262-one-remote-api-from-an-openapi-document.md)).

- License: Apache-2.0, in `LICENSE.txt`, with the project's `NOTICE.txt`.

When the package's version changes in the project, compare both files and replace them and their digests if they
changed.
