.PHONY: build debug app test run clean

build: app

test:
	chmod +x scripts/run-tests.sh scripts/vision_ocr.swift
	./scripts/run-tests.sh

app:
	chmod +x scripts/bundle-app.sh scripts/vision_ocr.swift
	./scripts/bundle-app.sh release

debug:
	chmod +x scripts/bundle-app.sh scripts/vision_ocr.swift
	./scripts/bundle-app.sh debug

run: app
	open /Applications/Gecko.app

clean:
	rm -rf .build dist
