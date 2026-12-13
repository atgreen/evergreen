//! Stage-zero native compiler preview. SBCL hosts the embedded cross-compiler.
#[cfg(all(target_arch = "x86_64", target_os = "linux"))]
mod native;

fn main() -> std::process::ExitCode {
    #[cfg(all(target_arch = "x86_64", target_os = "linux"))]
    let result = native::run();
    #[cfg(not(all(target_arch = "x86_64", target_os = "linux")))]
    let result: Result<Option<u8>, String> = Err("the preview requires Linux x86-64".into());
    match result {
        Ok(None) => std::process::ExitCode::SUCCESS,
        Ok(Some(status)) => std::process::ExitCode::from(status),
        Err(message) => {
            if !message.is_empty() {
                eprintln!("egcl: {message}");
            }
            std::process::ExitCode::FAILURE
        }
    }
}
