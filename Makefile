# Nook dev commands. Run `make hooks` once after cloning.
.PHONY: build install test precommit snapshot hooks version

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
	@echo "$(V)" > VERSION && echo "✓ VERSION = $(V), then commit and: git tag v$(V)"
