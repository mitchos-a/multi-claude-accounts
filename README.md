# Claude Accounts

Run several Claude Desktop accounts side by side on one Mac. Each account is its own app, with its own
sign-in, its own Dock icon, and the Claude logo in its own color. Your original Claude is never modified.

![The Claude Accounts window with the original Claude and a second account running](screenshot.jpg)

This is an unofficial, independent project. It is not affiliated with, endorsed by, or supported by
Anthropic. "Claude" is a trademark of Anthropic. It contains none of Anthropic's code: it starts the Claude
Desktop app you already installed, once per account. It is meant for people who really have more than one
Claude account. It gives no extra usage, and whether several accounts are allowed is between you and
Anthropic's terms. It relies on how Claude Desktop is put together today (tested on macOS 27 with Claude
7.37, November 2026), so a Claude update can break it until the source is adjusted.

## Install it with Claude (easiest)

This repo includes a Claude skill that has your own Claude build and install the app for you.

1. Download [`dist/claude-accounts.skill`](dist/claude-accounts.skill).
2. Add it to Claude. In the Claude desktop app, open the file and choose **Save skill**. For Claude Code in
   a terminal, unpack it into your skills folder:

   ```bash
   mkdir -p ~/.claude/skills && unzip -o claude-accounts.skill -d ~/.claude/skills/
   ```

3. In a Claude Code session on your Mac, say: *"Set up Claude Accounts for me."*

Claude checks your Mac, builds the app from the source inside the skill, installs it, and walks you through
creating accounts. You sign in to each account yourself.

## Or build it yourself

You need macOS 13 or later, Claude Desktop at `/Applications/Claude.app`, and the Xcode Command Line Tools
(`xcode-select --install`). Full Xcode is not needed.

```bash
git clone https://github.com/mitchos-a/claude-accounts.git
cd claude-accounts
./build.sh install
open "/Applications/Claude Accounts.app"
```

Then click **New Account**, pick a name and a color, and **Open** it. Sign in to a second account from a
private browser window, or your browser will sign you in as the account it already knows.

### A separate browser per account

Sign-in and connector pages open in your Mac's default browser, which is signed in to your first account.
To keep them apart, tick **Open each account's links in its own browser** in the main window and confirm
the macOS question. Then, on each account, "…" then **Edit…**, and pick a browser or Chrome profile under
**Open links in**. **Google Chrome: new profile for this account** opens a new Chrome profile kept for that
account. Links from that account open there; every other link on your Mac goes to the browser
you had before. Untick it before removing Claude Accounts.

### Hiding it from the Dock

Claude Accounts shows in the Dock like any app. To keep it only in the menu bar, tick **Hide Claude
Accounts from the Dock** in the main window. It then leaves the Dock and Command-Tab; open its window
from the menu bar item with **Manage Accounts…**. Untick it to bring the Dock icon back. The account
apps keep their own Dock icons either way.

Check an install at any time (read-only):

```bash
"/Applications/Claude Accounts.app/Contents/MacOS/ClaudeAccounts" --doctor
```

## Where things go

- Controller: `/Applications/Claude Accounts.app` (window + menu bar item)
- Account apps: `~/Applications/Claude Accounts/Claude <Name>.app`
- Account data: `~/Library/Application Support/Claude Accounts/profiles/<id>/`
- Account list: `~/Library/Application Support/Claude Accounts/profiles.json`

To remove everything: untick the browser option above if it is on, quit each account and Claude Accounts, move those three locations to the Trash, then
open the original Claude once so it takes `claude://` links back.

## How it works

Claude Desktop keeps everything for one login in one data folder and allows one running copy per data
folder. Starting it with `--user-data-dir=<folder>` gives a second, independent copy. The work is in
making that copy a real, separate Mac app. Each account app looks like this:

```
Claude Work.app/Contents/
  Info.plist          Claude's own Info.plist with a new identifier, display name and icon
  profile.json        the data folder for this account
  MacOS/launcher      refreshes the copy below if Claude was updated, then execs MacOS/Claude
  MacOS/Claude     -> Runtime/Claude.payload/Contents/MacOS/Claude
  Frameworks       -> Runtime/Claude.payload/Contents/Frameworks
  Resources/          links to Claude's resources, plus AppIcon.icns (Claude's logo, recolored)
  Runtime/Claude.payload   untouched copy-on-write copy of /Applications/Claude.app
```

Each piece is there because a simpler layout failed when tested:

| Tried | Result |
|---|---|
| Launcher execs `/Applications/Claude.app/.../Claude` directly | Runs, but macOS shows it as a second plain "Claude": no own name, icon or Dock tile |
| `CFProcessPath` environment variable | Ignored: identity comes from where the program file is |
| Thin app with links into `/Applications/Claude.app` | Own identity, but Claude's sandboxed helpers can't read outside the app they belong to and crash ("Unable to find helper app") |
| Copy of Claude with an edited Info.plist | Killed at launch: Claude has restricted entitlements, so macOS checks its whole signature, Info.plist included |
| Untouched copy nested inside a thin app, started through a link (this layout) | Works: own identity, helpers inside the app, Anthropic's signature intact |

Details that matter:

- `CFBundleName` stays `Claude`. Claude looks for `Claude Helper.app` by that name.
- The copy is made with `cp -c` (APFS clone), so it costs no disk until Claude updates.
- Accounts start with `DISABLE_UPDATE_CHECK=1`, so they never update themselves. The real Claude updates
  as usual; each account copies the new version the next time it is opened while closed.
- macOS registers the nested copy as an app each time an account starts. It shares the real Claude's
  identifier, so the launcher removes it from the registry a few seconds later (`Core.hidePayload`), and
  the controller does the same if it ever sees it.
- Sign-in finishes in the browser and returns through a `claude://` link, which macOS gives to one app.
  Claude claims those links whenever it starts. While the controller runs, it points them at the Claude
  used last, and back at the real Claude when an account quits.

[`skill/claude-accounts/references/how-it-works.md`](skill/claude-accounts/references/how-it-works.md) has
more, including what to re-check when a Claude update breaks an account.

## Limits

- Colors change the icon, not the inside of the window. That is Anthropic's interface.
- Everything in an account's data folder is per account, including Cowork's virtual machine download.
- All accounts share `~/.claude` (Claude Code settings, skills, memory), as the real Claude does.
- Logs from every account go to `~/Library/Logs/Claude`, mixed with the real Claude's.
- Link routing needs Claude Accounts running. Without it, links go to whichever Claude started last.
- Not tested on Intel Macs, and not available for Windows or Linux.

## Changing it

The skill in `skill/claude-accounts/` bundles a copy of the source. After changing anything in `Sources`,
`Support` or `build.sh`, refresh that copy and re-package the skill:

```bash
./make-skill.sh
```

Then package `skill/claude-accounts` with the skill-creator's packager into `dist/claude-accounts.skill`.

## License

MIT. See [LICENSE](LICENSE).
