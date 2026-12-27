# Set up a development Mac

Install the tools and configure signing before you [build OSMates](building.md).

## Requirements

You need macOS 27 on an Apple silicon Mac, where every suite runs, Xcode 27.1 or later with Swift 6.4, [rustup](https://rustup.rs) for the guest agent, and
autoconf, automake and libtool (`brew install autoconf automake libtool`), with which the first build makes libtpms
for the engine's TPM ([ADR-0022](../adr/0022-hypervisor-tpm.md)). The first build downloads llvm-mingw, about
125 MB, into `.build/` to link the agent for Windows; `make lint` fetches it too, since the agent's build script
compiles its version resource with llvm-mingw's `windres` and takes the product version from `MARKETING_VERSION` in
`Configs/Shared.xcconfig`
([ADR-0089](../adr/0089-windows-agent-versioning-and-signing.md)). It also downloads WinFsp's 2 MB installer into
`.build/winfsp` and checks its SHA-256 against `ThirdParty/winfsp/component.json`, and six Debian packages, about
8 MB, into `.build/linux-sysroot.download`, against which llvm-mingw's clang builds the PipeWire helper the Linux agent
carries; `make lint` builds it too ([ADR-0246](../adr/0246-wayland-screens-through-the-screencast-portal.md)). The
firmware of Android machines, U-Boot, is built with llvm-mingw's clang from its fork's source, 25 MB, and with GNU make
4.4.1, 2 MB, which the build makes for itself in `.build/u-boot`. Formatting uses
`xcrun swift-format` from the Xcode toolchain and `cargo fmt`. Package dependencies are resolved by Xcode and
SwiftPM, and the agent's by Cargo from `osmates-agent/Cargo.lock`; rustup installs the Rust toolchain that
`osmates-agent/rust-toolchain.toml` pins on first use.

The first build also makes the [renderer of accelerated Linux guests](building.md#renderer-for-accelerated-linux-guests).
It needs Xcode's Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`), up to 30 GB of free disk and these
tools:

```sh
brew install meson ninja cmake pkgconf python@3.14 llvm spirv-llvm-translator spirv-tools bison
```

The [SDKs and integrations](testing.md#sdks-and-integrations) need their own tools, and no Mac
([Change the SDKs or docs without a Mac](../../CONTRIBUTING.md#change-the-sdks-or-docs-without-a-mac)): Python 3.9 or
later for `sdk/python`, Python 3.11 or later for `integrations/hermes`, Node 22.18 or later for `sdk/typescript`, and
Ruby 2.6 or later for `integrations/vagrant`. `make test` runs the Python SDK's tests with the `python3` on your
PATH, and skips the others when their tool is missing. `make lint` checks the schemas with Python 3.11 to 3.14 and
skips the link check without lychee and the shell check without ShellCheck (`brew install lychee shellcheck`).

## Signing

`make build` signs every program with the development team `Configs/Shared.xcconfig` names, which is OSMates' own. To
build with yours, put your team in `Configs/Local.xcconfig`, which git ignores:

1. Add your Apple Account in Xcode > Settings > Accounts, select your team, click Manage Certificates and add an Apple
   Development certificate. A free account's Personal Team should do, since nothing here needs a provisioning profile,
   but we've only built with a paid one.
2. Read your team's identifier, ten letters and digits, from the certificate:

   ```sh
   security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject -nameopt multiline | grep organizationalUnitName
   ```

3. Write the file, with your identifier in place of `ABCDE12345`:

   ```sh
   cat > Configs/Local.xcconfig <<'EOF'
   DEVELOPMENT_TEAM = ABCDE12345
   OSMATES_WORKER_ENTITLEMENTS = OSMatesWorker/OSMatesWorkerWithoutUSB.entitlements
   EOF
   ```

That build runs machines on both engines. Its worker leaves out `com.apple.developer.accessory-access.usb`, the one
entitlement that needs a provisioning profile, and only the OSMates team can make one for the `com.osmates`
identifiers ([ADR-0191](../adr/0191-usb-devices-of-the-mac-in-virtualization-machines.md)). So it lists none of your
Mac's USB devices, and every other feature works.

Quit the official app before you open your build. Both use the same identifiers, the same background service and the
same library in `~/Library/Application Support/OSMates`, and macOS keeps the signature of the copy that registered
the service first:
[The daemon runs another copy](troubleshooting.md#the-daemon-runs-another-copy) says how to switch between them.

Without any certificate, `make check` runs lint and the unit tests, and
`make build XCODEBUILD_FLAGS=CODE_SIGNING_ALLOWED=NO` builds every program, as CI does. That build can't run machines.

The OSMates team's own builds get the worker's profile from Xcode, which `make` lets it make with
`-allowProvisioningUpdates`. A release signs with Developer ID instead: see [Credentials](releasing.md#credentials).

See also: [Development docs](index.md), [Troubleshooting](troubleshooting.md).
