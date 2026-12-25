# Builds on the Pi. The two development packages are unpacked below build and never installed.
SHARE = build/headers/usr/share/wayland-protocols
XML = wlr-layer-shell.xml $(SHARE)/stable/xdg-shell/xdg-shell.xml $(SHARE)/stable/viewporter/viewporter.xml
COMPILE = $(CC) -std=gnu23 -O2 -fno-math-errno -Wall -Wextra -Werror -Ibuild -Ibuild/headers/usr/include/cairo
LIBS = -lwayland-client -l:libcairo.so.2 -lm
MOMENTS = 0.8 3 5

build/identify: identify.c build/protocols.c build/protocols.h
	$(COMPILE) -Wl,-z,relro,-z,now -o $@ identify.c build/protocols.c $(LIBS)

build/protocols.h build/protocols.c &: build/headers wlr-layer-shell.xml
	set -e; for x in $(XML); do wayland-scanner client-header < $$x; done > build/protocols.h
	set -e; for x in $(XML); do wayland-scanner private-code < $$x; done > build/protocols.c

build/headers:
	mkdir -p build/deb
	cd build/deb && apt-get download libcairo2-dev wayland-protocols
	set -e; for d in build/deb/*.deb; do dpkg-deb -x $$d build/unpacked; done
	mv build/unpacked $@

check: build/identify
	$(COMPILE) -g -fsanitize=address,undefined -fno-sanitize-recover=all -o build/identify-check identify.c build/protocols.c $(LIBS)
	set -e; for t in $(MOMENTS); do ASAN_OPTIONS=detect_leaks=0 build/identify-check --png $$t build/check-$$t.png "$$(printf '\t\377José’s \360\237\223\261\342 iPhone, far longer than forty characters')"; done

.PHONY: check
.DELETE_ON_ERROR:
