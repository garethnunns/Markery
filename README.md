# Markery

<img src="assets/logo.svg" alt="Markery logo" width="80" align="left">

### Markers for live shows
[![Checks](https://github.com/garethnunns/Markery/actions/workflows/ci.yml/badge.svg)](https://github.com/garethnunns/Markery/actions/workflows/ci.yml) [![macOS](https://img.shields.io/badge/macOS-15%2B-1fc98b)](#installing) [![License: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-blue)](LICENSE)

<br clear="left">

A Mac app for marking up music for live shows. Import the tracks and stems, set up the beat grid, add markers and cues, then send them to grandMA3, Reaper or a CSV file, with timecode to match.

![A track with its stems, sections and markers](docs/images/track.png)

**[Download the latest version](https://github.com/garethnunns/Markery/releases/latest)**. [The help](docs/help.md) says what it does and how, and [the roadmap](docs/roadmap.md) has what's coming.

- A project is a folder. Keep it on your Mac, Dropbox, Google Drive or a NAS, with no account.
- Changes are kept in the project's history, with who made them and when.
- Timecode goes out as LTC, MTC and Art-Net, and markers send MIDI and OSC.
- grandMA3 is connected through [MAson](https://github.com/garethnunns/MAson).

## Installing

You'll need macOS 15 or later, on Apple silicon.

1. Download the `.dmg` from [the latest release](https://github.com/garethnunns/Markery/releases/latest), open it, and drag Markery to Applications.
2. Open Markery. It isn't signed by Apple yet, so macOS will stop it the first time: click **Done**.
3. Go to **System Settings > Privacy & Security**, scroll down to where it mentions Markery, and click **Open Anyway**.

After that it can update itself: choose **Markery > Check for Updates…**. **Help > Demo Project…** downloads something to look round.

## Building it

You'll need Xcode 26 or later. [CONTRIBUTING.md](CONTRIBUTING.md) explains how it's put together.

```sh
scripts/app      # builds dist/Markery.app
scripts/verify   # runs the checks
```

## Licence

[AGPL-3.0](LICENSE), held by Generative Noise. You can use it, change it and host it yourself. If you change it and offer it to others, including over a network, you have to share your changes under the same licence.

Stems are split by [markery-stems](https://github.com/garethnunns/markery-stems), which can be used without Markery. It runs [MVSEP's 53-stem model](https://github.com/ZFTurbo/Music-Source-Separation-Training), by Roman Solovyev. Both are MIT, and their licences are in the app. Lyrics can be found by [Whisper](https://github.com/openai/whisper), run by [whisper.cpp](https://github.com/ggml-org/whisper.cpp): both are MIT, and the licence is in the app too. Updates are found and installed by [Sparkle](https://sparkle-project.org), which is MIT.

The demo project isn't under the AGPL: its music is *20/20* and *Together On Our Own* by [Josh Woodward](https://www.joshwoodward.com), split into stems, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/), and *Curse of the Sun* by WangleLine, with its stems put together in fewer, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

Markery can send over NDI® if it's already on your Mac. NDI's library isn't open source, and isn't part of Markery. NDI® is a registered trademark of Vizrt NDI AB: [ndi.video](https://ndi.video).
