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
4. **Markery Stems**, which splits them: it has changes of its own, and Markery keeps to one commit of it (`revision` in `Packages/MarkeryKit/Package.swift`) and one release of its models (`version` in `scripts/stems`).
   - `git -C ../markery-stems status -sb`, then `git -C ../markery-stems pull --ff-only`. Anything that stops it: say so, and go no further with it.
   - Say what's in it that Markery hasn't got (`git -C ../markery-stems log --stat <revision>..origin/main`), and whether any of it is code or models and not only words. Then its latest release (`gh release view --repo garethnunns/markery-stems`), issues and pull requests.
   - Say whether Markery should move on to it. Moving is asked for, as the splitting is tried again afterwards.
5. **The models that split stems.** Only look, never download: a new one is big, and its licence comes first.
   - `gh release list --repo ZFTurbo/Music-Source-Separation-Training --limit 5`: anything after v1.0.24, and above all a newer version of the 53-stem model (v1.0.21, `mvsep_mega_model_bs_roformer_53_stems_v1`) or another that does the drums one by one.
   - `gh issue view 245 --repo ZFTurbo/Music-Source-Separation-Training --comments`: whether its author has said anything new about the licence since 13 December 2026. **A licence that has changed or been taken back is the first thing to say.**
   - `gh release list --repo ArchiMickey/SubRoformer`, its latest commits, and `curl -s https://huggingface.co/api/models/archimickey/SubRoformer` for `lastModified` and the `license` tag: changes since 13 December 2026.
   - Say what's new, what it splits, how well by its own figures, and its licence. Then bring the version and dates here up to date, and add anything worth knowing to the learnings.
6. **Check it**: `scripts/verify`, if anything came in.
7. **Say what was found**, and anything that needs a decision. Don't commit; `/commit` does that.
