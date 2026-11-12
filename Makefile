SOURCES = \
	src/header.sh \
	src/helpers.sh \
	src/banner.sh \
	src/config-builder.sh \
	src/config.sh \
	src/git-clone.sh \
	src/git-hooks.sh \
	src/git-patches.sh \
	src/git-sync.sh \
	src/network.sh \
	src/clipboard.sh \
	src/mounts.sh \
	src/bwrap.sh \
	src/docker.sh \
	src/main.sh

OUTPUT = dist/claude-cage
VERSION_STAMP = dist/.version

# Release versions live only in git tags; override with make VERSION=...
VERSION := $(shell git describe --tags --always --dirty 2>/dev/null || echo unknown)

.PHONY: all clean FORCE

all: $(OUTPUT)

$(OUTPUT): $(SOURCES) $(VERSION_STAMP) | dist
	{ sed 's/@VERSION@/$(VERSION)/' src/header.sh; \
	  cat $(filter-out src/header.sh,$(SOURCES)); } > $@
	chmod +x $@

# Only rewritten when the version changes, so a new tag or commit rebuilds
$(VERSION_STAMP): FORCE | dist
	@echo '$(VERSION)' | cmp -s - $@ || echo '$(VERSION)' > $@

dist:
	mkdir -p dist

clean:
	rm -f $(OUTPUT) $(VERSION_STAMP)
