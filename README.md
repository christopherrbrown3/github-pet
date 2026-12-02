<div align="center">

<img src="assets/app-icon/AppIcon.iconset/icon_256x256@2x.png" alt="GitHub Pet app icon: Mona, a black cat-eared octopus, peeking over the edge of a light-blue inbox tray on a blue background" width="128" height="128">

# GitHub Pet

**A quiet macOS companion for the GitHub work that's waiting on you.**

Reviews, assigned issues and your pull requests in one calm Inbox, with a small pet on your desktop.
Read-only, local and built on the GitHub CLI you already use.

[**Download Beta 9**](https://github.com/christopherrbrown3/github-pet/releases/tag/v0.1.0-beta.9) ·
macOS 13 or later · Universal app (Apple Silicon and Intel) · Free

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/beta-7/hero-inbox-dark.png">
  <img src="docs/screenshots/beta-7/hero-inbox.png" alt="The GitHub Pet Inbox showing Demo data. Mona sits in the header with a blue badge of 4, beside 'Up to date'. Three tiles read Needs you 4 (2 reviews, 1 authored PR), Waiting on others 3 (2 pull requests, 1 deployment), and GitHub status Operational. Below, under Needs you with a View dismissed link, rows are grouped into Review requests (2), Your pull requests (1, changes requested) and Assigned issues (1), each with a dismiss button, above a collapsed Waiting on others group of 3 items." width="420">
</picture>

</div>

> [!NOTE]
> **Beta.** GitHub Pet is a free, independent beta. Builds are ad-hoc signed and not notarized, so the
> first launch needs one approval in System Settings. See [Limits during the beta](#limits-during-the-beta).

## Get started

1. **Download** the newest `GitHubPet-…-universal.zip` from
   [Releases](https://github.com/christopherrbrown3/github-pet/releases), unzip it and move
   **GitHubPet.app** to Applications.
2. **Open it once, then choose Open Anyway** in System Settings → Privacy & Security. You do this one
   time; after that, updates arrive inside the app.
3. **Sign in to the GitHub CLI** with `gh auth login` ([install `gh`](https://cli.github.com) with
   `brew install gh`). GitHub Pet picks up your account. If `gh` is missing, the app tells you how to set
   it up instead of showing an empty Inbox.

The [installation guide](docs/install.md) covers checking the download, first launch in detail and
uninstalling.

A Homebrew cask is written and ready, but **not available yet**: it needs the project's tap, which hasn't been
created. Once it exists the command will be `brew install --cask christopherrbrown3/tap/github-pet`
([details](docs/install.md#homebrew-planned)). Until then, use the steps above.

## What it does

### One Inbox for what needs you

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/beta-7/inbox-dismissed-dark.png">
  <img src="docs/screenshots/beta-7/inbox-dismissed.png" alt="The Inbox with Little Chris in the header and a badge of 2, showing the Dismissed here list under the tiles (Needs you 2, Waiting on others 3, GitHub status 1 incident): two dismissed Demo items, one of your pull requests and a review request, each with its dismissal time and a Restore button, and a Back to Inbox link." width="380" align="right">
</picture>

Review requests, issues assigned to you and your own pull requests that need a change or are approved and
ready to merge sit in one list,
grouped by what they ask of you. Three tiles sum it up: **Needs you** (the same count as the badge),
**Waiting on others** and **GitHub status**. Your pull requests and deployments that are waiting on someone
else are listed in their own collapsed **Waiting on others** section, each saying why, without counting in
the badge or alerting.

Click a row and it opens on GitHub. Done with something? Dismiss it with **×**. It stays dismissed on this
Mac, and **View dismissed** lets you **Restore** it later.

<br clear="right">

### A pet that stays calm

<table>
  <tr>
    <td align="center" width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/beta-5/mascot-mona-dark.png">
        <img src="docs/screenshots/beta-5/mascot-mona.png" alt="Mona, the default desktop pet: a black cat-eared octopus with a blue count badge of 4 and a DEMO tag" width="160">
      </picture>
      <br><sub><b>Mona</b> (default)</sub>
    </td>
    <td align="center" width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/beta-5/mascot-little-chris-dark.png">
        <img src="docs/screenshots/beta-5/mascot-little-chris.png" alt="Little Chris, the second desktop pet: a small bearded figure in a navy hoodie, with a blue count badge of 4 beside his head and a DEMO tag" width="160">
      </picture>
      <br><sub><b>Little Chris</b></sub>
    </td>
  </tr>
</table>

An optional pet sits on your desktop with a badge counting the items that need you. It plays a short animation once for something
genuinely new, never on every refresh. It also reacts when you clear an item or reach inbox zero, when you
click, drag or drop it, looks around now and then and dozes off after a quiet while. During a GitHub
incident it puts on a small fire helmet. Flames, smoke and the siren animate according to the incident’s severity
until it ends. Reduce Motion keeps the pet and outage effects still. Pick **Mona** or **Little Chris** in Settings, resize it, or hide
it: the Inbox keeps working either way, and with the pet hidden the menu-bar icon shows the same count
beside the paw.

### Honest about what it knows

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/beta-7/inbox-stale-dark.png">
  <img src="docs/screenshots/beta-7/inbox-stale.png" alt="The Inbox when its data is out of date: the header reads Stale with a warning symbol and the last update time, and the badge shows a question mark. The Needs you and Waiting on others tiles show a question mark with 'Last known' captions, the GitHub status tile reads Stale, and the Needs you heading reads 'Count unknown'. The last known Demo rows, still readable, are dimmed under 'Showing last known items', above a collapsed Waiting on others group that also reads 'Count unknown'." width="380" align="right">
</picture>

Loading, partial, out-of-date, signed-out and failed results are labelled for what they are. They never
pass for an empty Inbox, and the last good list stays visible with the time it was fetched.

Active GitHub incidents from githubstatus.com appear on their own, apart from your work.

<br clear="right">

### Simple settings

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/beta-5/settings-mascot-dark.png">
        <img src="docs/screenshots/beta-5/settings-mascot.png" alt="The Mascot settings pane: Show desktop pet, a choice between Mona (selected) and Little Chris with badge previews and a caption saying the badge shows how many items need you, a size slider at 128 pt, Reset position, Reduce motion, and a Startup section explaining that Open at login isn't available in this beta, with an Open Login Items Settings button." width="380">
      </picture>
      <br><sub>Settings → <b>Mascot</b></sub>
    </td>
    <td align="center" valign="top" width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/beta-6/settings-scope-dark.png">
        <img src="docs/screenshots/beta-6/settings-scope.png" alt="The Monitoring scope and Entitlement approvals sections of the GitHub settings pane in Demo mode: the account is Demo (offline fixtures), the active scope is Everything, and the Monitor choice offers Everything accessible (selected) or Selected organizations and repositories, followed by one demo entitlement repository with Remove and an owner/name field with Add." width="380">
      </picture>
      <br><sub>Settings → <b>GitHub</b> → Monitoring scope (shown with Demo data)</sub>
    </td>
  </tr>
</table>

Settings has two panes. **Mascot** chooses and sizes your pet, turns motion down and opens Login Items
so you can add it yourself. **GitHub** shows your `gh` connection, what to watch (everything you can access,
or the organizations and repositories you choose), entitlement-approval repositories, opt-in alerts for failing
Actions runs and deployment approvals, and updates.

### Choosing what to monitor

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/beta-6/scope-browser-browse-dark.png">
  <img src="docs/screenshots/beta-6/scope-browser-browse.png" alt="The Choose Repositories to Monitor window in Demo mode: a search field with Filter and Sort controls, a sidebar listing Selected (2), Your account, Shared with you and five demo organizations with repository counts, and the demo-lumen-labs organization open with an All repositories checkbox and a list of repositories, two ticked, above Add by Name…, Cancel and Apply buttons." width="520">
</picture>

In **Settings → GitHub → Monitoring scope**, **Everything accessible** watches everything your `gh`
account can see. Choosing **Selected organizations and repositories** opens the browser above: your
account, the repositories shared with you, and your organizations, with repository counts. Search,
filter and sort, then tick repositories, or tick **All repositories** for an organization, which also
covers repositories added later. **Apply** checks access to every entry, then saves your choice.
Reopen the window with **Choose Repositories…**, or type an entry's name with **Add by Name…**. You can
monitor up to 500 organizations and repositories. If your own account is an enterprise managed user
(its name has an underscore), it can't be picked yet; choose **Everything accessible**.

More detail on every feature: [Features](docs/features.md).

## Private by design

- **No tokens.** GitHub Pet never asks for, reads or stores a token. All GitHub access goes through
  your own `gh` CLI and its sign-in.
- **Read-only.** It never approves, merges, comments or changes anything. Acting on an item opens it
  on github.com.
- **Local.** No backend, no account, no analytics. Settings and dismissals stay on your Mac. The
  network is used only by `gh` (github.com), the public githubstatus.com feed and update checks.
  Update checks fetch a static feed from GitHub (raw.githubusercontent.com), and updates download from
  GitHub Releases.

## Updates

If you're on Beta 3 or earlier, install by hand once; Beta 4 and later get updates in the app, so Beta 8 can update to Beta 9 once the signed update feed is published from inside the app. GitHub Pet checks for
updates in the background about every 6 hours (turn it off in Settings; an earlier choice is kept). When one is
available, the menu-bar icon shows a small dot and the Inbox shows **Update available**; it asks before installing.
Choose **Check for Updates…** from the menu-bar menu any time. Each update is
verified with its signature before it's installed. [How updates work](docs/updates.md).

## Limits during the beta

- **Not notarized.** Builds are ad-hoc signed, so the first launch needs **Open Anyway**. Never turn
  off Gatekeeper; the guide never asks you to.
- **Open at login** can't be switched on by these builds. Settings has a button that opens Login Items,
  where you can add GitHub Pet yourself.
- **Simpler for now.** Privacy mode, snooze and quiet hours are hidden in this beta. Settings saved by an
  earlier beta are kept but have no effect until those features return.
- **github.com only.** GitHub Enterprise Server isn't supported yet.
- **Search limits.** At most 30 items per category for each group of up to 50 selected entries; reaching that marks the result as partial. Large selections refresh more slowly.
- **In-app updates work from Beta 4 onward.** The signed update feed offers new betas to prerelease installs and to users who opt into beta updates. Earlier betas install by hand.
- **Intel.** The universal app's Intel half is checked in CI under Rosetta, not on Intel hardware.
- **Not yet checked by hand:** keyboard and VoiceOver use of the Inbox (including Waiting on others), the
  update banner and the repository browser, Reduce Motion, hover, the
  app icon in the Dock at small sizes, and some behaviour on every supported macOS version.

Details and the rest of the known limits are in [Features](docs/features.md#known-limits).

## Build from source

```sh
gh repo clone christopherrbrown3/github-pet && cd github-pet
scripts/test.sh                 # tests
scripts/package-zip.sh          # universal, ad-hoc signed app + ZIP in .build/dist
```

See the [development guide](docs/development.md). README images are offscreen renders of Demo data;
see their provenance ([Beta 5](docs/screenshots/beta-5/README.md), [Beta 6](docs/screenshots/beta-6/README.md), [Beta 7](docs/screenshots/beta-7/README.md), [Beta 8](docs/screenshots/beta-8/README.md)).

---

<sub>GitHub Pet is an independent project, not affiliated with or endorsed by GitHub. The mascots are
original artwork; see their [provenance](docs/design/provenance.md). All screenshots show invented Demo
data.</sub>
