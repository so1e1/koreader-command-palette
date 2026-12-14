RUNTIME := main.lua palette.lua matcher.lua _meta.lua lib
KO := vendor/koreader

.PHONY: lint fmt fmt-check check install test

fmt:
	stylua main.lua tests/

fmt-check:
	stylua --check main.lua tests/

lint:
	selene main.lua palette.lua matcher.lua

check: fmt-check lint

# Install onto a USB-mounted reader (KOReader must live at applications/koreader)
# usage: make install MOUNT=/path/to/reader
install:
	test -n "$(MOUNT)" || { echo "usage: make install MOUNT=/path/to/reader"; exit 1; }
	mkdir -p "$(MOUNT)/applications/koreader/plugins/cmdpalette.koplugin"
	cp -r $(RUNTIME) "$(MOUNT)/applications/koreader/plugins/cmdpalette.koplugin/"
	sync "$(MOUNT)"

# Run the matcher tests against the system LuaJIT/lua if available
test:
	@command -v luajit >/dev/null && luajit tests/test_matcher.lua \
		|| echo "no luajit available; matcher tests skipped"
