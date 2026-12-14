// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// Standalone DWARF 5 name test. This body is never executed.
.text
.global eg2_d42_t1_v3
.type eg2_d42_t1_v3, %function
eg2_d42_t1_v3:
#ifdef __s390x__
    br %r14
#else
    ret
#endif
.Lend:
.size eg2_d42_t1_v3, .Lend-eg2_d42_t1_v3

.section .debug_abbrev,"",%progbits
.Labbrev:
    .byte 1, 0x11, 1 // compile unit with children
    .byte 0x03, 0x08, 0x13, 0x05 // name string, language data2
    .byte 0x11, 0x01, 0x12, 0x06, 0, 0 // low_pc address, high_pc size
    .byte 2, 0x2e, 0 // subprogram
    .byte 0x03, 0x08, 0x6e, 0x08 // name, linkage_name
    .byte 0x3f, 0x19 // external flag_present
    .byte 0x11, 0x01, 0x12, 0x06, 0, 0
    .byte 0

.section .debug_info,"",%progbits
    .long .Lfinish-.Lunit
.Lunit:
    .short 5
    .byte 1, 8
    .long .Labbrev
    .byte 1
    .asciz "names.lisp"
    .short 0xe702
    .quad eg2_d42_t1_v3
    .long .Lend-eg2_d42_t1_v3
    .byte 2
    .asciz "MY-PKG::FOO"
    .asciz "eg2_d42_t1_v3"
    .quad eg2_d42_t1_v3
    .long .Lend-eg2_d42_t1_v3
    .byte 0
.Lfinish:

// Optional human-readable alias for consumers that index only linkage names.
.global "MY-PKG::FOO"
.set "MY-PKG::FOO", eg2_d42_t1_v3
