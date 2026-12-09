"""Add the combined diagnostic to the already patched iBuilderNX checkout."""

from pathlib import Path
import shutil
import sys


CONTENTS = Path(__file__).resolve().parent
IBUILDER = Path(sys.argv[1]).resolve()


def update(relative, old, new):
    path = IBUILDER / relative
    contents = path.read_text(encoding="utf-8")
    if contents.count(old) != 1:
        raise ValueError(f"Expected one matching section in {relative}")
    path.write_text(contents.replace(old, new, 1), encoding="utf-8", newline="\n")


for source, destination in {
    "nx18_diagnostic.rs": "crates/ibuilder-cli/src/nx18_diagnostic.rs",
    "NX18PointDiagnostic.swift": "ios-app/HyperCore/Build/NX18PointDiagnostic.swift",
    "maxwell-point.bnsh": "crates/ibuilder-cli/src/maxwell-point.bnsh",
    "ampere-fragment.bnsh": "crates/ibuilder-cli/src/ampere-fragment.bnsh",
}.items():
    shutil.copyfile(CONTENTS / source, IBUILDER / destination)

update(
    "crates/ibuilder-ffi/src/lib.rs",
    "            _ => Err(\"unknown NX18 diagnostic phase\".to_string()),\n",
    """            2 => ibuilder_cli::nx18_diagnostic::prepare_ampere(std::path::Path::new(&dir)),
            3 => ibuilder_cli::nx18_diagnostic::emit_ampere(std::path::Path::new(&dir)),
            4 => ibuilder_cli::nx18_diagnostic::pack(std::path::Path::new(&dir)),
            _ => Err("unknown NX18 diagnostic phase".to_string()),
""",
)
shutil.copytree(CONTENTS / "reference", IBUILDER / "ios-app/NX18Reference")
update("ios-app/project.yml", "    entitlements:\n", """      - path: NX18Reference
        type: folder
        buildPhase: resources
    entitlements:
""")
update("ios-app/project.yml", "    dependencies:\n", """    dependencies:
      - framework: Frameworks/NX18PointRuntime.framework
        embed: true
        codeSign: true
        link: false
""")
update("ios-app/project.yml", "PRODUCT_BUNDLE_IDENTIFIER: dev.ibuilder.app", "PRODUCT_BUNDLE_IDENTIFIER: dev.ibuilder.nx18diagnostic")
update("ios-app/HyperCore/Support/Info.plist", "<key>CFBundleDisplayName</key>\n\t<string>iBuilderNX</string>", "<key>CFBundleDisplayName</key>\n\t<string>iBuilderNX Tests</string>")
for localized in (IBUILDER / "ios-app/HyperCore/Localization").glob("*.lproj/InfoPlist.strings"):
    update(localized.relative_to(IBUILDER), '"CFBundleDisplayName" = "iBuilderNX";', '"CFBundleDisplayName" = "iBuilderNX Tests";')
update("scripts/verify-ipa.sh", 'EXPECT_ID="dev.ibuilder.app"', 'EXPECT_ID="dev.ibuilder.nx18diagnostic"')
update("scripts/verify-ipa.sh", 'EXPECT_NAME="iBuilderNX"', 'EXPECT_NAME="iBuilderNX Tests"')
