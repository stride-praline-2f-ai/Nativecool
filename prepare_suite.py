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
    "nx18_pack.rs": "crates/ibuilder-shaderbuild/src/nx18_pack.rs",
    "check_stock_pack.rs": "crates/ibuilder-shaderbuild/examples/check_stock_pack.rs",
    "NX18PointDiagnostic.swift": "ios-app/HyperCore/Build/NX18PointDiagnostic.swift",
    "maxwell-point.bnsh": "crates/ibuilder-cli/src/maxwell-point.bnsh",
    "ampere-fragment.bnsh": "crates/ibuilder-cli/src/ampere-fragment.bnsh",
}.items():
    (IBUILDER / destination).parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(CONTENTS / source, IBUILDER / destination)

update(
    "crates/ibuilder-ffi/src/lib.rs",
    "            _ => Err(\"unknown NX18 diagnostic phase\".to_string()),\n",
    """            2 => ibuilder_cli::nx18_diagnostic::prepare_ampere(std::path::Path::new(&dir)),
            3 => ibuilder_cli::nx18_diagnostic::emit_ampere(std::path::Path::new(&dir)),
            _ => Err("unknown NX18 diagnostic phase".to_string()),
""",
)
update("crates/ibuilder-shaderbuild/src/lib.rs", "pub mod diagnostic;\n", "pub mod diagnostic;\npub mod nx18_pack;\n")
update("crates/ibuilder-shaderbuild/src/build.rs", "\nfn try_emit_air_for_shader(", "\npub(crate) fn try_emit_air_for_shader(")
update(
    "crates/ibuilder-ffi/src/lib.rs",
    "/// `p` is NULL or a NUL-terminated string valid for the call.\n",
    """/// `dir` must be a valid NUL-terminated path and both callbacks must use the tool ABI.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ibuilder_nx18_build_stock_pack(
    dir: *const c_char,
    xlate: Option<unsafe extern "C" fn(c_int, *const *const c_char, *mut *mut c_char, *mut *mut c_char) -> c_int>,
    spirv_cross: Option<unsafe extern "C" fn(c_int, *const *const c_char, *mut *mut c_char, *mut *mut c_char) -> c_int>,
) -> c_int {
    guard(E_PANIC, || {
        set_error("");
        let (Some(dir), Some(xlate), Some(spirv_cross)) = (unsafe { cstr(dir) }, xlate, spirv_cross) else {
            set_error("the stock pack needs a staging directory and both in-process tools");
            return E_BAD_ARG;
        };
        #[cfg(feature = "real-stages")]
        let result = ibuilder_cli::nx18_diagnostic::build_stock_pack(
            std::path::Path::new(&dir), tool_fn(xlate), tool_fn(spirv_cross),
        );
        #[cfg(not(feature = "real-stages"))]
        let result: Result<(), String> = {
            let _ = (dir, xlate, spirv_cross);
            Err("the stock pack needs the real shader finisher".into())
        };
        match result {
            Ok(()) => 0,
            Err(error) => {
                set_error(error);
                E_IO
            }
        }
    })
}

/// # Safety
/// `p` is NULL or a NUL-terminated string valid for the call.
""",
)
update("crates/ibuilder-ffi/include/ibuilder.h",
       "int ibuilder_nx18_point_diagnostic(const char *dir, int phase);",
       "int ibuilder_nx18_point_diagnostic(const char *dir, int phase);\n"
       "int ibuilder_nx18_build_stock_pack(const char *dir, ibuilder_tool_fn xlate, ibuilder_tool_fn spirv_cross);")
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
update("ios-app/project.yml", "PRODUCT_BUNDLE_IDENTIFIER: dev.ibuilder.app", "PRODUCT_BUNDLE_IDENTIFIER: dev.ibuilder.nx18pack")
update("ios-app/HyperCore/Support/Info.plist", "<key>CFBundleDisplayName</key>\n\t<string>iBuilderNX</string>", "<key>CFBundleDisplayName</key>\n\t<string>iBuilderNX Pack Test</string>")
for localized in (IBUILDER / "ios-app/HyperCore/Localization").glob("*.lproj/InfoPlist.strings"):
    update(localized.relative_to(IBUILDER), '"CFBundleDisplayName" = "iBuilderNX";', '"CFBundleDisplayName" = "iBuilderNX Pack Test";')
update("scripts/verify-ipa.sh", 'EXPECT_ID="dev.ibuilder.app"', 'EXPECT_ID="dev.ibuilder.nx18pack"')
update("scripts/verify-ipa.sh", 'EXPECT_NAME="iBuilderNX"', 'EXPECT_NAME="iBuilderNX Pack Test"')
