# Dependencies and licensing inventory (initial)

| Component | Pinned baseline | Source / notes |
| --- | --- | --- |
| LibreHardwareMonitor release archive | 0.9.6 .NET 10 | https://github.com/LibreHardwareMonitor/LibreHardwareMonitor/releases/tag/v0.9.6 |
| PawnIO signed edition | 2.2.0 | https://github.com/namazso/PawnIO.Setup/releases/tag/2.2.0 — separate system prerequisite, not fetched or installed by build |
| .NET SDK | 10.0.404 | https://dotnet.microsoft.com/download/dotnet/10.0 |
| PowerShell | 7.5+ | Windows CLI host, no added packages |
| NVIDIA SMI | existing driver utility | optional hardware-specific provider |

LibreHardwareMonitor declares MPL-2.0 and third-party notices under other terms. Its official archive also supplies BlackSharp.Core, DiskInfoToolkit, HidSharp, RAMSPDToolkit-NDD, System.IO.Ports and System.Management used by the collector. No upstream binaries or installer are committed. Review the pinned release's source, dependency versions, notices and redistribution obligations; do not assume all components share the same license. Review signed PawnIO terms separately before distributing any installer. This is not a complete license clearance or SBOM.

No project license is selected yet. Keep the repository private until licensing and publication gates pass.
