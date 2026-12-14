.PHONY: test
.PHONY: compare

test:
	nvim -u test/minimal_init.lua

compare:
	emacs -q
