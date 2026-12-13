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

    let arch = env::var("CARGO_CFG_TARGET_ARCH").unwrap();
    if env::var("CARGO_CFG_TARGET_OS").unwrap() == "linux"
        && matches!(arch.as_str(), "x86_64" | "aarch64")
    {
        println!("cargo::rerun-if-changed=src/entry-{arch}.S");
        let out = std::path::PathBuf::from(env::var_os("OUT_DIR").unwrap());
        let status = Command::new("clang")
            .args([&format!("--target={arch}-linux-gnu"), "-E", "-P", "-I"])
            .arg(&out)
            .args([&format!("src/entry-{arch}.S"), "-o"])
            .arg(out.join("entry.S"))
            .status()
            .expect("clang required for bootstrap adapter");
        assert!(status.success());
    }
}
