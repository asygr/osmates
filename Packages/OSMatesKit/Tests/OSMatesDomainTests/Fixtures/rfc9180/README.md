# RFC 9180 appendix A.3

`appendix-a3.txt` is RFC 9180's appendix A.3, "DHKEM(P-256, HKDF-SHA256), HKDF-SHA256, AES-128-GCM", unchanged: lines
2892 to 3287 of the RFC's text, page breaks included. It is a Code Component of an IETF Document, under the Revised BSD
License of the IETF Trust Legal Provisions, section 4.c, in `LICENSE`.

- Source: <https://www.rfc-editor.org/rfc/rfc9180.txt>, February 2022
- SHA-256 of the RFC's text: `f45a8b7c30231b26d668b1e8168074e5ab514b174d656b67e859895117f1f8f6`
- Errata: 7121, verified on 2026-01-28, corrects the X25519 keys of A.1, A.2 and A.7 and none of A.3.

`DHKEMP256Tests` derives each `sk` from its `ikm` with `DHKEMP256`, as section 7.1.3 does, and compares it and its
public key with the vectors of the four modes. It then opens the base mode's first encryption and exports its values
with CryptoKit's HPKE and the derived recipient key.
