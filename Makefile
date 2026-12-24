# Version comes from the latest tag, e.g. v1.2.0; override with `make dist VERSION=...`.
VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo dev)
NAME    := ambient-weather
DIST    := dist
ZIP     := $(DIST)/$(NAME)-$(VERSION).zip

# Everything a user needs, placed at the top level of the zip.
FILES := ambient_weather.star manifest.yaml README.md LICENSE preview.png preview_64x32.png

PYTHON ?= python3
PIXLET ?= pixlet

.PHONY: all test lint dist clean

all: lint test

test:
	$(PYTHON) -m unittest discover -s tests -v

lint:
	$(PIXLET) check .

dist: $(ZIP)

$(ZIP): $(FILES)
	@mkdir -p $(DIST)
	rm -f $@
	zip -X -j $@ $(FILES)
	@echo "Created $@"

clean:
	rm -rf $(DIST)
