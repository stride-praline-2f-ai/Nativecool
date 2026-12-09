use ibuilder_shaderbuild::{nx18_pack::build_point_pack, tools::ProcessTools};
use std::{env, path::PathBuf};

fn main() -> Result<(), String> {
    let paths: Vec<PathBuf> = env::args_os().skip(1).map(PathBuf::from).collect();
    let [dir, xlate, spirv_cross] = paths.as_slice() else {
        return Err(
            "usage: check_stock_pack <fixture directory> <dmsh_xlate> <spirv-cross>".into(),
        );
    };
    build_point_pack(dir, &ProcessTools::new(xlate, spirv_cross))
}
