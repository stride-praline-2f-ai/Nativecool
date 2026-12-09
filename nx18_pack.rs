//! NX18 X2.0.2 runtime pack for the audited, resource-free Maxwell point fixture.
//!
//! Use the real finishing passes and compile new AIR for each declared library.
//! Keep this target out of the regular engine's cache and full-build stamp.
use crate::build::try_emit_air_for_shader;
use crate::library::{self, Source};
use ibuilder_shader::finish::{Ctx, Options, finish_with_locs};
use ibuilder_shader::tools::ShaderTools;
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{collections::BTreeSet, fs, path::Path};

pub const CHAIN: &str = "d3bd483e954f";
const VS: &str = "acb631ada375d9d3";
const PS: &str = "34599b523de8a9e0";
const BNSH_SHA: &str = "d0cb97921c19dcce17fe3aaabef3202d5d387135f935484ade85fd9ca4eb67df";

fn sha(bytes: &[u8]) -> String {
    hex(&Sha256::digest(bytes))
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

fn read(path: &Path) -> Result<Vec<u8>, String> {
    fs::read(path).map_err(|e| format!("{}: {e}", path.display()))
}

fn check_shader(dir: &Path, key: &str) -> Result<(), String> {
    let ctl = read(&dir.join(format!("{key}.ctl")))?;
    let code = read(&dir.join(format!("{key}.code")))?;
    let raw = read(&dir.join(format!("{key}.bin")))?;
    if code.get(0x30..) != Some(raw.as_slice()) {
        return Err(format!(
            "{key}: translator code is inconsistent with the NVN record"
        ));
    }
    let hash = Sha256::new()
        .chain_update(ctl)
        .chain_update(code)
        .finalize();
    if hex(&hash[..8]) != key {
        return Err(format!("{key}: NVN key disagrees with the fixture"));
    }
    let expected = match key {
        VS => "2ebbb95e638cc931b3f58f19f0c826841a3a1e01fbe8e95f1e0cc324ef7a3312",
        PS => "4be04130e350a8dc3636ff5bf7fe1ecefaa507a7249b6a28a95326d8dfa59ed1",
        _ => return Err(format!("{key}: outside the audited NX18 fixture")),
    };
    if sha(&read(&dir.join(format!("{key}.spv")))?) != expected {
        return Err(format!(
            "{key}: SPIR-V differs from the pinned NX18 reference"
        ));
    }
    Ok(())
}

fn validate_reflection(refl: &Value, key: &str, stage: &str) -> Result<(), String> {
    let empty = |name: &str| refl[name].as_array().is_some_and(Vec::is_empty);
    if refl["chain"] != CHAIN
        || refl["dm_ctl"] != key
        || refl["stage"] != stage
        || refl["entry"] != "main0"
        || !empty("bindings")
        || !empty("vertex_inputs")
    {
        return Err(format!(
            "{key}: reflection falls outside this NX18 fixture contract"
        ));
    }
    if stage == "vs" {
        if refl["entry_z"] != "main0_z" || refl["entry_geometry_capture"] != "main0_gs" {
            return Err(format!(
                "{key}: missing vertex depth or geometry-capture entry"
            ));
        }
    } else {
        let entries = |variant: &str, entry: &str| {
            refl[variant]["entries"]
                .as_array()
                .is_some_and(|items| items.iter().any(|v| v == entry))
        };
        if refl["entry_u"] != "main0_u"
            || refl["entry_u_side"] != true
            || !entries("alpha", "main0_a")
            || refl["entry_u_logic"] != true
        {
            return Err(format!(
                "{key}: missing typed-output, alpha-test or logic-op variant"
            ));
        }
    }
    Ok(())
}

/// Builds the fixture image in the private run folder. A failure publishes no candidate.
pub fn build_point_pack(dir: &Path, tools: &dyn ShaderTools) -> Result<(), String> {
    if sha(&read(&dir.join("maxwell-point.bnsh"))?) != BNSH_SHA {
        return Err("This NX18 target requires the audited Maxwell point fixture".into());
    }
    let map = fs::read_to_string(dir.join("shader_map.tsv")).map_err(|e| e.to_string())?;
    let rows: Vec<Vec<&str>> = map.lines().map(|line| line.split('\t').collect()).collect();
    if rows.len() != 2
        || !rows.iter().any(|r| r.get(2..4) == Some(&["vertex", VS]))
        || !rows.iter().any(|r| r.get(2..4) == Some(&["pixel", PS]))
    {
        return Err("Unexpected fixture shader map".into());
    }
    let mut jobs: Vec<Value> =
        serde_json::from_slice(&read(&dir.join("jobs.json"))?).map_err(|e| e.to_string())?;
    if jobs.len() != 2 {
        return Err("Expected exactly two Maxwell fixture jobs".into());
    }
    let ctx = Ctx::from_tables(
        CHAIN,
        Options {
            pulling: true,
            chain_metal: "iBuilderNX native AIR, iphoneos 18.0, NX18 X2.0.2 fixture ABI".into(),
            chain_compiler: format!("ibuilder-air:{}", ibuilder_air::COMPILER_FP),
        },
        &map,
        "",
        &[&format!("{VS}\t{PS}\n")],
        "",
    );
    let mut files = Vec::new();
    let mut ps_locs = None;
    let work = dir.join(".stock-finish");
    fs::create_dir(&work).map_err(|e| e.to_string())?;
    for (key, stage) in [(PS, "ps"), (VS, "vs")] {
        check_shader(dir, key)?;
        let job = jobs
            .iter_mut()
            .find(|j| j["key"] == key && j["stage"] == stage)
            .ok_or_else(|| format!("Missing {stage} fixture job for {key}"))?;
        if job["debug"] != true || job["reduced"] != true || job["no_facts"] != true {
            return Err(format!("{key}: unexpected fixture translation settings"));
        }
        for suffix in [".bin", ".spv", ".res.json"] {
            let name = format!("{key}{suffix}");
            fs::copy(dir.join(&name), work.join(name)).map_err(|e| e.to_string())?;
        }
        job["code"] = Value::String(
            work.join(format!("{key}.bin"))
                .to_string_lossy()
                .into_owned(),
        );
        let mut result = finish_with_locs(&ctx, key, &work, job, &[], tools, &|k| {
            if k == PS { ps_locs.clone() } else { None }
        });
        if result.status != "ok" {
            return Err(format!("{key}: {}. {}", result.status, result.detail));
        }
        let refl = result
            .refl
            .as_ref()
            .ok_or_else(|| format!("{key}: no runtime reflection"))?;
        validate_reflection(refl, key, stage)?;
        let pad = refl["vs_pad"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|x| x.as_u64().and_then(|x| u32::try_from(x).ok()))
            .collect::<Vec<_>>();
        let spv = match result.final_spv {
            Some(ref bytes) => bytes.clone(),
            None => read(&work.join(format!("{key}.spv")))?,
        };
        let mut fallback = Vec::new();
        try_emit_air_for_shader(
            key,
            stage,
            &spv,
            &pad,
            Some(refl),
            &mut result.outputs,
            Some(&mut fallback),
        )
        .map_err(|e| format!("{key}: native AIR emission failed: {e}"))?;
        if !fallback.is_empty() || result.outputs.iter().any(|(n, _)| n.ends_with(".metal")) {
            return Err(format!(
                "{key}: a required shader library could not be emitted: {fallback:?}"
            ));
        }
        if stage == "ps" {
            ps_locs = Some(result.ps_locs);
        }
        files.extend(result.outputs);
    }
    let expected: BTreeSet<String> = [
        format!("{VS}_b.json"),
        format!("{VS}_b.metallib"),
        format!("{PS}_b.json"),
        format!("{PS}_b.metallib"),
        format!("{PS}_bx.metallib"),
    ]
    .into_iter()
    .collect();
    let actual: BTreeSet<String> = files.iter().map(|(name, _)| name.clone()).collect();
    if actual != expected || files.len() != expected.len() {
        return Err(format!("Unexpected fixture variants: {actual:?}"));
    }
    for (name, bytes) in &files {
        if name.ends_with(".metallib") && !bytes.starts_with(b"MTLB") {
            return Err(format!("{name}: invalid Metal library header"));
        }
    }
    let sources = files
        .into_iter()
        .map(|(name, bytes)| (name, Source::Bytes(bytes)))
        .collect();
    library::write_image(sources, &dir.join(format!("b-{CHAIN}.img")))
        .map_err(|e| format!("NX18 runtime image: {e}"))?;
    Ok(())
}
