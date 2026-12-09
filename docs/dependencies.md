# Dependencies and licensing

PCDiagnostics source code is licensed under the MIT License (see `LICENSE`).

## What a release contains

GitHub releases contain only files written for this project: the standalone CLI script (`pcdiag.ps1`) and a SHA-256 checksum file. They do not contain LibreHardwareMonitor, its bundled libraries, the PawnIO driver, the .NET SDK or any other third-party binary. No third-party binaries are committed to this repository.

The CLI needs only PowerShell 7.5 or later on Windows. Building the optional collector downloads third-party components onto the build machine. Anyone who redistributes a collector build is responsible for the obligations of the licenses below.

## Build-time and runtime components

| Component | Pinned version | License | Used by | Obtained from |
| --- | --- | --- | --- | --- |
| LibreHardwareMonitorLib | 0.9.6 (.NET 10 release archive) | MPL-2.0 | collector | [LibreHardwareMonitor v0.9.6 release](https://github.com/LibreHardwareMonitor/LibreHardwareMonitor/releases/tag/v0.9.6), `LibreHardwareMonitor.NET.10.zip`, SHA-256 `29739C4959B01B348FDDAD87664066634BCFD4F46E9BF41E4E916C318BCFDB99`, checked by `scripts/fetch-dependencies.ps1` |
| BlackSharp.Core | 1.0.7 (in the LHM archive) | MPL-2.0 | collector | same archive |
| DiskInfoToolkit | 1.1.2 (in the LHM archive) | MPL-2.0 | collector | same archive |
| RAMSPDToolkit-NDD | 1.4.2 (in the LHM archive) | MPL-2.0 | collector | same archive |
| HidSharp | 2.6.4 (in the LHM archive) | Apache-2.0 | collector | same archive |
| System.IO.Ports, System.Management | 10.0.3 (in the LHM archive) | MIT | collector | same archive |
| .NET SDK | 10.0.404 (`global.json`, no roll-forward) | MIT | build only | <https://dotnet.microsoft.com/download/dotnet/10.0> |
| PawnIO (signed edition) | 2.2.0 | GPL-2.0 (driver source) | collector, at run time | <https://github.com/namazso/PawnIO.Setup/releases/tag/2.2.0>. A separate system prerequisite that you install yourself; never fetched, installed or redistributed by this project |
| PowerShell | 7.5 or later | MIT | CLI | Installed separately |
| NVIDIA System Management Interface (`nvidia-smi`) | as shipped with the NVIDIA driver | NVIDIA driver license | optional GPU provider | Called only if it is already installed |

The license identifiers come from the upstream repositories' license metadata and the NuGet package metadata for the exact pinned versions, checked on 2026-12-09. They are an inventory, not a legal review. Before you redistribute binaries, read the license texts and notices in the upstream archive yourself.

The collector references the LibreHardwareMonitor assemblies as unmodified binaries. The build uses no NuGet feeds (`src/collector/NuGet.Config` clears all package sources) and downloads nothing except the pinned, digest-checked archive above.
