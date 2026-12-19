.PHONY: test compare diff sync docs

# NOTE: kitty is hardcoded here
test:
	kitty -e nvim --clean -u test/minimal_init.lua

compare:
	emacs -q

diff:
	diff --color=always ./lua/dired/* ~/.config/nvim/lua/dired/*

sync:
	cp -r ./lua/dired/* ~/.config/nvim/lua/dired/

docs:
	nvim --headless --clean -l scripts/gendoc.lua
