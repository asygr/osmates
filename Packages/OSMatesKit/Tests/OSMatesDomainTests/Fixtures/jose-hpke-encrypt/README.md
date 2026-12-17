# draft-ietf-jose-hpke-encrypt-22's vectors

`jose-vectors.json` is the draft's `examples/jose-vectors.json`, unchanged: appendix A's private JWK, Flattened JWE JSON
Serialization and JWE Compact Serialization of each algorithm. It is a Contribution to the IETF, whose code components
are under the Revised BSD License of the IETF Trust Legal Provisions, section 4.c, in `LICENSE`.

- Source: <https://github.com/ietf-wg-jose/draft-ietf-jose-hpke-encrypt/blob/2fa0c6b2b6d82013aa87a6d83c121de6f2fec3f0/examples/jose-vectors.json>,
  tag `draft-ietf-jose-hpke-encrypt-22`
- SHA-256: `235fade8057e5e114d3e6b6e39c7187509178f148e0518a4117e8a3d3c1c3884`
- The plaintext isn't in the file. Every vector encrypts the one in the same commit's `scripts/jwe.js`, which
  `JWETests` holds, with the JWE AAD "The Fellowship of the Ring".

`JWETests` opens the `HPKE-7-KE` vector's Flattened JSON Serialization with its JWK's private key, and refuses the
`HPKE-0-KE` vector's, an algorithm ADR-0260 doesn't take.

To update, take the file from the tag of the draft's newest revision, or the RFC's own vectors once it is published,
check that the tests pass, and put the revision, the commit and the digest here.
