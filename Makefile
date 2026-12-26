.NOTPARALLEL:
.PHONY: help sync apply build verify test smoke package preview output-dir

help:
	@echo "make test     Run the engine source tests"
	@echo "make sync     Fetch the pinned Chromium source, tools and Mac dependencies"
	@echo "make apply    Apply Lan's changes to the pinned checkout"
	@echo "make build    Build the native framework and browser shell"
	@echo "make verify   Check the built framework's identity, CPU and native exports"
	@echo "make smoke    Check rendering, tab and Peek storage, history import and password prompt API"
	@echo "make package  Write the framework archive, checksum and security manifest to dist/"
	@echo "make preview  Open an interactive AppKit window using the built framework"
	@echo "make output-dir  Print the local GN output path for the current architecture"

sync apply build verify smoke package preview output-dir:
	@./scripts/engine.sh $@

test:
	@python3 -B -m unittest discover -s tests
