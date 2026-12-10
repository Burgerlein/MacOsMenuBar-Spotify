APP_NAME := SpotiMenu
BUILD_DIR := build
APP_BUNDLE := $(BUILD_DIR)/Build/Products/Release/$(APP_NAME).app

# Liest einen Wert (KEY=wert) aus .env; Zeilen mit # sind Kommentare.
SPOTIFY_CLIENT_ID := $(shell sed -n 's/^SPOTIFY_CLIENT_ID=//p' .env 2>/dev/null | tail -n 1 | tr -d '"\r ')

.PHONY: install check-env

check-env:
	@if [ ! -f .env ]; then \
		echo "Fehler: Datei .env fehlt im Repository-Root. Vorlage: cp .env.example .env und SPOTIFY_CLIENT_ID eintragen."; \
		exit 1; \
	fi
	@if [ ! -f Config/Local.xcconfig ]; then \
		echo "Fehler: Datei Config/Local.xcconfig fehlt. Vorlage: cp Config/Local.xcconfig.example Config/Local.xcconfig und DEVELOPMENT_TEAM eintragen."; \
		exit 1; \
	fi
	@if [ -z "$(SPOTIFY_CLIENT_ID)" ]; then \
		echo "Fehler: SPOTIFY_CLIENT_ID in .env ist leer oder fehlt. Bitte die Client ID aus dem Spotify Developer Dashboard eintragen."; \
		exit 1; \
	fi

install: check-env
	xcodebuild build -project $(APP_NAME).xcodeproj -scheme $(APP_NAME) -configuration Release \
		-destination 'platform=macOS' -derivedDataPath $(BUILD_DIR) \
		CODE_SIGN_IDENTITY="Apple Development" SPOTIFY_CLIENT_ID="$(SPOTIFY_CLIENT_ID)"
	-pkill -x $(APP_NAME)
	rm -rf "/Applications/$(APP_NAME).app"
	cp -R "$(APP_BUNDLE)" "/Applications/$(APP_NAME).app"
	open "/Applications/$(APP_NAME).app"
