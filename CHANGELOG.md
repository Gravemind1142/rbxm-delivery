# Changelog

Notable changes to rbxm-publish and rbxm-pull. They share a version number and are released
together.

## Unreleased

- **Automatic syncing.** Add sync owners in rbxm-pull's settings, and new builds are applied
  without anyone pressing **Sync now**, by the plugin of the first owner who is in the Team
  Create session. rbxm-pull now checks the channel every 180 seconds by default, whether or not
  its widget is open. If the active owner's plugin can't sync, it says why
  ([#1](https://github.com/Gravemind1142/rbxm-delivery/issues/1)).
- rbxm-pull's toolbar button shows whether the place is up to date, behind, or can't sync, without
  opening the widget ([#4](https://github.com/Gravemind1142/rbxm-delivery/issues/4)).
- rbxm-pull says how many builds a place is behind ("Dev is behind by 3 builds"). rbxm-publish now
  records the channel's latest 100 builds in the release body for this, so update the Action or
  CLI too. The count appears after its first publish
  ([#4](https://github.com/Gravemind1142/rbxm-delivery/issues/4)).
- rbxm-pull says **Update available** in its widget when the Creator Store has a newer version of it.
  This only works for a copy installed from the Creator Store, where rbxm-pull isn't published yet
  ([#3](https://github.com/Gravemind1142/rbxm-delivery/issues/3)).
- rbxm-pull shows a failed **Sync now**, **Re-sync** or settings change in red in the widget
  and logs it to Output as a warning. Successful syncs are logged with their commit
  ([#11](https://github.com/Gravemind1142/rbxm-delivery/issues/11)).
- rbxm-pull's settings fields show what another collaborator saved, without overwriting a
  field you are editing. Before, they could stay empty or out of date, and **Save** then
  overwrote the other person's settings. When someone else sets the place up, your widget
  checks the channel by itself
  ([#10](https://github.com/Gravemind1142/rbxm-delivery/issues/10)).
- Only one person can sync a place at a time. If someone else is syncing, **Sync now** and
  **Re-sync** say who instead of applying. Each sync takes about 2 s longer
  ([#2](https://github.com/Gravemind1142/rbxm-delivery/issues/2)).
- **Everyone who uses rbxm-pull in a place should update together.** The marker protocol is
  now 2. After the first sync with this version, rbxm-pull 0.2.0 and older can't sync or
  change settings in that place until they are updated.
- When another collaborator switches the channel or syncs a build your widget hasn't seen,
  rbxm-pull checks the channel again. Before, **Sync now** could apply the old channel's build
  or put an older build over theirs.
- The publish Action works on Windows runners whose Git Bash has no `unzip`, such as the
  December 2026 `windows-latest` image.

## 0.2.0

- **`rbxm-publish verify`** checks a build directory without publishing it (schema version,
  size and SHA-256, optionally the ref), with `--format json` for pipelines
  ([#15](https://github.com/Gravemind1142/rbxm-delivery/issues/15)).
- **`rbxm-apply` Lute package** (`pull/pkg.luau`): the plugin's Apply as a library, so a
  project can apply a build from its own Open Cloud Luau Execution patch script. Depend on
  it with `sourceKind = "github"`, `target = "pull"` and the release tag as `rev`; how the
  patch script becomes one task source is up to the project. New `Apply.record` (what was
  applied, with the same build fields as `rbxm-publish verify --format json`),
  `Apply.rolledBack` and `Apply.VERSION`
  ([#13](https://github.com/Gravemind1142/rbxm-delivery/issues/13)).
- Apply's modules require each other by path (`require("@self/Manifest")`) instead of
  `require(script.Manifest)`, so the same source runs in the plugin, under Lute and in a
  project's task.
- Apply is all or nothing in every host: without a ChangeHistoryService recording it now
  rolls a failed apply back by hand, and it checks the result before finishing
  ([#14](https://github.com/Gravemind1142/rbxm-delivery/issues/14)).
- `build.json` with a container inside another container (or listed twice) is refused by
  rbxm-pull and `rbxm-publish verify`/`release`. rbxm-publish never built one.

## 0.1.0

First release.

- **rbxm-publish** CLI (`build`, `release`) and GitHub Action: builds the configured
  containers of a Rojo project into `managed.rbxm` + `build.json` and publishes them to a
  rolling release channel, skipping builds older than what the channel already has.
- **rbxm-pull** Studio plugin: **Sync now** downloads a channel's build, checks its SHA-256
  and replaces the managed containers in one undoable step; **Re-sync** discards Studio edits
  to managed code; **Check** looks for a newer build. Works with public repos without a token.
- `build.json` schema version 1 and marker protocol 1.
