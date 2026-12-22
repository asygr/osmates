<img src=".github/images/icon.png" width="96" height="96" alt="OSMates icon">

# OSMates

OSMates runs Windows 11, Linux and macOS virtual machines on Apple silicon Macs. Use them from a native app or the
command line, or let an AI agent work in one over MCP.

Windows runs on a virtual machine engine written in Swift for this project, on Apple's public Hypervisor framework.

```sh
brew install --cask osmates
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/images/showcase-dark.jpg">
  <img src=".github/images/showcase-light.jpg" alt="Windows 11, Omarchy and macOS machine windows in OSMates.">
</picture>

## What it does

- Installs Windows 11 from Microsoft's Arm64 ISO, with setup and sign-in done for you.
- Downloads Linux images and checks their signatures. Installs macOS from Apple's restore image.
- Runs Direct3D 12 and older, and Vulkan, on your Mac's GPU in Windows machines.
- Takes snapshots, with memory or disks alone, and reverts to them.
- Keeps machines running when you quit the app.
- Runs programs and copies files in a machine through a guest agent.
- Gives an AI agent a machine to see and use, once you allow it. Its tools run programs in the machine, never on your Mac.

## Requirements

You need macOS 26.4 or later on a Mac with Apple silicon.
USB devices in machines, 3D acceleration and Secure Boot for Linux on Apple Virtualization, and unattended setup of
macOS machines need macOS 27.
See [system requirements](https://osmates.com/docs/requirements) for memory and disk space.
Windows needs your own license.

## Get OSMates

OSMates is in beta. It's early. Expect bugs.

Install it with Homebrew as above, or download the disk image from
[Releases](https://github.com/osmates/osmates/releases) and follow the [installation guide](https://osmates.com/docs/install).
Read [what isn't there yet](https://osmates.com/docs/not-yet) and the
[known issues](https://osmates.com/docs/known-issues) before you start.

You can also [build OSMates from source](#build-from-source).

## Quick start

Open OSMates once to register its background service.
In Settings > Command Line, turn on **osmates in Terminal** and **Add ~/.local/bin to the PATH**.
Then open a new Terminal window.

Try a command in a Debian machine:

```sh
osmates vm create dev --image debian-13
osmates vm start dev --wait agent
osmates vm exec dev -- uname -a
osmates vm stop dev
```

To use the app instead, choose Create Debian Machine in the welcome window.
[Connect an AI agent](https://osmates.com/docs/agents) when you're ready to give it work.

## Free, Pro and Team

OSMates Free is for any use, work included, and needs no account.
This repository holds all of OSMates, Pro's features included, except one private package, `Packages/OSMatesEdition/Pro`, which signs in to the account that sets each Mac's edition.
The official app from osmates.com adds it.
[Choose an edition](https://osmates.com/docs/editions) says what Pro and Team add.

A build from source has no account and sends nothing.
Before OSMates 1.0, it runs everything. From 1.0, it runs as Free.
Free runs every system, with snapshots, clones, shared folders, networks, remote connections, and agents over the
command line and MCP.

## How it works

There are two engines behind one app:

- **The OSMates engine** runs Windows, FreeBSD and, if you choose it, Linux. It uses Hypervisor.framework for the CPUs
  and implements the rest in Swift: virtio devices, NVMe, USB, a TPM 2.0 through libtpms, Secure Boot, snapshots. The
  firmware is EDK2. No QEMU code runs.
- **Apple Virtualization** runs macOS, and Linux by default.

Each machine runs in a process of its own, so a crash takes one machine with it.
A background service, `osmatesd`, starts them, and the app, the command line and agents are its clients.

In Windows, 3D goes from a Microsoft-signed virtio GPU driver, made by the viogpu-wddm project, to a sandboxed process
on your Mac. There, DXMT draws Direct3D with Metal, and Mesa's KosmicKrisp draws Vulkan.
OSMates carries its own forks of DXMT, Mesa and virglrenderer.

The [architecture overview](docs/architecture.md) shows how the parts fit, and the
[threat model](docs/threat-model.md) says what each one trusts.

## How this is built

Coding agents write most of the code and docs in this repository. The maintainer decides what gets built and how it
should behave.

You can check the work:

- [Decision records](docs/adr/README.md): what was chosen, what was measured, and what was turned down.
- [Tests](docs/development/testing.md): unit tests on every pull request, and fuzz targets for the parsers that read
  data from guests.
- [Guest tests](docs/development/guest-tests.md): suites that drive real Windows, Linux and macOS machines.

## Build from source

You need an Apple silicon Mac with macOS 27, Xcode 27.1 or later, [rustup](https://rustup.rs), Homebrew, and an Apple
Account in Xcode.
The first build also makes libtpms and the 3D renderers, which takes a while and up to 30 GB of free disk.

```sh
git clone https://github.com/osmates/osmates.git
cd osmates
brew install autoconf automake libtool meson ninja cmake pkgconf python@3.14 llvm spirv-llvm-translator spirv-tools bison
xcodebuild -downloadComponent MetalToolchain
```

Tell the build to sign with your team, as [Signing](docs/development/setup.md#signing) shows. Then build and open it:

```sh
make build
open .build/xcode/Build/Products/Debug/OSMates.app
```

Your build runs machines on both engines. It can't pass your Mac's USB devices to one, since that entitlement needs the
OSMates team's profile.
[Building](docs/development/building.md) lists the make targets, and the [development docs](docs/development/index.md)
cover testing and releases.

## Read the docs

Read the [user guide at osmates.com/docs](https://osmates.com/docs).
Its source is [osmates/docs](https://github.com/osmates/docs).
The [command-line guide](https://osmates.com/docs/cli) covers scripting, and
[Why OSMates](https://osmates.com/docs/why-osmates) links the source behind each claim.

## Ask a question or report a problem

Ask how to do something in [Q&A on GitHub Discussions](https://github.com/osmates/osmates/discussions/categories/q-a).
Search it first, since someone may have asked already.
Report a bug or request a feature in [GitHub issues](https://github.com/osmates/osmates/issues/new/choose).
Beta testers can also [post in the feedback forum](https://osmates.com/docs/report-a-problem).

Report a vulnerability privately, as [SECURITY.md](SECURITY.md) explains. Never in a public issue or discussion.

## Contribute

Read [Contributing](CONTRIBUTING.md) before you open a pull request.
Every commit needs a sign-off under the Developer Certificate of Origin: `git commit -s` adds it.
Follow the [Code of Conduct](CODE_OF_CONDUCT.md) in issues and reviews.

## License

The code is under the [MIT License](LICENSE). A build you make from it is yours under that license.
The copyright holder, TablePro, is the name OSMates' maker publishes apps under.
The official app from osmates.com adds a private package under the [OSMates License Agreement](docs/legal/eula.md).
The MIT License doesn't cover the OSMates name and icon. [TRADEMARKS.md](TRADEMARKS.md) says how you may use them, and
that a build you share needs a name and icon of its own.
See [third-party licenses and notices](ThirdParty/README.md#licenses-and-notices) for the components OSMates includes
and downloads.

The picture above is used with permission from Microsoft. Microsoft and Windows are trademarks of the Microsoft group
of companies. Mac and macOS are trademarks of Apple Inc., registered in the U.S. and other countries and regions.
Linux® is the registered trademark of Linus Torvalds in the U.S. and other countries.
