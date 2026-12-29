# Markery

A Mac app for marking up music for live shows. Import the songs and stems, set up the beat grid, add markers and cues, then send them to grandMA3, Reaper or a CSV file, with timecode to match.

> **Status:** just started, with nothing to download yet. [The roadmap](docs/roadmap.md) has what's coming, and in what order.

- A project is a folder. Keep it on your Mac, Dropbox, Google Drive or a NAS, with no account.
- Changes are kept in the project's history, with who made them and when.
- Timecode goes out as LTC, MTC and Art-Net.
- grandMA3 is connected through [MAson](https://github.com/garethnunns/MAson).

It will need macOS 15 or later, on Apple silicon.

## Building it

You'll need Xcode, or only its command line tools for now, as there's no app yet. [CONTRIBUTING.md](CONTRIBUTING.md) explains how it's put together.

```sh
scripts/verify
```

## Licence

[AGPL-3.0](LICENSE), held by Generative Noise. You can use it, change it and host it yourself. If you change it and offer it to others, including over a network, you have to share your changes under the same licence.
