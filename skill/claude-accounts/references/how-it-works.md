# How Claude Accounts works

Read this when an account will not start, when a Claude update breaks something, or when the user asks
how it works. Everything here was established by testing on macOS 27 with Claude Desktop 7.37 (November
2026). A later Claude may behave differently; the "What to re-check" section says what to look at first.

## The idea

Claude Desktop keeps everything for one login in one data folder
(`~/Library/Application Support/Claude`) and allows one running copy per data folder. Started with
`--user-data-dir=<another folder>`, it runs as a second, independent copy with its own login. The
commercial tools (Multi-Claude, DoubleClaude, Parall) all rest on that.

The hard part is making that second copy a real, separate Mac app: its own name, icon, Dock tile and
Command-Tab entry, startable from the Dock with no arguments.

## The layout of one account app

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

The launcher (`Sources/Launcher/main.swift`) is the program macOS starts. It replaces itself with Claude
by spawning `Contents/MacOS/Claude`, the link, in the same process (`posix_spawn` with
`POSIX_SPAWN_SETEXEC`), passing `--user-data-dir`. The layout is written by
`Core.syncRuntime` and `Core.writeSkeleton` in `Sources/Core/Core.swift`.

## Why it has to be this layout

Each simpler layout was tried and failed:

| Tried | Result |
|---|---|
| Launcher execs `/Applications/Claude.app/Contents/MacOS/Claude` directly | Runs, but macOS registers it as a second plain "Claude". No own name, icon or Dock tile. macOS takes an app's identity from where its program file is. |
| Setting the `CFProcessPath` environment variable to fake the location | Ignored. |
| A thin app whose `MacOS/Claude`, `Frameworks` and `Resources` link into `/Applications/Claude.app` | Gets its own identity, then dies. Claude's sandboxed helper processes may only read inside the app they were started from, cannot see the real Claude's files, and exit with `Unable to find helper app`. |
| A full copy of Claude with an edited `Info.plist` | Killed at launch (exit 137). Claude carries restricted entitlements, so macOS validates its whole signature, `Info.plist` included. The kernel log says `Code has restricted entitlements, but the validation of its code signature failed`. |
| An untouched copy nested inside a thin app, started through a link (this layout) | Works. The link's location gives the outer app's identity; the real files are inside the outer app, so the helpers can read them; the copy is byte-identical, so Anthropic's signature holds. |

## Details that each fixed a real failure

- **`CFBundleName` stays `Claude`** in the outer `Info.plist`. Claude finds `Claude Helper.app` by that
  name. Only `CFBundleDisplayName` and `CFBundleIdentifier` change.
- **The outer `Info.plist` is a copy of Claude's**, not a fresh one, so keys Claude reads at startup (its
  integrity record for `app.asar`, usage descriptions) are present. It is rewritten from the new copy at
  every refresh, because the integrity record changes with each Claude version.
- **`DISABLE_UPDATE_CHECK=1`** is set by the launcher. It is a switch in Claude's update component
  (Squirrel). Without it, an account would try to update itself, and its update would target the outer app.
  Accounts instead copy the installed Claude again at next launch, when its version differs and the
  account is not running.
- **Responsibility is disclaimed when the launcher becomes Claude.** macOS attributes privacy checks
  (Accessibility, Screen Recording) to the app that was launched. For an account that is the ad-hoc signed
  outer app, whose permission record can never match the Anthropic-signed Claude running inside it, so
  computer use was refused even with the account switched on in System Settings. With
  `responsibility_spawnattrs_setdisclaim` (as Claude's own `disclaimer` helper uses), the running Claude
  answers for itself and the permissions granted to the original Claude apply.
- **The copy is made with `cp -c`**, an APFS clone: instant and free until the files diverge. On a volume
  that is not APFS it becomes a full copy of about 700 MB per account.
- **macOS registers the inner copy as an app every time an account starts.** That copy has the real
  Claude's identifier and claims `claude://` links, so left registered it could be handed links meant for
  the real Claude. The launcher removes it from the registry a few seconds after start (`Core.hidePayload`
  runs `lsregister -u`), and the controller removes it again if it ever sees it. It is named
  `Claude.payload`, not `.app`, so Spotlight and Launchpad never show it.
- **Sign-in links.** Sign-in finishes in the browser and returns as a `claude://` link. macOS gives such a
  link to one app, and Claude claims the scheme for itself every time it starts. A sign-in link delivered
  to the wrong Claude could sign that Claude in to the other account. So the outer app declares the
  `claude` scheme, and the controller keeps the handler on the Claude that was in front last
  (`Store.routeLinks`), returning it to the real Claude when an account quits.
- **Each account has its own preferences domain and caches** (they follow the outer identifier). They share
  the "Claude Safe Storage" keychain item with the real Claude. No keychain prompt appeared in testing,
  which fits: the running program is Anthropic's signed binary.

## Web links: one browser per account

Claude opens sign-in and connector pages with the system's "open this link" call, and macOS sends every
web link to the one default browser. An app cannot choose a browser for itself, and there is no per-app
setting. So the controller carries a background helper, `Contents/Helpers/Claude Accounts Links.app`, that
claims `http` and `https` and can be made the default browser (`Store.setWebLinksRouted`; macOS asks the
user to confirm). The browser that was the default at that moment is saved in
`~/Library/Application Support/Claude Accounts/links.json`.

For each link the helper (`Sources/Links/main.swift`, `Sources/Core/Routing.swift`):

1. Reads the process id of the sender from the link event and looks up that process's program path.
2. If the path is inside an account's app, and the account has a browser set, opens the link there. For a
   Chrome-family browser with a profile it runs `open -n -a <browser> --args --profile-directory=<folder> <link>`,
   which hands the link to that profile also when the browser is already running.
3. If the sender is the original Claude and the saved browser is Chrome-family, opens it in that
   browser's first profile (`--profile-directory=Default`). Without this Chrome uses whichever profile
   window was active last, which may be an account's.
4. Otherwise opens it in the saved browser. If the sender has already exited, or anything fails, the link
   still goes to the saved browser, then to Safari, so a link is never swallowed.

macOS can take the default browser away again: another browser asking to be the default, or the helper's
app being deleted. So `build.sh install` updates the installed app in place (`rsync`, never delete then
copy), and takes the copy in `build/` off the system's app list, so the helper macOS knows is always the
installed one. `links.json` also records that the user turned routing on (`wanted`). When that is set but
the helper is not the default browser, the main window says so and the user ticks the box again; an app
cannot make itself the default without the user confirming.

"New profile for this account" writes nothing itself. macOS keeps other apps out of a browser's data
folder ("Operation not permitted"), so Claude Accounts cannot create a profile folder there. It saves a
folder name, "Claude <Name>", and starts the browser with `--profile-directory=<that name>`. Chrome makes
the profile itself, also when it is already running, and names it "Person N"; the user can rename it in
Chrome. For the same reason the list of existing profiles can come back empty: then only the browser and
the new-profile choice are offered.

Only links from accounts are logged (`~/Library/Logs/Claude Accounts/links.log`), with the site name, not
the full address. Tested: the helper receives links, reads the sender, and passes links through; an
account's processes map to that account. Not yet seen end to end at the time of writing: a real connector
page from an account landing in a chosen Chrome profile.

## What to re-check after a Claude update breaks an account

Work down this list. Each item has a quick test.

1. **Does a plain second copy still work?** With the account quit:
   `"/Applications/Claude.app/Contents/MacOS/Claude" --user-data-dir=/tmp/claude-probe-data`.
   A signed-out Claude window means the data-folder switch still works. Stop it with `kill -TERM` on that
   one process, found by its `--user-data-dir` argument. If this fails, the whole approach needs
   rethinking; look in Claude's `app.asar` for how it now chooses its data folder.
2. **Why was the account killed or why did it exit?** Run the launcher in a terminal to see Claude's own
   output: `"<account app>/Contents/MacOS/launcher"`. Then the system's view:
   `/usr/bin/log show --last 1m --predicate 'process == "kernel" OR process == "amfid"' | grep -i claude`.
3. **Helper lookup.** `Unable to find helper app` in that output means the helper's name or location
   changed. Compare `ls /Applications/Claude.app/Contents/Frameworks` with what `writeSkeleton` links.
4. **New top-level folders in Claude's `Contents`.** If Claude gains a folder beside `Frameworks` and
   `Resources` that it reads at startup, link it in `writeSkeleton` the same way.
5. **The update switch.** `strings "/Applications/Claude.app/Contents/Frameworks/Squirrel.framework/Versions/A/Squirrel" | grep DISABLE_UPDATE_CHECK`
   should still print the name. If Claude moves to a different updater, find its off switch before letting
   accounts run for long.

To search Claude's bundled code, do not `grep` it with wide context: `app.asar` is about 100 MB of
minified JavaScript on a few enormous lines, and that takes minutes. Memory-map it in Python and use
`re.finditer`, printing a few hundred bytes either side of each hit.

## Where things live

| What | Where |
|---|---|
| Controller app | `/Applications/Claude Accounts.app` |
| Account apps | `~/Applications/Claude Accounts/Claude <Name>.app` |
| Account data (sign-in, settings) | `~/Library/Application Support/Claude Accounts/profiles/<id>/` |
| Account list | `~/Library/Application Support/Claude Accounts/profiles.json` |
| Logs from every account | `~/Library/Logs/Claude`, mixed with the real Claude's |

## Source map

| File | Does |
|---|---|
| `Sources/Core/Core.swift` | Paths, the account layout, copying Claude, finding running accounts. Shared by both programs. |
| `Sources/Launcher/main.swift` | The program inside each account app. |
| `Sources/App/Store.swift` | The controller's state: accounts, running apps, link routing, creating and deleting. |
| `Sources/App/App.swift` | The window, the menu bar item, the new-account form. |
| `Sources/App/IconMaker.swift` | Recolors Claude's icon for accounts, and draws the controller's own "CA" icon. |
| `Sources/App/Doctor.swift` | The `--doctor` check. |
| `Sources/App/Browsers.swift` | Lists installed browsers and Chrome-family profiles for the Edit form, and makes a new profile. |
| `Sources/Core/Routing.swift` | Decides which browser a link goes to. Shared by the controller and the helper. |
| `Sources/Links/main.swift` | The background link helper. |
| `build.sh` | Compiles the programs with `swiftc` and assembles the app. |
