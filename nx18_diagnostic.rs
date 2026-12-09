//! Game-free BNSH → split record → shipped bridge → iOS AIR diagnostic.
use ibuilder_shaderbuild::{
    AIR_COMPILER_FP, SHADER_CHAIN, diagnostic,
    library::{self, Source},
};
use ibuilder_shadersplit::{
    ctl::{KeyRules, St, record, skey},
    nvn::bnsh_shaders,
};
use std::{fs, path::Path};

const FIXTURE: &[u8] = include_bytes!("maxwell-point.bnsh");
const AMPERE: &[u8] = include_bytes!("ampere-fragment.bnsh");
const AMPERE_KEY: &str = "e49b3c4092e797ed";
const PAIR: [(St, &str); 2] = [(St::Vs, "acb631ada375d9d3"), (St::Ps, "34599b523de8a9e0")];

pub fn prepare(dir: &Path) -> Result<(), String> {
    let shaders =
        bnsh_shaders(FIXTURE, 0, "maxwell-point.bnsh").map_err(|error| error.to_string())?;
    if shaders.len() != PAIR.len() {
        return Err(format!(
            "expected two fixture stages, found {}",
            shaders.len()
        ));
    }
    if bnsh_shaders(&FIXTURE[..FIXTURE.len() - 1], 0, "truncated fixture").is_ok() {
        return Err("splitter accepted a truncated shader container".into());
    }
    let mut records = Vec::with_capacity(PAIR.len());
    let mut map = String::new();
    for (shader, (stage, expected)) in shaders.into_iter().zip(PAIR) {
        let key = skey(&KeyRules::default(), &shader.ctl, &shader.code)
            .map_err(|error| error.to_string())?;
        if shader.st != stage || key != expected {
            return Err(format!(
                "fixture key mismatch for {}: {key} (expected {expected})",
                stage.name()
            ));
        }
        let mut changed = shader.code.clone();
        let last = changed.last_mut().ok_or("shader has no code")?;
        *last ^= 1;
        let new_key =
            skey(&KeyRules::default(), &shader.ctl, &changed).map_err(|error| error.to_string())?;
        if new_key == key {
            return Err(format!("changed input did not change shader key {key}"));
        }
        write(dir, &format!("{key}.ctl"), &shader.ctl)?;
        write(dir, &format!("{key}.code"), &shader.code)?;
        let stage_name = if stage == St::Vs { "vertex" } else { "pixel" };
        map.push_str(&format!(
            "{}_diagnostic.bin\t0\t{stage_name}\t{key}\tmaxwell-point.bnsh#BNSH@0x0#var0\n",
            stage.short()
        ));
        records.push((
            expected,
            stage.short(),
            record(&key, &shader.ctl, &shader.code)?,
        ));
    }
    write(dir, "shader_map.tsv", map.as_bytes())?;
    fs::write(dir.join("maxwell-point.bnsh"), FIXTURE).map_err(|error| error.to_string())?;
    fs::write(
        dir.join("provenance.txt"),
        format!("NX18 comparison target d3bd483e954f\nBridge engine chain {SHADER_CHAIN}\nAIR compiler {AIR_COMPILER_FP}\nTarget iphoneos 18.0\n"),
    ).map_err(|error| error.to_string())?;
    diagnostic::write_jobs(dir, &records)
}

fn write(dir: &Path, name: &str, bytes: &[u8]) -> Result<(), String> {
    fs::write(dir.join(name), bytes).map_err(|error| error.to_string())
}

pub fn prepare_ampere(dir: &Path) -> Result<(), String> {
    let dir = &dir.join("ampere");
    fs::create_dir(dir).map_err(|error| error.to_string())?;
    let shaders =
        bnsh_shaders(AMPERE, 0, "ampere-fragment.bnsh").map_err(|error| error.to_string())?;
    let [shader] = shaders.as_slice() else {
        return Err("Ampere fixture did not yield exactly one stage".into());
    };
    let key =
        skey(&KeyRules::default(), &shader.ctl, &shader.code).map_err(|error| error.to_string())?;
    if shader.st != St::Ps || key != AMPERE_KEY {
        return Err(format!("unexpected Ampere fragment fixture key {key}"));
    }
    let mut control = shader.ctl.clone();
    control[0x30..0x34].fill(0);
    let normalized =
        skey(&KeyRules::default(), &control, &shader.code).map_err(|error| error.to_string())?;
    if normalized != key {
        return Err("Ampere key changed after normalizing the control length".into());
    }
    write(dir, "ampere-fragment.bnsh", AMPERE)?;
    diagnostic::write_jobs(
        dir,
        &[(AMPERE_KEY, "ps", record(&key, &shader.ctl, &shader.code)?)],
    )
}

pub fn emit_ampere(dir: &Path) -> Result<(), String> {
    diagnostic::emit_ios(&dir.join("ampere"), AMPERE_KEY, false)
}

pub fn pack(dir: &Path) -> Result<(), String> {
    let mut files = Vec::new();
    for (_, key) in PAIR {
        for suffix in [".metallib", ".res.json"] {
            let name = format!("{key}{suffix}");
            let data = fs::read(dir.join(&name)).map_err(|error| error.to_string())?;
            files.push((name, Source::Bytes(data)));
        }
    }
    let first = dir.join("b-d3bd483e954f.img");
    let second = dir.join("repeat.img");
    library::write_image(files.clone(), &first).map_err(|error| error.to_string())?;
    write(dir, "repeat.img.part", b"interrupted diagnostic write")?;
    library::write_image(files, &second).map_err(|error| error.to_string())?;
    if dir.join("repeat.img.part").exists() {
        return Err("repeat packaging left a partial shader image".into());
    }
    let bytes = fs::read(&first).map_err(|error| error.to_string())?;
    let repeated = fs::read(&second).map_err(|error| error.to_string())?;
    fs::remove_file(second).map_err(|error| error.to_string())?;
    if bytes != repeated {
        return Err("repeat packaging changed the shader image".into());
    }
    write(dir, "truncated.img", &bytes[..bytes.len() - 1])
}

pub fn emit(dir: &Path) -> Result<(), String> {
    for (stage, key) in PAIR {
        diagnostic::emit_ios(dir, key, stage == St::Vs)?;
    }
    Ok(())
}
