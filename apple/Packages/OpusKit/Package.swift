// swift-tools-version: 6.0
//
// OpusKit: libopus 1.6.1 (Xiph.Org, BSD-3-Clause) compiled from source as a C
// target plus a small Swift wrapper for the Watch-PTT audio path
// (Opus VOIP, 48 kHz, mono, 20 ms frames).
//
// The libopus sources are NOT checked in. Run `scripts/fetch-libopus.sh` from
// the repository root first; it places them in Sources/COpus/upstream.
//
// Build configuration of libopus (normally produced by its configure script):
//   - floating point build (no FIXED_POINT), generic C code only: none of the
//     architecture specific SIMD/assembly directories are compiled and no
//     run-time CPU detection (OPUS_HAVE_RTCD) is enabled
//   - VAR_ARRAYS (C99 variable length arrays) for the pseudo stack
//   - HAVE_LRINT / HAVE_LRINTF (C99 lrint/lrintf are available on all targets)
//   - DNN features (Deep PLC, DRED, OSCE) and QEXT are disabled; only the
//     dnn/ headers are present because some sources include them unconditionally
import PackageDescription

/// libopus files and directories that must not be compiled.
let opusExcludes: [String] = [
    // Documentation / build metadata
    "upstream/COPYING",
    "upstream/include/meson.build",
    "upstream/celt/meson.build",
    "upstream/silk/meson.build",
    "upstream/src/meson.build",
    // Architecture specific code (not configured, generic C is used)
    "upstream/celt/arm",
    "upstream/celt/mips",
    "upstream/celt/x86",
    "upstream/silk/arm",
    "upstream/silk/mips",
    "upstream/silk/x86",
    "upstream/silk/float/x86",
    // Fixed point SILK implementation (this is a floating point build)
    "upstream/silk/fixed",
    // Unit tests of libopus
    "upstream/celt/tests",
    "upstream/silk/tests",
    // Programs / demos / tools and files that are not part of the library
    "upstream/celt/opus_custom_demo.c",
    "upstream/celt/mini_kfft.c",
    "upstream/src/opus_demo.c",
    "upstream/src/opus_compare.c",
    "upstream/src/qext_compare.c",
    "upstream/src/repacketizer_demo.c",
    // DNN headers only (no sources are fetched for Apple, features disabled)
    "upstream/dnn",
]

let package = Package(
    name: "OpusKit",
    platforms: [
        .iOS("26.0"),
        .watchOS("26.0"),
        .macOS("15.0"),
    ],
    products: [
        .library(name: "OpusKit", targets: ["OpusKit"]),
    ],
    targets: [
        .target(
            name: "COpus",
            path: "Sources/COpus",
            exclude: opusExcludes,
            sources: [
                "upstream/celt",
                "upstream/silk",
                "upstream/src",
                "shim",
            ],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("upstream/include"),
                .headerSearchPath("upstream/celt"),
                .headerSearchPath("upstream/silk"),
                .headerSearchPath("upstream/silk/float"),
                .headerSearchPath("upstream/src"),
                .headerSearchPath("upstream/dnn"),
                .define("OPUS_BUILD"),
                .define("VAR_ARRAYS"),
                .define("HAVE_LRINT"),
                .define("HAVE_LRINTF"),
                .define("PACKAGE_VERSION", to: "\"1.6.1\""),
                // Silences libopus' "compiling without optimization" #pragma
                // message in Debug builds. Use the Release configuration for
                // audio tests on real hardware (see apple/README.md).
                .define("OPUS_WILL_BE_SLOW", .when(configuration: .debug)),
            ]
        ),
        .target(
            name: "OpusKit",
            dependencies: ["COpus"]
        ),
        .testTarget(
            name: "OpusKitTests",
            dependencies: ["OpusKit"]
        ),
    ]
)
