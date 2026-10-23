# ExplainOnVideo — build and install locally.
#   make            build the app bundle
#   make install    build and install to ~/Applications (override with PREFIX=/Applications)
#   make run        build and open the app from the build folder
#   make selftest-build  build with the --autoprueba self-tests compiled in (local only)
#   make open       open the installed app
#   make uninstall  remove the installed app
#   make clean      remove build products
#   make doctor     check toolchain, signing, build, install and terminal permissions
#   make doctor-fix same checks, and request what can be requested automatically

APP_NAME   := ExplainOnVideo
BUNDLE_ID  := local.explainonvideo.app
BUILD_APP  := build/$(APP_NAME).app
PREFIX     ?= $(HOME)/Applications
INSTALLED  := $(PREFIX)/$(APP_NAME).app
# PREFIX is interpolated into quoted shell recipes; reject anything that could break the quoting.
define NEWLINE


endef
ifneq ($(findstring ",$(PREFIX))$(findstring ',$(PREFIX))$(findstring `,$(PREFIX))$(findstring $$,$(PREFIX))$(findstring $(NEWLINE),$(PREFIX)),)
$(error PREFIX must not contain quotes, backticks, $$ or newlines)
endif

# Removes $(INSTALLED) only if the path really ends in /$(APP_NAME).app.
SAFE_RM = case "$(INSTALLED)" in */$(APP_NAME).app) rm -r "$(INSTALLED)";; *) echo "Refusing to remove: $(INSTALLED)" >&2; exit 1;; esac

LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

.DEFAULT_GOAL := build
.PHONY: build selftest-build install uninstall run open quit clean help doctor doctor-fix

doctor:
	@PREFIX="$(PREFIX)" ./scripts/doctor.sh

doctor-fix:
	@PREFIX="$(PREFIX)" ./scripts/doctor.sh --fix

help:
	@sed -n 's/^#   //p' Makefile

build:
	./build.sh

selftest-build:
	SELFTEST=1 ./build.sh

# Quits a running copy first so the bundle is not replaced while in use.
quit:
	@osascript -e 'tell application id "$(BUNDLE_ID)" to quit' >/dev/null 2>&1 || true
	@sleep 1

# Replaces any previous install so no stale files are left behind.
install: build quit
	@mkdir -p "$(PREFIX)"
	@if [ -d "$(INSTALLED)" ]; then $(SAFE_RM); fi
	ditto "$(BUILD_APP)" "$(INSTALLED)"
	codesign --verify --strict "$(INSTALLED)"
	@$(LSREGISTER) -f "$(INSTALLED)" >/dev/null 2>&1 || true
	@echo "Installed: $(INSTALLED)"
	@echo "Next: run 'make open'. On first launch the app checks Camera, Microphone and Screen Recording."
	@echo "      Run 'make doctor' any time to check the setup."

uninstall: quit
	@if [ -d "$(INSTALLED)" ]; then $(SAFE_RM) && echo "Removed: $(INSTALLED)"; else echo "Not installed: $(INSTALLED)"; fi

run: build quit
	open "$(BUILD_APP)"

open:
	open "$(INSTALLED)"

clean:
	swift package clean
	@if [ -d build ]; then rm -r build; fi
	@if [ -d .build/AppIcon.iconset ]; then rm -r .build/AppIcon.iconset; fi
