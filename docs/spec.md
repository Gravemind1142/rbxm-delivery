# rbxm-delivery: Rojo builds into Team Create, from GitHub releases

How rbxm-delivery works today. Two tools, one repo:
- **rbxm-publish**, the producer (§5): builds the `.rbxm` and publishes it to a channel.
- **rbxm-pull**, the consumer (§6, §7): the Studio plugin and apply module that pull a
  build into a place. Changes only ever flow this way, never back.

Planned work (1.0 stability) is tracked in
[issues](https://github.com/Gravemind1142/rbxm-delivery/issues?q=is%3Aissue+label%3Aenhancement).

## 1. Problem

A team keeps code in git and builds it with Rojo, but the shared place is a Team Create
session that art and level designers own. Getting `main` into that session means someone
runs `rojo serve` and connects by hand. Saving from outside doesn't work either: Luau
Execution refuses to save a place with an active Team Create session.

rbxm-delivery moves code into the session **from inside it**: a Studio plugin pulls a
build from a GitHub release and applies it, so Team Create itself replicates the change
to every collaborator.

## 2. Scope

**In scope**
- A **producer**: a CLI and GitHub Action that build the managed containers with Rojo,
  write a manifest and update a rolling GitHub release.
- A **consumer**: a Studio plugin that fetches the release, verifies it and applies it to
  the open place.
- An **apply module** (plain Luau, §7) that the plugin uses and other tools, such as a Luau
  Execution task, can require, so a build is applied the same way everywhere.

**Out of scope**
- Syncing anything from the place back to git.
- `Content`, Workspace, Lighting, packages, or anything not listed as a container.
- Replacing `rojo serve` for personal User places.
- Hosting other than GitHub releases (the source is an interface, §6.1).

## 3. Concepts

- **Container:** an instance the build owns completely, named by its path in the place,
  for example `ReplicatedStorage/Systems`. Everything inside a container is replaced by
  the build; nothing outside is touched.
- **Build:** one `managed.rbxm` plus one `build.json`, produced from one commit.
- **Channel:** a rolling release tag, such as `dev-latest`, that always points at the
  newest build for a branch.
- **Marker:** `ServerStorage.RbxmPull`, a `Configuration` instance in the place holding
  the sync settings and what was last applied.

## 4. Artifact format (the contract)

`managed.rbxm` is plain Rojo output. `build.json` exists because no Rojo file records a
commit, a ref or hashes. rbxm-publish never adds fields to a Rojo project file; it reads
`default.project.json` as Rojo defines it (§5.1).

### 4.1 `managed.rbxm`

A model file whose root is a single `Folder` named `RbxmDeliveryBuild`. Each child is one
container, **named by its target path** (`ReplicatedStorage/Systems`), because two
containers can share a leaf name (`Systems` under both ReplicatedStorage and
ServerScriptService). The apply step renames each child to the leaf name of its path.

### 4.2 `build.json` (schema version 1)

```json
{
  "schemaVersion": 1,
  "commit": "3f2c...e1",
  "ref": "refs/heads/main",
  "builtAt": "2026-11-22T10:15:00Z",
  "artifact": { "size": 81234, "sha256": "9b1d...0a" },
  "containers": ["ReplicatedStorage/Systems", "ServerScriptService/Systems"]
}
```

- `artifact` describes `managed.rbxm` (the name is fixed).
- `containers` lists every container in the build, each once. No container is inside
  another (`A/B` and `A/B/C`); consumers refuse a manifest where one is.
- A consumer **refuses** an unknown `schemaVersion`. Adding optional fields doesn't bump
  it; changing the meaning of a field does.

### 4.3 The release body

Text for people (the commit, ref and build time), and one line that GitHub doesn't show, with the
channel's latest builds as full commit IDs, newest first:

```html
<!-- rbxm-publish:builds 3f2c...e1 77ab...04 09de...c2 -->
```

It is there so that a consumer can tell how many builds a place is behind (§6.3). It isn't in
`build.json` because it describes the channel, not the build: publishing the same build to another
channel gives another list.

- Each commit is listed once, where it was last published. Publishing the same commit again adds
  nothing, and neither does a build that `release` skipped.
- rbxm-publish carries the list over from the release it is updating, so it needs no git history.
  It keeps the latest 100. If the release has no list it can read, it starts one from the commit
  the channel's tag points at. A build whose publish was interrupted before the body was updated
  isn't in the list.
- The list is optional. A consumer must treat a missing or malformed list, or one whose first
  commit isn't the `build.json` commit, as unknown, never as an error. Releases from rbxm-publish
  0.2.0 and older have none, and a consumer that reads a release mid-publish can see the new
  `build.json` with the old body.

## 5. Producer: rbxm-publish

A Lute program, shipped as a standalone executable (installable with Foreman) and as a
GitHub Action. Usage is in the [README](../README.md#rbxm-publish-build).

### 5.1 Config: `rbxm-publish.json`

```json
{
  "project": "default.project.json",
  "containers": ["ReplicatedStorage/Systems", "ServerScriptService/Systems"],
  "buildInfoModule": "ReplicatedStorage/Systems/BuildInfo"
}
```

- `project`: an ordinary Rojo project, unchanged. It stays the only file that maps code
  to source folders.
- `containers`: instance paths to build. Each is resolved by walking the project tree
  along the path; where a segment isn't an explicit node, the rest of the path is
  resolved on disk under the nearest ancestor's `$path`, using Rojo's file-name rules.
  The resolved node (or file) is copied into the generated project.
- `buildInfoModule` (optional): the producer writes a ModuleScript there returning
  `{ commit, ref, builtAt }`, so game code and smoke tests can read the running build.

Where to publish (`--channel`) and from which refs (`--allowed-ref`) are CLI flags and
Action inputs, not config: they describe the publishing workflow, not the build.

### 5.2 CLI

- `build` generates a temporary Rojo project (the `RbxmDeliveryBuild` wrapper, §4.1, with
  one child per container) next to the real one, runs `rojo build` on it, hashes the
  output and writes `build.json`. It fails if a container path can't be resolved or two
  container paths overlap.
- `release` verifies the build locally, refuses a `ref` that isn't an `--allowed-ref`,
  skips (successfully) if the channel already has a newer commit, then creates the
  channel release if missing, replaces its two assets, updates the release body (§4.3) and
  moves the tag. Assets are uploaded under temporary names and renamed into place, so a
  consumer mid-publish sees at worst a missing asset or a hash mismatch, both of which it
  refuses.
- `verify` runs the same local checks as `release` without publishing: a known
  `schemaVersion`, `managed.rbxm` size and SHA-256 matching `artifact`, and, with
  `--allowed-ref`, the ref. It exits 0 if the build is good and 1 with the reason if not;
  `--format json` prints `{ schemaVersion, commit, ref, builtAt, size, sha256, containers }`
  on one line. Pipelines that consume a build outside the plugin (§7.3) run it before
  uploading anything.

### 5.3 GitHub Action

`Gravemind1142/rbxm-delivery/publish@<tag>` (the repo's `publish/` folder) runs both
commands from source with the pinned Lute. A game's publishing workflow calls it after its
checks pass; only that workflow has `contents: write`.

## 6. Consumer: rbxm-pull plugin

Applies a build when a user presses **Sync now**, and without being asked if that user is the
place's active owner (§6.7).

### 6.1 Source

GitHub releases only, behind a small interface (`getManifest`, `getArtifact`) so other
hosts could be added.

- Manifest: `GET https://api.github.com/repos/{owner}/{repo}/releases/tags/{channel}`
  (optionally with `If-None-Match`; an unchanged release gets `304` with an empty body),
  then the `build.json` asset via `GET /repos/{owner}/{repo}/releases/assets/{id}` with
  `Accept: application/octet-stream`.
- Artifact: the same, for `managed.rbxm`. GitHub redirects to its release asset CDN,
  `release-assets.githubusercontent.com`. `HttpService` follows the redirect and returns
  the binary body intact. It forwards `Authorization` across the redirect, so with a token
  the CDN receives it too; that's a GitHub-owned host, so this is acceptable.
- `HttpService` refuses a `User-Agent` header and sends its own, which GitHub accepts.

### 6.2 Settings and the marker

| Setting | Where | Why |
|---|---|---|
| Repo, channel, allowed ref | Marker attributes `Repo`, `Channel`, `AllowedRef` | Shared: every collaborator syncs from the same source |
| Sync owners | Marker attribute `Owners`: user IDs, comma-separated, highest priority first | Shared: every plugin works out the same active owner (§6.7) |
| Check interval | Marker attribute `IntervalSeconds`, 180 by default | Shared (§6.7) |
| GitHub token | `plugin:SetSetting`, per user and repo | Secret: never stored in the place |
| Sync lease (not a setting) | Marker attribute `SyncLease`, `<userId>:<unix expiry>` | Shared: one collaborator syncs at a time (§6.3) |

The shared settings fields show the marker's values. They update when another collaborator
saves, whether or not the settings panel is open. A field you are editing keeps your text
until you save: one that has focus, or whose text you changed. **Save** refuses owners that
aren't user IDs, and an interval that isn't a whole number of at least 60 seconds.

Saving settings in a place without a marker creates it. Each apply writes `Commit`,
`SchemaVersion`, `AppliedAt`, `AppliedBy`, `Protocol` (§6.5) and `Containers` (the
applied paths, comma-separated).

### 6.3 Sync

**Check** fetches the manifest and compares it with the marker. It also runs when you open
the widget, and when another collaborator sets the place up, switches its repository or
channel, or syncs a build that isn't the one your last check found. It sends the last
release's ETag, so an unchanged release costs one request. The result is one of:

- **Not set up**: no marker, or no repo/channel.
- **Refused**: an unknown `schemaVersion`, a `ref` that isn't `AllowedRef`, or a marker
  `Protocol` newer than this plugin's (§6.5).
- **Behind**: the manifest's `commit` differs from the marker's `Commit`. If the release body
  lists the marker's commit (§4.3), the widget also says by how many builds: "Dev is behind by 3
  builds". That counts the builds published to the channel since the one the place has, not the
  commits between them. Otherwise it says nothing about how many.
- **Up to date**: they match.

**Sync now** (when behind) downloads and verifies the artifact, takes the sync lease and reads
the marker again. It stops if someone else applied this or another build meanwhile, or changed
the repository, the channel or `AllowedRef` to one the build doesn't fit. Otherwise it applies
the build (§7) as one undoable step. It never applies while `RunService:IsRunning()` (a
playtest).

**Re-sync** (when up to date) applies the same build again, discarding Studio edits to
managed code. It takes a second click to confirm. It stops if someone else applied another
build or changed those settings meanwhile, so it can't roll back a newer sync.

**The sync lease** stops two collaborators from applying at once. Every sync, automatic ones
included, does this:

1. Stop if another user holds a lease that hasn't expired. The widget says who, unless the sync
   was automatic.
2. Write their own lease, which expires in 60 s, and wait 2 s for it to replicate. If another
   user's lease has replaced it by then, stop and say who.
3. Read the marker again, `Protocol` and `Commit` included, and apply.
4. Remove the lease, also when the apply failed, unless someone else has taken it over.

The lease is never renewed. Apply doesn't yield, so nothing its Studio writes can reach other
collaborators until it ends, a renewed lease included. The first lease has to outlast the
apply, and it has 58 s left when the apply starts. A build of 20,000 scripts (17 MiB) applies
in about 3 s.

Team Create has no lock to build on, so the lease is best effort:

- The 2 s wait has to be more than twice the time a marker change takes to get from one Studio
  to another. Nobody has measured that time yet. If the wait is too short, both can apply.
- The expiry is compared with each computer's own clock, so clocks that are a minute apart
  defeat it.
- One user in two Studios counts as the same holder. If that user is the active owner (§6.7),
  both Studios can apply the same build at the same moment.
- Undoing your next edit within a minute of a sync brings your removed lease back until it
  expires. Until then, others are told that you are syncing.

### 6.4 UI

A toolbar button opens a widget showing "Dev @ abc1234 · main @ def5678 · synced 2 min
ago", the last result, the commit's GitHub URL (selectable; plugins have no clipboard API),
and **Sync now**, **Re-sync**, **Check** and **Settings**.

The button's icon shows the status without opening the widget:

| Icon | Status (§6.3) |
|---|---|
| None | Not set up, or not checked yet |
| Green tick | Up to date |
| Yellow triangle | Behind |
| Red cross | Refused, or the last check failed. An active owner who can't sync (§6.7) always sees this |

The icon is all a plugin can use for this. Studio (0.750, December 2026) lets it change a toolbar
button's icon, whether it is enabled and whether it is highlighted, but not its tooltip or text,
and refuses a second button with the same ID even after the first is destroyed. So the tooltip
only explains the icons. They are Studio's own alert icons
(`rbxasset://studio_svg_textures/Shared/Alerts/`), in the version for the light or dark theme. If a
Studio update drops them, Studio logs "Unable to load plugin icon", which a test looks for.

The last result is dimmed text, or Studio's error colour when a sync or a settings change
failed or was refused. Those failures also go to Output as `[rbxm-pull] ...` warnings, and each successful
sync prints a line with its commit.

Below the last result, the widget says "Update available" if the Creator Store has a newer
rbxm-pull (§6.5).

### 6.5 Plugin versions

Collaborators may run different plugin versions: Studio only updates a plugin when the
user clicks **Update** in Manage Plugins.

- **Protocol.** Each plugin has a `PROTOCOL` number (currently 2) covering everything it
  reads and writes on the marker. It is bumped whenever any of that changes meaning. Every
  apply writes it to the marker's `Protocol`. Protocol 2 added the sync lease (§6.3) and
  automatic syncing (§6.7).
- **Older plugins are read-only.** A plugin whose `PROTOCOL` is lower than the marker's
  `Protocol` can't sync or change settings and says "Update rbxm-pull in Manage Plugins".
  This keeps an old plugin from writing state a newer one depends on. A plugin with protocol 1
  ignores the lease, but only until the first apply with protocol 2 makes it read-only.
- **Update available.** A plugin installed from the Creator Store asks it for the asset's
  `Updated` time (`MarketplaceService:GetProductInfoAsync`) when the place opens, and then every 6
  hours. If the asset is newer than the running plugin, the widget says so and where to click.
  The sync status, the icon and Output stay as they are. A failed lookup shows nothing.

How a plugin tells that its asset is newer:

- **Its asset ID** is in `plugin.Name`. Studio names a plugin from the store `cloud_<asset ID>` and a
  file in the plugins folder `user_<file name>`. A plugin with any other name than the first never
  asks.
- **Its build time** is the `BuiltAt` attribute (unix seconds) that `lute build-plugin` sets on the
  plugin's script. A plugin without it, such as one built with `rojo build pull`, never asks either.
- **The tolerance.** A build is uploaded after it was built, so an asset is always newer than its
  own build. The widget only counts one that is more than 24 hours newer
  (`CreatorStore.UPLOAD_SECONDS`).

The tolerance is a guess until rbxm-pull is on the store. If it is too short, everyone who is up to
date is told to update. If it is too long, a version published within 24 hours of the last one's
build is only announced once there is another. To keep the notice right:

- Upload a build within 24 hours of building it.
- Editing the asset's name or description may also change `Updated`, going by reports from other
  creators. If it does, everyone sees the notice until they install a build made after the edit, so
  publish a fresh build when you edit the listing.

### 6.6 Permissions

The plugin needs HTTP access to `api.github.com` and `release-assets.githubusercontent.com`
(Studio prompts once), and Script Injection to create and edit scripts.

### 6.7 Automatic syncing

The plugin polls the channel when the place opens and then every `IntervalSeconds`, whether or
not the widget is open. Each poll:

1. Does nothing while `RunService:IsRunning()`. A playtest runs in its own copies of the place,
   and that is true only there. The place you started it from keeps syncing.
2. Fetches the manifest with the last release's ETag, and stops if the release is unchanged.
3. Refuses what **Check** refuses (§6.3), and stops if the place is up to date.
4. Works out the **active owner**: the first user in `Owners` who is in the session.
5. Syncs, as **Sync now** does, if the active owner is this user. For anyone else the widget
   shows that Dev is behind, and **Sync now** works as usual.

If the active owner leaves, the next owner takes over on their next poll. The last release may
be unchanged by then, so a plugin leaves the ETag out when it is already its turn to apply that
release. It only ever applies a manifest it has just fetched.

**Who is in the session** comes from `Players`, so plugins share nothing else to agree on the
active owner. You always count as present, because `Players` is empty outside Team Create.
Nobody has checked yet that every collaborator's Studio lists everyone, or how soon it shows
that someone joined or left. While two plugins disagree, both may try to sync, and the sync
lease (§6.3) lets one of them apply.

**When it can't sync.** Nobody takes over from an active owner who is present but can't sync,
because of an older plugin, an unknown `schemaVersion`, a `ref` that isn't `AllowedRef`, or a
channel their plugin can't read. Their widget and Output say so. Anyone whose plugin can sync
sees Dev is behind and can press **Sync now**.

- If someone else holds the lease, the next poll tries again.
- If applying fails, the widget and Output say why, and the plugin leaves that build alone for
  10 minutes. **Sync now** still works, and a newer build is applied as usual.
- Undoing an automatic sync doesn't last: the next poll applies the build again. To keep an
  older build, clear `Owners` first.

**How often.** Without a token GitHub allows 60 requests an hour from an IP address, and counts
polls that find nothing new. A plugin without a token therefore polls at most every 180 s (20
requests an hour), and one with a token at most every 60 s, whatever `IntervalSeconds` says.
Changing the interval takes effect at once, and saving settings starts a poll.

## 7. Apply module (part of rbxm-pull)

Plain Luau with no plugin dependencies (`pull/src/Apply`). Its modules only require each
other, by path (`require("@self/Manifest")`), so the same source runs in the plugin, under
Lute, and in a project's own Luau Execution patch script, which pulls it in as the Lute
package `rbxm-apply` (§7.3).

```luau
Apply.apply(dataModel: DataModel, rbxm: buffer, manifest: Manifest, options: {
    dryRun: boolean?,        -- check and report, change nothing
    changeHistory: boolean?, -- one ChangeHistoryService recording (plugins only)
    appliedBy: number?,      -- user ID for the marker's AppliedBy
    onStep: ((step: string) -> ())?, -- called as each part of step 4 starts (tests)
}): Result -- { commit, replaced, added, removed, dryRun }

Apply.record(manifest, result): Record -- what was applied, for a deploy report (§7.3)
Apply.rolledBack(message: string): boolean -- whether a failed apply left the place as it was
Apply.Manifest.decode(json: string): Manifest -- refuses an unknown schemaVersion
Apply.VERSION -- the release version, e.g. "0.2.0"
```

Everything it needs from the last apply is on the marker, so it never needs an earlier
`build.json`.

### 7.1 Steps

1. Verify the size and SHA-256 of `rbxm` against `manifest.artifact` (pure-Luau SHA-256;
   about 1.7 s for 4 MiB in Studio).
2. Deserialize with `SerializationService:DeserializeInstancesAsync`. The root must be
   `RbxmDeliveryBuild` holding exactly the manifest's containers. A Rojo-built `.rbxm`
   round-trips script classes, `Source`, `RunContext`, attributes (including `Vector3` and
   `Color3` values) and tags; a Studio test applies a real rbxm-publish build to check this.
3. Resolve every target parent. If any is missing, stop **before changing anything**.
4. Inside the recording, if any:
   - **Remove** every container the marker's `Containers` lists, and everything at a path
     this manifest lists (every child of the parent with that name, not just the first).
     This also removes renamed and dropped containers. Removal is `Parent = nil` (as
     Studio's own Delete does), because a cancelled recording restores those but not
     `Destroy()`ed instances, and the rollback without a recording needs them intact too.
   - **Insert** each new container, renamed to its path's leaf name.
   - Write the marker (§6.2).
   - **Check** the result: the marker's `Commit` is the manifest's, and each container
     path resolves to exactly the inserted container.
5. Without a recording, `Destroy()` what was removed. (With one, it stays parented to nil
   so undo can bring it back.) Return what was replaced, added and removed.

Nothing inside a container is matched or kept; every script is a new instance on every
apply, so the place holds exactly what the build contains. Git owns managed code: the next
sync discards any Studio edit to it without warning. The costs:
- A collaborator with a managed script open is kicked from the script editor by every
  sync (Studio logs "Kicked from Live Scripting Session: Script was deleted"). Reopening
  the script from the Explorer shows the new source.
- A collaborator's unsaved draft of a managed script survives in the Drafts window, marked
  as deleted on the server, with **Restore script** and **Discard edit**. Choose **Discard
  edit** and make the change in git. **Restore script** puts a copy of the script in
  Workspace, outside every container, so syncs never remove it, and a restored `Script`
  runs there alongside the managed one.
- The sync is one undo step only for the collaborator who ran it. Their Ctrl+Z and Ctrl+Y
  undo and redo it for everyone through Team Create; other collaborators' history doesn't
  include it.
- References to managed instances from outside the containers (an `ObjectValue`, a
  property pointing at a ModuleScript) break on every sync. Levels should reach code
  through tags and attributes, which this doesn't affect.

### 7.2 Failure

`apply` is all or nothing in every host. Any error before step 4 changes nothing. An error
inside step 4 is rolled back and rethrown as `apply failed and was rolled back: <reason>`:

- **With a recording** (the plugin), the recording is cancelled
  (`ChangeHistoryService:FinishRecording` with `Cancel`) so Studio rolls the partial change
  back: containers removed with `Parent = nil` come back with their contents, and anything
  inserted is removed. This is tested in Studio, including a build of 5,000 scripts (rolled
  back in about half a second), and in Team Create
  ([#6](https://github.com/Gravemind1142/rbxm-delivery/issues/6)): every collaborator ends
  up with the original containers, the same instances with their Studio edits, and nothing
  inserted. The removal replicates before the rollback, though, so collaborators with a
  managed script open are still kicked from the script editor.
- **Without one** (any other host), Apply undoes the change by hand, newest first: it
  removes what it inserted, puts each removed instance back under its original parent
  (in reverse order, so nested removals come back correctly), and restores the marker's
  previous attributes, or removes the marker if it created it. The result is the same as a
  cancelled recording: the same instances, with their contents, attributes and tags, and
  in both cases a restored container ends up last among its siblings. Tested in Studio
  alongside the recording, including the 5,000-script build (about 0.6 s).

If restoring itself fails, Apply keeps restoring what it can and errors with
`apply failed and couldn't be fully rolled back (<what failed>); don't save this place:
<reason>`. That can't happen through Apply's own steps; it would take something else
changing the place mid-apply (such as a parent that refuses children).

### 7.3 In a Luau Execution task: the `rbxm-apply` package

An Open Cloud [Luau Execution](https://create.roblox.com/docs/cloud/reference/features/luau-execution)
task runs one script source against a saved place version, so CI can patch a place (for
example a Stable copy of Dev) with the same code the plugin uses, then save and publish it.

rbxm-delivery doesn't ship that script, and has no say in how it's built. What a patch
does besides applying the build (stripping PackageLinks, stamping build info, which refs
may ship), in what order, what counts as success, and how it becomes one script source are
the project's call. rbxm-delivery only ships Apply as a library for it: the Lute package `rbxm-apply`
(`pull/pkg.luau`, holding only `pull/src/Apply`). A project depends on it from this
repository, pinned to the release tag that matches its `rbxm-publish`, so the build and the
code applying it always come from the same release:

```luau
-- the project's pkg.luau
return {
    package = {
        dependencies = {
            rbxmApply = {
                sourceKind = "github",
                source = "https://github.com/Gravemind1142/rbxm-delivery",
                rev = "v0.2.0",
                target = "pull",
            },
        },
    },
}
```

`lute pkg install --vendor` copies the package's files into the project's `.lpm/`. From
there the project gets Apply into its task however it likes, as long as the task's one
script source can reach it: bundling the patch script and the package into one file, or
passing Apply as a ModuleScript in a binary input. Apply's modules only require each other
with `@self` paths, which bundlers that follow the Luau require rules and the engine itself
both resolve.

A patch script typically looks like this, in whatever shape the project's task runner
expects:

```luau
local Apply = require("@rbxmApply")

return function(ctx)
    local manifest = Apply.Manifest.decode(buffer.tostring(ctx.inputs["build.json"]))
    -- check manifest.ref against the project's allowed refs
    local result = Apply.apply(game, ctx.inputs["managed.rbxm"], manifest, {})
    -- ...the project's other steps, each checking its own result...
    return { ok = true, summary = `applied {manifest.commit}`, record = Apply.record(manifest, result) }
end
```

with errors caught and reported with `Apply.rolledBack(message)`. `lute apply-e2e` loads
Apply from the plugin model as a ModuleScript and applies the fixture build as a real
task.

What Apply gives the patch script:
- **Checks:** `Apply.Manifest.decode` refuses an unknown `schemaVersion` and a malformed
  `build.json`; `Apply.apply` checks the size and SHA-256, the build's shape and every target
  parent before changing anything, and checks its own result after (§7.1).
- **A record:** `Apply.record(manifest, result)` holds `applyVersion`, the same build fields
  as `rbxm-publish verify --format json` (`schemaVersion`, `commit`, `ref`, `builtAt`,
  `size`, `sha256`, `containers`), and `replaced`, `added`, `removed` and `dryRun`, so a
  pipeline can check that the task applied the build it verified.
- **All or nothing:** a failed apply is rolled back by hand (§7.2). `Apply.rolledBack(err)`
  is false only for an error starting `apply failed and couldn't be fully rolled back`. It
  never saves: the task runner saves only when the script returns `ok = true`, so a partial
  change from a later step isn't saved either.

Differences from the plugin:
- No user: the marker's `AppliedBy` is 0.
- No `ChangeHistoryService`: tasks lack the Plugin capability, so Apply never fetches the
  service without `changeHistory`, and rolls back by hand (§7.2).
- Native code: SHA-256 is much slower without it. `--!native` only applies at the top of a
  task's source, so the task runner, not the patch script, has to set it.
- A task is limited to 5 minutes, shared with the project's other steps. SHA-256 is about
  1.6 s per 4 MiB in Studio, and rollback of 5,000 scripts about 0.6 s.
- Run `rbxm-publish verify` (§5.2) on the build before creating the task, to fail before
  uploading anything.

## 8. Security

- **Trust root:** whoever can write the channel's release assets. Keep that to the one
  workflow on a protected branch. In a place with sync owners (§6.7), what they publish is
  applied without anyone clicking. `--allowed-ref` and `AllowedRef` only catch mistakes; they
  don't stop someone with release-write access.
- **Token:** fine-grained, read-only `contents: read` on one repo, stored per user in
  plugin settings. A private repo needs one; a public repo works without (60 requests per
  hour per IP).
- The plugin never executes downloaded code itself. It places scripts in the game, which
  run when the game runs, exactly as if `rojo serve` had put them there.
