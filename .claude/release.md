# Making a release

What `/patch`, `/minor` and `/major` do, once they have said how the version goes up. Pushing the tag is what publishes it: the Release workflow runs the checks, builds the app, and puts `Markery-<version>.dmg` on GitHub with `docs/release-notes/<version>.md` as its notes. `appcast.xml` goes with it, which tells copies of Markery that there's an update: they look at `markery.app/version`, which leads to the latest release's. It's signed with `SPARKLE_KEY`, a secret of the repository, whose other half is in `App/Info.plist`. It isn't signed or notarised yet, so the README says how to open it the first time: once there's a Developer ID, that's added to `scripts/dmg`, and those words come out.

1. **Start from GitHub's.** On `main`, up to date (`git pull --ff-only`). Say what is uncommitted, and leave out anything temporary.
2. **Set the new version**, `CFBundleShortVersionString` in `App/Info.plist`. The workflow refuses a tag that doesn't match it.
3. **Draft the release notes**, `docs/release-notes/<version>.md`: everything since the last tag, and what is uncommitted. No title, then `## New`, `## Improved` and `## Fixed`, each left out if empty: a line a change, what someone using it would notice. Anything people need to do goes in a `## Before updating` at the top.
4. **Bring the README, help and roadmap up to date**, and take the screenshots in `docs/images` again with the demo project open, so they show the app as it is in this version.
5. **Check it**: the demo project downloads and opens (if the file format has changed it's made again, and published as `demo-<format>` with `--latest=false`, so that the feed for updates still finds the app), `scripts/verify`, `scripts/dmg`, `playback-soak` for 30 minutes, and a project from the last release opened. Stop and say what fails rather than release around it.
6. **Spell and grammar check** the notes and changed docs: list each fix proposed.
7. **Stop and ask for them to be read.** Commit nothing until told they are right.
8. **Commit, push and merge**: on a branch, as `/commit` does, then a pull request, merged once GitHub's checks pass, as `main` takes nothing else. That publishes nothing; the tag does.
9. **Stop and ask before publishing**: whether to push the tag, on `main` as merged. Once pushed, a `v` tag can't be moved or deleted. Only once told to, push it, watch the workflow, and give the release's link.
10. **Once it's out**, change the version, its link and the download's on markery.app: `site/index.html` in markery-site.
