#![cfg(all(target_arch = "x86_64", target_os = "linux"))]
use egcl_runtime::{
    code::Window,
    object::{LoadError, Phase, verify},
};
use std::{fs, process::Command};

fn fixtures() -> [Vec<u8>; 4] {
    let path = std::env::temp_dir().join(format!("egcl-test-{}", std::process::id()));
    fs::create_dir(&path).unwrap();
    let result = Command::new("sbcl")
        .args([
            "--noinform",
            "--no-sysinit",
            "--no-userinit",
            "--load",
            concat!(env!("OUT_DIR"), "/abi.lisp"),
            "--load",
            "../compiler/template.lisp",
            "--script",
            "tests/fixtures.lisp",
        ])
        .arg(format!("{}/", path.display()))
        .status()
        .unwrap();
    assert!(result.success());
    let files = ["add1", "add2", "caller", "wrong"].map(|name| fs::read(path.join(name)).unwrap());
    fs::remove_dir_all(path).unwrap();
    files
}

#[test]
fn install_call_rebind() {
    let [one, two, caller, wrong] = fixtures();
    for end in 0..caller.len() {
        assert!(verify(&caller[..end]).is_err());
    }
    for index in [0, 1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 13, 14, 15, 16, 17] {
        let mut bad = caller.clone();
        bad[index * 4..][..4].copy_from_slice(&u32::MAX.to_le_bytes());
        assert!(verify(&bad).is_err(), "word {index}");
    }
    let word = |i: usize| u32::from_le_bytes(caller[i * 4..i * 4 + 4].try_into().unwrap()) as usize;
    let first_return = 15 + 3 * word(12);
    let first_resume = first_return + word(13);
    for (index, value) in [
        (18, word(15)), // overlapping patch fields
        (first_return, word(first_return) + 1),
        (first_resume + 1, 2),                          // unsupported phase
        (first_resume + 5, word(first_resume + 5) - 1), // before the store completes
        (first_resume + 6, word(first_resume)),         // duplicate resume key
    ] {
        let mut bad = caller.clone();
        bad[index * 4..][..4].copy_from_slice(&(value as u32).to_le_bytes());
        assert!(verify(&bad).is_err(), "word {index}");
    }
    let mut window = Window::reserve(1).unwrap();
    assert_eq!(
        window.install(verify(&caller).unwrap()),
        Err(LoadError::Undefined(0))
    );
    let first = window.install(verify(&one).unwrap()).unwrap();
    window.bind(0, first).unwrap();
    let id = window.install(verify(&caller).unwrap()).unwrap();
    let meta = window.metadata(id).unwrap();
    assert_eq!(meta.definition, 2);
    assert_eq!(meta.returns.len(), 2);
    assert_eq!(
        meta.resumes
            .iter()
            .filter(|s| s.phase == Phase::AfterCall)
            .map(|s| s.operation)
            .collect::<Vec<_>>(),
        [10, 11]
    );
    let pc = window.entry(id).unwrap();
    let maps = fs::read_to_string("/proc/self/maps").unwrap();
    assert!(maps.lines().any(|line| {
        let (start, end) = line
            .split_whitespace()
            .next()
            .unwrap()
            .split_once('-')
            .unwrap();
        (usize::from_str_radix(start, 16).unwrap()..usize::from_str_radix(end, 16).unwrap())
            .contains(&pc)
            && line.contains(" r-xp ")
    }));
    let fail = window.install(verify(&wrong).unwrap()).unwrap();
    // The test emitter produces only bounded leaf arithmetic and two calls
    // with tagged fixnums. No fixture can collect or escape the test window.
    unsafe {
        assert_eq!(window.invoke(id, &[80]), Ok([3, 84, 82, 80]));
        assert_eq!(window.invoke(id, &[]), Err(1));
        assert_eq!(window.invoke(fail, &[]), Err(1));
        assert_eq!(
            window.invoke(first, &[i64::MAX as usize - 1]).unwrap()[1],
            (-2isize) as usize
        );
        let second = window.install(verify(&two).unwrap()).unwrap();
        window.bind(0, second).unwrap();
        assert_eq!(window.invoke(id, &[80]), Ok([3, 88, 84, 80]));
        assert_eq!(window.invoke(first, &[80]).unwrap()[1], 82);
    }
}
