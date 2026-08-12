PROJECT := NotchMixer.xcodeproj
SCHEME := NotchMixer
INTEGRATION_SCHEME := NotchMixerAudioIntegration
REAL_APP_INTEGRATION_SCHEME := NotchMixerRealAppIntegration
DESTINATION := platform=macOS
RELEASE_DERIVED_DATA := .build/ReleaseDerivedData
APP_NAME := Voice Contro1
LOCAL_APP := $(realpath ..)/$(APP_NAME).app
APP_VERSION := $(shell sed -n 's/^    MARKETING_VERSION: //p' project.yml)
APP_BUILD := $(shell sed -n 's/^    CURRENT_PROJECT_VERSION: //p' project.yml)

.PHONY: project build release install-local verify-local notarize-public-beta verify-public-beta test integration-test real-app-test clean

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

verify-local:
	./scripts/verify-release-app.sh '$(LOCAL_APP)' --allow-local \
		--version '$(APP_VERSION)' --build '$(APP_BUILD)'

notarize-public-beta:
	@test -n "$(NOTARY_PROFILE)" || { \
		echo "Usage: make notarize-public-beta NOTARY_PROFILE=voice-contro1" >&2; \
		exit 64; \
	}
	./scripts/notarize-release.sh '$(LOCAL_APP)' '$(NOTARY_PROFILE)'
	$(MAKE) verify-public-beta

verify-public-beta:
	./scripts/verify-release-app.sh '$(LOCAL_APP)' \
		--version '$(APP_VERSION)' --build '$(APP_BUILD)'

test: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination '$(DESTINATION)' test

integration-test: project
	xcodebuild -project $(PROJECT) -scheme $(INTEGRATION_SCHEME) -destination '$(DESTINATION)' -only-testing:NotchMixerTests/AudioTapIntegrationTests test

real-app-test: project
	xcodebuild -project $(PROJECT) -scheme $(REAL_APP_INTEGRATION_SCHEME) -destination '$(DESTINATION)' -only-testing:NotchMixerTests/RealApplicationAudioTests test

clean:
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) clean
