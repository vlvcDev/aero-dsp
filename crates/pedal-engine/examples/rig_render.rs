//! TEMPORARY (database project prototype): render a saved rig with settings
//! overridden.  rig_render STATE.json OVERRIDES_JSON INPUT.wav START END OUT.wav
use pedal_engine::{EngineState, preview};
use std::path::Path;

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let mut state: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&a[1]).expect("state")).expect("json");
    let overrides: serde_json::Value = serde_json::from_str(&a[2]).expect("overrides");
    for (key, value) in overrides.as_object().expect("object") {
        state[key] = value.clone();
    }
    let state: EngineState = serde_json::from_value(state).expect("state fields");
    preview::render_source(
        &state,
        Path::new(&a[6]),
        Some(Path::new(&a[3])),
        true,
        Some(a[4].parse().expect("start")),
        Some(a[5].parse().expect("end")),
    )
    .expect("render");
}
