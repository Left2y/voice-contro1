PROJECT := NotchMixer.xcodeproj
SCHEME := NotchMixer
DESTINATION := platform=macOS

.PHONY: project build test clean

project:
	xcodegen generate

build: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination '$(DESTINATION)' build

test: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination '$(DESTINATION)' test

clean:
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) clean
