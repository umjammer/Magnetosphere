#ifndef MUSIC_VISUALIZER_H
#define MUSIC_VISUALIZER_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Opaque handle to a MusicVisualizer renderer instance.
typedef void* MVHandle;

/// Create a new visualizer instance using the default Metal device.
/// Returns NULL if Metal or Magnetosphere assets cannot be initialized.
/// Magnetosphere textures are looked up in $MV_ASSET_DIR, the app bundle's
/// Resources/Magnetosphere, then beside the dylib (Magnetosphere/,
/// ../Assets/Magnetosphere, ../Resources/Magnetosphere), then ./Assets/Magnetosphere.
MVHandle mv_create(void);

/// Same as mv_create, but looks in `assetDir` (the folder holding Neb0.png, ...)
/// before the default places. NULL or "" means mv_create.
MVHandle mv_create_with_assets(const char* assetDir);

/// Destroy a visualizer instance and release its resources.
void mv_destroy(MVHandle handle);

/// Render one frame into an existing id<MTLTexture> (bgra8Unorm).
/// `spectrum256` is an optional array of up to 256 float bins in [0..255].
void mv_render_texture(MVHandle handle,
                       void* mtlTexture,
                       int32_t width,
                       int32_t height,
                       const float* spectrum256,
                       int32_t spectrumLen);

/// Render one frame offscreen and copy packed RGBA8 pixels (width * height * 4 bytes)
/// into `outRGBA`. Returns 1 on success, 0 on failure.
int32_t mv_render_rgba(MVHandle handle,
                       uint8_t* outRGBA,
                       int32_t width,
                       int32_t height,
                       const float* spectrum256,
                       int32_t spectrumLen);

/// Interactive visualizer controls.
void mv_cycle_palette(MVHandle handle);
void mv_cycle_mode(MVHandle handle);
void mv_set_mode(MVHandle handle, int32_t modeIndex);
int32_t mv_get_mode(MVHandle handle);
void mv_toggle_nebula(MVHandle handle);
void mv_adjust_sensitivity(MVHandle handle, float factor);
void mv_burst_particles(MVHandle handle);
void mv_randomize_orbs(MVHandle handle);

#ifdef __cplusplus
}
#endif

#endif // MUSIC_VISUALIZER_H
