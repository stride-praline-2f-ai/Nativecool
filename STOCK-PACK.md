# NX18 X2.0.2 stock shader pack diagnostic

This iBuilderNX variant generates a complete runtime shader pack for the included, resource-free Maxwell point fixture. It targets NX18 X2.0.2 commit `672d855e36cf182402a01ad20d00730eec1712a0`, chain `d3bd483e954f`, and starts from iBuilderNX 0.2.0 commit `d7fd8bf677a78ba4e808c6ed28a470ce6d756c85`.

## Device run

Sign `iBuilderNX-NX18-Stock-Pack-Test.ipa` with Signulous. Open **iBuilderNX Pack Test**, then tap **Build → Build and Test Stock NX18 Pack**. The app writes the run report under **Files → On My iPad → iBuilderNX Pack Test → NX18 Point Diagnostic**.

The iPad extracts the BNSH pair and compares the generated SPIR-V with the pinned NX18 translator's outputs. iBuilder's shader finisher generates runtime reflection from the actual translated code, then its AIR emitter compiles the base vertex library, base fragment library, and fragment side library. The vertex library contains both depth conventions and geometry capture. The fragment side library supplies alpha testing and typed output, including the typed logic-op specialization. This fixture has no vertex attributes or resource bindings.

The runtime probe computes the keys from the original NVN control and code sections. Its stock loader looks up and decodes the pack, selects both vertex depth variants, specializes the fragment sides, and draws each convention in NX18's NVN renderer. Expected readback is magenta for `main0` and opaque black for `main0_z`. The app publishes the image in the run folder after verification. A rejected image is discarded and its result remains in the report.

The pack records iBuilder's own AIR compiler fingerprint. It omits a stock build completion stamp. Official final Metal comparison, production compiler-cache reuse, and support for other shader inputs remain separate verification tasks. The pack builder rejects inputs outside the audited fixture contract.

## Build and verify

The workflow on `nx18-ipad-stock-pack` packages the test app with pinned iBuilderNX and stock NX18 renderer sources. The host preflight builds the same fixture twice from the pinned SPIR-V, checks byte-identical packs with NX18's image reader, and verifies that corrupt input leaves no image. Its output stays on the test host. The IPA contains the original BNSH fixtures, pinned translator references, and the runtime probe. The device generates the fixture's Metal libraries during each run.
