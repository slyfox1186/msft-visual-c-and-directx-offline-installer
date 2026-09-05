# Installer simplification

The requested minimum is an 80% reduction in each of four source files. Measure
both physical lines and UTF-8 bytes against dc2190d, the earlier insufficient
refactor. Enforce these ceilings in tests/Size.Tests.ps1:

| File | Lines | Bytes |
|---|---:|---:|
| Install.ps1 | 57 | 2,880 |
| Start.ps1 | 35 | 2,086 |
| src/RuntimeInstaller.psm1 | 356 | 14,429 |
| src/ConsoleUI.psm1 | 122 | 6,933 |

Replace redundant package schemas, repeated state tracking, layout wrappers,
process forwarding, and download/installation plumbing with a small implementation.
Keep code readable; do not minify it, encode it, or move the bulk into other files.
Normalize the static catalog around release families and architecture-specific
hashes. Keep selection, supported .NET discovery, fixed legacy releases, automatic
architecture, reports, and guarded cleanup. Preserve HTTPS/host boundaries,
commit-pinned sources, hashes, Microsoft signatures, and the v14 version floor.

Use separate UI/launcher and planner implementers with bounded file ownership;
review their integration in the main session. Tests must exercise production
logic with substitutions only at network, process, and OS boundaries. Run all
regressions, offline help, parser validation, configured analysis, and live metadata
resolution. Inspect console/report output. Push a descriptive commit without force,
verify upstream equality, then monitor Windows 5.1/7 checks and actual installation
on the disposable Windows runner. Desktop UAC and keyboard interaction remain a
separate verification gap unless actually exercised on Windows.
