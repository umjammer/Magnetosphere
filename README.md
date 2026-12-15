# Magnetosphere Music Visualizer (standalone)

<img alt="screen shot" src="snapshot.png" width="320" />

A standalone macOS app that runs Music.app's default ("Classic" / Magnetosphere)
visualizer. It is not an approximation: the renderer drives **Apple's own
shaders** — extracted from `Music.app/Contents/Resources/default.metallib` —
with the draw structure, data layouts, and parameter semantics reverse-engineered
from that binary (LLVM IR dump of the metallib + live `lldb` capture of the
re-signed Music copy).

## What "extracted" means here

The visualizer is statically linked C++ inside the Music executable
(`NebulaControl::RenderAllNebulae`, `ParticlePlacementControl::RenderAllRibbonsVector`,
`VisualizerMetalClientView`, …). It cannot be lifted as a binary — it needs
Music's private playback internals and code-signing context. So the app keeps
the pieces that *are* extractable — the entire Metal shader library and the
scene manifest (particle counts, sizes, colors — dumped from the live process)
— and reproduces the call sequence:

| draw | metallib functions |
|---|---|
| background field (olive gradient + dust speckles) | `standardVertex` + `rotation_vertex` / `rotation_fragment` |
| two black orbs (instanced) | `blackShapeVertex` / `blackShapeFragment`, `BlackShapeInstanceParams[]` @ buffer 3 |
| sparkle sprites (colour × field sample, additive) | `spriteVertex` / `spriteFragment`, `posColourRadiusSpriteVertex[]` |
| bloom | `gaussianHorizontalBlur` / `gaussianVerticalBlur` |
| composite | `standardVertexTex` + `positionTexFragment` (scene ×1, bloom ×0.7) |

All bindings (vertex/fragment buffer indices, struct layouts) match what
`MTL_DEBUG_LAYER=1` validation reports for Apple's own pipelines.

## Build

```sh
make            # -> build/MusicVisualizer.app
make run
```

`re/Music.app` is a re-signed copy of the system Music app used for
reverse-engineering (lldb attach / live capture). `make` copies
`re/Music.app/Contents/Resources/default.metallib` into the app bundle as
`Resources/default.metallib` (a copy also lives in `Apple/`).

## Run

```sh
build/MusicVisualizer.app/Contents/MacOS/MusicVisualizer audiofile.mp3   # loop-play + visualize
build/MusicVisualizer.app/Contents/MacOS/MusicVisualizer --mic           # react to the microphone (default)
```

Or double-click the .app: drag & drop an audio file onto the window to play it.

Keys: `f` fullscreen · `space` pause/resume · `↑/↓` volume · `s` save PNG · `q` quit

## Headless snapshots

```sh
./build/MusicVisualizer.app/Contents/MacOS/MusicVisualizer --snapshot out.png 300
```

Renders `out.png` from a built-in synthetic demo track (no window, no audio out).

## Layout

- `Sources/main.swift` — app, window, keys, drag & drop, snapshot mode
- `Sources/AudioEngine.swift` — AVAudioEngine playback/mic + 64-band log FFT, bass/treble/beat extraction
- `Sources/CloneRenderer.swift` — the clone: loads `default.metallib`, binds Apple's shaders, replicates the scene manifest and draw order
- `Apple/default.metallib` — the shader library shipped with Music.app (also copied into the bundle)
- `Shaders/visualizer.metal` — legacy first-pass shaders (kept for reference; the clone does not use them)

## Diagnostics

Env flags for bisection: `CLONE_NOQUAD` (skip background quad), `CLONE_NOSPR`
(skip sprites), `CLONE_NOFINAL` (skip composite), `CLONE_BIGSPR` (oversized
sprites).
