# NX18 iPad shader diagnostic

This branch packages a game-free iBuilderNX 0.2.0 diagnostic for an M4 iPad Pro. It uses the pinned public iBuilder source and engine artifacts. The workflow stores the IPA and SHA-256 checksum in its run artifacts.

The diagnostic runs on the iPad. It exercises Maxwell BNSH extraction, the shipped translator bridge, AIR emission, and standalone Metal readback for two depth conventions. A successful IPA build does not verify those device steps, stock NX18 compatibility, or support for Hogwarts Legacy on Switch 2.

## Download a build

Open the successful workflow run and download `iBuilderNX-NX18-Diagnostic-IPA` from Artifacts. Unzip the artifact to get the IPA and checksum. Sign the IPA with your own sideloading service before installing it.
