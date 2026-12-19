.PHONY: test compare diff sync docs

# mini.nvim (for mini.doc); cloned on first `make docs` unless overridden
MINI_PATH ?= deps/mini.nvim

# NOTE: kitty is hardcoded here
test:
	kitty -e nvim --clean -u test/minimal_init.lua

compare:
	emacs -q

diff:
	diff --color=always ./lua/dired/* ~/.config/nvim/lua/dired/*

sync:
	cp -r ./lua/dired/* ~/.config/nvim/lua/dired/

docs: $(MINI_PATH)
	nvim --headless --clean --cmd "set rtp^=.,$(MINI_PATH)" \
		-c "lua require('mini.doc').setup(); MiniDoc.generate()" -c "qa!"

$(MINI_PATH):
	git clone --filter=blob:none https://github.com/nvim-mini/mini.nvim $@
