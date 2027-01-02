# Portable modules

RoomCAD pins ContinuumKit **0.1.0-alpha.30** exactly. Its Linux SIMD, Accelerate
and archive foundations make the application-owned CPU layers buildable without
Apple frameworks. This tag also contains SceneRender's viewport Tab-focus fix;
clicking the viewport can still make it first responder.

| Target | macOS | Linux | Responsibility |
|---|---|---|---|
| AcousticModel | Yes | Yes | Geometry, materials, settings, response values, FFT adapters and decay analysis |
| AcousticCore | Yes | CPU | Generation, rendering, calibration and wave execution |
| RoomDocument | Yes | Yes | Stable document and response interchange |
| AuditionDSP | Yes | Yes | Generated clips, convolution, level matching and waveform overviews |
| Audition | Yes | No | AVFoundation decoding and the existing credited recording bundle |
| acousticbench | Yes | Yes | Analytical checks and reference WAV export |
| RoomCAD | Yes | No | SwiftUI/AppKit editor, playback and Metal viewport |

`AcousticCore` re-exports `AcousticModel`, and `Audition` re-exports `AuditionDSP`,
so existing application imports continue to work. Package visibility exposes the
existing model implementation only to other targets in this package. These
application layers remain owned by RoomCAD; shared CAD and interchange code stays
in ContinuumKit. Document type, producer and generator identifiers are unchanged.

On Linux, run `swift build`, `swift test -c release` and
`swift run -c release acousticbench --out /tmp/roomcad-reference`. Release
optimization is useful for the CPU wave and fallback FFT workloads. The pinned Ubuntu Swift
container in `.github/workflows/linux.yml` runs these checks. Document round trips
use real package directories and the URL reader there; macOS still exercises
FileWrapper. Linux preset timing uses generated noise because AVFoundation and
the bundled recording decoder are unavailable. Linux excludes the three tests
that require actual Metal, while CPU generation and backend-failure tests run.

Linux floating-point results need not be bit-identical to Apple: libm and FFT
implementations can round differently. The existing numerical tolerances are
retained. From alpha.30, ContinuumKit's Linux `simd` stand-in follows Apple's operation
order and fused products and is checked against Apple's results by its SIMDParityTests;
only its matrix inverse and quaternion angles may differ in the last bits. RoomCAD's
earlier local copy of that arithmetic is retired. `AcousticModel/LinuxSIMD.swift` keeps
only the mask reduction `all(_:)`, which the stand-in lacks, adapted from BombCAD's
MIT-licensed implementation at `a1a16aafd01f893ac9f9f7d059e0890ec526961e`. The lexical
split reader comes from the same revision's `Scripts/split/swift_source.py`. Apple's
native SIMD, Accelerate and Metal remain active on macOS.

`Scripts/portable_source.py` binds every original acoustic declaration to committed
RoomCAD `9d532557afd7e2853044957c28c2cb6a30d27ec0`. It compares all Swift tokens,
including strings and numerical statements, allowing the recorded module imports,
package modifiers, four assignment-only constructors and the explicit Metal
availability guards. It also verifies audition DSP and document declarations.
Mutation tests reject changed density factors, constructor assignments, fitting
coordinates and saved generator identifiers.

The application itself, `Sources/RoomCAD`, is free to change: it draws and edits rooms, and
neither computes nor saves a response. Its wave display is a separate solver run, for drawing only. (Other gates still pin its `CalibrationSection.swift`.)
The guard keeps every other production file byte-identical to that revision, so
a change made after the split is admitted only once reviewed, in
`Scripts/split/reviewed.json`. Each entry pins the SHA-256 of a change's exact Swift
tokens (comments and layout aside) and gives its reason. A moved acoustic file may gain
whole top-level declarations after its original ones: the guard removes exactly the
pinned ones, requires each to be present, and then checks the original declarations
as before. A document, audition or command-line file changed in place is pinned whole. Changing a reviewed change means pinning it again; nothing else is
exempted, and the mutation tests reject a changed addition, a missing one and a
changed document file.

Historical fixtures keep their exact tags, source snapshots and corruption
controls. Their single-module consumers first prove the current split and then
reconstruct equivalent pre-split macOS declarations for their frozen manifests.
The accepted alpha23 source gate is replayed in its committed checkout; the
current gate separately proves the split and byte-identical acoustic operators in
alpha29. Current production wave/probe consumers use alpha30, whose Apple products
are unchanged from alpha29, and include both model and execution sources in their
provenance; their verifiers still accept alpha29 evidence. No measured fixture is rewritten.

Actual rendering, GPU wave parity, packaging and snapshots remain checks on the
physical Metal Mac mini. Heavy BRAS empirical validation remains `make validate`.
