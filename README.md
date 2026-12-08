# Lan.engine

A Chromium-based browser engine for Macs with Apple silicon. [Pinned Chromium version](chromium.pin)

## Build and preview

You'll need Xcode and Python 3. The first build downloads the Chromium source and its dependencies.

```sh
make build
make preview
```

Run `make smoke` to check page rendering and save a screenshot in `dist/preview/`. Run `make help` to list all commands.

[MIT license](LICENSE)
· [Chromium license](licenses/Chromium.txt)
· [ungoogled-chromium license](chromium/patches/ungoogled/LICENSE)
· [Patch credits](chromium/lan/NOTICES.txt)
