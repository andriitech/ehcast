<h1 align="center">
  <img src="docs/images/icon.svg" alt="Ehcast app icon" width="128" height="128"><br>
  Ehcast
</h1>

<p align="center">
  A native macOS launcher, hardened. Polite, eh? Not to untrusted code.
</p>

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/MACOS-26%2B.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;logo=apple" /><img alt="macOS 26 or later" src="https://shieldcn.dev/badge/MACOS-26%2B.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;logo=apple" /></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/SWIFT-6.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;logo=swift&amp;valueColor=F87171" /><img alt="Swift 6" src="https://shieldcn.dev/badge/SWIFT-6.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;logo=swift&amp;valueColor=D52B1E" /></picture>
  <a href="LICENSE"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/LICENSE-AGPL--3.0.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;logo=lu:Scale" /><img alt="License: AGPL-3.0" src="https://shieldcn.dev/badge/LICENSE-AGPL--3.0.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;logo=lu:Scale" /></picture></a>
</p>

Ehcast is a security-hardened fork of [Tinycast](https://github.com/abue-ammar/tinycast). You get the
same launcher: apps, clipboard history, snippets, window management, AI chat and Raycast
extensions. The difference is that it trusts less.

## The deal

<p align="center">
  <img src="docs/images/pick-two.svg" alt="The pick-two triangle: Security, Privacy, Convenience. Ehcast sits on the Security–Privacy edge." width="560">
</p>

You know the triangle. Security, privacy, convenience: pick two. Ehcast picks the first two and
says sorry to the third, the way a Canadian would after you bumped into them.

So expect more questions and fewer shortcuts:

- **It asks first.** Deep links, MCP tool calls and imported commands show you what they will run
  before they run. "Always allow" stays with the source you gave it to.
- **Extensions stay in their lane.** Installs can't write outside their folder, names can't clash,
  and secrets go to the Keychain, not plain files.
- **It doesn't pretend to be Raycast.** The hardened build leaves `raycast://` links to Raycast and
  answers only its own scheme.
- **No surprise updates.** It never pulls a build from anywhere on its own. You build it, you
  ship it to yourself.

If a prompt feels like one too many, that's on purpose. Sorry, eh.

## Credit where it's due

Ehcast stands on the shoulders of [Tinycast](https://tinycast.dev) by
[Abue Ammar](https://github.com/abue-ammar) and its contributors. All the good parts are theirs; the
extra locks are ours. If Ehcast earns a spot on your Mac, please
[support the original project](https://tinycast.dev/support).

Licensed under the [AGPL-3.0](LICENSE), same as upstream.
