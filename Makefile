.PHONY: all build install test clean

PREFIX := $(shell opam var prefix 2>/dev/null || echo $(HOME)/.cache/opam/5.2.0+ox)
BINDIR := $(PREFIX)/bin
LINK   := $(HOME)/.local/bin/nema

all: build install

build:
	nix develop -c dune build --profile=release @install

install: build
	nix develop -c dune install
	ln -sf $(BINDIR)/nema $(LINK)

test:
	nix develop -c dune runtest --force

clean:
	nix develop -c dune clean
