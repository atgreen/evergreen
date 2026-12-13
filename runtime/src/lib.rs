pub mod abi {
    include!(concat!(env!("OUT_DIR"), "/abi.rs"));
}
#[cfg(all(
    any(target_arch = "x86_64", target_arch = "aarch64", target_arch = "s390x"),
    target_os = "linux"
))]
pub mod code;
pub mod data;
pub mod heap;
pub mod object;
pub mod osr;
pub mod verify;
#[cfg(all(
    any(target_arch = "x86_64", target_arch = "aarch64", target_arch = "s390x"),
    target_os = "linux"
))]
mod walk;
