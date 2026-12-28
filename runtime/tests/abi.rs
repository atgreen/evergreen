// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#![cfg_attr(
    target_family = "wasm",
    feature(custom_test_frameworks, test),
    test_runner(wasm_test::runner),
    reexport_test_harness_main = "test_main"
)]
#[cfg(target_family = "wasm")]
#[path = "wasm/harness.rs"]
mod wasm_test;

use egcl_runtime::{
    abi::*,
    verify::{Location::*, Target::*, *},
};

const FRAME: Frame = Frame {
    tagged_end: 16,
    scalar_end: 24,
    control_end: 32,
    outgoing_bytes: 16,
    size: 48,
    incoming_words: 1,
};

#[test]
fn layout_and_counts() {
    assert_eq!(header(65537, 2), Ok(0x2_00010001));
    assert_eq!(header(u32::MAX, u32::MAX), Ok(u64::MAX));
    assert_eq!(header(0, 1), Err(Error::Header));
    assert_eq!(header(1, 0), Err(Error::Header));
    for (argc, bytes) in [
        (0, 0),
        (6, 0),
        (7, 16),
        (8, 16),
        (9, 32),
        ((1 << 30) - 1, 8589934544),
    ] {
        assert_eq!(overflow_bytes(argc), Ok(bytes));
    }
    for count in [1 << 30, 1 << 32, u64::MAX] {
        assert_eq!(overflow_bytes(count), Err(Error::Count));
    }
}

#[test]
fn bootstrap_header_layouts() {
    // These IDs live in the header. A tagged pointer alone identifies
    // neither the kind of a heap object nor the width of a string.
    assert_eq!(
        [
            CALLABLE_LAYOUT,
            SYMBOL_LAYOUT,
            SIMPLE_VECTOR_LAYOUT,
            RATIO_LAYOUT,
            STRING_LAYOUT,
            LATIN1_STRING_LAYOUT,
            BMP_STRING_LAYOUT
        ],
        [1, 2, 3, 4, 5, 6, 7]
    );
}

#[test]
fn contract() {
    let current = [
        ABI_VERSION,
        TAG_VERSION,
        CALL_VERSION,
        MAP_VERSION,
        PRIMITIVE_VERSION,
    ];
    for obsolete in [
        [
            ABI_VERSION,
            TAG_VERSION,
            CALL_VERSION,
            MAP_VERSION,
            PRIMITIVE_VERSION - 1,
        ],
        [1, 4, 5, 1, 50],
        [1, 4, 5, 1, 49],
        [1, 4, 5, 1, 48],
        [1, 4, 5, 1, 47],
        [1, 4, 5, 1, 46],
        [1, 4, 5, 1, 45],
        [1, 4, 5, 1, 44],
        [1, 4, 5, 1, 31],
        [1, 4, 5, 1, 28],
        [1, 4, 5, 1, 27],
        [1, 4, 5, 1, 26],
        [1, 4, 5, 1, 25],
        [1, 4, 5, 1, 24],
        [1, 4, 5, 1, 23],
        [1, 4, 5, 1, 22],
        [1, 3, 5, 1, 22],
        [1, 4, 5, 1, 21],
        [1, 2, 5, 1, 21],
        [1, 3, 5, 1, 20],
        [1, 2, 5, 1, 20],
        [1, 1, 5, 1, 20],
        [1, 2, 5, 1, 19],
        [1, 1, 5, 1, 19],
    ] {
        assert_eq!(
            LinuxX64.check_versions(LINUX_X64, obsolete),
            Err(Error::Version)
        );
    }
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 5, 1, 18]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 5, 1, 17]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 5, 1, 16]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 5, 1, 15]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 5, 1, 14]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 5, 1, 13]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 5, 1, 12]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 5, 1, 11]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 5, 1, 10]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 5, 1, 9]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 5, 1, 8]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 5, 1, 7]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1, 1, 2, 1, 5]),
        Err(Error::Version)
    );
    assert_eq!(
        LinuxX64.check_versions(LINUX_X64, [1; 5]),
        Err(Error::Version)
    );
    for i in 0..5 {
        let mut v = current;
        v[i] = 0;
        assert_eq!(LinuxX64.check_versions(LINUX_X64, v), Err(Error::Version));
    }
    assert_eq!(
        LinuxX64.check_versions(WINDOWS_X64, current),
        Err(Error::Target)
    );
    assert_eq!(LinuxX64.check_versions(LINUX_X64, current), Ok(()));
    assert_eq!(
        [
            X64_ARGS_0, X64_ARGS_1, X64_ARGS_2, X64_ARGS_3, X64_ARGS_4, X64_ARGS_5
        ],
        [7, 6, 2, 8, 9, 10]
    );
    assert_eq!([X64_RESULTS_0, X64_RESULTS_1, X64_RESULTS_2], [0, 2, 8]);
    assert_eq!(
        [
            X64_EXECUTION,
            X64_TRANSITION,
            X64_COUNT,
            X64_CALLABLE,
            X64_STATUS
        ],
        [15, 11, 1, 0, 255]
    );
    assert_eq!([STATUS_NORMAL, STATUS_TRANSFER], [0, 1]);
    assert_eq!([SAVED_FP, RETURN_PC, INCOMING], [0, 8, 16]);
    assert_eq!(
        [
            LIST_TAG,
            CALLABLE_TAG,
            INSTANCE_TAG,
            HEAP_TAG,
            CHARACTER_TAG,
            SINGLE_TAG,
            MARKER_TAG,
            RESERVED_TAG
        ],
        [1, 3, 5, 7, 9, 11, 13, 15]
    );
    assert_eq!([TAG_MASK, FIXNUM_MASK, LAYOUT_MASK], [15, 1, u32::MAX]);
}

fn check(target: Target, site: Site, live: &[(Location, u32)]) -> Result<(), Error> {
    maps(
        target,
        FRAME,
        16,
        &[(4, site)],
        &[Map { pc: 4, site, live }],
    )
}

#[test]
fn ordered_stack_maps_validate_every_home_and_accept_other_orders() {
    let a = (Stack(-8), MAP_TAGGED);
    let b = (Stack(-16), MAP_TAGGED);
    for site in [Site::Return, Site::Poll] {
        for target in [LinuxX64, LinuxArm64, LinuxS390x, WindowsX64] {
            assert_eq!(check(target, site, &[a, b]), Ok(()));
            assert_eq!(check(target, site, &[b, a]), Ok(()));
            for bad in [a, b, (Stack(-17), MAP_TAGGED), (Stack(-24), MAP_TAGGED)] {
                assert_eq!(check(target, site, &[a, b, bad]), Err(Error::Location));
            }
            assert_eq!(
                check(target, site, &[a, b, (Stack(-24), MAP_SCALAR)]),
                Ok(())
            );
            assert_eq!(
                check(target, site, &[a, b, (Stack(-24), MAP_INTERIOR)]),
                Err(Error::Interior)
            );
        }
    }
}

#[test]
fn stack_ownership_and_provenance() {
    let owner = (Stack(-8), MAP_TAGGED);
    let offset = (Stack(-24), MAP_SCALAR);
    for site in [Site::Return, Site::Poll] {
        assert_eq!(
            check(LinuxX64, site, &[owner, offset, (Stack(16), MAP_TAGGED)]),
            Ok(())
        );
        assert_eq!(
            check(LinuxX64, site, &[owner, (Stack(-24), MAP_INTERIOR)]),
            Err(Error::Interior)
        );
        assert_eq!(check(LinuxX64, site, &[owner, owner]), Err(Error::Location));
        assert_eq!(check(LinuxX64, site, &[(Stack(-8), 99)]), Err(Error::Kind));
        for off in [i32::MIN, -56, -48, -32, -24, -7, 0, 8, 24] {
            assert_eq!(
                check(LinuxX64, site, &[(Stack(off), MAP_TAGGED)]),
                Err(Error::Location)
            );
        }
    }
}

#[test]
fn only_polls_can_spill_registers() {
    for target in [LinuxX64, WindowsX64, LinuxArm64] {
        for r in 0..=255 {
            let live = [(Register(r), MAP_TAGGED)];
            assert_eq!(check(target, Site::Return, &live), Err(Error::Location));
            let valid = match target {
                LinuxArm64 => matches!(r,0..=5|7|10..=15|19..=27),
                _ => matches!(r,0|2|3|6..=10|12..=14),
            };
            assert_eq!(check(target, Site::Poll, &live).is_ok(), valid);
        }
    }
}

#[test]
fn malformed_frames_and_pc_directories() {
    for f in [
        Frame { size: 40, ..FRAME },
        Frame {
            outgoing_bytes: 32,
            ..FRAME
        },
        Frame {
            tagged_end: 32,
            ..FRAME
        },
        Frame {
            scalar_end: 23,
            ..FRAME
        },
        Frame {
            outgoing_bytes: u32::MAX - 15,
            ..FRAME
        },
    ] {
        assert_eq!(maps(LinuxX64, f, 4, &[], &[]), Err(Error::Frame));
    }
    let site = Site::Return;
    let m = Map {
        pc: 4,
        site,
        live: &[],
    };
    assert_eq!(
        maps(LinuxX64, FRAME, 8, &[(4, site)], &[]),
        Err(Error::Site)
    );
    for (len, pc) in [(4, 4), (8, 5)] {
        assert_eq!(
            maps(
                LinuxX64,
                FRAME,
                len,
                &[(pc, site)],
                std::slice::from_ref(&m)
            ),
            Err(Error::Site)
        );
    }
    assert_eq!(
        maps(
            LinuxX64,
            FRAME,
            8,
            &[(4, site); 2],
            &[
                m,
                Map {
                    pc: 4,
                    site,
                    live: &[]
                }
            ]
        ),
        Err(Error::Site)
    );
}

#[test]
fn shared_liveness_still_checks_site_kind_length_and_pc() {
    let pair = |first, second, sites: [(u32, Site); 2]| {
        let rows = [
            Map {
                pc: 4,
                site: Site::Poll,
                live: first,
            },
            Map {
                pc: 8,
                site: sites[1].1,
                live: second,
            },
        ];
        maps(LinuxX64, FRAME, 12, &sites, &rows)
    };
    let regs = [(Register(0), MAP_TAGGED)];
    let slots = [(Stack(-8), MAP_TAGGED); 2];
    let polls = [(4, Site::Poll), (8, Site::Poll)];
    assert_eq!(pair(&regs, &regs, polls), Ok(()));
    assert_eq!(
        pair(&regs, &regs, [polls[0], (8, Site::Return)]),
        Err(Error::Location)
    );
    assert_eq!(pair(&slots[..1], &slots, polls), Err(Error::Location));
    assert_eq!(
        pair(&regs, &regs, [polls[0], (9, Site::Poll)]),
        Err(Error::Site)
    );
}
