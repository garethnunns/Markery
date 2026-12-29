---
description: Bring in changes from git, and say what's new
argument-hint: [anything to look out for]
---
Bring this project up to date and say what was found. $ARGUMENTS

1. **This project, from git.** `git fetch`, then say what GitHub has that this copy doesn't (`git log --stat HEAD..@{u}`), and `git pull --ff-only`, whatever is uncommitted. Say what was uncommitted, so it can be told apart from what came in.
   - Anything that stops it - a change here to a file that is coming in, or the branch gone its own way from GitHub's - stop and ask rather than stash, merge or rebase.
   - **Other branches.** Flag any branch on GitHub with commits that this copy or `main` doesn't have (`git fetch --prune`, then `git log main..<branch>` for each of `git branch -r`): say which, and what is on it. It only says; bringing one in is asked for.
2. **Issues, pull requests and checks.** `gh issue list`, `gh pr list` and `gh run list --limit 3`: say what's new, or failing, briefly.
3. **MAson.** Its latest release (`gh release view --repo garethnunns/mason`): say if it has moved on in a way that touches timecodes or sequences.
4. **Check it**: `scripts/verify`, if anything came in.
5. **Say what was found**, and anything that needs a decision. Don't commit; `/commit` does that.
