---
status: accepted
date: 2027-01-02
---

# ADR-0302: The SDKs are published on PyPI and npm, from a tag of their own

- Builds on [ADR-0182](0182-outside-programs-drive-the-command-line.md) for what the SDKs are and
  [ADR-0130](0130-api-versioning-and-published-json-schemas.md) for the API they follow.

## Context

Until now a person installed an SDK from a checkout of this repository: `pip install ./sdk/python`, or `npm pack` and a
path to the file it wrote. A project can't name either as a dependency that another computer resolves.

PyPI and npm both take a package from a GitHub Actions job whose OpenID Connect token names the repository, the workflow
file and the environment ([PyPI](https://docs.pypi.org/trusted-publishers/),
[npm](https://docs.npmjs.com/trusted-publishers)). Nothing has to be kept in the repository's secrets, and both attach an
attestation that names the commit. npm accepts a trusted publisher only for a package that exists.

## Decision

1. The Python SDK is `osmates` on PyPI, and the TypeScript one `@osmates/sdk` on npm.
2. They share one version, which isn't OSMates'. `sdk/CHANGELOG.md` has each version's notes and the OSMates version it
   was built for. Before 1.0.0 any release may change the API, as in ADR-0130.
3. A signed tag `sdk-v<version>` of `main` publishes both, through `.github/workflows/sdk-release.yml`. The tag has to
   match both packages' versions and a section of the changelog.
4. One job builds and tests the packages with no right to publish. Two others, in the environments `pypi` and `npm`,
   take the files it wrote and run nothing else from the repository. Only `sdk-v*` tags reach those environments, and
   the ruleset `release tags` covers them.
5. The job that builds also runs the Python tests with the vendors' SDKs at the pinned versions, which CI's SDKs job
   skips, and loads each package from a folder outside the repository.
6. npm takes a trusted publisher only for a package that exists, so its first version is the workflow's file, which a
   person signed in to npm stages and approves. It has no provenance. Every later version comes from the workflow.

## Consequences

- A fix to an SDK needs no release of OSMates, and a release of OSMates needs none of the SDKs.
- A version can be published once. A mistake takes a new version.
- If one registry fails, its job runs again alone, with the files of the same build.

## Alternatives

- **OSMates' version and tag for the SDKs.** Most releases of OSMates change nothing in them, and a registry that fails
  would leave a release half done.
- **A tag for each SDK.** They change together, since both follow the same schemas.
- **API tokens in the repository's secrets.** They last, and anyone who reads one can publish.
