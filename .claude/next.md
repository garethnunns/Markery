# Picking this up

What somebody carrying on needs that isn't in the code. `docs/requirements.md` is all that's wanted, and `docs/roadmap.md` the order. Keep this short and up to date: take things out once they're done.

## Next, for 0.1

1. The beat grid. The format has `tempo` already; `Document.snap` is where beats join markers and sections.
2. Timecode out. The engine makes LTC (`mk_set_ltc`); MTC, Art-Net, the song's `startTimecode` and all of the screen for it are to do.
3. Reaper, grandMA3 and CSV. Gareth's Marker Manager for After Effects has Reaper's web interface, CSV and timecode in `src/core`, with tests to port. grandMA3 needs nothing more of MAson, but does need the version after 0.5.0.
4. More than one list, a project's own stem types, and layouts.
5. The release: help, pictures, a made-up demo project, signing.

## Only Gareth can do

- Join the Apple Developer Program, before 0.1 is public: the DMG can't be notarised without it.
- Say when the repository goes public.
- Sample files from LiveEdit, CuePilot and CuePoints.

`markery.app` is registered with Cloudflare, and the trademark check is done.

## Not tried yet

- An interface with more than two outputs, and unplugging one while it plays
- Our LTC into a console or Reaper, and reading LTC recorded off a real machine
- Dragging files in from Finder by hand
- Two hours of playback with the Mac sleeping part way, before 0.1

Gareth has real Reaper projects to test against. Ask where they are: they're real shows, so only counts and errors come out of them.
