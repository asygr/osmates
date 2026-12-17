---
status: proposed
date: 2026-12-17
---

# ADR-0260: A Windows or Linux machine moves between a person's Macs under an exclusive lease in their own S3-compatible bucket, and a Windows machine's TPM state is sealed at rest and chosen at each clone

- Takes up the problem of #623, whose proposal moved snapshots through an OCI registry, and replaces that proposal's
  decision.
- Builds on [ADR-0029](0029-hypervisor-snapshots.md) and [ADR-0079](0079-snapshots-and-machine-settings.md) for
  snapshots, [ADR-0051](0051-firmware-trust-setup-and-tpm-state.md) for the TPM's state,
  [ADR-0064](0064-hypervisor-memory-and-suspend.md) for the VM Generation ID,
  [ADR-0186](0186-templates-through-oci-registries.md) for what a machine carries off the Mac,
  [ADR-0164](0164-free-pro-and-team-editions.md) for the editions and
  [ADR-0212](0212-account-sign-in-and-entitlements.md) for what leaves a Mac.

## Context

- **The problem.** A person uses one Windows 11 machine on two Macs, at the office and at home, on two networks. They
  set it up and signed in once, and want to go on with it on the other Mac (#623).
- **On one Mac a machine already keeps who it is.**
  - Its identifier is the system UUID Windows reads ([ADR-0039](0039-hypervisor-smbios.md)).
  - A snapshot holds the disks, the variable store, the TPM's state, the clock and the firmware (ADR-0029, ADR-0051).
  - The VM Generation ID changes at a revert, a clone and a start on another volume (ADR-0064 point 13).
  - The processor model is a setting, and the ID registers and caches follow the Mac
    ([ADR-0096](0096-machines-keep-their-processor-model.md) points 1 and 5).
  - Saved memory does not load on another Mac (ADR-0064).
- **A move is sound only while one copy lives.**
  - TCG's Virtualized Trusted Platform Architecture Specification 1.0 revision 0.26, 4.2.7.1: after a move "the source
    system permanently destroys the original vTPM instance and renders any backups to be unusable on this platform
    unless the vTPM instance is migrated back". Two copies would break "the single instance property required of a
    TPM's unique secrets".
  - Windows 11's license terms, 2.d(iv): "one instance of the software for use on one device, whether that device is
    physical or virtual".
  - Apple's `VZMacMachineIdentifier`: "Two VMs running concurrently shouldn't use the same identifier".
- **A lock needs a store that checks it.**
  - Kleppmann's fencing tokens: the scheme "requires the storage server to take an active role in checking tokens".
  - A lock that expires with time loses data when its holder sleeps. restic 0.15.0's changelog records a laptop that
    slept during a backup while another host removed its lock and `prune` deleted what it was adding.
- **Conditional requests.**
  - RFC 9110: `If-Match` (13.1.1) compares entity tags strongly, `If-None-Match: *` (13.1.2) writes only where nothing
    is, and a failed condition is 412 (15.5.13).
  - Amazon S3 documents both on PutObject: "the first write operation to finish succeeds", and a concurrent conflict
    can answer 409. Cloudflare R2 evaluates them "at the moment the write commits"; a write that timed out may have
    committed, and one key takes at most one write a second.
  - Providers differ. Third-party reports show Backblaze B2 answering 501 and DigitalOcean Spaces ignoring `If-Match`
    without an error. Google Cloud Storage's S3 endpoint takes the standard headers on reads only.
  - The OCI Distribution Spec has no conditional manifest `PUT`.
- **Other places for the lease.**
  - CloudKit has `ifServerRecordUnchanged` and atomic zones. Its private database belongs to one Apple Account, its
    quota is the person's iCloud storage, its entitlement needs a profile, and CI can't reach it. Apple's DTS has not
    confirmed it from a LaunchAgent (forum threads 760808 and 703311).
  - A lease on `api.osmates.com` would send the service when and where each machine moves, which ADR-0212 point 18
    rules out ("Nothing else about machines or guests").
- **The TPM's state lies plain at rest.**
  - ADR-0051 point 4 writes it with a header, a length and an unkeyed SHA-256, mode 0600.
  - The file holds the TPM's secrets, and BitLocker seals to PCR 7 and 11, where PCR 7 holds what Secure Boot trusts
    byte for byte and not the firmware's code (ADR-0051). So that file, the disk and `nvram.bin` open on any Mac what
    the TPM keeps: BitLocker's key where BitLocker is on, and always Windows Hello's keys, passkeys and work or school
    keys ([ADR-0117](0117-imported-windows-machines-keep-system-uuid.md)).
  - New Windows machines keep device encryption off with `PreventDeviceEncryption`
    ([ADR-0024](0024-windows-machines.md) point 3). BitLocker is on only where a person turned it on or an imported
    machine had it.
  - TCG 4.3.2.3: "The vTPM state MUST be secured against unauthorized access, duplication, alteration and destruction
    when placed on persistent storage."
- **Clones and templates copy the TPM's state** ([ADR-0033](0033-clones-and-runs.md) point 1,
  [ADR-0161](0161-templates-for-new-machines.md) point 4, ADR-0186 point 2). Every machine made from one template has
  the same TPM seeds.
- **What travels.** ADR-0186 sends 32 MiB ranges uncompressed. Proxmox Backup Server cuts an image into fixed 4 MiB
  chunks and keys their digests when it encrypts. Nobody has measured how much a Windows desktop's disk changes in a
  day.
- **osmatesd has no profile.**
  - It is a bare executable at `Contents/Helpers/osmatesd`, run by the LaunchAgents of
    [ADR-0093](0093-daemon-updates-restore-running-machines.md) point 4 and
    [ADR-0123](0123-machine-start-at-login.md) point 3.
  - Keychain access groups, the data protection keychain and the Secure Enclave need a provisioning profile, which
    only an app-like bundle embeds (Apple, "Signing a daemon with a restricted entitlement"; DTS says the same for an
    agent). Such a bundle needs its own bundle ID, App ID and profile.
  - [ADR-0199](0199-fido-security-key-on-the-engine.md): "a build signed without a profile has no Secure Enclave".
    ADR-0212's amendment of 2026-11-30 puts osmatesd's DPoP key "in the Secure Enclave on a Mac that has one", which
    osmatesd without a profile can't do.
- **Libraries.**
  - aws-sdk-swift 1.8.50 builds on smithy-swift, which brings aws-crt-swift and AsyncHTTPClient on SwiftNIO.
    [ADR-0150](0150-local-mcp-over-authenticated-http.md) points 2 and 11 keep SwiftNIO out of osmatesd, as ADR-0186
    argued for its registry client.
  - AWS specifies Signature Version 4. awslabs/aws-c-auth carries its test vectors in
    `tests/aws-signing-test-suite/v4`.
  - CryptoKit has HPKE (RFC 9180) with `P256_SHA256_AES_GCM_256`, and a Secure Enclave P-256 key agreement key is an
    HPKE recipient, from macOS 14. Compression has LZ4 and no zstd.
  - draft-ietf-jose-hpke-encrypt-22, in the RFC Editor's queue, registers `HPKE-7-KE` for JWE: DHKEM(P-256,
    HKDF-SHA256), HKDF-SHA256 and AES-256-GCM.
  - None of it needs macOS 27 ([ADR-0221](0221-current-and-previous-macos.md)).
- **The product.**
  - Pro is bought once per person for three Macs (ADR-0212), and OSMates pays for no storage of people's machines.
  - Every feature's code is MIT, and a build from source may turn Pro's features on (ADR-0164 point 6,
    [ADR-0238](0238-free-for-every-use.md)).

## Decision

1. **A move, not a copy.**
   - A roaming machine has one holder, a Mac. Only the holder starts it, reverts it, or clones it.
   - Every other Mac in its store keeps it released: its disks as the seed of the next take, no TPM state, and no
     start.
   - A copy that runs beside it is a clone (point 17), with a new identifier, MAC address, instance-id and VM
     generation.
   - Windows and Linux machines only. A macOS machine's iCloud identity belongs to its Mac
     ([ADR-0132](0132-macos-hardware-compatibility-and-icloud-identity.md)).
2. **The store.**
   - **`RoamingStore`**, an application port of five operations:
     - `get(key)` returns the bytes and the ETag;
     - `create(key, bytes)` writes only where nothing is, and returns `created` or `exists`;
     - `replace(key, bytes, ifMatch:)` returns the new ETag or `preconditionFailed`;
     - `delete(key)`;
     - `list(prefix)`, for history alone (point 25).
   - **Backends.** `S3RoamingStore` is the only one. `FakeRoamingStore` in `OSMatesTesting` injects a lost answer,
     409, 412, 429, 501 and a write that committed although it timed out. One set of contract cases runs on every
     backend.
   - **Not a store:** a lease on `api.osmates.com`, an OCI registry, iCloud Drive, CloudKit, and any store
     without conditional writes.
   - **Layout,** under the prefix the person picks:
     - `store.json`: a random store ID and the format, created once;
     - `roster.json`: the approved Macs and the recovery recipient, replaced only with `If-Match` (point 7);
     - `requests/<deviceID>.json`: a new Mac's request to join, created once;
     - `machines/<roamingID>/pointer.json`: replaced only with `If-Match` (point 6);
     - `machines/<roamingID>/keys/<epoch>.json`: the key protector of each key epoch, created once and then replaced
       only with `If-Match` (point 14);
     - `machines/<roamingID>/manifests/<digest>`, `files/<digest>` and `chunks/<chunkID>`: created once, never
       replaced.
   - A `roamingID` is random, never the machine's identifier.
3. **The S3 client.** OSMates' own, on URLSession, which takes the Mac's proxies and trust settings.
   - `PUT`, `GET`, `HEAD`, `DELETE` and ListObjectsV2, nothing else.
   - Signature Version 4 is written from AWS's specification and passes the vectors of
     `aws-c-auth/tests/aws-signing-test-suite/v4` that S3's rules take: paths unnormalized and encoded once. The body's
     SHA-256 goes in `x-amz-content-sha256`; no other checksum header is sent.
   - HTTPS to every endpoint. Plain HTTP only to this Mac (`localhost`, `127.0.0.0/8`, `[::1]`), for the wire tests.
   - A failed connection, a 429, a 503 or another 5xx is tried again up to 4 times, 1, 2 and 4 seconds apart. A
     conditional write whose answer is lost is not sent again blind (point 6).
   - Not aws-sdk-swift, which would bring SwiftNIO into osmatesd.
4. **Providers.** The probe decides. The endpoint's host only labels the tier.
   - **Documented, taken once the probe passes:** Amazon S3 general purpose buckets in one Region, Cloudflare R2, Tigris
     single-region and multi-region buckets, Scaleway, OVHcloud, IDrive e2 and MinIO AIStor. Each documents conditional
     writes on PutObject.
   - **Probe only:** any other endpoint that passes, such as Wasabi or a Hetzner bucket without versioning. The app and
     `roam store test` say the provider doesn't document conditional writes, so a passed probe is evidence and not a
     promise.
   - **Refused by endpoint, whatever the probe says:** Google Cloud Storage's S3 endpoint, DigitalOcean Spaces, an S3
     Multi-Region Access Point ARN and plain HTTP away from this Mac (`storeRefused`).
   - **Refused by the guide:** Tigris global and dual-region buckets, which are eventually consistent across regions,
     and two Macs on two replicas of one bucket. OSMates can't tell either from the Mac.
   - **The write probe,** under `probe/<uuid>/`, with the store's own bucket, prefix, credential and client:
     1. `create` of `a`: 200.
     2. `create` of `a` again: 412. A 200 means the header was ignored (`storeLacksConditionalWrites`); 400 or 501
        refuse too.
     3. `get` of `a`: the body, and the ETag `e1`.
     4. `replace` of `a` with a random ETag: 412.
     5. `replace` of `a` with `e1` and a new random body: 200, with an ETag other than `e1`.
     6. `replace` of `a` with `e1` again: 412.
     7. `get` of `a`: step 5's body.
     8. Eight `create`s of `b` at once: exactly one 200. A 409 or a 429 counts as not created.
     9. An unsigned `GET` of `a`: refused, else `storeIsPublic`.
     10. Every probe object deleted.
   - It runs when a store is added, after each update of OSMates, when a conditional write answers a status the
     client doesn't expect, and with `roam store test`. A store that fails it is not used until it passes. OSMates
     never falls back to the last writer winning.
5. **Credentials.**
   - Each Mac has its own access key, typed on that Mac. `roam store add` reads the secret from standard input, or the
     terminal without echo.
   - The official app keeps it in the data protection keychain, in osmatesd's access group,
     `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. A build without osmatesd's profile keeps it in the login
     keychain with osmatesd on the item's access list. Never synchronizable.
   - The guide gives each documented provider's steps. For S3: `s3:GetObject`, `s3:PutObject` and `s3:DeleteObject`
     on `<bucket>/<prefix>/*`, `s3:ListBucket` with an `s3:prefix` condition, and a bucket policy that refuses a
     PutObject without `s3:if-match` on `pointer.json`, `roster.json` and `keys/`, and without `s3:if-none-match`
     elsewhere. R2's tokens scope to a bucket, not a prefix, so the guide suggests a bucket for roaming alone.
     Versioning stays off, or a lifecycle rule removes noncurrent versions.
   - Removing a Mac from the store means deleting its key at the provider too, which the app and the command line say.
6. **The pointer and its fencing.**
   - **Fields:** `format`, `generation` (an unsigned 64-bit number that only rises), `state` (`held` or `released`),
     `holder` (a device ID), `manifest` (a digest), `checkpointAt`, `writeID` (new for each write) and `brokenFrom`
     (the device and generation a take-over broke). No Mac's name.
   - **Each write** reads the pointer and its ETag, then replaces it with `If-Match: <ETag>` and `generation + 1`.
     - 412: read again and report what changed.
     - 409: read again and try again, as S3 documents.
     - A lost answer: read again. The write succeeded if the pointer holds its `writeID`.
   - **`generation` is the fencing token,** and the store checks it through the ETag at every write. Manifests, files
     and chunks are only created, so a holder that lost the lease can leave orphans and never change what the pointer
     names.
   - **No TTL.** Nothing expires with time (point 12).
   - **Rollback.** Each Mac keeps, per machine, the highest generation and manifest generation it has seen. A lower
     pointer or manifest is `rollbackRefused`.
7. **The roster and the Macs.**
   - **`roster.json`:** `rosterGeneration`, the recovery recipient, and for each Mac its device ID, its name, its key
     kind (`secureEnclave` or `software`), its HPKE and signing public keys, and the Mac that approved it with that
     Mac's signature. Each Mac keeps the highest `rosterGeneration` it saw, and a lower one is `rosterRollback`.
   - **Joining.** A new Mac creates `requests/<deviceID>.json` with its public keys and shows their fingerprint: the
     SHA-256 of the keys, its first 16 hexadecimal digits shown as
     [ADR-0151](0151-mac-pairing-and-remote-machine-control.md) shows a device's. Then either:
     - on an approved Mac, `roam devices approve <id>` shows the request's fingerprint, the person compares it with the
       new Mac's, and the approved Mac signs the entry; or
     - on the new Mac, `roam join --recovery-key` signs its own entry with the recovery key's signing key, which suits
       two Macs that are never on at once.
   - **Key protectors follow.** The Mac that approves, or the new Mac with the recovery key, adds the new Mac as a
     recipient to each machine's current key protector with `If-Match` (point 14). A new Mac takes a machine from the
     next checkpoint on without waiting for the holder.
   - **Removing a Mac** takes its entry out and starts a new key epoch for every machine of the store (point 15).
8. **Take.** `roam take`, on a Mac of the roster, of a released machine.
   1. **Prefetch,** read-only and at any time, also while another Mac holds the machine: the chunks of the newest
      manifest that the Mac's index lacks.
   2. **The lease:** `released` to `held` by this Mac, with `generation + 1`. A pointer another Mac holds stops the take
      with `leaseHeld(holder:since:)` and offers a take-over (point 11).
   3. **The manifest** the pointer names: its digest, a signature by a Mac of the roster, a generation no lower than the
      Mac has seen, and no OSMates or libtpms profile newer than this build's (`manifestTooNew`).
   4. **The rest is received** into a staged snapshot, `snapshots/.<id>.creating`: each disk cloned from the seed with
      `clonefile`, each changed chunk checked and written in place, each chunk of zeros punched out, and the snapshot
      committed as any other (ADR-0013's). A disk whose bundle forked (point 11) is hashed first, as a sender's baseline
      is (point 18).
   5. **A machine the library has:** the received snapshot becomes its state as a revert does, without the save before
      a revert, since the released bundle is the checkpoint it last sent or received.
   6. **A machine the library lacks:** a new bundle with the manifest's identifier, MAC address and settings. An
      identifier a template, a creation or a machine being deleted holds is `identifierInUse`. A Keychain item left
      under the identifier is removed first, as ADR-0117 point 9 does.
   7. **A new VM Generation ID,** always, for a Windows machine.
   8. **The local key protector,** with this Mac among its recipients (point 15).

   A take that stops after step 2 goes on as a job resumes. One that is cancelled or refused puts the pointer back to
   `released`, with `generation + 1`.
9. **Checkpoint,** a send while the Mac keeps the machine.
   - At each stop of the machine, when the guest shut down or the machine was turned off. A suspend is no stop. The
     setting "Checkpoint when the machine shuts down" is on by default. Also with `roam checkpoint`, which of a running
     machine takes its disks as a clone of a running machine does (ADR-0033 point 2).
   - **Steps:**
     1. A snapshot of origin `checkpoint` (ADR-0079).
     2. The changed chunks (point 18).
     3. The chunks the store lacks, by `create`: chunks not in the last manifest and not yet sent in this job. `exists`
        is fine.
     4. The small files, then the manifest.
     5. The pointer: `held`, the new manifest, `generation + 1`.
   - A 412 at step 5 means the lease was lost (point 11).
   - The Mac stays awake until it ends. A cancelled checkpoint goes on later from what the store has, as a push does in
     ADR-0186.
10. **Release,** of a machine that is shut down, not suspended.
    - A last checkpoint, then the pointer goes to `released`.
    - On this Mac:
      - the TPM's state and the local key protector are deleted (TCG 4.2.7.1);
      - the disks and the index stay as the seed;
      - the bundle is marked released, and osmatesd refuses its start, revert and clone with `notHeld`;
      - its snapshots stay and are refused the same way. They serve again once the machine comes back to this Mac,
        as TCG allows ("unless the vTPM instance is migrated back").
    - The refusal is osmatesd's rule, not cryptography: this Mac stays a recipient of the machine's key protector in
      the store.
11. **Take-over,** when the holder is away.
    - Its own command, `roam take-over`, and its own alert, which name the last checkpoint and its time and say that
      what the holder did since is lost to this copy.
    - It replaces the pointer with `held` by this Mac, `generation + 1` and `brokenFrom`, then takes the newest
      checkpoint as point 8 does.
    - **The old holder** finds out the next time it reads the pointer: at a start while online, before a checkpoint, and
      every 15 minutes while the machine runs. It stops checkpointing, says so if the machine runs, and its copy becomes
      a fork that no longer starts under the roaming identity.
    - **A fork** can be discarded, made a machine of its own by a clone (point 17), or taken back with a take-over that
      loses what the other Mac did since its own.
    - The audit trail records each take-over as a security event.
12. **Starting offline.**
    - The holder starts its machine with or without a network. A Mac that doesn't hold it never starts it.
    - The holder reads the pointer at a start when it can, and before each checkpoint.
    - Only a take-over takes the machine from its holder, and it makes a fork rather than two live copies.
13. **What travels, and in what form.**
    - **Disks** (`disk.img`, `disk-2.img` and on): fixed chunks, 4 MiB until measurement 2 decides between 1 MiB and
      4 MiB. A chunk of zeros, found by its content, is not sent.
    - **Small files,** each one object: `nvram.bin`, `clock`, the TPM's state as its version 2 files (point 16),
      `firmware.fd` when the machine has one, `machine-identifier.bin` for Linux (point 19), and the settings as
      `MachineConfiguration.forImage()` gives them, with the identifier, the MAC address and the host name beside them.
    - **What stays this Mac's,** as `forImage()` leaves it out: shares, forwards, the workspace, start at login, the
      owner, the security key's setting and its `security-key.json`, which ADR-0199 point 8 keeps out of every copy.
      A passkey made on one Mac works when the machine runs there again.
    - **Never sent:** `memory.bin`, `state.vzvmsave`, `screen.png`, `ssh/`, `cidata.iso`, `worker.lock`,
      `after-update.json`, the snapshots, and the guest's password in the Keychain. Each Mac has its own `ssh/` key,
      which the agent authorizes at each endpoint request ([ADR-0056](0056-ssh.md) points 2 and 3). A Linux machine's
      seed is written on each Mac with the same identifier as `instance-id`. A taken machine has no password, so
      `vm sign-in` needs `osmates vm password` first, as a pulled template does.
    - **The manifest:** the generation, the digest of the manifest before, the chunk size, each disk's size and its
      chunk IDs in order as a binary list (as PBS's `.fidx`), each small file's name and digest, the oldest OSMates
      that reads it, the libtpms profile, the snapshot's hardware and the time it was made.
14. **Encryption and its containers.** Everything in the store is encrypted: chunks, small files and manifests.
    - **The machine key,** 256 random bits per key epoch. HKDF-SHA256 (RFC 5869) derives `tpmKey`, `chunkIDKey`,
      `chunkKey`, `fileKey` and `manifestKey` from it, each with its own `info` label.
    - **A chunk's ID** is HMAC-SHA256 of its plaintext with `chunkIDKey`, as PBS keys its digests when it encrypts.
    - **A chunk's object** is a codec byte (`raw` or `lz4`), a nonce, the ciphertext and the tag of `AES.GCM` with
      `chunkKey`, whose associated data is the `roamingID`, the chunk ID and the codec. LZ4 comes from Apple's
      Compression framework, and a chunk that LZ4 doesn't shrink is `raw`.
    - **A small file's object** is sealed the same way with `fileKey`, its associated data the `roamingID` and the
      file's logical name, and named by the SHA-256 of its bytes. The signed manifest names each by digest, so an
      older one can't stand in for it.
    - **A key protector** is a JWE in the General JSON Serialization (RFC 7516): its plaintext the machine key and its
      epoch, `enc` `A256GCM`, and for each recipient `alg` `HPKE-7-KE` with the recipient's key ID as `kid`. Its
      protected header names the `roamingID` and the epoch. CryptoKit's HPKE implements it with
      `P256_SHA256_AES_GCM_256`.
    - **A manifest** is a JWE in the JSON Serialization with `alg` `dir`, `enc` `A256GCM` and `manifestKey`. Its
      protected header holds the format, the `roamingID`, the epoch and the signing Mac's device ID. Its plaintext is a
      JWS (RFC 7515), `ES256`, by the checkpointing Mac's signing key, over the manifest's fields: signed, then
      encrypted, as RFC 7519 section 11.2 advises. It is named by the SHA-256 of its bytes.
15. **Key custody.**
    - **Each Mac's device keys:** a P-256 key agreement key and a P-256 signing key.
      - The official app makes them in the Secure Enclave with CryptoKit. Each key's `dataRepresentation` is a generic
        password item of the data protection keychain, in osmatesd's own access group,
        `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, as Apple's "Storing CryptoKit Keys in the Keychain" keeps
        one. Only osmatesd's signature reaches the item, and only this Mac's Secure Enclave uses the key.
      - No file holds a `dataRepresentation`: ADR-0212 rejected that, since "any process of the same user could ask the
        enclave to open it".
      - A build without osmatesd's profile keeps software keys in the login keychain with osmatesd on the item's access
        list, as ADR-0151's device identity does. Its roster entry says `software`.
    - **Recipients of a machine's key protector:** this Mac; the Macs of the roster, while it roams; the recovery
      recipient, once a recovery key exists.
    - **The recovery key.**
      - 256 random bits, shown once to print or keep in a password manager, and kept on no Mac.
      - HKDF from it gives the seeds of two P-256 keys, made with RFC 9180's `DeriveKeyPair`: an HPKE recipient key and
        a signing key. Their public halves are the recovery recipient.
      - A Mac has at most one. Settings > General has Create Recovery Key…, and the first creation of a Windows machine
        offers it, which the person can skip. Enabling roaming needs one: the Mac that sets up a store gives the store
        its own, and a Mac that joins with it keeps its public half as its own when it has none.
      - A new recovery key replaces the recipient in every key protector this Mac can open, and in the roster.
    - **Key epochs.** Removing a Mac gives every machine of the store a new machine key. Chunk IDs change with it, so
      the holder's next checkpoint sends each disk whole once and seals the TPM's state with the new key. A removed
      Mac that kept the old key still opens the old objects until history deletes them.
    - **The last resort** for a Windows machine whose BitLocker is on is its BitLocker recovery key, which Microsoft
      keeps in the Microsoft account.
16. **The TPM's state is sealed at rest, for every Windows machine, in every edition.**
    - Each machine with a TPM has a machine key and a key protector in its bundle, `key-protector.json`. A roaming
      machine's machine key is the one of point 14.
    - **osmatesd is the key's custodian.** At the worker's check-in ([ADR-0005](0005-process-model.md)) it opens the key
      protector and hands the worker `tpmKey` over XPC, as libvirt keeps a TPM's key in its secret store and hands it to
      swtpm through a descriptor. The worker never touches the Secure Enclave for it.
    - **The file, version 2:** a header of `OSMTPM`, a zero byte, version 2 and the file's logical name, then the nonce,
      the ciphertext and the tag of `AES.GCM` with `tpmKey`. Its associated data is the header and the machine's
      identifier. The logical name doesn't depend on the path, so a snapshot's copy opens too. It is written as
      ADR-0051 point 4 writes it: `<name>.new`, `F_FULLFSYNC`, a rename.
    - **The checks** of ADR-0051 point 5 open it first: a file that doesn't open is refused as a damaged one is.
    - **A snapshot** holds the state sealed with the same key.
    - **From version 1:** the first start in a build with this decision seals the plain state, the machine's and its
      snapshots', and removes the plain files. Nothing writes version 1 again.
    - **A bundle on a Mac outside its key protector,** such as one restored from a backup or brought by Migration
      Assistant: `vm authorize <machine> --recovery-key` adds this Mac. Without a recovery key the start fails with
      `tpmKeyUnavailable`, which offers a new TPM (point 17's Replace) or nothing.
    - An import from another app still brings no TPM (ADR-0117).
    - A restore counter for reverts (TCG 4.6) is not part of this decision.
17. **Clones and templates: Copy or Replace.**
    - **`template make`** deletes the machine's TPM state and key protector, and its snapshots'. A machine made from a
      template gets a new TPM at its first start. A clone of a template or of a template's snapshot never copies a TPM,
      a template made before this decision included, and `template push` never sends `tpm/`.
    - **`vm clone` of a machine with a TPM** needs `--tpm copy` or `--tpm replace`, with no default; the app's clone
      sheet asks each time and says what each choice keeps.
      - **Copy:** the state is copied and sealed with the clone's own new machine key and identifier. The clone sees
        every secret of its source's TPM, BitLocker's key and Hello's included.
      - **Replace:** a new TPM. BitLocker, where on, asks for its recovery key, and Hello, passkeys and work or school
        keys must be set up again, as ADR-0117 says for an import.
    - `vm_clone` takes `tpm` with the same two values, required for such a source. A throwaway run's clone and a CI
      slot's ([ADR-0184](0184-ci-jobs-in-throwaway-clones.md)) copy, as today: each lives as long as its job.
    - **A roaming machine** is cloned by its holder alone, into a machine of this Mac that doesn't roam.
18. **Finding what changed.**
    - **The receiver** compares the new manifest's chunk IDs with the index of the last checkpoint this Mac sent or
      received, and reads no disk, as desync does with a seed's index.
    - **The sender's baseline** reads and hashes every disk of the checkpoint's snapshot, skipping holes with
      `SEEK_DATA`, finds chunks of zeros by content ([ADR-0053](0053-disk-image-cloning-and-compaction.md)), and
      compares with the index before.
    - **The engine's dirty bitmap,** an optimisation for machines on OSMates' engine:
      - One bitmap per disk, a bit per chunk since the last checkpoint, with a clean flag written at a clean stop. The
        engine sees every write and deallocation ([ADR-0075](0075-disks-give-freed-blocks-back.md)); a deallocation
        marks its chunk.
      - It is void after an unclean stop, a worker's crash, a disk growth
        ([ADR-0088](0088-growing-machine-disks-and-guest-volumes.md)), a revert, a clone or a change of its format,
        as QEMU marks a persistent bitmap `inconsistent`. A void bitmap means a baseline.
      - The chunks it marks are hashed again; one that became all zeros takes the zero ID.
      - It is checked against digests: during the beta, every Nth checkpoint also runs the baseline and compares, and a
        chunk the bitmap missed is a bug that holds the release.
    - **Linux on Virtualization.framework** always takes the baseline, since the framework reports no writes.
    - **Progress** is estimated in bytes from `ATTR_CMNEXT_PRIVATESIZE`.
19. **Linux.**
    - `machine-identifier.bin` (`VZGenericMachineIdentifier`) travels from the bundle, since a snapshot doesn't hold it
      (ADR-0064).
    - The `instance-id` is the identifier ([ADR-0015](0015-linux-machines-from-cloud-images.md)) and stays, so
      cloud-init doesn't treat the first boot on the other Mac as a first boot, and the SSH host keys stay.
    - `/etc/machine-id` and the DHCP DUID are on the disk and go with it.
    - A Linux machine has no `tpm/` and no VM Generation ID.
20. **Edition and code.**
    - Roaming is `EditionFeature.machineRoaming`, "Moving machines between Macs", in Pro, through `editions.require` on
      each Mac that takes.
      - `roam enable`, a take and a take-over are `add`.
      - A checkpoint is `keep`, which the feature keeps after a lapse (`keepsWhatIsSet`), as proxy credentials do.
      - A release and `roam disable` are `remove`.
      - Adding a store, joining and approving need nothing, so a Mac whose Pro lapsed can still hand its machines back.
    - The TPM's sealing, the recovery key, `vm authorize` and the clone's choice are in every edition, a build from
      source included.
    - Its code is MIT, here. The gate is the client's: a patched build roams, as ADR-0164 point 6 allows.
21. **osmatesd's bundle and profile.**
    - **The wrapper:** `Contents/Helpers/osmatesd.app`, its program `Contents/MacOS/osmatesd`, its bundle ID
      `com.osmates.OSMates.Daemon`, the signing identifier osmatesd has today, so the requirement each XPC peer makes
      of it stays.
    - **The App ID** `com.osmates.OSMates.Daemon` has Enhanced Security and Keychain Sharing, and its Developer ID
      profile is `OSMates Daemon Developer ID`. osmatesd claims `keychain-access-groups` with its own group alone, and
      no iCloud entitlement.
    - **Its launch path:** the BundleProgram of `com.osmates.OSMates.Daemon` and `com.osmates.OSMates.Login` becomes
      `Contents/Helpers/osmatesd.app/Contents/MacOS/osmatesd` (ADR-0093 point 4, ADR-0123 point 3), its rpath
      `@executable_path/../../../../Frameworks` as the worker's ([ADR-0220](0220-shared-framework-and-arm64e-helpers.md)
      point 3), and the audit trail's `verify` filters on the new path
      ([ADR-0098](0098-persistent-audit-trail-with-hash-chains.md) point 9). An update from `v0.7.0-beta.1` is
      measured (measurement 10).
    - **Releases:** every release `make release` builds embeds the profile, on either channel. Before building, it stops
      unless exactly one installed profile has that name and it is a Developer ID profile of team D7HJ5TFYCU for that
      App ID, not expired, allowing Enhanced Security's entitlements and the access group, with the certificate of the
      keychain's Developer ID Application identity. After the export it stops unless osmatesd embeds it and claims the
      group. No bundle other than the app, the worker and osmatesd carries a profile. The release job installs it from
      the secret `DAEMON_PROVISIONING_PROFILE` ([ADR-0230](0230-releases-built-and-hosted-on-github.md) point 3).
    - **Debug builds and builds from source** carry no entitlement that needs a profile, as macOS refuses to launch them
      otherwise, and keep software keys (point 15).
    - **Its Secure Enclave.** With its profile, osmatesd has the Secure Enclave that ADR-0212's amendment of 2026-11-30
      puts the DPoP key in. Without one, as ADR-0199 says, it has none, and the DPoP key is a software key, as ADR-0212
      has for a Mac without a Secure Enclave.
    - **osmatesd's login keychain items** (the account's refresh token and DPoP key) name its old path in their access
      lists. Measurement 10 says whether the new path reads them. One that doesn't read signs the Mac out here alone, as
      ADR-0212 already has it.
    - Moving those items to the data protection keychain, which ADR-0212 set aside for lack of a profile, is left to its
      own decision.
22. **The command line.** Names are provisional and land with the first pull request. Each is a job with progress,
    cancel, resume and `--json` where it takes time.
    - **Stores:** `osmates roam store add <name> --endpoint <url> --region <region> --bucket <bucket> [--prefix
      <prefix>] --access-key-id <id>`, `roam store test <name>` and `roam store remove <name>`.
    - **Machines:**
      - `roam enable <machine> <store>`: the first checkpoint, with this Mac as holder;
      - `roam checkpoint <machine>`, `roam release <machine>`, `roam take <roamingID|name> [<name>]` and
        `roam take-over <roamingID|name>`;
      - `roam status [<machine>] [--json]`: this Mac's roaming machines, and the machines of its stores it can open;
      - `roam disable <machine>`: the machine leaves the store and stays here as a machine that doesn't roam;
      - `roam checkpoint-at-shutdown on|off`.
    - **Macs:** `roam devices [--json]`, `roam devices approve <id>`, `roam devices remove <id>` and
      `roam join <store> --recovery-key`.
    - **Every edition:** `osmates recovery-key create`, `osmates vm authorize <machine> --recovery-key` and
      `osmates vm clone <machine> <name> --tpm copy|replace`.
    - A recovery key is read from standard input, or the terminal without echo, never from an argument.
    - The trail records the store's name, the `roamingID`, the generation and the manifest's digest, never a secret.
23. **The app.** In the second pull request.
    - **The library:** "On this Mac", "On <Mac> since <time>" or "Released" beside a roaming machine. Start is disabled
      on a Mac that doesn't hold it, and its help names the holder.
    - **The Machine menu:** Checkpoint Now and Release…. **The File menu:** Take Machine….
    - **The take-over alert** names the last checkpoint, its time and the fork it makes.
    - **Settings > Roaming:** the stores and their tiers, the approved Macs with their fingerprints, and "Checkpoint
      when the machine shuts down". **Settings > General:** the recovery key, in every edition.
    - **The clone sheet:** Copy or Replace for a machine with a TPM, with what each keeps.
    - **The Snapshots view** shows the origins `checkpoint` and `pulled`.
24. **Agents.**
    - `vm_list`, `vm_info` and `vm_snapshots` give a roaming machine's holder and generation, read-only.
    - `vm_clone` takes `tpm` (point 17).
    - Every roaming request, the recovery key and `vm authorize` are the person's: `AgentOperation.classify` refuses
      them to an agent's session, and no paired Mac's session sends them. No tool is added.
25. **History.**
    - The store keeps the newest 7 checkpoints of each machine as recovery points, a setting.
    - Only the holder deletes, after a checkpoint that succeeded:
      1. It follows each manifest's digest of the one before from the pointer, without listing.
      2. It deletes the manifests past the 7, and the key protectors of epochs no kept manifest uses.
      3. It lists `chunks/` and `files/` and deletes each object no kept manifest names that is older than 24 hours.
    - The 24 hours are Kopia's `PackDeleteMinAge`: a checkpoint still being sent by a holder that just lost the lease
      keeps its objects.
    - No provider lifecycle rule deletes: the provider can't tell which objects a manifest names.
26. **Errors** ([ADR-0104](0104-shared-errors-and-recovery-actions.md)): `ServiceError.roaming(RoamingProblem)`.
    - **The store:** `storeLacksConditionalWrites`, `storeIsPublic`, `storeRefused(reason)` and `storeUnavailable`.
    - **The lease:** `leaseHeld(holder:since:)`, `leaseLost`, `notHeld`, `rollbackRefused` and `manifestTooNew`.
    - **Macs and keys:** `deviceNotApproved`, `rosterRollback`, `notARecipient` and `recoveryKeyInvalid`.
    - In every edition, outside `roaming`: `tpmKeyUnavailable`, and `tpmChoiceRequired` for a clone of a machine with a
      TPM that names neither choice.
27. **Measurements.** This decision is accepted once main implements it and these results are recorded here.
    1. **Providers:** the write probe, its race included, on Amazon S3, R2, Tigris, Scaleway, OVHcloud, IDrive e2,
       Wasabi, Hetzner, Storj, Backblaze B2, DigitalOcean Spaces, Google Cloud Storage's S3 endpoint and MinIO AIStor.
       Also whether an R2 write that timed out committed, and how OVHcloud takes a quoted ETag. Free tiers first; a paid
       provider waits for the maintainer's approval. Sets the tiers and the guide.
    2. **Daily change by chunk size:** a Windows 11 machine in daily use, at least 3 weeks with a Patch Tuesday and an
       Optimize Drives run. Each working day: a snapshot, every disk hashed at 64 KiB, 1 MiB, 4 MiB and 32 MiB, the
       chunks that differ from the day before counted, and their bytes after LZ4. With System Restore's state, Fast
       Startup's and `hiberfil.sys`'s size. Sets the chunk size and what storage costs the person.
    3. **Activation across chip generations:** two Macs of different chip generations, a digital license linked to a
       Microsoft account, 10 moves, each with the activation state and whether the Activation troubleshooter was needed.
       Whether Windows roams, and what the guide says, is decided from it.
    4. **BitLocker, where on:** turned on, with msinfo32's PCR7 Configuration "Bound". 10 moves, one between two builds
       of OSMates with different firmware, and one `vm authorize` with the recovery key on a third Mac. Each recovery
       prompt recorded.
    5. **Hello and the Microsoft account:** the PIN and sign-in after each move, after a take-over, after a revert, and
       after `vm clone --tpm copy` and `--tpm replace`.
    6. **Entra:** a registered and a joined guest on a test tenant. The PRT, single sign-on and Intune's check-in after
       a move and after a take-over. Says whether the guide covers joined machines or OSMates refuses to roam them.
    7. **The bitmap:** point 18's comparison through the beta.
    8. **Time:** hashing and taking a 64 GiB disk in many extents.
    9. **libtpms across builds:** a checkpoint from a newer build taken by an older one is refused with
       `manifestTooNew`.
    10. **osmatesd's wrapper,** on macOS 26.4 and 27: a Secure Enclave key and a data protection keychain item made from
        the LaunchAgent with no app running; which accessibility works with the screen locked; whether the old login
        keychain items read from the new path; an update from `v0.7.0-beta.1` through the new bootstrap.
    11. **The sealed TPM state:** a version 1 machine converted, started and stopped 100 times, and a backup restored on
        another Mac with and without the recovery key.

    Contributors with two Macs are welcome to run measurements 3 to 6.

## Consequences

- One copy runs. The disks, the variable store and the TPM's state move as one, as TCG, Windows' license terms and
  Apple's rule on identifiers ask.
- A person who forgets to release takes over from the other Mac and gets the checkpoint of the guest's last shutdown.
  The old Mac's copy is a fork only when it ran the machine after that checkpoint.
- Without the store, the holder runs on and the other Mac waits.
- OSMates runs no server for roaming, pays nothing for it, and learns nothing of machines: ADR-0212 point 18 stands.
- The person makes a bucket, an access key per Mac and a recovery key, and pays the provider. At list prices R2 costs
  about 1.30 to 2 USD a month for 80 to 120 GB.
- The provider sees object names, sizes and times, random IDs, the store's request files, and the Mac names in the
  roster. Contents, chunk IDs and machine names are encrypted. A stolen store credential can delete or withhold, and
  can't read or forge: every manifest is signed by a Mac the roster names.
- Pro is checked on the Mac alone.
- Every Windows machine's TPM state is sealed, in Free too. A bundle restored from a backup or brought to another Mac
  needs the recovery key. Without it the machine needs a new TPM: BitLocker's recovery key where BitLocker is on, and a
  new Hello PIN, passkeys and work or school keys in every case.
- Plain TPM states made before this decision, in Time Machine and in copies, still unseal what the TPM sealed until the
  guest clears its TPM or changes those keys. The guide says so.
- Machines made from a template get a new TPM, and so do pulls of a template.
- Every Windows clone asks Copy or Replace, so a script that runs `vm clone` on such a machine needs `--tpm`.
- A checkpoint reads every disk until the bitmap holds. Linux on Virtualization.framework always does.
- How many bytes a day costs is unknown until measurement 2.
- Activation, Hello, BitLocker where on and Entra are not promised. Microsoft's support article for Windows 11 on
  Apple silicon Macs authorizes another product on M1 to M3 only.
- osmatesd moves once. The bootstrap of ADR-0093 changes once, and the account may need a new sign-in if its old items
  don't read.
- Removing a Mac sends every disk whole at the next checkpoint.
- A Mac outside a roaming machine's roster has to join before it can take it.

## Alternatives

- **A lease on `api.osmates.com`:** the bucket's conditional writes already fence. It adds the service and Cloudflare to
  every take, breaks ADR-0212 point 18, needs an epoch against a restore that sets generations back, and builds from
  source can't use it. It earns its place only for stores without conditional writes, or a server-side check of Pro.
- **Lease and chunks on OSMates' own R2:** a recurring cost against a Pro sold once, and OSMates would keep people's
  encrypted disks.
- **CloudKit now:** one Apple Account on both Macs, the person's iCloud quota, no build from source, no CI, and not
  proven from a LaunchAgent. Once roaming ships, a spike may add it as a second backend for two Macs on one Apple
  Account.
- **The pointer in CloudKit and chunks in S3:** two stores, for an atomic commit that create-only manifests named by
  digest don't need.
- **An OCI registry:** no conditional `PUT`. A manifest of 4 MiB chunks reaches the spec's 4 MiB limit. Registries stay
  the way for templates.
- **iCloud Drive:** no conditional write, no control of uploads, and evicted files.
- **A lease that expires:** a laptop asleep in a bag loses it, as restic 0.15.0's did.
- **The machine key in iCloud Keychain:** every device of the Apple Account gets it, and two Macs on two Apple Accounts
  can't share it.
- **A passphrase alone:** guessable, and CryptoKit has no password KDF.
- **The store's credential in iCloud Keychain, or one per person:** it reaches every device, removing a Mac revokes
  nothing, and two Apple Accounts can't share it.
- **The key protector in each manifest's header:** a newly approved Mac would wait for the holder's next checkpoint.
  A key protector per epoch, replaced with `If-Match`, lets the approver add it at once.
- **Approval through ADR-0151's pairing:** both Macs online on one network, and osmates-remoted in the path. A
  fingerprint compared by the person, or the recovery key, covers both cases with the store alone.
- **A short code exchanged through the store:** both Macs online at once, and another protocol.
- **A key transparency log:** for directories of strangers, not three Macs of one person.
- **COSE_Encrypt with HPKE, age, or a format of OSMates' own on RFC 9180:** COSE's HPKE profile is further from an RFC,
  age is no IETF standard, and an own format has no other reader. JWE is JSON, like the rest.
- **Encrypting only the TPM's state, `nvram.bin` and the manifest:** BitLocker is off on new machines, so the disk would
  go out plain. Keyed chunk IDs keep deduplication.
- **The keys in the app, called by osmatesd over XPC:** checkpoints happen at a guest's shutdown, when the app may not
  run.
- **A recovery key required at the first Windows machine:** a step for everyone, while the person who never changes Mac
  needs none.
- **A new TPM for every clone, or a copy for every clone:** each is wrong for half the clones. The person knows whether
  BitLocker and Hello should follow.
- **A new Linux machine identifier on each Mac:** the same machine keeps its identifier, and the lease already rules out
  two copies at once.
- **Keeping the VM Generation ID on a clean move:** a new one is cheap, and Microsoft's paper asks for one after an
  import or copy.
- **Automatic release at each shutdown:** the holder couldn't start its machine the next morning offline.
- **32 MiB uncompressed ranges:** outside common practice, and unmeasured for a Windows desktop.
- **zstd:** a dependency for little gain, since zeros are most of what compresses.
- **Content-defined chunking:** a block device doesn't shift its contents.
- **An ASIF overlay per checkpoint:** ADR-0053 turned overlays down.
- **`F_LOG2PHYS_EXT` to find changed extents:** its meaning isn't documented.
- **aws-sdk-swift:** SwiftNIO in osmatesd.
- **The TPM's sealing and the clone's choice in ADRs of their own:** the maintainer chose one decision, since the same
  key protector serves the TPM at rest, backups and roaming.
- **Azure Blob or Google Cloud Storage's own API:** a second protocol, for later if someone asks.

## Amendments

This decision amends, each in a dated line of its own Amendments section:

- [ADR-0014](0014-machine-bundles.md) point 2: a bundle holds `key-protector.json` and, while it roams, `roaming/` with
  its index and dirty bitmaps; `config.json` gains `roaming`, which `forImage()` leaves out.
- [ADR-0033](0033-clones-and-runs.md) point 1: a clone of a machine with a TPM copies or replaces it as asked, a clone
  of a template has none, and a run's clone copies.
- [ADR-0036](0036-mcp-surface.md): `vm_clone` takes `tpm`; `vm_list`, `vm_info` and `vm_snapshots` give a roaming
  machine's holder and generation.
- [ADR-0051](0051-firmware-trust-setup-and-tpm-state.md) points 4 and 5: the state file's version 2 is sealed with
  `tpmKey`, and the checks open it first.
- [ADR-0064](0064-hypervisor-memory-and-suspend.md) point 13: a Windows machine gets a new generation at each take.
- [ADR-0079](0079-snapshots-and-machine-settings.md) points 1, 2 and 3: the origins `checkpoint` and `pulled`, a take's
  revert without a save first, and retention per origin for both.
- [ADR-0093](0093-daemon-updates-restore-running-machines.md) point 4: osmatesd's BundleProgram moves into its bundle.
- [ADR-0098](0098-persistent-audit-trail-with-hash-chains.md) points 2 and 9: the trail records roaming's events, and
  `verify` filters on the new path.
- [ADR-0123](0123-machine-start-at-login.md) point 3: the login job's BundleProgram moves too.
- [ADR-0161](0161-templates-for-new-machines.md) points 2 and 4: making a template drops the TPM, and its machines get
  new ones.
- [ADR-0164](0164-free-pro-and-team-editions.md) points 2, 9 and 12, and [ADR-0238](0238-free-for-every-use.md)
  point 3: `machineRoaming` joins Pro, with its gates.
- [ADR-0186](0186-templates-through-oci-registries.md) point 2 and its consequence on a Windows image's TPM: a push
  never carries `tpm/`.
- [ADR-0191](0191-usb-devices-of-the-mac-in-virtualization-machines.md)'s consequence on the release's checks and
  [ADR-0212](0212-account-sign-in-and-entitlements.md)'s context and amendments of 2026-11-29 and 2026-11-30: osmatesd
  has a profile and the Secure Enclave.
- [ADR-0220](0220-shared-framework-and-arm64e-helpers.md) point 3: osmatesd's rpath is the worker's.
- [ADR-0230](0230-releases-built-and-hosted-on-github.md) point 3: the secret `DAEMON_PROVISIONING_PROFILE`.
