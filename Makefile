.PHONY: build install test
build:
	Scripts/build.sh
install:
	Scripts/build.sh --install
test:
	Scripts/test.sh
