<p align="center"><img src="docs/img/hero.webp" width="830" alt="Askesis. Lock yourself out of social media until a day you choose. A pencil drawing of Epictetus in a paper hat, who blinks, looks at you and smiles."></p>

<p align="center">
  <a href="https://github.com/krlberg/askesis/releases/latest"><b>Download for Mac</b></a> &nbsp;·&nbsp;
  <a href="PHILOSOPHY.md">Why</a> &nbsp;·&nbsp;
  <a href="docs/HOW-IT-WORKS.md">How it works</a>
</p>

Askesis gives your social media accounts new passwords that you never see, then seals them until a day you pick. Before that day there is no way to open them, for you or anyone else.

<p align="center"><img src="docs/img/steps.webp" width="830" alt="1. Get a new password. You paste it, but never see it. 2. Seal it until a day you choose. 3. Walk away. It opens on that day, not before."></p>

<h2><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/what-dark.png"><img src="docs/img/what.png" height="44" alt="What it does"></picture></h2>

- **Seals passwords until a date**, for any website you add. The missing piece of the key is published on that day by a [public network](https://drand.love), not before. Changing your clock does nothing.
- **Adds a puzzle as extra protection.** If that network ever disappears, days of computing open the seal instead. The puzzle always takes at least as long as the lock.
- **Encrypts everything.** Touch ID opens it, and a recovery key on paper is your spare.
- **Locks distractions on your Mac.** Make profiles like "Deep Work": no Slack, email or music, and YouTube only for learning. Lock one for an hour or a month, in every browser at once. A filter for adult sites is in there too, still experimental.
- **Makes locks for your iPhone and iPad.** Experimental, and not yet tried on a real device. Only a *supervised* device obeys them, and [turning that on erases it once](docs/HOW-IT-WORKS.md#the-iphone-and-ipad-tabs).
- **Keeps copies** on your Mac and in your iCloud, so a lost Mac isn't a lost account. Every puzzle goes into an archive that Askesis never clears.

<p align="center"><img src="docs/img/screens.webp" width="830" alt="Two tabs of the Askesis window. Passwords: a mailbox and a list of websites, Discord sealed until January 3. Mac: what's locked now and for how long, and profiles that lock apps and websites."></p>

<h2><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/install-dark.png"><img src="docs/img/install.png" height="44" alt="Install"></picture></h2>

Mac only for now: Apple silicon, macOS 15 or later.

1. Install Apple's Command Line Tools, if you don't have them: `xcode-select --install`
2. [Download Askesis](https://github.com/krlberg/askesis/releases/latest), unzip it and move it to Applications.
3. Open it. macOS will refuse the first time, because the app isn't notarized by Apple. Go to System Settings › Privacy & Security and choose **Open Anyway**.

After that it updates itself: it asks GitHub for a new version once a day, and installs it only when you press **Update**. You can switch the daily check off.

Or [build it yourself](docs/HOW-IT-WORKS.md#build-it-yourself).

<h2><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/know-dark.png"><img src="docs/img/know.png" height="44" alt="Good to know"></picture></h2>

- A site can still reset a password by email or phone. Remove your phone number there, and seal the mailbox too.
- If you lose the Mac **and** the paper key, the passwords are gone.
- It's young, made by one person, and nobody has audited it. Start with an account you could live without.

[MIT licence](LICENSE)
