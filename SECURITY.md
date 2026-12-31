# Security

AgentSignal runs next to your agents' logins, so security reports are welcome and taken seriously.

## Reporting a problem

Please report it privately: on GitHub, open the repository's **Security** tab and click
**Report a vulnerability**. Don't open a public issue for it.

Say what you found, how to reproduce it, and which version you use (Settings shows it, or the
release you downloaded). Please don't include real login tokens, `data.json` or other personal data.

You'll get an answer within a week. Fixes go into the next release, and the release notes credit
you unless you'd rather not be named.

## What counts

Anything that breaks one of the promises in [Privacy and safety](docs/privacy.md), for example:

- a network request outside the checks listed there, or one that changes something on a server;
- a login token being saved, logged, refreshed (other than by Claude Code or Codex itself, when you pick **Hard refresh** or, for Claude, while a cloud session is going)
  or sent anywhere other than its own service;
- a hook that can block or break an agent, or run something other than AgentSignal;
- the Allow or Deny buttons answering a prompt they weren't clicked for;
- an update installing anything not signed by AgentSignal's developer;
- AgentSignal changing a file it doesn't list in "What it changes on your Mac".

## Checking a download

Each release lists the DMG's SHA-256 checksum, and a `.sha256` file is attached next to it. Check
yours with `shasum -a 256 AgentSignal.dmg`. The app and DMG are signed with an Apple Developer ID
and notarized by Apple. To run only code you've read, [build it yourself](README.md#build-from-source).

## Supported versions

Only the latest release gets fixes.
