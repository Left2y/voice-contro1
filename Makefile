PROJECT := NotchMixer.xcodeproj
SCHEME := NotchMixer
INTEGRATION_SCHEME := NotchMixerAudioIntegration
REAL_APP_INTEGRATION_SCHEME := NotchMixerRealAppIntegration
DESTINATION := platform=macOS
RELEASE_DERIVED_DATA := .build/ReleaseDerivedData
APP_NAME := Voice Contro1
LOCAL_APP := $(abspath ..)/$(APP_NAME).app

.PHONY: project build release install-local dmg release-assets test integration-test real-app-test ci clean

project:
	xcodegen generate

build: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination '$(DESTINATION)' build

release: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Release \
		-destination 'generic/platform=macOS' \
		-derivedDataPath '$(RELEASE_DERIVED_DATA)' \
		ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO \
		ENABLE_CODE_COVERAGE=NO \
		CLANG_ENABLE_CODE_COVERAGE=NO \
		CLANG_COVERAGE_MAPPING=NO \
		GCC_GENERATE_TEST_COVERAGE_FILES=NO \
		GCC_INSTRUMENT_PROGRAM_FLOW_ARCS=NO build

install-local: release
	ditto '$(RELEASE_DERIVED_DATA)/Build/Products/Release/$(APP_NAME).app' '$(LOCAL_APP)'
	./scripts/sign-local.sh '$(LOCAL_APP)'

dmg: release
	./scripts/package-dmg.sh '$(RELEASE_DERIVED_DATA)/Build/Products/Release/$(APP_NAME).app'

release-assets: release
	./scripts/package-release.sh '$(RELEASE_DERIVED_DATA)/Build/Products/Release/$(APP_NAME).app'

test: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination '$(DESTINATION)' test

integration-test: project
	xcodebuild -project $(PROJECT) -scheme $(INTEGRATION_SCHEME) -destination '$(DESTINATION)' -only-testing:NotchMixerTests/AudioTapIntegrationTests test

real-app-test: project
	xcodebuild -project $(PROJECT) -scheme $(REAL_APP_INTEGRATION_SCHEME) -destination '$(DESTINATION)' -only-testing:NotchMixerTests/RealApplicationAudioTests test

ci:
	./scripts/ci-deep.sh

clean:
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) clean
