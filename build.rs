fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-env-changed=ORCHESTRATOR_RT_BUILD_CHANNEL");
    println!("cargo:rerun-if-env-changed=ORCHESTRATOR_RT_BUILD_ID");
    println!("cargo:rerun-if-env-changed=ORCHESTRATOR_RT_BUILD_COMMIT");
}
