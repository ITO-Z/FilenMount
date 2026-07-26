APP_NAME     = FilenMount
BUILD_DIR    = build
APP_BUNDLE   = $(BUILD_DIR)/$(APP_NAME).app
CONTENTS     = $(APP_BUNDLE)/Contents
MACOS_DIR    = $(CONTENTS)/MacOS
RES_DIR      = $(CONTENTS)/Resources
ICONSET      = $(BUILD_DIR)/AppIcon.iconset
STAMP        = $(BUILD_DIR)/.stamp

SOURCES      = $(wildcard Sources/*.swift)
FRAMEWORKS   = -framework AppKit -framework SwiftUI -framework Security
TARGET_X86   = x86_64-apple-macosx12.0
TARGET_ARM   = arm64-apple-macosx12.0

.PHONY: all clean run install

all: $(APP_BUNDLE)

$(APP_BUNDLE): $(STAMP)

$(STAMP): $(SOURCES) Info.plist icons/icon.png icons/logo.pdf
	@mkdir -p $(MACOS_DIR) $(RES_DIR)
	@echo "Compiling for x86_64..."
	@swiftc $(SOURCES) -target $(TARGET_X86) -o $(MACOS_DIR)/$(APP_NAME)-x86_64 $(FRAMEWORKS) -O
	@echo "Compiling for arm64..."
	@swiftc $(SOURCES) -target $(TARGET_ARM) -o $(MACOS_DIR)/$(APP_NAME)-arm64 $(FRAMEWORKS) -O
	@echo "Creating Universal binary..."
	@lipo -create $(MACOS_DIR)/$(APP_NAME)-x86_64 $(MACOS_DIR)/$(APP_NAME)-arm64 -output $(MACOS_DIR)/$(APP_NAME)
	@rm $(MACOS_DIR)/$(APP_NAME)-x86_64 $(MACOS_DIR)/$(APP_NAME)-arm64
	@cp Info.plist $(CONTENTS)/Info.plist
	@cp icons/logo.pdf $(RES_DIR)/menubar-icon.pdf
	@chmod +x $(MACOS_DIR)/$(APP_NAME)
	@mkdir -p $(RES_DIR) $(ICONSET)
	@sips -z 16 16 icons/icon.png --out $(ICONSET)/icon_16x16.png >/dev/null
	@sips -z 32 32 icons/icon.png --out $(ICONSET)/icon_16x16@2x.png >/dev/null
	@sips -z 32 32 icons/icon.png --out $(ICONSET)/icon_32x32.png >/dev/null
	@sips -z 64 64 icons/icon.png --out $(ICONSET)/icon_32x32@2x.png >/dev/null
	@sips -z 128 128 icons/icon.png --out $(ICONSET)/icon_128x128.png >/dev/null
	@sips -z 256 256 icons/icon.png --out $(ICONSET)/icon_128x128@2x.png >/dev/null
	@sips -z 256 256 icons/icon.png --out $(ICONSET)/icon_256x256.png >/dev/null
	@sips -z 512 512 icons/icon.png --out $(ICONSET)/icon_256x256@2x.png >/dev/null
	@sips -z 512 512 icons/icon.png --out $(ICONSET)/icon_512x512.png >/dev/null
	@sips -z 1024 1024 icons/icon.png --out $(ICONSET)/icon_512x512@2x.png >/dev/null
	@iconutil -c icns $(ICONSET) -o $(RES_DIR)/AppIcon.icns
	@rm -rf $(ICONSET)
	@touch $(STAMP)
	@echo "Build complete: $(APP_BUNDLE)"

clean:
	rm -rf $(BUILD_DIR)

run: $(APP_BUNDLE)
	open $(APP_BUNDLE)

install: $(APP_BUNDLE)
	cp -R $(APP_BUNDLE) /Applications/
	open /Applications/$(APP_NAME).app
