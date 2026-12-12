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

    if env::var("CARGO_CFG_TARGET_OS").unwrap() == "linux"
        && env::var("CARGO_CFG_TARGET_ARCH").unwrap() == "x86_64"
    {
        println!("cargo::rerun-if-changed=src/entry-x86_64.S");
        let out = std::path::PathBuf::from(env::var_os("OUT_DIR").unwrap());
        let status = Command::new("clang")
            .args(["--target=x86_64-linux-gnu", "-E", "-P", "-I"])
            .arg(&out)
            .args(["src/entry-x86_64.S", "-o"])
            .arg(out.join("entry.S"))
            .status()
            .expect("clang required for bootstrap adapter");
        assert!(status.success());
    }
}
