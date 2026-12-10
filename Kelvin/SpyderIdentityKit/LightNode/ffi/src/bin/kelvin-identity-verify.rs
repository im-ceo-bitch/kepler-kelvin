//! Host verifier executable. Trust configuration is supplied by the local operator.
use std::io::{self, Read, Write};
use serde::Deserialize;
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Input { trusted: serde_json::Value, proof: serde_json::Value }
fn main() -> Result<(), Box<dyn std::error::Error>> {
    const LIMIT: u64 = 50 * 1024 * 1024;
    let mut input = Vec::new();
    io::stdin().lock().take(LIMIT + 1).read_to_end(&mut input)?;
    if input.len() as u64 > LIMIT { return Err("input exceeds limit".into()); }
    let input: Input = serde_json::from_slice(&input)?;
    let trusted = serde_json::to_vec(&input.trusted)?;
    let proof = serde_json::to_vec(&input.proof)?;
    let out = spyder_light_node_ffi::verify_json(&trusted, &proof);
    io::stdout().lock().write_all(&out)?;
    Ok(())
}
