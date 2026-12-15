APP        := build/MusicVisualizer.app
BIN        := $(APP)/Contents/MacOS/MusicVisualizer
DYLIB      := build/libMusicVisualizer.dylib
LIB_SWIFTS := Sources/AudioEngine.swift Sources/Sounds.swift Sources/POV.swift Sources/MagnetosphereModel.swift Sources/GravityControl.swift Sources/NebulaControl.swift Sources/ParticlePlacementControl.swift Sources/CloneRenderer.swift Sources/ShadersGenerated.swift
SWIFTS     := $(LIB_SWIFTS) Sources/main.swift
SDK        := $(shell xcrun --sdk macosx --show-sdk-path)

.PHONY: all lib run snapshot clean

all: $(APP) $(DYLIB)

lib: $(DYLIB)

# Generate the embedded MSL source (single source of truth: Shaders/visualizer.metal).
Sources/ShadersGenerated.swift: Shaders/visualizer.metal
	{ echo '/// Auto-generated from Shaders/visualizer.metal by the Makefile — do not edit.'; \
	  echo 'let METAL_SOURCE = #"""'; \
	  cat Shaders/visualizer.metal; \
	  echo '"""#'; } > Sources/ShadersGenerated.swift

# Offline metallib is optional (needs the Metal toolchain component); runtime
# compilation via METAL_SOURCE covers machines without it. Xcode 27's `metal`
# emits a ready metallib directly (the separate `metallib` link step chokes on
# the new bitcode format).
build/viz.metallib: Shaders/visualizer.metal
	@mkdir -p build
	@if xcrun -sdk macosx metal -std=metal4.0 Shaders/visualizer.metal -o build/viz.metallib 2>/dev/null; then \
		echo "built build/viz.metallib"; \
	else \
		echo "note: Metal toolchain missing — app will compile shaders at runtime"; \
		rm -f build/viz.metallib; touch build/viz.metallib; \
	fi

$(APP): $(SWIFTS) Shaders/visualizer.metal Info.plist build/viz.metallib
	@mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp Info.plist $(APP)/Contents/Info.plist
	rm -f $(APP)/Contents/Resources/viz.metallib
	@if [ -s build/viz.metallib ]; then cp build/viz.metallib $(APP)/Contents/Resources/viz.metallib; fi
	@if [ -f /System/Applications/Music.app/Contents/Resources/default.metallib ]; then cp /System/Applications/Music.app/Contents/Resources/default.metallib $(APP)/Contents/Resources/default.metallib; elif [ -f re/Music.app/Contents/Resources/default.metallib ]; then cp re/Music.app/Contents/Resources/default.metallib $(APP)/Contents/Resources/default.metallib; fi
	@if [ -d Assets/Magnetosphere ]; then mkdir -p $(APP)/Contents/Resources/Magnetosphere && cp Assets/Magnetosphere/* $(APP)/Contents/Resources/Magnetosphere/; fi
	xcrun swiftc -O -swift-version 5 -module-cache-path /tmp/swiftmodcache -sdk $(SDK) \
		-framework Cocoa -framework MetalKit -framework Metal \
		-framework AVFoundation -framework CoreImage \
		$(SWIFTS) -o $(BIN)
	codesign --force -s - $(APP)
	@echo "built $(APP)"

$(DYLIB): $(LIB_SWIFTS) Sources/VisualizerCAPI.swift include/MusicVisualizer.h
	@mkdir -p build
	xcrun swiftc -O -swift-version 5 -emit-library -module-name MusicVisualizer \
		-module-cache-path /tmp/swiftmodcache -sdk $(SDK) \
		-Xlinker -install_name -Xlinker @rpath/libMusicVisualizer.dylib \
		-framework Cocoa -framework MetalKit -framework Metal \
		-framework AVFoundation -framework CoreImage \
		$(LIB_SWIFTS) Sources/VisualizerCAPI.swift -o $(DYLIB)
	codesign --force -s - $(DYLIB)
	@echo "built $(DYLIB)"

run: all
	open $(APP)

snapshot: all
	./$(BIN) --snapshot build/snapshot.png 300

clean:
	@rm -rf build
	@rm -f Sources/ShadersGenerated.swift
