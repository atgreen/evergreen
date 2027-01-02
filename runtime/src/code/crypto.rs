// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
//! Ironclad block kernels from Evergreen c0926876, adapted to the EGCL heap.
//! The legacy AES tables are data dependent. This is not constant-time AES.

use super::{ConsSpace, Execution};
use crate::{
    abi::SIMPLE_VECTOR_LAYOUT,
    bignum::Int,
    data::{integer, integer_value},
};
use std::sync::OnceLock;

fn index(value: usize) -> Option<usize> {
    (value & 1 == 0 && value as isize >= 0).then_some(value >> 1)
}

fn words<T: TryFrom<u64> + Default + Copy, const N: usize>(
    heap: &ConsSpace,
    v: usize,
    start: usize,
) -> Option<[T; N]> {
    if heap.objects.is_packed(v) {
        let packed = unsafe { super::packed::unsigned_words::<N>(v, start) }?;
        let mut result = [T::default(); N];
        for (slot, word) in result.iter_mut().zip(packed) {
            *slot = T::try_from(word).ok()?;
        }
        return Some(result);
    }
    if heap.objects.layout(v)? != SIMPLE_VECTOR_LAYOUT {
        return None;
    }
    let mut result = [T::default(); N];
    for (i, slot) in result.iter_mut().enumerate() {
        let value = heap.element(v, start.checked_add(i)?)?;
        let word = if let Some(n) = index(value) {
            n as u64
        } else {
            // Lisp vector entries are valid tagged values. No collection
            // can occur while reading the limbs of a boxed unsigned word.
            u64::try_from(unsafe { integer(value) }?.to_i128()?).ok()?
        };
        *slot = T::try_from(word).ok()?;
    }
    Some(result)
}

fn bytes(heap: &ConsSpace, v: usize, start: usize, out: &mut [u8]) -> Option<()> {
    if let Some(data) = heap.objects.octet_slice(v) {
        out.copy_from_slice(data.get(start..)?.get(..out.len())?);
    } else {
        if heap.objects.layout(v)? != SIMPLE_VECTOR_LAYOUT {
            return None;
        }
        for (i, slot) in out.iter_mut().enumerate() {
            *slot = u8::try_from(index(heap.element(v, start.checked_add(i)?)?)?).ok()?;
        }
    }
    Some(())
}

fn write_bytes(heap: &mut ConsSpace, v: usize, start: usize, data: &[u8; 16]) -> Option<()> {
    if let Some(out) = heap.objects.octet_slice_mut(v) {
        out.get_mut(start..)?.get_mut(..16)?.copy_from_slice(data);
    } else {
        if heap.objects.layout(v)? != SIMPLE_VECTOR_LAYOUT {
            return None;
        }
        heap.element(v, start.checked_add(15)?)?;
        for (i, &x) in data.iter().enumerate() {
            heap.store_element(v, start + i, usize::from(x) << 1)
                .then_some(())?;
        }
    }
    Some(())
}

fn store<T: Into<u64> + Copy, const N: usize>(
    heap: &mut ConsSpace,
    v: usize,
    values: [T; N],
) -> Option<()> {
    if heap.objects.is_packed(v) {
        return unsafe { super::packed::store_unsigned_words(v, values.map(Into::into)) };
    }
    // Allocate before publishing any lane. Keep the normal vector store
    // barrier for bignums written into an old register vector.
    let mut staged = [0; N];
    for (slot, x) in staged.iter_mut().zip(values) {
        let n = x.into();
        *slot = if n < 1 << 62 {
            (n as usize) << 1
        } else {
            integer_value(&mut heap.objects, &Int::from_i128(n as i128))?
        };
    }
    for (i, x) in staged.into_iter().enumerate() {
        heap.store_element(v, i, x).then_some(())?;
    }
    Some(())
}

fn kernel(heap: &mut ConsSpace, args: &[usize]) -> Option<()> {
    match *args {
        [op @ (0 | 2), keys, rounds, src, from, dst, to] => {
            let keys = words(heap, keys, 0)?;
            let rounds = index(rounds)?;
            if !matches!(rounds, 10 | 12 | 14) {
                return None;
            }
            let mut block = [0; 16];
            bytes(heap, src, index(from)?, &mut block)?;
            let aes = if op == 0 { aes_encrypt } else { aes_decrypt };
            write_bytes(heap, dst, index(to)?, &aes(&keys, rounds, block))
        }
        [4, acc, key] => {
            let mut x = [0; 16];
            let mut h = [0; 16];
            bytes(heap, acc, 0, &mut x)?;
            bytes(heap, key, 0, &mut h)?;
            let product = ghash_multiply(u128::from_be_bytes(x), u128::from_be_bytes(h));
            write_bytes(heap, acc, 0, &product.to_be_bytes())
        }
        [6, regs, src, _] | [8, regs, src] => {
            let mut state = words(heap, regs, 0)?;
            let mut block = [0; 64];
            if let Some(&start) = args.get(3) {
                bytes(heap, src, index(start)?, &mut block)?;
            } else {
                let input = words::<u32, 16>(heap, src, 0)?;
                for (chunk, x) in block.chunks_exact_mut(4).zip(input) {
                    chunk.copy_from_slice(&x.to_be_bytes());
                }
            }
            sha256_compress(&mut state, &block);
            store(heap, regs, state)
        }
        [10, regs, src, _] | [12, regs, src] => {
            let mut state = words(heap, regs, 0)?;
            let input = if let Some(&start) = args.get(3) {
                let mut block = [0; 128];
                bytes(heap, src, index(start)?, &mut block)?;
                std::array::from_fn(|i| {
                    u64::from_be_bytes(block[i * 8..i * 8 + 8].try_into().unwrap())
                })
            } else {
                words(heap, src, 0)?
            };
            sha512_compress(&mut state, &input);
            store(heap, regs, state)
        }
        [14, regs] | [16, regs, _, _, _] => {
            let mut state = words::<u64, 25>(heap, regs, 0)?;
            if let [rate, src, from] = args[2..] {
                let rate = index(rate)?;
                if rate > 200 || rate % 8 != 0 {
                    return None;
                }
                let mut block = [0; 200];
                bytes(heap, src, index(from)?, &mut block[..rate])?;
                for (x, chunk) in state.iter_mut().zip(block[..rate].chunks_exact(8)) {
                    *x ^= u64::from_le_bytes(chunk.try_into().unwrap());
                }
            }
            keccak_f1600(&mut state);
            store(heap, regs, state)
        }
        // Selector 9: fill an octet vector from START to END with OS
        // random bytes.
        [18, v, from, to] => {
            let out = heap.objects.octet_slice_mut(v)?.get_mut(index(from)?..index(to)?)?;
            os_random(out).then_some(())
        }
        _ => None,
    }
}

/// Fill OUT from the operating system's cryptographic generator, as Rust's
/// std seeds its hashers: getrandom on Linux and Android, ProcessPrng on
/// Windows, /dev/urandom elsewhere. False if the OS gave none.
fn os_random(out: &mut [u8]) -> bool {
    #[cfg(any(target_os = "linux", target_os = "android"))]
    {
        let mut done = 0;
        while done < out.len() {
            let rest = &mut out[done..];
            let n = unsafe { libc::getrandom(rest.as_mut_ptr().cast(), rest.len(), 0) };
            if n > 0 {
                done += n as usize;
            } else if std::io::Error::last_os_error().kind() != std::io::ErrorKind::Interrupted {
                // A kernel without getrandom (before 3.17): the device.
                return urandom(&mut out[done..]);
            }
        }
        true
    }
    #[cfg(windows)]
    {
        // Always present on Windows 10 and later, and documented never to
        // fail. mingw has no import library for it, as for std.
        #[link(name = "bcryptprimitives", kind = "raw-dylib")]
        unsafe extern "system" {
            fn ProcessPrng(data: *mut u8, len: usize) -> i32;
        }
        unsafe { ProcessPrng(out.as_mut_ptr(), out.len()) != 0 }
    }
    #[cfg(target_family = "wasm")]
    {
        super::wasm::random_bytes(out)
    }
    #[cfg(not(any(target_os = "linux", target_os = "android", windows, target_family = "wasm")))]
    {
        urandom(out)
    }
}

#[cfg(not(any(windows, target_family = "wasm")))]
fn urandom(out: &mut [u8]) -> bool {
    use std::io::Read;
    std::fs::File::open("/dev/urandom").and_then(|mut f| f.read_exact(out)).is_ok()
}

pub(super) fn operation(exec: &mut Execution, heap: &mut ConsSpace, args: &[usize]) -> usize {
    heap.advance(exec.cons_next);
    let result = if kernel(heap, args).is_some() {
        2
    } else {
        exec.nil
    };
    super::allocation_result(exec, Some(result), heap.objects.due())
}

// ── AES ─────────────────────────────────────────────────────────────

/// The AES S-box, its inverse, and the round tables of the
/// `rijndael-alg-fst` implementation Ironclad's AES follows: TE0[x] is
/// S[x]·(02 01 01 03) and TD0[x] is Si[x]·(0e 09 0d 0b) as big-endian words,
/// with TE1..TE3 and TD1..TD3 their byte rotations.
struct AesTables {
    sbox: [u8; 256],
    inv_sbox: [u8; 256],
    te: [[u32; 256]; 4],
    td: [[u32; 256]; 4],
}

fn gf_mul(mut a: u8, mut b: u8) -> u8 {
    let mut product = 0u8;
    while b != 0 {
        if b & 1 != 0 {
            product ^= a;
        }
        a = (a << 1) ^ if a & 0x80 != 0 { 0x1b } else { 0 };
        b >>= 1;
    }
    product
}

fn aes_tables() -> &'static AesTables {
    static TABLES: OnceLock<AesTables> = OnceLock::new();
    TABLES.get_or_init(|| {
        // Walk the multiplicative group with generator 3 and its inverse,
        // applying the affine transformation (FIPS-197 5.1.1).
        let mut sbox = [0u8; 256];
        let (mut p, mut q) = (1u8, 1u8);
        loop {
            p ^= (p << 1) ^ if p & 0x80 != 0 { 0x1b } else { 0 };
            q ^= q << 1;
            q ^= q << 2;
            q ^= q << 4;
            if q & 0x80 != 0 {
                q ^= 0x09;
            }
            sbox[p as usize] = q
                ^ q.rotate_left(1)
                ^ q.rotate_left(2)
                ^ q.rotate_left(3)
                ^ q.rotate_left(4)
                ^ 0x63;
            if p == 1 {
                break;
            }
        }
        sbox[0] = 0x63;
        let mut inv_sbox = [0u8; 256];
        for (x, &s) in sbox.iter().enumerate() {
            inv_sbox[s as usize] = x as u8;
        }
        let mut te = [[0u32; 256]; 4];
        let mut td = [[0u32; 256]; 4];
        for x in 0..256 {
            let s = sbox[x];
            let e = u32::from_be_bytes([gf_mul(s, 2), s, s, gf_mul(s, 3)]);
            let i = inv_sbox[x];
            let d = u32::from_be_bytes([gf_mul(i, 14), gf_mul(i, 9), gf_mul(i, 13), gf_mul(i, 11)]);
            for r in 0..4 {
                te[r][x] = e.rotate_right(8 * r as u32);
                td[r][x] = d.rotate_right(8 * r as u32);
            }
        }
        AesTables {
            sbox,
            inv_sbox,
            te,
            td,
        }
    })
}

fn byte(word: u32, n: u32) -> usize {
    ((word >> (8 * n)) & 0xff) as usize
}

/// Encrypt one block with Ironclad's encryption round keys.
fn aes_encrypt(round_keys: &[u32; 60], rounds: usize, input: [u8; 16]) -> [u8; 16] {
    let t = aes_tables();
    let word = |i: usize| u32::from_be_bytes(input[4 * i..4 * i + 4].try_into().unwrap());
    let mut s = [0u32; 4];
    for (i, slot) in s.iter_mut().enumerate() {
        *slot = word(i) ^ round_keys[i];
    }
    let mut k = 4;
    for _ in 1..rounds {
        let mut n = [0u32; 4];
        for (i, slot) in n.iter_mut().enumerate() {
            *slot = t.te[0][byte(s[i], 3)]
                ^ t.te[1][byte(s[(i + 1) % 4], 2)]
                ^ t.te[2][byte(s[(i + 2) % 4], 1)]
                ^ t.te[3][byte(s[(i + 3) % 4], 0)]
                ^ round_keys[k + i];
        }
        s = n;
        k += 4;
    }
    let mut out = [0u8; 16];
    for i in 0..4 {
        let w = u32::from_be_bytes([
            t.sbox[byte(s[i], 3)],
            t.sbox[byte(s[(i + 1) % 4], 2)],
            t.sbox[byte(s[(i + 2) % 4], 1)],
            t.sbox[byte(s[(i + 3) % 4], 0)],
        ]) ^ round_keys[k + i];
        out[4 * i..4 * i + 4].copy_from_slice(&w.to_be_bytes());
    }
    out
}

/// Decrypt one block with Ironclad's decryption round keys (the encryption
/// keys reversed, with InvMixColumns applied to all but the outer two).
fn aes_decrypt(round_keys: &[u32; 60], rounds: usize, input: [u8; 16]) -> [u8; 16] {
    let t = aes_tables();
    let word = |i: usize| u32::from_be_bytes(input[4 * i..4 * i + 4].try_into().unwrap());
    let mut s = [0u32; 4];
    for (i, slot) in s.iter_mut().enumerate() {
        *slot = word(i) ^ round_keys[i];
    }
    let mut k = 4;
    for _ in 1..rounds {
        let mut n = [0u32; 4];
        for (i, slot) in n.iter_mut().enumerate() {
            *slot = t.td[0][byte(s[i], 3)]
                ^ t.td[1][byte(s[(i + 3) % 4], 2)]
                ^ t.td[2][byte(s[(i + 2) % 4], 1)]
                ^ t.td[3][byte(s[(i + 1) % 4], 0)]
                ^ round_keys[k + i];
        }
        s = n;
        k += 4;
    }
    let mut out = [0u8; 16];
    for i in 0..4 {
        let w = u32::from_be_bytes([
            t.inv_sbox[byte(s[i], 3)],
            t.inv_sbox[byte(s[(i + 3) % 4], 2)],
            t.inv_sbox[byte(s[(i + 2) % 4], 1)],
            t.inv_sbox[byte(s[(i + 1) % 4], 0)],
        ]) ^ round_keys[k + i];
        out[4 * i..4 * i + 4].copy_from_slice(&w.to_be_bytes());
    }
    out
}

/// big-endian 128-bit integers. Branch-free in the operand bits.
fn ghash_multiply(x: u128, h: u128) -> u128 {
    const R: u128 = 0xe1 << 120;
    let mut z = 0u128;
    let mut v = h;
    for i in (0..128).rev() {
        z ^= v & 0u128.wrapping_sub((x >> i) & 1);
        v = (v >> 1) ^ (R & 0u128.wrapping_sub(v & 1));
    }
    z
}

const SHA512_K: [u64; 80] = [
    0x428a2f98d728ae22,
    0x7137449123ef65cd,
    0xb5c0fbcfec4d3b2f,
    0xe9b5dba58189dbbc,
    0x3956c25bf348b538,
    0x59f111f1b605d019,
    0x923f82a4af194f9b,
    0xab1c5ed5da6d8118,
    0xd807aa98a3030242,
    0x12835b0145706fbe,
    0x243185be4ee4b28c,
    0x550c7dc3d5ffb4e2,
    0x72be5d74f27b896f,
    0x80deb1fe3b1696b1,
    0x9bdc06a725c71235,
    0xc19bf174cf692694,
    0xe49b69c19ef14ad2,
    0xefbe4786384f25e3,
    0x0fc19dc68b8cd5b5,
    0x240ca1cc77ac9c65,
    0x2de92c6f592b0275,
    0x4a7484aa6ea6e483,
    0x5cb0a9dcbd41fbd4,
    0x76f988da831153b5,
    0x983e5152ee66dfab,
    0xa831c66d2db43210,
    0xb00327c898fb213f,
    0xbf597fc7beef0ee4,
    0xc6e00bf33da88fc2,
    0xd5a79147930aa725,
    0x06ca6351e003826f,
    0x142929670a0e6e70,
    0x27b70a8546d22ffc,
    0x2e1b21385c26c926,
    0x4d2c6dfc5ac42aed,
    0x53380d139d95b3df,
    0x650a73548baf63de,
    0x766a0abb3c77b2a8,
    0x81c2c92e47edaee6,
    0x92722c851482353b,
    0xa2bfe8a14cf10364,
    0xa81a664bbc423001,
    0xc24b8b70d0f89791,
    0xc76c51a30654be30,
    0xd192e819d6ef5218,
    0xd69906245565a910,
    0xf40e35855771202a,
    0x106aa07032bbd1b8,
    0x19a4c116b8d2d0c8,
    0x1e376c085141ab53,
    0x2748774cdf8eeb99,
    0x34b0bcb5e19b48a8,
    0x391c0cb3c5c95a63,
    0x4ed8aa4ae3418acb,
    0x5b9cca4f7763e373,
    0x682e6ff3d6b2b8a3,
    0x748f82ee5defb2fc,
    0x78a5636f43172f60,
    0x84c87814a1f0ab72,
    0x8cc702081a6439ec,
    0x90befffa23631e28,
    0xa4506cebde82bde9,
    0xbef9a3f7b2c67915,
    0xc67178f2e372532b,
    0xca273eceea26619c,
    0xd186b8c721c0c207,
    0xeada7dd6cde0eb1e,
    0xf57d4f7fee6ed178,
    0x06f067aa72176fba,
    0x0a637dc5a2c898a6,
    0x113f9804bef90dae,
    0x1b710b35131c471b,
    0x28db77f523047d84,
    0x32caab7b40c72493,
    0x3c9ebe0a15c9bebc,
    0x431d67c49c100d4c,
    0x4cc5d4becb3e42b6,
    0x597f299cfc657e2a,
    0x5fcb6fab3ad6faec,
    0x6c44198c4a475817,
];

/// FIPS 180-4 SHA-512 compression of the sixteen message words W into STATE.
/// SHA-384 is the same function from different initial registers.
fn sha512_compress(state: &mut [u64; 8], words: &[u64; 16]) {
    let mut w = [0u64; 80];
    w[..16].copy_from_slice(words);
    for t in 16..80 {
        let s0 = w[t - 15].rotate_right(1) ^ w[t - 15].rotate_right(8) ^ (w[t - 15] >> 7);
        let s1 = w[t - 2].rotate_right(19) ^ w[t - 2].rotate_right(61) ^ (w[t - 2] >> 6);
        w[t] = w[t - 16]
            .wrapping_add(s0)
            .wrapping_add(w[t - 7])
            .wrapping_add(s1);
    }
    let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut h] = *state;
    for t in 0..80 {
        let s1 = e.rotate_right(14) ^ e.rotate_right(18) ^ e.rotate_right(41);
        let ch = (e & f) ^ (!e & g);
        let t1 = h
            .wrapping_add(s1)
            .wrapping_add(ch)
            .wrapping_add(SHA512_K[t])
            .wrapping_add(w[t]);
        let s0 = a.rotate_right(28) ^ a.rotate_right(34) ^ a.rotate_right(39);
        let maj = (a & b) ^ (a & c) ^ (b & c);
        let t2 = s0.wrapping_add(maj);
        h = g;
        g = f;
        f = e;
        e = d.wrapping_add(t1);
        d = c;
        c = b;
        b = a;
        a = t1.wrapping_add(t2);
    }
    for (register, value) in state.iter_mut().zip([a, b, c, d, e, f, g, h]) {
        *register = register.wrapping_add(value);
    }
}

const KECCAK_ROUND_CONSTANTS: [u64; 24] = [
    0x0000000000000001,
    0x0000000000008082,
    0x800000000000808a,
    0x8000000080008000,
    0x000000000000808b,
    0x0000000080000001,
    0x8000000080008081,
    0x8000000000008009,
    0x000000000000008a,
    0x0000000000000088,
    0x0000000080008009,
    0x000000008000000a,
    0x000000008000808b,
    0x800000000000008b,
    0x8000000000008089,
    0x8000000000008003,
    0x8000000000008002,
    0x8000000000000080,
    0x000000000000800a,
    0x800000008000000a,
    0x8000000080008081,
    0x8000000000008080,
    0x0000000080000001,
    0x8000000080008008,
];

/// Rotation offset of lane x + 5y, FIPS 202 table 2.
const KECCAK_RHO: [u32; 25] = [
    0, 1, 62, 28, 27, 36, 44, 6, 55, 20, 3, 10, 43, 25, 39, 41, 45, 15, 21, 8, 18, 2, 61, 56, 14,
];

/// The Keccak-f[1600] permutation (FIPS 202) on lanes indexed x + 5y, the
/// layout of Ironclad's keccak-state.
fn keccak_f1600(a: &mut [u64; 25]) {
    for round_constant in KECCAK_ROUND_CONSTANTS {
        // θ
        let mut c = [0u64; 5];
        for x in 0..5 {
            c[x] = a[x] ^ a[x + 5] ^ a[x + 10] ^ a[x + 15] ^ a[x + 20];
        }
        for x in 0..5 {
            let d = c[(x + 4) % 5] ^ c[(x + 1) % 5].rotate_left(1);
            for y in 0..5 {
                a[x + 5 * y] ^= d;
            }
        }
        // ρ and π: lane (x, y) moves to (y, 2x + 3y).
        let mut b = [0u64; 25];
        for x in 0..5 {
            for y in 0..5 {
                b[y + 5 * ((2 * x + 3 * y) % 5)] = a[x + 5 * y].rotate_left(KECCAK_RHO[x + 5 * y]);
            }
        }
        // χ
        for y in 0..5 {
            for x in 0..5 {
                a[x + 5 * y] = b[x + 5 * y] ^ (!b[(x + 1) % 5 + 5 * y] & b[(x + 2) % 5 + 5 * y]);
            }
        }
        // ι
        a[0] ^= round_constant;
    }
}

const K: [u32; 64] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

/// Compress one 64-byte block into the state.
#[inline]
fn sha256_compress(h: &mut [u32; 8], chunk: &[u8; 64]) {
    let mut w = [0u32; 64];
    for i in 0..16 {
        w[i] = u32::from_be_bytes([
            chunk[i * 4],
            chunk[i * 4 + 1],
            chunk[i * 4 + 2],
            chunk[i * 4 + 3],
        ]);
    }
    for i in 16..64 {
        let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
        let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16]
            .wrapping_add(s0)
            .wrapping_add(w[i - 7])
            .wrapping_add(s1);
    }
    let (mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh) =
        (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7]);
    for i in 0..64 {
        let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
        let ch = (e & f) ^ ((!e) & g);
        let t1 = hh
            .wrapping_add(s1)
            .wrapping_add(ch)
            .wrapping_add(K[i])
            .wrapping_add(w[i]);
        let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
        let maj = (a & b) ^ (a & c) ^ (b & c);
        let t2 = s0.wrapping_add(maj);
        hh = g;
        g = f;
        f = e;
        e = d.wrapping_add(t1);
        d = c;
        c = b;
        b = a;
        a = t1.wrapping_add(t2);
    }
    for (slot, v) in h.iter_mut().zip([a, b, c, d, e, f, g, hh]) {
        *slot = slot.wrapping_add(v);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn os_random_fills_with_fresh_bytes() {
        let (mut a, mut b) = ([0u8; 64], [0u8; 64]);
        assert!(os_random(&mut a) && os_random(&mut b));
        assert_ne!(a, [0; 64]);
        assert_ne!(a, b);
        assert!(os_random(&mut []));
    }
    #[test]
    fn sha512_compress_matches_fips_180_4_abc() {
        let mut state: [u64; 8] = [
            0x6a09e667f3bcc908,
            0xbb67ae8584caa73b,
            0x3c6ef372fe94f82b,
            0xa54ff53a5f1d36f1,
            0x510e527fade682d1,
            0x9b05688c2b3e6c1f,
            0x1f83d9abfb41bd6b,
            0x5be0cd19137e2179,
        ];
        let mut words = [0u64; 16];
        words[0] = 0x6162638000000000;
        words[15] = 24;
        sha512_compress(&mut state, &words);
        assert_eq!(
            state,
            [
                0xddaf35a193617aba,
                0xcc417349ae204131,
                0x12e6fa4e89a97ea2,
                0x0a9eeee64b55d39a,
                0x2192992a274fc1a8,
                0x36ba3c23a3feebbd,
                0x454d4423643ce80e,
                0x2a9ac94fa54ca49f,
            ]
        );
    }

    /// Keccak-f[1600] on the all-zero state: the first lanes of the published
    /// KeccakF-1600 intermediate values, and the lane SHA3-256("") starts with.
    #[test]
    fn keccak_f1600_matches_published_zero_state_permutation() {
        let mut lanes = [0u64; 25];
        keccak_f1600(&mut lanes);
        assert_eq!(lanes[0], 0xf1258f7940e1dde7);
        assert_eq!(lanes[1], 0x84d5ccf933c0478a);
        assert_eq!(lanes[24], 0xeaf1ff7b5ceca249);
        // SHA3-256 of the empty message: 0x06 then 0x80 at the end of the
        // 136-octet rate block, absorbed into a zero state.
        let mut state = [0u64; 25];
        state[0] ^= 0x06;
        state[16] ^= 0x80 << 56;
        keccak_f1600(&mut state);
        assert_eq!(
            state[0].to_le_bytes(),
            [0xa7, 0xff, 0xc6, 0xf8, 0xbf, 0x1e, 0xd7, 0x66]
        );
    }

    fn hex<const N: usize>(text: &str) -> [u8; N] {
        let mut out = [0u8; N];
        for (i, slot) in out.iter_mut().enumerate() {
            *slot = u8::from_str_radix(&text[2 * i..2 * i + 2], 16).unwrap();
        }
        out
    }

    /// FIPS-197 key expansion, so the tests need no Lisp.
    fn expand(key: &[u8]) -> ([u32; 60], [u32; 60], usize) {
        let t = aes_tables();
        let nk = key.len() / 4;
        let rounds = nk + 6;
        let total = 4 * (rounds + 1);
        let mut w = [0u32; 60];
        for i in 0..nk {
            w[i] = u32::from_be_bytes(key[4 * i..4 * i + 4].try_into().unwrap());
        }
        let sub = |x: u32| {
            u32::from_be_bytes([
                t.sbox[byte(x, 3)],
                t.sbox[byte(x, 2)],
                t.sbox[byte(x, 1)],
                t.sbox[byte(x, 0)],
            ])
        };
        let mut rcon = 1u8;
        for i in nk..total {
            let mut temp = w[i - 1];
            if i % nk == 0 {
                temp = sub(temp.rotate_left(8)) ^ (u32::from(rcon) << 24);
                rcon = gf_mul(rcon, 2);
            } else if nk > 6 && i % nk == 4 {
                temp = sub(temp);
            }
            w[i] = w[i - nk] ^ temp;
        }
        // Ironclad's decryption schedule: reverse the round order, then apply
        // InvMixColumns to every round key but the first and last.
        let mut d = w;
        for r in 0..=rounds {
            d[4 * r..4 * r + 4].copy_from_slice(&w[4 * (rounds - r)..4 * (rounds - r) + 4]);
        }
        for word in d.iter_mut().take(4 * rounds).skip(4) {
            let x = *word;
            *word = t.td[0][t.sbox[byte(x, 3)] as usize]
                ^ t.td[1][t.sbox[byte(x, 2)] as usize]
                ^ t.td[2][t.sbox[byte(x, 1)] as usize]
                ^ t.td[3][t.sbox[byte(x, 0)] as usize];
        }
        (w, d, rounds)
    }

    #[test]
    fn aes_matches_fips_197_appendix_c() {
        let plain = hex::<16>("00112233445566778899aabbccddeeff");
        let key: Vec<u8> = (0..32).collect();
        for (len, cipher) in [
            (16, "69c4e0d86a7b0430d8cdb78070b4c55a"),
            (24, "dda97ca4864cdfe06eaf70a0ec0d7191"),
            (32, "8ea2b7ca516745bfeafc49904b496089"),
        ] {
            let (enc, dec, rounds) = expand(&key[..len]);
            let encrypted = aes_encrypt(&enc, rounds, plain);
            assert_eq!(encrypted, hex::<16>(cipher), "AES-{}", len * 8);
            assert_eq!(
                aes_decrypt(&dec, rounds, encrypted),
                plain,
                "AES-{}",
                len * 8
            );
        }
    }

    #[test]
    fn ghash_matches_gcm_test_case_2() {
        // McGrew & Viega, GCM test case 2: H = E(0^128, 0^128) and one block
        // of ciphertext, then the length block; GHASH xor E(K, Y0) is the tag.
        let h = u128::from_be_bytes(hex::<16>("66e94bd4ef8a2c3b884cfa59ca342b2e"));
        let c = u128::from_be_bytes(hex::<16>("0388dace60b6a392f328c2b971b2fe78"));
        let y1 = ghash_multiply(c, h);
        let y2 = ghash_multiply(y1 ^ 128, h);
        assert_eq!(
            y2.to_be_bytes(),
            hex::<16>("f38cbb1ad69223dcc3457ae5b6b0f885")
        );
    }
}
