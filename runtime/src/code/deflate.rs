// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A raw deflate encoder for saved images: LZ77 over the 32 KB window with
//! a short hash chain, then a single block of fixed Huffman codes. The
//! inflater in inflate.rs reads it back. Object code compresses about 3:1.

const WINDOW: usize = 32 * 1024;
const MIN_MATCH: usize = 3;
const MAX_MATCH: usize = 258;
const HASH_BITS: u32 = 16;
const CHAIN: usize = 24;

struct Bits {
    out: Vec<u8>,
    buffer: u64,
    count: u32,
}

impl Bits {
    fn put(&mut self, value: u32, bits: u32) {
        self.buffer |= u64::from(value) << self.count;
        self.count += bits;
        while self.count >= 8 {
            self.out.push(self.buffer as u8);
            self.buffer >>= 8;
            self.count -= 8;
        }
    }

    /// A Huffman code, which deflate stores most significant bit first.
    fn code(&mut self, code: u32, bits: u32) {
        self.put(code.reverse_bits() >> (32 - bits), bits);
    }

    fn finish(mut self) -> Vec<u8> {
        if self.count > 0 {
            self.out.push(self.buffer as u8);
        }
        self.out
    }
}

fn literal(bits: &mut Bits, symbol: u32) {
    match symbol {
        0..=143 => bits.code(0x30 + symbol, 8),
        144..=255 => bits.code(0x190 + symbol - 144, 9),
        256..=279 => bits.code(symbol - 256, 7),
        _ => bits.code(0xc0 + symbol - 280, 8),
    }
}

const LENGTH_BASE: [u16; 29] = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131,
    163, 195, 227, 258,
];
const LENGTH_EXTRA: [u8; 29] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
const DISTANCE_BASE: [u16; 30] = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537,
    2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
];
const DISTANCE_EXTRA: [u8; 30] = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
];

fn matched(bits: &mut Bits, length: usize, distance: usize) {
    let i = LENGTH_BASE.iter().rposition(|&b| b as usize <= length).unwrap();
    literal(bits, 257 + i as u32);
    bits.put((length - LENGTH_BASE[i] as usize) as u32, u32::from(LENGTH_EXTRA[i]));
    let d = DISTANCE_BASE.iter().rposition(|&b| b as usize <= distance).unwrap();
    bits.code(d as u32, 5);
    bits.put((distance - DISTANCE_BASE[d] as usize) as u32, u32::from(DISTANCE_EXTRA[d]));
}

fn hash(bytes: &[u8]) -> usize {
    let word = u32::from(bytes[0]) | u32::from(bytes[1]) << 8 | u32::from(bytes[2]) << 16;
    (word.wrapping_mul(0x9e37_79b1) >> (32 - HASH_BITS)) as usize
}

/// INPUT as one raw deflate stream.
pub(super) fn deflate(input: &[u8]) -> Vec<u8> {
    let mut bits = Bits { out: Vec::with_capacity(input.len() / 3), buffer: 0, count: 0 };
    bits.put(1, 1); // final block
    bits.put(1, 2); // fixed Huffman codes
    let mut head = vec![usize::MAX; 1 << HASH_BITS];
    let mut prev = vec![usize::MAX; WINDOW];
    let insert = |head: &mut Vec<usize>, prev: &mut Vec<usize>, at: usize| {
        if at + MIN_MATCH <= input.len() {
            let h = hash(&input[at..]);
            prev[at % WINDOW] = head[h];
            head[h] = at;
        }
    };
    let mut at = 0;
    while at < input.len() {
        let mut best = (0, 0);
        if at + MIN_MATCH <= input.len() {
            let mut candidate = head[hash(&input[at..])];
            let limit = (input.len() - at).min(MAX_MATCH);
            for _ in 0..CHAIN {
                if candidate == usize::MAX || at - candidate > WINDOW - 1 {
                    break;
                }
                let n = input[candidate..]
                    .iter()
                    .zip(&input[at..at + limit])
                    .take_while(|(a, b)| a == b)
                    .count();
                if n > best.0 {
                    best = (n, at - candidate);
                    if n == limit {
                        break;
                    }
                }
                let next = prev[candidate % WINDOW];
                if next == usize::MAX || next >= candidate {
                    break;
                }
                candidate = next;
            }
        }
        if best.0 >= MIN_MATCH {
            matched(&mut bits, best.0, best.1);
            for i in at..at + best.0 {
                insert(&mut head, &mut prev, i);
            }
            at += best.0;
        } else {
            literal(&mut bits, u32::from(input[at]));
            insert(&mut head, &mut prev, at);
            at += 1;
        }
    }
    literal(&mut bits, 256);
    bits.finish()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips_through_the_inflater() {
        let mut samples: Vec<Vec<u8>> = vec![Vec::new(), b"a".to_vec(), b"abcabcabcabcabcabc".to_vec()];
        let mut state = 0x1234_5678u32;
        samples.push((0..200_000).map(|_| { state = state.wrapping_mul(1_103_515_245).wrapping_add(12345); (state >> 16) as u8 }).collect());
        samples.push((0..300_000u32).map(|i| (i % 251) as u8 ^ (i / 7000) as u8).collect());
        samples.push(std::iter::repeat_n(b"(defun foo (x) (car x))\n".as_slice(), 5000).flatten().copied().collect());
        for sample in samples {
            let packed = deflate(&sample);
            let (unpacked, used) = super::super::inflate::inflate_raw(&packed, sample.len()).unwrap();
            assert_eq!(unpacked, sample);
            assert_eq!(used, packed.len());
        }
    }
}
