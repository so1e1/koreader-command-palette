PLUGIN := plugins/cmdpalette.koplugin
KO := vendor/koreader

.PHONY: lint fmt fmt-check check install

fmt:
	stylua plugins/

fmt-check:
	stylua --check plugins/

lint:
	selene plugins/

check: fmt-check lint

# Install onto a USB-mounted reader (KOReader must live at applications/koreader)
# usage: make install MOUNT=/media/sole/4B3E-51A2
install:
	test -n "$(MOUNT)" || { echo "usage: make install MOUNT=/path/to/reader"; exit 1; }
	cp -r $(PLUGIN) "$(MOUNT)/applications/koreader/plugins/"
	sync "$(MOUNT)"

# Run the matcher tests against the system LuaJIT/lua if available
test:
	@command -v luajit >/dev/null && luajit tests/test_matcher.lua \
		|| echo "no luajit available; matcher tests skipped"
