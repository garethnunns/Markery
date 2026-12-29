---
description: Build the app for this Mac and open it
---
Build Markery and open it, to try it.

1. `scripts/app` builds `dist/Markery.app`. If it fails, say why and stop.
2. If Markery is open, ask it to quit: `osascript -e 'quit app id "app.markery.Markery"'`. If it's still open after a few seconds it may be asking something, so say so and stop: never force it.
3. `ditto dist/Markery.app /Applications/Markery.app`, after removing the old one.
4. `open /Applications/Markery.app`

It's signed only for this Mac, so macOS may ask again whether it can use the Documents or Desktop folder after each build.
