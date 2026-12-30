# Picking this up

What somebody carrying on needs that isn't in the code. `docs/requirements.md` is all that's wanted, and `docs/roadmap.md` the order. Keep this short and up to date: take things out once they're done.

## Next, for 0.1

1. Splitting stems on the Mac, included in the app with nothing to sign up for: Gareth's decision, rather than MVSEP's API. Two models are clearly MIT (see the learnings): MVSEP's own 53-stem one, for the drums one by one and the rest, and SubRoformer. The 53-stem one is converted to Core ML in `../markery-stems` (not on GitHub yet) and is fast enough. Next: Gareth's view of how it sounds, then a Swift package there to run it, then Split Stems in the app. A tempo that ramps is found as steps, which could become a ramp.
2. More than one list, a project's own stem types, and layouts.
3. The release: help, pictures, signing. `demo-project` makes the project to use in them.

## Only Gareth can do

- Join the Apple Developer Program, before 0.1 is public: the DMG can't be notarised without it.
- Say when the repository goes public.
- Sample files from LiveEdit, CuePilot and CuePoints.

`markery.app` is registered with Cloudflare, and the trademark check is done.

To test against grandMA3, run `GrandMA3Tests` with `MASON=127.0.0.1:8089`: it adds its own things to the show and deletes them.

## Not tried yet

- The key it finds, against songs whose key is known
- An interface with more than two outputs, and unplugging one while it plays
- Our LTC into a console or Reaper, and reading LTC recorded off a real machine
- Dragging files in from Finder by hand
- Two hours of playback with the Mac sleeping part way, before 0.1

60 of Gareth's real Reaper projects were read without an error, up to 2,998 markers in 62 ms. Ask where they are: they're real shows, so only counts and errors come out of them.
