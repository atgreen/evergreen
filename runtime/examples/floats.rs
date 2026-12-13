//! Run the single-float checks of runtime/tests/templates.rs on the
//! fixtures that tests/targets/floats.lisp writes for the host target.
use egcl_runtime::{code::Window, object::verify};
use std::{env, fs, path::PathBuf};

#[path = "../../tests/targets/single.rs"]
mod single;

fn main() {
    let dir = PathBuf::from(env::args().nth(1).unwrap());
    let file = |key: &str| fs::read(dir.join(key)).unwrap();
    let mut w = Window::reserve(1).unwrap();
    let install = |w: &mut Window, key: &str| w.install(verify(&file(key)).unwrap()).unwrap();
    let ids = ["F32-TEMPLATE", "F32-SSA", "F32-ASSIGNED"].map(|key| install(&mut w, key));
    let base = install(&mut w, "F32-EXIT-T1");
    let exit = w
        .install_specialized(verify(&file("F32-EXIT-T2")).unwrap(), base, &[])
        .unwrap();
    single::check(&mut w, &ids, exit);
    let pressure = [
        "F32-PRESSURE-T1",
        "F32-PRESSURE-0",
        "F32-PRESSURE-1",
        "F32-PRESSURE-2",
    ]
    .map(|key| install(&mut w, key));
    let reuse = [
        "F32-REUSE-T1",
        "F32-REUSE-0",
        "F32-REUSE-1",
        "F32-REUSE-2",
        "F32-REUSE-3",
        "F32-REUSE-4",
    ]
    .map(|key| install(&mut w, key));
    single::reuse(&mut w, &reuse);
    single::pressure(&mut w, &pressure);
    println!("single-float checks passed");
}
