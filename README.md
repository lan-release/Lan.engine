# Lan.engine

A Chromium-based browser engine for Macs with Apple silicon. [Pinned Chromium version](chromium.pin)

## Build and preview

You'll need Xcode and Python 3. The first build downloads the Chromium source and its dependencies.

```sh
make build
make preview
```

`make smoke` uses a disposable profile to test rendering, page handover colors, tab history, independent session storage in duplicated tabs and Peek windows,
and importing synthetic history from SQLite. It checks the optional password prompt callback without saving credentials.
It writes a screenshot to `dist/preview/`. Run `make help` to list all commands.

## Test with Lan.app

After `make build`, a sibling Lan.app checkout can use the local framework with its own test profile.
Run these commands from Lan.engine.

```sh
out="$(make -s output-dir)"
(cd ../Lan.app && LAN_ENGINE_OUT="$out" LAN_ENGINE_TEST=1 scripts/build.sh debug)
```

The resulting `../Lan.app/build/engine/Lan.app` uses the local framework. Regular Lan builds keep the release in `engine.pin`.

[MIT license](LICENSE)
· [Chromium license](licenses/Chromium.txt)
· [ungoogled-chromium license](chromium/patches/ungoogled/LICENSE)
· [Patch credits](chromium/lan/NOTICES.txt)
