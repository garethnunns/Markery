# Markery

<img src="assets/logo.svg" alt="Markery logo" width="80" align="left">

### Mark up music for live shows
[![Checks](https://github.com/garethnunns/markery/actions/workflows/ci.yml/badge.svg)](https://github.com/garethnunns/markery/actions/workflows/ci.yml) [![macOS](https://img.shields.io/badge/macOS-15%2B-1fc98b)](#building-it) [![License: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-blue)](LICENSE)

<br clear="left">

A Mac app for marking up music for live shows. Import the songs and stems, set up the beat grid, add markers and cues, then send them to grandMA3, Reaper or a CSV file, with timecode to match.

> **Status:** just started, with nothing to download yet. The app can make a project, import songs and stems, play them, add markers in lanes, sections and notes, set up the beat grid, and loop part of a song. [The roadmap](docs/roadmap.md) has what's coming, and in what order.

- A project is a folder. Keep it on your Mac, Dropbox, Google Drive or a NAS, with no account.
- Changes are kept in the project's history, with who made them and when.
- Timecode goes out as LTC, MTC and Art-Net.
- grandMA3 is connected through [MAson](https://github.com/garethnunns/MAson).

It will need macOS 15 or later, on Apple silicon.

## Building it

You'll need Xcode 26 or later. [CONTRIBUTING.md](CONTRIBUTING.md) explains how it's put together.

```sh
scripts/app      # builds dist/Markery.app
scripts/verify   # runs the checks
```

## Licence

[AGPL-3.0](LICENSE), held by Generative Noise. You can use it, change it and host it yourself. If you change it and offer it to others, including over a network, you have to share your changes under the same licence.

Stems are split by [MVSEP's 53-stem model](https://github.com/ZFTurbo/Music-Source-Separation-Training), by Roman Solovyev, which is MIT. Its licence is in the app with it.
