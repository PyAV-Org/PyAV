LDFLAGS ?= ""
CFLAGS ?= "-O0 -Wno-unreachable-code"

PYAV_PYTHON ?= python
PYAV_PIP ?= uv pip
PYTHON := $(PYAV_PYTHON)
PIP := $(PYAV_PIP)
# Empty: scripts/nimtocy.sh builds the NimToCy that CI pins.
NIMTOCY ?=


.PHONY: default build nim clean fate-suite lint test

default: build

# The Cython sources are generated from the .nim files (av/**/*.nim,
# include/*.nim) into generated/, which setup.py compiles.
nim:
	NIMTOCY=$(NIMTOCY) scripts/nimtocy.sh

build: nim
	$(PIP) install -U --pre cython setuptools
	CFLAGS=$(CFLAGS) LDFLAGS=$(LDFLAGS) $(PYTHON) setup.py build_ext --inplace --debug

clean:
	- find av -name '*.so' -delete
	- rm -rf build
	- rm -rf sandbox
	- rm -rf src
	- rm -rf generated
	- make -C docs clean

fate-suite:
	# Grab ALL of the samples from the ffmpeg site.
	mkdir -p tests/assets/fate-suite/
	rsync -vrltLW rsync://fate-suite.ffmpeg.org/fate-suite/ tests/assets/fate-suite/

lint:
	$(PIP) install --only-binary numpy,pillow --group lint
	ruff format --check av examples tests setup.py
	isort --check-only --diff av examples tests
	mypy av tests

test:
	$(PIP) install --only-binary numpy,pillow --group test
	$(PYTHON) -m pytest
