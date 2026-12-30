// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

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
    let ids = ["F32-TEMPLATE", "F32-ASSIGNED"].map(|key| install(&mut w, key));
    let base = install(&mut w, "F32-EXIT-T1");
    let exit = w
        .install_specialized(verify(&file("F32-EXIT-T2")).unwrap(), base, &[])
        .unwrap();
    single::check(&mut w, &ids, exit);
    single::traps(&mut w, &ids);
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
    // The same checks as templates.rs for the newer scalar operations.
    let mut bindings = Window::with_symbols(1, 1).unwrap();
    let scopes = ["PROGV-T1", "PROGV-T2"].map(|key| install(&mut bindings, key));
    single::progv(&mut bindings, &scopes);
    let pair = |w: &mut Window, name: &str| {
        [format!("{name}-T1"), format!("{name}-T2")].map(|key| install(w, &key))
    };
    let chars = pair(&mut w, "CHARACTER");
    let shifts = pair(&mut w, "SHIFT");
    single::right_shifts(&mut w, &shifts);
    let products = pair(&mut w, "PRODUCT");
    single::products(&mut w, &products);
    let reads = pair(&mut w, "U16LE");
    single::u16le(&mut w, &reads);
    single::characters(&mut w, &chars);
    let sum = install(&mut w, "GENERIC");
    single::generic_sum(&mut w, &[sum]);
    let ratios = pair(&mut w, "RATIONAL");
    single::rationals(&mut w, &ratios);
    let complexes = pair(&mut w, "COMPLEX");
    single::complexes(&mut w, &complexes);
    let doubles = pair(&mut w, "F64-CAST");
    single::doubles(&mut w, &doubles);
    let casts = pair(&mut w, "F32-CAST");
    single::casts(&mut w, &casts);
    println!("scalar checks passed");
}
