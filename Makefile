PROJECT := NotchMixer.xcodeproj
SCHEME := NotchMixer
INTEGRATION_SCHEME := NotchMixerAudioIntegration
REAL_APP_INTEGRATION_SCHEME := NotchMixerRealAppIntegration
DESTINATION := platform=macOS

.PHONY: project build test integration-test real-app-test clean

project:
	xcodegen generate

build: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination '$(DESTINATION)' build

test: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination '$(DESTINATION)' test

integration-test: project
	xcodebuild -project $(PROJECT) -scheme $(INTEGRATION_SCHEME) -destination '$(DESTINATION)' -only-testing:NotchMixerTests/AudioTapIntegrationTests test

real-app-test: project
	xcodebuild -project $(PROJECT) -scheme $(REAL_APP_INTEGRATION_SCHEME) -destination '$(DESTINATION)' -only-testing:NotchMixerTests/RealApplicationAudioTests test

clean:
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) clean
