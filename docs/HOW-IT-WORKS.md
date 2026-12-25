# How it works

## Two kinds of seal

| Seal | How it opens |
|---|---|
| **Date** (default) | Timelock encryption with [drand](https://drand.love), a public randomness network run by independent organisations. The value that completes the key is only published at that time. A puzzle as long as the lock always comes with it, as a way in if drand ever disappears. |
| **Puzzle only** | An RSW time-lock puzzle: a long chain of squarings that can't be split between computers. It counts days of computing, not days on the calendar. No drand. |

**The archive.** Every lock with a puzzle leaves a copy of it in `Askesis/Archive/Puzzles` in Documents, iCloud Drive and your backup folders, sorted into Passwords, Mac, iPhone and iPad. Open it from the menu bar: File, Open Archive. Askesis never removes anything there. A copy opens no sooner than the lock: it takes the same computing. A plain timer has no puzzle, and a lock held by another tool isn't copied. Older seals may have a date and no puzzle; they open as before.

A puzzle starts only when you ask, and the Mac works on it in the background. Next to it is a timer: **Pause** keeps everything, **Stop** sets the timer back to zero but keeps the work, and **Reset** throws the work away.

You can also keep a password unsealed: encrypted, copied when you need it, never shown.

## Encryption

- Saved passwords use AES-256-GCM. The key is wrapped by the Mac's Secure Enclave and released by Touch ID or the Mac's password.
- A second copy of that key is wrapped by a recovery key, which is shown once, for you to write on paper.
- Sealed passwords are encrypted with your key as well, so once the date comes they still need Touch ID or the recovery key.
- Copies live on the Mac, in Documents and in iCloud Drive, plus any folder you add. Archived seals are never deleted.
- There is no account, server or analytics. The app goes online for drand, to ask the App Store when you look up an app to block on an iPhone or iPad, and to ask GitHub for the latest version when you press Check for Updates and once a day while the app is open (untick that where it answers). Update then downloads it from there, checks it against the checksum GitHub lists and its own signature, and swaps the app. The app isn't signed with an Apple developer ID, so an update is as trustworthy as this GitHub account. During a YouTube lock, the filter talks to YouTube and nothing else.

## Limits

- Account names and email addresses are **not** encrypted.
- A password stays on the clipboard for up to 3 minutes while you paste it. If you save it somewhere else then, no seal can help.
- Sites can reset a password by email or phone. Remove the phone number, and seal the mailbox too.
- The puzzle is timed for a fast Mac using the fastest common software. Special hardware could be quicker.
- drand has to stay honest: if enough of its members worked together, they could open a date seal early.
- The app is signed locally, not notarized by Apple.

## The Mac tab

A profile is a list of apps, websites and YouTube rules. Locking it can't be undone before the time you chose, only made longer (5 minutes to 90 days).

| Seal | How it ends |
|---|---|
| None, just a timer | The service counts down and ends the lock. |
| By date | The key that ends it is time-locked with drand, like a password. The service opens it on the date. A puzzle as long as the lock is a way in too, if drand is gone. |
| By a puzzle only | The key is inside a puzzle as long as the lock. It starts when you ask. Making it longer adds a second puzzle, solved after the first; it takes both to open. |

- **One setup.** A small background service runs as root, because only root can block a site for every browser. macOS asks for your password; Askesis never sees it. You can remove the service in the same tab when no lock is on.
- **Websites** are blocked in `/etc/hosts`, below every browser and extension. Your own lines in that file stay.
- **Apps** are asked to quit, then closed whenever they open.
- **YouTube: Learning Only** sends YouTube through a filter on your own Mac. It plays videos that YouTube itself labels *Education* or *Science & Technology*, plus channels you allow, and hides the home feed and Shorts. "Music" closes music videos on YouTube too, by YouTube's label and by the title.
- **Adult Sites** puts a filter between every browser and the internet. The background service points this Mac's automatic proxy setting at a small proxy on your own Mac, which learns the name of a site before anything is encrypted or sent into a VPN. It asks Cloudflare's family service about the name (AdGuard's, if a network blocks that one), refuses adult sites, and sends Google, Bing and DuckDuckGo to their safe versions. It opens nothing that's encrypted, stores nothing, and needs no certificate.
  - **New browsers** are covered without being on a list. The service recognises a Chrome or Firefox engine inside an app, and looks every two seconds where it's connected. If that's anything but the filter, it cuts the connection. The third time within three minutes, it closes the browser.
  - **VPN apps** carry the filter's traffic like any other. **A proxy** in System Settings is used by the filter, so everything still goes through it. If it wants a login, your browser asks you for it and the filter passes it on, without keeping it. A VPN or proxy *inside* a browser counts as going around.
  - When the lock ends, your network settings are put back.
- **The certificate.** To read YouTube's labels the filter needs a certificate that your Mac trusts. It is made on your Mac, works only for `youtube.com` and `youtube-nocookie.com`, and the key that signed it is thrown away. The filter runs without any rights, and nothing it sees is stored or sent anywhere.

What it can't do:

- Someone with the Mac's admin password can stop it. It is a strong speed bump, not a wall.
- A VPN or proxy extension in a browser can go around it. So can your phone.
- A website is a list of names. Rare subdomains can be missing, and you can add them.
- YouTube's labels are chosen by whoever uploads the video, so some are wrong.
- The web filter only knows names of sites. It can't see what's on a page, so pictures on Brave Search or Yandex aren't filtered, and a site that shows other sites works until it's on the list.
- A browser that goes around the filter can load something in the seconds before it's cut off. Safari, and browsers built on it, follow this Mac's proxy setting but aren't watched.
- If neither family service can be reached, sites stay closed. That includes some Wi-Fi login pages.
- A proxy that is set with its own configuration file, or that wants a Windows (NTLM) sign-in, can't be used together with the web filter.

## The iPhone and iPad tabs

Experimental, and **not yet tested on a real supervised iPhone or iPad**. Each makes a profile that blocks the apps and websites you pick or type, until a time you choose. The device only obeys it when it's *supervised*, which means managed by an organization (you), and turning that on **erases it once**. The profile travels over your own Wi-Fi without encryption, for at most 10 minutes. Start with a 15-minute lock.

## Locked Now

Each of these tabs lists what's locked, until when, and whether a date or a puzzle seals it. To see locks that other tools hold there too, describe them in `other-locks.json`, next to the app's data. The format is at the top of `sociallock/others.py`. Askesis can't change or open those. If you tell it where a puzzle's progress is kept, it can work on the puzzle, and the tool that made the lock opens it afterwards.

## Build it yourself

You need Apple's Command Line Tools (`xcode-select --install`) and [Go](https://go.dev), for drand's `tle` and the two filters.

```bash
git clone https://github.com/krlberg/askesis && cd askesis
GOBIN="$PWD/bin" go install -trimpath -ldflags "-s -w" github.com/drand/tlock/cmd/tle@v1.2.0
(cd sociallock/tube && CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o ../../bin/askesis-tube .)
./social-lock install
```

That compiles the app and puts it in Applications.

## Tests

They use throwaway folders and accounts, a pretend hosts file and a throwaway app. They never touch real passwords, block anything on your Mac or close your apps. The Mac has to be awake and online.

```bash
swiftc -O -swift-version 5 sociallock/app/VaultCrypto.swift sociallock/app/Crypt/main.swift -o bin/askesis-crypt
for t in compiled protect offloaded safety dates archive ui e2e phone others mac mac_seals; do python3 tests/test_$t.py; done
(cd sociallock/tube && go test .)
```

## Where things are

| Path | What |
|---|---|
| `sociallock/core.py` | Seals, timelock, puzzles, copies |
| `sociallock/plain.py` | Encrypted saved passwords, recovery key |
| `sociallock/ui.py` | The private pipe between the app and the engine (no network port) |
| `sociallock/phone.py` | iPhone and iPad locks |
| `sociallock/others.py` | Shows locks that other tools hold, and works on their puzzles |
| `sociallock/archive.py` | The archive with every lock's puzzle |
| `sociallock/mac.py` | Mac profiles and locks |
| `sociallock/macguard.py` | The background service that does the blocking |
| `sociallock/tube/` | The YouTube filter and the web filter (Go, standard library only) |
| `sociallock/app/` | The SwiftUI app; `Pencil.swift` draws every line in it, `Epictetus.swift` moves him, `BigLock.swift` is the lock that shuts and opens, `Scenery.swift` is the paper and the sea, `Updates.swift` asks GitHub for the latest release and installs it |
| `tests/` | End-to-end checks |
