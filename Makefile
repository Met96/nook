# Nook dev commands. Run `make hooks` once after cloning.
.PHONY: build install test precommit snapshot hooks version dmg release

build:      ## compile build/Nook.app (no install)
	./build.sh --no-install

install:    ## build, install to /Applications and launch
	./build.sh

test:       ## compile (debug) and run the self-test
	@mkdir -p build && swiftc -Onone -suppress-warnings main.swift -o build/nook-test && build/nook-test --selftest

precommit:  ## what the git hooks run: self-test + secret scan of staged changes
	@$(MAKE) -s test
	@! git diff --cached -U0 -- . ':!.githooks' ':!Makefile' | grep -nE '^\+.*(sk-ant-[A-Za-z0-9_-]{8,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_|AKIA[0-9A-Z]{16}|BEGIN [A-Z ]*PRIVATE KEY)' \
	  || (echo "✕ staged changes look like they contain a secret" && false)
	@echo "✓ precommit passed"

snapshot:   ## render every tab with sample data into docs/
	./build.sh --no-install && build/Nook.app/Contents/MacOS/Nook --snapshot docs

hooks:      ## run precommit on every commit and build + test on every push
	git config core.hooksPath .githooks && echo "✓ hooks enabled"

version:    ## set the version: make version V=2.1.0
	@[ -n "$(V)" ] || (echo "usage: make version V=x.y.z" && false)
	@echo "$(V)" > VERSION && echo "✓ VERSION = $(V), then commit and: make release"

dmg:        ## build build/Nook.dmg, the drag-to-Applications installer
	./build.sh --no-install
	@mkdir -p build/dmg && cp -R build/Nook.app build/dmg/ && ln -sfn /Applications build/dmg/Applications
	@# diskutil image is macOS 26+; hdiutil create is deprecated there and fails with "resource busy"
	@diskutil image create from --format UDZO --volumeName Nook build/dmg build/Nook.dmg 2>/dev/null \
	  || hdiutil create -volname Nook -srcfolder build/dmg -ov -format UDZO build/Nook.dmg
	@echo "✓ build/Nook.dmg"

release:    ## tag v$(VERSION), push the tag and publish build/Nook.dmg as a GitHub release
	@git diff --quiet HEAD || (echo "✕ commit your changes first" && false)
	git tag v$$(cat VERSION) && git push origin v$$(cat VERSION)
	@# the DMG comes after the push: the pre-push hook rebuilds, which wipes build/
	$(MAKE) dmg
	gh release create v$$(cat VERSION) build/Nook.dmg --title "Nook $$(cat VERSION)" --generate-notes
