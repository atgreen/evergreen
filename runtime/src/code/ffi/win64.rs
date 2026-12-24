// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Windows x64 assigns one argument slot per position, including the
//! hidden return pointer. Mirror the first four slots into both register
//! banks so a variadic callee can also find its floating arguments.
use super::*;

impl Call {
    pub(super) fn returns_in_memory(shape: &Shape) -> bool {
        !matches!(shape.size, 1 | 2 | 4 | 8)
    }
    pub(super) fn place(
        &self,
        frame: &mut Frame,
        stack: &mut Vec<u64>,
        copies: &mut Vec<Vec<u64>>,
        hidden: Option<u64>,
    ) -> Option<()> {
        let mut slot = 0;
        if let Some(address) = hidden {
            frame.gpr[0] = address;
            slot = 1;
        }
        for (i, value) in self.arguments.iter().enumerate() {
            let bits = match value {
                &Value::Scalar(code, raw) => promoted(self, i, code, raw).1,
                Value::Aggregate(shape, bytes) if Self::returns_in_memory(shape) => {
                    // The caller owns a 16-byte aligned temporary.
                    let mut storage = vec![0u64; shape.size.div_ceil(8) + 1];
                    let bias = (storage.as_ptr() as usize & 8) / 8;
                    let words = words(bytes);
                    storage[bias..bias + words.len()].copy_from_slice(&words);
                    let ptr = storage[bias..].as_ptr() as u64;
                    copies.push(storage);
                    ptr
                }
                Value::Aggregate(_, bytes) => words(bytes)[0],
            };
            if slot < 4 {
                frame.gpr[slot] = bits;
            } else {
                stack.push(bits);
            }
            slot += 1;
        }
        Some(())
    }

    pub(super) fn aggregate_result(shape: &Shape, frame: &Frame) -> Vec<u8> {
        frame.ret[0].to_le_bytes()[..shape.size].to_vec()
    }
}

// Fixed outgoing area includes the home slots and up to 256 stack words.
// Stay below the guard-page stride. Preserve RBX across the foreign call.
std::arch::global_asm!(
    r#"
.text
.globl egcl_ffi_call
.seh_proc egcl_ffi_call
egcl_ffi_call:
    push rbx
    .seh_pushreg rbx
    sub rsp, 2080
    .seh_stackalloc 2080
    .seh_endprologue
    mov rbx, rdx
    mov r11, rcx
    mov r10, [rbx+168]
    mov rcx, [rbx+176]
    test rcx, rcx
    jz 2f
1:
    dec rcx
    mov rax, [r10+rcx*8]
    mov [rsp+32+rcx*8], rax
    jnz 1b
2:
    mov rcx, [rbx]
    mov rdx, [rbx+8]
    mov r8, [rbx+16]
    mov r9, [rbx+24]
    movq xmm0, rcx
    movq xmm1, rdx
    movq xmm2, r8
    movq xmm3, r9
    call r11
    mov [rbx+192], rax
    movq [rbx+216], xmm0
    add rsp, 2080
    pop rbx
    ret
.seh_endproc
"#
);
