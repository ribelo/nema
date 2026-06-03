.PHONY: all build install test clean

all: build install

build:
	nix develop -c dune build --profile=release @install

install:
	nix develop -c dune install

test:
	nix develop -c dune runtest --force

clean:
	nix develop -c dune clean
