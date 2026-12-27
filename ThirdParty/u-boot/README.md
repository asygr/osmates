# U-Boot

The firmware an Android machine starts from. It checks the machine's signed boot images and starts their kernel.
OSMates builds it from its fork, <https://github.com/osmates/u-boot>
([ADR-0183](../../docs/adr/0183-third-party-changes-in-forks.md)), and carries it as a file of its own,
`AndroidFirmware/u-boot.bin`, which it copies into the machine's memory and links into nothing.
`scripts/build/build-u-boot.sh` downloads GitHub's archive of the commit `component.json` names, checks its SHA-256 and
builds it with llvm-mingw's clang and lld, for QEMU's arm64 machine with the three configuration fragments Google
builds for its virtual devices: Android Verified Boot, the Android boot command, boot configuration, virtio disks and
the public half of AOSP's test key. The same commit gives the same bytes, dated by the commit.

- Upstream: `platform/external/u-boot` of the Android Open Source Project, `u-boot-mainline` at `9d63f7b17f69`
  (2026-08-17). It is the commit in the U-Boot of Google's host package for Android build 17174557, whose version
  string names it. U-Boot's own releases, v2026.10 included, lack what an Android machine's disks need: the boot
  command with verified boot and boot configuration, `env verified_import` for a signed environment, and verified boot
  data on a second disk. AOSP signs neither commits nor tags, so the commit and the archive's SHA-256 are the check.
- Fork: `main` mirrors upstream's `u-boot-mainline`. `osmates` adds, each commit signed:
  - `1bcbac6b46e0` takes libfdt into the tree: dtc's `libfdt` at `6ab7e35a241f`, unchanged, where upstream has a link to
    another repository beside it.
  - `e10208cbb47c` writes `lib/libxbc` anew under GPL-2.0-or-later. It puts the boot configuration's parameters and
    trailer behind the initrd, as Linux's `bootconfig.rst` describes them. Upstream links to a file under Apache-2.0,
    which can't be combined with U-Boot's GPL-2.0-only files.
- License: the binary is GPL-2.0-only, as some of the files it compiles are, with parts under BSD-2-Clause, BSD-3-Clause
  and MIT; `component.json` says which. `COPYING` is the source's `Licenses/gpl-2.0.txt`, and the other three texts have
  their names there, all unchanged. Each release puts the source beside its disk image, as
  `u-boot-e10208cbb47c-source.tar.gz` ([License policy](../README.md#license-policy)). The fork keeps every commit a
  release built under a `pinned/<commit>` tag.

## Updating

Take the commit that a newer host package's U-Boot names in its version string. In a clone of the fork with upstream
as the remote `upstream`:

```sh
git fetch --all
git push origin upstream/u-boot-mainline:main
old=$(git rev-parse origin/osmates)
git tag -s "pinned/$old" "$old" -m "osmates before the rebase onto upstream"
git push origin "pinned/$old"
git switch -C osmates origin/osmates
git rebase <commit>
git push --force-with-lease origin osmates
```

- `libfdt` is dtc's at the commit `kernel/superproject`'s `u-boot-mainline` names for that time.
- In OSMates, set `version` and `sourceArchive.commit` to the new head, both URLs to
  `https://github.com/osmates/u-boot/archive/<head>.tar.gz`, both `sha256` to the archive's digest
  (`curl -fsSL <url> | shasum -a 256`), `sourceArchive.name` to its first 12 digits and `fork.upstream.commit` to
  upstream's commit. Compare the license files with the source's, then run
  `scripts/build/build-u-boot.sh .build/u-boot-out` and start an Android machine with it.
