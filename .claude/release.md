# Making a release

What `/patch`, `/minor` and `/major` do, once they have said how the version goes up. There is no app or release workflow yet: until there is, say so and stop. The commit that adds them fills in where the version lives and how it's signed, notarised and published.

1. **Start from GitHub's.** On `main`, up to date (`git pull --ff-only`). Say what is uncommitted, and leave out anything temporary.
2. **Set the new version.**
3. **Draft the release notes**, `docs/release-notes/<version>.md`: everything since the last tag, and what is uncommitted. No title, then `## New`, `## Improved` and `## Fixed`, each left out if empty: a line a change, what someone using it would notice. Anything people need to do goes in a `## Before updating` at the top.
4. **Bring the README, help and roadmap up to date.**
5. **Check it**: `scripts/verify`, `playback-soak` for 30 minutes, and a project from the last release opened. Stop and say what fails rather than release around it.
6. **Spell and grammar check** the notes and changed docs: list each fix proposed.
7. **Stop and ask for them to be read.** Commit nothing until told they are right.
8. **Commit and push**, as `/commit` does. That publishes nothing; the tag does.
9. **Stop and ask before publishing**: whether to push the tag. Only once told to, push it, watch the workflow, and give the release's link.
