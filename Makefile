.PHONY: build debug app install test run clean

build: app

test:
	chmod +x scripts/run-tests.sh scripts/vision_ocr.swift
	./scripts/run-tests.sh

app:
	chmod +x scripts/bundle-app.sh scripts/vision_ocr.swift
	./scripts/bundle-app.sh release

install:
	chmod +x scripts/bundle-app.sh scripts/vision_ocr.swift
	GECKO_INSTALL=1 ./scripts/bundle-app.sh release

debug:
	chmod +x scripts/bundle-app.sh scripts/vision_ocr.swift
	./scripts/bundle-app.sh debug

run: app
	GECKO_DISABLE_AUTO_MOVE=1 open dist/Gecko.app

clean:
	rm -rf .build dist
