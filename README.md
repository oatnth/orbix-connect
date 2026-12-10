# Orbix Connect

One menu bar app for every company VPN on your Mac.

I wrote it after the GlobalProtect client my VPN portal handed out stopped
running on current macOS. Fixing that turned into something more useful.
Every VPN vendor wants you to install its own client: one for Cisco, another
for Palo Alto, another for Fortinet, each with its own installer, updates and
menu bar icon. Work with more than one company or client, and you end up
juggling several of them.

Orbix Connect replaces them with one small app built on
[openconnect](https://www.infradead.org/openconnect/):

- **One app, many vendors.** Pick the VPN type from a list instead of hunting
  down that vendor's client.
- **The same steps every time.** Type, address, username, password. The app
  works out the protocol details.
- **Switch from the menu bar.** Keep a profile per company or network and
  move between them in two clicks; the old tunnel is torn down first.

Supported systems:

| VPN type in the app      | openconnect `--protocol` | Notes |
|--------------------------|--------------------------|-------|
| Cisco AnyConnect         | `anyconnect`             | openconnect's default; the only one its authors don't call experimental |
| GlobalProtect            | `gp`                     | Palo Alto Networks. Device check (HIP) automatic |
| FortiClient              | `fortinet`               | Fortinet. Address often ends in `:10443` |
| Ivanti Secure Access     | `pulse`                  | formerly Pulse Secure. No Host Checker support in openconnect yet |
| F5 BIG-IP Edge           | `f5`                     | |
| Array Networks           | `array`                  | username/password only |
| Juniper Network Connect  | `nc`                     | older Juniper boxes; listed under "Older systems" |

## What you get

- Menu bar icon for every state: dimmed globe when idle, a spinning arc while
  connecting (it runs backwards while disconnecting), a padlock badge when
  connected, and a `!` badge when a connect fails or a live tunnel drops by
  itself. The menu shows the reason, with **Try Again** and **Dismiss**.
- Assigned IP and session expiry in the menu
- Optional, all in Settings…: launch at login, connect as soon as the app opens
  (both off by default), and automatic reconnect when a tunnel dies on its own
  — three tries at 5, 15 and 45 s, then the error icon (on by default). Waking
  from sleep triggers an early check.
- Multiple profiles: VPN type, address, username, password, and the optional
  group / gateway / realm / domain some systems ask for
- Verification codes: when the VPN asks for a one-time code the app asks you,
  showing the question the way the server phrased it. Nothing to set up.
- Under Advanced, closed by default: device check (automatic for the systems
  that have one), a client certificate file (.p12), GlobalProtect's
  gateway-not-portal switch, and the server certificate pin
- Switch profiles from the menu; the old tunnel is torn down first
- Passwords kept in the login Keychain, one entry per profile
- The tunnel is always torn down when the app goes away, including SIGKILL

## Requirements

- macOS 13 or newer
- Xcode Command Line Tools (`xcode-select --install`) — to build
- `openconnect` — the app tells you how to install it if it is missing

## Install

```
git clone https://github.com/oatnth/orbix-connect.git
cd orbix-connect
./build.sh          # produces build/Orbix Connect.app
open "build/Orbix Connect.app"
```

That is the whole thing. On first launch the app finishes its own setup:

1. If `openconnect` is missing it says so and offers to copy
   `brew install openconnect` to the clipboard. Install it, then quit and
   reopen Orbix Connect.
2. It then installs the privileged helper, using the standard macOS password
   prompt. This happens once, and again only when a new build ships a changed
   helper.

If setup was skipped or something went wrong, **Set Up Orbix Connect…** appears in the
menu and runs it again.

Then use **Settings…** to add a profile: pick the VPN type (the (i) next to
it explains which is which), type the address without `https://`, the
username and the password. Passwords are stored in your login Keychain.

Profiles saved by earlier builds keep working: they are all GlobalProtect.

`install.sh` does the same helper installation from the command line, if you
would rather not click through the prompt.

To keep it around: `mv "build/Orbix Connect.app" /Applications/`, then turn on **Launch at
login** in Settings… (off by default). Do the move first — the login entry
points at wherever the app was when you flipped the switch.

## How the teardown works

`openconnect` needs root, so the app cannot manage the tunnel directly without
prompting for a password every time. Instead first-run setup places
`orbix-connect-runner.sh` in `/usr/local/libexec/` as a root-owned script and adds a
sudoers rule naming that one path. Nothing else gains passwordless root.

When you connect, the helper starts `openconnect` and leaves behind a detached
root watcher that polls the app's PID every two seconds. If the app disappears
for any reason — Quit, crash, SIGKILL, logout — the watcher sends SIGINT to
`openconnect`, so `vpnc-script` restores the routing table and DNS the way a
clean disconnect would. On the next launch the app also clears any session left
over from a previous run.

## Limitations

- Username, password, one-time codes and client certificates. SAML / SSO
  sign-in through a web browser is not supported.
- Device check is automatic: for GlobalProtect, AnyConnect and Network Connect
  the app uses the script openconnect ships (`hipreport.sh`, `csd-post.sh`,
  `tncc-wrapper.py`) when it can find it. Advanced lets you turn it off or
  point at another script. openconnect has no Host Checker for Ivanti yet.
- F5 and Array: openconnect only knows username/password for these; no
  one-time codes.
- A VPN type the installed openconnect does not know (older Homebrew builds)
  gets an offer to update it through Homebrew when you connect.
- Everything but Cisco AnyConnect is marked experimental by the openconnect
  project. GlobalProtect is the one this app is tested against daily.
- Sessions expire on the server's schedule; you have to reconnect.

## Moving it to another Mac

`./build.sh` produces a universal binary (arm64 + x86_64), so the same bundle
runs on Apple silicon and Intel. `./dist.sh` zips it with `ditto` into `dist/OrbixConnect.zip` and writes
`dist/INSTALL-on-another-Mac.txt` beside the zip.

The one thing the other Mac needs is the quarantine flag cleared:

```
xattr -dr com.apple.quarantine "/Applications/Orbix Connect.app"
```

The app is signed ad-hoc, not with an Apple Developer ID. macOS flags anything
arriving from another machine, and refuses to launch an ad-hoc signed app that
carries the flag — the message is usually "Orbix Connect is damaged and can't be
opened", which is about the flag rather than the app. Setup then runs from
scratch on that machine: openconnect check, helper install, sudoers rule naming
that Mac's user.

## Notifications

Banners are posted by the app itself through `UNUserNotificationCenter`, so
they carry the Orbix Connect icon. There is no `osascript` fallback on purpose — that
route posts as Script Editor, which is what made banners look different from
one Mac to the next. If notifications are turned off, the menu shows
**Turn On Notifications…**.

A blank or wrong icon on a banner means macOS is showing an icon it cached for
another copy of the app. Keep one `Orbix Connect.app` (check Downloads and the Trash),
then:

```
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/Orbix Connect.app"
killall NotificationCenter
```

`build.sh` stamps a new `CFBundleVersion` on every build and registers the fresh
bundle, which keeps this from happening on the machine you build on.

## Uninstall

**Settings… → Advanced → Uninstall…** removes everything the app put on the machine:
the helper in `/usr/local/libexec/`, the sudoers rule in `/etc/sudoers.d/`, every
profile, every Keychain password, the log, and the leftover pid file. It tears
down any live tunnel first, and offers to move the app itself to the Trash.

Two things it deliberately leaves alone:

- **openconnect** — Homebrew installed it, so `brew uninstall openconnect`
  removes it.
- **The notification permission** — macOS owns that. Clear it under
  System Settings → Notifications if you care.

If you added the app under Login Items, remove it there too.

## Portals with a private CA

Plenty of GlobalProtect portals serve a certificate issued by the company's own
CA, which openconnect refuses because nothing on the Mac vouches for it. When
that happens Orbix Connect shows you the certificate's fingerprint and asks whether to
trust it. Accept once and the fingerprint is pinned to that profile: the app
then requires exactly that certificate and refuses to connect if it ever
changes — stricter than normal CA validation, not looser.

Check the fingerprint against what your IT team published before accepting. To
undo it, clear the **Server certificate** field in Settings.

## Where things live

| What | Where |
| --- | --- |
| Privileged helper | `/usr/local/libexec/orbix-connect-runner.sh` |
| sudoers rule | `/etc/sudoers.d/orbix-connect` |
| Log | `~/Library/Logs/Orbix Connect.log` |
| Passwords | login Keychain, service "Orbix Connect" |

## Files

```
orbix-connect/
├── build.sh                    compiles Sources/ into build/Orbix Connect.app
├── dist.sh                     zips the app into dist/ for another Mac, with install notes
├── install.sh                  same helper install, from the command line
├── Sources/
│   ├── App/
│   │   ├── main.swift          AppDelegate, menu bar item, signal handlers
│   │   ├── Setup.swift         first-run setup: finds openconnect, installs the helper
│   │   ├── LoginItem.swift     launch-at-login switch (SMAppService)
│   │   └── Util.swift          process and notification helpers
│   ├── VPN/
│   │   ├── VPN.swift           connect / disconnect, state and log parsing
│   │   └── Profile.swift       profile model, UserDefaults storage, Keychain access
│   └── Settings/
│       ├── SettingsWindow.swift  settings window: toolbar tabs, shared building blocks
│       ├── ProfilesPane.swift    Profiles tab: list on the left, grouped form on the right
│       ├── GeneralPane.swift     General tab: launch at login, auto-connect, reconnect, notifications
│       └── AdvancedPane.swift    Advanced tab: setup state, log, diagnostics, Uninstall
├── Helper/
│   └── orbix-connect-runner.sh privileged helper and watcher (shipped inside the bundle)
├── Resources/                  copied into the app bundle by build.sh
│   ├── AppIcon.icns            app icon for the Dock and Finder
│   └── MenuBar/                menu bar icons as vector template PDFs:
│                               VPNDisconnected, VPNConnecting00–11, VPNConnected, VPNError
└── Design/                     source artwork, not shipped
    ├── AppIcon/AppIcon-1024.png
    └── MenuBar/                SVG sources and preview for the menu bar icons
```

`build/` and `dist/` are generated and ignored by git.

## License

[MIT](LICENSE) © 2026 oatnth
