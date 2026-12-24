---
name: releasing-ha2fhem
description: Use when cutting, tagging, publishing or rolling out a new ha2fhem version, or when the user says "release", "neue version", "ausrollen", "v0.x.y", or asks how ha2fhem reaches Home Assistant.
---

# Releasing ha2fhem

Codeberg is the origin; GitHub is a converted mirror that carries the
releases; the Home Assistant Marketplace (built-in integration `marketplace`,
HA 2026.11+, the successor of HACS) is the only way the code reaches Home
Assistant. It still reads `hacs.json`.

## Delegate the run

This is a mechanical checklist, so hand it to a cheaper model instead of
running it in the main thread:

```
Agent(subagent_type="general-purpose", model="sonnet",
      description="Release ha2fhem vX.Y.Z",
      prompt="Read .claude/skills/releasing-ha2fhem/SKILL.md in
              /home/dev/scm/ha2fhem and execute it for version X.Y.Z.
              Report each step's result, and stop and report if any
              gate fails.")
```

Use `model="haiku"` for a pure patch release with no code review needed.
The main thread still decides the version number and reviews the diff
before delegating — the subagent does not judge whether the release is
ready.

## Never deploy to Home Assistant by hand

**Home Assistant is updated through the Marketplace only.** Do not `scp`,
`rsync`, `tar`, `ssh` or otherwise write into
`/config/custom_components/ha2fhem` on the production HA (10.21.30.42), and
do not restart HA to activate code you copied there.

No exceptions:
- Not "just this once to test it"
- Not "the Marketplace is slower"
- Not because a manual copy is already there from an earlier release
- Not even with the user's SSH key working and `sudo` available

The Marketplace installs integrations into that very directory and keeps its
own record of them (`/config/.storage/marketplace.repositories`, field
`version_installed`). A hand-copy does not create a second install: it
overwrites the Marketplace's files behind its back, so the recorded version
no longer matches what is on disk. Some commands require the user to have
accepted the Marketplace warning; never accept it on the user's behalf.

Publishing the GitHub release **is** the deployment. What you may do on
request is drive the Marketplace itself, which goes through its bookkeeping
and is the sanctioned path, not a workaround. Over HA's websocket API
(`ws://<host>:8123/api/websocket`, auth with `HA_TOKEN`, admin required;
`hacs/...` commands no longer exist and return `unknown_command`):

1. The catalog is checked every 6 hours and custom repositories every 48
   hours (only with a connected GitHub account), so a fresh tag can stay
   invisible. Force it:
   `{"id":1,"type":"marketplace/repository/refresh","repository":"<repo id>"}`
   with the numeric repository id (`1292217807` for ha2fhem). The new version
   shows up within about 10 s. `marketplace/repositories/list` (read-only:
   id, full_name, installed_version, available_version) shows it;
   `marketplace/repository/info` takes `repository_id`, not `repository`.
2. `update.ha2fhem_update` flips to `on` with the new `latest_version`.
   Install with the ordinary HA service `update/install` on that entity.
3. Check the config: `POST /api/config/core/check_config` must report
   `valid`. Then restart HA (`homeassistant/restart`, about 60 s) so the new
   modules load.
4. Verify after the restart: `marketplace/repositories/list` shows
   `installed_version` equal to the new tag, the ha2fhem config entry is
   `loaded`, and the system log (`system_log/list`) has no new ha2fhem errors.

## The two sides ship differently

| Side | How it reaches the user |
|---|---|
| HA integration (`custom_components/`) | GitHub release → Marketplace. Needs the manifest bump, the tag and the release. |
| FHEM module (`fhem/`) | Codeberg **raw, branch main** — `update all https://codeberg.org/bstaeheli/ha2fhem/raw/branch/main/fhem/controls_ha2fhem.txt` then `shutdown restart`. No tag, no release: pushing to main only makes the module available; it is installed when the user runs those two FHEM commands. |

So a FHEM-only change needs `sh tools/gen-controls.sh` committed and a push
to main, nothing else — but `controls_ha2fhem.txt` carries each file's size
and mtime, so a stale controls file means FHEM silently keeps the old
module. Regenerate it whenever anything under `fhem/` changes.

## Gates — all must pass before tagging

| Gate | Command |
|---|---|
| FHEM tests | `prove -r tests/fhem` |
| HA tests | `<venv>/bin/python -m pytest tests/ -q` (no system pytest; make a venv) |
| Version bumped | `custom_components/ha2fhem/manifest.json` |
| Translations in sync | `diff custom_components/ha2fhem/strings.json custom_components/ha2fhem/translations/en.json` must be empty |
| Docs match config surface | `custom_components/ha2fhem/README.md` table lists every config-flow field |

`strings.json` and `translations/en.json` are the same file by convention.
Editing only one is the easiest mistake in this repo — it has already
shipped broken once.

## Steps

```bash
cd /home/dev/scm/ha2fhem          # required: .envrc is sourced relatively
set -a; . ./.envrc; set +a        # never silence stderr here
test -n "$HA_URL" || exit 1       # proves the sourcing actually worked

git commit                        # no Claude-Session link, Co-Authored-By or "Generated with" trailer
git tag -a vX.Y.Z -m "..."
git push origin main && git push origin vX.Y.Z
sh tools/mirror-to-github.sh      # SHA-256 -> SHA-1 conversion, force-push
```

Then create the GitHub release via REST (`GITHUB_MIRROR_REPO` /
`GITHUB_MIRROR_TOKEN` from `.envrc`), `POST /repos/{repo}/releases` with
`tag_name`, `name`, `body`. Verify afterwards that
`/repos/{repo}/contents/custom_components/ha2fhem/manifest.json?ref=vX.Y.Z`
reports the new version — that is what the Marketplace will fetch.

**Codeberg releases do not work.** The repo uses the SHA-256 object
format; Codeberg's release API answers "target couldn't be found". Push
the tag there, but create the release only on GitHub. Do not spend time
retrying Codeberg.

## Common mistakes

| Mistake | Consequence |
|---|---|
| `cd`ing away from the repo root mid-session | `. ./.envrc` fails silently, env vars are empty, and commands hit empty URLs while looking like timeouts |
| Silencing stderr on `. ./.envrc` | Hides the failure above; always `test -n "$HA_URL"` after sourcing |
| Updating `translations/en.json` only | `strings.json` ships stale labels |
| Assuming a config-entry reload picks up new code | It does not reload Python modules; only an HA restart does — and the user does that after their Marketplace update |
| Forgetting `tools/mirror-to-github.sh` | Tag exists on Codeberg, the Marketplace sees nothing |
