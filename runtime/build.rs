use std::{env, process::Command};

fn main() {
    println!("cargo::rerun-if-changed=../abi/schema.sexp");
    println!("cargo::rerun-if-changed=../abi/generate.lisp");
    let status = Command::new("sbcl")
        .args(["--script", "../abi/generate.lisp"])
        .arg(env::var_os("OUT_DIR").unwrap())
        .status()
        .expect("SBCL is required to generate the bootstrap ABI");
    assert!(status.success(), "invalid ABI schema");
}
