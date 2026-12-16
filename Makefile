RUNTIME := main.lua palette.lua matcher.lua _meta.lua lib
KO := vendor/koreader

.PHONY: lint fmt fmt-check check install test dist

fmt:
	stylua main.lua tests/test_matcher.lua

fmt-check:
	stylua --check main.lua tests/test_matcher.lua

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

# Release zip: runtime files + README/LICENSE only (no vendor/tests/docs).
# Upload with: gh release upload v0.1.0 /tmp/cmdpalette.zip --clobber
dist:
	@command -v zip >/dev/null || { echo "zip not available"; exit 1; }
	rm -f /tmp/cmdpalette.zip /tmp/cmdpalette.koplugin
	cp -r . /tmp/cmdpalette.koplugin
	rm -rf /tmp/cmdpalette.koplugin/vendor /tmp/cmdpalette.koplugin/tests \
	       /tmp/cmdpalette.koplugin/tools /tmp/cmdpalette.koplugin/docs \
	       /tmp/cmdpalette.koplugin/.git /tmp/cmdpalette.koplugin/Makefile \
	       /tmp/cmdpalette.koplugin/.gitignore /tmp/cmdpalette.koplugin/.luacheckrc \
	       /tmp/cmdpalette.koplugin/selene.toml /tmp/cmdpalette.koplugin/stylua.toml \
	       /tmp/cmdpalette.koplugin/koreader.yml \
	       /tmp/cmdpalette.koplugin/.codegraph \
	       /tmp/cmdpalette.koplugin/lib/mobdebug.lua
	cd /tmp && zip -qr cmdpalette.zip cmdpalette.koplugin/
	rm -rf /tmp/cmdpalette.koplugin
	@echo "wrote /tmp/cmdpalette.zip"
