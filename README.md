# Askesis

A Mac app for stepping away from social media. It gives your accounts new passwords you never see, and keeps them until a day you choose.

> From the Greek ἄσκησις, "exercise, training": self-discipline, built by holding back from what is quick and easy.

**Status:** personal project, early, not independently audited. Apple silicon, macOS 14 or later.

## What it does

- **Makes passwords you never see.** You copy and paste them; the app never shows them.
- **Saves them encrypted.** AES-256-GCM, with a key held by the Mac's Secure Enclave and released by Touch ID. A recovery key, shown once, goes on paper.
- **Seals them, if you want.** By date (nobody can open it earlier, you included), by a puzzle that takes days of computing, or both.
- **Keeps copies** on this Mac, in Documents and in iCloud Drive. Nothing sealed is ever deleted, only archived.

## How sealing works

| Seal | How it opens |
|---|---|
| **Date** | Timelock encryption with [drand](https://drand.love), a public randomness network. The missing piece of the key is only published at that time, so changing the clock does nothing. |
| **Puzzle** | An RSW time-lock puzzle: a long chain of squarings that can't be split between computers. |
| **Both** | The date, with the puzzle as a way in if drand ever disappears. |

A sealed password is also encrypted with your own key, so when the date comes it still takes Touch ID or the recovery key.

## Limits worth knowing

- Lose both the Mac and the paper key, and the passwords are gone.
- Account names and email addresses are **not** encrypted.
- An account can still be reset through its email or phone number. Remove the phone number and seal the mailbox too.
- The Mac app is signed locally, not notarized.

## Build

You need Apple's Command Line Tools (`xcode-select --install`) and [Go](https://go.dev) for drand's `tle`.

```bash
GOBIN="$PWD/bin" go install github.com/drand/tlock/cmd/tle@v1.2.0
./social-lock install
```

This compiles the app and puts it in Applications.

## Tests

They use throwaway folders and accounts, and never touch real passwords. The Mac needs to be awake and online, because drand is a network.

```bash
swiftc -O -swift-version 5 sociallock/app/VaultCrypto.swift sociallock/app/Crypt/main.swift -o bin/askesis-crypt
for t in protect safety dates ui e2e; do python3 tests/test_$t.py; done
```

## Layout

| Path | What |
|---|---|
| `sociallock/core.py` | Vaults, timelock, puzzles, copies |
| `sociallock/plain.py` | Encrypted saved passwords, recovery key |
| `sociallock/ui.py` | The private pipe between the app and the engine (no network port) |
| `sociallock/app/` | The SwiftUI app |
| `tests/` | End-to-end checks |
